#if DEV
namespace Tests {
    // Task 9: the pack surface, Api::Call, Demo placement, Inspect framing, Project and registration.
    // Demo and Inspect tests use private stores and fixed cameras; nothing here touches the bridge.

    // A camera at (100, 50, -20), turned by yawDeg and pitched by pitchDeg, with no roll (CamFromValues inverts
    // the location's rotation, so pitch is applied before yaw here).
    Draw3D::CamSnap@ DemoCam(float yawDeg = 0, float pitchDeg = 0, float fovDeg = 70, const vec4 &in viewport = vec4(0, 0, 1920, 1080)) {
        mat4 r = mat4::Rotate(Math::ToRad(pitchDeg), vec3(1, 0, 0)) * mat4::Rotate(Math::ToRad(yawDeg), vec3(0, 1, 0));
        auto c = Draw3D::CamFromValues(iso4(mat4::Translate(vec3(100, 50, -20)) * r), fovDeg, viewport.z / viewport.w, 0.1f, 50000, viewport);
        if (c is null || !c.ok) throw("Bad test camera");
        return c;
    }

    // Projects every evaluated extent of a created demo scene (box corners, path points, sphere bounding
    // cubes, ring circles; callout anchors as points) and returns the largest |ndc| on each axis (1 = viewport edge) and
    // the smallest depth.
    vec3 DemoExtent(Draw3D::SceneStore@ store, const string &in scene, Draw3D::CamSnap@ cam, Draw3D::DemoFrame@ frame) {
        int i = store.IndexOf("mcp", scene);
        if (i < 0) throw("No scene " + scene);
        auto snap = Draw3D::EvaluateScene(store.scenes[i], cam, 0, null);
        float mx = 0, my = 0, minDepth = 1e30f;
        for (uint k = 0; k < snap.objs.Length; k++) {
            auto e = snap.objs[k];
            if (!e.resolved) throw("'" + e.o.id + "' did not resolve");
            array<vec3> pts;
            auto path = cast<Draw3D::PathObj>(e.o);
            auto box = cast<Draw3D::BoxObj>(e.o);
            auto ring = cast<Draw3D::RingObj>(e.o);
            if (path !is null) {
                for (uint j = 0; j < path.geom.pts.Length; j++) pts.InsertLast(path.geom.pts[j]);
            } else if (box !is null) {
                mat4 rot = Draw3D::BoxRotation(box);
                for (int c = 0; c < 8; c++) {
                    vec4 q = rot * vec4(((c & 1) != 0 ? 0.5f : -0.5f) * box.size.x, ((c & 2) != 0 ? 0.5f : -0.5f) * box.size.y,
                        ((c & 4) != 0 ? 0.5f : -0.5f) * box.size.z, 0);
                    pts.InsertLast(box.center + vec3(q.x, q.y, q.z));
                }
            } else if (ring !is null) {
                // The ring's circle at its largest pulse scale, sampled (the demo rings lie flat: normal +y).
                float r = ring.radiusM * (ring.pulse ? Math::Max(1.0f, ring.pulseScale.y) : 1.0f);
                for (int a = 0; a < 48; a++) {
                    float t = 2 * Math::PI * a / 48;
                    pts.InsertLast(e.center + vec3(r * Math::Cos(t), 0, r * Math::Sin(t)));
                }
            } else {
                // A sphere is fitted through its bounding cube in template axes (turned by the demo yaw).
                for (int c = 0; c < 8; c++)
                    pts.InsertLast(e.center + frame.Dir(vec3((c & 1) != 0 ? e.radius : -e.radius,
                        (c & 2) != 0 ? e.radius : -e.radius, (c & 4) != 0 ? e.radius : -e.radius)));
            }
            for (uint j = 0; j < pts.Length; j++) {
                vec3 rel = pts[j] - cam.pos;
                float z = Math::Dot(rel, cam.dir);
                minDepth = Math::Min(minDepth, z);
                mx = Math::Max(mx, Math::Abs(Math::Dot(rel, cam.right)) / (z * cam.tanX));
                my = Math::Max(my, Math::Abs(Math::Dot(rel, cam.up)) / (z * cam.tanY));
            }
        }
        return vec3(mx, my, minDepth);
    }

    Json::Value@ DemoOk(Draw3D::SceneStore@ store, const string &in req, Draw3D::CamSnap@ cam) {
        return OkOut(Draw3D::DemoWith(store, Jq(req), cam), "Demo " + req);
    }

    bool HasWarningWith(Json::Value@ res, const string &in needle) {
        auto w = res["warnings"];
        for (uint i = 0; i < w.Length; i++) {
            if (string(w[int(i)]).Contains(needle)) return true;
        }
        return false;
    }

    [Test]
    void Schemas_DescriptionsAndFacts(Tests::Context@ ctx) {
        for (uint i = 0; i < Draw3D::kToolNames.Length; i++) {
            string name = Draw3D::kToolNames[i];
            string d = Draw3D::ToolDescription(name);
            if (d.Length == 0 || d.Length > 400) throw(name + ": description length " + d.Length + " is not 1-400");
            if (!d.Contains("Draw3D.") && !d.Contains("Visual.")) throw(name + ": the description must name the next tool");
            auto schema = Draw3D::ToolInputSchema(name);
            if (schema is null || string(schema["type"]) != "object" || bool(schema["additionalProperties"]))
                throw(name + ": the input schema must be a closed object");
        }
        array<string> withFacts = {"CreateScene", "SetLayer", "Status"};
        for (uint i = 0; i < withFacts.Length; i++) {
            string d = Draw3D::ToolDescription(withFacts[i]);
            if (!d.Contains(Draw3D::kFactLayer)) throw(withFacts[i] + " must state the layer fact verbatim");
            if (!d.Contains(Draw3D::kFactCapture)) throw(withFacts[i] + " must state the capture fact verbatim");
        }
        if (Draw3D::kToolNames.Length != 12) throw("Expected the 12 tools of spec 05 (SetLayer joined in R77)");
        auto meta = Draw3D::ToolMetadata();
        if (bool(meta["Status"]["annotations"].HasKey("readOnlyHint"))) throw("Status must not be readOnly (it can queue a request)");
        if (!bool(meta["CloseScene"]["annotations"]["destructiveHint"])) throw("CloseScene must be destructive");
        if (bool(meta["SetLayer"]["annotations"].HasKey("readOnlyHint")) || bool(meta["SetLayer"]["annotations"]["destructiveHint"]))
            throw("SetLayer must be an explicit non-destructive write");
        array<string> reads = {"GetScene", "ListScenes", "Inspect", "SamplePath", "Project"};
        for (uint i = 0; i < reads.Length; i++) {
            if (!bool(meta[reads[i]]["annotations"]["readOnlyHint"])) throw(reads[i] + " must be readOnly");
        }
        for (uint i = 0; i < Draw3D::kToolNames.Length; i++) {
            auto a = meta[Draw3D::kToolNames[i]]["annotations"];
            if (!a.HasKey("openWorldHint") || bool(a["openWorldHint"])) throw(Draw3D::kToolNames[i] + ": openWorldHint must be false");
            if (meta[Draw3D::kToolNames[i]]["output_schema"].GetType() != Json::Type::Object) throw(Draw3D::kToolNames[i] + ": no output schema");
        }
    }

    Json::Value@ ThrowingHandler(const string &in owner, const string &in tool, Json::Value@ input) {
        throw("boom");
        return null;
    }

    Json::Value@ EchoHandler(const string &in owner, const string &in tool, Json::Value@ input) {
        auto o = Json::Object();
        o["owner"] = owner;
        o["tool"] = tool;
        o["input"] = input;
        return Draw3D::Ok(o);
    }

    [Test]
    void Api_InternalAndSizeCheck(Tests::Context@ ctx) {
        auto r = Draw3D::Api::Guarded("mcp", "Probe", Json::Object(), ThrowingHandler, false);
        ExpectErr(r, "internal", "", "a throwing handler");
        if (!bool(r["retryable"])) throw("internal must be retryable: " + Json::Write(r));
        if (!string(r["error"]).Contains("boom")) throw("internal must carry the exception text: " + Json::Write(r));
        // A null input is {}.
        auto echo = OkOut(Draw3D::Api::Guarded("plugin:x", "Probe", null, EchoHandler, false), "null input");
        if (echo["input"].GetType() != Json::Type::Object || echo["input"].Length != 0 || string(echo["owner"]) != "plugin:x")
            throw("A null input must reach the handler as {}: " + Json::Write(echo));
        // Over 1 MiB of JSON is rejected before dispatch.
        auto big = Json::Object();
        big["scene"] = "big";
        auto objs = Json::Array();
        string pad = "";
        for (int i = 0; i < 1024; i++) pad += "x";
        for (int i = 0; i < 1100; i++) objs.Add(Json::Value(pad));
        big["objects"] = objs;
        ExpectErr(Draw3D::Api::Guarded("mcp", "CreateScene", big, ThrowingHandler, false), "request_too_large", "", "over 1 MiB");
        // The size check serialises once per call: the store handlers trust Api's measurement.
        uint before = Draw3D::g_requestMeasures;
        OkOut(Draw3D::Api::Call("mcp", "ListScenes", Json::Object()), "ListScenes through Api");
        if (Draw3D::g_requestMeasures - before != 1) throw("Expected one size measurement per call, got " + (Draw3D::g_requestMeasures - before));
        if (Draw3D::g_sizeChecked !is null) throw("The checked input must be cleared after the call");
        // Unknown tools and Demo through an export are bad_request.
        ExpectErr(Draw3D::Api::Dispatch("mcp", "Nope", Json::Object()), "bad_request", "", "unknown tool");
        ExpectErr(Draw3D::Api::Dispatch("plugin:x", "Demo", Jq("{'name':'tour','layer':'overlay'}")), "bad_request", "", "Demo from an export");
    }

    [Test]
    void Api_StatusShape(Tests::Context@ ctx) {
        auto s = OkOut(Draw3D::Api::Dispatch("mcp", "Status", Json::Object()), "Status {}");
        array<string> keys = {"renderer", "build", "native", "images", "camera", "mapEpoch", "scenes", "warnings", "capture",
            "layers", "sceneLayers"};
        for (uint i = 0; i < keys.Length; i++) {
            if (!s.HasKey(keys[i])) throw("Status lacks " + keys[i] + ": " + Json::Write(s));
        }
#if DEV
        // T18 (spec 09 § Status): the DEV build carries the debug view's block; a release build omits it.
        if (!s.HasKey("debugTextures") || !s["debugTextures"].HasKey("available"))
            throw("DEV Status lacks debugTextures.available: " + Json::Write(s));
#endif
        string mode = string(s["renderer"]["mode"]);
        if (mode != "vector" && mode != "native") throw("Status renderer.mode: " + mode);
        if (bool(s["capture"]["nativeScreenshot"]) || string(s["capture"]["recommended"]) != "window grab")
            throw("capture note: " + Json::Write(s["capture"]));
        ExpectErr(Draw3D::Api::Dispatch("mcp", "Status", Jq("{'rebind':1}")), "bad_value", "rebind", "rebind not a bool");
        ExpectErr(Draw3D::Api::Dispatch("mcp", "Status", Jq("{'x':1}")), "bad_request", "x", "unknown key");
    }

    // T17 (R77): Status carries the layer state — layers.world with its reason and the depth in use,
    // and the caller's scene counts per layer.
    [Test]
    void Status_LayersShape(Tests::Context@ ctx) {
        auto s = OkOut(Draw3D::Api::Dispatch("mcp", "Status", Json::Object()), "Status {}");
        auto layers = s["layers"];
        if (!layers.HasKey("overlay") || !layers.HasKey("world"))
            throw("layers needs overlay and world: " + Json::Write(layers));
        if (!bool(layers["overlay"]["available"])) throw("overlay is always available");
        auto world = layers["world"];
        if (!world.HasKey("available")) throw("layers.world.available missing: " + Json::Write(world));
        if (!world.HasKey("overUi") || !bool(world["overUi"]))
            throw("layers.world.overUi must state the v1 UI limitation: " + Json::Write(world));
        if (!world.HasKey("depth")) throw("layers.world.depth missing");
        auto depth = world["depth"];
        const array<string> depthKeys = {"w", "h", "format", "samples"};
        for (uint i = 0; i < depthKeys.Length; i++)
            if (!depth.HasKey(depthKeys[i])) throw("layers.world.depth." + depthKeys[i] + " missing: " + Json::Write(depth));
        if (bool(world["available"])) throw("world cannot be available in the DEV suite (the renderer is not bound)");
        if (!world.HasKey("reason") || string(world["reason"]).Length == 0)
            throw("An unavailable world layer must say why: " + Json::Write(world));
        if (s["sceneLayers"].GetType() != Json::Type::Object) throw("sceneLayers must be an object of counts");
    }

    // T17: the six write outputs carry render.world; SetLayer's output names the layer.
    void ExpectRenderWorld(Json::Value@ r, const string &in what) {
        if (!r.HasKey("render")) throw(what + ": no render object in " + Json::Write(r));
        auto render = r["render"];
        if (!render.HasKey("world")) throw(what + ": render has no world object: " + Json::Write(render));
        auto w = render["world"];
        if (!w.HasKey("available") || w["available"].GetType() != Json::Type::Boolean)
            throw(what + ": render.world.available must be a boolean: " + Json::Write(w));
    }

    [Test]
    void WriteOutputs_RenderWorld(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        ExpectRenderWorld(OkOut(store.Create("mcp", CreateReq("tour", "'layer':'world','objects':[" + kBall + "]")), "create"),
            "CreateScene");
        ExpectRenderWorld(OkOut(store.Apply("mcp", SceneReq("tour", "'ops':[]")), "apply"), "ApplyScene");
        ExpectRenderWorld(OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'pause'")), "pause"), "SetPlayback");
        auto sl = OkOut(store.SetLayer("mcp", Jq("{'scene':'tour','layer':'overlay'}")), "setlayer");
        ExpectRenderWorld(sl, "SetLayer");
        if (!sl.HasKey("layer") || string(sl["layer"]) != "overlay") throw("SetLayer output must name the layer");
        ExpectRenderWorld(OkOut(store.Close("mcp", Jq("{'scene':'tour'}")), "close"), "CloseScene");
        auto cam = DemoCam();
        ExpectRenderWorld(DemoOk(store, "{'name':'route','scene':'demo-t17','layer':'overlay'}", cam), "Demo");
        // I3 (fix round 1): layer required, validated, copied into the returned input.
        ExpectErr(Draw3D::DemoWith(store, Jq("{'name':'tour'}"), cam), "layer_required", "layer", "missing layer");
        ExpectErr(Draw3D::DemoWith(store, Jq("{'name':'tour','layer':'scene'}"), cam), "bad_value", "layer", "bad layer value");
        {
            auto d = DemoOk(store, "{'name':'route','scene':'demo-layer','layer':'world'}", cam);
            if (!d["input"].HasKey("layer") || string(d["input"]["layer"]) != "world")
                throw("Demo must copy the requested layer into the returned input");
            if (string(d["input"]["scene"]) != "demo-layer") throw("Demo scene name");
        }
        // The read tools carry none.
        OkOut(store.Create("mcp", CreateReq("read", "'objects':[" + kBall + "]")), "create for reads");
        if (GetQ(store, "mcp", "read").HasKey("render")) throw("GetScene carries no render object");
        if (OkOut(store.List("mcp", Json::Object()), "list").HasKey("render")) throw("ListScenes carries no render object");
    }

    [Test]
    void Demo_PlacementScaleAndYaw(Tests::Context@ ctx) {
        for (uint n = 0; n < Draw3D::kDemoNames.Length; n++) {
            string name = Draw3D::kDemoNames[n];
            array<float> yaws = {0, 90, -135};
            for (uint y = 0; y < yaws.Length; y++) {
                auto cam = DemoCam(yaws[y], -20);
                auto store = Draw3D::SceneStore();
                auto res = DemoOk(store, "{'name':'" + name + "','distanceM':60,'layer':'overlay'}", cam);
                if (string(res["scene"]) != "demo-" + name) throw(name + ": scene name " + string(res["scene"]));
                float scale = float(res["scale"]);
                if (!(scale > 0)) throw(name + ": scale must be positive");
                // The template's bounds centre lands on the view ray at distanceM.
                vec3 c, h;
                if (!Draw3D::DemoBounds(Json::Parse(Draw3D::DemoTemplate(name)), c, h)) throw(name + ": no template bounds");
                auto f = Draw3D::PlaceDemo(cam, 60, h);
                vec3 placed = Draw3D::DemoPoint(f, c, c);
                vec3 expected = cam.pos + cam.dir * 60;
                if ((placed - expected).Length() > 1e-3f) throw(name + " yaw " + yaws[y] + ": centre " + placed.ToString() + ", expected " + expected.ToString());
                AssertNearRel(f.scale, scale, 1e-5f, name + ": the reported scale");
                // Every evaluated extent fits 70% of both axes.
                vec3 ext = DemoExtent(store, "demo-" + name, cam, f);
                if (ext.x > 0.7f + 1e-3f || ext.y > 0.7f + 1e-3f) throw(name + " yaw " + yaws[y] + ": extent " + ext.ToString() + " exceeds 70%");
                // The fitted bounds are the template's evaluated box: its corners reach 70% on the tighter axis.
                float fill = 0;
                for (int k = 0; k < 8; k++) {
                    vec3 corner = Draw3D::DemoPoint(f, c + vec3((k & 1) != 0 ? h.x : -h.x, (k & 2) != 0 ? h.y : -h.y, (k & 4) != 0 ? h.z : -h.z), c);
                    vec3 rel = corner - cam.pos;
                    float z = Math::Dot(rel, cam.dir);
                    fill = Math::Max(fill, Math::Max(Math::Abs(Math::Dot(rel, cam.right)) / (z * cam.tanX), Math::Abs(Math::Dot(rel, cam.up)) / (z * cam.tanY)));
                }
                AssertNear(fill, 0.7f, 2e-3f, name + " yaw " + yaws[y] + ": bounds fill on the tighter axis");
                if (!(ext.z > cam.nearZ)) throw(name + ": a point is before the near plane");
                if (int(res["revision"]) != 1 || !store.scenes[0].demo) throw(name + ": expected a fresh demo-marked scene");
                if (store.scenes[0].ttlSec != 120) throw(name + ": TTL " + store.scenes[0].ttlSec);
            }
        }
    }

    [Test]
    void Demo_YawMatchesBoxRotation(Tests::Context@ ctx) {
        // Demo's RotateYaw and the renderer's box yawDeg must turn the same way.
        array<float> yaws = {30, 90, -120};
        for (uint i = 0; i < yaws.Length; i++) {
            auto b = Draw3D::BoxObj();
            b.yawDeg = yaws[i];
            vec4 x = Draw3D::BoxRotation(b) * vec4(1, 0, 0, 0);
            vec3 r = Draw3D::RotateYaw(vec3(1, 0, 0), Math::ToRad(yaws[i]));
            if ((vec3(x.x, x.y, x.z) - r).Length() > 1e-4f) throw("yaw " + yaws[i] + ": box " + vec3(x.x, x.y, x.z).ToString() + " vs " + r.ToString());
        }
        // CameraYaw turns template +z onto the camera's horizontal forward, whatever the camera's axes are.
        array<float> camYaws = {0, 90, -135};
        for (uint i = 0; i < camYaws.Length; i++) {
            auto cam = DemoCam(camYaws[i], -30);
            vec3 fwd = Draw3D::RotateYaw(vec3(0, 0, 1), Draw3D::CameraYaw(cam));
            vec3 flat = vec3(cam.dir.x, 0, cam.dir.z).Normalized();
            if ((fwd - flat).Length() > 1e-4f) throw("camera yaw " + camYaws[i] + ": +z maps to " + fwd.ToString() + ", forward is " + flat.ToString());
        }
        // Straight down, the screen's up stands in for forward.
        auto down = DemoCam(0, 90);
        if (!(Math::Abs(down.dir.y) > 0.999f)) down = DemoCam(0, -90);
        float yawDown = Draw3D::CameraYaw(down);
        if (Math::IsNaN(yawDown)) throw("straight-down yaw is NaN");
    }

    // u (pixel x) of a demo's local-metre point, placed through the real transform and projected with the
    // Camera convention (ProjectCam). Throws if the point does not project in front.
    float DemoPixelX(Draw3D::DemoFrame@ f, const vec3 &in local, Draw3D::CamSnap@ cam) {
        vec2 px;
        float w;
        if (!Draw3D::ProjectCam(cam, Draw3D::DemoPoint(f, local, vec3()), px, w) || !(w < 0)) throw("a demo point did not project in front");
        return px.x;
    }

    [Test]
    void Demo_TemplateXIsScreenRight(Tests::Context@ ctx) {
        // I1: the world is left-handed against the screen (CamSnap.right is screen LEFT), so a pure yaw puts
        // world +x on screen left. The local-metre templates are written with x negated; check through
        // pixels that their -x side (their "right") lands at the larger pixel x, at several yaws and pitches.
        array<float> yaws = {0, 90, -135, 37, 180};
        array<float> pitches = {0, -30, -70};
        for (uint i = 0; i < yaws.Length; i++) {
            for (uint k = 0; k < pitches.Length; k++) {
                auto cam = DemoCam(yaws[i], pitches[k]);
                auto f = Draw3D::PlaceDemo(cam, 60, vec3(10, 10, 10));
                float plus = DemoPixelX(f, vec3(5, 0, 0), cam), minus = DemoPixelX(f, vec3(-5, 0, 0), cam);
                string at = "yaw " + yaws[i] + " pitch " + pitches[k];
                if (!(plus < minus)) throw(at + ": world-handed +x should be screen left: +x u " + plus + ", -x u " + minus);
                // The route template runs from its first point on the left to its arrowhead on the right.
                auto line = Json::Parse(Draw3D::DemoTemplate("route"))[0]["points"];
                vec3 first = Draw3D::ReadV3(line[0]), last = Draw3D::ReadV3(line[line.Length - 1]);
                float uFirst = DemoPixelX(f, first * 0.05f, cam), uLast = DemoPixelX(f, last * 0.05f, cam);
                if (!(uFirst < uLast)) throw(at + ": the route runs right to left (u " + uFirst + " -> " + uLast + ")");
            }
        }
        // End to end through Demo: the created route's first point projects left of its last.
        auto cam = DemoCam(37, -20);
        auto res = DemoOk(Draw3D::SceneStore(), "{'name':'route','layer':'overlay'}", cam);
        auto pts = res["input"]["objects"][0]["points"];
        vec2 a, b;
        float w;
        Draw3D::ProjectCam(cam, Draw3D::ReadV3(pts[0]), a, w);
        Draw3D::ProjectCam(cam, Draw3D::ReadV3(pts[pts.Length - 1]), b, w);
        if (!(a.x < b.x)) throw("Demo route: first point u " + a.x + " is not left of last point u " + b.x);
    }

    [Test]
    void Demo_MetricsScaleAndClamp(Tests::Context@ ctx) {
        auto cam = DemoCam(0, -20);
        for (uint n = 0; n < Draw3D::kDemoNames.Length; n++) {
            string name = Draw3D::kDemoNames[n];
            auto res = DemoOk(Draw3D::SceneStore(), "{'name':'" + name + "','distanceM':10,'layer':'overlay'}", cam);
            if (HasWarningWith(res, "clamped")) throw(name + " at 10 m must not clamp: " + Json::Write(res["warnings"]));
            auto objs = res["input"]["objects"];
            for (uint i = 0; i < objs.Length; i++) {
                auto o = objs[int(i)];
                if (string(o["kind"]) == "callout" && float(o["maxDistanceM"]) != 800) throw(name + ": maxDistanceM at 10 m must be 800");
            }
        }
        // maxDistanceM = max(800, 3 × distanceM).
        auto far = DemoOk(Draw3D::SceneStore(), "{'name':'callout','distanceM':1000,'layer':'overlay'}", cam);
        auto objs = far["input"]["objects"];
        for (uint i = 0; i < objs.Length; i++) {
            if (string(objs[int(i)]["kind"]) == "callout" && float(objs[int(i)]["maxDistanceM"]) != 3000) throw("maxDistanceM at 1000 m must be 3000");
        }
        // Metric fields scale; pixel sizes and times do not.
        auto t = DemoOk(Draw3D::SceneStore(), "{'name':'tour','distanceM':60,'layer':'overlay'}", cam);
        float s = float(t["scale"]);
        auto ball = t["input"]["objects"][2];
        AssertNear(float(ball["radiusM"]), 0.8f * s, 1e-4f, "ball radius scales");
        if (float(ball["follow"]["durationSec"]) != 4) throw("durationSec is a time and must not scale");
        if (float(t["input"]["objects"][1]["stroke"]["widthPx"]) != 5) throw("widthPx is a pixel size and must not scale");
        auto box = t["input"]["objects"][0];
        AssertNear(float(box["size"][0]), 64 * s, 0.002f, "box size scales");
        auto r = DemoOk(Draw3D::SceneStore(), "{'name':'route','distanceM':60,'layer':'overlay'}", cam);
        float rs = float(r["scale"]);
        auto dash = r["input"]["objects"][0]["dash"];
        AssertNear(float(dash["onM"]), 4 * rs, 1e-4f, "dash onM scales");
        AssertNear(float(dash["speedMps"]), 2 * rs, 1e-4f, "dash speedMps scales");
        // A forced clamp is reported with the field's path.
        auto tiny = Draw3D::DemoFrame();
        tiny.ok = true;
        tiny.scale = 0.001f;
        array<string> warnings;
        auto o = Draw3D::DemoObject(Jq("{'id':'b','kind':'sphere','center':[0,0,0],'radiusM':0.6}"), tiny, vec3(), 10, warnings, 3);
        if (float(o["radiusM"]) != 0.02f || warnings.Length != 1 || !warnings[0].Contains("objects[3].radiusM"))
            throw("clamp: " + Json::Write(o) + " " + Text::Join(warnings, "; "));
    }

    [Test]
    void Demo_ReplaceOnlyOwnAndNoCamera(Tests::Context@ ctx) {
        auto cam = DemoCam();
        auto store = Draw3D::SceneStore();
        DemoOk(store, "{'name':'region','layer':'overlay'}", cam);
        auto again = DemoOk(store, "{'name':'region','layer':'overlay'}", cam);
        if (int(again["revision"]) != 2) throw("A demo replaces its own scene: revision " + int(again["revision"]));
        OkOut(store.Create("mcp", CreateReq("mine")), "plain scene");
        ExpectErr(Draw3D::DemoWith(store, Jq("{'name':'tour','scene':'mine','layer':'overlay'}"), cam), "scene_exists", "scene", "not a demo scene");
        // A CreateScene replace clears the marker.
        OkOut(store.Create("mcp", CreateReq("demo-region", "'replace':true")), "replace the demo");
        ExpectErr(Draw3D::DemoWith(store, Jq("{'name':'region','layer':'overlay'}"), cam), "scene_exists", "scene", "replaced demo scene");
        ExpectErr(Draw3D::DemoWith(Draw3D::SceneStore(), Jq("{'name':'tour','layer':'overlay'}"), Draw3D::CamSnap()), "renderer_unavailable", "", "no camera");
        ExpectErr(Draw3D::DemoWith(store, Jq("{'name':'tour','distanceM':5,'layer':'overlay'}"), cam), "bad_value", "distanceM", "below 10 m");
        ExpectErr(Draw3D::DemoWith(store, Jq("{'name':'galaxy','layer':'overlay'}"), cam), "bad_value", "name", "unknown name");
        ExpectErr(Draw3D::DemoWith(store, Json::Object(), cam), "bad_request", "name", "missing name");
        // The returned input reproduces the scene through CreateScene.
        auto tour = DemoOk(store, "{'name':'tour','scene':'t2','layer':'overlay'}", cam);
        auto other = Draw3D::SceneStore();
        auto created = OkOut(other.Create("mcp", tour["input"]), "replay the returned input");
        if (int(created["objectCount"]) != 4) throw("replay object count");
    }

    [Test]
    void Inspect_SuggestedViewFitsBothAxes(Tests::Context@ ctx) {
        array<vec4> viewports = {vec4(0, 0, 1920, 1080), vec4(0, 0, 800, 1200)};
        for (uint k = 0; k < viewports.Length; k++) {
            auto cam = DemoCam(0, 0, 60, viewports[k]);
            auto store = Draw3D::SceneStore();
            OkOut(store.Create("mcp", CreateReq("box", "'objects':[{'id':'b','kind':'box','min':[0,0,0],'max':[20,10,40]}]")), "create");
            auto res = Draw3D::InspectWith(store.scenes[0], null, null, cam, null, 0);
            auto view = res["suggestedView"];
            if (!view.HasKey("target") || !view["target"].HasKey("x") || !view.HasKey("targetDistance"))
                throw("suggestedView must use Visual.LookAt's names: " + Json::Write(view));
            float d = float(view["targetDistance"]);
            float r = Math::Sqrt(20 * 20 + 10 * 10 + 40 * 40) * 0.5f;
            AssertNear(float(view["target"]["x"]), 10, 1e-3f, "target x");
            AssertNear(float(view["target"]["z"]), 20, 1e-3f, "target z");
            // The 15% larger sphere is tangent to the tighter half-angle.
            float half = Math::Min(Math::Atan(cam.tanX), Math::Atan(cam.tanY));
            AssertNear(1.15f * r / d, Math::Sin(half), 1e-4f, "15% margin on the tighter axis");
            if (!(1.15f * r / d <= Math::Sin(Math::Atan(cam.tanX)) + 1e-5f && 1.15f * r / d <= Math::Sin(Math::Atan(cam.tanY)) + 1e-5f))
                throw("suggestedView must fit both axes");
            if (string(res["occlusion"]) != "unknown") throw("occlusion must be unknown in v1");
        }
    }

    [Test]
    void Inspect_StatesAndCallouts(Tests::Context@ ctx) {
        auto cam = DemoCam();
        auto store = Draw3D::SceneStore();
        string front = Jv(cam.pos + cam.dir * 60), back = Jv(cam.pos - cam.dir * 60);
        OkOut(store.Create("mcp", CreateReq("s", "'objects':[{'id':'front','kind':'sphere','center':" + front + "},"
            "{'id':'back','kind':'sphere','center':" + back + "},"
            "{'id':'note','kind':'callout','anchor':{'object':'front'},'text':'hi','maxDistanceM':10},"
            "{'id':'off','kind':'ring','center':" + front + ",'visible':false}]")), "create");
        auto res = Draw3D::InspectWith(store.scenes[0], null, null, cam, null, 0);
        auto objs = res["objects"];
        if (string(objs[0]["state"]) != "onscreen" || !objs[0].HasKey("screenBox")) throw("front: " + Json::Write(objs[0]));
        if (string(objs[1]["state"]) != "behind") throw("back: " + Json::Write(objs[1]));
        if (string(objs[2]["callout"]) != "hiddenDistance") throw("note: " + Json::Write(objs[2]));
        if (string(objs[3]["state"]) != "hidden") throw("off: " + Json::Write(objs[3]));
        if (!HasWarningWith(res, "callout 'note' would be hidden by maxDistanceM")) throw("Expected the maxDistanceM warning: " + Json::Write(res["warnings"]));
        array<string> ids = {"back"};
        auto one = Draw3D::InspectWith(store.scenes[0], ids, null, cam, null, 0);
        if (one["objects"].Length != 1 || string(one["objects"][0]["id"]) != "back") throw("ids filter: " + Json::Write(one["objects"]));
        auto none = Draw3D::InspectWith(store.scenes[0], null, null, Draw3D::CamSnap(), null, 0);
        if (string(none["objects"][0]["state"]) != "noCamera" || !JIsNull(none["suggestedView"]))
            throw("no camera: " + Json::Write(none));
    }

    [Test]
    void Project_ScreenAndBehind(Tests::Context@ ctx) {
        auto cam = DemoCam();
        array<vec3> pts = {cam.pos + cam.dir * 50, cam.pos - cam.dir * 50, cam.pos + cam.dir * 10 + cam.right * 100};
        auto res = Draw3D::ProjectWith(pts, cam, "frame");
        auto p = res["points"];
        AssertNear(float(p[0]["screen"][0]), 0.5f, 1e-4f, "centre u");
        AssertNear(float(p[0]["screen"][1]), 0.5f, 1e-4f, "centre v");
        if (!bool(p[0]["onScreen"]) || bool(p[0]["behind"])) throw("centre: " + Json::Write(p[0]));
        if (!bool(p[1]["behind"]) || bool(p[1]["onScreen"]) || !JIsNull(p[1]["screen"])) throw("behind: " + Json::Write(p[1]));
        if (bool(p[2]["onScreen"]) || bool(p[2]["behind"])) throw("off to the side: " + Json::Write(p[2]));
        if (float(res["viewport"]["w"]) != 1920) throw("viewport: " + Json::Write(res["viewport"]));
        ExpectErr(Draw3D::ProjectTool(Jq("{'points':[]}")), "bad_value", "points", "no points");
        ExpectErr(Draw3D::ProjectTool(Jq("{'points':[[0,0]]}")), "bad_value", "points[0][2]", "a 2D point");
    }

    [Test]
    void SamplePath_FormsAndSelectors(Tests::Context@ ctx) {
        auto res = OkOut(Draw3D::SamplePathTool("mcp", Jq("{'points':[[0,0,0],[10,0,0]],'at':[0,0.5,1]}")), "inline at");
        AssertNear(float(res["lengthM"]), 10, 1e-6f, "length");
        AssertNear(float(res["samples"][1]["pos"][0]), 5, 1e-5f, "midpoint");
        auto c = OkOut(Draw3D::SamplePathTool("mcp", Jq("{'points':[[0,0,0],[10,0,0]],'count':5}")), "count");
        if (c["samples"].Length != 5) throw("count 5");
        auto s = OkOut(Draw3D::SamplePathTool("mcp", Jq("{'points':[[0,0,0],[10,0,0]],'spacingM':2.5}")), "spacing");
        if (s["samples"].Length != 5) throw("spacing 2.5 on 10 m gives 5 samples, got " + s["samples"].Length);
        ExpectErr(Draw3D::SamplePathTool("mcp", Jq("{'points':[[0,0,0],[10,0,0]],'count':2,'at':[0]}")), "bad_value", "count", "two selectors");
        ExpectErr(Draw3D::SamplePathTool("mcp", Jq("{'points':[[0,0,0],[10,0,0]]}")), "bad_request", "at", "no selector");
        ExpectErr(Draw3D::SamplePathTool("mcp", Jq("{'scene':'x','id':'p','points':[[0,0,0],[1,0,0]],'count':2}")), "bad_value", "points", "both forms");
        ExpectErr(Draw3D::SamplePathTool("mcp", Jq("{'points':[[0,0,0],[0,0,0]],'count':2}")), "degenerate_geometry", "points", "zero length");
        ExpectErr(Draw3D::SamplePathTool("mcp", Jq("{'points':[[0,0,0],[10,0,0]],'spacingM':0.001}")), "bad_value", "spacingM", "over 4096");
        ExpectErr(Draw3D::SamplePathTool("mcp", Jq("{'points':[[0,0,0],[10,0,0]],'at':[1.5]}")), "bad_value", "at[0]", "fraction res of range");
    }

    // A recorded bridge for the registration flow.
    class FakeBridge : Draw3D::PackBridge {
        array<Json::Value@> replies;  // Register replies, in order
        array<Json::Value@> lists;    // ListToolPacks replies, in order; the last one repeats
        Json::Value@ list;
        array<string> sent;           // Json::Write of each Register options
        bool enabled = true;
        string unregistered;

        Json::Value@ Register(Json::Value@ options) {
            sent.InsertLast(Json::Write(options));
            if (replies.IsEmpty()) return Jq("{'success':false,'code':'no_reply'}");
            auto r = replies[0];
            replies.RemoveAt(0);
            return r;
        }
        Json::Value@ List() {
            if (lists.IsEmpty()) return list;
            auto r = lists[0];
            if (lists.Length > 1) lists.RemoveAt(0);
            return r;
        }
        void Unregister(const string &in pluginId) { unregistered = pluginId; }
        bool BridgeEnabled() { return enabled; }
    }

    Json::Value@ PackList(const string &in plugin, const string &in generation) {
        if (plugin.Length == 0) return Jq("{'success':true,'output':{'packs':[{'id':'Other','plugin':'x','generation':'1'}]}}");
        return Jq("{'success':true,'output':{'packs':[{'id':'Draw3D','plugin':'" + plugin + "','generation':'" + generation + "'}]}}");
    }

    [Test]
    void Pack_RegistrationFlow(Tests::Context@ ctx) {
        // Already registered by us: replace with the entry's generation, as a JSON string.
        auto b = FakeBridge();
        b.replies = {Jq("{'success':false,'code':'pack_already_registered'}"), Jq("{'success':true,'output':{'generation':'8'}}")};
        @b.list = PackList("tm-mcp-pack-3d", "7");
        auto s = Draw3D::PackState();
        if (!s.Register(b, "tm-mcp-pack-3d") || s.generation != "8") throw("replace flow: " + Json::Write(s.StatusJson()));
        if (b.sent.Length != 2 || b.sent[1] != "{\"expectedGeneration\":\"7\",\"replace\":true}" && b.sent[1] != "{\"replace\":true,\"expectedGeneration\":\"7\"}")
            throw("replace options: " + Text::Join(b.sent, " | "));
        // Stale generation: read again and decide again; the entry has gone, so register plainly.
        @b = FakeBridge();
        b.replies = {Jq("{'success':false,'code':'pack_already_registered'}"), Jq("{'success':false,'code':'stale_generation'}"),
            Jq("{'success':true,'output':{'generation':'9'}}")};
        b.lists = {PackList("tm-mcp-pack-3d", "7"), PackList("", "")};
        @s = Draw3D::PackState();
        // The second list read shows the entry gone, so the third registration has no replacement fields.
        if (!s.Register(b, "tm-mcp-pack-3d") || s.generation != "9" || b.sent.Length != 3 || b.sent[2] != "{}")
            throw("stale flow: " + Json::Write(s.StatusJson()) + " " + Text::Join(b.sent, " | "));
        // Another owner: a collision, left alone.
        @b = FakeBridge();
        b.replies = {Jq("{'success':false,'code':'pack_already_registered'}")};
        @b.list = PackList("someone-else", "3");
        @s = Draw3D::PackState();
        if (s.Register(b, "tm-mcp-pack-3d") || s.collision != "someone-else" || b.sent.Length != 1) throw("collision: " + Json::Write(s.StatusJson()));
        // Busy: wait for the next tick.
        @b = FakeBridge();
        b.replies = {Jq("{'success':false,'code':'pack_busy'}")};
        @s = Draw3D::PackState();
        if (s.Register(b, "tm-mcp-pack-3d") || s.lastError != "pack_busy" || b.sent.Length != 1) throw("busy: " + Json::Write(s.StatusJson()));
        // Reconcile: our generation present is a no-op; missing re-registers; bridge disabled marks unregistered.
        @b = FakeBridge();
        @s = Draw3D::PackState();
        s.registered = true;
        s.generation = "4";
        @b.list = PackList("tm-mcp-pack-3d", "4");
        s.Reconcile(b, "tm-mcp-pack-3d");
        if (b.sent.Length != 0 || !s.registered) throw("reconcile no-op");
        @b.list = PackList("", "");
        b.replies = {Jq("{'success':true,'output':{'generation':'5'}}")};
        s.Reconcile(b, "tm-mcp-pack-3d");
        if (b.sent.Length != 1 || s.generation != "5") throw("reconcile repair: " + Json::Write(s.StatusJson()));
        // Another owner at reconciliation: a collision, with no registration attempt (no pack rebuild).
        @b.list = PackList("someone-else", "3");
        uint before = b.sent.Length;
        s.Reconcile(b, "tm-mcp-pack-3d");
        s.Reconcile(b, "tm-mcp-pack-3d");
        if (b.sent.Length != before || s.registered || s.collision != "someone-else") throw("reconcile collision: " + Json::Write(s.StatusJson()));
        b.enabled = false;
        s.Reconcile(b, "tm-mcp-pack-3d");
        if (s.registered) throw("a disabled bridge leaves us unregistered");
    }

    // Spec 08 § Performance budgets: Status returns the AngelScript evaluation and tessellation costs, and
    // A14's budgetSkipped.
    [Test]
    void Status_FrameTimesAndBudget(Tests::Context@ ctx) {
        Draw3D::FrameTimes t;
        t.Eval(300);
        t.Publish(600);
        if (t.evalUs != 300 || t.publishUs != 600 || t.renderUs != 0) throw("last values");
        AssertNearRel(t.evalMeanUs, 1.0f, 1e-5f, "eval mean after one 300 us sample (1/300 of it)");
        for (uint i = 0; i < 3000; i++) t.Eval(300);
        AssertNearRel(t.evalMeanUs, 300.0f, 1e-3f, "eval mean converges on a steady cost");
        auto o = Draw3D::StatusOutput();
        if (!o.HasKey("frame")) throw("Status has no frame object");
        auto f = o["frame"];
        const array<string> keys = {"evalUs", "evalMeanUs", "publishUs", "publishMeanUs", "renderUs", "renderMeanUs",
                                    "budgetSkipped", "gameFrame", "cacheHits", "cacheMisses", "reusedBodies", "slicesChanged"};
        for (uint i = 0; i < keys.Length; i++)
            if (!f.HasKey(keys[i]) || f[keys[i]].GetType() != Json::Type::Number) throw("frame." + keys[i] + " missing");
    }
}
#endif
