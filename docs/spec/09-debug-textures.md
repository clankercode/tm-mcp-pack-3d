# 09: Texture debugging (`Draw3D.DebugTextures`, DEV only)

Ruling R84 (Max). The T17 HyperZ probe (scratch plugin `HzProbe`, native WIP `D3_DevDepthProbe` behind
`DRAW3D_DEV_PROBE`) proved useful well beyond T17: finding which viewport bitmap is which, reading depth at a
pixel, checking a depth mapping, and seeing a render target. This spec makes it part of the pack as a
**DEV-only** MCP tool, `Draw3D.DebugTextures`. It reuses the world layer's texture plumbing
(`02-renderer.md` § World layer) wherever it can.

## Gating

- **DEV builds only.** The tool is registered only when the plugin is built with `DEV` (`#if DEV`), and the
  native export exists only in a DLL built with `DRAW3D_DEBUG_TEXTURES` (the DEV staging build; CMake option,
  default OFF). A release build registers no tool, and its DLL exports nothing for it. The release DLL's export
  oracle must **not** list it; the DEV oracle must. `loadcheck` asserts both.
- The tool needs `native` mode and a binding (it uses the bound device). Otherwise every action except `list`
  returns `renderer_unavailable` with the renderer reason. `list` also works in `vector` mode on a known build:
  it reads only game memory and makes no D3D call.
- An unknown build reads nothing, exactly as binding does (`02-renderer.md` § Binding step 1). `list` returns
  `unsupported_build`.
- Annotations: `destructiveHint: false`, `readOnlyHint: false` (`show` draws), `openWorldHint: false`.
- It is not an export. Debugging belongs to the agent; consumers have no use for it, and an export would make
  native state reachable from another plugin's context.

## Tool

```json
{"action": "list"}
{"action": "list", "range": [0, 29248]}
{"action": "show", "name": "HyperZ"}
{"action": "show", "name": "HyperZ", "mode": "depth-fullscreen", "contourM": 8, "maxRangeM": 2000, "occlude": true}
{"action": "show", "offset": "0x1640", "mode": "depth-inset", "range": [0.5, 2000], "rect": [0.70, 0.70, 0.98, 0.98]}
{"action": "show", "offset": "0x16c0", "mode": "color-inset", "range": [0, 1]}
{"action": "sample", "points": [[0.5, 0.5], [0.25, 0.8]], "space": "screen"}
{"action": "hide"}
{"action": "result", "request": 7}
```

**Every action is a queued request.** Tool dispatch must not yield or call the DLL (`01-architecture.md`
§ Threads), so the dispatch only validates the input, queues the request (one queue, at most 4 pending), and
returns `{request: {id, state: "queued"}}`. The publish coroutine and `Render()` run it (§ AngelScript side).
`{action: "result", request: id}` returns `{request: {id, action, state, reason?}, output?}`, where `state` is
`queued`, `running`, `done` or `failed` and `output` is the action's result below. This is the pattern of
`Status {rebind}` (`05-tools.md`). Results are kept for the last 8 requests.

| Field | Actions | Meaning |
|---|---|---|
| `action` | all | `list`, `show`, `sample`, `hide`, `result`. Required. |
| `request` | `result` | The id a previous call returned. |
| `offset` | `show` | Hex string or integer: a byte offset into `CDx11Viewport` holding a `CPlugBitmap` pointer, as reported by `list`. Exactly one of `offset` or `name`. |
| `name` | `show` | A known alias from the build profile: `HyperZ` (the `sceneDepth` chain's bitmap; `+0x1640` on the probed build, 97c807d. E++ recorded `+0x1620` for its build, which is the alternative the profile checks) and `DepthBuffer` (`+0x16C0`). More can be added to the profile as they are identified. |
| `mode` | `show` | `depth-fullscreen` (the headline mode; default for a depth format), `depth-inset`, or `color-inset` (default for any other format). |
| `contourM` | `show depth-*` | Contour band spacing in metres of view depth, 0.5–1000, or 0 for none. Default 8. |
| `maxRangeM` | `show depth-*` | View distance that maps to black on the log ramp, 2–100000. Default `min(farZ of the snapshot camera, 500)` m, floored at 2; with no camera, 500 (R100 — the raw far plane leaves an ~18-level grey spread at editor distances, 500 m gives ~50; the DLL maps ≤ 0 to 500 as defence in depth). |
| `occlude` | `show depth-fullscreen` | `true`: every mark (both layers) also gets the world-layer depth test against the held texture, so occlusion can be checked by eye. Default `false`. |
| `planes` | `show depth-*`, `sample` | `[near, far]` override for the linearisation, for use before Task 17's probe settles the mapping. Default: the world layer's mapping (`02-renderer.md` § The depth test). |
| `ttlSec` | `show` | Auto-hide after this many seconds, 0 = until `hide`. Default 300, so a forgotten full-screen view can't leave a DEV game unusable. |
| `range` | `list`, `show *-inset` | `list`: the viewport byte range to scan, default `[0, 0x7240)` (E++ `DDx11Viewport` size 29248), 8-byte steps. `depth-inset`: `[near, far]` metres for the ramp (default `[snapshot near, maxRangeM]`). `color-inset`: `[lo, hi]` linear value range mapped to black…white (default `[0, 1]`). |
| `rect` | `show *-inset` | The inset rectangle in normalised viewport coordinates `[x0, y0, x1, y1]`. Default: the bottom-right quarter, inset by 2 %. |
| `points` | `sample` | 1–8 points. |
| `space` | `sample` | `screen` (normalised viewport `[u, v]`, mapped through the scene band like the depth test) or `texel` (integer `[x, y]` in the held texture). Default `screen`. |
| `sampleIndex` | `sample` | For a multisampled texture: which sample to read, `0 … samples−1`. Default 0. |

### `list`

Scans the viewport for pointers to `CPlugBitmap` nods and reports each one. A slot counts when its value is
plausible (non-null, 8-byte aligned, user-mode) and the pointee's first qword equals `CPlugBitmap`'s vtable.
**Vtable seed:** `Dev::GetOffsetUint64(CPlugBitmap(), 0)`. Openplanet constructs a fresh `CPlugBitmap` nod
from AngelScript, and offset 0 of any nod is its vtable pointer. This is exactly what the T17 probe does
(`docs/evidence/gallery-hyperz/probe/HzProbe-main.as:36`), and that probe's scan found the scene depth at
`+0x1640` that way (97c807d; vtable `0x141ba4718` on that build). The seed is read once per `list` and
cross-checked against the first qword of the reflected `CVisionResourceFile.BitmapHyperZ` nod (`+0x1170`),
when that nod is non-null. A mismatch fails the `list` with `internal` ("CPlugBitmap vtable seed
disagrees"), rather than scanning with a wrong key. It then follows bitmap `+0xA8` → render info `+0x258` → texture
(the `sceneDepth` chain's last two hops, `02-renderer.md` § Finding the scene depth). Each hop uses
`Dev::SafeReadUInt64`.

```json
{"viewport": "0x1f2a4c0", "build": "2026-02-02_17_51", "scanned": [0, 29248],
 "bitmaps": [{"offset": "0x1640", "alias": "HyperZ", "nodId": "HyperZ", "texture": "0x7f3a...",
              "desc": {"width": 1920, "height": 1058, "format": 19, "formatName": "R32G8X24_TYPELESS",
                       "samples": 1, "mips": 1, "array": 1, "usage": 0, "bindFlags": "0x48", "misc": "0x0"},
              "viewable": true, "plausible": "scene depth (depth format, scene-sized)"},
             {"offset": "0x16c0", "alias": "DepthBuffer", "texture": null, "reason": "no render info"}]}
```

- `nodId` is the nod's `IdName` when non-empty; `alias` is the profile alias if the offset has one.
- `desc` comes from the DLL (`D3_DebugTexture` op `describe`): the texture is validated, `GetDesc` is copied,
  and the texture is released again. `list` holds nothing afterwards.
- `plausible` is a heuristic label, never a decision: `scene depth` (a typeless depth format within the scene
  band), `scene colour` (`R11G11B10_FLOAT` or `R16G16B16A16_FLOAT` at scene size), `half-size` (half the scene
  in both axes), `backbuffer-sized`, or `other`.
- `viewable` is true when `show` can make a view of it: `SHADER_RESOURCE` bound and a format the debug view
  table covers (below).
- **Unbound or `vector` mode** (known build): `list` still scans and follows the hops, but makes no DLL call.
  Each entry then has `desc: null`, `viewable: null` (unknown), `texture` as read, `plausible: "unknown (no
  binding)"`, and the output has `described: false` with the renderer reason. With a binding, `described:
  true`.
- Cost: about 3600 slots of `Dev::GetOffsetUint64` plus a few hops each, then one `describe` per bitmap
  found. It is DEV-only and on demand, and runs in one publish tick (§ AngelScript side).

### `show`

Holds one texture and draws it every frame, in the native pass, until `hide`, `ttlSec`, or an auto-off event
(below). Only one texture is held at a time; `show` again replaces it.

- **`depth-fullscreen` (headline mode, R84 addendum).** This is the probe's visualise mode
  (`native/src/dev_probe.cpp`, composite wrapper `kWrapperMain[3]`, `probeMode` bit 2). The whole game image
  is replaced by the held depth, and Draw3D's marks are composited on top, where they stand out:
  - cleared texels (`d = 0`, sky) are dark blue, linear `(0.05, 0.10, 0.45)`;
  - geometry is grey by view distance on a log ramp, `g = 1 − saturate(log2(max(z, 0.5)) / log2(maxRangeM))`,
    so nearer is brighter;
  - a dark band (−0.25) is drawn where `frac(z / contourM) < 0.06`, i.e. contours every `contourM` metres
    of view depth;
  - the output is `marks.rgb + (1 − marks.a) × visual`, with alpha 1.

  It is the composite pass with a DEV pixel shader. The composite's fullscreen triangle samples the held
  depth at each backbuffer pixel, through the scene band mapping (the depth test's `p`). It therefore runs
  **even when the packet is empty or no scene exists** (as every held view does; `02-renderer.md` § Pass
  order, DEV exception): while it is on, `D3_DrawNow` draws the
  visualisation on every draw opportunity, with or without a claimable packet. Marks are added only from a
  packet claimed that frame, so the freshness rule is unchanged. With `occlude: true`, every mark record
  gets the world-layer test (`02-renderer.md` § The depth test, with the same slack) against the held
  texture, whatever its scene layer, so a box behind a block is visibly cut. The held texture must be a
  depth format inside the scene band; otherwise `bad_state`. The scene band here is the overlay's own
  size ±2 % ("at scene size", § list) — deliberately not `02-renderer.md`'s wider render-scale band: at a
  render scale other than 1.0 the HyperZ texture is *not* scene-sized, so `show HyperZ` answers
  `bad_state` (path `mode`) there and `list` labels it `other`; the world layer is unaffected (it keeps
  spec 02's band). A `show depth-fullscreen` before any frame has drawn (`overlayW`/`H` still 0) is
  `bad_state` with path `scene_size_unknown` — retry after the first frame (M2).
- **Every mode draws without marks.** Insets also draw on frames with no claimable or empty packet (the pass
  order's DEV exception), so a texture can be inspected with no scene open.
- **`depth-inset`.** The same visualisation (ramp over `range`, contours, sky colour) in the inset `rect`
  only, drawn opaque over the normal frame. Useful to look at depth while still seeing the game.
- **`color-inset`.** Linear RGB in the inset `rect`, scaled from `range` to `[0, 1]` and encoded for the
  backbuffer like the composite. Alpha is ignored. Single-channel formats are shown grey.
- **Linearisation** in every depth mode: the world layer's mapping, or `planes` when given.
- **Multisampled textures** are viewed `TEXTURE2DMS` and show sample 0. The output says so (`msaa: "sample 0"`).
- **Insets** are drawn after the composite and before the state restore. They write only the backbuffer rect,
  with their own viewport and scissor and no blend. `Render()` draws a 1 px white border and a label with
  NanoVG (the `Callouts.as` path). In `depth-fullscreen`, a label in the top-left corner reads "DEV depth view
  (Draw3D.DebugTextures hide)".
- **Auto-off.** The view is turned off (as `hide`) on: `hide`; `ttlSec`; plugin disable, unload or reload;
  a map-epoch change (`04-scene-model.md` § Lifetimes); leaving `native` mode; device loss; a rebind; or the
  held texture's pointer changing at its offset (stale, see § Native *Lifetime*). Each records its reason in
  Status (`held: null, lastOff: {reason, atMs}`).
- Output: `{offset, alias?, nodId?, texture, desc, mode, contourM?, maxRangeM?, occlude?, range?, rect?, msaa?, ttlSec}`.

### `sample`

Reads up to 8 texels of the held texture. `screen` points map through the scene band; `texel` points are used
as they are. Reads are asynchronous, like the probe: the next draw copies the texels into our staging texture,
and a later draw maps it with `DO_NOT_WAIT`, so nothing stalls the GPU. The request reaches `done` when the
values are in (normally 2–3 frames), or `failed` with `timeout` after 500 ms. Its `output`:

```json
{"frame": 18234, "samples": [{"point": [0.5, 0.5], "texel": [960, 529], "raw": "0x3c23d70a", "rawHi": "0x00000000",
                              "value": 0.01, "linearM": 31.4}]}
```

- `value` is the decoded channel 0 (float; `UNORM` normalised). `linearM` is present when the held texture is a depth format (the same
  linearisation the preview uses), so `sample` at a known block is P2's measurement (`docs/superpowers/plans/…`
  Task 17).
- **How texels are read.** Single-sampled: one `CopySubresourceRegion` of a 1×1 box per point into an 8×1
  staging texture of the same format, so `raw`/`rawHi` are the exact bytes (stencil included for D32S8).
  Multisampled: D3D11 can't copy an MSAA texture to a staging texture, and `ResolveSubresource` doesn't
  accept depth formats. So a small DEV pixel shader `Load`s sample `sampleIndex` of each point through the
  debug SRV into our own 8×1 `R32G32B32A32_FLOAT` target, which is then copied to staging. `raw` is then
  `asuint` of channel 0, and `rawHi` (stencil) is absent.
- A newer `sample` supersedes a pending one (the older request fails with `superseded`).

### `hide`

Releases the held texture, its view and the staging texture, and stops the preview. Idempotent.

## Native: `D3_DebugTexture`

One export, **additive within ABI 1.1** (as `D3_CopyBytes` was within 1.0; ruling R68): `D3_AbiVersion` stays
`0x00010100`, and AngelScript resolves the export only in DEV builds and only by name. A DLL without it (release)
makes `DebugTextures` report `renderer_unavailable: no debug export`.

```
int32_t D3_DebugTexture(uint32_t op, uint64_t arg, void* io, uint32_t bytes)
  op 1 describe   arg = ID3D11Texture2D*   io <- D3DebugDesc       validate, GetDesc, release (holds nothing)
  op 2 hold       arg = ID3D11Texture2D*   io <- D3DebugDesc       validate; AddRef; create the debug SRV
                  (arg 0 = release everything held)
  op 3 preview    io -> D3DebugPreview {size, mode (0 off, 1 depth-fullscreen, 2 depth-inset, 3 color-inset),
                  occlude, rect[4], range[2], planes[2], contourM, maxRangeM}
  op 4 request    io -> {count, sampleIndex, {x, y}[8]} uint32      next draw copies, a later one maps
  op 5 samples    io <- D3DebugSamples {size, ready, count, frame, at[8]{x, y, rawLo, rawHi, value}}
```

`D3DebugDesc` = the probe's `D3DevDepthDesc` (`size, width, height, mips, arraySize, format, samples,
quality, usage, bindFlags, cpuFlags, miscFlags, srvFormat, srvResult`), size-prefixed like `D3Stats`.

Rules (each one is a test):

- **Validation before use, fault-safe.** `arg` goes through the world layer's texture checks (`D3_SetSceneDepth`,
  `03-native-abi.md`), shared code (`probe_validate_texture` in the WIP becomes that one function):
  `VirtualQuery` on the pointer and its vtable, the vtable's first entries in the **device's** D3D11 runtime
  module (no COM call before that), then `QueryInterface(ID3D11Texture2D)` and `GetDevice` identity. The
  structural reads run under the existing fault-safe readers (`readable`/`checked_range`). No COM method is
  called through a pointer that failed them. Errors: `D3_ERR_ARGS` with `LastError` `debug: <detail>`.
- **Never writes the game's resources.** The held texture is only ever an SRV source and a `CopySubresourceRegion`
  **source**. It is never bound as an RTV, DSV or UAV, never cleared, mapped or updated. The staging texture is
  ours.
- **Views.** Format table (resource → SRV): `R32G8X24_TYPELESS` → `R32_FLOAT_X8X24_TYPELESS`;
  `R24G8_TYPELESS` → `R24_UNORM_X8_TYPELESS`; `R32_TYPELESS` → `R32_FLOAT`; `R16_TYPELESS` → `R16_UNORM`;
  `R11G11B10_FLOAT`, `R16G16B16A16_FLOAT`, `R8G8B8A8_UNORM(_SRGB)`, `B8G8R8A8_UNORM(_SRGB)`,
  `R10G10B10A2_UNORM`, `R16_FLOAT`, `R32_FLOAT`, `R8_UNORM`, `R16G16_FLOAT` → themselves (the `*_TYPELESS`
  colour forms → their `UNORM`). Anything else: `srvResult = E_INVALIDARG`, `viewable: false`. Without
  `SHADER_RESOURCE` in `BindFlags` no view is attempted.
- **Lifetime.** The held texture's reference and every debug object (SRV, staging, constant buffer, preview
  pipeline) are released on op 2 with `arg 0`, on a new op 2, on `D3_Detach`, `D3_ReleaseAll`, device loss, and
  in `pass_release`. While held, the reference keeps a resized-away texture alive; the preview then shows the old
  contents and the output of the next `list` shows a different pointer at the same offset. After a resize the tool
  warns "held texture is stale (pointer changed at offset …)", detected by AngelScript comparing the offset's
  current pointer each publish tick, and `hide` + `show` re-holds the new one.
- **Its own slots.** The insets use their own pixel shader and pipeline, and `depth-fullscreen` a DEV variant of
  the composite pixel shader (all compiled with the others, DEV only). `occlude` uses DEV variants of the mark
  pipelines' pixel shaders with the test always on. The release pipelines are never modified, and the DEV
  variants are selected only while a debug view is on. If the world layer is also active, the
  scene-depth SRV and the debug SRV are separate views (they may name the same texture; reads are allowed).
  Every slot it binds is restored by the pass's full state save. Task 18 extends the G2 sentinel test to a
  frame with the preview and a sample readback.
- **Thread and token.** Owner thread only; requires the binding (`D3_ERR_STATE` otherwise). No token argument: op
  2/3/4 act on this image's binding, and a rebind releases everything held, so a stale debug hold cannot outlive
  its binding.
- **No heap allocation on the draw path** apart from the staging texture's one-time creation per hold (guarded).
- **Composition with `D3_SetSceneDepth`:** the world layer's cached scene-depth view is untouched by debug ops.
  `show name:"HyperZ"` holds its own reference and view of the same texture.

## AngelScript side

- `DebugTextures.as` (DEV only, `#if DEV`): the scan, the alias table from the build profile, the request queue
  and results, and the NanoVG label. Dispatch only validates and queues (§ Tool).
- Where each step runs:
  - the publish coroutine runs `list` (the scan and `describe`; the descriptions are reported, and no
    pointer from the scan is kept), `hide`, and, for `show`, only the alias → offset resolution and
    validation;
  - `Render()` reads **every texture-pointer hop** for the held offset (viewport → bitmap → `+0xA8` →
    `+0x258`) each frame and runs `hold` (only when the pointer differs from the held one), `preview` and
    `request` immediately before `D3_DrawNow` (and after `D3_SetSceneDepth`). A texture pointer is therefore
    read and handed to the DLL in the same callback, with no yield. This is the world layer's rule: no
    pointer is sampled in the publish tick (`02-renderer.md` § Finding the scene depth, *Sampling*). A
    pointer change at the held offset is a stale event, and the view auto-offs (§ `show` *Auto-off*);
  - the publish coroutine polls `samples` and completes the request.
- **DevMem rules** (`src/DevMem.as`): the request/response block for the DLL (≤ 256 bytes) is allocated once, the
  first time the tool is used, from the plugin's own context (the publish coroutine), through `g_devMem`, and
  kept until unload. It is never allocated or freed from a tool dispatch or an export path (inside an export,
  `Dev::Allocate` lands on the caller's list), and it follows the LIFO rule: allocated after the packet block, it
  is freed first at unload.
- `OnDisabled`/`OnDestroyed`: `hide` (op 2 with `arg 0`) before `D3_Detach`, then the block is freed.

## Status

`Status` (DEV builds) gains:

```json
"debugTextures": {"available": true, "held": {"offset": "0x1640", "alias": "HyperZ", "texture": "0x7f3a...",
                  "mode": "depth-fullscreen", "occlude": false, "stale": false, "ttlRemainingSec": 287},
                  "lastOff": null, "lastList": {"atMs": 812345, "bitmaps": 14}}
```

`available` is false with a `reason` (`release_build`, `no_debug_export`, `not_native`, `unsupported_build`).
Release builds omit the key. While a texture is held, `warnings` says "debug texture preview is on (DEV)", or
"DEV depth view replaces the game image" in `depth-fullscreen`, so a capture with it is never mistaken for a
clean one.

## Errors

| Code | When |
|---|---|
| `bad_request` / `bad_value` | Unknown action, both or neither of `offset`/`name`, an offset outside the viewport or not 8-aligned, a bad `rect`/`range`, more than 8 points, a `sampleIndex` out of range, an unknown `request` id. |
| `limit_requests` | More than 4 requests pending. `retryable: true`. |
| `no_such_object` | `offset`/`name` resolves to no bitmap, no render info or no texture (`path` names the field; the hint says to run `list`). |
| `renderer_unavailable` | Not native or not bound, or the DLL has no debug export; the reason says which. |
| `bad_state` | `sample` with nothing held; `show` on a texture with `viewable: false`; `depth-*` on a non-depth format; `depth-fullscreen` on a texture outside the scene band; `occlude` outside `depth-fullscreen`. |
| `unsupported_build` | Unknown game build. |
