# 01: Architecture

## Components

```
 agent ──MCP──► tm-control-mcp ──dispatch(local name, input)──┐
                                                               ▼
 other plugin ──import Draw3D::CreateScene(...)──────────► ┌──────────────────────────── Draw3D plugin ────────────────────┐
                                                           │ Api.as        entry points (tools + exports), one per op      │
                                                           │ Validate.as   schema + semantic validation → typed candidate   │
                                                           │ Scenes.as     scene store, ownership, revisions, TTL, epochs   │
                                                           │ Paths.as      smoothing, arc-length tables, sampling, dashes   │
                                                           │ Clock.as      per-scene playback clocks                        │
                                                           │ Frame.as      per-frame evaluation → FrameSnapshot             │
                                                           │ Tessellate.as snapshot → vertex batches (native)               │
                                                           │ Native.as     DLL load, ABI check, bind, packet submit, detach │
                                                           │ MapEpoch.as   map/editor identity → epoch counter              │
                                                           │ Vector.as     NanoVG fallback renderer                         │
                                                           │ Callouts.as   NanoVG labels, leaders, edge chips               │
                                                           │ Pack.as       tm-control-mcp registration + reconciliation     │
                                                           │ StatusUI.as   status/debug window                              │
                                                           └──────────────┬────────────────────────────────────────────────┘
                                                                          │ one packet per frame (copied by the DLL)
                                                                          ▼
                                                           ┌──────────── draw3d_<abi>_<hash>.dll ────────────┐
                                                           │ device/swapchain binding, D3_DrawNow pass,      │
                                                           │ overlay target, pipelines, composite, scene-    │
                                                           │ depth view (world layer), process registry,     │
                                                           │ stats (no hooks)                                │
                                                           └─────────────────────────────────────────────────┘
```

## Ownership

Each long-lived resource has exactly one owner.

| Resource | Owner | Created | Destroyed |
|---|---|---|---|
| Scene store (all scenes) | `Scenes.as` | on demand | close, TTL, owner loss, map-epoch change, `OnDisabled`/`OnDestroyed` |
| Playback clocks | the scene | with the scene | with the scene |
| Pack registration | `Pack.as` | `Main`/`OnEnabled` or reconciliation | `OnDisabled`/`OnDestroyed`; tm-control-mcp disappearing |
| Frame snapshot | `Frame.as` | each frame in the publish coroutine | replaced next frame |
| Native library handle, bind token, packet buffer | `Native.as` | first frame with visible native content | `D3_Detach` on unload (`07-packaging-lifecycle.md`) |
| COM references, D3D objects | the DLL | `D3_Bind` | `D3_Detach`, device loss, `D3_ReleaseAll` at the next plugin start, or the next `D3_Bind` from any Draw3D image |
| The DLL image itself | the DLL | first bind (pins itself) | never: pinned and idle until the game exits (`03-native-abi.md` § Lifetime rules) |
| Map epoch | `MapEpoch.as` | plugin start | — (a counter; reconciled before every scene access and publish) |
| NanoVG font handle | `Callouts.as` | first callout drawn | plugin unload (Openplanet frees it) |
| Status window visibility | `StatusUI.as` (one setting) | — | — |

Nothing outside `Scenes.as` holds a reference to a scene or object. Other components receive immutable
evaluated data (the `FrameSnapshot`).

## Threads and callbacks

All AngelScript runs on the game's main thread, and the DLL is only ever called from AngelScript, so it
runs there too (`03-native-abi.md` § Threading). The frame packet is copied into memory the DLL owns
before `D3_SubmitFrame` returns. The DLL never keeps a pointer into AngelScript memory.

| Callback / coroutine | Does | Must not |
|---|---|---|
| Tool dispatch / export call | reconcile the map epoch → validate → commit to the scene store → return; queue renderer requests | yield, touch the DLL, draw |
| `Update(dt)` | convert `dt` from milliseconds to seconds; advance scene clocks; expire TTLs; check owners; reconcile registration (once per second) | allocate per object per frame |
| `UpdateSceneEngine` coroutine (`Meta::StartWithRunContext`) | reconcile the map epoch; read the camera; build the `FrameSnapshot`; tessellate; submit the packet; sample the device pointers and bind when stable; process a queued renderer request | yield in the middle of building a snapshot |
| `Render()` | `D3_Bind` when the stability window completes; in native mode, read the scene-depth pointer and `D3_SetSceneDepth` (when the packet has world records), then (DEV, a `DebugTextures` view on) read the held offset's texture hops and `D3_DebugTexture` `hold`/`preview`/`request`, then `D3_DrawNow`, with no yield between; callouts; the vector fallback (overlay scenes only) when it is active | change scenes |
| `RenderInterface()` | the status window | draw world marks |
| `OnDisabled` / `OnDestroyed` | clear scenes; `D3_Detach` (non-blocking); unregister the pack | yield, throw |

Why `UpdateSceneEngine`: the reference found that camera and object state have to be sampled in the same
tick, with no yield between them, or they disagree during motion (`tm-epp-lines/README.md`, *Timing is not
a setting*). Draw3D publishes one snapshot per tick. `Render()` uses the **same** snapshot for callouts,
so labels and geometry share one camera. **Gate G1** (`08-validation.md`) proves that the native draw lines
up with this snapshot during fast camera motion, and that frames rarely miss their packet. If it fails,
the publish point moves to `RenderEarly`, which runs after the Camera dependency refreshes. Each packet is
consumed by exactly one draw opportunity (`02-renderer.md` § Frame freshness).

## The frame pipeline

1. **Clock.** `Update(dt)` advances each playing scene by `dt × 0.001 × rate` seconds (`dt` is in
   milliseconds). Paused scenes don't advance; `manual` scenes change only through `SetPlayback`.
2. **Camera.** The publish coroutine reads the current camera: `Camera::GetCurrent()`, its location, field
   of view, aspect ratio, near and far planes, and draw rectangle. If there is no camera, or its data is not
   finite, the snapshot is marked `noCamera`, nothing is drawn, and the DLL receives an empty frame.
3. **Evaluate.** For each visible scene and object, resolve anchors (sphere along a path, car pose,
   callout anchors), animation (reveal fraction, dash phase, ring pulse), and fades. The result is a list of
   evaluated objects in world space.
4. **Classify.** Each evaluated object gets a screen classification (`onscreen`, `offscreen`, `behind`,
   `tooSmall`, `noCamera`). `Draw3D.Inspect` and the callouts read it.
5. **Tessellate** (native mode). Convert evaluated objects to solid vertices, sorted translucent ranges,
   and stroke segments. Path tessellation is cached per path and per revision. Only animated parameters
   (reveal end, dash phase) are re-sliced each frame. Whole objects are admitted in draw order within the
   packet and geometry budgets (`03-native-abi.md` § Producer budget).
6. **Submit.** One `D3_SubmitFrame(packetPtr, bytes, token)` call, with the next sequence number.
7. **Render().** Callouts are drawn from the snapshot. In vector mode, strokes and shapes are drawn as well.

When no scene is visible, the pipeline does no work. On the first tick with nothing left to draw, it
submits one empty packet (so nothing old can be drawn), then stops submitting. The DLL is not loaded until
the first scene with native content exists.

## Decisions and rejected alternatives

| Choice | Rejected alternative | Reason |
|---|---|---|
| Scenes with atomic edits | One tool per primitive | Compositions appear piece by piece, need many calls, and are hard to retry or clean up. |
| | Whole-scene replace only | Small edits resend everything, and concurrent callers overwrite each other. |
| Own DLL, end-of-frame pass from `Render()` (`D3_DrawNow`) | Script-only NanoVG | No filled 3D volumes, no correct overlap between objects, poor tubes and spheres. Kept as the fallback. |
| | Copy the whole `epp-3d` renderer | Brings the mesh loaders, scene-pass timing, and a large untested surface for features v1 doesn't need. |
| | Scene pass (draw before post-processing) | One frame of lag during camera motion; multiple dispatches per frame can over-blend translucent content. **Revisited by R77/R78 and still deferred (v2):** it is the only way to draw *under* the game's UI, but it needs process-lifetime vtable hooks (slots 8, 33, 34, 53) chained with EppLines' and XppRender's. XppRender's hook stays installed after unload (T14 I6), and Windows rewrites slot 53. The world layer gets depth from option A instead (next row). |
| `world` layer: sample the game's finished scene depth at Present (R78) | Copy the depth from a scene-pass hook (epp-3d `snap`/`occ`) | No hook, no lag (the same snapshot camera as the overlay), and no new lifetime. Cost: marks stay over the UI, and the depth must be proven to still be this frame's at Present (G8, G9). |
| | Delegate to `epp_lines.dll`'s scene pass (owner raw-mesh API, `EPP_MESH_PASS_SCENE`) | Deferred. Its blend is additive only, so there are no translucent fills or halos. Animated marks need a whole-mesh update every tick. It depends on a DLL whose hooks and lifetime belong to EppLines/XppRender (a runtime dependency the plan forbids). It has B's one-frame camera lag. |
| | Native game objects | Deferred: no translucent volumes, screen-width strokes or per-frame animation, and it mutates the map. |
| Required `layer` per scene, `SetLayer` tool (R77) | A default layer, or a per-object `visibility` | A silent default hides a choice with visible consequences (occlusion, and world scenes being skipped in vector mode). A per-object field has no v1 use, because callouts sit above both layers. |
| Private overlay target, composited | Draw straight onto the backbuffer | Without a depth buffer, our own spheres and boxes overlap in submission order, and pairing the backbuffer with an offscreen DSV fails under Proton. |
| JSON across plugin boundaries | `shared_exports` classes | Shared-class reload bugs (the "shared class definition changed" errors that force a game restart). `tm-epp-lines` disabled its shared exports for this reason. |
| Required `tm-control-mcp` dependency | Optional MCP | Simpler; every target user has the bridge. Revisit if a non-MCP consumer appears. |
