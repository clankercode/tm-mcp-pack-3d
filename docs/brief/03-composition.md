# 03: Composition from other plugins

`tm-mcp-pack-presentations` (and any other plugin) can build richer effects from the exports, without
going through MCP. The full export contract is in the spec, [06-exports.md](../spec/06-exports.md). This
page shows the intended *shape* of that code.

## Principles

- **The consumer owns its scenes.** A scene created through an export belongs to the calling plugin
  (`plugin:tm-mcp-pack-presentations`). Agents cannot see or edit it, and other plugins cannot either; in
  turn, the consumer sees only its own scenes. When the consumer unloads, its scenes are removed. The
  owner comes from Openplanet's record of the calling plugin; until the pack has proven that this works
  (spec Gate G4), the scene operations return `code:"owner_unavailable"` rather than guessing. `Status`,
  `Project`, inline `SamplePath` and the builders keep working (exact list: spec `04-scene-model.md`
  § Scenes).
- **Compose, don't extend.** A bar graph is boxes plus callouts, not a new renderer primitive. If a pattern
  needs a capability the primitives lack, it becomes a backlog item for this pack. The consumer does not
  work around the gap.
- **Batch changes.** Build the whole composition with one `CreateScene`, and change it with one
  `ApplyScene` per logical step. Never one call per object per frame.
- **Use builders for readability, JSON for transport.** The typed builders are compiled into the
  consumer and only build `Json::Value` objects. Only JSON crosses the plugin boundary.

## Example: 3D bar graph

```angelscript
// in tm-mcp-pack-presentations
Json::Value@ BarGraph(const string &in scene, const vec3 &in origin, const array<float> &in values,
                      const array<string> &in labels) {
    auto objs = Json::Array();
    float maxV = 0; for (uint i = 0; i < values.Length; i++) maxV = Math::Max(maxV, values[i]);
    for (uint i = 0; i < values.Length; i++) {
        float h = maxV <= 0 ? 0.5 : 0.5 + 20.0 * values[i] / maxV;
        vec3 base = origin + vec3(float(i) * 6.0, 0, 0);
        objs.Add(Draw3D::BoxMinMax("bar" + i, base, base + vec3(4, h, 4), "info"));
        objs.Add(Draw3D::CalloutAt("lbl" + i, base + vec3(2, h, 2), labels[i] + ": " + values[i],
                                   vec2(0.1 + 0.8 * float(i) / Math::Max(1, values.Length - 1), 0.12)));
    }
    auto req = Json::Object();
    req["scene"] = scene;
    req["objects"] = objs;
    return Draw3D::CreateScene(req);
}
```

## Example: `AnnotationBoxed`

A box around a subject, a ring at its base, and a callout attached to the box's top centre. Moving the
subject later is a single `ApplyScene` that puts a new box and ring. The callout needs no change: its
anchor refers to the box by id, so it follows.

```angelscript
auto req = Json::Object();
req["scene"] = "annot-1";
auto objs = Json::Array();
objs.Add(Draw3D::BoxCenter("subject", center, size, 0.0 /*yawDeg*/, "focus"));
objs.Add(Draw3D::RingAt("base", center - vec3(0, size.y * 0.5, 0), size.x, "focus"));
auto c = Draw3D::CalloutOn("label", "subject", "Water here makes the wheels wet", "auto");
objs.Add(c);
req["objects"] = objs;
Draw3D::CreateScene(req);
```

## Example: route race

Two paths, two spheres following them with `durationSec` set from two ghost times, both starting paused.
The presenter cues `SetPlayback {action:"play"}` on its own clock, then adds a winner callout with
`ApplyScene` when the first sphere arrives. `SamplePath` tells the consumer when that happens without
polling the renderer.

## What consumers must handle

- **Pack missing or disabled.** List `tm-mcp-pack-3d` as an *optional* dependency and guard calls with
  `#if DEPENDENCY_TM_MCP_PACK_3D`. Check `Draw3D::Status()` once before a take.
- **Rejected requests.** Every call returns `{success, output | error, code, path?, hint?}`. Branch on
  `code` (spec [04-scene-model.md](../spec/04-scene-model.md)), not on the message text.
- **Reloads.** If the 3D pack reloads, all scenes are gone, including the consumer's. That includes a
  tm-control-mcp reload, which unloads the 3D pack with it. A consumer that must survive this re-creates
  its scenes after seeing `code:"no_such_scene"`.
- **Owner unavailable.** `code:"owner_unavailable"` means the pack cannot attribute scene calls yet
  (above). Treat it like a missing pack for scenes.
