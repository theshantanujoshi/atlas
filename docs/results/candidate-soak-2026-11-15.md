# Candidate soak handoff — 2026-11-15

## Completed 135-minute run on the earlier executable

The [plan](candidate-soak-2026-11-15/plan.json) identifies executable SHA-256
`8a930961ed526cba427d99b945c89053ebfe19ff1c71d7d11a50c3ac327da27d`.
The [result](candidate-soak-2026-11-15/result.json) records 2026-11-15
14:26:10 to 16:41:33 UTC: 135.38 minutes, 176 completed lifecycle batches
across 1, 2, 4 and 8 simultaneous VMs, two fault/cancel drills, two recovery
drills, and 6,390 resource samples. The event stream contains zero unexpected
failure or harness-failure events. Forced supervisor death recovered in 166 ms;
forced worker death recovered in 60 ms.

The [analyzer summary](candidate-soak-2026-11-15/soak-summary.json) passes
gates 4.2, 4.3, 4.4 and 4.6. It records 710 persistent supervisor samples,
private memory between 897,024 and 995,328 bytes, and 101 handles throughout.
Its largest reported first/last-hour median private-memory growth across the
measured supervisor/worker groups is 61,440 bytes; the largest handle growth
is zero. The analyzer reports no resource-growth violations.

The overall result is **incomplete**: gate 4.1 requires 24 continuous hours,
and gate 4.5 requires a measured host-restart drill. Neither occurred in this
run. The result SHA-256 is
`4aead59f11dce07ed08f8e5935c7e3dccb4137009eb4c131b76769d219ba1114`;
the analyzer summary SHA-256 is
`57f62007ce67cf8a8784029682ffb14c2b9417b61c7c5d3d1992bf750b9d9940`.
This run used the earlier executable and cannot qualify the later halt-RIP
fixes.

## New 24-hour run on the corrected executable

The guarded [handoff log](candidate-soak-backend-rip-launch-2026-11-15.log)
records the earlier soak process exiting at 16:41:35 UTC and the start of a
1440-minute run on a separately frozen executable with SHA-256
`926bfd7f1cfbaf8a665eef02097e98213b61d843f2d0ce29d3eadb77c7ed00b7`.
The new [plan](candidate-soak-backend-rip-2026-11-15/plan.json) has run ID
`c43698b85eac4d35964eb9e721eea098` and start time 16:41:36 UTC. Its
first 1/2/4/8-VM batches passed, its resource stream is growing, and its
`run-soak.ps1` process (PID 28244, child of the handoff process PID 42152)
was live when checked after the first cycle. These facts establish a start,
not a completed soak or a passed gate.

The new run does not perform a host restart. Its result and analyzer verdict
must be inspected after it finishes; the host-restart and second-host gates
remain independently open.

## Status correction — 2026-11-16

The run did not finish. A host power-off interrupted it after about 6.1 hours.
The current checkout retains only its plan; the event and resource streams and
`result.json` are absent. A second run reportedly started on 2026-11-16, but
its process and evidence directory are also absent after a later host reboot.
Neither attempt proves the 24-hour or host-restart gate. The earlier 135-minute
run above remains the only completed soak result retained here.
