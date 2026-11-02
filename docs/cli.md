# CLI reference

`hybrid_vmm.exe` is the Atlas supervisor. It reads commands, manages up to eight
VMs (each in its own worker process), prints one JSON object per event on
standard output and writes host diagnostics on standard error. Behaviour on this
page is implemented in [`src/main.cpp`](../src/main.cpp) and
[`src/config.cpp`](../src/config.cpp) and exercised by the `cli` test
([`tests/cli-tests.ps1`](../tests/cli-tests.ps1)).

VM configurations and results exist only for the life of the supervisor process.
There is no network listener, remote interface or guest-image loader.

## Invocation

| Invocation | Behaviour |
|---|---|
| `hybrid_vmm.exe` | Read commands from standard input until `quit` or end of input |
| `hybrid_vmm.exe --script PATH` | Read commands from a file |
| `hybrid_vmm.exe --help` | Print a `help` event and exit 0 |
| `hybrid_vmm.exe --worker` | Internal worker mode used by the supervisor; not for direct use |

Any other arguments print a `fatal` event and exit 2.

## Input rules

- One command per line, words separated by whitespace, at most five words and
  4,096 bytes per line. A longer line is consumed and rejected.
- Blank lines and lines whose first word starts with `#` are ignored. Inline
  comments and quoted arguments are not supported.
- A UTF-8 byte-order mark at the start of the first line is ignored.
- Numbers are unsigned decimal integers; signs, suffixes and values that
  overflow are rejected.

## Commands

| Command | Effect | Event |
|---|---|---|
| `create NAME [PAYLOAD [RAM_KIB [DEADLINE_MS]]]` | Validate, check admission, start a worker process and initialize it. Defaults: `smoke`, 1024 KiB, 2000 ms. | `create` (state `created`) |
| `configure NAME [PAYLOAD [RAM_KIB [DEADLINE_MS]]]` | Set up the WHP partition and load the payload. Omitted fields keep their current values; the name cannot change. Allowed in `created` or `stopped`. | `configure` (state `ready`) |
| `start NAME` | Run the guest. Allowed in `ready` or `stopped`; from `stopped` it starts with fresh memory. Returns immediately. | `start` (often `running`; a short guest may already be `stopped`) |
| `wait NAME` | Block until the VM is `stopped` or `failed`. An error in `created` or `ready`. | `wait` |
| `stop NAME` | Cancel a running guest, wait for it to stop and release its WHP resources. On a `ready` VM it releases the prepared partition and leaves the VM `stopped` with outcome `canceled`; on a VM that is already stopped it has no further effect. | `stop` |
| `inspect NAME` | Report the current state. | `inspect` |
| `list` | Report every VM, sorted by name. | `list` with a `vms` array |
| `delete NAME` | Stop the VM, shut down its worker and remove the reservation. | `delete` |
| `help` | Show command syntax. | `help` |
| `quit` | Shut down every VM and exit. | `shutdown` per VM, then `quit` |

End of input behaves like `quit` but ends with an `eof` event.

## Validation and admission

| Item | Rule |
|---|---|
| Name | 1–32 characters from `A–Z a–z 0–9 _ . -`, starting with a letter or digit; unique within the supervisor |
| Payload | `smoke`, `memory`, `benchmark` or `console-burst` (positive workloads); `loop` and `io-input`, `io-width`, `io-port`, `io-string`, `io-rep`, `io-quota`, `wrong-result`, `write-code`, `execute-data`, `unmapped-read`, `unmapped-write` (fault and cancellation fixtures). See [guest execution](guest-execution.md). |
| RAM | 64–16,384 KiB, a multiple of 4 KiB |
| Deadline | 1–60,000 ms |
| Admission | At most 8 VMs and 128 MiB of configured guest RAM across all reservations. Created, stopped and failed VMs count until they are deleted. |

The guest seed is always 0 when VMs are created through the CLI.

## Failures and how commands are rejected

There are two kinds of rejection:

- **Command errors** — an unknown command, a malformed number, an invalid or
  duplicate name, an unknown VM, an admission limit, or `wait` on a VM that
  never started. The supervisor prints an `error` event and the VM is
  unaffected.
- **Worker rejections and failures** — a lifecycle command the VM's state does not
  allow (for example `start` on a `created` VM, or `configure` on a `ready`,
  `running` or `failed` VM), a malformed or late reply, or a worker that exits.
  The supervisor prints an `error` event, marks the VM `failed` and terminates
  its worker. The VM keeps its reservation until it is deleted.

A guest failure (memory fault, rejected I/O, wrong result, deadline) leaves the
VM `failed` with a diagnostic; delete and recreate it to run again. Each control
exchange with a worker is limited to five seconds, and a VM still not finished
`DEADLINE_MS` + 5 s after `start` is failed with stage `worker`. See
[failure propagation](../ARCHITECTURE.md#failure-propagation-and-diagnostics).

## Output

Standard output carries one JSON object per line. Snapshot events (`create`,
`configure`, `start`, `stop`, `inspect`, `wait`, `delete`, `shutdown`, and each
element of `list`) contain:

| Field | Meaning |
|---|---|
| `name`, `payload`, `ram_bytes`, `deadline_ms` | Configuration |
| `state` | `created`, `ready`, `running`, `stopped` or `failed`. The worker's transient `stopping` state is never printed: the supervisor rejects a reply that reports it |
| `outcome` | `null` until the VM is `stopped` or `failed`; then `halted`, `canceled` or `failed` |
| `worker_pid` | Process ID of the VM's worker |
| `exit_reason` | Last WHP exit reason: 8 halt, 2 I/O port, 1 memory access, 8193 canceled |
| `rax` | Guest RAX at halt |
| `failure_stage` | `none`, `initialize`, `configure`, `start`, `run`, `stop`, `worker`, `protocol`, `shutdown` or `cleanup` |
| `data_word` | 32-bit value at guest address `0x2000` after the run |
| `memory_gpa`, `memory_access` | Faulting guest physical address and access (0 read, 1 write, 2 execute) |
| `output_hex` | Guest console output as hexadecimal |
| `diagnostic` | Reason for a failure or cancellation |
| `setup_ms`, `first_output_ms`, `useful_workload_ms`, `execution_ms`, `teardown_ms` | Guest setup, first output (-1 if none), interval between the first two output bytes, run and teardown times |
| `process_start_ms`, `control_ms` | Worker launch time and duration of the last control exchange |

The `outcome` field was added on 2026-10-30 (commit `642992b`). Executables built
earlier, including the frozen T6 candidate (`4cd75c8`), omit it; use `state`,
`failure_stage` and `diagnostic` with those builds.

Message events: `help` and `error` carry a `message`; `quit` and `eof` report that
all workers stopped; `fatal` reports an invocation or script-open error.

Standard error carries bounded JSON diagnostics (`health`, `vm_failure`,
`command_failure`); see the [diagnostic schema](diagnostic-schema.md). Diagnostics
never contain guest output. Keep both streams when investigating a failure.

## Exit status

| Code | Meaning |
|---|---|
| 0 | No command failed and no VM ended `failed` |
| 1 | At least one `error` event or `failed` VM occurred, including a failure to read input. The status stays 1 even if later commands succeed. |
| 2 | Invalid arguments, or the script file could not be opened |

## Example

```text
create demo
configure demo
start demo
wait demo
delete demo
quit
```

```powershell
.\build\Release\hybrid_vmm.exe --script .\demo.txt
```

The `wait` event for the default `smoke` guest contains
`"state":"stopped"`, `"outcome":"halted"`, `"rax":42`, `"output_hex":"2a"` and
`"exit_reason":8`, and the process exits 0. A host `stop` produces
`outcome: canceled`; an expired deadline produces `state: failed` with the
diagnostic `Execution deadline exceeded`.
