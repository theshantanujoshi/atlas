# GitHub integration storage migration design

**Status:** Architecture proposal for GH-7. Offline journal preflight and
compaction utilities are implemented with local fixture tests; the transactional
store is not. The local service still uses the append-only job journal. No
database package or production store has been added.

Atlas's [restricted release contract](../release-contract.md) excludes
persistence and network-facing service operation. This proposal belongs only
to the separate, opt-in GitHub integration and does not amend that contract or
qualify the frozen Atlas release. Adoption requires an owner architecture and
release decision in addition to the tests below.

## Current offline preflight

With the service stopped, run:

```powershell
pwsh -NoProfile -File tools/inspect-atlas-github-journal.ps1 `
    -JournalPath build/atlas-github-jobs.jsonl
```

The utility takes the service's journal lease, replays and validates the job
records, reads the legacy delivery ledger if present, and emits counts plus
SHA-256 digests of the source journal, canonical job identities and delivery
IDs. It prints no raw repository names, job results or delivery IDs. It refuses
to inspect a journal owned by a running service. The tests cover a terminal
job, a ledger-only delivery, an empty journal and lease refusal. These digests
provide migration comparison evidence; they do not migrate or compact data.

With the service stopped, the operator can run
`tools/compact-atlas-github-journal.ps1 -JournalPath <path>`. The tool takes the
same exclusive lease, validates the journal and legacy delivery ledger, writes
one current snapshot per job, validates a replay of the staged file, and uses
same-volume atomic replacement. The original byte-for-byte journal becomes a
uniquely named `.archive-*.jsonl` file; the legacy ledger stays active. A crash
before replacement leaves the original authoritative. Archives contain
repository identities and results, so apply the same ACL and retention controls
as the live journal. Do not delete them without a separate evidence policy.
This operation removes historical transition replay, but still loads every
distinct job and delivery identity at startup. Schedule it during maintenance
when the live journal becomes large; it does not make total storage or startup
memory bounded for an unlimited stream of unique deliveries.

## Recommendation and scope

For a sustained single-host deployment, migrate the GitHub integration to an
in-process SQLite store with one transaction for each accepted delivery and
its job. Keep the Atlas supervisor, worker protocol and guest unchanged. This
replaces only the service's job journal and delivery index. The existing
exclusive journal lease remains the single-service guard during migration;
the database implementation must also refuse a second active service.

SQLite is a proposal, not a current dependency. Microsoft's
[`Microsoft.Data.Sqlite` packaging guidance](https://learn.microsoft.com/en-us/dotnet/standard/data/sqlite/custom-versions)
says its main package brings in a native SQLite bundle. Introducing that
package would require a pinned Windows x64 dependency, license and supply
chain review, package verification, and a separate release decision. SQLite's
[WAL documentation](https://www.sqlite.org/wal.html) says WAL requires all
database users to be on the same host and creates companion `-wal` and `-shm`
files. A network share or a second host is outside this design.

| Option | Decision | Reason |
|---|---|---|
| Keep the current append-only journal | Development only | Startup replays every historical job and delivery into memory; repeated reports grow the file indefinitely. |
| Compact the journal to one record per job | Insufficient alone | It removes transition history but still loads every historical identity and delivery into memory. |
| SQLite on the Atlas host | Recommended for a sustained single-host service | Transactions and unique keys can make acceptance atomic and query old identities without loading them all. |
| Remote database | Defer | Adds a network service and an availability boundary to webhook acceptance; no multi-host requirement has been established. |

## Invariants the migration must preserve

1. An HTTP 202 for a workload delivery is sent only after the delivery and its
   job have committed durably. A failed commit returns a non-2xx response.
2. A delivery ID has one owner. A job's repository ID, commit SHA, workload ID,
   policy version and accepted policy fingerprint cannot change after commit.
3. A second delivery for the same logical job is recorded without a second
   enqueue or Check Run. A replay after a process restart has the same result.
4. A transition checks the expected state and version in the same transaction
   that writes the new state and audit event. No in-memory state changes before
   commit.
5. `CHECK_CREATING` is committed before the non-idempotent GitHub POST. The
   database cannot make a GitHub API request atomic with a local transaction;
   recovery still must search for the remote run and must never blindly POST
   again after an uncertain result.
6. The Atlas result is committed before a completed Check Run report. A report
   failure keeps that result and its Check Run ID available for retry.
7. Startup reads only nonterminal jobs and pending reports for reconciliation.
   It does not load all historical jobs or delivery IDs into process memory.

## Proposed tables and acceptance transaction

The schema needs `jobs` keyed by the deterministic job ID, with the immutable
identity, lifecycle state, state version, Check Run ID, bounded result and
failure stage. `deliveries` has a unique delivery ID and a nullable job foreign
key. The nullable form is needed for IDs in the legacy delivery ledger, which
does not record a job owner; those IDs remain duplicate-suppression tombstones
but cannot be assigned to a job by guessing. `job_events` records transitions
for audit. A retained identity row must survive any removal of old result
detail or events.

For a signed, allowed delivery, begin a write transaction. Look up or insert
the logical job, insert the delivery ID with a uniqueness constraint, decide
queue admission, and commit. If the delivery already exists, acknowledge it
without enqueuing. If the job already exists but the delivery is new, attach
the delivery and do not execute again. A full queue currently returns HTTP
503 before acceptance and does not record the delivery. A future store should
retain that pre-acceptance behavior unless an explicit contract revision
changes it. Enqueue only after commit.
Use a bounded database busy timeout; a busy or failed transaction cannot be
reported as an accepted delivery. Microsoft's
[transaction guidance](https://learn.microsoft.com/en-us/dotnet/standard/data/sqlite/transactions)
and [busy-error behavior](https://learn.microsoft.com/en-us/dotnet/standard/data/sqlite/database-errors)
must be checked against the pinned provider version during implementation.

Runspaces must use separate connections and short transactions. The database
file, WAL, shared-memory files and backups need service-account-only ACLs.
Configuration should set a capacity threshold and stop accepting new jobs
before storage exhaustion while still allowing reserved space for terminal
results and Check Run reports. Durability settings and WAL checkpoint behavior
must be validated under the actual Windows filesystem and power-loss model;
passing process-kill tests alone does not prove power-loss durability.

## Retention without reopening replay

Prune detailed terminal results and transition events after a declared period
only after a durable terminal identity remains. Keep the deterministic job key
and accepted delivery IDs as compact tombstones so an old redelivery or a new
delivery for the same logical job cannot execute again. A tombstone returns an
acknowledgment but never creates a new Check Run. This preserves the current
idempotency promise while reducing memory use and detailed-data retention.

The tombstones still grow with the number of distinct jobs and deliveries;
no finite store can remember an unbounded set of identities forever. Set and
monitor a capacity limit, and stop accepting work before it is exhausted.
Any future erasure policy that deletes tombstones must explicitly change the
replay guarantee and undergo a security and privacy review. Do not silently
expire identity records and call the result equivalent to today's journal.

## One-way migration and verification

1. Stop ingress and workers, confirm the adapter has no active integration
   guests, and run the offline preflight above. Preserve a byte-for-byte
   read-only copy of the journal and any legacy delivery ledger.
2. Replay the journal with the current validator. Refuse malformed complete
   records, changed immutable identity, removed deliveries or conflicting
   delivery ownership. Do not repair these cases by guessing.
3. In one database transaction, import each latest job state and all accepted
   delivery IDs. Import legacy-ledger-only IDs with a null job owner, except
   where the current journal already identifies their job. Verify
   job counts, delivery counts, nonterminal states and deterministic identity
   hashes against the replayed source before cutover.
4. Change the service configuration to the database store only while the
   service is stopped. Do not dual-write two authorities. A failed import or
   failed verification leaves the journal service as the only authority.
5. After the database service accepts a new delivery, rollback to the old
   journal requires an explicit reverse migration. Keep the original journal
   for audit; do not treat it as current state.

Required fault tests include a crash before and after the acceptance commit,
duplicate deliveries across restart, concurrent workers, queue rejection,
partial and corrupt legacy records, disk full, database busy, WAL recovery,
startup reconciliation, Check Run creation uncertainty, report retry, and
retention of tombstones after detail pruning. A real GitHub pilot must be
repeated after cutover. Until those tests and the dependency review pass,
GH-7 remains open and the current journal remains development-only storage.
