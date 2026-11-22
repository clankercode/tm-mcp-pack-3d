namespace Draw3D {
    // The pack's public surface (spec 05): tool names, descriptions, published input schemas, annotations
    // and output schemas. Every JSON document is one literal, so tests/test_static_pack.py checks the same
    // text with a real Draft 2020-12 validator on the host.

    const string kPackId = "Draw3D";

    const array<string> kToolNames = {"Status", "CreateScene", "SetLayer", "ApplyScene", "SetPlayback", "GetScene",
        "ListScenes", "CloseScene", "Inspect", "SamplePath", "Project", "Demo"};

    // Spec 05 § Tool descriptions: the two facts agents need most, verbatim in CreateScene, SetLayer and
    // Status (fact 1 replaced v1.0's x-ray note in R77; the overlay description keeps that warning).
    const string kFactLayer = "layer is required. \"world\": hidden behind blocks and terrain; native renderer only, skipped (not x-ray) otherwise. \"overlay\": always on top, every renderer. Both draw over the game's UI in v1.";
    const string kFactCapture = "The game's TakeScreenshot does not include these marks; capture the window instead (see Draw3D.Status capture).";

    const string kDescStatus = "Renderer mode, layers, scenes, warnings. {rebind:true} queues a rebind. layer is required. \"world\": hidden behind blocks and terrain; native renderer only, skipped (not x-ray) otherwise. \"overlay\": always on top, every renderer. Both draw over the game's UI in v1. The game's TakeScreenshot does not include these marks; capture the window instead (see Draw3D.Status capture). Next: Draw3D.Demo.";
    const string kDescCreateScene = "Create a scene of 3D marks (box, path, sphere, ring, callout). layer is required. \"world\": hidden behind blocks and terrain; native renderer only, skipped (not x-ray) otherwise. \"overlay\": always on top, every renderer. Both draw over the game's UI in v1. The game's TakeScreenshot does not include these marks; capture the window instead (see Draw3D.Status capture). Next: Draw3D.Inspect.";
    const string kDescSetLayer = "Move a scene to layer world or overlay; bumps the revision. layer is required. \"world\": hidden behind blocks and terrain; native renderer only, skipped (not x-ray) otherwise. \"overlay\": always on top, every renderer. Both draw over the game's UI in v1. The game's TakeScreenshot does not include these marks; capture the window instead (see Draw3D.Status capture). Next: Draw3D.Inspect.";
    const string kDescApplyScene = "Edit a scene atomically: ops put|patch|remove|removeWhere (up to 256, all or nothing) and set {ttlSec, visible, motion, fade, scope}. expectRevision guards concurrent edits. patch keys are dotted paths such as \"follow.durationSec\". Next: Draw3D.GetScene to read the result, or Draw3D.Inspect for screen state.";
    const string kDescSetPlayback = "Control a scene's clock: action play|pause|seek (t 0..1 of the horizon, or timeSec)|rate (0..8)|manual (timeSec). A seek never changes the play state; for a still, pause and then seek. Next: Draw3D.Inspect, then capture the window.";
    const string kDescGetScene = "Read one scene: canonical objects with every default filled in (each can be sent unchanged in an ApplyScene put), defaultedById, revision, playback and TTL remaining. Next: Draw3D.ApplyScene to edit it.";
    const string kDescListScenes = "List this caller's scenes with revision, object count, TTL remaining, scope and visibility. Next: Draw3D.GetScene for one scene, or Draw3D.CloseScene to remove one.";
    const string kDescCloseScene = "Remove one scene ({scene}) or all of this caller's scenes ({all:true}); marks fade out over the scene's fade time. Closing a missing scene succeeds with the warning no_such_scene. Next: Draw3D.ListScenes to confirm.";
    const string kDescInspect = "Per-object screen state (onscreen, partial, offscreen, behind, tooSmall, hidden, anchorUnavailable, noCamera) and callout display state from the latest frame, plus suggestedView, which Visual.LookAt accepts unchanged to frame the scene. ids limits the objects. Next: Visual.LookAt with suggestedView.";
    const string kDescSamplePath = "Sample a path with the renderer's own sampler: {scene, id} or inline {points, closed, smooth}, plus exactly one of at (fractions 0..1), count or spacingM. Returns lengthM and up to 4096 samples {t, s, pos, tangent}. Next: use the positions in Draw3D.ApplyScene.";
    const string kDescProject = "World to screen for 1-256 points [[x,y,z],...] with the camera the marks were drawn with last frame: screen [u,v] in 0..1, px, behind and onScreen. Next: place callouts with Draw3D.ApplyScene.";
    const string kDescDemo = "Build a demo scene in front of the camera: name tour|region|route|callout, layer \"world\"|\"overlay\" (required, as CreateScene; use \"overlay\" to draw in every renderer), distanceM 10-1000 (default 60), scene (default demo-<name>), 120 s TTL. Returns the exact CreateScene input used, to copy and adapt. Next: Draw3D.Inspect, then edit the input and send it to Draw3D.CreateScene.";

    // Spec 05 § Published schemas: the union of accepted top-level keys with their JSON types, nothing
    // below the top level except container types, and required only for keys every form needs. Integer
    // fields (schema, expectRevision, count) are JSON numbers here; the pack rejects fractions itself with
    // bad_value and a path.
    const string kInputStatus = """{"type":"object","additionalProperties":false,"properties":{"rebind":{"type":"boolean"},"picker":{"type":"boolean","description":"DEV: toggle the debug mouse-pick marker"},"schema":{"type":"number"}}}""";
    const string kInputCreateScene = """{"type":"object","additionalProperties":false,"required":["scene","layer"],"properties":{"scene":{"type":"string"},"layer":{"type":"string"},"objects":{"type":"array"},"replace":{"type":"boolean"},"ttlSec":{"type":"number"},"scope":{"type":"string"},"startPaused":{"type":"boolean"},"motion":{"type":"string"},"fade":{"type":"number"},"visible":{"type":"boolean"},"schema":{"type":"number"}}}""";
    const string kInputSetLayer = """{"type":"object","additionalProperties":false,"required":["scene","layer"],"properties":{"scene":{"type":"string"},"layer":{"type":"string"},"expectRevision":{"type":"number"},"schema":{"type":"number"}}}""";
    const string kInputApplyScene = """{"type":"object","additionalProperties":false,"required":["scene"],"properties":{"scene":{"type":"string"},"expectRevision":{"type":"number"},"ops":{"type":"array"},"set":{"type":"object"},"schema":{"type":"number"}}}""";
    const string kInputSetPlayback = """{"type":"object","additionalProperties":false,"required":["scene","action"],"properties":{"scene":{"type":"string"},"expectRevision":{"type":"number"},"action":{"type":"string"},"t":{"type":"number"},"timeSec":{"type":"number"},"rate":{"type":"number"},"schema":{"type":"number"}}}""";
    const string kInputGetScene = """{"type":"object","additionalProperties":false,"required":["scene"],"properties":{"scene":{"type":"string"},"schema":{"type":"number"}}}""";
    const string kInputListScenes = """{"type":"object","additionalProperties":false,"properties":{"schema":{"type":"number"}}}""";
    const string kInputCloseScene = """{"type":"object","additionalProperties":false,"properties":{"scene":{"type":"string"},"all":{"type":"boolean"},"expectRevision":{"type":"number"},"schema":{"type":"number"}}}""";
    const string kInputInspect = """{"type":"object","additionalProperties":false,"required":["scene"],"properties":{"scene":{"type":"string"},"ids":{"type":"array"},"schema":{"type":"number"}}}""";
    const string kInputSamplePath = """{"type":"object","additionalProperties":false,"properties":{"scene":{"type":"string"},"id":{"type":"string"},"at":{"type":"array"},"count":{"type":"number"},"spacingM":{"type":"number"},"points":{"type":"array"},"pointsRef":{"type":"object"},"closed":{"type":"boolean"},"smooth":{"type":"string"},"schema":{"type":"number"}}}""";
    const string kInputProject = """{"type":"object","additionalProperties":false,"required":["points"],"properties":{"points":{"type":"array"},"schema":{"type":"number"}}}""";
    const string kInputDemo = """{"type":"object","additionalProperties":false,"required":["name","layer"],"properties":{"name":{"type":"string"},"layer":{"type":"string"},"scene":{"type":"string"},"distanceM":{"type":"number"},"schema":{"type":"number"}}}""";

    // Informational per-kind shapes (spec 05 § Object schemas), added unreferenced as $defs to the
    // schemas that carry objects. The pack, not these, validates.
    const string kObjectDefs = """{
"vec3":{"type":"array","items":{"type":"number","minimum":-100000,"maximum":100000},"minItems":3,"maxItems":3},
"color":{"type":"string","description":"accent|info|good|bad|focus|neutral, #RRGGBB or #RRGGBBAA. bad, focus and neutral change dash and width defaults.","default":"accent"},
"common":{"type":"object","required":["id","kind"],"properties":{"id":{"type":"string","pattern":"^[A-Za-z0-9][A-Za-z0-9_.-]{0,47}$"},"kind":{"enum":["box","path","sphere","ring","callout"]},"color":{"$ref":"#/$defs/color"},"opacity":{"type":"number","minimum":0,"maximum":1,"default":1},"visible":{"type":"boolean","default":true},"emphasis":{"enum":["primary","secondary"],"default":"primary"}}},
"dash":{"anyOf":[{"const":false},{"type":"object","additionalProperties":false,"properties":{"kind":{"enum":["dash","chevron"],"default":"dash"},"onM":{"type":"number","minimum":0.05,"maximum":100,"default":2},"offM":{"type":"number","minimum":0.05,"maximum":100,"default":1.5},"speedMps":{"type":"number","minimum":-50,"maximum":50,"default":2}}}]},
"anchor":{"anyOf":[{"type":"object","additionalProperties":false,"required":["object"],"properties":{"object":{"type":"string"},"at":{"anyOf":[{"enum":["center","top","start","end"]},{"type":"object","additionalProperties":false,"required":["t"],"properties":{"t":{"type":"number","minimum":0,"maximum":1}}}],"default":"center"}}},{"type":"object","additionalProperties":false,"required":["point"],"properties":{"point":{"$ref":"#/$defs/vec3"}}},{"type":"object","additionalProperties":false,"required":["car"],"properties":{"car":{"const":"viewed"},"offset":{"$ref":"#/$defs/vec3"},"frame":{"enum":["world","car"],"default":"world"}}}]},
"box":{"allOf":[{"$ref":"#/$defs/common"}],"description":"Exactly one form: min+max (axis-aligned) or center+size with yawDeg, pitchDeg, rollDeg.","properties":{"kind":{"const":"box"},"min":{"$ref":"#/$defs/vec3"},"max":{"$ref":"#/$defs/vec3"},"center":{"$ref":"#/$defs/vec3"},"size":{"$ref":"#/$defs/vec3"},"yawDeg":{"type":"number","default":0},"pitchDeg":{"type":"number","default":0},"rollDeg":{"type":"number","default":0},"fill":{"anyOf":[{"const":false},{"type":"object","additionalProperties":false,"properties":{"opacity":{"type":"number","minimum":0,"maximum":1,"default":0.16}}}]},"outline":{"anyOf":[{"const":false},{"type":"object","additionalProperties":false,"properties":{"widthPx":{"type":"number","minimum":0.5,"maximum":32,"default":2.5},"dash":{"$ref":"#/$defs/dash"}}}]}}},
"path":{"allOf":[{"$ref":"#/$defs/common"}],"oneOf":[{"required":["points"]},{"required":["pointsRef"]}],"properties":{"kind":{"const":"path"},"points":{"type":"array","minItems":2,"maxItems":2048,"items":{"$ref":"#/$defs/vec3"}},"pointsRef":{"type":"object","additionalProperties":false,"required":["file"],"description":"Read the points from a JSON file instead of sending them: file is relative to PluginStorage (e.g. tm-mcp-pack-presentations/car-paths/x.json), at is a JSON pointer to the [[x,y,z],...] array (default \"\" = the file root). Read once when the request is validated.","properties":{"file":{"type":"string","pattern":"^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*\\.json$"},"at":{"type":"string","default":""}}},"closed":{"type":"boolean","default":false},"smooth":{"enum":["none","catmull"],"default":"none"},"stroke":{"anyOf":[{"type":"object","additionalProperties":false,"properties":{"style":{"const":"screen"},"widthPx":{"type":"number","minimum":0.5,"maximum":64,"default":4},"halo":{"anyOf":[{"const":false},{"type":"object","additionalProperties":false,"properties":{"widthPx":{"type":"number","minimum":0.5,"maximum":64,"default":10},"opacity":{"type":"number","minimum":0,"maximum":1,"default":0.3}}}]}}},{"type":"object","additionalProperties":false,"required":["style"],"properties":{"style":{"const":"tube"},"diameterM":{"type":"number","minimum":0.02,"maximum":50,"default":0.6}}}]},"dash":{"$ref":"#/$defs/dash","description":"chevron only with a screen stroke"},"startCap":{"enum":["none","round","arrow","dot"],"default":"round"},"endCap":{"enum":["none","round","arrow","dot"],"default":"round"},"reveal":{"anyOf":[{"const":false},{"type":"object","additionalProperties":false,"required":["durationSec"],"properties":{"durationSec":{"type":"number","minimum":0.1,"maximum":3600},"delaySec":{"type":"number","minimum":0,"maximum":3600,"default":0},"from":{"enum":["start","end"],"default":"start"}}}]}}},
"follow":{"type":"object","additionalProperties":false,"required":["path"],"description":"durationSec or speedMps, not both (default durationSec 4).","properties":{"path":{"type":"string"},"durationSec":{"type":"number","minimum":0.1,"maximum":3600},"speedMps":{"type":"number","minimum":0.01,"maximum":1000},"loop":{"enum":["once","loop","pingpong"],"default":"loop"},"ease":{"enum":["linear","inOut"],"description":"default linear for loop, else inOut"},"startT":{"type":"number","minimum":0,"maximum":1,"default":0},"delaySec":{"type":"number","minimum":0,"maximum":3600,"default":0}}},
"sphere":{"allOf":[{"$ref":"#/$defs/common"}],"description":"Exactly one of center, follow or anchor.","properties":{"kind":{"const":"sphere"},"center":{"$ref":"#/$defs/vec3"},"follow":{"$ref":"#/$defs/follow"},"anchor":{"$ref":"#/$defs/anchor"},"radiusM":{"type":"number","minimum":0.02,"maximum":100,"default":0.6},"minRadiusPx":{"type":"number","minimum":0,"maximum":32,"default":4},"outlinePx":{"type":"number","minimum":0,"maximum":8,"default":2}}},
"ring":{"allOf":[{"$ref":"#/$defs/common"}],"description":"Exactly one of center or anchor.","properties":{"kind":{"const":"ring"},"center":{"$ref":"#/$defs/vec3"},"anchor":{"$ref":"#/$defs/anchor"},"radiusM":{"type":"number","minimum":0.05,"maximum":500,"default":2},"normal":{"$ref":"#/$defs/vec3","default":[0,1,0]},"widthPx":{"type":"number","minimum":0.5,"maximum":32,"default":3},"pulse":{"anyOf":[{"type":"boolean"},{"type":"object","additionalProperties":false,"properties":{"periodSec":{"type":"number","minimum":0.2,"maximum":10,"default":1.2},"scale":{"type":"array","items":{"type":"number"},"minItems":2,"maxItems":2,"default":[0.5,1.5]}}}],"default":false}}},
"callout":{"allOf":[{"$ref":"#/$defs/common"}],"required":["anchor","text"],"properties":{"kind":{"const":"callout"},"anchor":{"$ref":"#/$defs/anchor"},"text":{"type":"string","minLength":1,"description":"1-256 bytes, at most 4 lines after a greedy wrap at 32 characters"},"target":{"anyOf":[{"const":"auto"},{"type":"object","additionalProperties":false,"required":["screen"],"properties":{"screen":{"type":"array","items":{"type":"number","minimum":0,"maximum":1},"minItems":2,"maxItems":2}}},{"type":"object","additionalProperties":false,"required":["offsetPx"],"properties":{"offsetPx":{"type":"array","items":{"type":"number","minimum":-4096,"maximum":4096},"minItems":2,"maxItems":2}}}],"default":"auto"},"offscreen":{"enum":["hide","pin"],"default":"hide"},"maxDistanceM":{"type":"number","minimum":1,"maximum":20000,"default":800},"sizePx":{"type":"number","minimum":14,"maximum":40,"default":22}}},
"object":{"anyOf":[{"$ref":"#/$defs/box"},{"$ref":"#/$defs/path"},{"$ref":"#/$defs/sphere"},{"$ref":"#/$defs/ring"},{"$ref":"#/$defs/callout"}]},
"op":{"anyOf":[{"type":"object","additionalProperties":false,"required":["op","object"],"properties":{"op":{"const":"put"},"object":{"$ref":"#/$defs/object"}}},{"type":"object","additionalProperties":false,"required":["op","id","set"],"properties":{"op":{"const":"patch"},"id":{"type":"string"},"set":{"type":"object","description":"dotted field paths; null restores a default"}}},{"type":"object","additionalProperties":false,"required":["op","id"],"properties":{"op":{"const":"remove"},"id":{"type":"string"}}},{"type":"object","additionalProperties":false,"required":["op","kind"],"properties":{"op":{"const":"removeWhere"},"kind":{"enum":["box","path","sphere","ring","callout"]}}}]},
"set":{"type":"object","additionalProperties":false,"properties":{"ttlSec":{"type":"number","minimum":0,"maximum":86400},"visible":{"type":"boolean"},"motion":{"enum":["normal","reduced"]},"fade":{"type":"number","minimum":0,"maximum":2},"scope":{"enum":["map","session"]}}}
}""";

    // Spec 05 § Tool list: reads are readOnlyHint; Status is not (it can queue a request); CloseScene is
    // destructive; the other writes say destructiveHint:false explicitly (MCP defaults it to true without
    // readOnlyHint); nothing reaches outside the game.
    const string kAnnotations = """{
"Status":{"destructiveHint":false,"openWorldHint":false},
"CreateScene":{"destructiveHint":false,"openWorldHint":false},
"ApplyScene":{"destructiveHint":false,"openWorldHint":false},
"SetLayer":{"destructiveHint":false,"openWorldHint":false},
"SetPlayback":{"destructiveHint":false,"openWorldHint":false},
"GetScene":{"readOnlyHint":true,"openWorldHint":false},
"ListScenes":{"readOnlyHint":true,"openWorldHint":false},
"CloseScene":{"destructiveHint":true,"openWorldHint":false},
"Inspect":{"readOnlyHint":true,"openWorldHint":false},
"SamplePath":{"readOnlyHint":true,"openWorldHint":false},
"Project":{"readOnlyHint":true,"openWorldHint":false},
"Demo":{"destructiveHint":false,"openWorldHint":false}
}""";

    // Output payload schemas (the bridge wraps them in its {ok, data.result} envelope). Loose on purpose:
    // they name the keys every success carries and their types.
    const string kOutputSchemas = """{
"Status":{"type":"object","required":["renderer","build","native","images","camera","mapEpoch","scenes","warnings","capture","layers","sceneLayers"],"properties":{"renderer":{"type":"object","required":["mode"],"properties":{"mode":{"enum":["native","vector","off"]},"reason":{"type":"string"},"request":{"type":"object"}}},"build":{"type":"object"},"native":{"type":"object"},"images":{"type":"array"},"camera":{"type":"object","properties":{"available":{"type":"boolean"},"context":{"type":"string"}}},"mapEpoch":{"type":"integer"},"frame":{"type":"object"},"scenes":{"type":"object"},"expired":{"type":"integer"},"layers":{"type":"object"},"sceneLayers":{"type":"object"},"warnings":{"type":"array","items":{"type":"string"}},"capture":{"type":"object"},"pack":{"type":"object"}}},
"CreateScene":{"type":"object","required":["scene","owner","revision","layer","objectCount","motion","render","warnings"],"properties":{"scene":{"type":"string"},"owner":{"type":"string"},"revision":{"type":"integer"},"layer":{"type":"string","enum":["world","overlay"]},"objectCount":{"type":"integer"},"motion":{"type":"string"},"render":{"type":"object","properties":{"mode":{"type":"string"},"reason":{"type":"string"},"world":{"type":"object"}}},"warnings":{"type":"array","items":{"type":"string"}}}},
"ApplyScene":{"type":"object","required":["scene","revision","layer","objectCount","motion","render","warnings"],"properties":{"scene":{"type":"string"},"revision":{"type":"integer"},"layer":{"type":"string","enum":["world","overlay"]},"objectCount":{"type":"integer"},"motion":{"type":"string"},"render":{"type":"object","properties":{"mode":{"type":"string"},"reason":{"type":"string"},"world":{"type":"object"}}},"warnings":{"type":"array","items":{"type":"string"}}}},
"SetLayer":{"type":"object","required":["scene","revision","layer","render","warnings"],"properties":{"scene":{"type":"string"},"revision":{"type":"integer"},"layer":{"type":"string","enum":["world","overlay"]},"render":{"type":"object","properties":{"mode":{"type":"string"},"reason":{"type":"string"},"world":{"type":"object"}}},"warnings":{"type":"array","items":{"type":"string"}}}},
"SetPlayback":{"type":"object","required":["scene","revision","state","timeSec","rate","durationSec","motion"],"properties":{"scene":{"type":"string"},"revision":{"type":"integer"},"state":{"enum":["playing","paused","manual"]},"timeSec":{"type":"number"},"rate":{"type":"number"},"durationSec":{"type":"number"},"motion":{"type":"string"},"render":{"type":"object","properties":{"mode":{"type":"string"},"reason":{"type":"string"},"world":{"type":"object"}}}}},
"GetScene":{"type":"object","required":["scene","owner","revision","layer","scope","ttlRemainingSec","playback","visible","motion","objects","defaultedById"],"properties":{"scene":{"type":"string"},"owner":{"type":"string"},"revision":{"type":"integer"},"layer":{"type":"string","enum":["world","overlay"]},"scope":{"type":"string"},"ttlRemainingSec":{"type":["number","null"]},"playback":{"type":"object"},"visible":{"type":"boolean"},"motion":{"type":"string"},"objects":{"type":"array"},"defaultedById":{"type":"object"}}},
"ListScenes":{"type":"object","required":["scenes"],"properties":{"scenes":{"type":"array"}}},
"CloseScene":{"type":"object","required":["closed","warnings"],"properties":{"closed":{"type":"array","items":{"type":"string"}},"warnings":{"type":"array","items":{"type":"string"}},"render":{"type":"object","properties":{"mode":{"type":"string"},"reason":{"type":"string"},"world":{"type":"object"}}}}},
"Inspect":{"type":"object","required":["frame","camera","objects","occlusion","warnings","layer","layerAvailable"],"properties":{"frame":{"type":"integer"},"source":{"type":"string"},"camera":{"type":"object"},"objects":{"type":"array"},"suggestedView":{"type":["object","null"]},"center":{"type":["array","null"]},"occlusion":{"const":"unknown"},"warnings":{"type":"array","items":{"type":"string"}},"layer":{"type":"string","enum":["world","overlay"]},"layerAvailable":{"type":"boolean"},"layerReason":{"type":"string"}}},
"SamplePath":{"type":"object","required":["lengthM","samples"],"properties":{"lengthM":{"type":"number"},"closed":{"type":"boolean"},"samples":{"type":"array"}}},
"Project":{"type":"object","required":["viewport","camera","points","warnings"],"properties":{"viewport":{"type":["object","null"]},"camera":{"type":"object"},"points":{"type":"array"},"warnings":{"type":"array","items":{"type":"string"}}}},
"Demo":{"type":"object","required":["scene","input","scale","warnings"],"properties":{"scene":{"type":"string"},"revision":{"type":"integer"},"input":{"type":"object"},"scale":{"type":"number"},"distanceM":{"type":"number"},"warnings":{"type":"array","items":{"type":"string"}},"render":{"type":"object"}}}}""";

    string ToolDescription(const string &in tool) {
        if (tool == "Status") return kDescStatus;
        if (tool == "CreateScene") return kDescCreateScene;
        if (tool == "ApplyScene") return kDescApplyScene;
        if (tool == "SetLayer") return kDescSetLayer;
        if (tool == "SetPlayback") return kDescSetPlayback;
        if (tool == "GetScene") return kDescGetScene;
        if (tool == "ListScenes") return kDescListScenes;
        if (tool == "CloseScene") return kDescCloseScene;
        if (tool == "Inspect") return kDescInspect;
        if (tool == "SamplePath") return kDescSamplePath;
        if (tool == "Project") return kDescProject;
        if (tool == "Demo") return kDescDemo;
#if DEV
        if (tool == "DebugTextures") return kDescDebugTextures;  // T18 (spec 09): the surface lives in DebugTextures.as
#endif
        return "";
    }

    // The published input schema, with the informational object $defs where objects are sent.
    Json::Value@ ToolInputSchema(const string &in tool) {
        string text = tool == "Status" ? kInputStatus : tool == "CreateScene" ? kInputCreateScene
            : tool == "ApplyScene" ? kInputApplyScene : tool == "SetLayer" ? kInputSetLayer : tool == "SetPlayback" ? kInputSetPlayback
            : tool == "GetScene" ? kInputGetScene : tool == "ListScenes" ? kInputListScenes
            : tool == "CloseScene" ? kInputCloseScene : tool == "Inspect" ? kInputInspect
            : tool == "SamplePath" ? kInputSamplePath : tool == "Project" ? kInputProject
            : tool == "Demo" ? kInputDemo
#if DEV
            : tool == "DebugTextures" ? kInputDebugTextures
#endif
            : "";
        if (text.Length == 0) return null;
        auto schema = Json::Parse(text);
        if (tool == "CreateScene" || tool == "ApplyScene") schema["$defs"] = Json::Parse(kObjectDefs);
        return schema;
    }

    // RegisterToolPackEx options.tools: {<name>: {annotations, output_schema}}.
    Json::Value@ ToolMetadata() {
        auto annotations = Json::Parse(kAnnotations);
        auto outputs = Json::Parse(kOutputSchemas);
        auto tools = Json::Object();
        for (uint i = 0; i < kToolNames.Length; i++) {
            auto meta = Json::Object();
            meta["annotations"] = annotations[kToolNames[i]];
            meta["output_schema"] = outputs[kToolNames[i]];
            tools[kToolNames[i]] = meta;
        }
#if DEV
        // T18 (spec 09 § Gating): the DEV tool rides along only in DEV builds.
        for (uint i = 0; i < kDevToolNames.Length; i++) {
            auto meta = Json::Object();
            meta["annotations"] = Json::Parse(kAnnotationsDebugTextures);
            meta["output_schema"] = Json::Parse(kOutputDebugTextures);
            tools[kDevToolNames[i]] = meta;
        }
#endif
        return tools;
    }
}
