# 04: Ideas backlog

Ranked by usefulness to agents per unit of work. None of this is v1. Each item notes what it would need,
so the v1 design leaves room for it without implementing it.

| # | Idea | Value | Needs |
|---|---|---|---|
| 1 | **Terrain occlusion** (`visibility:"terrain"`): marks hidden behind hills and buildings, optionally with a faint x-ray ghost. | Makes marks honest in wide shots. | A proven same-frame depth copy, the reference's reversed-Z mapping, and a render-scale and MSAA check. The field is already reserved in the schema; v1 rejects it with `unsupported_visibility`. |
| 2 | **Car trail recorder**: `trail {anchor:{car:"viewed"}, lifeSec}` leaves a fading ribbon behind the car. | "Here is where I drove." | Per-frame point append inside the pack, using a ring buffer. No API change, just a new kind. |
| 3 | **Block / item anchors** (`anchor:{block:[cx,cy,cz]}`, `{item:index}`), plus `box:{aroundBlock:...}`. | Agents think in blocks, not metres. | Coordinate conversion (32×8×32 m, Y offset −64) and an optional Editor++ lookup. |
| 4 | **Live text bindings** in callouts (`"{car.speed:0} km/h"`). | Readouts without per-frame `ApplyScene`. | A small, safe expression evaluator over a fixed set of readouts. |
| 5 | **Screen-space overlays**: a darkening vignette around a subject, and a lower-third that references a scene object. | Directs attention. | A NanoVG layer. This overlaps with Presentations captions, so agree ownership first. |
| 6 | **Arrow3D and labelled axes** (gizmo-like XYZ arrows at a point). | Debugging and explanations. | A cone mesh, plus callouts on the tips. |
| 7 | **Grid / plane** (a measured grid on the ground or a wall). | Scale reference. | A screen-width line batch. |
| 8 | **Bursts and sparkles** at an event (checkpoint, finish). | Delight in demos. | A sprite pass with additive blending: new native pipeline work. |
| 9 | **Glow / bloom look** (scene-graded marks). | Cinematic shots. | The reference's scene pass, which lags the camera by one frame during motion. Opt in per object only. |
| 10 | **3D text** (labels lying in the world, for example painted on the road). | Signage. | A glyph atlas in the DLL. |
| 11 | **Occlusion-aware callouts** (hollow dot plus "(hidden)" when the anchor is behind terrain). | Honest labels. | Item 1, plus a depth read-back with 1–2 frames of latency. |
| 12 | **Imported meshes / props** (`.glb`). | Mock-ups. | The reference's mesh loader. A large surface, so do this last. |
| 13 | **Present-hook draw path**, for a game or Openplanet build where drawing from `Render()` fails Gate G0. | Native rendering where `drawNow` is not possible. | A hook above Openplanet's own slot-8 thunk, which is generated code outside `Openplanet.dll`. Needs a qualified, process-lifetime forwarding chain (exact Openplanet and EppLines builds), a hook that is never removed, and a host phase that excludes `ResizeBuffers` during the pass. Round-3 review of the v1 spec found each of these unproven, so v1 ships without hooks. |

Keep a pattern here, and do not implement it, when it can be composed from existing primitives in the
consumer (see [03-composition.md](03-composition.md)).
