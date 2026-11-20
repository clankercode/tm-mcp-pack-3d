# 08: Validation

Missing tools lower the claim; they never lower the standard. Every result is labelled **Static**,
**Compiled**, **Exercised**, **Observed** or **Adversarial**, as in the workspace skills.

## Test layers

| Layer | Runs | Covers | Gate for |
|---|---|---|---|
| Native unit (`just native-unit`) | Wine, milliseconds | packet validation, the exact-length rule, every `D3_ERR_PACKET` case, stale `seq`, translucent ranges, sort keys, stroke, cap and dash math, the matrix recipe | every native change |
| Native render (`just native-render`) | Wine, offscreen D3D11 device, seconds | readback of each pipeline; premultiplied blending; stencil single-coverage at joints; MSAA resolve; composite onto every backbuffer format in the composite table; state restore with sentinels (G2); resize; one-shot claim (a packet is drawn once, a missing packet draws nothing); the bind fixture (`02-renderer.md` § Binding) | every native change |
| Native lifecheck (`just native-lifecheck`) | Wine | with a counting fake device: zero COM references after `D3_Detach`, after `D3_ReleaseAll`, after device loss, and after a failed bind; a second image's `D3_Bind` releases the first image's binding; `D3_ReleaseAll` from a never-bound image releases a bound one; a call from another thread returns `D3_ERR_STATE`; an unknown registry version returns `D3_ERR_REGISTRY` | every native change |
| Native loadcheck (`just native-loadcheck`) | Wine | import table limited to KERNEL32 and msvcrt; every oracle export resolves; load-unload-load twice | every native change |
| AngelScript static | `openplanet-lsp check` on the staged bytes | types, signatures, exports | every AngelScript change |
| AngelScript `[Test]` | in game, run through Openplanet's test runner | validation, scene transactions, references, limits and `budgetSkipped`, the path sampler, the clock (ms → s, seek, horizon), the follow evaluator, motion rules, the camera matrix pair, tessellation counts, `MapEpoch.as` over recorded identity sequences, the bind stability window over recorded pointer sequences | every AngelScript change |
| Validation corpus | live, through the **real Rust MCP adapter** and the fixture consumer | `05-tools.md` § Published schemas: adapter rejections (`invalid_input`) at the adapter layer; the pack's `code`, `path` and `hint` through both entry points | every API or schema change |
| Parity | live, fixture consumer plus MCP | `06-exports.md` § Parity | every API change |
| Live conformance (`tests/live/*.py`) | live, through `tools/call.py` | every tool, every error code, lifecycle rows, budgets | before calling a milestone done |
| Visual | live, window capture | the matrix below | before calling a milestone done |

The AngelScript tests are deterministic: they use no rendering calls and no yields. Validation, the
sampler, tessellation, the map epoch and the stability window are pure functions over typed inputs, so
they can be tested directly.

## Runtime gates

These must be **Observed** before the feature that depends on them is treated as working. Native
rendering is eligible only when G0–G3 pass (`02-renderer.md` § Draw path).

| Gate | Question | Decisive check | If it fails |
|---|---|---|---|
| G0 | Can `D3_DrawNow()` from `Render()` produce correct pixels, inside the game's Present? | The DLL records that `Render()` runs on the thread that presents and nested inside Present (a one-time diagnostic in `DEV`: the call stack contains the presenting swapchain's Present); window capture of a static box and path; camera-aligned; game state unchanged (sentinel check in Status); no flicker over 600 frames. | Native is not eligible; the renderer runs in `vector` (`02-renderer.md` § Draw path). |
| G1 | Does the native draw stay aligned with the snapshot camera during fast motion, and do frames get their packet? | Capture a sphere 30 m abeam and its callout dot while the camera orbits at 90°/s: offset ≤ 2 px at 1080p. Over 3000 steady frames, `missedOpportunities` < 1 in 500. | Move the publish point to `RenderEarly` and re-test; if it still fails, native is not eligible. |
| G2 | Is all context state restored? | Per path: native render test with sentinels, plus a live check that the game's own frame is unchanged with an empty packet (pixel diff ≤ 1 LSB over a static scene). | Native is not eligible until fixed. |
| G3 | Do callouts appear above native marks? | Capture a callout whose pill overlaps an opaque sphere. | Native is not eligible; the renderer runs in `vector` with `gate_failed:G3` (`02-renderer.md` § Callouts). |
| G4 | Does `Meta::ExecutingPlugin()` inside an export identify the caller? | For every scene operation, the fixture consumer's scenes show owner `plugin:draw3d-consumer`; two consumers using the same scene name get separate scenes; calls made from a consumer's own coroutine (a worker started in `Main`) are attributed to that consumer (calls made directly inside its tool-pack dispatch handler run in tm-control-mcp's context and attribute to `plugin:tm-control-mcp`, ruling R66, `06-exports.md`); one consumer unloading removes only its scenes within 1 s. | The scene operations listed in `04-scene-model.md` § Scenes return `owner_unavailable`, directly and through `Call`; `Status`, `Project` and inline `SamplePath` keep working; MCP tools are unaffected. |
| G5 | Does the map epoch behave as specified? | Editor → test-drive → editor keeps scenes; the same map reopened from the menu clears them; a same-UID reload without a menu visit clears them; a replacement unsaved map clears them; switching maps clears them. | Adjust the epoch observation; record the change. |
| G6 | Can a `.op` install load its bundled DLL? | Zip install on a clean data folder; Status shows `native`. | Folder installs only; document it. |
| G7 | Do we coexist with EppLines? | Both load orders; both unload orders; EppLines' native retirement while Draw3D is bound; 5 minutes of play after each step; no crash; G2 sentinels intact; both sets of marks visible; the observed draw order recorded. | Refuse to bind while an EppLines image is resident; Status explains why. |

## Acceptance matrix (v1)

| # | Scenario | Expected | Evidence |
|---|---|---|---|
| A1 | The canonical example (brief) in the editor | box, route, arrowhead, moving ball, attached callout | capture + `Inspect` |
| A2 | Same as A1 in test-drive and in solo play | same | capture |
| A3 | Route crossing the near plane while the camera flies through it | no mirrored or stretched geometry; the callout hides | capture sequence |
| A4 | Camera inside a translucent box | inner walls visible; no flicker | capture |
| A5 | 20 overlapping boxes (R10) | stable sorting while orbiting; no popping beyond expected swaps | capture sequence |
| A6 | Thin translucent path with sharp turns | no darker joints (stencil rule) | capture zoom |
| A7 | Render scale 50%, window resize, fullscreen ↔ windowed | marks stay aligned; overlay recreated; no errors | capture + Status |
| A8 | Vector fallback (setting `Renderer: vector`) | same scene is recognisable; Status shows `vector` | capture |
| A9 | Validation corpus through the real Rust adapter and through exports | adapter rejections return `invalid_input`; the pack returns the exact code, `path` and `hint`; state unchanged (revision equal) | validation runner |
| A10 | Lifecycle rows (`07-packaging-lifecycle.md` § Reload matrix) | as listed; a same-DLL reload binds the same pinned image again (`D3Stats.binds`); a callback-skipped unload followed by an empty successor forced to `vector` leaves the old image idle with zero references | log window + Status |
| A11 | Parity corpus | identical results, except `owner` and the listed volatile fields | parity runner |
| A12 | Three lighting settings (day stadium, night, snow) | defaults legible; palette passes the brief's contrast checks | capture set reviewed |
| A13 | Frame freshness, native geometry only (no callouts): (a) create the last scene with `fade: 0`, let it draw, then `CloseScene` while publishing continues; (b) the same with the default `fade`; (c) stall the publish coroutine for 2 s with a visible scene | (a) the next published packet is empty and the next frame shows no marks; (b) the name is reusable at once, marks are still visible early in the fade, gone after 0.2 s, then exactly one empty packet; (c) no packet is drawn twice (`D3Stats`), and later frames show no marks rather than old ones | capture sequence + `D3Stats` |
| A14 | A scene over the per-frame budget (`04-scene-model.md` § Limits) | whole objects admitted in draw order; `budgetSkipped` counted in Status; no packet rejected | Status + capture |
| A15 | Each `Demo` at `distanceM` 10, 60 and 1000 | in front of the camera, within 70% of the view, callouts shown, no clamping warning at 10 m; capture the demo at a fixed time (`SetPlayback manual`), close it and wait until its marks are gone, send the returned `input` to `CreateScene`, set the same manual time: the two captures match after fade-ins settle | capture + output |
| A16 | Unknown build (dev define with an empty profile table) | `vector` with `unsupported_build:<exe>`; no DLL load and no private reads; tools and exports keep working | Status + log |
| A17 | Playback: `seek` by `t` and by `timeSec`, `rate` 0.25 and 4, `manual`, `motion: reduced`, and `follow` with `startT: 0.5` in `once`, `loop` and `pingpong` | positions match the follow evaluator and `SamplePath` at the expected time; `once` arrives at scene time `delaySec + (1 − E⁻¹(startT)) × D` (also tested with `delaySec: 1`); `loop` with `startT: 1` and a delay holds the end pose through the delay; reduced motion follows the motion rules table, and an explicit `motion: "normal"` still shows the exact pose | `Inspect` + capture |

## Performance budgets

Measured on the owner's machine at 1080p (a lease's 1920×1058 game viewport), in the stadium editor, after 300
settled frames, by `tests/live/perf.py` (medians of per-sample last values; `docs/evidence/perf.md`). **Every
figure here is a DEV-build measurement:** Openplanet developer mode and the DEV plugin build.

| Scene | v1 budget (frame-time increase over no scenes) | Measured after T14b (DEV) | v2 target |
|---|---|---|---|
| No scenes | ≤ 0.05 ms (CPU, AngelScript) | 0.032 ms | ≤ 0.05 ms |
| Canonical example | ≤ 5.0 ms CPU (AS + DLL pass) | 4.90 ms | ≤ 0.5 ms total (CPU + GPU) |
| 512 objects, mixed | ≤ 20 ms CPU (AS + DLL pass) | 18.5 ms (25 fps) | ≤ 2.5 ms total |
| Vector fallback, canonical example | ≤ 3.0 ms CPU | 2.86 ms | ≤ 1.0 ms CPU |

Amended by R76 (T14b). The original budgets, now the v2 targets, are out of reach of an AngelScript producer:
- **Per-op cost:** on DEV Openplanet an AS statement costs ~0.11 µs and a loop iteration ~0.52 µs. `Dev::Write`, an
  array set and `Math::Sin` each cost ~0.5 µs (`docs/evidence/perf-profile/bench-l5.txt`).
- **Canonical:** the follow sphere's 672 vertices alone are ≥ 0.34 ms to rewrite per tick. In practice they take
  ~3.5 ms, because the tessellation and encode around each vertex is also AS.
- **512 mixed:** eval costs ~24 µs per object (take, resolve, classify, state).
- **Vector:** the canonical route is ~100 flattened spans, each with several AS ops and NanoVG calls.

v1 meets these figures with:
- the idle short-circuit;
- the per-object encoded-bytes cache (`02-renderer.md` § Producer cache);
- one profile-guided vector pass.

The measurements were taken under host load (load average ~16 on 32 cores). Unchanged AS code read 1.3–1.5×
slower than in the T14 run, so compare figures within one session.

v2 (recorded, not built), needed for the v2 targets:
- tessellation in the DLL from object descriptors;
- a per-object transform, so an animated object is moved, not re-encoded;
- AngelScript evaluation of ≤ ~5 µs per object.

The DLL reports `cpuUsLast` and, when timestamp queries are available, `gpuMsLast`. `gpuMsLast` is 0 in v1, so the
GPU share is not measured and the v1 budgets are CPU only. The AngelScript side times evaluation and tessellation
separately. `Status` returns both. A budget miss is a bug unless the spec is changed.

## Capturing evidence

- The game's `TakeScreenshot` **does not** capture these marks; it misses end-of-frame native drawing
  and NanoVG. Use a window capture: `tm-control-mcp/tools/tm_capture.py --pid PID --xid XID -o out.png`,
  or `epp-3d/tools/screenshot.py`, on the machine running the game.
- Multiple `Trackmania.exe` processes may be running. Select the target by PID; never guess.
- For each capture, record: the game build, the Openplanet version, the renderer mode, the scene revision,
  the camera pose, the render scale, the resolution, and the capture's file time. Describe what is visible
  before judging it.
- Hide the Openplanet overlay for clean captures, and restore its previous state afterwards.

## Reviews

- `openplanet-reviewer` pass on the AngelScript before the first live milestone, focusing on lifecycle,
  ownership, reload and transactions.
- Native review focused on binding safety, image lifetime (pinning, the process registry, leftover release), state
  restore, COM reference balance, and packet validation, by a reviewer who has not seen the
  implementation discussion.
- Visual review of the A12 capture set (taste), against the brief's visual language.
