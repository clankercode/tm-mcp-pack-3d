// Draw3D consumer fixture: calls the pack's exports from its own tool-pack dispatch handler, so the live
// tests can compare Draw3D::X(I) with MCP Draw3D.X(I) (spec 06 § Parity) and check owner attribution (G4).
// Tools (pack id = this plugin's id with "-" removed, e.g. D3Fixture / D3FixtureB, from kPackIds):
//   Call     {tool, input}   -> Draw3D::Call(tool, input)
//   Typed    {tool, input}   -> the named export (Draw3D::CreateScene(input), ...)
//   Versions {}              -> {api, schema}
//   Build    {}              -> fragments from the typed builders (Exports/Draw3DBuild.as)
// Scenes are closed on unload by the pack (owner loss); the fixture does nothing on unload.

string PackId() {
    string id = Meta::ExecutingPlugin().ID;
    return id == "draw3d-consumer-b" ? "D3FixtureB" : "D3Fixture";
}

Json::Value@ Typed(const string &in tool, Json::Value@ input) {
    if (tool == "Status") return Draw3D::Status(input);
    if (tool == "CreateScene") return Draw3D::CreateScene(input);
    if (tool == "ApplyScene") return Draw3D::ApplyScene(input);
    if (tool == "SetPlayback") return Draw3D::SetPlayback(input);
    if (tool == "GetScene") return Draw3D::GetScene(input);
    if (tool == "ListScenes") return Draw3D::ListScenes(input);
    if (tool == "CloseScene") return Draw3D::CloseScene(input);
    if (tool == "Inspect") return Draw3D::Inspect(input);
    if (tool == "SamplePath") return Draw3D::SamplePath(input);
    if (tool == "Project") return Draw3D::Project(input);
    return Draw3D::Call(tool, input);
}

Json::Value@ Builders() {
    auto o = Json::Object();
    array<vec3> pts = {vec3(0, 10, 0), vec3(10, 10, 0), vec3(20, 12, 5)};
    o["V3"] = Draw3D::V3(vec3(1, 2.5, -3));
    o["BoxMinMax"] = Draw3D::BoxMinMax("b", vec3(0, 0, 0), vec3(1, 2, 3));
    o["BoxCenter"] = Draw3D::BoxCenter("bc", vec3(0, 0, 0), vec3(1, 2, 3), 30, "info");
    o["PathPoints"] = Draw3D::PathPoints("p", pts);
    o["Tube"] = Draw3D::Tube("t", pts, 0.8, "good");
    o["SphereAt"] = Draw3D::SphereAt("s", vec3(5, 10, 5));
    o["SphereFollow"] = Draw3D::SphereFollow("f", "p", 4);
    o["RingAt"] = Draw3D::RingAt("r", vec3(5, 10, 5), 3, "bad");
    o["CalloutAt"] = Draw3D::CalloutAt("c", vec3(5, 12, 5), "Hello", vec2(0.7, 0.2));
    o["CalloutOn"] = Draw3D::CalloutOn("co", "s", "On the sphere");
    auto objs = Json::Array();
    objs.Add(o["PathPoints"]);
    o["Scene"] = Draw3D::Scene("fixture", objs);
    o["OpPut"] = Draw3D::OpPut(o["SphereAt"]);
    auto fields = Json::Object();
    fields["color"] = "focus";
    o["OpPatch"] = Draw3D::OpPatch("s", fields);
    o["OpRemove"] = Draw3D::OpRemove("s");
    auto okResult = Json::Object();
    okResult["success"] = true;
    auto errResult = Json::Object();
    errResult["success"] = false;
    errResult["code"] = "no_such_scene";
    o["OkTrue"] = Draw3D::Ok(okResult);
    o["OkFalse"] = Draw3D::Ok(errResult);
    o["CodeOk"] = Draw3D::Code(okResult);
    o["CodeErr"] = Draw3D::Code(errResult);
    return o;
}

Json::Value@ Ok(Json::Value@ output) {
    auto r = Json::Object();
    r["success"] = true;
    r["output"] = output;
    return r;
}

Json::Value@ Dispatch(const string &in name, Json::Value &in input) {
    Json::Value@ req = @input;
    if (name == "Versions") {
        auto o = Json::Object();
        o["api"] = Draw3D::ApiVersion();
        o["schema"] = Draw3D::SchemaVersion();
        o["plugin"] = Meta::ExecutingPlugin().ID;
        return Ok(o);
    }
    if (name == "Build") return Ok(Builders());
    string tool = req.HasKey("tool") ? string(req["tool"]) : "";
    Json::Value@ payload = req.HasKey("input") ? req["input"] : null;
    if (payload !is null && payload.GetType() == Json::Type::Null) @payload = null;
    // The export's own result, wrapped so the bridge passes it through unchanged.
    auto r = name == "Typed" ? Typed(tool, payload) : Draw3D::Call(tool, payload);
    return Ok(r);
}

void Main() {
    auto b = TmMcp::ToolPackBuilder(PackId());
    const string anyInput = '{"type":"object","properties":{"tool":{"type":"string"},"input":{}},"additionalProperties":false}';
    b.AddTool("Call", "Draw3D::Call(tool, input) from this consumer.", anyInput);
    b.AddTool("Typed", "The named Draw3D export from this consumer.", anyInput);
    b.AddTool("Versions", "Draw3D::ApiVersion and SchemaVersion.", '{"type":"object","additionalProperties":false}');
    b.AddTool("Build", "Fragments from the Draw3D typed builders.", '{"type":"object","additionalProperties":false}');
    b.SetDispatch(Dispatch);
    // An earlier generation of this fixture may still hold the id: drop everything this plugin owns first.
    TmMcp::UnregisterToolPack(Meta::ExecutingPlugin().ID);
    auto r = TmMcp::RegisterToolPack(b);
    print("draw3d-consumer: registered " + PackId() + ": " + Json::Write(r));
}

void OnDestroyed() {
    TmMcp::UnregisterToolPack(Meta::ExecutingPlugin().ID);
}
