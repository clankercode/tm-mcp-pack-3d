# Draw3D performance (spec 08 § Performance budgets)

Lease instance 5, game viewport 1920×1058 (from Draw3D.Project), stadium editor (blank map), static camera, 2026-11-21 09:09. **DEV build** (Openplanet developer mode, DEV plugin build): every figure is a DEV-build measurement. Each scenario: up to 300 settled frames (or 10 s), then Status sampled every 0.25 s over at least 300 game frames (Status.frame.gameFrame) and 30 samples. AS costs are **medians of the per-sample last values** (not the moving means, which carry over between scenarios); the DLL cost is the median and p95 of D3Stats.cpuUsLast. A window shorter than the settle length is flagged.

**GPU time is not measured:** D3Stats.gpuMsLast is always 0 in v1 (spec 03, no timestamp queries). The 'total' column below is CPU only (AS increase + DLL pass); the GPU share is open.

| Scenario | Mode | AS eval µs | AS publish µs | AS render µs | AS total µs | DLL pass µs (median / p95) | Budget | Measured | Result |
|---|---|---|---|---|---|---|---|---|---|
| none | native | 10.0 | 0.0 | 46.0 | 56.0 | 0.8 / 0.8 | ≤ 0.05 ms CPU (AngelScript) | 0.056 ms | FAIL |
| canonical | native | 306.5 | 4157.0 | 223.5 | 4687.0 | 50.2 / 61.7 | ≤ 6.0 ms CPU [v2 ≤ 0.5 ms total] | 4.681 ms | PASS (CPU) |
| mixed512 | native | 11794.0 | 5013.5 | 1315.0 | 18122.5 | 309.4 / 349.2 | ≤ 20 ms CPU [v2 ≤ 2.5 ms total] | 18.376 ms | PASS (CPU) |
| vector | vector | 302.0 | 22.5 | 2467.5 | 2792.0 | 51.2 / 51.2 | ≤ 3.0 ms CPU [v2 ≤ 1.0 ms] | 2.736 ms | PASS |

World vs overlay (canonical, same session): AS+DLL overlay 4737 µs, world 4791 µs, delta +54 µs (+1.1 %) — spec 08: no measurable change (the depth read adds one SRV bind + a 1x load per mark texel; the scene is depth-tested, not cleared).

Window per scenario (game frames, fps, D3Stats counters, budgetSkipped):

- none: 530 game frames in 13.3 s (40 fps); {'drawOpportunities': 523, 'framesDrawn': 0, 'missedOpportunities': 523}; budgetSkipped 0; 30 samples
- canonical: 520 game frames in 13.5 s (39 fps); {'drawOpportunities': 526, 'framesDrawn': 526, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples
- canonical-world: 530 game frames in 13.5 s (39 fps); {'drawOpportunities': 530, 'framesDrawn': 530, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples
- mixed512: 360 game frames in 14.6 s (25 fps); {'drawOpportunities': 360, 'framesDrawn': 360, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples
- vector: 550 game frames in 13.8 s (40 fps); {'drawOpportunities': 0, 'framesDrawn': 0, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples

Raw samples: `docs/evidence/raw/perf/<scenario>.json` (not committed).
