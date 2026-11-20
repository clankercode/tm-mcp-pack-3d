// Draw3D consumer fixture: calls the pack's exports from ITS OWN coroutine (spec 06 § Attribution, ruling R66),
// so the live tests can compare Draw3D::X(I) with MCP Draw3D.X(I) (spec 06 § Parity) and check owner
// attribution (G4). A tool-pack dispatch handler runs inside tm-control-mcp's dispatcher, where
// Meta::ExecutingPlugin() is tm-control-mcp; so Call/Typed only queue the request, and a worker started from
// this plugin's Main runs the export next frame. Poll Result for the export's result.
// Tools (pack id D3Fixture / D3FixtureB, from the plugin id):
//   Call     {tool, input}   -> {ticket}; the worker runs Draw3D::Call(tool, input)
//   Typed    {tool, input}   -> {ticket}; the worker runs the named export (Draw3D::CreateScene(input), ...)
//   Result   {ticket}        -> {pending:true} or {done:true, result, executing}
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
    if (tool == "SetLayer") return Draw3D::SetLayer(input);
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
    o["Scene"] = Draw3D::Scene("fixture", "overlay", objs);
    o["Layer"] = Draw3D::Layer("fixture", "world");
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

class Job {
    uint ticket;
    bool typed;
    string tool;
    Json::Value@ input;
    Json::Value@ result;
    string executing; // Meta::ExecutingPlugin() inside the worker, for the attribution check
    bool done;
}

array<Job@> g_jobs;
uint g_nextTicket = 1;

// Started from Main: this plugin's own context.
void Worker() {
    while (true) {
        for (uint i = 0; i < g_jobs.Length; i++) {
            auto j = g_jobs[i];
            if (j.done) continue;
            auto self = Meta::ExecutingPlugin();
            j.executing = self is null ? "" : self.ID;
            @j.result = j.typed ? Typed(j.tool, j.input) : Draw3D::Call(j.tool, j.input);
            j.done = true;
        }
        yield();
    }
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
    if (name == "Result") {
        uint ticket = req.HasKey("ticket") ? uint(double(req["ticket"])) : 0;
        auto o = Json::Object();
        for (uint i = 0; i < g_jobs.Length; i++) {
            if (g_jobs[i].ticket != ticket) continue;
            if (!g_jobs[i].done) { o["pending"] = true; return Ok(o); }
            o["done"] = true;
            o["result"] = g_jobs[i].result;
            o["executing"] = g_jobs[i].executing;
            g_jobs.RemoveAt(i);
            return Ok(o);
        }
        o["error"] = "unknown ticket";
        return Ok(o);
    }
    auto j = Job();
    j.ticket = g_nextTicket++;
    j.typed = name == "Typed";
    j.tool = req.HasKey("tool") ? string(req["tool"]) : "";
    @j.input = req.HasKey("input") ? Json::Parse(Json::Write(req["input"])) : null; // detached from the bridge
    if (j.input !is null && Json::Write(j.input) == "null") @j.input = null;
    g_jobs.InsertLast(j);
    auto o = Json::Object();
    o["ticket"] = j.ticket;
    return Ok(o);
}

void Main() {
    startnew(Worker); // this plugin's own context: exports called here attribute to plugin:<this id>
    auto b = TmMcp::ToolPackBuilder(PackId());
    const string anyInput = '{"type":"object","properties":{"tool":{"type":"string"},"input":{}},"additionalProperties":false}';
    b.AddTool("Call", "Queue Draw3D::Call(tool, input) on this consumer's own coroutine; returns {ticket}.", anyInput);
    b.AddTool("Typed", "Queue the named Draw3D export on this consumer's own coroutine; returns {ticket}.", anyInput);
    b.AddTool("Result", "The queued export's result: {pending} or {done, result, executing}.", '{"type":"object","properties":{"ticket":{"type":"integer"}},"required":["ticket"],"additionalProperties":false}');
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
