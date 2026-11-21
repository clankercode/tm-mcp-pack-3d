# 05: MCP tools

Pack id `Draw3D`, registered with `RegisterToolPackEx`, so every tool carries `annotations` and an
`output_schema` for its **output payload** (not the `{success, output}` envelope).

Every tool that reaches this pack returns `{"success": true, "output": {...}}` or the error shape in
`04-scene-model.md` § Errors. Write tools include `output.render: {mode, reason?, world}`.

## Published schemas

Agents reach the pack through the Rust MCP adapter, which validates every input against the published
`input_schema` (Draft 2020-12) and rejects a mismatch **before** the pack runs, with a generic message and
no field path (`tm-control-mcp/mcp-cli/src/lib.rs`). The in-game bridge then checks top-level keys and
types (`tm-control-mcp/src/ToolInputValidation.as`). To keep the pack's error codes, paths and hints
reachable:

- Each published schema is an object with `additionalProperties: false` and declares the **union of every
  accepted top-level key** in `properties`, with its JSON type. `required` lists only keys every form
  needs (for example `scene`).
- Below the top level, the schema declares only the container type: `objects` and `ops` are
  `{"type": "array"}`, `set` is `{"type": "object"}`. No `items`, `oneOf`, `enum`, ranges or `maxItems`.
- Alternatives (for example `t` versus `timeSec`) are enforced by the pack, not by `oneOf`.
- The detailed per-kind schemas are published under `$defs` in each schema (unreferenced, so they inform
  agents without being enforced) and in the tool descriptions.

The validation corpus (`tests/validation/*.json`) is sent through the **real Rust MCP adapter** and
through the exports. Each case states its expected result per entry point:

- **adapter** — the request violates the loose published schema (a missing `scene`, `objects` that is not
  an array, an unknown top-level key): MCP returns `invalid_input` with no pack fields;
- **pack** — everything else: both entry points return the pack's exact code, `path` and `hint`.

Exports skip the adapter, so an adapter case reaches the pack through the export and gets the pack's
`bad_request` or `bad_value`. In every case the target scene's revision is unchanged, and a request that
named no existing scene creates none. Because the published schemas are loose, nearly every case is a
**pack** case.

## Tool list

| Tool | Kind | Purpose |
|---|---|---|
| `Status` | read, or request | Renderer mode and reason, ABI, native stats, build profile, camera context, map epoch, scene counts per owner, warnings, the capture note. `{rebind:true}` queues a renderer request. |
| `CreateScene` | write | Create a scene on a `layer` (required) with initial objects; `replace:true` replaces an existing scene of the same name. |
| `SetLayer` | write | Move a scene to the `world` or `overlay` layer. |
| `ApplyScene` | write | Atomic object ops (`put`, `patch`, `remove`, `removeWhere`) and scene-level settings. |
| `SetPlayback` | write | `play`, `pause`, `seek`, `rate`, `manual`. |
| `GetScene` | read | A scene's full canonical state (normalised objects, revision, clock, TTL remaining). |
| `ListScenes` | read | The caller's scenes, with summaries. |
| `CloseScene` | write | Remove one scene, or `{all:true}` for every scene the caller owns. |
| `Inspect` | read | Per-object screen state and callout display state from the latest frame, plus a framing suggestion. |
| `SamplePath` | read | Positions, tangents and arc lengths on a path, in a scene or given inline. |
| `Project` | read | World → screen for up to 256 points, using the pack's own latest snapshot. |
| `Demo` | write | Build a named demo in front of the camera; returns the exact input used. |
| `DebugTextures` | request (DEV only) | List the viewport's `CPlugBitmap` textures; show one: full-screen depth view with marks on top (headline), or a depth/colour inset; sample texels. Registered only in `DEV` builds; no export. `09-debug-textures.md`. |

Annotations: `GetScene`, `ListScenes`, `Inspect`, `SamplePath` and `Project` carry `readOnlyHint: true`.
`Status` doesn't, because it can queue a renderer request. `CloseScene` carries `destructiveHint: true`;
`Status`, `CreateScene`, `ApplyScene`, `SetPlayback`, `SetLayer` and `Demo` carry `destructiveHint: false` explicitly
(MCP defaults `destructiveHint` to true for any tool without `readOnlyHint`). Every tool carries
`openWorldHint: false`.

## Common input fields

| Field | Tools | Meaning |
|---|---|---|
| `scene` | every scene tool | Scene name (`04-scene-model.md`). |
| `expectRevision` | `ApplyScene`, `SetPlayback`, `SetLayer`, `CloseScene` | Optional optimistic-concurrency check. |
| `layer` | `CreateScene` (required), `SetLayer` (required) | `"world"` or `"overlay"` (`04-scene-model.md` § Scenes). The published schemas list it in `required` for both tools, so a missing `layer` over MCP is an adapter `invalid_input`; through an export it is the pack's `layer_required`. |
| `schema` | write tools | Optional request-format version, currently `2` (R77; `06-exports.md`). A higher version is rejected with `bad_request` and a hint naming the supported version. |

## `Status`

`{}` returns a cached snapshot, so it is cheap and safe from any callback. `{rebind: true}` **queues** one
request (detach, then bind again after the stability window), coalescing duplicates, and returns
immediately:

```json
{"renderer": {"mode": "vector", "reason": "device_lost",
              "request": {"kind": "rebind", "state": "queued", "queuedAtMs": 812345}},
 "build": {"exe": "2026-11-04_12_00", "profile": "2026-11-04", "openplanet": "1.29.14"},
 "native": { /* D3Stats fields */ }, "images": [ /* D3_Images entries */ ],
 "camera": {"available": true, "context": "editor"},
 "mapEpoch": 7,
 "frame": {"evalUs": 41, "evalMeanUs": 38.5, "publishUs": 120, "publishMeanUs": 117.2,
           "renderUs": 15, "renderMeanUs": 14.1, "budgetSkipped": 0},
 "layers": {"overlay": {"available": true},
            "world": {"available": false, "reason": "not_native", "overUi": true,
                      "depth": {"w": 0, "h": 0, "format": 0, "samples": 0}}},
 "scenes": {"mcp": 2, "plugin:tm-mcp-pack-presentations": 1},
 "sceneLayers": {"world": 1, "overlay": 2},
 "warnings": ["mcp scene 'tour' has no TTL", "1 world scene skipped: not_native"],
 "capture": {"nativeScreenshot": false, "recommended": "window grab"}}
```

`frame` holds the AngelScript costs in microseconds, the last tick and a mean over about the last 300:
`eval` (building the frame snapshot), `publish` (tessellation, encoding and `D3_SubmitFrame`) and `render`
(`Render()`: `D3_DrawNow` or the vector renderer, plus callouts), and `budgetSkipped`, the objects the last
packet left out under the per-frame limits (`04-scene-model.md` § Limits). They are volatile, like `native`.

In `DEV` builds Status also carries `debugTextures` (`09-debug-textures.md` § Status): `{available,
reason?, held, lastOff, lastList}`, plus a warning while a debug view is on. Release builds omit the key.

`layers` says whether each layer is drawing now. `world.reason` is one of the reasons in `02-renderer.md`
§ World layer. `world.overUi: true` states the v1 limitation: world marks are hidden behind the game's
world but still drawn over the game's UI. `world.depth` is the scene depth in use (from `D3Stats`).
`sceneLayers` counts the caller's scenes per layer. While any world scene is skipped, `warnings` says so.

The renderer's own coroutine processes the request at the next publish tick, subject to the binding and
binding rules (`02-renderer.md` § Binding). Later `Status` calls report `request.state` as `queued`,
`running`, `done` or `failed`, with `reason`. A request still queued after 10 s without a publish tick
(for example in a menu with no camera) stays queued and says so.

## `CreateScene`

```json
{"scene": "tour", "layer": "world", "objects": [ /* objects, below */ ], "replace": false, "ttlSec": 600,
 "scope": "map", "startPaused": false, "motion": "normal", "fade": 0.2, "visible": true}
```

| Field | Type | Default |
|---|---|---|
| `layer` | `world` \| `overlay` | **required**, no default (`layer_required`) |
| `objects` | array, 0–512 | `[]` |
| `replace` | bool | false |
| `ttlSec` | 0 (until closed) or 1–86400 | 600 |
| `scope` | `map` \| `session` | `map` |
| `startPaused` | bool | false |
| `motion` | `normal` \| `reduced` | `normal`, or `reduced` when the setting is on |
| `fade` | seconds, 0–2 | 0.2 |

`fade` applies when the scene appears and when `CloseScene` closes it: the scene is removed from the store
immediately (a new scene can reuse the name at once), and its last evaluated state keeps drawing for `fade`
seconds while its alpha falls to 0. TTL expiry, map-epoch changes and owner loss remove marks at once.

Output: `{scene, owner, revision, layer, objectCount, motion, render, warnings[]}`, where `motion` is the
scene's effective value. Warnings flag accepted inputs that are
probably mistakes: a very large box, `ttlSec: 0` for an MCP scene, a path whose points are more than 5 km
apart, a callout whose `maxDistanceM` is shorter than its anchor's distance from the current camera, or a
`world` scene that will not draw now (`"world layer unavailable (<reason>): this scene is skipped until it
is available, or use layer \"overlay\""`).

`render` is in the outputs of exactly these tools: `CreateScene`, `ApplyScene`, `SetLayer`, `SetPlayback`,
`CloseScene` and `Demo` (today's code: `Scenes.as` `WriteOutput`, `SetPlayback` and `Close`, and
`Demo.as`). All six carry the layer state the same way: `render: {mode, reason?, world: {available,
reason?}}`. The read tools carry none. A `world` scene is accepted in every renderer mode, as every scene is ("accepted is not
rendered", `04-scene-model.md`).

## `ApplyScene`

```json
{"scene": "tour", "expectRevision": 3,
 "ops": [{"op": "put", "object": {...}}, {"op": "patch", "id": "ball", "set": {"color": "focus"}},
         {"op": "remove", "id": "zone"}, {"op": "removeWhere", "kind": "ring"}],
 "set": {"ttlSec": 120, "visible": true, "motion": "reduced", "fade": 0}}
```

`ops` holds up to 256 operations; `set` holds scene-level fields (`ttlSec`, `visible`, `motion`, `fade`,
`scope`). `set.layer` is rejected with `bad_request` at `set.layer` and the hint `"use Draw3D.SetLayer"`.
Output: `{scene, revision, layer, objectCount, motion, render, warnings[]}`.

## `SetLayer`

```json
{"scene": "tour", "layer": "overlay", "expectRevision": 4}
```

Sets the scene's layer. It takes effect on the next publish tick, with no fade, and it bumps the revision
even when the layer is unchanged, so that `expectRevision` chains stay simple. The playback clock, TTL
and objects are untouched. Errors: `layer_required`, `bad_value` at `layer`, `no_such_scene`,
`revision_conflict`. Output: `{scene, revision, layer, render, warnings[]}`, with the same
world-unavailable warning as `CreateScene`.

## `SetPlayback`

```json
{"scene": "tour", "action": "pause"}
{"scene": "tour", "action": "seek", "t": 0.6}
{"scene": "tour", "action": "seek", "timeSec": 2.4}
{"scene": "tour", "action": "rate", "rate": 0.5}
{"scene": "tour", "action": "manual", "timeSec": 1.0}
```

Semantics are in `04-scene-model.md` § Playback. Output: `{scene, revision, state, timeSec, rate,
durationSec, motion, render}`, where `durationSec` is the scene's horizon.

## `GetScene`, `ListScenes`, `CloseScene`

- `GetScene {scene}` → `{scene, owner, revision, layer, scope, ttlRemainingSec, playback, visible, motion,
  objects: [<canonical object>]}`. Canonical objects have every default filled in, so an agent can learn
  the defaults from them. A sibling map, `defaultedById: {<id>: [field paths]}`, lists the fields that were
  defaulted rather than sent, so every entry in `objects` can be passed unchanged to `put`. Every field in
  a `put` is explicit, even if it equals the default, so a round trip through `put` fixes the derived
  values.
- `ListScenes {}` → `{scenes: [{scene, revision, layer, objectCount, ttlRemainingSec, scope, visible}]}`.
- `CloseScene {scene}` or `{all: true}` → `{closed: [names], render}`. Closing a missing scene succeeds with
  `closed: []` and `warnings: ["no_such_scene"]`, so cleanup can be repeated safely.

## `Inspect`

`{scene, ids?: [..]}` →

```json
{"frame": 18234, "camera": {"pos": [..], "dir": [..], "fovDeg": 70},
 "objects": [{"id": "ball", "state": "onscreen", "screenBox": [0.41, 0.33, 0.46, 0.40],
              "distanceM": 84.2, "pixelSize": 22},
             {"id": "note", "state": "onscreen", "callout": "shown"}],
 "suggestedView": {"target": {"x": 512, "y": 14, "z": 560}, "targetDistance": 120},
 "center": [512, 14, 560],
 "occlusion": "unknown",
 "warnings": ["callout 'note' would be hidden by maxDistanceM at the suggested view"]}
```

- The output also carries the scene's `layer` and `layerAvailable` (with `layerReason` when false).
- Object states: `onscreen`, `partial`, `offscreen`, `behind`, `tooSmall`, `hidden`, `anchorUnavailable`,
  `noCamera`, `layerUnavailable` (a `world` scene that is being skipped; § Status `layers`). `screenBox`
  is normalised.
- Callouts also report their display state from the same snapshot (§ Callout display).
- `suggestedView` uses exactly `Visual.LookAt`'s field names and shapes (`target: {x,y,z}`,
  `targetDistance`), so it can be passed to `Visual.LookAt` unchanged. It frames the scene's evaluated
  bounding sphere with a 15% margin, at the current field of view, fitting both viewport axes. A live test
  feeds it to `Visual.LookAt` and asserts success.
- `occlusion` is always `"unknown"` in v1. On a `world` scene, occlusion happens per pixel on the GPU and
  is not read back, so an `onscreen` world object may still be fully hidden behind terrain.

## `SamplePath`

`{scene, id, at: [0, 0.25, 0.5] | count: 10 | spacingM: 5}`, or inline `{points, closed, smooth}` →
`{lengthM, samples: [{t, s, pos, tangent}]}`. It uses the normative sampler (`04-scene-model.md` § Path
sampling), with up to 4096 samples per request. All of `scene`, `id`, `at`, `count`, `spacingM`, `points`,
`closed` and `smooth` are declared at the top level of the published schema; the pack enforces that exactly
one form is used.

## `Project`

`{points: [[x,y,z], ...]}` (1–256) → `{viewport: {x,y,w,h}, points: [{screen: [u,v], px: [x,y],
behind, onScreen}]}`. It uses the snapshot the renderer drew with last frame, so results agree with the
marks on screen, unlike a separate Camera call made at another moment.

## `Demo`

`{name: "tour" | "region" | "route" | "callout", layer: "world" | "overlay", scene?, distanceM?: 60}`.
`layer` is required, as for `CreateScene`, and is copied into the returned `input`. Demo scenes are ordinary
MCP scenes: owned by `mcp`, created through the normal `CreateScene` transaction, with a 120 s TTL. The scene
is named `demo-<name>` unless `scene` is given. An existing scene with that name is replaced only if it was
created by `Demo`; otherwise `Demo` returns `scene_exists`.

Placement: the demo's template is defined in local metres around its own bounds centre. The pack puts that
centre on the camera's actual view ray at `distanceM` (10–1000), turns the template to face the camera's
yaw, and scales it uniformly so its evaluated bounds (including callout anchors) fit inside 70% of both
viewport axes and between the near and far planes.

- **What scales:** positions and every metric field: box sizes, `radiusM`, `diameterM`, dash `onM`/`offM`/
  `speedMps`, `follow.speedMps`. Pixel sizes (`widthPx`, `sizePx`, `minRadiusPx`) and times do not.
- **Range limits:** each scaled metric value is clamped into its schema range, with a warning naming the
  field. The `distanceM` range is chosen so that the shipped templates need no clamping at 10 m.
- **Callouts:** each callout's `maxDistanceM` is set to `max(800, 3 × distanceM)`, so a demo is never
  hidden by its own distance.

It returns `{scene, input, scale, warnings[]}`, where `input` is the exact transformed `CreateScene`
input. Close the demo scene and wait until its marks are gone (or first set `ApplyScene {set: {fade:
0}}` on it), then send `input` to `CreateScene`: with the same camera and the same scene time, it
reproduces what was on screen. The pack remembers internally which scenes `Demo`
created; that marker is cleared when anything other than `Demo` replaces the scene.

## Object schemas

The `$defs` of each published schema carry these per-kind shapes. Each field is listed with its type,
default and range; the pack validates them.

### `box`

| Field | Type | Default |
|---|---|---|
| `min`, `max` | `[x,y,z]` | — (axis-aligned form) |
| `center`, `size` | `[x,y,z]`, size > 0 | — (oriented form) |
| `yawDeg`, `pitchDeg`, `rollDeg` | number | 0 |
| `fill` | `{opacity: 0..1}` or `false` | `{opacity: 0.16}` |
| `outline` | `{widthPx: 0.5..32, dash?: <dash>}` or `false` | `{widthPx: 2.5}`, adjusted by § Colour-paired defaults |

Exactly one form (axis-aligned or oriented) is given; otherwise `bad_value`.

### `path`

| Field | Type | Default |
|---|---|---|
| `points` | `[[x,y,z], ...]`, 2–2048 | required |
| `closed` | bool | false |
| `smooth` | `none` \| `catmull` | `none` |
| `stroke` | `{style: "screen", widthPx: 0.5..64, halo?: {widthPx, opacity} \| false}` or `{style: "tube", diameterM: 0.02..50 (default 0.6)}` | `{style: "screen", widthPx: 4, halo: {widthPx: 10, opacity: 0.3}}` |
| `dash` | `{kind: dash \| chevron, onM, offM, speedMps}` or `false`; `chevron` only with `stroke.style: "screen"` | `false`, or a static dash when `color` is `bad` (§ Colour-paired defaults) |
| `startCap`, `endCap` | `none` \| `round` \| `arrow` \| `dot` | `round`, `round` |
| `reveal` | `{durationSec, delaySec?, from?: start\|end}` or `false` | `false` |

Cap geometry is in `02-renderer.md` § Strokes and caps.

### `sphere`

| Field | Type | Default |
|---|---|---|
| `center` | `[x,y,z]` | — |
| `follow` | `{path, durationSec \| speedMps, loop, ease, startT, delaySec}` | — |
| `anchor` | anchor | — |
| `radiusM` | 0.02..100 | 0.6 |
| `minRadiusPx` | 0..32 | 4 |
| `outlinePx` | 0..8 | 2 |

Exactly one of `center`, `follow` or `anchor` is given. A sphere is never drawn smaller on screen than
`minRadiusPx` (reference pixels), so a distant ball stays visible next to its route.

### `ring`

| Field | Type | Default |
|---|---|---|
| `center` or `anchor` | `[x,y,z]` or anchor | required |
| `radiusM` | 0.05..500 | 2 |
| `normal` | `[x,y,z]`, non-zero | `[0,1,0]` |
| `widthPx` | 0.5..32 | 3 |
| `pulse` | `{periodSec: 0.2..10 (default 1.2), scale: [min, max] (default [0.5, 1.5])}`, `true` for those defaults, or `false` | `false` |

A pulse grows the ring from `scale[0]` to `scale[1]` times `radiusM` over each period while its alpha
falls from 1 to 0, then repeats.

### `callout`

| Field | Type | Default |
|---|---|---|
| `anchor` | anchor (object, point or car) | required |
| `text` | string, 1–256 bytes | required |
| `target` | `{screen: [u,v]}` \| `{offsetPx: [dx,dy]}` \| `"auto"` | `"auto"` |
| `offscreen` | `hide` \| `pin` | `hide` |
| `maxDistanceM` | 1..20000 | 800 |
| `sizePx` | 14..40 | 22 |

### Anchor

`{object: id, at?: "center"|"top"|"start"|"end"|{t}}`, `{point: [x,y,z]}`, or `{car: "viewed",
offset?: [x,y,z], frame?: "world"|"car"}`.

### Dash

`{kind: "dash"|"chevron", onM: 0.05..100 (default 2), offM: 0.05..100 (default 1.5), speedMps: -50..50
(default 2; 0 = static)}`.

### Colour-paired defaults

So that meaning never depends on colour alone, three named colours change **defaults** (never explicit
fields):

| `color` | Default change |
|---|---|
| `bad` | path `dash` and box `outline.dash` default to `{kind: "dash", onM: 2, offM: 1.5, speedMps: 0}` (static) |
| `focus` | path `stroke.widthPx` (screen style), box `outline.widthPx` and ring `widthPx` default to 1.5 × their normal default |
| `neutral` | the same widths default to 0.6 × their normal default |

The store keeps each object as the caller sent it (sparse), and derives defaults from its current
`color` at every `put` and `patch`. So `patch {color: "good"}` on a `bad` path whose dash was never set
makes it solid, while an explicitly set `dash` is kept. `GetScene` returns canonical objects with the
derived values filled in and lists derived fields in `defaultedById`. Rings have no dash in v1; a
`bad` ring differs from a `good` one only by colour, so agents should pair it with a callout.

## Callout display

This table is normative; the brief and the renderer refer to it.

| Anchor state (from the snapshot) | `offscreen: "hide"` (default) | `offscreen: "pin"` |
|---|---|---|
| on screen, within `maxDistanceM` | label, leader and dot | label, leader and dot |
| off screen, in front of the camera | with `target.screen`: the label stays, the leader and dot are hidden. With `"auto"` or `offsetPx`: the whole callout is hidden. | the label, leader and dot are replaced by one **edge chip**: the first line of text plus an arrow toward the anchor, inset by the 4% safe margin |
| behind the camera, or not valid at the near plane | the whole callout is hidden | edge chip; the arrow direction comes from the camera-space vector |
| beyond `maxDistanceM` | hidden | hidden |
| anchor unavailable (no viewed car, hidden target) | hidden | hidden |

`Inspect` reports each callout as `shown`, `leaderHidden`, `chip`, `hiddenOffscreen`, `hiddenBehind`,
`hiddenDistance` or `hiddenAnchor`.

Layout, all sizes in reference pixels:

- **Wrapping.** A deterministic greedy wrap at 32 characters (Unicode code points), splitting at spaces;
  explicit `\n` starts a new line; a word longer than 32 characters is split at 32. After wrapping, more
  than 4 lines is rejected with `bad_value` at `text`. The same function runs in the validator and in the
  renderer.
- **Label box.** Text at `sizePx` with a line height of 1.25 × `sizePx`, 10 px horizontal and 6 px
  vertical padding, a 3 px accent bar on the left, and a corner radius of 6 px.
- **`target.screen`.** The pinned corner is chosen by the point's position on the screen, not by the
  anchor: the label extends towards the screen centre (a point with `u ≥ 0.5` pins the label's right edge,
  one with `v ≥ 0.5` pins its bottom edge). The box is then clamped inside the 4% safe margin. A pinned
  label therefore never moves while its anchor moves.
- **`offsetPx`.** The label's nearest corner sits at `anchor + offset`.
- **`"auto"`.** The nearest corner sits 72 px from the anchor along a diagonal, trying NE, NW, SE, then
  SW, and taking the first placement that fits inside the safe margin. If none fits, the label is clamped
  at NE. A chosen quadrant is kept until it stops fitting, so labels don't jitter.
- **Leader.** From the anchor dot to the point on the label's border nearest the anchor: 2 px accent over a
  1 px dark outline, with a 4 px dot at the anchor. It is not drawn while the anchor is inside the label.
- Fades in and out over 150 ms, including changes between display states.

## Tool descriptions (agent-facing)

Each description is at most 400 characters, states the tool's effect and its main fields, and names the
next tool to use. Every description of a tool that creates or changes a scene (`CreateScene`, `SetLayer`,
`Demo`) names the layer and the choice it makes, and every example in a description passes `layer`. These
facts appear in `CreateScene`, `SetLayer` and `Status`, because agents need them most:

1. *"layer is required. \"world\": hidden behind blocks and terrain; native renderer only, skipped (not
   x-ray) otherwise. \"overlay\": always on top, every renderer. Both draw over the game's UI in v1."*
2. *"The game's TakeScreenshot does not include these marks; capture the window instead (see Draw3D.Status
   `capture`)."*

Item 1 replaces v1.0's *"Marks draw over terrain in v1, so frame shots to avoid misleading x-ray marks"*;
that warning now applies only to `overlay` scenes, and the `overlay` description keeps it.
