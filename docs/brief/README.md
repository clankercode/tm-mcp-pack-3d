# Draw3D pack: brief

Status: product brief, 2026-11-19. The design was reviewed in conversation and approved; the written spec is
in [`../spec/`](../spec/README.md). Nothing is built yet.

Plugin id **`tm-mcp-pack-3d`**, module and MCP pack id **`Draw3D`**. Its tools appear as `Draw3D.<Name>`
through [tm-control-mcp](../../../tm-control-mcp/docs/tool-packs.md).

## What it is for

Agents use Trackmania to explain things: a feature demo, a bug report, a route, a tutorial clip. Today they
can move the camera and take screenshots (the `Visual` pack). They cannot **point at things in the world**.
This pack lets them draw temporary marks in the 3D scene and tie on-screen text to them:

- a **semi-transparent box** that marks a region ("this is the jump", "the bug is in here");
- a **path**, drawn as a constant-width screen line or as a tube with a thickness in metres, tracing a
  route, a racing line, or the outline of an area;
- a **ball moving along that path** at constant speed, looped or played once, so a route reads as motion;
- a **callout**: a leader line from a world point (or from the moving ball) to a text label at a chosen
  place on screen;
- rings, arrowheads, dashed "marching ants" lines, and progressive reveal for the paths.

Two kinds of caller:

1. **Agents over MCP.** One `Draw3D.CreateScene` call puts a whole composition in place. Later calls edit
   it by object id, control its playback, or remove it.
2. **Other Openplanet plugins** (first of all `tm-mcp-pack-presentations`). Every tool has a same-named
   AngelScript export, so a plugin can build higher-level effects such as a 3D bar graph or a boxed
   annotation without a socket round trip. Typed builder helpers make that pleasant to write.

## The canonical example

The first demo, and the first acceptance test, is the whole request in one call:

```json
{"tool": "Draw3D.CreateScene", "input": {
  "scene": "shortcut",
  "objects": [
    {"id": "zone",  "kind": "box",  "min": [480, 9, 520], "max": [544, 25, 584], "color": "info"},
    {"id": "route", "kind": "path", "points": [[400,10,500],[470,12,540],[520,18,560],[600,10,620]],
     "smooth": "catmull", "stroke": {"style": "screen", "widthPx": 5}, "endCap": "arrow"},
    {"id": "ball",  "kind": "sphere", "radiusM": 0.8, "follow": {"path": "route", "durationSec": 4, "loop": "loop"}},
    {"id": "note",  "kind": "callout", "anchor": {"object": "ball"}, "text": "Shortcut: 1.2 s faster",
     "target": {"screen": [0.72, 0.18]}}
  ]
}}
```

`Draw3D.Demo {"name": "tour"}` builds the same thing in front of the current camera and returns the input it
used. That gives an agent a working example to copy.

## Success criteria

1. **One call, visible result.** The canonical example is visible in a window capture of the running game:
   a tinted box, a smooth route with an arrowhead, a ball moving at constant speed, and a callout whose
   leader stays attached to the ball while the camera moves.
2. **Same result from a plugin.** A dependent plugin makes the same scene through the exports and gets an
   identical result, apart from the owner. A parity test checks this.
3. **Nothing lingers.** Scenes end with their owner, the current map, or their time-to-live. One call
   removes a scene. Nothing is ever written into the map.
4. **Errors are useful and safe.** Invalid input is rejected with a stable code, a field path
   (`objects[2].follow.path`) and a hint, and a rejected request changes nothing. The published schemas are
   deliberately loose, so nearly every mistake gets these detailed errors from the pack. Only a request
   with the wrong top-level shape (for example no `scene`) is rejected earlier by the MCP adapter, with
   its generic `invalid_input`.
5. **Self-contained.** There is no build-time or runtime dependency on `tm-epp-lines` or `epp-3d`. The pack
   bundles its own DLL, and coexists safely when those plugins are loaded.
6. **Cheap.** When no scene is visible, the pack does almost no work per frame. When scenes are visible, the
   cost is measured and stays within the budgets in the spec.
7. **Degrades instead of breaking.** If the native renderer can't start (for example, a game update moved a
   memory offset), the pack falls back to a vector renderer and reports why in `Draw3D.Status`. On a game
   build it has not been verified against, it makes no private memory reads at all. It never crashes the
   game in any tested scenario, including the reloads that every dev rebuild performs.

## Non-goals

- Changing the map: no blocks, items, or MediaTracker clips.
- Camera control or screenshots. Those belong to the `Visual` pack and `tm-control-mcp`.
- Recording, takes, captions, or timing. Those belong to `tm-mcp-pack-presentations`.
- 3D text, imported meshes, or textures in v1.
- Hiding marks behind terrain in v1. Marks draw over the world ("x-ray"). Terrain occlusion is a reserved
  capability for a later version.
- An in-game dashboard. There is one small status/debug window for humans.
- Distribution through the Openplanet plugin manager, and games other than Trackmania 2020.

## Documents

1. [01-use-cases.md](01-use-cases.md): agent workflows and demo recipes, from the requested basics to more
   creative uses.
2. [02-visual-language.md](02-visual-language.md): default look, palette, label style, motion, and
   off-screen behaviour.
3. [03-composition.md](03-composition.md): how other plugins build on the exports (bar graph, boxed
   annotation, route race).
4. [04-ideas-backlog.md](04-ideas-backlog.md): ranked ideas beyond v1.
5. [INITIALIZATION-BRIEF.md](INITIALIZATION-BRIEF.md): the plugin's tracked initialization record:
   discovery, policy, topology, and validation plan.

## Vocabulary

| Term | Meaning |
|---|---|
| **Scene** | A named group of objects with one owner, one time-to-live, one playback clock, and atomic edits. The unit of cleanup. |
| **Object** | One mark in a scene: `box`, `path`, `sphere`, `ring`, or `callout`. It has an id that is unique within the scene. |
| **Owner** | Who may change a scene: `mcp` (any MCP caller) or `plugin:<id>` (the plugin that called the export). |
| **Anchor** | A position that can move: another object (`{"object":"ball"}`) or the viewed car (`{"car":"viewed"}`). |
| **Reference pixel** (`px`) | A length on screen measured against a 1080-pixel-high frame. A 4 px line looks the same at 1080p and 4K. |
| **Native renderer** | The pack's own DLL, which draws world geometry onto the game's frame. |
| **Vector fallback** | NanoVG drawing of projected strokes and shapes, used when the native renderer is unavailable. |
