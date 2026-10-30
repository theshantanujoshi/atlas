# Local VM management CLI

Run `build/Release/hybrid_vmm.exe` for interactive commands, or pass
`--script PATH` for a command file. The supervisor owns one child worker process
and kill-on-close job per VM; each child owns one WHP partition. Quit/EOF stops
and joins its workers. VM configurations are not persisted across processes.
There is no network listener, cross-user service or arbitrary guest-file loader.

## Commands

| Command | Behavior |
|---|---|
| `create NAME [PAYLOAD [RAM_KIB [DEADLINE_MS]]]` | Reserve a named VM in created state; defaults: smoke, 1024 KiB, 2000 ms |
| `configure NAME [PAYLOAD [RAM_KIB [DEADLINE_MS]]]` | Initialize a created/stopped VM; omitted fields retain its configuration |
| `start NAME` | Execute a ready VM, or restart a stopped VM with fresh backend/memory |
| `wait NAME` | Wait for terminal state and emit its final result; created/ready state is an error |
| `stop NAME` | Repeated cancellation until execution ends, followed by cleanup/join; repeated stop is harmless |
| `inspect NAME` | Emit a synchronized configuration/state/result snapshot |
| `list` | Emit a name-sorted array of VM snapshots |
| `delete NAME` | Stop/join the VM and remove its reservation |
| `help` | Show command syntax |
| `quit` | Stop/join every remaining VM and exit |

Names use 1..32 ASCII letters/digits/underscore/dot/hyphen and start with a
letter/digit. RAM is an integer number of KiB, page-aligned, 64..16384 KiB.
Deadlines are 1..60000 ms. Numbers reject signs, suffixes and overflow. There
are at most eight VM reservations and 128 MiB total reserved guest RAM, including
created/stopped/failed entries until deletion. A name cannot change during
configuration. Configuration is rejected in ready/running/stopping/failed state.
Failed VMs must be deleted and recreated to run again.

Commands have at most five tokens and 4096 bytes per line; oversized lines are
drained and rejected. Blank lines and lines whose first token begins with `#`
are ignored. Quoted command arguments and inline comments are unsupported;
VM names and built-in payload IDs do not need quoting. A script file path with
spaces is supported through normal shell argument quoting. UTF-8 BOM at the
start of a script is accepted.

## Example

Save as `demo.txt`:

```text
create demo
configure demo
start demo
wait demo
inspect demo
delete demo
quit
```

Run from the repository:

```powershell
./build/Release/hybrid_vmm.exe --script ./demo.txt
```

The final inspect record has `state: stopped`, `outcome: halted`, `rax: 42`, `output_hex: 2a` and
`exit_reason: 8` (WHP halt). Start is asynchronous; a short guest can already be
stopped when the start snapshot is emitted. Host-requested stop is cancellation;
deadline expiry is a failed guest outcome with a diagnostic.

## Output and exit status

Stdout contains one JSON object per event. Snapshots expose name, state, outcome, payload,
RAM bytes, deadline, exit reason, RAX, byte output encoded as hex, diagnostic,
failure stage (`none`, `initialize`, `configure`, `start`, `run`, `stop`,
`worker`, `protocol`, `shutdown`, or `cleanup`),
process ID, final guest data word, memory-fault GPA/access, setup time,
first-output time, useful-workload marker interval, host-observed execution,
teardown, process startup and last control-transaction time in milliseconds.
First-output time is -1 until output was observed. Outcome is `null` before a
terminal result, then `halted`, `canceled`, or `failed`. List contains a `vms` array. Shutdown emits a final
snapshot for each remaining VM, then a quit/eof event.

Command errors produce `event: error` and the loop continues. Once an error or
failed VM has been observed, process status remains unsuccessful even if later
commands succeed. Cleanup failures remain visible. Fatal invocation/file errors
produce a fatal event.

Stderr carries bounded host-only JSON diagnostic and process health records;
see the [diagnostic schema](diagnostic-schema.md). Preserve both streams when
investigating a failure. Stderr diagnostics do not include guest output.

| Exit code | Meaning |
|---|---|
| 0 | Requested commands and cleanup succeeded |
| 1 | A command, guest run or cleanup failed |
| 2 | Invalid invocation or fatal input/file error |

The CLI tests invoke the real executable and WHP backend, exercise numeric/name
validation, duplicates, count/RAM caps, restart, deadline, comments, EOF/quit with
an executing loop and file paths with spaces. They run under a CTest timeout.

Payload names include `smoke`, `memory`, `loop`, `benchmark`, `console-burst`
and the negative I/O/memory cases documented in [guest execution](guest-execution.md).
`benchmark` runs a fixed 100,000,000-step integer workload and emits two marker
bytes; `console-burst` emits 4,096 bytes. The dedicated
[benchmark tool](results/benchmark-report.md) collects reproducible samples.
`--worker` is an internal pipe protocol entry point and is not a user CLI mode.
