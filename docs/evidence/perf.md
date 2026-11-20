# Draw3D performance (spec 08 § Performance budgets)

Lease instance 5, 1920×1080 window, stadium editor (blank map), 2026-11-20 15:40. Each scenario: 300 settled frames, then Status sampled every 0.25 s over at least 300 more frames. AS costs are Status.frame means (~300 samples); the DLL cost is the median and p95 of D3Stats.cpuUsLast over the samples.

**GPU time is not measured:** D3Stats.gpuMsLast is always 0 in v1 (spec 03, no timestamp queries). The 'total' column below is CPU only (AS increase + DLL pass); the GPU share is open.

| Scenario | Mode | AS eval µs | AS publish µs | AS render µs | AS total µs | DLL pass µs (median / p95) | Budget | Measured | Result |
|---|---|---|---|---|---|---|---|---|---|
| none | native | 35.3 | 124.7 | 15.8 | 175.8 | 0.9 / 0.9 | ≤ 0.05 ms CPU (AngelScript) | 0.176 ms | FAIL |
| canonical | native | 221.8 | 2637.5 | 136.0 | 2995.2 | 34.8 / 41.8 | ≤ 0.5 ms total (CPU + GPU) | 2.854 ms | FAIL |
| mixed512 | native | 5532.8 | 250935.0 | 566.0 | 257033.9 | 178.8 / 248.6 | ≤ 2.5 ms total (CPU + GPU) | 257.037 ms | FAIL |
| vector | vector | 249.6 | 18.7 | 2086.9 | 2355.3 | 31.9 / 31.9 | ≤ 1.0 ms CPU | 2.180 ms | FAIL |

Counters per window (draw opportunities / frames drawn / missed), budgetSkipped:

- none: {'drawOpportunities': 496, 'framesDrawn': 0, 'missedOpportunities': 496}, budgetSkipped 0, 30 samples over 12.4 s
- canonical: {'drawOpportunities': 474, 'framesDrawn': 474, 'missedOpportunities': 0}, budgetSkipped 0, 30 samples over 11.9 s
- mixed512: {'drawOpportunities': 258, 'framesDrawn': 258, 'missedOpportunities': 0}, budgetSkipped 0, 59 samples over 90.9 s
- vector: {'drawOpportunities': 0, 'framesDrawn': 0, 'missedOpportunities': 0}, budgetSkipped 0, 209 samples over 93.0 s

Raw samples: `docs/evidence/raw/perf/<scenario>.json` (not committed).

## Result: FAIL — product performance failure (stop and report)

All four budgets are missed. Per-sample *last* values (not the means) confirm the table:

| Scenario | AS eval µs (median) | AS publish µs (median) | AS render µs (median) | Packet | Game frame rate in the window |
|---|---|---|---|---|---|
| none | 34.5 | 119.5 | 16.0 | 160 B (header only) | ~40 fps |
| canonical | 226 | 2999 | 143.5 | 22.7 KB: 672 solid, 36 translucent, 178 strokes | ~40 fps |
| mixed512 | 6984 | 324763 | 679 | 2.5 MB: 84000 solid, 4464 translucent, 16076 strokes | **~2.8 fps** (258 frames in 91 s) |
| vector | 239 | 18 | 1980 | — (NanoVG) | — |

Where the time goes (code reading, `src/Packet.as` / `src/Tessellate.as`):

- **Publish = tessellate + encode, every tick, from scratch.** `Tessellator.Build` regenerates every vertex each
  tick (arrays reset, `InsertLast` per vertex), although spec 02 makes path tessellation camera-independent and
  cacheable. `PacketWriter.Encode` then issues one `Dev::Write` per field: 3 per solid vertex, 2 per translucent
  vertex, 9 per stroke, so mixed512 is ~400 K `Dev::Write` calls per tick on top of the tessellation.
- **No-scene cost.** With no scene, the publish loop still builds a snapshot and runs `PublishTick` each tick
  (~155 µs eval + publish), against spec 01 ("with nothing to draw, the pipeline does no work") and the 0.05 ms
  budget.
- **Vector.** `RenderVector` + callouts cost ~2 ms per frame for the canonical example (budget 1 ms).

Not fixable inside T14's files: the remedies are producer-design changes owned by the AS renderer lane (cache
tessellation per object revision and camera-independent parts; encode with bulk copies, e.g. a `MemoryBuffer`
built once per change and copied with one write; skip snapshot/publish entirely when nothing is visible; profile
the vector path). Recorded as a product failure for team-lead; the budgets are not relaxed here.
