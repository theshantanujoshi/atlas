# Contributing to Atlas

Atlas is a Windows x64 C++20 virtual-machine monitor prototype built on the
Windows Hypervisor Platform (WHP). This guide covers how to set up, change, test
and submit work. Agent-assisted contributions follow [`AGENTS.md`](AGENTS.md).

## Ground rules

- **Scope is governed.** Release scope, acceptance criteria, host matrix and
  release gates are set in the [release contract](docs/release-contract.md) and
  the [task ledger](tasks/todo.md). Do not change them as part of an unrelated
  change; propose them to the release owner.
- **One concern per change.** Keep each pull request to one task or fix, with the
  smallest change that is complete.
- **Evidence over assertion.** A build, a policy-only run or a skipped test is not
  evidence that guests executed. Never turn a failure or a skip into a pass, and
  do not edit a test to make it pass.
- **Describe what exists.** Documentation states implemented behaviour; planned
  work goes in the [roadmap](docs/roadmap.md).

## Environment

Follow the [build guide](docs/build-and-test.md). In short: Windows x64, MSVC
with C++20 and a Windows SDK that provides `WinHvPlatform.h`, CMake 3.20 or newer,
PowerShell 7, and optionally Python 3. WHP must be enabled to run guests and the
`hardware` tests. Only row A of the release contract's host matrix is approved
and tested (no host is qualified for release; the decision is NO-GO). Other
machines are useful for development but are not release evidence.

```powershell
pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition   # WHP check
cmake -S . -B build -G "Visual Studio 17 2022" -A x64
cmake --build build --config Release
```

## Testing your change

```powershell
ctest --test-dir build -C Release --output-on-failure            # full suite, needs WHP
ctest --test-dir build -C Release -L policy --output-on-failure  # without WHP
```

If you cannot run the `hardware` tests, say so in the pull request; CI runs the
full suite on the self-hosted WHP runner. The [testing guide](docs/testing-guide.md)
lists every test, its labels and timeout, and how to read failures.

If you change documentation, check that every relative link and anchor still
resolves:

```powershell
pwsh -NoProfile -File tools/check-doc-links.ps1
pwsh -NoProfile -File tools/Test-PublicationContent.ps1
```

Both checks are registered in CTest (`doc_links`, `publication_content`) and
fail on missing files, broken anchors, machine-specific absolute links, or
unaccepted credentials/host identifiers. Run `tools/check-doc-links.ps1 -IncludeArchived`
when editing archived documents under `docs/archive/`.

When adding a test:

- add a scenario to an existing executable or script where one fits, otherwise
  add a target in [`cmakelists.txt`](cmakelists.txt);
- register it with `add_test` and give it a `TIMEOUT` and `LABELS`: `policy` only
  if it needs no WHP (the hosted CI job runs exactly these), `hardware` if it
  executes guests, plus any of `process`, `recovery`, `benchmark`, `fuzz`, `cli`,
  `diagnostics`, `documentation`, `package`, `soak`, or `integration`;
- make it fail, not skip, when its prerequisite is missing;
- update the [testing guide](docs/testing-guide.md) registry.

## Code standards

- ISO C++20 with MSVC `/W4 /permissive- /EHsc`. Warnings are not configured as
  errors, but changes should build without new warnings.
- Respect the library boundaries:
  - `hybrid_policy` — validation, admission budget and payload definitions; no
    WHP calls (`src/config.cpp`, `src/payload.cpp`);
  - `hybrid_backend` — WHP backend, VM lifecycle and diagnostics;
  - `hybrid_control` — wire protocol, worker proxy, worker server and process
    transport;
  - `hybrid_vmm` (CLI) and `hybrid_benchmark` — executables built on
    `hybrid_control`.
- Prefer the standard library and native Win32/WHP APIs over new dependencies.
- Own every handle, WHP object and allocation explicitly and release it on every
  path; report cleanup errors rather than ignoring them.
- Treat guest-controlled values and worker replies as untrusted: validate before
  use and fail closed. A change to the wire format must update
  [`src/wire.cpp`](src/wire.cpp), its tests and the
  [wire protocol](docs/wire-protocol.md) together.
- Never write guest output into host diagnostics; see the
  [diagnostic schema](docs/diagnostic-schema.md).

## Release evidence

Files under [`docs/results/`](docs/results/) are dated qualification records,
logs, hashes and data for specific commits, executables and hosts.

- Do not edit, reformat, rename or delete them. Record new results in new files.
- Do not modify the frozen release candidate (commit `4cd75c8`, see the
  [candidate record](docs/results/day-4-t6-candidate.md)).
- Write new benchmark and soak runs to `build/` or another scratch directory.
- Some evidence directories carry their own `.gitattributes` that disables line
  ending conversion so recorded hashes stay valid; keep it.

**Owner-directed repository-wide renames are the one exception.** On 2026-11-12
the owner directed that the tracked files be renamed to lowercase. The rename
changed file *names* only. The captured data files, their bytes and their hashes
are unchanged; the only recorded hashes that moved are those of the bundles'
own `.gitattributes`, whose one-line comment names the checksum file beside them.
Dated records keep the file names that were current when they were written, so a
record of the frozen candidate still lists that candidate's archive contents.

## Commits and pull requests

- Branch from `main` with a descriptive prefix such as `fix/`, `docs/` or the task
  identifier (for example `t8/`).
- Commit messages in this repository mostly use `type(scope): summary`, for
  example `fix(worker): …`, `docs(t8): …` or `test(benchmark): …`, with a body
  that explains the problem, the change and how it was verified.
- Pull requests target `main`. The `Atlas Windows Release` workflow must pass:
  the hosted build and policy tests, and the real-WHP job (skipped for pull
  requests from forks).
- The pull request template collects the same facts as the checklist below.
  Fill it in; it is short on purpose.

Pull request checklist:

1. [ ] The full suite passes on a WHP host, or the description says which tests
   were not run and why.
2. [ ] Documentation that describes the changed behaviour is updated.
3. [ ] Relative Markdown links resolve (`tools/check-doc-links.ps1`).
4. [ ] No build output, scratch files or credentials are committed.
5. [ ] Files under `docs/results/` are unchanged, apart from new records.
6. [ ] Task status in [`tasks/todo.md`](tasks/todo.md) is changed only with the
   release owner's decision.

## Reporting problems

- A suspected **vulnerability** is not a public issue. Follow
  [`security.md`](security.md) and use GitHub's private vulnerability reporting.
- A behavioural defect uses the **bug report** issue template. Include the
  executable SHA-256, the host configuration and the exact output.
- A documentation defect uses the **documentation issue** template, and is
  welcome however small: a wrong command, a stale statement, a broken link or
  an unclear paragraph are all defects.
- The [task ledger](tasks/todo.md) tracks project tasks, not individual defects.
  Do not add a defect there.
