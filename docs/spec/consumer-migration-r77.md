# Consumer migration: Draw3D ApiVersion 2 (R77 layers)

For `tm-mcp-pack-presentations`, the only consumer. It is a breaking change: `ApiVersion()` and
`SchemaVersion()` go from 1 to 2 when T17 lands.

## What changed

| Before (ApiVersion 1) | After (ApiVersion 2) |
|---|---|
| `CreateScene {scene, objects, ...}` | `CreateScene {scene, layer, objects, ...}`. `layer` is **required**: `"world"` or `"overlay"`. Missing gives `layer_required`; any other value gives `bad_value` at `layer`. |
| — | New export and tool `SetLayer {scene, layer, expectRevision?}`. It bumps the revision, takes effect on the next frame, and has no fade. |
| `ApplyScene set` | Unchanged, but `set.layer` is rejected (`bad_request`, hint "use Draw3D.SetLayer"). |
| object `visibility: "always"` | Removed. Sending it is `bad_request` (unknown key). Present never sent it. `GetScene` canonical objects no longer contain it, so objects cached from a 1.x `GetScene` and sent back through `put` would be rejected. Present only reads its cached objects (`Marks.as` `ReadClock`, `AnimationFields`), so it is unaffected. |
| `schema: 1` | Rejected (`bad_request` at `schema`). Omit `schema` or send 2. |
| Outputs | `CreateScene`, `ApplyScene`, `SetLayer`, `GetScene`, `ListScenes` and `Inspect` carry `layer`. Write outputs carry `render.world: {available, reason?}`. Inspect also carries `layerAvailable` (with `layerReason` when false) and has a new object state, `layerUnavailable`. Status has `layers` and `sceneLayers` (the caller's own scenes). World reasons are listed in spec 02 § World layer: `not_native`, `unsupported_build:<exe>`, `gate_failed:G<n>`, `not_found`, `bad_texture:<detail>`, `out_of_band:<w>x<h>`, `disabled_by_setting`, `device_lost`. |
| `Demo {name}` | `Demo {name, layer}`. `layer` is required here as well, and is copied into the returned input. |
| Builders | `Draw3D::Scene(name, objects)` becomes `Draw3D::Scene(name, layer, objects)`. New: `Draw3D::Layer(name, layer)`. Builders compile into the consumer, so the consumer must be rebuilt with the new `Exports/Draw3DBuild.as`. |

## What the layers mean for a viewer

| | `world` | `overlay` |
|---|---|---|
| Behind a block or hill | hidden (cut at the surface) | drawn through it (x-ray) |
| Over the editor UI, HUD, pause menu | **drawn over them** (v1 limitation) | drawn over them |
| Callouts | always on top; not hidden when the anchor is behind terrain | always on top |
| `Renderer: vector`, unknown game build, game without Openplanet developer access, or gates not passed | **skipped**: accepted, not drawn, reported | drawn |

`world` never falls back to x-ray. A storyboard that must show its marks on every machine uses `overlay`.

## Required changes in Present

1. **Version gate** (`src/Marks.as`, `MarksUnavailableReason`). Today it accepts only `g_MarksApiVersion == 1`.
   Accept exactly 2 (before this change, a Draw3D 2 makes Present report `api_version_unsupported` and fall
   back to screen chips, which is the safe failure).
2. **Layer on every set** (`CreateSet`). Add `input["layer"] = ...`. Suggested mapping:
   - region highlights, routes and balls placed in the world: `"world"`, so they are hidden behind terrain
     as the viewer expects;
   - explanatory overlays that must stay visible (an x-ray route through a tunnel, chart-like marks):
     `"overlay"`;
   - make it a mark-set option in the script format (`layer: world|overlay`). Lint should require it
     (matching Draw3D's "no silent default"), or else default it in Present's own schema and document that.
3. **World availability.** After `CreateScene`, read `output.render.world.available`. When it is false for
   a `world` set, Present should either switch the set with `SetLayer {layer:"overlay"}` and emit a warning
   (if the script allows x-ray), or keep it and report the cue as "marks skipped (`<reason>`)". It must not
   silently assume the marks are visible. `MarksCapability()` gains `worldLayer: {available, reason}` from
   Status `layers.world`.
4. **Inspect.** `o["projection"]` stays. Treat `layerUnavailable` like `offscreen` for `keepInFrame`
   checks. `occlusion` is still `"unknown"`, and an `onscreen` world mark can still be hidden behind
   terrain.
5. **Docs.** `docs/brief/06-draw3d.md` currently says "an on-screen x-ray mark does not establish scene
   occlusion". With `world` marks, occlusion becomes visible, but UI overlap does not change: marks still
   draw over the HUD and menus. Keep the reserved-band and clip-the-UI guidance.
6. **Tests.** `Marks_Test.as`: the version gate (1 rejected, 2 accepted); `CreateSet` sends `layer`; a
   `render.world.available:false` reply produces the warning or the `SetLayer` path.

## Calling `SetLayer`

```angelscript
// From Present's own worker coroutine (R66: not inside the tool-pack dispatch handler).
auto r = Draw3D::Call("SetLayer", Draw3D::Layer(ms.scene, "overlay"));
if (!Draw3D::Ok(r)) warn("Draw3D SetLayer: " + Draw3D::Code(r));
```

## Timing

Draw3D lands ApiVersion 2 in T17. Until Present changes, it keeps working in screen-chip fallback, with the
reason `api_version_unsupported`. Nothing crashes and nothing draws wrong; marks just aren't 3D.
