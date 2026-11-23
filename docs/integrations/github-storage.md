# GitHub integration storage migration design

**Status as of 2026-11-23:** Architecture proposal for GH-7. Offline journal
preflight (`tools/inspect-atlas-github-journal.ps1`) and compaction
(`tools/compact-atlas-github-journal.ps1`) utilities are implemented with local
fixture tests; the transactional SQLite store is **not** implemented, and no
database dependency has been added.

Atlas's [restricted release contract](../release-contract.md) excludes
persistence and network-facing service operation. This proposal applies only to
the additive GitHub integration and requires a separate architecture and
release decision before adoption.

## Current offline preflight and compaction

With the service stopped, inspect or compact a journal using its exclusive lease:

```powershell
pwsh -NoProfile -File tools/inspect-atlas-github-journal.ps1 -JournalPath build/atlas-github-jobs.jsonl
pwsh -NoProfile -File tools/compact-atlas-github-journal.ps1 -JournalPath build/atlas-github-jobs.jsonl
```

- `inspect-atlas-github-journal.ps1` validates job records and any legacy
  delivery ledger, outputting counts and SHA-256 digests without raw repo names
  or results.
- `compact-atlas-github-journal.ps1` retains one current snapshot per job via
  staged replay verification and atomic same-volume replacement, preserving the
  byte-for-byte original as `.archive-*.jsonl` (apply identical ACL and
  retention policies to archives). Compaction removes transition history, not
  unique job/delivery memory growth at startup.

## Recommendation and scope

| Option | Decision | Reason |
|---|---|---|
| Append-only JSONL journal | Development only | Startup replays all historical jobs and deliveries into memory; file grows indefinitely (`F6`) |
| Offline journal compaction | Maintenance aid only | Shrinks transition history, but still loads every unique job and delivery at startup |
| In-process SQLite (`Microsoft.Data.Sqlite`) | **Recommended for sustained single-host service** | Atomic delivery+job acceptance and indexed lookups without full-history RAM loading (requires pinned Windows x64 dependency and supply-chain review) |
| Remote database | Defer | Adds a network dependency and availability boundary to webhook acceptance |

SQLite WAL mode requires all database access on the same host (no network shares)
and creates companion `-wal` and `-shm` files requiring service-account-only ACLs.

## Invariants and proposed schema

Any transactional store must preserve seven invariants:

1. Return HTTP `202` only after the delivery ID and job commit atomically (return
   non-2xx on commit failure; retain pre-acceptance `503` when queue is full).
2. One delivery ID maps to one owner; `repository_id`, `commit_sha`,
   `workload_id`, `policy_version`, and policy fingerprint are immutable post-commit.
3. Duplicate deliveries and matching-identity suite events attach without
   re-execution across restarts.
4. State transitions verify the expected prior state and version in the same
   transaction that writes the new state and audit event.
5. `CHECK_CREATING` commits before any non-idempotent Check Run POST; recovery
   still searches GitHub by `external_id` and never blindly re-posts.
6. Atlas execution results commit prior to Check Run completion so report retries
   never lose terminal results.
7. Startup loads only nonterminal jobs and pending reports rather than full
   historical state.

**Schema:**

- `jobs`: keyed by deterministic 32-hex `job_id`, storing immutable identity,
  state, state version, Check Run ID, bounded result, and failure stage.
- `deliveries`: unique `delivery_id` with nullable `job_id` foreign key
  (nullable solely for migrated legacy delivery-ledger tombstones whose owning
  job was unrecorded).
- `job_events`: append-only transition audit log.

**Retention without breaking replay:** Prune old `job_events` and verbose result
details after a retention window while keeping compact `jobs` + `deliveries`
tombstones up to a configured capacity threshold (refusing new admissions before
storage exhaustion). Expiring tombstones requires an explicit security and
replay-policy revision.

## One-way cutover and required fault tests

1. Stop service and adapter; verify no active guests and run offline preflight
   on a byte-for-byte backup of the journal and legacy ledger.
2. Replay and validate the journal cleanly (fail on corruption/discontinuity).
3. Import latest job states, all delivery IDs, and legacy tombstones in one
   transaction; verify counts, nonterminal states, and identity SHA-256 digests.
4. Switch config while stopped (never dual-write). Keep original journal as
   read-only audit evidence.
5. Validate crash before/after commit, restart deduplication, concurrent
   workers, queue `503`, corrupt/partial legacy inputs, disk-full/SQLite-busy
   errors, WAL recovery under Windows power-loss semantics, uncertain Check Run
   POST recovery, report retries, tombstone retention, and a real GitHub pilot
   before closing GH-7.
