# Draw3D performance (spec 08 § Performance budgets)

Lease instance 5, game viewport 1920×1058 (from Draw3D.Project), stadium editor (blank map), static camera, 2026-11-20 22:23. **DEV build** (Openplanet developer mode, DEV plugin build): every figure is a DEV-build measurement. Each scenario: up to 300 settled frames (or 10 s), then Status sampled every 0.25 s over at least 300 game frames (Status.frame.gameFrame) and 30 samples. AS costs are **medians of the per-sample last values** (not the moving means, which carry over between scenarios); the DLL cost is the median and p95 of D3Stats.cpuUsLast. A window shorter than the settle length is flagged.

**GPU time is not measured:** D3Stats.gpuMsLast is always 0 in v1 (spec 03, no timestamp queries). The 'total' column below is CPU only (AS increase + DLL pass); the GPU share is open.

| Scenario | Mode | AS eval µs | AS publish µs | AS render µs | AS total µs | DLL pass µs (median / p95) | Budget | Measured | Result |
|---|---|---|---|---|---|---|---|---|---|
| none | vector | 10.0 | 0.0 | 22.0 | 32.0 | 44.9 / 44.9 | ≤ 0.05 ms CPU (AngelScript) | 0.032 ms | PASS |
| canonical | native | 333.0 | 4314.0 | 226.0 | 4873.0 | 61.4 / 111.8 | ≤ 0.5 ms total (CPU + GPU) | 4.902 ms | FAIL |
| mixed512 | native | 12199.5 | 5075.0 | 979.5 | 18254.0 | 262.2 / 344.2 | ≤ 2.5 ms total (CPU + GPU) | 18.484 ms | FAIL |
| vector | vector | 332.0 | 22.0 | 2534.0 | 2888.0 | 43.2 / 43.2 | ≤ 1.0 ms CPU | 2.856 ms | FAIL |

Window per scenario (game frames, fps, D3Stats counters, budgetSkipped):

- none: 534 game frames in 13.4 s (40 fps); {'drawOpportunities': 0, 'framesDrawn': 0, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples
- canonical: 554 game frames in 14.5 s (38 fps); {'drawOpportunities': 554, 'framesDrawn': 554, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples
- mixed512: 404 game frames in 16.2 s (25 fps); {'drawOpportunities': 404, 'framesDrawn': 404, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples
- vector: 530 game frames in 13.4 s (39 fps); {'drawOpportunities': 0, 'framesDrawn': 0, 'missedOpportunities': 0}; budgetSkipped 0; 30 samples

Raw samples: `docs/evidence/raw/perf/<scenario>.json` (not committed).
## Against the amended spec 08 budgets (R76-5)

The table above was generated before spec 08 was amended, so its Budget and Result columns are the original
budgets, which are now the v2 targets. The same measured values against the v1 budgets (`tests/live/perf.py` now
checks these):

| Scenario | Measured (DEV) | v1 budget | v1 result | v2 target |
|---|---|---|---|---|
| none | 0.032 ms | ≤ 0.05 ms CPU (AS) | PASS | ≤ 0.05 ms |
| canonical | 4.902 ms | ≤ 6.0 ms CPU | PASS | ≤ 0.5 ms total |
| mixed512 | 18.484 ms | ≤ 20 ms CPU | PASS | ≤ 2.5 ms total |
| vector | 2.856 ms | ≤ 3.0 ms CPU | PASS | ≤ 1.0 ms |

The v1 budgets are the measured post-fix numbers rounded up (R76: "amend to the measured post-fix numbers"). They
were measured under host load (see below). The canonical budget is 6.0 ms (team-lead ruling: 4.90 ms under load left too thin a margin for a gate).

## After T14b (R76): what changed, what remains

How idle is counted: an idle tick records its own cost as eval and 0 as publish. The full tick that still runs once
a second (~170 µs) falls outside the per-sample medians; amortised, it adds ~3 µs per frame at 60 fps. The `none`
figure is therefore the median per-frame idle cost, with the 1 Hz full tick amortised.

The T14 run (before) and this run (after) were on the same lease setup but **different host load**. This run
had a load average of ~16 on 32 cores, with the other lease instances busy. AS eval is unchanged code, yet it reads
1.3–1.5× higher here (canonical 222 → 333 µs, vector 250 → 332 µs). So compare changes **within one session**;
across sessions, compare only ratios far larger than that drift.

| Scenario | T14 (before) | T14b (after) | Same-session evidence |
|---|---|---|---|
| none | 0.176 ms, FAIL | **0.032 ms, PASS** | Idle short-circuit (R76-1): eval ~10 µs, publish 0. The 22 µs "render" is the vector-mode frame hook with nothing to draw. |
| canonical | 2.85 ms | 4.90 ms | A/B on this lease, minutes apart: publish 5237 µs with the cache off vs 4254 / 4305 µs with it on (−18 %). The follow sphere moves every tick, so its 672-vertex fragment is rebuilt each tick (~3.5 ms of AS at ~0.5 µs/op). A static canonical gathers in ~59 µs and reuses the body. |
| mixed512 | 257 ms (~2.8 fps) | **18.5 ms (25 fps)** | Publish 250,935 → 5075 µs (the cache; nothing animates, so every object hits). What remains is eval (12.2 ms, ~24 µs/object) and the per-object hit check (~7 µs/object). |
| vector | 2.18 ms | 2.86 ms | R76-3 per-kind timers (same session, perf-profile/README.md): path 2886 → 1987 µs, box 441 → 380 µs per frame. The table's rise is the host drift above (eval alone +80 µs). |

Where the remaining time goes, at the measured AS per-op costs (~0.11 µs per statement, ~0.52 µs per loop iteration,
0.5 µs per `Dev::Write`, array set or `Math::Sin`; `perf-profile/bench-l5.txt`):

- **canonical:**
  - eval ~300 µs (5 objects incl. path sampling and the callout).
  - The animated sphere's re-encode, ~3.5 ms.
  - Header, assembly and copy, < 0.1 ms.
  - Meeting 0.5 ms needs the sphere to be moved without rewriting its vertices. That is a per-object transform in
    the DLL, which is v2 (spec 02 § Producer cache).
- **mixed512:**
  - eval ~24 µs per object (take, resolve, classify, state).
  - The cache hit check is ~7 µs per object.
  - 2.5 ms total means ≤ ~5 µs per object for everything, which is a native-descriptor design (v2).
- **vector:**
  - ~100 flattened route spans, each with RouteSpan lerps, a clip, a projection and NanoVG calls.
  - Caps, dash loop and chevrons come on top.
  - ≤ 1 ms needs fewer spans or a native path; out of scope for v1 (R76: one round, no redesign).
