# Atlas Supervisor-Worker Wire Protocol (Version 3)

## 1. Overview

Atlas uses an internal binary wire protocol over private, inherited anonymous pipes to communicate between the supervisor process and individual virtual-machine worker processes.

- **Current Version:** `3`
- **Magic Value:** `0x31505648` (ASCII `"HVP1"` in little-endian)
- **Framing:** Strict length-prefixed binary frames; little-endian integers
- **Transport:** Inherited Win32 anonymous pipes (stdin/stdout of worker)
- **Concurrency:** Strictly synchronous, serialized request-reply (one active transaction per worker)
- **Transaction Timeout:** 5,000 ms supervisor deadline per transaction

Neither raw C++ pointers, virtual addresses, nor Win32 handles are transmitted over the wire.

---

## 2. Protocol Boundaries & Limits

| Parameter | Limit | Enforcement Point |
|---|---|---|
| Request Header | 16 bytes | `wire::decode_header` |
| Maximum Request Body | 4,096 bytes (`wire::request_limit`) | Checked prior to transmission and on reception |
| Maximum Reply Body | 262,144 bytes (256 KiB; `wire::reply_limit`) | Checked prior to transmission and on reception |
| String Length | Bounded per field (max 4,096 bytes) | `Writer::text` / `Reader::text` |
| Maximum Diagnostics | 4,096 bytes | Truncated to 512 bytes in host stderr emitter |
| Maximum Guest Output | 65,536 bytes | Enforced in `src/backend.cpp` port 0xE9 exit loop |

Any frame violating magic, version, maximum size, or containing trailing garbage bytes immediately fails the transaction and terminates the worker.

---

## 3. Frame Header

Every request and reply starts with a 16-byte fixed-size header:

```text
 0                   1                   2                   3
 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                      Magic (0x31505648)                       |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                        Version (0x03)                         |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                            Command                            |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|                           Body Size                           |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

| Offset | Field | Type | Description |
|---|---|---|---|
| 0x00 | `magic` | `uint32_t` | Constant `0x31505648` (`"HVP1"`). |
| 0x04 | `version` | `uint32_t` | Constant `3`. |
| 0x08 | `command` | `uint32_t` | Command identifier (`wire::Command`). |
| 0x0C | `body_size` | `uint32_t` | Length of payload body following header in bytes. |

---

## 4. Commands (`wire::Command`)

| Opcode | Command Name | Body Payload | Description |
|---|---|---|---|
| `1` | `initialize` | `VmConfig` | Allocates worker resources, validates initial configuration. |
| `2` | `configure` | `VmConfig` | Sets up WHP partition, initializes memory, loads guest payload. |
| `3` | `start` | None (0 bytes) | Launches the asynchronous guest execution thread. |
| `4` | `stop` | None (0 bytes) | Requests cancellation and joins execution thread. |
| `5` | `inspect` | None (0 bytes) | Requests instantaneous VM snapshot and diagnostics. |
| `6` | `shutdown` | None (0 bytes) | Performs clean teardown and instructs worker to exit. |

---

## 5. Body Encodings

### 5.1 Configuration Payload (`VmConfig`)
Sent with `initialize` and `configure`:

```text
[uint32] name_length
[bytes]  name_utf8
[uint32] payload_length
[bytes]  payload_utf8
[uint64] ram_kib
[uint64] deadline_ms
[uint64] guest_seed
```

### 5.2 Reply Frame
Sent by worker in response to all commands:

```text
[uint8]  accepted (0 = rejected, 1 = accepted)
[uint32] name_length
[bytes]  name_utf8
[uint32] state (VmState enum)
[uint32] outcome (VmOutcome enum: 0=none/null, 1=halted, 2=canceled, 3=failed)
[uint32] payload_length
[bytes]  payload_utf8
[uint64] ram_bytes
[uint64] deadline_ms
[uint32] exit_reason (WHP exit reason code)
[uint64] rax (Final guest RAX register)
[uint32] output_hex_length
[bytes]  output_hex_ascii
[uint32] diagnostic_length
[bytes]  diagnostic_utf8
[uint32] failure_stage (FailureStage enum)
[uint64] worker_pid
[uint32] final_data_word
[uint64] fault_gpa
[uint32] fault_access
[uint64] setup_ms (double bit_cast)
[uint64] first_output_ms (double bit_cast)
[uint64] useful_workload_ms (double bit_cast)
[uint64] execution_ms (double bit_cast)
[uint64] teardown_ms (double bit_cast)
[uint64] process_start_ms (double bit_cast)
[uint64] control_transaction_ms (double bit_cast)
[uint32] error_string_length
[bytes]  error_string_utf8
```

---

## 6. Failure Stages (`FailureStage`)

Version 3 introduced explicit, validated failure stages in snapshots:

| Code | Stage Identifier | Meaning |
|---|---|---|
| `0` | `none` | Clean execution without failure. |
| `1` | `initialize` | Failure during worker process initialization. |
| `2` | `configure` | Failure creating WHP partition or mapping memory. |
| `3` | `start` | Failure launching guest worker execution thread. |
| `4` | `run` | Guest instruction execution failure, unmapped GPA, or deadline. |
| `5` | `stop` | Failure during guest cancellation or join. |
| `6` | `worker` | Child process crash, abnormal termination, or exit. |
| `7` | `protocol` | Malformed wire frame, version mismatch, or framing error. |
| `8` | `shutdown` | Failure during worker shutdown sequence. |
| `9` | `cleanup` | Failure freeing backing memory or closing partition handle. |

---

## 7. Security and Process Lifetime

1. **Anonymous Pipes Only:** Communication uses non-inheritable write ends and restricted inherited read ends created by `CreatePipe`.
2. **Job Object Binding:** The worker process is created suspended and assigned to an owned Windows Job Object with `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` before thread resumption.
3. **Sticky Failure:** A worker reporting a failure transition or experiencing an IPC timeout is marked failed; the supervisor terminates the job object and requires deletion of the reservation.
