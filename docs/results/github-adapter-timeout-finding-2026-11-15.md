# GitHub adapter supervisor-reply timeout — 2026-11-15

The Atlas-facing adapter serialized supervisor commands with a semaphore, but
released that semaphore when a `ReadLineAsync` response wait timed out. The
asynchronous read remained pending on the same stdout stream. The supervisor
process remained alive, so a later command could be written without a reliable
command-to-reply boundary.

## Reproduction and repair

- A regression fixture starts a child that accepts a command and delays its
  JSON reply beyond the adapter's 100 ms bound. Before the fix, the unit suite
  failed: `the timed-out supervisor remained alive with a pending reply`.
- The timeout now has a typed `TimeoutException`. Before releasing the command
  lock, the adapter marks that supervisor channel retired and stops the process
  tree. Later commands against the same object are rejected even if process
  termination fails or is delayed.
- The strengthened regression also attempts a second command and verifies it
  is refused because the channel was retired.
- Final verification passed: GitHub integration unit suite 114/114, live
  named-pipe pipeline 37/37. The pipeline includes supervisor-loss and restart
  recovery cases.

This repair changes only the PowerShell adapter. It does not change the frozen
C++ executable under the active 24-hour soak. Independent security review is
still required by the release contract.
