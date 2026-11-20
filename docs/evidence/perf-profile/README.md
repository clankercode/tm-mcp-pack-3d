# T14b profile: is spec 08's performance budget reachable? (lease l5, 2026-11-20 21:05–21:10)

Instance 5 (DEV Openplanet 1.29.14, nested KWin 1920×1058), stadium editor, static camera. DLL draw3d_0100_f58a7508.
Two measurements: (1) AngelScript primitive costs from a throwaway plugin; (2) per-stage timers added temporarily
to the producer (reverted; never committed), read through Status and divided by the submits in the window.

## 1. Primitive costs (`bench-main.as`, `bench.cpp`; raw `bench-l5.txt`)

| Operation | µs each |
|---|---|
| `for` loop iteration, empty body | 0.52 |
| one simple statement inside a loop body (8-statement body 1.43 µs; unrolled ×8 0.16 µs per element) | ~0.11 |
| `Dev::Write(ptr, uint / vec3 / vec4)` | 0.51 / 0.51 / 0.53 (= one loop iteration) |
| `MemoryBuffer.Write(uint / float)` | 0.53 / 0.51 |
| `array<float>[i] =`; `InsertLast` (reserved / not) | 0.48; 0.53 / 0.78 |
| `Math::Sin` | 0.51 |
| `MemoryBuffer.ReadString(1 MiB)` | 845 |
| native `memcpy` of a 1 MiB AS `string` passed as `const char*` (by pointer, no copy; NUL bytes intact) | 35 |
| `Dev::Write(ptr, hexPattern)`, 64 KiB | 5642 (unusable) |

So `Dev::Write` costs the same as any other AngelScript operation. Every operation costs roughly 0.1–0.5 µs.
A MemoryBuffer encode costs the same as the direct `Dev::Write` encode, because it does the same number of AS
operations. Only bytes reused across ticks get cheaper: they cost one native memcpy. There is no `Dev::` API that
copies a MemoryBuffer to an address.

## 2. Producer stages per publish tick (µs; `prof.py`, `rprof.py`)

| Scenario | eval: take / resolve / classify | eval total | tessellate | encode | submit | gate + stats + sample |
|---|---|---|---|---|---|---|
| none | — | 42 | — | — | — | ~27 (Gate) |
| canonical (native) | 43 / 107 / 65 | 281 | 3335 | 1149 | 18 | 25 + 121 + 16 |
| mixed512 (native) | 3239 / 3143 / 5827 | 11349 | 424732 | 139981 | 467 | 35 + 127 + 21 |

`Render()` per frame (µs):

| Scenario | RenderTick (D3_DrawNow) | RenderVector | RenderCallouts |
|---|---|---|---|
| canonical, native | 93 | — | 173 |
| canonical, vector | 8 | 3224 | 112 |
| canonical without its callout, vector | 9 | 3304 | 14 |

## Reading against spec 08 (budget = frame-time increase over no scenes)

- **No scenes ≤ 50 µs AS:** reachable. Idle costs ~70 µs: snapshot ~42 µs and Gate ~27 µs. An idle short-circuit
  (no scenes, empty packet already sent) skips both.
- **Canonical ≤ 500 µs total:**
  - Eval alone is 281 µs. Status and sampling add ~140 µs per tick, and native Render ~270 µs per frame
    (D3_DrawNow 93 + callouts 173). Total ~690 µs without any tessellation or encode.
  - The callout alone (173 µs NanoVG text and pill) is a third of the budget.
  - A perfect cache (memcpy only) would still miss by ~0.2 ms.
  - The follow sphere moves every tick: its 672 vertices cost ≥ 672 × ~0.5 µs = 0.34 ms to rewrite in AS,
    unless the DLL applies a per-object transform. That is an ABI change.
- **512 mixed ≤ 2.5 ms total:**
  - Eval alone is 11.3 ms (4.5× the budget): about 22 µs per object for take, resolve and classify, at ~0.1–0.5 µs per AS op.
  - A cached packet does not change eval.
  - Meeting 2.5 ms needs eval under ~5 µs per object, about 10–20 AS operations for projection, culling, alpha and state.
- **Vector ≤ 1.0 ms CPU:**
  - RenderVector is 3.2 ms per frame for four objects.
  - Per-span projection and NanoVG calls dominate (code map: `VectorRoute`, `Layer` with two `VectorW` per span,
    chevrons with a `Sample` per mark).
  - A per-frame NanoVG path must still be submitted every frame. Caching the projections cuts it, but the canonical
    route alone is ~100 spans × several nvg calls at ~0.5 µs each.

Verdict: two budgets cannot be reached by the contracted fixes (tessellation cache, bulk encode, idle
short-circuit), even if those fixes cost nothing:
- mixed512: eval alone is 4.5× the budget.
- canonical: eval, stats and native Render with the callout already exceed it.

Vector needs a redesign beyond caching. Only "no scenes" is reachable as contracted.
