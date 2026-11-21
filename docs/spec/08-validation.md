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
| G6 | Can a `.op` install load its bundled DLL? | Zip install on a clean data folder; Status shows `native`. | A zip install extracts `bin/<dll>` once into the plugin's own storage folder (content-addressed name, existing target never overwritten, size-checked tmp+move) and `Import::GetLibrary`s it from there (R98); pruning extracted DLLs is not implemented. |
| G7 | Do we coexist with EppLines? | Both load orders; both unload orders; EppLines' native retirement while Draw3D is bound; 5 minutes of play after each step; no crash; G2 sentinels intact; both sets of marks visible; the observed draw order recorded. | Refuse to bind while an EppLines image is resident; Status explains why. |

**World-layer gates (R77/R78).** The world layer is eligible only when G8–G10 pass (`02-renderer.md`
§ World layer). Its gate table is separate from the native one, so a failure here leaves overlay native
rendering untouched. Each check below is decided from window grabs plus `D3Stats`.

| Gate | Question | Decisive check | If it fails |
|---|---|---|---|
| G8 | Is the scene depth read at Present this frame's finished main-view depth, in every context? | A world box half inside a block, with a static camera, in: the stadium editor, playground/test-drive, replay, solo play, and solo play with the pause menu open. Render scale 50 %, 100 % and 200 % (or the nearest the settings offer). Game anti-aliasing off and on (MSAA if offered). In each: `sceneDepthState` 1, its size in band, and the box cut exactly at the block face. Measured from a grab: the cut edge within 1 px of the block's silhouette edge along the same scanline (2 px at render scale 50 %, where one depth texel spans 2 screen pixels; as G9's still case), and the part outside the block fully drawn. With no block, a world box equals the overlay box pixel for pixel (≤ 1 LSB outside MSAA edges). | The world gate table (`Native.as` `kGatesPassed`), enforced end-to-end since the final review's I1: `WorldReasonText` feeds it `FirstFailedWorldGate(IsDevBuild())`, and a failed gate makes `UpdateSceneDepth` hand the DLL 0, so the DLL discards world records and counts `worldSkipped` — world skipped with `gate_failed:G8` while overlay keeps drawing. There is no per-context list in the profile. **R102:** v1's world layer is verified live at render scale 100 % with game AA off, in the editor (including the strict variant), test-drive, and the pause-menu backdrop; replay, true pause, solo (School-map harness, `DRAW3D_SOLO_SCHOOL_MAP`), render scale 50 %/200 % and AA on are not verified live (no replay loader on the lease, `ControlPause` does not freeze the clocks in this build, no programmatic render-scale/AA path — `gates.md` G8). Never-x-ray holds in every context (the DLL fails closed); edge accuracy in the unverified contexts is unmeasured (`02-renderer.md` § World layer, Verified contexts). If every context failed, the world layer would be unavailable and stay reserved; the layer API stays. |
| G9 | Is world occlusion frame-aligned under motion (R78: lag is the owner's explicit concern)? | A mark straddling an occluding block (a world box half behind a block edge). Camera (a) still, (b) orbiting at 90°/s, (c) panning at 60°/s, and (d) chasing a driven car past a world ring partly behind a wall, or a `follow` sphere passing behind a block if a car can't be driven safely. 600 frames each, captured as a 60 fps clip, every grab paired with `gameFrame` (duplicate grabs dropped, as in T14). Per grab: the offset in px between the occluder's silhouette (from the game image) and the mark's cut edge, along 8 scanlines crossing the edge. **Pass: ≤ 1 px still; ≤ 2 px max in motion** at 1080p and render scale ≥ 100 % (2 px and 3 px at 50 %: one depth texel spans 2 screen pixels; as G8). Report median, p95 and max per run. | `gate_failed:G9`: the world layer is not eligible. It never ships with lagged occlusion. |
| G10 | Does the world layer coexist and survive the lifecycle? | G7's sequence with one world scene and one overlay scene; Draw3D reload and disable with a world scene visible; a render-scale change and a window resize while drawing; device loss when reachable. Each step: no crash, G2 sentinels intact, `D3_Images` idle after disable, zero COM references in `native-lifecheck` after the scene-depth view (fake device), a 5-minute soak in play with `worldSkipped` 0 and steady frame time. | Not eligible until fixed. |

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

### World-layer acceptance (R77)

Each row passes or fails on a window grab, with a pixel test stated in the row. The colours are pure, as
in A3 (a magenta mark mask). "Cut" means the mark's mask pixels inside the occluder's screen region,
taken from a grab of the same frame with the mark's scene closed.

| # | Scenario | Pass criterion (from the grab) | Evidence |
|---|---|---|---|
| A18 | World box **behind** a block, partly visible around it | Mask pixels inside the block's silhouette (taken from the same frame without the mark) ≤ 0.5 % of the box's projected area; mask pixels outside it ≥ 95 % of the box's projected area outside it. | grab pair + Status `layers` |
| A19 | World box **in front of** a block | ≥ 99 % of the box's projected area is mask, including over the block. | grab |
| A20 | The same scene with `SetLayer overlay`, then back to `world` | The overlay grab shows the hidden part (≥ 99 % of projected area); the world grab matches A18 again; revisions +1 each. | grab ×3 + outputs |
| A21 | World route on a road, from a low camera | The route is continuous where the road is visible: no mask gaps over 2 px along its length (no z-fighting), across 120 frames of a slow orbit. | grab sequence |
| A22 | World scene under the editor UI (v1 limitation) | The mark **over** the bottom toolbar (mask pixels inside the toolbar rectangle > 0) and Status `world.overUi: true`. This row documents the limitation, and a later version that draws under the UI flips the criterion. | grab + Status |
| A23 | World scene and the HUD manialinks in play, and the pause menu | As A22: marks over the HUD and the pause menu, still cut by the world behind the menu backdrop. Recorded, not failed. | grab ×2 |
| A24 | Overlay scene still on top | An overlay box behind a block: ≥ 99 % of its projected area is mask (x-ray), next to a world box that A18 cuts in the same frame. | grab |
| A25 | `Renderer: vector` with one world and one overlay scene | The overlay mask is present; world-mask pixels = 0; Status `world.available: false, reason: not_native`; Inspect `layerUnavailable`; the write warning present. | grab + Status + Inspect |
| A26 | Layer API: no layer, a bad layer, `ApplyScene set.layer`, an export with no layer, `schema: 1` | `invalid_input` (MCP adapter) / `layer_required` (export), `bad_value` at `layer`, `bad_request` at `set.layer`, `bad_request` at `schema`; revisions unchanged | validation corpus |
| A27 | **Motion clip: orbit.** 60 fps clip, 6 s; the camera orbits so that a block passes in front of a world box | Every distinct frame: cut-edge offset ≤ 2 px. No frame shows the box over the block's face beyond 2 px. Lag metric in the clip's sidecar: median/p95/max offset px, and frames where the block moved but the cut did not (must be 0). | clip + sidecar JSON |
| A28 | **Motion clip: moving mark behind geometry.** A car-anchored world ring, or a `follow` sphere on a world path, passing behind a block or wall | As A27. Also: the mark is fully hidden on frames where it is entirely behind (mask 0 inside the occluder), and reappears on the first frame it clears it (± 0 frames, by `Inspect` screen state vs the grab). | clip + sidecar JSON |
| A29 | **Motion clip: fast pan** (60°/s) across a world route partly behind blocks | As A27. | clip + sidecar JSON |
| A30 | `DebugTextures` (DEV, R84): `list` in the editor; `show name:"HyperZ"` (default `depth-fullscreen`) with the canonical example drawn; the same with `occlude: true` and a box half behind a block; `show` of a scene-colour bitmap from `list` in `color-inset`; `sample` 3 screen points (sky, a near block, a far block); `hide` | `list` contains the profile's `HyperZ` alias offset (`0x1640` on the probed build, 97c807d; the profile, not a constant, owns it) with a depth format at scene size. **Full-screen grab:** sky pixels equal the encoded dark blue (±2 LSB); the game's own colours are gone outside the marks (≥ 95 % of non-mark pixels differ); the marks' pixels equal the normal grab's mark pixels inside the mark mask (≥ 95 % within 8/channel — the marks composite opaque over the replaced image); grey falls with distance (the near block brighter than the far one); a bare `show` (no `maxRangeM`) resolves the default `min(far, 500)` m (R100) and its ground is neither saturated black nor flat — near brighter than far by ≥ 20 grey levels. *Contour bands (R99 amendment, corrected R100 round): not asserted from a window grab — a `contourM 8` band is 0.48 m of view depth, ≈1 px at this framing, so band counts do not resolve from window grabs; the ground greys under the default range are recorded per run (`nearGreyDefault`/`farGreyDefault` in the evidence), and the encode (ramp, contours, sky) is verified exactly, offscreen, by the native render suite.* **Occlude grab:** the box's mask inside the block's silhouette ≤ 0.5 % (as A18). **Colour-inset grab (R99 amendment):** the inset draws (its rect differs from the same-view hidden reference by > 4 mean |Δ|) and pixels outside the inset agree with it apart from the game's animation (a static-ground band ≤ 60 of 765). *Pixel correlation with the presented frame is not a tool property — every scene-colour texture sits before the game's post chain (measured 0.16 intensity, 0.036 gradient); content fidelity is verified offscreen (`rt_debug` `inset_color_range`).* `sample`: sky `d = 0`; `linearM` of the near block within 5 % of its distance from `Draw3D.Project` and the camera. **Auto-off:** after `hide`, after a map change and after `ttlSec: 5` expires, the sky is no longer the encoded dark blue (an animated frame cannot match byte-wise) and Status shows `held: null` with `lastOff.reason`. `native-lifecheck` holds 0 references. A release build registers no `DebugTextures` tool. | grabs ×5 + outputs + Status |

## Performance budgets

Measured on the owner's machine at 1080p (a lease's 1920×1058 game viewport), in the stadium editor, after 300
settled frames, by `tests/live/perf.py` (medians of per-sample last values; `docs/evidence/perf.md`). **Every
figure here is a DEV-build measurement:** Openplanet developer mode and the DEV plugin build.

| Scene | v1 budget (frame-time increase over no scenes) | Measured after T14b (DEV) | v2 target |
|---|---|---|---|
| No scenes | ≤ 0.05 ms (CPU, AngelScript) | 0.032 ms | ≤ 0.05 ms |
| Canonical example | ≤ 6.0 ms CPU (AS + DLL pass) | 4.90 ms | ≤ 0.5 ms total (CPU + GPU) |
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

The world layer adds one per-fragment texture load (4 for 4× MSAA scene depth) to world-layer fragments, and
no CPU work besides one `D3_SetSceneDepth` per frame. Its budget is "no measurable change" against the same
scene on `overlay`, within the run's noise (`perf.py`, canonical example, both layers).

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
