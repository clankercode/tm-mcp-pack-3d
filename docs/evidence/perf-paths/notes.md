# Perf step 1: animated paths stop re-encoding every stroke (2026-11-23)

- **Lease:** l6-1795368720, instance 6, port 30600, nested KWin 1920×1058.
- **Map:** School #01 (uid `vqxvpntW8rkSOgOfJwsTaH3_Jrj`), opened in the map editor; nothing was saved. The uid
  is checked before and after every run.
- **Bench:** `tests/live/perf_paths.py`. It draws `--paths` screen-stroke paths of N points: a 60 × 30 m wavy loop
  on the road, no smoothing, width 6 px, halo, a moving dash (2 m on, 1.5 m off, 8 m/s) and a 3 s reveal. The
  6 s samples are taken after the reveal finishes, so the dash is flowing on every tick.
  - **Static:** the camera holds still.
  - **Orbit:** a smooth in-game `AnimateEditorCamera` orbit at 30°/s; the game animates the camera itself. The run
    aborts if the animation stopped before the sample ended. "anim fps" is the animation's own frame count over
    its elapsed time.
- **Values:** medians of Status.frame `publishUs` (tessellate + encode + submit) and fps (game frames per wall
  second). All rows were drawn by the native renderer (the `framesDrawn` deltas are in the JSON).

## Before vs after, 3 paths (before = HEAD cdc269b, after = this change)

| N points × 3 | before publish | before fps static / orbit | after publish | after fps static / orbit |
|---|---|---|---|---|
| 40 | 3.6 ms | 65 / 69 | 1.1 ms | 81 / 73 |
| 300 | 19.4 ms | 31 / 31 | 1.2 ms | 73 / 73 |
| 600 | 38.0 ms | 20 / 20 | 1.3 ms | 72 / 67 |
| 1000 | 58.0 ms | 14 / 3 | 1.4 ms | 44 / 38 * |

Re-bench after the review fixes (`after-r2.json`, 3 paths): N=300 publish 1.04 / 1.19 ms, 89 / 82 fps; N=1000
publish 1.30 / 1.36 ms, 85 / 82 fps (static / orbit), at load average ~49. The slower 3 × 1000 row above was contention.

6 paths (Max's multi-path shot), after: N=300 publish 1.8 ms, 75 / 68 fps; N=1000 publish 2.4 ms, 65 / 75 fps.
Control (6 × 1000 points, no dash, no reveal): 1.3–1.4 ms, 68 / 84 fps. Empty scene: 0 ms, ~106 fps static, ~97 fps orbiting.
`superseded/` holds early runs made with a Python-driven SetEditorCamera orbit and a 60 s mid-reveal variant. They
are not comparable: the orbit was jerky and added socket load, and the mid-reveal run's cost depends on how much
of the path was revealed.

\* **fps on this host is not a clean signal.** The host load average was 34–49 throughout (other sessions' jobs).
The 3 × 1000 after row (38–44 fps) ran slower than the 6 × 1000 row right after it (65–75 fps) at the same ~1.4–2.4 ms
publish. The producer cannot cause that; contention can. `publishUs` is the stable measure: before, it grew
~18.5 µs per point per path; after, it is roughly flat in N (1.1–1.4 ms for 3 paths, 1.8–2.4 ms for 6).

## What changed

Before, every tick a path's dash phase or reveal changed, its cache fragment missed and every stroke was
re-tessellated and re-encoded. A camera move dropped every fragment.

A screen-style path without chevrons is now "sliceable" (`PacketCache.as`):
- **Base, encoded once:** each stroke layer (halo, core) is encoded over the whole route. The fragment key leaves
  out reveal, dash phase, depth, centre and camera.
- **Each tick:** the first and last record of each layer is re-encoded (partial span, caps, NewLayer/Join flags),
  along with the 16-byte dash record (phase). The interior records are spliced from the base unchanged.
- **Camera moves:** sliceable fragments survive and re-check only their caps. Chevron paths, tubes, boxes,
  spheres and rings rebuild as before.
- **Change detection:** a per-fragment input key (lo, hi, loop, caps, phase) decides whether the slice bytes
  changed, which gates whole-body reuse.

## Correctness

- **Oracle:** the bytes equal a fresh `Build` + `Encode` on every tick (`CachePair.Same`).
- **New test, `Cache_PathSliceReusesAcrossRevealDashCamera`:**
  - Covers an open 200-point path (halo, dash, round/arrow caps) and a closed 50-point path (reveal from the
    end, dot caps).
  - Reveal values: 0.3 → 1.0 (the loop closes), 0.2, and 0 then back.
  - Also covers dash-phase-only ticks (they must rewrite the body), an unchanged tick (reuses the body), a camera
    move with a turn (only the box rebuilds), and an alpha fade (only that path rebuilds).
- **Contract change:** `Cache_MatchesFreshEncode` now expects the one sliceable path in its variety scene to
  survive a camera move.
- **Results:** suite 264 passed / 0 failed before the review, 265 / 0 after; openplanet-lsp 0 errors/warnings.
- **Found live, fixed, and now pinned by a test:** the first version compared slice bytes as AngelScript strings.
  The live dash froze, because the body was reused while the phase moved. The slice now keys on its inputs.
- **Visual check:** a 1000-point path, mid-reveal, with the dash flowing, captured 0.5 s apart. The reveal grows
  and the dashes move.

## Independent review (gpt-sol, source-only)

The review verified the slice derivation span by span against `ScreenLayer` and the key's completeness. Verdict: ship
after fixes.
- **Medium, fixed:** an empty slice (reveal 0) kept the previous inputs, so a return to exactly the same reveal
  skipped its re-encode and the packet came out short (one dropped frame; today's monotonic reveal clock cannot
  reach it). The fast path now requires a non-empty slice. Ticks 29–30 pin it: with the guard removed the suite
  fails there (`packet length fresh 5584 vs cached 0`).
- **Low, done:**
  - The camera's cap flip is now asserted. Facing → turned away → facing, each move giving 1 miss (the box)
    and 2 changed slices.
  - The route is computed once per hit per tick: `SliceCounts` hands it to `Slice`.
  - The base's memory ceiling is documented on `BuildSliceBase`.
  - Reveals landing exactly on knots are pinned by a new test, `Cache_PathSliceKnotBoundaries`: spans 1/2/3,
    from the start and from the end.
- **Suite:** 265 passed / 0 failed; openplanet-lsp 0 errors/warnings.

## Status counters added

`Status.frame.cacheHits`, `cacheMisses`, `reusedBodies` and `slicesChanged` (the last tick's). A regression shows
up as "misses every tick" rather than as a bare publishUs.
