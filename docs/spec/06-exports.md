# 06: AngelScript exports

Every MCP tool has a same-named export in namespace `Draw3D`, imported from module `"Draw3D"`. The export
and the tool call the same function in `Api.as` with the same input, so they cannot drift. Only the owner
differs: `plugin:<callerId>` instead of `mcp`.

## `info.toml`

```toml
[script]
dependencies = ["tm-control-mcp", "Camera", "VehicleState"]
module = "Draw3D"
exports = ["Exports/Draw3D.as", "Exports/Draw3DBuild.as"]
```

Both files are **ordinary** exports: they are compiled into each dependent plugin, not into this one
(Openplanet `info.toml` reference). There are no `shared_exports`.

## `Exports/Draw3D.as` — calls into this pack

```angelscript
namespace Draw3D {
    // Same input/output as the MCP tool of the same name.
    import Json::Value@ Status(Json::Value@ input) from "Draw3D";
    import Json::Value@ CreateScene(Json::Value@ input) from "Draw3D";
    import Json::Value@ ApplyScene(Json::Value@ input) from "Draw3D";
    import Json::Value@ SetPlayback(Json::Value@ input) from "Draw3D";
    import Json::Value@ SetLayer(Json::Value@ input) from "Draw3D";      // ApiVersion 2 (R77)
    import Json::Value@ GetScene(Json::Value@ input) from "Draw3D";
    import Json::Value@ ListScenes(Json::Value@ input) from "Draw3D";
    import Json::Value@ CloseScene(Json::Value@ input) from "Draw3D";
    import Json::Value@ Inspect(Json::Value@ input) from "Draw3D";
    import Json::Value@ SamplePath(Json::Value@ input) from "Draw3D";
    import Json::Value@ Project(Json::Value@ input) from "Draw3D";
    // Demo is MCP-only; it has no export.

    // Generic entry point: name is the MCP tool name without the "Draw3D." prefix.
    import Json::Value@ Call(const string &in tool, Json::Value@ input) from "Draw3D";

    // Contract versions, for feature checks.
    import int ApiVersion() from "Draw3D";        // export contract version: 2 since R77 (1 before)
    import int SchemaVersion() from "Draw3D";     // request format version (the "schema" field): 2 since R77
}
```

**R77 contract change (breaking, deliberate).** `ApiVersion()` and `SchemaVersion()` become **2**:
`CreateScene` requires `layer`, `SetLayer` is new, and object `visibility` is removed. A consumer written
for 1 must see 2 and refuse, which `tm-mcp-pack-presentations` already does (`g_MarksApiVersion != 1` →
`api_version_unsupported`, then its screen-chip fallback). That is better than its first `CreateScene`
failing with `layer_required`. A request that declares `schema: 1` is rejected with `bad_request` at
`schema`, with the hint `"schema 2: CreateScene needs layer; see consumer-migration-r77.md"`. Max owns the
plugin version; these are contract numbers, not the plugin version.

Rules:

- A `null` input is treated as `{}`. The input is **read during the call and never retained**; the pack
  copies what it keeps. Returned values are fresh objects the caller owns.
- Exports never yield and never throw. Exceptions are caught and returned as `code: "internal"`.
- Exports are callable from any of the caller's callbacks, including `Render`. They are cheap: validation
  plus a publish, with no drawing and no native calls. `Status {rebind}` only queues a request.
- **Owner.** An export that resolves a scene reads `Meta::ExecutingPlugin().ID` at entry and uses
  `plugin:<id>` as the owner. A null or empty id, or this pack's own id (cached once in `Main`, because inside
  an export `Meta::ExecutingPlugin()` is the caller), returns `owner_unavailable`.
  Scene names are resolved only in that namespace (`04-scene-model.md` § Scenes). **Gate G4** proves the
  binding for every scene operation, for two consumers that use the same scene name, for calls made from a
  consumer's own coroutine, and for cleanup when one consumer unloads. Until G4 passes,
  the scene operations return `owner_unavailable`; the authoritative list is in `04-scene-model.md`
  § Scenes. The builders always work, because they run in the consumer. There is no owner hint.

- **Attribution and dispatch nesting (ruling R66).** Attribution follows the executing plugin. A consumer's
  tool-pack dispatch handler runs inside tm-control-mcp's dispatcher, so a scene export called *there* is
  attributed to `plugin:tm-control-mcp`, not to the consumer (measured live, T13). The consumer idiom is to
  call scene-mutating exports from its own context: `Main`, its own callbacks, or a coroutine it started
  itself (a handler queues the request; a worker started from `Main` runs it). `Status`, `Project` and inline
  `SamplePath` need no owner and are fine anywhere. The test fixture (`tests/fixtures/draw3d-consumer`) is the
  reference: `Call`/`Typed` queue, a worker started in `Main` runs the export, `Result` polls.

`Demo` has no export: compositions belong to the consumer.

## `Exports/Draw3DBuild.as` — typed builders, compiled into the consumer

These functions run **inside the consumer's module**. They only build `Json::Value` fragments; they never
call into this pack. That keeps typed values such as `vec3` and `array<vec3>` from crossing plugin
boundaries, which avoids an unverified area of Openplanet's import marshalling.

```angelscript
namespace Draw3D {
    Json::Value@ V3(const vec3 &in v);                          // [x,y,z]
    Json::Value@ BoxMinMax(const string &in id, const vec3 &in mn, const vec3 &in mx, const string &in color = "accent");
    Json::Value@ BoxCenter(const string &in id, const vec3 &in center, const vec3 &in size, float yawDeg = 0, const string &in color = "accent");
    Json::Value@ PathPoints(const string &in id, const array<vec3> &in pts, float widthPx = 4, const string &in color = "accent");
    Json::Value@ PathRef(const string &in id, const string &in file, const string &in at = "", float widthPx = 4, const string &in color = "accent"); // pointsRef: a PluginStorage-relative .json file + JSON pointer
    Json::Value@ Tube(const string &in id, const array<vec3> &in pts, float diameterM = 0.6, const string &in color = "accent");
    Json::Value@ SphereAt(const string &in id, const vec3 &in center, float radiusM = 0.6, const string &in color = "accent");
    Json::Value@ SphereFollow(const string &in id, const string &in pathId, float durationSec, const string &in loop = "loop");
    Json::Value@ RingAt(const string &in id, const vec3 &in center, float radiusM = 2, const string &in color = "accent");
    Json::Value@ CalloutAt(const string &in id, const vec3 &in point, const string &in text, const vec2 &in screen01);
    Json::Value@ CalloutOn(const string &in id, const string &in objectId, const string &in text, const string &in target = "auto");

    // Request helpers
    Json::Value@ Scene(const string &in name, const string &in layer, Json::Value@ objects); // {scene, layer, objects}
    Json::Value@ Layer(const string &in name, const string &in layer);        // SetLayer input {scene, layer}
    Json::Value@ OpPut(Json::Value@ object);
    Json::Value@ OpPatch(const string &in id, Json::Value@ fields); // the op's "set"; `set` is a keyword
    Json::Value@ OpRemove(const string &in id);

    // Result helpers
    bool Ok(Json::Value@ result);                                             // success == true
    string Code(Json::Value@ result);                                         // "" on success
}
```

The builders fill in only what their parameters say. Everything else is left to the pack's defaults, so a
consumer and an agent get the same look. Each returned fragment can be edited further before it is sent
(`obj["dash"] = ...`).

Because ordinary exports compile into each consumer, a change to `Draw3DBuild.as` takes effect in a consumer
only when **that consumer** reloads. `ApiVersion()` reports the contract version of the loaded pack. A
builder change that needs a newer pack checks it.

## Parity requirement

For every export `X` and every input `I` in the parity corpus (`tests/parity/*.json`, at least 40 inputs
covering every kind and every op), `Draw3D::X(I)` from the fixture consumer and `Draw3D.X` over MCP, each
from an equivalent starting state in its own namespace, return the same JSON. The exceptions are `owner`,
which differs by design, and the volatile fields listed in the test (`frame`, timings).

The parity corpus contains only inputs that reach the pack through both entry points with the same
meaning. The invalid-input corpus (`tests/validation/*.json`) gives each case an expected result **per
entry point** (`05-tools.md` § Published schemas): over MCP, the layer that rejects it and that layer's
envelope; through the export, the pack's code, `path` and `hint`. Owner-dependent
behaviour (for example the warning for an MCP scene with `ttlSec: 0`) has its own explicit tests. Gate
check: `08-validation.md`.

## Consumer checklist

```toml
optional_dependencies = ["tm-mcp-pack-3d"]
```

```angelscript
#if DEPENDENCY_TM_MCP_PACK_3D
    if (Draw3D::ApiVersion() == 2) {
        // "world": hidden behind blocks/terrain, native only (skipped otherwise);
        // "overlay": always on top, every renderer.
        auto r = Draw3D::CreateScene(Draw3D::Scene("intro", "world", objs));
        if (!Draw3D::Ok(r)) warn("Draw3D: " + Draw3D::Code(r));
    }
#endif
```

- Choose the layer for each scene and say why in your code. Read `render.world.available` in the
  output: a `world` scene in `vector` mode, or on a game without Openplanet's developer access, is
  accepted but skipped. If your viewer must see the marks anyway, use `overlay` or call `SetLayer`.
- Migration from ApiVersion 1: `consumer-migration-r77.md`.

- Close your scenes when your take ends; they also end when your plugin unloads.
- Expect `no_such_scene` after a map change (default `scope:"map"`) or after this pack reloads.
- Don't call per frame. A moving sphere is one `follow`, not sixty `patch` calls a second.
