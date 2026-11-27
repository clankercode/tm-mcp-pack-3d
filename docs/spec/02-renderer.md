# 02: Renderer

The renderer turns one `FrameSnapshot` per frame into pixels on the game's frame. There are two
implementations behind one interface:

| Mode | Draws | Chosen when |
|---|---|---|
| `native` | world geometry through the pack's DLL, drawn from `Render()`; callouts through NanoVG | the build profile matched, the DLL loaded, the ABI matched, the native path is eligible (§ Draw path), and binding succeeded |
| `vector` | everything through NanoVG, from projected points | the native renderer is unavailable or turned off (setting `Renderer: auto | native | vector`) |
| `off` | nothing | no camera, or rendering turned off by the setting |

The `off` row is reserved: v1 never reports it — with no camera the mode stays `vector` or `native` and
Status says `camera.available: false` instead — but the Status `renderer.mode` enum keeps it (`05-tools.md`
§ Published schemas) so the reserved value stays documented.

`Draw3D.Status` reports the mode in use and, if it isn't `native`, the reason: `unsupported_build:<exe>`,
`dll_missing`, `abi_mismatch`, `binding` (waiting for the stability window), `bind_failed:<detail>`,
`device_lost`, `disabled_by_setting`, `signature_mode`, `bad_format:<fmt>`, or `gate_failed:G<n>`.

Every scene is on one of two **layers** (R77/R78; `04-scene-model.md` § Scenes):

| Layer | Drawn | Occluded by the game's world | Draws over the game's UI |
|---|---|---|---|
| `overlay` | in every mode | no (x-ray) | yes |
| `world` | in `native` mode, only while the scene depth is available (§ World layer) | yes, by the game's finished scene depth | yes (v1 limitation; § World layer) |

The renderer mode and the world layer's availability are separate: Status reports both (`05-tools.md` § Status).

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
module, textures, and the logging file writer. **v1 installs no hook of any kind.** The world layer keeps
that rule: it samples the game's scene depth at Present instead of copying it from inside a hook (§ World layer).

New in this DLL:

- a **private overlay target**: an MSAA colour texture and a matching depth-stencil texture, sized to the
  backbuffer;
- four pipelines: **solid** (lit triangles), **translucent** (unlit, premultiplied alpha), **stroke**
  (screen-space quads with caps), and **composite**;
- one-shot, sequence-ordered packet consumption (§ Frame freshness);
- the **world-layer depth test**: a read-only view of the game's scene depth, sampled in every pipeline's
  pixel shader for world-layer fragments (§ World layer);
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
   `tm-epp-lines/src/Helpers.as`), and the `sceneDepth` chain for the world layer (§ World layer; a
   profile without it makes the world layer `unsupported_build`). An **unknown build performs no private read** and stays in `vector`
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
The **world layer** is a separate eligibility on top of native: G8–G10 (`08-validation.md`), in its own
gate table. Until they pass it is available only in `DEV` builds; otherwise world scenes are skipped with
`gate_failed:G<n>`, while overlay scenes keep drawing.

**Not in v1: a Present hook.** A Present hook would have to sit above Openplanet's own slot-8 hook, which
is generated code in anonymous memory, not in `Openplanet.dll`, and above any other hook already in the
chain; none of them can be proven to stay callable for the process lifetime. A hook could only be removed
safely if no thread can still be holding its address. Neither can be guaranteed today, so a Present path is
backlog (`brief/04-ideas-backlog.md`), and only with a qualified forwarding chain.

### Pass order

```
if not bound, or no claimable packet → return                  # DEV exception below
claim the newest pending packet (one-shot; see Frame freshness)
if the packet is empty → return                                   # nothing to draw; DEV exception below
take the swapchain's current backbuffer and create its render-target view
save context state (full)
ensure overlay targets match the backbuffer size and format (recreate on change)
clear overlay colour to (0,0,0,0), depth to 1, stencil to 0
if the packet has world-layer records: bind the scene-depth view (PS slot t0) when it is valid
                               and in band; otherwise skip every world record (§ World layer)
1. solid batch                 depth test LESS + write; opaque
2. stroke cores (opaque only)  depth test LESS + write; no stencil
2b. chevrons on opaque cores   depth test LESS_EQUAL, no write; own stencil layer
3. translucent ranges          sorted back-to-front; depth test, no write; premultiplied source-over;
                               stencil single-coverage only on ranges marked singleCoverage
4. stroke halos, then translucent cores, then their chevrons
                               depth test LESS (LESS_EQUAL for chevrons), no write;
                               stencil single-coverage per layer; before a halo of an
                               opaque core, its core replayed into the stencil only
                               (in steps 1–4, world-layer fragments run the scene-depth test first)
unbind the scene-depth view
resolve overlay MSAA → resolved colour
composite onto the backbuffer RTV (no depth-stencil view bound), RGB write mask
restore context state
release the backbuffer and its view
```

**DEV exception (R84).** While any `DebugTextures` view is held (`depth-fullscreen`, `depth-inset` or `color-inset`;
`09-debug-textures.md`), neither early return applies. With no claimable packet, or an empty one, the pass
continues with no marks: the composite draws only the depth view (full-screen), or the frame is passed through
with the inset drawn on it. Nothing is claimed twice, `framesDrawn` and `missedOpportunities` keep their
meaning (they count marks), and a release DLL has no such view.

Path layer depth: a path's halo, core and chevrons lie on one depth surface, so depth alone cannot order them.
Rounding of a long, thin segment's depth near 1 (the game's near plane is 0.05 m) spans a few D24 steps, so
exact ties broke both ways on long single-segment routes: the halo showed through the core and the core through
its chevrons (tm-map-pack-presentations, 2026-11-27). And a halo's discs and arrow overhangs are wider than its
core's, so on a route seen nearly end-on they lay over the core of the spans behind, metres nearer than it.
- **A halo never covers its own core: by stencil, not depth.** Immediately before a halo layer the pass replays
  its core layer's records into the stencil only: colour write mask 0, depth `LESS_EQUAL` with no write,
  stencil `ALWAYS` → replace with the halo's `ref`. The replay uses the same records, shaders, rasterizer and
  depth target as the core's draw, so it reproduces the core's written depth codes exactly and stamps every
  sample where the core is visible; dash and world-test discards run as in the core's draw. The halo then draws
  with its usual single coverage (`stencil != ref`), so it skips those samples, per MSAA sample, whatever the
  halo's width, caps, joins or depth precision. One `ref` serves both draws, so no wrap clear falls between.
  Opaque chevrons (step 2b) and translucent ranges (step 3) between the core and the halo write no depth, so
  the replay still meets the core's depth there. Cost: one extra instanced draw of the core per halo layer.
  Where another opaque object ties the core's depth code exactly, the replay may stamp it too and trim the halo
  there; it never lets a halo over its core.
- **Which halo.** The renderer finds it in the packet, with no flag on the wire: a blended, non-overlay stroke
  layer directly followed by an opaque, non-overlay core layer on exactly the same segments (the same count,
  each record's ends and arc lengths bit-equal, the same scene layer). The producer emits a path's halo and core
  layers so. A blended layer that matches an opaque layer this way without being its halo (two paths on
  identical segments, a translucent one directly before an opaque one) is drawn as that core's halo.
- **Chevrons win their ties by depth:** an opaque core's chevrons are pulled toward the camera by 4 D24 steps
  beyond their slope pull (below), a blended core's by 1. At 200 m with the game's planes 4 steps are about
  0.19 m of view depth; the cost grows as `z²` (about 4.8 m at 1 km): a solid less than that in front of a core
  can let its chevrons show through. Such a solid is touching the route at that distance.
- Translucent cores, rings and other blended strokes keep their own depth: they write none and tie with nothing.

Chevron depth: an overlay segment's NDC depth is pulled toward the camera by its own depth slope across
the stroke half-width (`|z1 − z0| / lengthPx × halfWidthPx`, plus 4 D24 steps, or 1 step for a blended
mark) before the
`LESS_EQUAL` test. The mark's wings sit at different points along the line than the core pixels under them, so on a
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
| stroke | `StrokeSeg`, expanded to quads in the vertex shader | none | LESS; write for opaque cores only; stencil single-coverage except for opaque cores | none for opaque cores; ONE, INV_SRC_ALPHA otherwise |
| composite | fullscreen triangle, no vertex buffer | none | no depth-stencil view bound | ONE, INV_SRC_ALPHA, RGB write mask |

Projection uses a standard `[0,1]` depth range with the snapshot's near and far planes (the recipe is in
`03-native-abi.md` § Matrix convention). Triangles that cross the near plane are clipped by the
rasterizer. A stroke segment is expanded from both endpoints' projected positions, so the vertex shader
first clips the segment to `w ≥ near` **before** dividing. Nothing is ever mirrored through the camera.

### Single coverage (stencil)

Joints, self-crossings and the overlapping walls of a tube would double the alpha of a translucent mark.
Each **layer** that must not double up (a path's halo, a translucent core, chevrons, or one translucent tube range) is
drawn with `stencil != ref → replace with ref`, where `ref` is the next value of one 8-bit sequence that
runs across the whole frame. The stencil is replaced only by samples that pass the depth test and are not
discarded by the dash shader. When the sequence would wrap past 255, the stencil alone is cleared and the
sequence restarts at 1. Ordinary translucent objects (box fills) draw with the stencil disabled, and so do
opaque stroke cores: an opaque write cannot double, and single coverage let the first of a core's overlapping
primitives (a farther span's join disc or arrow) block a nearer one, leaving the core's depth there too deep
for its halo (a route seen end-on, 2026-11-27). An opaque core layer still advances `ref`, unused.

### Strokes and caps

A screen-style path is a list of `StrokeSeg` records. Each segment becomes a screen-aligned quad with
half-width `halfWidthPx × pxScale`. Joins are round: a disc of the same radius covers each joint. Edges are
anti-aliased by the overlay's MSAA. Discs and an arrow's overhang past its segment's other end are flat at
their end's depth; a halo's never cover its own core (see "Path layer depth").

Caps are expanded **after projection**, at the endpoint's depth, using the projected tangent and the
reference-pixel scale. Path tessellation therefore stays camera-independent and cacheable.

| Cap | Geometry | Notes |
|---|---|---|
| `round` | disc of the stroke's width | |
| `dot` | disc of diameter `2 × widthPx` | |
| `arrow` | isosceles triangle, base `3 × widthPx`, height `2.6 × widthPx`, tip on the path end | The core ends at the arrow's base. The halo layer outlines the arrow. The core's trimmed end and the arrow's base corners take the segment's own depth and arc length at the base (perspective-correct), not the tip's: on one long receding segment the tip is far behind the base. An arrow longer than its segment on screen is cut where it passes the segment's other end: the part over the segment follows the segment's depth, and the overhang takes that end's depth (all of it, when the segment projects to a point). A halo's never covers its own core ("Path layer depth"). |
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
- the stencil layer (`stencilLayer`) and dash index it continues from;
- the camera, compared whole. Boxes and spheres read the eye, translucent colours the light, and paths their caps and chevrons.

The body is assembled from the fragments and moved into the packet block with one `D3_CopyBytes`. When every
fragment and the order are as last tick, only the header is rewritten. Admission is unchanged:
- whole objects in draw order, on the same counts;
- a refused object is counted, never tessellated;
- `budgetSkipped` is unchanged.

The bytes equal a fresh encode for the same state (DEV tests `Cache_MatchesFreshEncode`, `Cache_BudgetMatchesBuild`,
and `Cache_GoldenBytes` against `tests/golden/canonical.packet` and its `canonical.packet.sha256`). Animated objects (follow, pulse, fades)
and any camera move rebuild every tick, except screen-style paths; that cost is accepted in v1. A screen path's span
records are encoded once over the whole route, and its key leaves out reveal, dash phase and camera. Each tick
re-encodes only the first and last record of each stroke layer and its dash record, and splices the rest from that base
(perf step 1, `Cache_PathSliceReusesAcrossRevealDashCamera`). A chevron path also regenerates its marks when the
camera, reveal or phase changes. Marks are keyed on a camera epoch, which is bumped on every camera change, so a
path refused by the budget at a new camera never reuses marks made at an older one (perf step 2,
`Cache_ChevronSliceMatchesFresh`, `Cache_ChevronOverflowThenAdmitAtNewCamera`). The idle tick (no scenes, the empty packet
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
mode, so it is labelled in Status and in every write tool's `render` output. It draws `overlay` scenes
only. `world` scenes are skipped and reported, never drawn x-ray (§ World layer).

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

## World layer (R77, R78)

A `world` scene's geometry is hidden wherever the game's own world is nearer. It is drawn in the same
`D3_DrawNow` pass as everything else, at Present, with one extra test: each world-layer fragment is compared
with the game's **finished scene depth** for that pixel and discarded when the game's surface is nearer.
No hook is installed and nothing is copied from inside the game's frame. The world layer replaces the
reserved `visibility: "terrain"` field, which is removed as redundant (`04-scene-model.md` § Objects). The
test is epp-3d's present-pass occlusion (a depth `Load` at `floor(SV_Position.xy)` with the reversed-Z
mapping; `epp-3d/src/depth_sample.cpp`, `README.md` *The two passes*), applied to the game's own depth
instead of a hooked copy.

### Why at Present, without hooks (R78)

| Option | Verdict | Reason | Cost if wrong |
|---|---|---|---|
| **A. Sample the scene depth at Present** (chosen) | v1 | No hook, so the image lifetime, reload, unload and EppLines coexistence rules stay exactly as they are (§ Draw path, `07-packaging-lifecycle.md`). The pass keeps this frame's snapshot camera, so occlusion has no lag if the depth is this frame's (Gate G9). | The scene depth may be stale, cleared or reused by the time Present runs. Then G8/G9 fail, world scenes are skipped and reported, and the layer API still lands (R78). |
| B. Own vtable hooks (epp-3d scene pass: slots 8, 33, 34, 53) | v2 | Process-lifetime hooks make the DLL effectively unloadable. They chain with EppLines' and XppRender's slot patches (XppRender's slot-8 hook stays installed after its plugin unloads, T14 I6). D3D11 on Windows rewrites slot 53 on the heap vtable. The scene pass draws with the previous frame's camera (about 10 px at 27.8 m/s, 30 m abeam, 60 fps; epp-3d README). | Marks stay over the UI in v1 (below). |
| C. Delegate to `epp_lines.dll`'s scene pass through its owner mesh API (`EppMesh_OwnerAcquire`, `OwnerCreateRaw`/`OwnerUpdateRaw`, `OwnerAddInstance`, `OwnerSetFlags` with `EPP_MESH_PASS_SCENE`; `epp-3d/include/epp_mesh.h` at `68a60a9`) | deferred | Feasible in shape: raw vertices carry linear RGBA colour (36-byte vertex: position, normal, uv, colour) and there is `EPP_MESH_BLEND_ADD`. But that blend is additive only: there is no premultiplied source-over, so translucent box fills and halos can't match the overlay. Animated geometry is a per-tick `OwnerUpdateRaw` of whole meshes. The world layer would exist only while EppLines/XppRender has loaded and hooked that DLL, whose lifetime and hook chain we don't own. Draw3D would need a runtime dependency the plan forbids. It inherits B's one-frame camera lag. | — |
| D. Native game objects (items, blocks, ghosts) | deferred | No filled translucent volumes, screen-width strokes or per-frame animation; it mutates the map. | — |

**What option A does not give: being under the UI.** Both layers draw **over** the game's UI (editor
toolbars and inventory, manialinks such as the HUD and the pause menu) and over Openplanet's own UI. This
is a documented v1 limitation, stated in Status (`layers.world.overUi`) and in the tool descriptions.
Without hooks there is nothing to mask with:
- Openplanet has no callback earlier in the frame: `RenderEarly` is `Render` called before the other
  plugins, still at Present (Openplanet docs, *Plugin callbacks*).
- The game draws its UI straight into the LDR chain and the backbuffer (trace b194–b201,
  `research/tm2020/dx11-render/06-frame-graph-draw-order.md`). There is no separate UI texture or coverage
  mask in the trace, and none reflected in `OpenplanetNext.json`.

The G-native captures (c30512a) recorded the order: world < game UI < Draw3D marks < Openplanet windows.
Drawing under the UI needs the scene pass (option B), recorded as v2. Since the pass is after
post-processing, world marks are not graded and do not bloom, the same as the overlay.

### Finding the scene depth

The game's main-view depth is a `CPlugBitmap` in the viewport's vision resources. Openplanet reflects it as
`CVisionResourceFile.BitmapHyperZ`. E++ recorded the resource behind it: `R32G8X24_TYPELESS`, bind flags
`DEPTH_STENCIL | SHADER_RESOURCE` (0x48), 4× MSAA at 3440×1440 (`tm-editor-plus-plus/codegen/Game/
Viewport_notes.txt`). The dx11 frame trace measured the scene depth as a D32S8 resource of the scene size,
in reversed-Z (`research/tm2020/dx11-render/06-frame-graph-draw-order.md`).

- **Reading the pointer.** The pointer chain from `CDx11Viewport` to the `ID3D11Texture2D` is private. Like
  the device offsets, it is part of the **build profile** (`sceneDepth` chain, § Binding step 1), and Task 17
  probe P1 confirms it. The E++ structs (`tm-editor-plus-plus/src/DevStructs/Game/Viewport.as`,
  `codegen/Game/Viewport.xtoml`, `codegen/Plug/CPlugBitmap.xtoml`) name the slots, and the live probe
  (P1, `docs/evidence/world-layer-probes.md`) fixes the addresses for the verified build:
  - viewport `+ 0x1640` → `CPlugBitmap` (the scene depth; **measured** — the E++ `+0x1620` HyperZ and
    `+0x16C0` DepthBuffer slots are null in this build; `DepthBuffer` at `+0x16C0` remains the alternative
    slot a future build may use). Openplanet also reflects a nod at `CVisionResourceFile.BitmapHyperZ`
    (`viewport + 0x1170`), which is a typed cross-check that the raw read found the same nod.
  - bitmap `+ 0xA8` → the render info (E++ `DRenderInfo`, about 0x280 bytes);
  - render info `+ 0x258` → `ID3D11Texture2D`.

  E++'s `viewport + 0x15C8` ("ReShade identifies this as the depth buffer, ptr matches") is the second
  candidate. The dx11 research gives a third route, `CPlugBitmap + 0x178` → the GPU descriptor, whose
  typed SRV is at `+0xD8` and DSV at `+0x118` (`dx11-render/02-textures.md`). Only the texture pointer
  crosses the ABI; the DLL makes its own view. An unknown build reads nothing, and its world layer is
  unavailable. Each hop uses `Dev::SafeReadUInt64` and must be non-null and 8-byte aligned.
- **No FID route.** Max recalled a `HyperZ.Texture.gbx`-like FID. The FID would give the `CPlugBitmap` nod
  that the viewport already points at, not its GPU texture, so the private hops from the bitmap are needed
  either way. P1 logs whether `Fids::GetGame`/`GetFake` resolve such a FID (a typed cross-check of the
  bitmap nod only).
- **Sampling.** `Render()` reads the chain on every frame that has world content, then calls
  `D3_SetSceneDepth(ptr, token)` and `D3_DrawNow(token)` in the same callback, with no yield between them.
  This is the binding rule (§ Binding step 0): inside Present the game cannot free or replace a texture it
  has just rendered with. A render-scale change or a resize therefore shows up as a new pointer on the next
  frame. The publish tick doesn't sample it, because a pointer sampled there could be freed before
  `Render()` uses it. A null pointer clears the depth view.
- **Lifetime.** The DLL caches the view, keyed by the texture pointer and its description. A view holds a
  reference to its texture, so a cached address can't be reused by another resource. The view is released
  when the pointer changes, on `D3_SetSceneDepth(0)`, on detach and on device loss. After a render-scale
  change, the old scene depth stays alive for one frame longer than the game needs it.
- **Checks in the DLL** (`03-native-abi.md`), all before the texture is used:
  - the same structural checks as binding: committed memory, a readable vtable, and entries in the D3D11
    runtime module that holds the device;
  - `QueryInterface` for `ID3D11Texture2D`, and `GetDevice` equal to the bound device;
  - `GetDesc`: a typeless depth format the DLL can view (`R32G8X24_TYPELESS`, `R24G8_TYPELESS`,
    `R32_TYPELESS`); `BindFlags` including `DEPTH_STENCIL` and `SHADER_RESOURCE`; `ArraySize` 1; and the
    **scene band**: the aspect ratio within 1 % of the snapshot viewport's, and a linear scale in
    `[0.5, 2.0]`. The band is epp-3d's `main_scaled` rule (`README.md`, *Finding the main view*): render
    scale makes the scene smaller or larger than the backbuffer.

  The DLL then creates its own shader-resource view (`R32_FLOAT_X8X24_TYPELESS`,
  `R24_UNORM_X8_TYPELESS` or `R32_FLOAT`; `TEXTURE2DMS` when `SampleDesc.Count > 1`). It never binds the
  texture as a render target or depth-stencil view and never writes it. The pass binds its own targets
  before it binds the view, so the scene depth is never bound for output while it is read, even if the
  game left it bound.
- **Risk.** If the game reuses or clears this resource between the end of the world render and Present,
  the depth read is wrong. Examples would be a 3D UI camera (`m_IsOverlay3d`), the editor's helpers, or
  a menu preview. G8 checks this in the editor, playground, replay and pause menu.

### The depth test

World-layer records carry a layer bit (`03-native-abi.md` § Frame packet). Their pixel shaders run the
test below **before** colour output, in every pipeline (solid, translucent, stroke and chevron). Overlay
records skip it.

```
p      = floor((SV_Position.xy − viewport.xy) × depthSize / viewport.wh)   # scene-depth texel
dScene = for each sample s of the texel: the game's reversed-Z value; take the smallest (farthest)
zScene = linearise(dScene)                       # metres along the view axis (below)
zFrag  = the fragment's view depth, from its clip w
discard when zScene < zFrag − slack(zFrag)        # the game's surface is nearer
slack(z) = worldSlackM + worldSlackPerM × z       # header fields; producer defaults 0.10 m and 0.002
```

- **Linearising.** The default is reversed-Z with the packet's validated finite planes (`nearZ`,
  `farZ`, the `CHmsCamera` planes the snapshot carries): `z = n·f / (n + d·(f − n))`. The infinite-far
  form `z = n / d` (the reference's `mesh_depth_row` when no far plane is published) is used only if P2
  shows that the game's projection is infinite-far.
  - **Why the infinite form is not the fallback.** Read against a finite projection, `n / d` returns
    `z·(f − n)/(f − z)`. That is too far by `z·(z − n)/(f − z) ≈ z²/f`. epp-3d measured about 24 m at
    1 km, against 2.1 m of slack there. The error biases toward visibility: the game's surface reads
    farther away, so a mark up to about `z²/f` behind it still shows. The opposite mistake (a finite form
    against an infinite game) is the same size and biases toward hiding.
  - **P2 must therefore tell the forms apart.** At distances where `z²/f` is well below the slack the
    two are equal, so P2 samples a known surface at 10 m, 50 m and at least 500 m (or the farthest the map
    allows). It fits `n` and `f` directly. At 500 m and `f` ≈ 40 km the forms differ by about 6 m, far
    above both the slack (1.1 m) and the sampling noise. If no far sample can be had, P2 is inconclusive:
    the finite packet form stays, and `docs/evidence/world-layer-probes.md` records that occlusion beyond
    about 200 m is unverified.
  - **The fitted planes must match the header planes.** P2 compares the fitted `n` and `f` with the
    snapshot's `CHmsCamera` planes (the packet's `nearZ`/`farZ`), within 1 % each. On a mismatch it records
    both. If the fitted planes relate to the camera's by a stable rule (a constant, or a fixed ratio, in
    every context), the producer applies that rule and records it. Otherwise the world layer is
    unavailable (`gate_failed:G8`). The shader never linearises with planes that P2 has not matched.
- **Strokes are tested per fragment**, as solids are: each stroke fragment, chevron wings included, uses its
  own pixel and view depth (`1/w` interpolated without perspective, exact along the projected line; a chevron's
  private depth pull leaves `w` alone). f10a2f0 tested a stroke at its centreline point instead, so that a route
  just above a road kept its whole width side-on (the rays through its lower edge meet the road in front of the
  line). It cut occluders in blocks across the stroke's width instead of along their silhouette (the School #01
  start-block arch, user report, 2026-11-27), and no allowance based on the distance from the line is right at
  every camera angle: at grazing angles the lower edge's ray meets the road many metres nearer than the line
  (design review, 2026-11-27). So a route lifted less than about one half-width above a surface, seen side-on,
  loses the part of its width that lies below that surface's silhouette, as a solid would. Lift routes by at
  least their half-width at the filming distance, or accept the trimmed edge.
- **`d = 0`** (cleared, the sky) is "infinitely far": nothing hides the fragment.
- **MSAA.** The scene's sample count is independent of the overlay's. A fragment is hidden only when
  **every** scene sample of its texel is nearer (the smallest `d` is the farthest sample). So at a
  silhouette a mark may overdraw the occluder's edge by up to one scene texel, but it never loses pixels
  that are visible. The overlay's own 4× MSAA still smooths edges between marks. Edges against the world
  are as sharp as the scene depth's texels.
- **Slack.** Marks are often placed on or just above game surfaces: a route on the road, a box around a
  block. Without slack they would flicker against the surface (z-fighting). The defaults hide a mark only
  when the surface is more than 10 cm, plus 0.2 % of the distance, in front of it (2 m at 1 km). Cost if
  wrong: marks poke through thin geometry (lower it) or flicker on surfaces (raise it). It is two header
  floats, so tuning needs no DLL rebuild.
- **Writing depth.** World-layer solids and opaque cores still write the **private** overlay depth. A
  discarded fragment writes nothing, so the visible part of a half-buried sphere still hides marks behind
  it. Both layers share the private depth buffer, so marks hide each other by real distance whatever their
  layer. The layer decides only whether the **game's** depth can hide a fragment.
- **What hides marks.** Only depth-writing game geometry: blocks, items, terrain, cars. Water, glass and
  other translucent game surfaces normally don't write depth, so marks show through them. EppLines' and
  epp-3d's meshes depth-write into their own copy, not into the game's buffer, so they don't hide world
  marks either.
- **Unbinding.** The depth view is unbound before the state restore, so the game's own bindings come back
  exactly as they were (G2 sentinels).

### When the scene depth is unavailable

The world layer never falls back to x-ray. When there is no usable scene depth, world scenes are
**skipped and reported**. This covers: `vector` or `off` mode; an unknown build; a failed check; the scene
band missed; G8–G10 not passed; or a `D3_SetSceneDepth` error. A skipped scene's callouts are skipped too,
so a scene is never half drawn. It is reported in:
- Status `layers.world: {available: false, reason}` (`05-tools.md` § Status);
- every write tool's `render.world`;
- Inspect: object state `layerUnavailable`.

The DLL enforces the same rule on its own side: it draws no world-layer record without a valid depth view,
and counts the frame in `D3Stats.worldSkipped`.

Reasons: `not_native`, `unsupported_build:<exe>`, `gate_failed:G<n>`, `not_found` (the chain read null),
`bad_texture:<detail>`, `out_of_band:<w>x<h>`, `device_lost`. The setting `World layer: auto | off` turns
it off (`disabled_by_setting`).

**Vector mode.** The vector renderer has no depth, so in `vector` mode world scenes are skipped (R77:
"never silently x-ray"). A caller that wants such a scene visible in every mode sets its layer to `overlay`
(`Draw3D.SetLayer`). This matters in release builds: native needs Openplanet's developer access (`Dev::`
and `Import::`), so on a game without it every world scene is skipped. The consumer migration note says so
(`consumer-migration-r77.md`).

### Callouts on world scenes

Callouts are NanoVG, drawn after the pass, so they stay on top in both layers. A world scene's callout is
drawn even when its anchor is behind terrain; `Inspect` reports `occlusion: "unknown"`, as before.
Occlusion-aware callouts (hiding the label or showing a hollow dot when the anchor is hidden) need a CPU
readback of the scene depth with 1–2 frames of latency. They are backlog item 11, not v1.

### Frame alignment (the lag question)

Overlay and world marks share one pass, one snapshot and one camera. The snapshot camera is aligned with
the presented frame (G1: ≤ 1.43 px worst offset under a 90°/s orbit). World occlusion therefore lags only
if the scene depth read at Present belongs to another frame. Gate G9 measures this directly, under orbit,
car and pan motion: the offset between the occluder's silhouette in the game's image and the edge where
the world mark is cut must be ≤ 1 px with a still camera and ≤ 2 px in motion at 1080p, per frame. The
still bound is one depth texel at render scale ≥ 100 %. At render scale 50 % one depth texel spans 2
screen pixels, so both still bounds (G8 and G9) become 2 px there, and the motion bound becomes 3 px. The motion bound matches G1's camera-alignment
budget, and it covers MSAA edge coverage on both images. As a scale: one frame of stale depth under a
90°/s orbit at 60 fps is 1.5° of view, about 20 px at a 70° vertical field of view on 1080 px
(`f = 540 / tan 35° ≈ 771 px`). G9 can't miss that. There is no extrapolation, because there is no lag to
correct. If G9 fails, the world layer is unavailable with `gate_failed:G9`; it does not ship with lagged
occlusion.

### Verified contexts (R102)

What v1 claims, and what it does not. The world layer is **verified live at render scale 100 % with game
anti-aliasing off**, in the stadium editor (including the strict editor variant), in playground/test-drive,
and with the pause menu open as a backdrop (the menu over the live game; `gates.md` G8). **Not verified
live** (the reasons are recorded in `gates.md` G8):

- **replay** — the verification lease exposes no replay loader (tm-control-mcp has no replay tool);
- **true pause** — `ControlPause`'s programmatic menu does not freeze the clocks in this build, so a
  genuinely paused frame was never held (the menu-backdrop observation above is what the run recorded);
- **solo play** — the harness now drives an Openplanet School mode map named by `DRAW3D_SOLO_SCHOOL_MAP`
  and records NOT TESTED when none is configured; the earlier solo row was withdrawn (it had loaded an
  official campaign map);
- **render scale 50 %/200 % and AA on** — the lease exposes no programmatic path to the game's render-scale
  or AA settings (the video settings live in the profile Gbx), so the strict cut-edge metric was measured
  at 100 %/AA-off only.

In the unverified contexts the risk is bounded to **edge accuracy, and it is unmeasured**: the shader maps
screen pixels to depth texels by scale (`floor((pos − viewport.xy) × worldMap.xy / viewport.zw)`,
`pipelines.cpp:65`), so at a scale other than 1.0 a screen pixel reads the neighbouring depth texel, and
the MS path is covered by the native render suite (never-x-ray, the smallest-`d` rule, offscreen). The
never-x-ray invariant itself holds in **every** context, verified or not, because the DLL fails closed: a
world record with no valid, in-band scene-depth view is discarded and the frame is counted in
`worldSkipped` — the world gate table and `D3_SetSceneDepth(0)` both land on that same path.
