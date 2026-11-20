# 03: Native ABI

The contract between `Native.as` and `draw3d_<abi>_<hash>.dll`. It is a C ABI with explicit exports, all
`extern "C"`, using the x64 calling convention. The canonical header is `native/include/draw3d.h`. Where
this page and the header disagree, the header wins and this page is fixed.

## Calling constraints from AngelScript

These are facts about `Import::Function`, confirmed against `OpenplanetCore.json` and the reference
addendum (`epp-3d/docs/superpowers/specs/2026-08-22-mesh-injection-addendum.md` §A2–A3):

- Arguments are passed by value as `const ?&in`. **At most 9 arguments.** Strings are **not** marshalled
  inbound. Return types are the explicit `Call<Type>` variants.
- Bulk data goes through memory that AngelScript allocated (`Dev::Allocate`) and wrote with `Dev::Write`.
  The DLL reads it during the call and **never keeps the pointer** after returning, because Openplanet frees
  those blocks when the plugin unloads.
- Text is never passed to the DLL in v1 (labels are NanoVG).

## Versioning

`D3_AbiVersion()` returns `0x00MMmmpp`. AngelScript requires an exact `MM` match and `mm` at least the
minimum it was written for. A mismatch puts the renderer into `vector` mode with `abi_mismatch`. The ABI
version is separate from the plugin version (owned by Max) and from the request `schema` number.

**1.1 (`0x00010100`, R77/R78):** the world layer. It adds the `D3_SetSceneDepth` export, defines bits that
1.0 reserved (the `SolidVertex` normal's `w` byte, `TranslucentRange.flags` bit 2, `StrokeSeg.flags`
bit 4), defines two reserved header floats, and appends trailing `D3Stats` fields. It is a minor bump,
not an additive 1.0 change (unlike R68 and `D3_CopyBytes`), because the packet's meaning changes: a 1.0
DLL would reject the new bits as reserved and draw nothing for that frame. The producer stamps
`0x00010100` in every packet. The DLL's file name stamp becomes `0101`. `Native.as` requires `mm ≥ 1`. The
DLL ships with the plugin and is named by its content hash, so a mismatch means a broken install
(`abi_mismatch`), not a supported mix.

## Threading

Every export is called from AngelScript, on the thread that runs plugin callbacks, and the DLL creates no
threads and installs no hooks. There is therefore no concurrent draw: `D3_DrawNow` runs inside `Render()`,
and every other export runs in another callback on the same thread. The DLL still records the calling
thread on first use and returns `D3_ERR_STATE` from any export called on a different thread, so a broken
assumption fails closed instead of racing. G0 confirms the assumption on each supported Openplanet build.

## Lifetime rules (one image)

1. **Pinned at first bind.** The first successful `D3_Bind` pins the image (`GetModuleHandleExW` with
   `PIN`). From then on it stays mapped until the game exits, so its registry entry (below) is always
   callable. Dropping `Import::Library` references never unloads it, and a later `Import::GetLibrary` on
   the same path returns the same image. An image that was never bound holds nothing and may unload
   normally.
2. **Detach releases everything.** A detached image holds no COM reference and no D3D object, so it can be
   bound again, to the same or to new pointers, with the full binding checks.
3. **No hooks.** v1 never patches a vtable, so nothing outside a call into the DLL can run its code. The
   world layer keeps this rule (R78): it reads the scene depth at Present through `D3_SetSceneDepth`. The
   scene-depth view is part of the binding, and detach releases it with everything else.

```
         D3_Bind                D3_Detach, D3_ReleaseAll, device loss
 fresh ───────────► bound ───────────────────────────────────────────► idle
                     ▲                                                   │
                     └───────────────────── D3_Bind ◄────────────────────┘
```

- **fresh:** loaded, never bound, not pinned.
- **bound:** holds AddRef'd device, immediate context and swapchain, the overlay targets and the pipelines;
  has one bind token; draws claimed packets in `D3_DrawNow`.
- **idle:** pinned, holds nothing.

Release is synchronous: it clears the pending slot, releases every D3D object and COM reference, and
returns. It never runs during a draw, because both happen on the same thread.

### Process registry

Every Draw3D image in a game process registers in one process-wide table, so that only one image is ever
bound and a new script generation can release a binding the previous one left behind:

- The table is a named, pagefile-backed file mapping, `Local\Draw3D-Images-<pid>` (the current process
  id). Its handle is intentionally never closed, so it lives exactly as long as the game process. A later
  process that reuses the pid starts with a new mapping, because the old one died with its process.
- The first image to open it initialises it (`ERROR_ALREADY_EXISTS` tells the others). The header holds a
  version (1) and a lock. An image that finds a version it doesn't know treats the table as unavailable:
  `D3_Bind` returns `D3_ERR_REGISTRY`.
- Each entry is `{moduleBase, abiVersion, state, bindCount, releaseFn}`. `releaseFn` has the fixed
  signature `int32_t (__cdecl*)(uint32_t registryVersion)` (the x64 calling convention), returns `D3_OK`
  when the image holds nothing afterwards, and is synchronous. Entries are written only once an image is
  pinned, so `releaseFn` stays callable for the life of the process.
- `releaseFn` is always called **outside** the registry lock: the caller copies the entries under the
  lock, releases it, then calls them. Before calling, it checks that `releaseFn` lies inside an
  executable mapping of the module at `moduleBase`, using `GetModuleHandleExW(FROM_ADDRESS)`. It skips
  (and counts) entries that fail.
- Lock acquisition is bounded in total, not just per batch. When it times out, the operation returns
  `D3_ERR_REGISTRY`. An image's own COM release never waits on the registry.

There is no file on disk and nothing to recover after a crash: the table disappears with the process.

## Exports

| Export | Signature | Notes |
|---|---|---|
| `D3_AbiVersion` | `uint32_t (void)` | Safe in any state. |
| `D3_ReleaseAll` | `int32_t (void)` | Calls `releaseFn` on every registered image, including this one. Reads no game memory and needs no build profile, so it is safe on any build. Returns `D3_OK`, or `D3_ERR_REGISTRY`. |
| `D3_Bind` | `int32_t (void* device, void* ctx, void* swapchain, uint32_t flags, void* outToken)` | From any state. Releases every registered binding (as `D3_ReleaseAll`), runs the structural and identity checks (`02-renderer.md` § Binding), AddRefs, creates the overlay targets and pipelines, pins the image, registers it, and writes a new 64-bit token. `flags` must be 0 in v1. Resets the sequence state. Errors: `D3_ERR_BIND` (detail in `LastError`), `D3_ERR_REGISTRY`, `D3_ERR_RESOURCE`. On any error the image holds nothing. |
| `D3_BindingInfo` | `int32_t (void* out, uint32_t capacity)` | Writes `{state, device, ctx, swapchain, token}` (5 × u64). Returns bytes written. |
| `D3_Detach` | `int32_t (uint64_t token)` | Releases this image's binding (synchronously). Idempotent; safe from `OnDisabled`/`OnDestroyed`. Tokens are never 0. While bound, only the current token detaches. While the image holds no binding, `0` or the last issued token returns `D3_OK` and changes nothing. Any other token returns `D3_ERR_ARGS` and changes nothing. |
| `D3_SubmitFrame` | `int32_t (const void* packet, uint32_t bytes, uint64_t token)` | Only when bound, with the current token. Validates and copies into the pending slot (§ Frame packet). |
| `D3_DrawNow` | `int32_t (uint64_t token)` | One draw opportunity (`02-renderer.md` § Pass order). `D3_ERR_STATE` when not bound; `D3_ERR_ARGS` for a stale token. |
| `D3_SetOptions` | `int32_t (uint32_t key, float value)` | `MSAA` (1 or 4, takes effect at the next target recreation), `STATS_ENABLED`, `DIAG_PRESENT` (3; 0 or 1: the Gate G0 nesting diagnostic, below). An unknown key returns `D3_ERR_ARGS`. |
| `D3_Stats` | `int32_t (void* out, uint32_t capacity)` | Writes a `D3Stats` record (below). Returns bytes written. |
| `D3_Images` | `int32_t (void* out, uint32_t capacity)` | Copies the process registry's entries, for `Status`. Returns bytes written. |
| `D3_LastError` | `const char* (void)` | Static NUL-terminated string, valid until the next call. Read with `Dev::ReadCString`. |
| `D3_SetSceneDepth` | `int32_t (void* texture, uint64_t token)` | 1.1 (R77/R78). Only when bound, with the current token, on the owner thread, and only from `Render()` immediately before `D3_DrawNow` (`02-renderer.md` § World layer, *Sampling*). `texture` is the game's scene-depth `ID3D11Texture2D*` read through the build profile's `sceneDepth` chain, or 0 to clear. A pointer equal to the cached one returns `D3_OK` at once. A new pointer runs the structural checks of `D3_Bind` step 3 (no COM call on failure), then `QueryInterface`, `GetDevice` equality, `GetDesc` (typeless depth format, `DEPTH_STENCIL` and `SHADER_RESOURCE`, `ArraySize` 1), and creates the view. The scene band is checked per draw against the packet viewport, because the viewport may change without the pointer changing. Errors: `D3_ERR_STATE` (not bound, wrong thread), `D3_ERR_ARGS` (stale token), `D3_ERR_BIND` with `LastError` `scene_depth: <detail>` (any check; the cache is cleared, so world records are skipped), `D3_ERR_RESOURCE` (view creation). Never holds a reference beyond the cached view. |
| `D3_DebugTexture` | `int32_t (uint32_t op, uint64_t arg, void* io, uint32_t bytes)` | **DEV DLL only** (CMake `DRAW3D_DEBUG_TEXTURES`; absent from the release DLL and its oracle). Additive within 1.1 (R84; the version stays `0x00010100`, as R68). Ops `describe`, `hold`, `preview`, `request`, `samples`; it shares `D3_SetSceneDepth`'s texture validation and never writes the game's texture. Full contract: `09-debug-textures.md` § Native. |
| `D3_CopyBytes` | `int32_t (void* dst, const void* src, uint32_t bytes)` | Additive in 1.0 (T14b, R76; the ABI version stays `0x00010000`, as R68). Checks that `src` is readable and `dst` writable for `bytes` (at most the 8 MiB packet limit), then copies (a memmove). Needs no binding. `0` bytes returns `D3_OK`. Errors: `D3_ERR_ARGS`, and `D3_ERR_STATE` off the owner thread. The producer moves its cached packet bytes, held as AngelScript strings, into its packet block with one call (`02-renderer.md` § Producer cache). A DLL without it keeps the uncached encoder. |

Return codes: `0` `D3_OK`, `1` `D3_ERR_ARGS`, `2` `D3_ERR_BIND`, `3` `D3_ERR_STATE`,
`4` `D3_ERR_DEVICE_LOST`, `5` `D3_ERR_PACKET`, `6` `D3_ERR_RESOURCE`, `7` `D3_ERR_REGISTRY`.

The DLL never takes a reference to a backbuffer outside one `D3_DrawNow` call: it gets the buffer and its
view at the start of the pass and releases both before returning. (`D3_Bind` sizes the initial overlay
targets from `IDXGISwapChain::GetDesc`, which takes no buffer reference.) Because that call runs inside the
game's Present (`02-renderer.md` § Draw path), no `ResizeBuffers` can run at the same time.

## Frame packet

Little-endian and tightly packed; every section starts on a 16-byte boundary. AngelScript writes the packet
into one `Dev::Allocate` block of the 8 MiB packet limit, allocated once and reused every frame; it is freed
only when the writer is released. (An Allocate-new/Free-old growth step left the new block unmapped in game.)

```
offset  size  field
0       4     magic 'D3PK' (0x4B503344)
4       4     abiVersion
8       8     seq           strictly increasing per bind token
16      64    viewProj      16 floats, see Matrix convention
80      16    cameraPos     float3 + 4 bytes zero
96      16    viewport      float x, y, w, h (backbuffer pixels)
112     4     nearZ         > 0
116     4     farZ          > nearZ
120     4     pxScale       viewport.h / 1080
124     4     worldSlackM   ≥ 0; world-layer depth slack in metres (1.0: reserved 0). Producer default 0.10
128     4     solidVerts        multiple of 3
132     4     translucentVerts  multiple of 3
136     4     translucentRanges
140     4     strokeSegs
144     4     dashStyles
148     4     worldSlackPerM ≥ 0, < 0.1; slack per metre of view depth (1.0: reserved 0). Producer default 0.002
152     8     reserved      0
160     ...   sections, each starting at the next 16-byte boundary, in this order:
              SolidVertex[solidVerts], TranslucentVertex[translucentVerts],
              TranslucentRange[translucentRanges], StrokeSeg[strokeSegs], DashStyle[dashStyles]
```

The packet's exact length is `align16(header=160) + Σ align16(count_i × size_i)`, computed with checked
64-bit arithmetic. `bytes` must equal it exactly, and must be at most **8 MiB** (8,388,608).

Record layouts:

| Record | Size | Fields (offset: type name) |
|---|---|---|
| `SolidVertex` | 20 | 0: float3 pos · 12: snorm8×3 normal · 15: u8 layer (0 overlay, 1 world; 1.0: reserved 0) · 16: unorm8×4 rgba (linear, a = 255) |
| `TranslucentVertex` | 16 | 0: float3 pos · 12: unorm8×4 rgba (linear, **premultiplied**) |
| `TranslucentRange` | 16 | 0: u32 firstVertex · 4: u32 vertexCount (multiple of 3) · 8: u32 flags (bit0 singleCoverage, bit1 cullFront, bit2 world (1.1)) · 12: u32 reserved = 0 |
| `StrokeSeg` | 48 | 0: float3 p0 · 12: float s0 · 16: float3 p1 · 28: float s1 · 32: float halfWidthPx · 36: unorm8×4 rgba (linear, premultiplied) · 40: u16 dashIndex (0xFFFF = none) · 42: u8 stencilLayer · 43: u8 flags · 44: u16 capFlags · 46: u16 reserved = 0 |
| `DashStyle` | 16 | 0: float onM · 4: float offM · 8: float phaseM · 12: u8 kind (0 dash, 1 chevron) · 13: 3 bytes zero |

`StrokeSeg.flags`: bit0 opaque (draw in the opaque-core step and write depth), bit1 newLayer (advance the
stencil `ref` before this segment), bit2 joinAtStart, bit3 overlay (a chevron mark: drawn after its core with
`LESS_EQUAL` and no depth write), bit4 world (1.1: the segment belongs to a `world` scene). "Overlay" in
bit3 is the chevron overlay of `02-renderer.md` § Strokes and caps, not the `overlay` layer.

**Layer (1.1).** Every record carries its scene's layer: `SolidVertex` byte 15, `TranslucentRange` flags
bit2 (which covers the range's vertices; `TranslucentVertex` has no layer byte), and `StrokeSeg` flags
bit4. `StrokeSeg.flags` bit4 is the stroke's only scene-layer carrier: byte 42, `stencilLayer`, is the
single-coverage stencil layer of § Single coverage (`02-renderer.md`) and has nothing to do with
`world`/`overlay` (1.0 named it `layer`; the header field is renamed in Task 17). The three vertices of one
solid triangle must agree; a mismatch is `D3_ERR_PACKET`.
`DashStyle` has no layer. Layers do not change the section order or the sort: world and overlay records
interleave in draw order, so translucent back-to-front sorting stays one sort across both layers. The
pixel shaders read the layer and run the scene-depth test only for world records
(`02-renderer.md` § World layer). A packet with world records and no valid scene-depth view draws its
overlay records and skips the world ones (counted in `worldSkipped`), and it is not rejected. The producer sets `newLayer` on each path's first overlay segment, so the
chevrons of two consecutive paths never share a stencil layer. `StrokeSeg.capFlags`: bits 0–1 start cap and bits 2–3
end cap (0 none, 1 round, 2 arrow, 3 dot); caps apply only on the first and last segment of a visible
run.

Ordering rules: translucent ranges arrive **already sorted back to front**, cover the translucent vertex
stream exactly once, contiguously and in order, and are drawn in that order. Solid vertices are triangle
lists in any order. Stroke segments arrive grouped by `stencilLayer`, with halos before cores within each path,
and the `opaque` segments are drawn in step 2 of the pass order (`02-renderer.md`).

**Validation in `D3_SubmitFrame`:** magic, ABI version, token, and `seq` greater than the last accepted;
the exact length; the vertex counts divisible by 3; the ranges' coverage and alignment; `dashIndex <
dashStyles` or 0xFFFF; reserved fields zero; `nearZ`/`farZ` ordering; all floats finite; (1.1) the slack
fields in range, the scene-layer carriers well formed (`SolidVertex` byte 15 is 0 or 1; `TranslucentRange`
flags bit2 and `StrokeSeg` flags bit4 are single bits, with every other undefined bit 0), and the three
vertices of each solid triangle on one layer. Any failure
returns `D3_ERR_PACKET` with the field's offset in `LastError`, and leaves the pending slot unchanged.
These are content failures. An unreadable `packet` pointer returns `D3_ERR_ARGS`, and failing to grow
the DLL-owned copy buffer returns `D3_ERR_RESOURCE`. Both also leave the slot unchanged and count in
`packetsRejected`. The packet's ABI field is accepted when `MM` matches and its `mm` is not newer than
the DLL's; `pp` is ignored. Bits and enum values the layout does not define are reserved and must be 0,
and so are the padding bytes between the end of one section and the next 16-byte boundary. (The producer
reuses a buffer, so it must zero that padding explicitly.) `SolidVertex` alpha is written as 255 but is
not validated, because the opaque pipeline ignores it.

**Producer budget.** The tessellator enforces the 8 MiB limit, not only the decoder. It walks objects in
draw order, computes each whole object's encoded size, and stops admitting objects at the first one that
would push the exact packet length past 8 MiB **or** push a count past the geometry limits
(`04-scene-model.md` § Limits). Every object not admitted is counted in `budgetSkipped`, and the retained
prefix is submitted once.

### Matrix convention

This follows the reference exactly (`tm-epp-lines/src/Lines.as` `LiveProjection` and `WriteMeshCameraVp`;
`epp-3d/src/mesh_pipeline.cpp` `vs_main`):

1. From the snapshot's `CHmsCamera` values (the same reconstruction as the Camera dependency,
   `Camera/Main.as`): `T = mat4::Translate(loc.t)`, `R = mat4::Inverse(mat4::Inverse(T) * mat4(loc))`,
   `vp = mat4::Perspective(fov, aspect, near, far) * mat4::Inverse(T * R)`. In `vp`, `w < 0` in front of the
   camera.
2. The 16 wire floats are `-vp` in this exact order, with no transpose: `xx xy xz xw`, `yx yy yz yw`,
   `zx zy zz zw`, `tx ty tz tw` (four `Dev::Write(ptr, vec4(...))` calls, as in `WriteMeshCameraVp`).
   Negating the whole matrix keeps NDC x and y and makes `w > 0` in front.
3. The vertex shader declares `row_major float4x4 viewProj` and computes `clip = mul(float4(pos, 1),
   viewProj)` — a row vector times the matrix. It then sets `clip.y = -clip.y` and replaces depth with a
   standard `[0,1]` row: `clip.z = (clip.w - n) × f / (f - n)`, so `ndc.z` is 0 at the near plane and 1 at
   the far plane. Geometry with `w < n` is clipped by the rasterizer.

The Camera dependency's own matrix (`vp`, not negated) is used for NanoVG projection. Deterministic tests:

- `Camera3D_Test.as` builds both projections from fixed, asymmetric, translated and rotated camera values,
  and checks that 32 sample points land on the same viewport pixels within 0.01 px. For non-zero `w`, the
  native `w` and the Camera `w` must have opposite signs. `w = 0` is tested separately, as invalid for
  both paths.
- `native/test/render/matrix.cpp` feeds the exact serialized 64 bytes through the native vertex shader and
  compares screen position, the sign of `w`, and NDC depth at near, mid and far points against
  independently computed values.

## `D3Stats`

```
uint32 size, abiVersion, state (0 fresh, 1 bound, 2 idle)
uint32 msaa, overlayW, overlayH, backbufferFormat
uint32 drawOpportunities, framesDrawn, missedOpportunities, packetsAccepted, packetsRejected
uint32 lastPacketBytes, solidVerts, translucentVerts, strokeSegs
float  gpuMsLast (always 0 in v1: timestamp queries are not implemented), cpuUsLast
uint32 resizes, deviceLost, binds, wrongThreadCalls, pinned
uint32 presentNested (0 unknown, 1 yes, 2 no), drawThreadId   (trailing; added for Gate G0)
uint32 sceneDepthState (0 none, 1 valid, 2 rejected, 3 out of band), sceneDepthW, sceneDepthH,
       sceneDepthFormat, sceneDepthSamples, worldRecordsDrawn, worldSkipped, sceneDepthChanges
                                                                (trailing; 1.1, world layer; size 132)
```

`Draw3D.Status` returns these fields with camelCase names. The record is size-prefixed, which makes appended fields additive
with no ABI version change (ruling R68): a caller that passes 92 bytes gets the original fields with `size` 92;
with 100 bytes or more it gets the trailing fields too, and readers use them only when `size` ≥ 100. The
1.1 world-layer fields follow the same rule at `size` ≥ 132. `worldSkipped` counts frames whose packet
had world records but no valid, in-band scene-depth view. `sceneDepthChanges` counts pointer changes, so
a render-scale change shows up as a step.

**Gate G0 diagnostic.** With `DIAG_PRESENT` on (DEV builds set it before `D3_Bind`), the first
`D3_DrawNow` of each binding records the calling thread as `drawThreadId` (the thread that draws; the native side has
no other notion of a draw thread) and scans its own live stack, from its frame to the thread's
stack base (at most 256 KiB). `RtlCaptureStackBackTrace` is not used: live, it stops two frames up, at
Openplanet's script-call stub, which has no unwind data. `presentNested` is 1 when a stack slot holds a return
address (the bytes before it are a call) inside the routine that the swapchain's Present slot (vtable slot 8) points
at, i.e. inside whatever Present hook runs Openplanet's frame and plugin `Render()` before the original Present;
2 when none does; 0 when the slot cannot be read or the stack bounds cannot be read (0, never 2). The scan's thread
check compares against the id just recorded, so in `D3_DrawNow` it always matches: it guards the scan routine's other
callers (tested off-thread → 0), not a separate draw-thread identity. Unbinding clears both fields (0, 0), so a rebind
reads 0 until its own first draw. Module identity alone is not used, because AngelScript calls
from `Update()` also run on Openplanet.dll frames. The routine's body is taken to lie within 4 KiB of its entry
(a larger body reads as 2); a stale return address left in a live frame could read as 1, which the `Update()`
control in the T14 probe did not show.

The verdict depends on the environment: it reports whether `Render()` runs under the routine that slot 8 holds,
and slot 8 holds the topmost vtable hook, not necessarily Openplanet's. Every environment observed so far had a
third-party Present hook there (T14: EppLines' over xpp_render's; with EppLines retired and the XppRender plugin
unloaded, xpp_render.dll's hook stays installed and mapped). The observed chain is Trackmania.exe → slot-8 routine
(return address inside it) → an RWX trampoline → Openplanet's frame driver → plugin `Render()` → Openplanet's
script-call stub → `D3_DrawNow`. A game where slot 8 is the original `IDXGISwapChain::Present`, with Openplanet's
hook an inline detour inside it, may read 2 although `Render()` is nested; that environment has not been tested
(it needs a game started without any vtable Present hook). Treat 1 as proof of nesting, and 2 as "not proven"
rather than "not nested".
