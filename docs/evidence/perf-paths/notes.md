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

# Perf step 2: chevron paths (2026-11-23, lease l6-1795379405, School #01 editor, smooth orbit)

Same bench with `--chevron` (chevron dash 1.5 on / 2.5 off at 6 m/s, halo, 3 s reveal), 3 paths.

| N × 3 | before (29acaf0) publish, fps static/orbit | + span skip | + chevron slicing (clean, load ~20) |
|---|---|---|---|
| 40 | 21.3 ms, 22 / 22 | 20.0 ms, 33 / 29 | 6.7 ms, 64 / 61 |
| 300 | 150 ms, 5 / 6 | 61 ms, 14 / 13 | 15.2 ms, 38 / 36 |
| 1000 | 374 ms, 2.5 / 2.6 | 153 ms, 6 / 5 | 35.9 ms, 21 / 21 |

- **Before:** every tick was 3 misses. Chevron paths were not sliceable, and `Chevrons()` clipped and projected every span
  of the route, plus a second whole pass for counting.
- **Span skip (`chevron-skip.json`):** spans that hold no mark midpoint are skipped before projection. It is
  byte-identical (a golden test compares skip on against skip off).
- **Chevron slicing:** halo and core come from step 1's base. This tick's marks are generated once and appended
  after the core. 0 misses per tick. The clean run's JSON was overwritten by the next, contended run; the numbers
  above come from the session log of that run.
- **Final, same lease and load band (l6-1795387071, load average 40–57; `chevron-before-sameload.json` vs
  `chevron-after.json`):**

  | N × 3 | HEAD 29acaf0 | step 2 |
  |---|---|---|
  | 40 | 19.5 ms, 33 fps | 7.2 ms, 52 fps |
  | 300 | 119 ms, 7.5 fps | 17.2 ms, 35 fps |
  | 1000 | 366 ms, 2.6 fps | 29.2 ms, 24 fps |

  12.5× at N=1000, 0 misses per tick.
- **Where the rest goes (in-process profile, `Chevron_ProfileSliceTick`):** on one 1000-point path, ChevronMarks costs
  ~8 ms per tick, and most of that is PathChevronFits (the spec 02 rule that a mark's on-interval must project to
  at least 4 × width along the path). On DEV Openplanet, VectorClipPoint costs ~2.2 µs, VectorProjectClip ~4.6 µs
  and a bare array step ~0.85 µs, so every span the rule walks costs ~15–20 µs. That walk stays linear in the
  on-screen points of the marked intervals. Going below it needs a different rule (a chord test), which would
  break parity with the vector renderer; not done.
- **Two further byte-identical cuts:** Chevron() runs its cheap midpoint checks before PathChevronFits, and
  PathChevronFits carries a knot's clip point from one span to the next (PathChevronFits 6.3 → 4.5 ms in the
  profile).
- **Visual check:** `chevron-visual/a.jpg` and `b.jpg`, a 1000-point chevron path on School #01 captured 0.5 s apart.
  The marks render on the core and stop behind the wall (world layer). With the camera fixed, 3,149 px change in
  the mark region while the dark-pixel count stays ~9,350: the marks scroll.
- **Span jump (first, contended measurement):** the loop jumps straight to the next span that holds a midpoint, so it
  no longer steps through every span. The only run so far was at load average ~66
  (`superseded/chevron-jump-contended-load66.json`, N=1000 41 ms static), which is not comparable. The host then
  went to 150–210 (other sessions' ffmpeg encodes and game instances), and l6 was released rather than held
  idle at the 3-session cap.
- **Work, independent of load:** in the golden test's 140 cases the jump visits 16,144 spans against 36,288
  unskipped. The fixtures are midpoint-dense (spans about one period long); on a 1000-point car path
  (spans ~0.15 m, period 4 m) the ratio is about 1:25. After the review fixes and a from-end 'knots' fixture:
  17,880 vs 39,144.

## Review fixes (Opus review, `.superpowers/sdd/2026-11-23-perf-step2/review.md`)

- **F1 (Medium, demonstrated RED):** suppose a chevron path is refused by the budget on the tick the camera changes,
  then admitted at that same camera. It reused marks made at the older camera, because the fast path trusted "this
  camera equals the last tick's". `Cache_ChevronOverflowThenAdmitAtNewCamera` reproduced it as a dropped packet
  (fresh 3,007,664 bytes, cached 0). The fixture is 15 unsmoothed 2048-point haloed fillers, 61,410 strokes, ahead of
  the chevron path. Fix: PacketCache bumps `camEpoch` on every camera change, and a fragment records the epoch its
  marks were made at (`sliceEpoch`).
- **F2 (Low):** the span skip now computes the midpoint with the body's expression. Every comparison has a 1e-6 m
  margin, so a span within rounding of a midpoint is visited, never skipped.
- **F3 (Low, perf):** when route, phase and epoch are unchanged, SliceCounts reuses the fragment's mark count
  (`sliceMarks`) and skips mark generation. A held camera with a static phase now does no chevron work.
- **F4:** stale comments and the spec 02 § Producer cache paragraph were updated.
- **F5:** new tests cover the overflow case, a from-end 'knots' fixture (a midpoint on `lo`), a world-layer chevron
  path and camera changes that move only the viewport or only pxScale (`Cache_ChevronWorldLayerViewportAndScale`).
- **Mutation check (one build, three mutations):** ignoring the epoch, always regenerating marks and dropping the
  jump margin together failed five tests, and each mutation was caught by at least one. Restored, the suite is
  274 passed / 0 failed.
- **No re-bench:** the animated hot path is unchanged apart from one subtraction in the skip test. F3 only
  removes work on held ticks.

## Re-review (Codex gpt-6.1-sol via ccc, `.superpowers/sdd/2026-11-23-perf-step2/review-r2.md`)

It confirmed that F1–F3 are closed and that the overflow arithmetic is right. It also found one gap in a test. In the
world-layer test, the cached tessellator already had its world bit set to 1 by PathLayers, so deleting the line in
ChevronMarks that sets the world bit went undetected. Fix: the test now puts an overlay path ahead of the world
chevron path, in two scenes in one snapshot. Both hits re-slice on the same tick (the overlay's reveal and the
chevron's phase change), so the marks are regenerated while the world bit is 0. With that one line removed, the test
fails on that tick (`byte 11144 differs (fresh 1b04ffff, cached 0b04ffff)`, the World flag), and no other test fails.
Restored: 273 passed / 0 failed. The count is one lower than before only because `Chevron_ProfileSliceTick`, which
prints timings and asserts nothing, is no longer in the default suite (the first review's nit; it is still a
`[Test]`). openplanet-lsp reports 0 errors/warnings, and the staged bytes are identical to the source.
