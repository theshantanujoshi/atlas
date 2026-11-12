# Supervisor–worker wire protocol

**Status:** Implemented. This page describes protocol version 3 as implemented in
[`src/wire.cpp`](../src/wire.cpp), [`include/hybrid/wire.hpp`](../include/hybrid/wire.hpp),
[`src/worker_server.cpp`](../src/worker_server.cpp),
[`src/worker_transport.cpp`](../src/worker_transport.cpp) and
[`src/worker_vm.cpp`](../src/worker_vm.cpp). Byte-level fixtures are in
[`tests/wire_tests.cpp`](../tests/wire_tests.cpp); mutation coverage is in
[`tests/wire_fuzz.cpp`](../tests/wire_fuzz.cpp).

The protocol is private to one build. Workers are always `hybrid_vmm.exe
--worker`, started from the directory of the supervising executable, which is
either `hybrid_vmm.exe` (the CLI) or `hybrid_benchmark.exe`. Both sides come
from the same build, so there is no version negotiation and no compatibility
guarantee across builds. Any frame with another magic value or version is
rejected.

## Transport

- The supervisor creates two anonymous pipes (`CreatePipe`, 65,536-byte buffer)
  per worker. The worker reads requests from its standard input and writes
  replies to its standard output. Its standard error is a duplicate of the
  supervisor's standard error (or the `NUL` device when the supervisor has
  none) and carries only [host diagnostics](diagnostic-schema.md).
- Only those three handles are inheritable by the worker
  (`PROC_THREAD_ATTRIBUTE_HANDLE_LIST`); the supervisor's own pipe ends are
  marked non-inheritable. See [process creation](../architecture.md#worker-launch-and-job-ownership).
- Exchanges are strictly serialized: the supervisor holds a per-VM mutex, writes
  one request frame, and reads exactly one reply frame. There is no pipelining,
  no asynchronous notification and no message from the worker without a request.
- No pointer, host address or Windows handle crosses the pipe. The worker PID in
  a snapshot is filled in by the supervisor from its own process handle; it is
  not a wire field.

## Frame format

Every request and reply is a 16-byte header followed by a body. All integers are
little-endian. Text fields are a `u32` byte count followed by that many bytes
(no terminator). Times are IEEE-754 `double` values carried as their raw 64-bit
pattern.

| Offset | Field | Type | Value |
|---:|---|---|---|
| 0 | `magic` | `u32` | `0x31505648` (bytes `48 56 50 31`, ASCII `HVP1`) |
| 4 | `version` | `u32` | `3` |
| 8 | `command` | `u32` | 1–6, see below |
| 12 | `body_size` | `u32` | Length of the body that follows |

`decode_header` rejects a header that is not exactly 16 bytes, has the wrong
magic or version, carries a command outside 1–6, or announces a body larger than
the reader's bound. The reader then reads exactly `body_size` bytes.

| Bound | Value | Applies to |
|---|---:|---|
| `wire::request_limit` | 4,096 bytes | Request bodies (checked by the sender and by the worker) |
| `wire::reply_limit` | 262,144 bytes | Reply bodies (checked by the worker and by the supervisor) |

## Commands

The reply to a command carries the same command value in its header; the
supervisor treats any other value as a protocol failure.

| Value | Command | Request body | Worker action |
|---:|---|---|---|
| 1 | `initialize` | Configuration | Construct the worker's `Vm` (state `created`). Must be the first frame; a second `initialize` is rejected. |
| 2 | `configure` | Configuration | `Vm::configure`: create the WHP backend, map memory, load the payload (state `ready`). |
| 3 | `start` | Empty | `Vm::start`: start the run thread and deadline watchdog (state `running`, or already terminal for a very short guest). |
| 4 | `stop` | Empty | `Vm::stop`: cancel and join execution, close the backend. |
| 5 | `inspect` | Empty | No action; return the current snapshot. |
| 6 | `shutdown` | Empty | `Vm::stop`, reply, then exit the worker process. |

A command that is not `initialize` or `configure` must have an empty body.

## Configuration body

Sent with `initialize` and `configure`. The encoder and decoder both apply
[`validate_config`](../src/config.cpp), so an invalid configuration can be
neither sent nor accepted.

| Field | Encoding | Constraint |
|---|---|---|
| `name` | text, at most 32 bytes | 1–32 of `A–Z a–z 0–9 _ . -`, first character a letter or digit |
| `payload` | text, at most 64 bytes | One of the built-in payload names in [`src/payload.cpp`](../src/payload.cpp) |
| `ram_bytes` | `u64` | 65,536–16,777,216, multiple of 4,096 |
| `deadline_ms` | `u32` | 1–60,000 |
| `seed` | `u32` | Any value; initial data word for most payloads |

## Reply body

| # | Field | Encoding | Notes |
|---:|---|---|---|
| 1 | `status` | `u32` | `1` accepted, `0` rejected; any other value is invalid |
| 2 | configuration | as above | Must match the supervisor's view of the VM |
| 3 | `state` | `u32` | `created` 0, `ready` 1, `running` 2, `stopping` 3, `stopped` 4, `failed` 5 |
| 4 | `outcome` | `u32` | `halted` 0, `canceled` 1, `failed` 2 |
| 5 | `failure_stage` | `u32` | 0–9, see [failure stages](#failure-stages) |
| 6 | `exit_reason` | `u32` | Last `WHV_RUN_VP_EXIT_REASON` value |
| 7 | `rax` | `u64` | Guest RAX at halt |
| 8 | `rip` | `u64` | Guest RIP at the last exit |
| 9 | `memory_gpa` | `u64` | Faulting GPA for a memory-access exit |
| 10 | `memory_access` | `u32` | 0 read, 1 write, 2 execute |
| 11 | `exits` | `u64` | Number of guest exits in the run, including the final one |
| 12 | `data_word` | `u32` | 32-bit value at GPA `0x2000` after the run |
| 13–19 | timings | 7 × `double` | `setup_ms`, `first_output_ms`, `useful_workload_ms`, `execution_ms`, `teardown_ms`, `process_start_ms`, `control_ms`; the worker sends 0 for the last two and the supervisor fills them in from its own measurements |
| 20 | `output` | text, at most 65,536 bytes | Raw guest console bytes |
| 21 | `diagnostic` | text, at most 4,096 bytes | Result diagnostic; the worker truncates it to 4,096 bytes |
| 22 | `error` | text, at most 4,096 bytes | Rejection reason; empty exactly when `status` is 1 |

Every timing must be finite and non-negative, except that `first_output_ms` may
be `-1` (no output observed). `decode_reply` also rejects:

- an enum value outside its range;
- `stopped` with outcome `failed`, `failed` with any other outcome, or a
  non-terminal state (`created`, `ready`, `running`, `stopping`) with an outcome
  other than `failed` (the "no result" value);
- a status that disagrees with the presence of an error string;
- truncated fields or trailing bytes.

### Failure stages

| Value | Stage | Typical source |
|---:|---|---|
| 0 | `none` | No failure recorded |
| 1 | `initialize` | Worker launch or `initialize` rejected |
| 2 | `configure` | Configuration rejected or WHP backend setup failed |
| 3 | `start` | Start rejected or execution threads could not start |
| 4 | `run` | Guest fault, rejected exit, wrong result, or deadline exceeded |
| 5 | `stop` | Cancellation failed |
| 6 | `worker` | Worker process exited or exceeded its execution bound |
| 7 | `protocol` | Malformed, mismatched or untimely reply |
| 8 | `shutdown` | Shutdown rejected or worker did not exit cleanly |
| 9 | `cleanup` | WHP or memory cleanup reported an error |

## Worker behaviour

[`worker_main`](../src/worker_server.cpp) requires its standard input and output
to be pipes and then loops over request frames:

- A frame before `initialize`, an unexpected body, or any framing or decoding
  error is a protocol error: the worker writes a `vm_failure`/`protocol`
  diagnostic and exits with code 2 without replying.
- A command that the `Vm` rejects (for example `start` in the wrong state)
  produces a reply with status 0 and the exception text as `error`.
- After the reply to `shutdown`, the worker exits with code 0 if the command
  was accepted and 1 otherwise. A clean end of input also exits with code 0.

## Supervisor validation

[`WorkerVm::Impl::exchange`](../src/worker_vm.cpp) treats the worker as untrusted
input. Each exchange must complete within **five seconds**; the reader polls the
pipe, detects worker exit, and drains any reply bytes written just before exit.
The reply must:

1. echo the request's command and the VM's name;
2. carry the expected configuration (the one just sent, for `configure`);
3. be accepted;
4. report a state that is legal for the command and a legal continuation of the
   previous state (for example, no return from `stopped` to `running`, and no
   transient `stopping` state in a reply);
5. keep a `stopped` result unchanged when a later non-`start` reply also reports
   `stopped`;
6. report no result fields for a non-terminal state, and a stage and diagnostic
   for a failed state;
7. report a canceled result only after a `stop` or `shutdown` command; and
8. for a `halted` result, match the payload's expected RAX, console output,
   final data word and exit count exactly, and only for payloads that are
   expected to halt successfully (`smoke`, `memory`, `benchmark`,
   `console-burst`).

Any violation, a timeout, a rejected command, a closed pipe or an exited worker
marks the VM `failed` with stage `protocol`, `worker` or the command's stage,
terminates the worker through its job object, and makes the VM unusable until it
is deleted. The supervisor also fails a VM that remains non-terminal longer than
its `deadline_ms` plus five seconds after `start`.

## Version history

Only version 3 is implemented. The current repository does not record the
layouts of earlier versions; version 3 added the bounded failure-stage field to
results.
