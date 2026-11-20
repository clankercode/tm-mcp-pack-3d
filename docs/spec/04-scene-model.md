# 04: Scene model

This is the domain model behind every tool and export. The same rules apply whether the caller is MCP or a
plugin.

## Scenes

A scene is `{name, owner, revision, layer, objects, playback, ttl, epoch, createdSeq, visible, motion, fade}`.

- **`layer`** (R77): `"world"` or `"overlay"`. It has **no default**: `CreateScene` without it is rejected
  with `layer_required`, and any other value with `bad_value` at `layer`. `Draw3D.SetLayer` changes it
  (`05-tools.md`); it is a revisioned write like any other. `ApplyScene set` does **not** accept it, so
  changing a layer is always a call whose name says so. Every object in a scene is drawn on the scene's
  layer. There is no per-object override in v1: callouts are NanoVG and already sit above both layers, so
  they have no use for one, and a composition that needs both layers uses two scenes. Cost if wrong: a
  consumer splits one composition into two scenes, and a per-object field could be added later
  without breaking anything.
  - `world`: hidden behind the game's world (blocks, items, terrain, cars), drawn only in `native` mode
    while the scene depth is available; otherwise skipped and reported, never x-ray
    (`02-renderer.md` § World layer). Still drawn over the game's UI in v1.
  - `overlay`: drawn over everything, in every renderer mode (the v1.0 behaviour).
  - Why required: the two layers differ in what a viewer sees (honest occlusion versus always visible)
    and in where they work (native only versus everywhere). A silent default would hide that choice from
    every caller, and there is only one consumer to migrate (`consumer-migration-r77.md`).

- **`name`**: 1–48 characters from `[A-Za-z0-9_.-]`, starting with a letter or digit. It is unique within
  its owner's namespace, so MCP's `"tour"` and `plugin:foo`'s `"tour"` are different scenes.
- **`owner`**: `mcp` for tool calls (including `Demo`), and `plugin:<id>` for export calls. The id comes
  from `Meta::ExecutingPlugin().ID` at the export entry point. tm-control-mcp relies on an exported
  function seeing the *caller* as the executing plugin (`tm-control-mcp/src/PluginManager.as`). **Gate G4**
  re-verifies it for this pack, for every scene operation and for owner-loss cleanup.
- **If G4 fails**, plugin-owned scenes are not offered. This list is authoritative: `CreateScene`,
  `ApplyScene`, `SetPlayback`, `SetLayer`, `GetScene`, `ListScenes`, `CloseScene`, `Inspect`, and `SamplePath` in its
  scene form return `code: "owner_unavailable"`. `Status` (both forms), `Project`, inline `SamplePath`,
  `ApiVersion` and `SchemaVersion` keep working. `Call` applies the rule of the operation it dispatches. The typed builders run inside the consumer and are
  unaffected. MCP tools are unaffected. There is no caller-supplied owner hint, because a hint would let a
  caller choose another plugin's namespace. G4 is a **release** gate: `DEV` builds always attempt
  attribution so the gate can be run, and log every attribution they make.
- **Each caller sees only its own namespace.** Every scene name in a request is resolved within the
  caller's namespace and nowhere else, for reads and writes alike. MCP callers share the `mcp` namespace and
  can edit each other's scenes; a plugin sees only its own. A scene in another namespace is reported as
  `no_such_scene`, exactly as if it did not exist. `Status` lists scene counts for every owner, but not
  their contents. Ownership is coordination, not security. (A plugin that needs to read or change an
  agent's scenes exposes its own tool, which the agent calls instead.)
- **`revision`**: starts at 1 and increments on every successful change. Edits MAY pass
  `expectRevision`; a mismatch returns `revision_conflict` together with the current revision.
- **`createdSeq`**: a process-wide counter, used to order draws stably.

## Lifetimes

A scene ends at the first of:

| Event | Applies to | Code reported to a later call |
|---|---|---|
| `CloseScene` | any | `no_such_scene` |
| TTL expiry (`ttlSec`, default 600, range 1–86400; `0` means "until closed") | any | `no_such_scene` (Status counts `expired`) |
| **Map epoch change** (below) | scenes with `scope:"map"` (the default) | `no_such_scene` |
| Owner plugin disabled or unloaded (checked once per second, and at every call) | `plugin:<id>` scenes | — |
| This pack disabled, reloaded, or unloaded (including through a tm-control-mcp reload) | all | — |

TTL is measured in seconds of real time (`Time::Now`), independently of playback. `ttlSec: 0` is allowed
for every owner. MCP scenes with `ttlSec: 0` produce a warning in the write response and in Status,
because MCP has no session that could end them.

The **map epoch** is a counter maintained by `MapEpoch.as`. It is reconciled at the start of every tool
call, every export call, and every publish tick, so scene access and drawing never use a stale epoch. The
observed identity is:

- the address of the current map object (`GetApp().RootMap`, read with the `Dev::SetOffset` /
  `Dev::GetOffsetUint64` nod-pointer idiom used in `tm-editor-plus-plus/src/Dev.as`), plus
  `RootMap.MapInfo.MapUid`;
- in the map editor, the address of the editor object (`GetApp().Editor`) and the address of its edited
  challenge (`cast<CGameCtnEditorCommon>(GetApp().Editor).Challenge`), plus that challenge's `MapUid`,
  instead of `RootMap`'s. The edited challenge, not the playground map, must survive a test-drive. While
  a test-drive is running, the last identity observed in the editor is kept, and checked again when the
  editor returns;
- the mode family: `Menu`, `Editor` (map editor and its test, validate and playground modes), or `Play`.

The epoch increments whenever that identity changes. A map object being replaced by another one changes it
even if the UID is the same (a same-map reload) or empty (unsaved maps). Two editor refinements:
- **First save keeps marks.** The editor and challenge addresses are unchanged, the old UID was empty and
  the new one is not, and no reload was seen in between. The new UID is adopted without incrementing.
- **An in-editor reload always clears.** A frame in the same editor with no edited challenge, outside a
  test-drive or playground, marks a reload. The next editing frame then increments even if the addresses
  and UID repeat, which covers heap reuse of the freed challenge. Switching between the map editor
and its test-drive does **not** change it, so marks survive "press test and drive". **Gate G5** checks
editor → test → editor (kept), the same map reopened from the menu (cleared), a same-UID reload without a
menu visit (cleared), a replacement unsaved map (cleared), and, **within one editor session**, opening or
creating another challenge with the same or an empty UID (cleared), reopening the same map in the same
editor (cleared), and the first save of a new map (kept). If G5 shows that the editor reuses one
challenge object for a replacement, the guarantee for that transition is narrowed to UID changes, and the
spec says so. A deterministic test drives `MapEpoch.as` with recorded identity sequences.

`scope:"session"` scenes survive epoch changes and end only by close, TTL, or owner loss. They're for
screen-anchored or car-anchored marks that make sense on any map.

There is no "disconnect" cleanup. MCP has no session identity (the bridge hands dispatch only the tool
name and input), so TTLs are the safety net. `Status` lists MCP scenes with no TTL as a warning.

## Objects

Common fields for every object:

| Field | Type | Default | Meaning |
|---|---|---|---|
| `id` | string, 1–48 chars from `[A-Za-z0-9_.-]` | required | Unique within the scene. |
| `kind` | `box` \| `path` \| `sphere` \| `ring` \| `callout` | required | |
| `color` | named colour or `#RRGGBB` / `#RRGGBBAA` | `accent` | Named colours: brief `02-visual-language.md`. |
| `opacity` | 0..1 | 1 | Multiplies every alpha the object uses. |
| `visible` | bool | true | Hidden objects keep their state and their place in playback. |
| `emphasis` | `primary` \| `secondary` | `primary` | `secondary` multiplies alpha by 0.6 and turns off decorative motion only (§ Playback, *Motion rules*). |
| — | — | — | `visibility` is **removed** (R77). Occlusion is the scene's `layer`. An object that sends `visibility` gets `bad_request` (unknown key) with a hint naming `layer`. |

Kind-specific fields, schemas and examples are in `05-tools.md` § Object schemas. Summary:

| Kind | Geometry | Notable fields |
|---|---|---|
| `box` | axis-aligned (`min`, `max`) or oriented (`center`, `size`, `yawDeg`, `pitchDeg`, `rollDeg`) | `fill: {opacity}`, `outline: {widthPx, dash}` |
| `path` | `points` (2–2048) and `closed` | `smooth: none|catmull`, `stroke: {style: screen|tube, widthPx | diameterM, halo}`, `dash`, `startCap`, `endCap`, `reveal` |
| `sphere` | `center`, or `follow: {path, ...}`, or `anchor` | `radiusM`, `outlinePx` |
| `ring` | `center`, `radiusM`, `normal` (default up), or `anchor` | `widthPx`, `pulse` |
| `callout` | `anchor` (an object reference or a point) | `text`, `target`, `offscreen`, `maxDistanceM` |

### References between objects

- `sphere.follow.path` names a `path` object in the same scene.
- `anchor: {object: "<id>", at?: <where>}` names any object in the same scene. `at` is `center` (the
  default), `top` (box top centre), `start` or `end` (path), or `{t: 0..1}` (path, by arc length).
- `anchor: {car: "viewed"}` resolves through `VehicleState::ViewingPlayerState()`. When there is no viewed
  car, the object is not drawn and `Inspect` reports `anchorUnavailable`.
- `anchor: {point: [x,y,z]}` is a fixed point.

References are checked against the candidate state when a change is committed. A missing target, or a
target of the wrong kind (`follow.path` must name a `path`), is rejected with `bad_reference`.

Only spheres, rings and callouts have anchors. Spheres and rings can themselves be anchor targets, so
chains are possible (a callout on a ring on a sphere). The validator follows each chain and rejects it with
`bad_reference` if it loops back on itself or is longer than 4 links. Positions are resolved in dependency
order each frame, so a chain always reads this frame's positions.

## Transactions

Every write (`CreateScene`, `ApplyScene`, `SetPlayback`, `SetLayer`, `CloseScene`) is **all or nothing**:

1. Parse and validate the whole request into a detached candidate: types, ranges, finite numbers, unknown
   keys, id uniqueness, and references against the candidate state.
2. Check budgets against the candidate (limits, below). Cheap count limits (the number of scenes per
   owner, and the number of objects in the request) may be checked before step 1 as a fail-fast, so a
   request that is both over a count limit and invalid reports the `limit_*` code.
3. Precompute derived data (path smoothing, arc-length tables). Failures here (for example a path whose
   total length is 0) also reject the request.
4. Publish: replace the scene's state in one assignment, with no yield in between, and bump the revision.

A rejected request changes nothing, including revisions, TTLs and clocks. The response says which field
failed, using a JSON-pointer-like `path` (`objects[2].follow.path`).

### `ApplyScene` operations

```json
{"scene": "tour", "expectRevision": 3, "ops": [
  {"op": "put",    "object": {"id": "note", "kind": "callout", "...": "..."}},
  {"op": "patch",  "id": "ball", "set": {"color": "focus", "follow.durationSec": 6}},
  {"op": "remove", "id": "zone"},
  {"op": "removeWhere", "kind": "ring"}
]}
```

- `put` creates or fully replaces an object.
- `patch` sets fields with dotted paths. A patch MUST NOT change `kind`. It is validated as if the patched
  object had been `put` in full.
- `remove` deletes an object. Removing a path that a sphere follows, or an object that something anchors
  to, is rejected with `bad_reference` unless the same request also removes or retargets the dependants.
- Ops apply in order to the candidate. The whole list is one transaction.
- Up to 256 ops per request.

## Playback

Each scene has one clock: `{state: playing|paused|manual, timeSec, rate}`. Scene time drives every
animated property: `follow` progress, `reveal`, dash scrolling, and ring pulses. Every displayed value is
a function of scene time, so play, pause, seek and manual mode all show the same thing for the same time.

- **Advancing.** `Update(dt)` receives milliseconds. It converts once, `deltaSec = double(dt) / 1000.0`
  (`MsToSec`; Openplanet parses the literal `0.001` one ulp high, so never multiply), and
  `SceneStore.Tick(nowMs, deltaSec)` advances each `playing` scene by `deltaSec × rate`. Paused and manual scenes don't advance. (Test:
  `Update(250)` at rate 2 advances by exactly 0.5 s.)
- **`follow`**: `{path, durationSec (0.1–3600; default 4 when neither is given) | speedMps (0.01–1000), loop: once|loop|pingpong,
  ease: linear|inOut (default inOut, except linear for loop), startT (0..1, default 0), delaySec (default 0)}`.
  Progress is by arc length, so speed is constant (apart from easing) however the points are spaced. The
  **traversal duration** `D` is one full pass over the whole path: `durationSec`, or the path's sampled
  length divided by `speedMps`.
- **Follow evaluator (normative).** With active time `a = max(0, sceneTime − delaySec)`, ease `E`
  (`linear`: `E(x) = x`; `inOut`: `E(x) = x²(3 − 2x)`) and its inverse `E⁻¹`:
  1. Phase `p = E⁻¹(startT) + a / D`. (`startT` is a position on the path, so the sphere starts exactly
     there.)
  2. `once`: `q = min(p, 1)`. `loop`: `q = p − floor(p)`, except that when `p ≥ 1` is a whole number
     (within 1e-6) the lap has just completed and `q = 1`: the sphere shows at the path end, as `once`
     does at its arrival, not at the start (0c7e45c). `pingpong`: `r = p − 2·floor(p/2)`, then
     `q = r` if `r ≤ 1`, else `2 − r`.
  3. Position fraction `f = E(q)`; the sphere is at `sample(f × length)`, with the path tangent (reversed
     on a pingpong return leg).

  Whenever the evaluated active time is 0 (before and at `delaySec`, and in the first reduced-motion
  step), the sphere is at `sample(startT × length)` directly, without steps 1–3, so `startT: 1` on a
  `loop` starts at the end and not at the wrapped start. Before `delaySec` the sphere therefore holds its
  `startT` pose. `once` arrives at active time
  `(1 − E⁻¹(startT)) × D`, which is scene time `delaySec + (1 − E⁻¹(startT)) × D`, and holds the end
  pose. Easing is applied per traversal, so `loop` with
  `inOut` eases at every lap; that is why `loop` defaults to `linear`.
- **`reveal`** (path): `{durationSec, delaySec, from: start|end}`. The visible portion grows from 0 to the
  full length.
- **Horizon.** A scene's `durationSec` is the maximum, over its `follow` and `reveal` entries, of
  `delaySec + D` (one full traversal; for `reveal`, its `durationSec`). It normalises `t`; it never clamps playback. Rate,
  `startT`, repeats and the pingpong return leg don't extend it. With no `follow` or `reveal`, the horizon
  is 0.
- **`SetPlayback` actions:** `play`, `pause`, `seek`, `rate {rate: 0..8}`, and `manual {timeSec}`. `seek`
  takes exactly one of `t` (finite, 0..1, meaning `t × horizon`) or `timeSec` (finite, ≥ 0). It changes the
  clock position only, never the state or rate. A `t` seek on a scene with horizon 0 is rejected with
  `bad_value` at `t`; a `timeSec` seek always works. For a still frame, pause first and then seek, or send
  one `manual` call with the absolute time.
- New scenes start `playing` at time 0, unless `startPaused: true`.
- Scene time and TTL are independent: a paused scene still expires.

#### Motion rules

| Property | `primary`, `motion:"normal"` | `secondary` | `motion:"reduced"` |
|---|---|---|---|
| Dash scrolling | at `speedMps` | static | static |
| Ring pulse | animated | static, at base radius | static, at base radius |
| `reveal` | grows continuously | grows continuously | zero length before `delaySec + durationSec`, full length from then on |
| `follow` | continuous | continuous | quantised: hold the `startT` pose through `delaySec`, then evaluate at active time floored to multiples of `D / 4`, through the follow evaluator (so easing, wrap and reversal keep their meaning); `once` shows the end pose from its arrival time |

`follow` and `reveal` carry meaning, so `secondary` never stops them. Reduced motion applies to paused and manual
scenes too, so a reduced-motion still at `seek t:0.6` shows the quantised pose. A caller that needs an exact
pose for a still sets the scene's `motion: "normal"` first (`ApplyScene set`); write and playback outputs
report the scene's effective `motion`, so the caller can see which applies. `motion:"reduced"` is a scene field;
it defaults to `reduced` when the pack setting *Reduce motion* is on, and to `normal` otherwise.

### Path sampling (normative)

1. Remove consecutive duplicate points (closer than 1 mm). For `closed: true`, the last and first points
   count as consecutive, so a closed path that repeats its first point at the end equals one that doesn't.
2. If `smooth: "catmull"`, generate a centripetal Catmull-Rom curve (α = 0.5) through the points, and
   flatten it into segments until the chord error is at most 2 cm, capped at 64 subdivisions per input
   segment and 16384 points in total. Open paths get endpoint handles made by reflecting the neighbouring
   point; closed paths wrap their neighbours.
3. Drop every flattened span shorter than 1 mm, then build a double-precision cumulative arc-length table.
   For `closed: true`, the closing span from the last point back to the first is included. A path with no
   remaining span is rejected with `degenerate_geometry`.
4. `sample(s)`: clamp `s` to `[0, length]` (wrap it for `closed`), binary search for the span, and
   interpolate linearly. The tangent inside a span is its unit direction.
5. Tangent at a join between an incoming and an outgoing span: the normalised sum of their unit directions;
   if that sum is shorter than 1e-6 (a reversal), the outgoing direction. At the start of an open path, the
   outgoing direction; at its end, the incoming direction. On a closed path, `s = 0` and `s = length` are
   the same join.
6. Results are always finite. Tests cover an exact reversal (`[[0,0,0],[1,0,0],[0,0,0]]`), both open ends,
   and closed paths with and without a repeated closing point, and check that `SamplePath` and the renderer
   agree.

`Draw3D.SamplePath` exposes exactly this function, so consumers see the same positions the renderer uses.

## Limits

| Limit | Value | Code |
|---|---|---|
| Scenes per owner | 64 | `limit_scenes` |
| Scenes in total | 256 | `limit_scenes` |
| Objects per scene | 512 | `limit_objects` |
| Objects in total (all scenes) | 4096 | `limit_objects` |
| Points per path (input) | 2048 | `limit_points` |
| Points per path (after smoothing) | 16384 | `limit_points` |
| Callout text | 256 bytes, at most 4 lines after wrapping (`05-tools.md` § Callout display) | `bad_value` |
| Request size | 1 MiB of serialized JSON, this pack's own limit (the bridge accepts up to 16 MiB per socket request) | `request_too_large` |
| Coordinates | finite, absolute value ≤ 100000 m | `bad_value` |
| Generated geometry per frame | the encoded packet ≤ 8 MiB, **and** ≤ 300 K solid vertices, ≤ 200 K translucent vertices, ≤ 64 K stroke segments | whole objects are admitted in draw order until the next one would cross any limit; the rest are skipped for that frame and counted as `budgetSkipped` (`03-native-abi.md` § Producer budget) |

The per-frame limits are budgets on the generated geometry, not on scenes: a scene that fits every
request limit can still exceed them when many large tubes are visible at once. The vector fallback uses
the same object order and skips objects when its own CPU budget (`08-validation.md`) is exceeded.

## Errors

Every call that reaches this pack and fails returns:

```json
{"success": false, "error": "human-readable message", "code": "machine_code",
 "path": "objects[2].follow.path", "hint": "what to do", "retryable": false}
```

Two layers can reject an MCP request **before** it reaches this pack, with their own error shapes: the
Rust MCP adapter (full JSON Schema validation, code `invalid_input`) and the in-game bridge (top-level keys
and types). The published schemas are deliberately loose below the top level (`05-tools.md` § Published
schemas), so that nearly every mistake reaches this pack and gets a code, a `path` and a `hint`. Exports
are never subject to those layers.

| Code | Meaning |
|---|---|
| `bad_request` | Not an object, a missing or unknown top-level key, or an unknown key in any nested object (`path` names it). |
| `bad_value` | Wrong type, out of range, not finite, or a bad colour or name. |
| `bad_reference` | Missing, wrong-kind or cyclic reference, or a removed dependency. |
| `duplicate_id` | Two objects with the same id. |
| `degenerate_geometry` | Zero-length path, zero-size box, or zero radius. |
| `layer_required` | `CreateScene` without `layer` (R77). `path: "layer"`, hint: `"layer is required: \"world\" (hidden behind the game's world; native only) or \"overlay\" (always on top; every mode)"`. |
| `scene_exists` | `CreateScene` with an existing name and without `replace:true`. |
| `no_such_scene` / `no_such_object` | Not found in the caller's namespace. |
| `revision_conflict` | `expectRevision` didn't match (the error object carries `currentRevision` at its top level, next to `code`). |
| `limit_scenes` / `limit_objects` / `limit_points` / `request_too_large` | Budget exceeded. |
| `owner_unavailable` | Owner-resolving exports only, while Gate G4 has not passed (§ Scenes). |
| `renderer_unavailable` | From `Demo` when the renderer is `off` (no camera), and from the DEV `DebugTextures` tool when it needs a native binding or the DLL's debug export and has neither (`09-debug-textures.md`). Scenes are still accepted in every renderer mode. |
| `bad_state` | DEV `DebugTextures` only: the action does not fit the held texture or its state (`09-debug-textures.md` § Errors). |
| `limit_requests` | DEV `DebugTextures` only: more than 4 requests pending. `retryable: true`. |
| `internal` | A caught exception. `retryable: true`. Logged with the stack. |

## Accepted is not rendered

A successful write means the scene state changed. Whether it is drawing is a separate question. Write
responses therefore include `render: {mode, reason?}` describing the current renderer, and `Inspect`
reports per-object screen state from the latest frame. Only a window capture proves pixels.
