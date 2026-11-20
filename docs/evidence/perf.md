# Draw3D performance (spec 08 § Performance budgets)

Lease instance 5, game viewport 1920×1058 (from Draw3D.Project), stadium editor (blank map), static camera, 2026-11-21 10:38. **DEV build** (Openplanet developer mode, DEV plugin build): every figure is a DEV-build measurement. Each scenario: up to 300 settled frames (or 10 s), then Status sampled every 0.25 s over at least 300 game frames (Status.frame.gameFrame) and 30 samples. AS costs are **medians of the per-sample last values** (not the moving means, which carry over between scenarios); the DLL cost is the median and p95 of D3Stats.cpuUsLast. A window shorter than the settle length is flagged.

**GPU time is not measured:** D3Stats.gpuMsLast is always 0 in v1 (spec 03, no timestamp queries). The 'total' column below is CPU only (AS increase + DLL pass); the GPU share is open.

| Scenario | Mode | AS eval µs | AS publish µs | AS render µs | AS total µs | DLL pass µs (median / p95) | Budget | Measured | Result |
|---|---|---|---|---|---|---|---|---|---|
| none | native | 15.0 | 0.0 | 24.0 | 39.0 | 1.0 / 1.0 | ≤ 0.05 ms CPU (AngelScript) | 0.039 ms | PASS |
| canonical | native | 309.5 | 4202.0 | 248.0 | 4759.5 | 51.9 / 63.8 | ≤ 6.0 ms CPU [v2 ≤ 0.5 ms total] | 4.772 ms | PASS (CPU) |
| mixed512 | native | 11527.0 | 4924.0 | 1449.0 | 17900.0 | 292.9 / 383.4 | ≤ 20 ms CPU [v2 ≤ 2.5 ms total] | 18.154 ms | PASS (CPU) |
| vector | vector | 310.5 | 22.0 | 2462.5 | 2795.0 | 47.4 / 47.4 | ≤ 3.0 ms CPU [v2 ≤ 1.0 ms] | 2.756 ms | PASS |

World vs overlay (canonical, same session): AS+DLL overlay 4811 µs, world 4835 µs, delta +24 µs (+0.5 %) — spec 08: no measurable change (the depth read adds one SRV bind + a 1x load per mark texel; the scene is depth-tested, not cleared).

Window per scenario (game frames, fps, D3Stats counters, budgetSkipped):

- none: 530 game frames in 13.3 s (40 fps); {'drawOpportunities': 525, 'framesDrawn': 0, 'missedOpportunities': 525}; budgetSkipped 0; 30 samples
- canonical: 530 game frames in 13.6 s (39 fps); {'drawOpportunities': 532, 'framesDrawn': 532, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples
- canonical-world: 530 game frames in 13.5 s (39 fps); {'drawOpportunities': 530, 'framesDrawn': 530, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples
- mixed512: 380 game frames in 15.0 s (25 fps); {'drawOpportunities': 386, 'framesDrawn': 386, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples
- vector: 530 game frames in 13.3 s (40 fps); {'drawOpportunities': 0, 'framesDrawn': 0, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples

Raw samples: `docs/evidence/raw/perf/<scenario>.json` (not committed).

Fix round 1 (R90 idle trim, 2026-11-21): the `none` idle path now skips the depth re-resolve and
`D3_SetSceneDepth` when the last submit was empty (nothing to draw). `none` measured **39 µs**
against its 50 µs budget (previous session: 56 µs, disclosed over budget) — no spec 08 amendment
needed. The world-vs-overlay delta in the same session: +24 µs (+0.5 %).
