---
name: Bug report
about: A defect in Atlas behaviour
title: ''
labels: ''
assignees: ''
---

<!--
If this is a security issue, do not open a public issue. Follow security.md and
use GitHub's private vulnerability reporting instead.
-->

## What happened

<!-- The observed behaviour. Include the exact output, not a paraphrase. -->

## What you expected

<!-- Why the observed behaviour is wrong, or which documented contract it breaks. -->

## Steps to reproduce

```
<command or input sequence>
```

## Environment

- Atlas commit SHA or executable SHA-256:
- Windows version and build:
- CPU:
- WHP available? (`pwsh -NoProfile -File tools/probe-whp.ps1 -ProbePartition` output):
- Compiler and CMake versions:

## Which area

- [ ] Supervisor / CLI (`src/main.cpp`)
- [ ] Supervisor–worker protocol (`src/wire.cpp`, `src/worker_vm.cpp`)
- [ ] Worker transport, process or job lifetime (`src/worker_transport.cpp`)
- [ ] VM lifecycle, deadline or cancellation (`src/vm.cpp`)
- [ ] WHP backend, guest memory or exit handling (`src/backend.cpp`)
- [ ] Built-in guest payloads (`src/payload.cpp`)
- [ ] Diagnostics output
- [ ] Tooling or test harness
- [ ] Documentation (use the documentation issue template instead)

## Additional context

<!--
Relevant diagnostics (stderr JSON lines), the affected VM name and worker PID,
and anything that distinguishes this from a guest-payload fault.
-->
