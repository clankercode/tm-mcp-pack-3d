# 02: Renderer

The renderer turns one `FrameSnapshot` per frame into pixels on the game's frame. There are two
implementations behind one interface:

| Mode | Draws | Chosen when |
|---|---|---|
| `native` | world geometry through the pack's DLL, drawn from `Render()`; callouts through NanoVG | the build profile matched, the DLL loaded, the ABI matched, the native path is eligible (§ Draw path), and binding succeeded |
| `vector` | everything through NanoVG, from projected points | the native renderer is unavailable or turned off (setting `Renderer: auto | native | vector`) |
| `off` | nothing | no camera, or rendering turned off by the setting |

`Draw3D.Status` reports the mode in use and, if it isn't `native`, the reason: `unsupported_build:<exe>`,
`dll_missing`, `abi_mismatch`, `binding` (waiting for the stability window), `bind_failed:<detail>`,
`device_lost`, `disabled_by_setting`, `signature_mode`, `bad_format:<fmt>`, or `gate_failed:G<n>`.

## Native renderer

### What is copied, and what is new

Copied and adapted from `epp-3d` at `68a60a9`, with every file recorded in `native/PROVENANCE.md`:

- the runtime-module identification (`core.cpp` `runtime_module`: the low vtable slots must agree on one
  module), used by the structural binding checks;
- the API guard and in-flight counting, and the self-pin;
- the full device-context state save and restore (`mesh_state_save.cpp`), **not** the line pipeline's
  partial saver, which leaves GS/HS/DS cleared and saves only one render-target view;
- the COM ownership and reference-count discipline, and the device-epoch tracking;
- runtime shader compilation through `d3dcompiler_47` (falling back to `_43`), loaded dynamically;
- the no-C++-runtime build discipline (no exceptions, no `new`/`delete` on the draw path, no static
  constructors), the export oracle, and the `epp_loadcheck`-style load/unload gate.

Not copied: every vtable hook (Present, `OMSetRenderTargets`, `ClearDepthStencilView`) and the slot
patching and restore code, the scene pass, the depth snapshots, the mesh registry and loaders, the effects
module, textures, and the logging file writer. **v1 installs no hook of any kind.**

New in this DLL:

- a **private overlay target**: an MSAA colour texture and a matching depth-stencil texture, sized to the
  backbuffer;
- four pipelines: **solid** (lit triangles), **translucent** (unlit, premultiplied alpha), **stroke**
  (screen-space quads with caps), and **composite**;
- one-shot, sequence-ordered packet consumption (§ Frame freshness);
- a per-process registry of Draw3D images (`03-native-abi.md` § Process registry).

### Binding: acquiring the device safely

Reading the device, context and swapchain uses private offsets inside `CDx11Viewport`. A game update can
move them, and both following a stale pointer chain and calling a COM method through a stale pointer can
crash the game. `QueryInterface` is a virtual call, so it cannot validate a pointer. Binding therefore
fails closed in this order:

0. **Stable moment only.** A sample counts towards the window only when the game is not loading: a
   null-safe check that `GetApp().LoadProgress.State` is `Disabled` **and** `GetApp().BasicDialogs.Dialog`
   is not `WaitMessage` (the editor's "Updating data..." screen; the same check as `IsLoadingLike` in
   `tm-control-mcp/src/McpTools.as`). A missing app counts as loading. The window needs the three
   sampled pointers (step 2) identical on 30 consecutive non-loading publish ticks; a loading tick or any
   change clears the window. Binding then happens in `Render()`, the callback that also draws (§ Draw
   path), with one last sample and `D3_Bind` in the same call and no yield between them. This is evidence
   that the tuple is alive and in use, not proof: the remaining window between that sample and
   `D3_Bind`'s first `AddRef` is a few microseconds inside the game's own Present, where the device
   cannot be replaced. Status shows the window's progress as `binding`.

1. **Build profile first.** `Native.as` contains a table of verified profiles keyed by the exact game
   build string `GetApp().SystemPlatform.ExeVersion`. Each profile lists the offsets (today: viewport
   `+0x6E0` → `+0xF0` device, `+0xF8` immediate context, `+0x110` swapchain, as in
   `tm-epp-lines/src/Helpers.as`). An **unknown build performs no private read** and stays in `vector`
   mode with `unsupported_build:<exe>`, even when the setting asks for `native`. The setting
   `Trust unverified build offsets` (default off, for the owner's testing) tries the newest profile on an
   unknown build. Status always shows the build string and the profile used.
2. **Fault-safe hops.** Every pointer hop uses `Dev::SafeReadUInt64` and must yield a non-null, 8-byte
   aligned value. Any failure means `bind_failed:read`.
3. **Structural checks in the DLL, before any COM call.** `D3_Bind` checks each candidate with
   `VirtualQuery`: committed, readable memory; a vtable pointer that is itself readable; and the first
   three vtable entries (QueryInterface, AddRef, Release) pointing into executable pages of a loaded
   module (`GetModuleHandleExW` with `FROM_ADDRESS`). The device and context vtables must resolve into
   the same D3D11 runtime module, and the swapchain vtable into a DXGI module. Any failure returns
   `D3_ERR_BIND` with a detail code, and no COM method is called.
4. **Identity checks with COM.** Only then does the DLL use `QueryInterface` for `ID3D11Device`,
   `ID3D11DeviceContext` and `IDXGISwapChain`. It compares canonical `IUnknown` identities, checks
   `GetImmediateContext` equality and `IDXGISwapChain::GetDevice` equality, and balances every temporary
   reference on every exit path.

These structural checks reduce the risk; they cannot prove that a pointer is a live interface. The
verified-build table and the stability window are the real safety boundary, and the trust setting is
documented as unsafe. An isolated fixture (`native/test/render/bind_fixture.cpp`) checks that an unknown
build makes zero private reads and zero `D3_Bind` calls, and that bad pointers fail without leaking
references.

### Draw path (Gate G0)

v1 has one native draw path, **`drawNow`**: `Render()` calls `D3_DrawNow(token)`, which draws into the
backbuffer that is current at that moment. No vtable is patched.

Why this is the right place: Openplanet calls plugin `Render()` from its own Present hook, immediately
before the game's original Present (`~/src/openplanet/multimonitor-op/research/re-present-hook.md` § 1, the JIT thunk calls
`OP_RenderFrame_ImGuiDriver` and then the original Present). So a `D3_DrawNow` pass runs on the thread
that presents, after the game has finished the frame, and before Present. The game cannot resize or
replace the swapchain, or use the immediate context, while the pass runs, because it is waiting for that
same Present. The pass holds backbuffer references only inside one call (`03-native-abi.md`).

**Eligibility.** The native path is eligible when G0–G3 have passed on the owner's machine
(`08-validation.md`). Gate results are recorded in the spec's evidence log and compiled into `Native.as`
as a table; nothing is measured at runtime. Until they have been observed, native is eligible only in
`DEV` builds, so the gates can be run. Otherwise the renderer runs in `vector` with `gate_failed:G<n>`
(the first failing gate). G0 also confirms the call-chain premise above on the current Openplanet build
(the thread of `Render()` equals the thread that calls Present, and `Render()` is nested inside it).

**Not in v1: a Present hook.** A Present hook would have to sit above Openplanet's own slot-8 hook, which
is generated code in anonymous memory, not in `Openplanet.dll`, and above any other hook already in the
chain; none of them can be proven to stay callable for the process lifetime. A hook could only be removed
safely if no thread can still be holding its address. Neither can be guaranteed today, so a Present path is
backlog (`brief/04-ideas-backlog.md`), and only with a qualified forwarding chain.

### Pass order

```
if not bound, or no claimable packet → return
claim the newest pending packet (one-shot; see Frame freshness)
if the packet is empty → return                                   # nothing to draw
take the swapchain's current backbuffer and create its render-target view
save context state (full)
ensure overlay targets match the backbuffer size and format (recreate on change)
clear overlay colour to (0,0,0,0), depth to 1, stencil to 0
1. solid batch                 depth test LESS + write; opaque
2. stroke cores (opaque only)  depth test LESS + write; stencil single-coverage per layer
2b. chevrons on opaque cores   depth test LESS_EQUAL, no write; own stencil layer
3. translucent ranges          sorted back-to-front; depth test, no write; premultiplied source-over;
                               stencil single-coverage only on ranges marked singleCoverage
4. stroke halos, then translucent cores, then their chevrons
                               depth test LESS (LESS_EQUAL for chevrons), no write;
                               stencil single-coverage per layer
resolve overlay MSAA → resolved colour
composite onto the backbuffer RTV (no depth-stencil view bound), RGB write mask
restore context state
release the backbuffer and its view
```

Chevron depth: an overlay segment's NDC depth is pulled toward the camera by its own depth slope across
the stroke half-width (`|z1 − z0| / lengthPx × halfWidthPx`, plus one depth LSB) before the `LESS_EQUAL`
test. The mark's wings sit at different points along the line than the core pixels under them, so on a
core that recedes from the camera an unpulled chevron fails the test across part of its width. For the
45° arms the segment's own slope × half-width equals that mismatch exactly. Vertices beyond the far plane
are not pulled, and the arm is clipped there before it is widened, so far clipping matches the core to
within one mark width (marks that far away are normally skipped by the `4 × widthPx` rule). Known bound: a mark can show through a solid that is
nearer than its core by less than the core's depth change over about 1.5 half-widths along the line; a
solid that close counts as touching the route.

Why this order: opaque stroke cores write depth, so a translucent box fill drawn in front of a route
tints it correctly and a fill behind the route does not cover it. Halos and translucent cores are drawn
last and test against everything opaque, so they never overwrite a nearer solid.

Why a private target: our own objects need a depth buffer, so that a sphere in front of a box occludes
it. The reference failed under Proton when it paired the swapchain's render-target view with an offscreen
depth-stencil view. Here, colour and depth are both offscreen and the same size, so the pairing is
ordinary. The backbuffer is only touched by the composite, which binds no depth-stencil view.

Formats: overlay colour `R16G16B16A16_FLOAT`, depth-stencil `D24_UNORM_S8_UINT`. MSAA is 4× when the
device supports both formats at 4×, otherwise 1× (and Status says so).

### Colour and the composite

- The API accepts sRGB; the pack converts it to linear before writing vertex colours. Overlay blending
  happens in linear, premultiplied space.
- The resolved overlay holds linear premultiplied `(P, a)`. The composite writes it with
  `ONE, INV_SRC_ALPHA` and an RGB-only write mask, encoded for the backbuffer's view format:

| Backbuffer view | Composite output | Notes |
|---|---|---|
| `R8G8B8A8_UNORM`, `B8G8R8A8_UNORM`, `R10G10B10A2_UNORM` (SDR, sRGB-encoded content) | `(a × sRGBEncode(P / a), a)` when `a > 0`, otherwise `(0, 0)` | Blending then happens on encoded values. It is exact where `a` is 0 or 1 and approximate in between (tinted fills, halos, MSAA edges), as in the reference. |
| `*_UNORM_SRGB` | `(P, a)` | The hardware encodes after blending: exact. |
| `R16G16B16A16_FLOAT` (scRGB) | `(P, a)` | Linear destination. |
| anything else | no composite | Status reports `bad_format:<fmt>`; the renderer switches to `vector`. |

The DLL reports an unsupported format through `D3_LastError` (`bad_format:<fmt>`) on the frame it is seen.
The durable signal is `D3Stats.backbufferFormat`: AngelScript checks it against the table above on every
status poll, so a missed `LastError` read cannot leave the renderer on `native`. A `bad_format` is retried only when the
sampled pointers change or on `Status {rebind:true}`: `ResizeBuffers` to a supported format keeps the same swapchain
pointer, so it stays `vector` until a rebind, and Status `warnings` says so.

- Lighting for shaded shapes (spheres, tubes, tube caps): one fixed direction relative to the camera (from
  the upper left), with wrap lighting `0.55 + 0.45·max(0, n·l)`. The exact direction is
  `l = normalize(−right + up − forward)` in the camera basis. The DLL and the AS tessellator use this one
  formula.
- Tessellation conventions shared by the DLL and the AS producer:
  - **Winding:** a triangle `(a, b, c)` is front-facing when `(b−a)×(c−a)` points out of the shape.
  - **Unlit:** a `SolidVertex` whose normal is all zero is unlit; boxes and flat faces use it. It is not tied to the game's sun, so marks
  look the same in day and night maps.
- **Alpha never changes shading.** A shaded shape whose effective alpha (colour alpha × `opacity` ×
  emphasis × fade) is 1 goes to the solid pipeline, which lights it in the shader. Below 1 it goes to the
  translucent pipeline, and the tessellator bakes the **same** lighting into each vertex's linear colour
  before premultiplying, recomputing it each publish tick (the light follows the camera). Both give the
  same colour at alpha 1, so a shape that fades in does not change shade when it becomes opaque. A
  translucent sphere culls back faces; a translucent tube is one single-coverage range. The vector
  fallback approximates the same light with its radial gradient.

### Pipelines

| Pipeline | Input | Rasterizer | Depth-stencil | Blend |
|---|---|---|---|---|
| solid | `SolidVertex` | cull back, no bias | LESS, write; stencil off | none |
| translucent | `TranslucentVertex`, drawn in `TranslucentRange` order | per range: cull back, or cull front when the camera is inside the object | LESS, no write; stencil single-coverage when the range sets it | ONE, INV_SRC_ALPHA |
| stroke | `StrokeSeg`, expanded to quads in the vertex shader | none | LESS; write for opaque cores only; stencil single-coverage | none for opaque cores; ONE, INV_SRC_ALPHA otherwise |
| composite | fullscreen triangle, no vertex buffer | none | no depth-stencil view bound | ONE, INV_SRC_ALPHA, RGB write mask |

Projection uses a standard `[0,1]` depth range with the snapshot's near and far planes (the recipe is in
`03-native-abi.md` § Matrix convention). Triangles that cross the near plane are clipped by the
rasterizer. A stroke segment is expanded from both endpoints' projected positions, so the vertex shader
first clips the segment to `w ≥ near` **before** dividing. Nothing is ever mirrored through the camera.

### Single coverage (stencil)

Joints, self-crossings and the overlapping walls of a tube would double the alpha of a translucent mark.
Each **layer** that must not double up (a path's halo, a path's core, or one translucent tube range) is
drawn with `stencil != ref → replace with ref`, where `ref` is the next value of one 8-bit sequence that
runs across the whole frame. The stencil is replaced only by samples that pass the depth test and are not
discarded by the dash shader. When the sequence would wrap past 255, the stencil alone is cleared and the
sequence restarts at 1. Ordinary translucent objects (box fills) draw with the stencil disabled.

### Strokes and caps

A screen-style path is a list of `StrokeSeg` records. Each segment becomes a screen-aligned quad with
half-width `halfWidthPx × pxScale`. Joins are round: a disc of the same radius covers each joint. Edges are
anti-aliased by the overlay's MSAA.

Caps are expanded **after projection**, at the endpoint's depth, using the projected tangent and the
reference-pixel scale. Path tessellation therefore stays camera-independent and cacheable.

| Cap | Geometry | Notes |
|---|---|---|
| `round` | disc of the stroke's width | |
| `dot` | disc of diameter `2 × widthPx` | |
| `arrow` | isosceles triangle, base `3 × widthPx`, height `2.6 × widthPx`, tip on the path end | The core ends at the arrow's base. The halo layer outlines the arrow. |
| `none` | flat end | |

- Caps sit on the **visible** end of the path. With `reveal`, the end cap rides the reveal front.
- A cap is never drawn where the near plane or the screen edge cut the path. Those cuts are flat.
- `tube` paths use world-sized caps: a lit cone (base `3 × diameterM`, height `2 × diameterM`) for
  `arrow`, a sphere of the tube's diameter for `round` and `dot`, and a flat disc for `none`.
- **Screen-path dashes** are computed in the pixel shader from the interpolated arc length `s` (metres)
  and the dash style, so they stay fixed to the path when the camera moves. `dash` discards the core's
  pixels in "off" intervals. Halos are never dashed.
- **Chevrons** (screen paths only): the core is drawn continuous, and one screen-space `>` mark is drawn
  over it at the midpoint of each "on" interval, pointing along the projected tangent. The mark is two
  strokes of the core's width, each `1.5 × widthPx` long, meeting at 90° at the tip, in the halo's dark
  outline colour at the core's alpha. A mark whose interval projects shorter than `4 × widthPx` is
  skipped, so distant chevrons thin out instead of turning into dots. The marks are emitted as extra
  `StrokeSeg` records with the `overlay` flag; each mark's endpoints take the arc-length position and depth
  of the core at that point, so they lie on the core. Overlay segments draw after their core with
  `LESS_EQUAL` and no depth write, so the core does not hide them while a nearer solid still does. The
  native and vector renderers draw identical geometry.
- **Tube dashes** (`kind: "dash"` only): the tessellator cuts the tube into separate pieces at the "on"
  intervals, with flat ends and no caps at the cuts, and re-cuts it when the dash scrolls. `chevron` on a
  tube is rejected with `bad_value` at `dash.kind`.

### Translucent sorting

Translucent geometry is sorted **per object**, back to front, by the distance from the camera to the
object's bounding-sphere centre. Ties are broken by the scene's `createdSeq` and then by the object's
order in its scene. Within an object, the face order is fixed for the view:

- **Box**, camera outside: back faces are culled, so only the faces turned towards the camera are drawn,
  with no self-overlap. The box reads as a tinted volume.
- **Box**, camera inside: front faces are culled, so the inner walls are drawn and the region still reads
  as an enclosure.

Intersecting translucent objects blend approximately. This is documented, not fixed: there is no
order-independent transparency in v1.

### Frame freshness

Packets are submitted at most once per publish tick and consumed at most once.

- Each binding has a strictly increasing **submission sequence** (`seq`), assigned by AngelScript. It
  orders packets independently of the script frame count, so a clear submitted in the same tick as
  geometry supersedes it.
- The DLL keeps one **pending** slot. `D3_SubmitFrame` copies the packet into the pending slot under a
  lock, replacing any older pending packet. A packet whose `seq` is not greater than the newest accepted
  one is rejected (`D3_ERR_PACKET`, `LastError` beginning `packet: seq: stale`) and does not disturb the pending packet.
- A **draw opportunity** is a `D3_DrawNow` call with the current token. At each opportunity, the DLL
  atomically **claims** the pending packet (moving it out of the slot) and draws it. A claimed packet is
  never drawn again, even if its draw failed.
- When there is no pending packet, nothing is drawn, so the frame shows no marks. A stalled publish
  coroutine therefore cannot leave old marks on screen.
- Visible content becoming empty (the last scene closes, fades out, or is hidden) makes the publish tick
  submit **one** empty packet with a newer `seq`, then stop submitting. Consuming an empty packet draws
  nothing.
- `D3_Bind` (a new binding, with a new token) resets the slot and the sequence state. `D3_Detach` clears
  the slot.

Because of this, marks are drawn only on frames for which a packet arrived. Gate G1 measures how often a
frame misses its packet (the DLL counts `missedOpportunities`); the budget is fewer than 1 in 500 frames
at a steady frame rate. If the measured count is higher, the publish point moves (`01-architecture.md`).

### Producer cache (T14b, R76)

AngelScript costs about 0.1–0.5 µs per operation on DEV Openplanet (`docs/evidence/perf-profile/`), so the
producer keeps each admitted object's **encoded** wire records, one string per section, and rebuilds an object
only when an input its tessellation reads changes:
- the object (objects are immutable; edits replace them);
- its evaluated fields (alpha, centre, dash phase, reveal, pulse, depth, colour);
- the stroke layer and dash index it continues from;
- the camera, compared whole. Boxes and spheres read the eye, translucent colours the light, and paths their caps and chevrons.

The body is assembled from the fragments and moved into the packet block with one `D3_CopyBytes`. When every
fragment and the order are as last tick, only the header is rewritten. Admission is unchanged:
- whole objects in draw order, on the same counts;
- a refused object is counted, never tessellated;
- `budgetSkipped` is unchanged.

The bytes equal a fresh encode for the same state (DEV tests `Cache_MatchesFreshEncode`, `Cache_BudgetMatchesBuild`,
and `Cache_GoldenBytes` against `tests/golden/canonical.packet` and its `canonical.packet.sha256`). Animated objects (follow, pulse, reveal, fades)
and any camera move rebuild every tick; that cost is accepted in v1. The idle tick (no scenes, the empty packet
sent) skips the snapshot and the native checks, with a full tick at least once a second
(`01-architecture.md`; spec 08 no-scenes budget).

Notes:
- **Idle snapshot:** while idle, the frame snapshot is refreshed only by that once-a-second full tick. It holds no
  camera then, so `Inspect`/`Project` read the live camera.
- **Memory:** the cache holds up to three strings per admitted object (about 2.5 MB at the 512-object mixed scene).
  Entries live only while their object is in this tick's admitted sequence (plus the over-budget entry), so the
  cache is bounded by the 4096-object limit.

v2 (recorded, not built): tessellation in the DLL from object descriptors, with a per-object transform for
animated objects, so that the AngelScript side does about 5 µs of work per object.

### Device loss, resize, and failures

- **Resize / format change:** overlay targets are recreated in the draw path when the backbuffer
  description changes. A creation failure skips this frame's draw and sets `lastError`.
- **Device removed** (`GetDeviceRemovedReason` != `S_OK` at the start of a pass, or a draw call failing
  with `DXGI_ERROR_DEVICE_*`): stop drawing, release every device object (the image becomes **idle**), report `device_lost`. AngelScript
  switches to `vector`. When the sampled pointers change and then hold steady for the stability window,
  or on a `Status {rebind:true}` request (processed at the next `Render()`), it binds again with the
  full checks.
- **Swapchain or device replaced** (the sampled pointers change while bound): `D3_Detach`, then bind
  again after the stability window.
- **Any HRESULT failure in a draw step:** skip the remaining steps, restore state, and release the
  backbuffer references. The failure is recorded in `D3_LastError` and the frame is not counted in
  `framesDrawn`; nothing is thrown.
- **The draw path never allocates from the heap,** except for resource recreation, which happens at most
  once per change and is guarded.

### State restore check

Every pass is bracketed by the full state save and restore. **Gate G2** (`08-validation.md`) seeds
sentinel state (multiple RTVs, a bound depth-stencil view, GS/HS/DS shaders, class instances, aliased
SRVs, UAVs, scissor rects, and a stencil reference) and checks for byte-identical restoration after success
and after each forced failure.

## Vector fallback

Draws in `Render()` with NanoVG, from the same `FrameSnapshot`. Every primitive is clipped in **camera
space** against the near plane before projection. (For the Camera dependency's matrix, which has `w < 0`
in front, the condition is `w ≤ −near`.) Box faces are clipped with Sutherland–Hodgman; box edges and ring
segments are clipped as line segments; a sphere whose centre is behind the near plane is culled. Nothing
is mirrored.

| Object | Vector rendering |
|---|---|
| path, `screen` | Polyline of clipped, projected points. Halo first as a wider stroke at the halo opacity, then the core. Round joins. Dashes and chevrons by splitting at projected arc-length positions. Caps as in the native table, drawn as NanoVG fills. |
| path, `tube` | As `screen`, with the width from the tube diameter projected at each segment's midpoint, plus a 1 px darker outline. |
| box | Front-facing faces filled as clipped convex polygons at the fill opacity, back to front, then the 12 edges as strokes. |
| sphere | Filled circle with the radius projected at the centre, a radial gradient for shading, and the outline. |
| ring | The evaluated ring (pulse radius and alpha included) as a clipped 48-segment polyline. |
| callout | Identical in both modes. |

The vector fallback has no depth between objects; it draws whole objects back to front. It is a degraded
mode, so it is labelled in Status and in every write tool's `render` output.

## Callouts (both modes)

Drawn in `Render()` after the vector world pass, if any, with NanoVG font `DroidSans-Bold.ttf`, loaded
once. The display rules are normative in `05-tools.md` § Callout display. Technical rules:

- Callouts must appear **above** every native mark. `D3_DrawNow` draws immediately, inside `Render()`,
  while NanoVG draw lists are rendered by Openplanet after the plugin callbacks return, so callouts are
  expected to land above native marks. Gate G3 checks this by capturing a callout whose pill overlaps an
  opaque sphere; the expectation alone is not proof.
- **If G3 fails**, native mode is not used: the renderer runs in `vector` mode with `gate_failed:G3`. v1 has no in-DLL text, so it cannot draw labels above the composite. (A later version
  could carry callout rectangles in the packet and mask the composite under them; that is backlog, not
  v1.)
- The leader endpoint is the anchor's projected point from the snapshot. An anchor behind the near plane
  has no valid endpoint.
- All coordinates are converted once from snapshot viewport pixels to NanoVG units. NanoVG draws in
  screen pixels; Openplanet's UI scale does not apply. Callout sizes use `pxScale` like every other
  reference-pixel size.

## Reserved: terrain visibility

`visibility: "terrain"` is parsed and rejected in v1 with `code: "unsupported_visibility"`. A later version
can add it by copying the scene depth once per frame at the last scene-depth bind and sampling it in the
overlay pixel shader with the reference's reversed-Z mapping. It has to be proven against frame,
render-scale and MSAA provenance first. When depth is unavailable, an object that asks for `terrain` is
**skipped** and reported; it is never drawn x-ray instead.
