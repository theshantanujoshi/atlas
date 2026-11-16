# Soak analyzer missing-worker evidence gap — 2026-11-15

The release contract requires first- and last-hour resource comparisons for
the supervisor and every surviving worker at each 1/2/4/8-VM plateau. The
analyzer grouped workers found in `resource-samples.jsonl`, but did not require
the number of workers declared in the soak plan. It also skipped a worker
group when either comparison window was absent. Removing one worker's records
could therefore leave gate 4.6 green.

## Reproduction and repair

- A synthetic 24-hour fixture declared one persistent worker and removed its
  samples at the 8-VM plateau. Before the fix, the soak self-test failed with
  `Missing worker samples at one plateau passed the growth gate`.
- The analyzer now requires a positive persistent-worker count in the plan,
  the declared number of distinct workers at every plateau, and both first-
  and last-hour samples for each group. Missing coverage is a gate 4.6
  violation.
- A second tampering case removes only the worker's final-hour samples while
  retaining its earlier records. The corrected analyzer rejects it too.
- The soak harness self-test passed on the frozen candidate after the fix.
  The previous 135-minute run's raw stream was checked read-only and contains
  eight worker identities at each plateau.

The interrupted 24-hour run's plan declared eight persistent workers. Its raw
resource stream is no longer present in this checkout, so the improved
analyzer cannot produce a final verdict for it. A new complete run and the
host-restart drill remain pending.
