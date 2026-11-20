namespace Draw3D {
    // Demo (spec 05 § Demo): four templates in local metres around their own bounds centre, placed on the
    // camera's view ray at distanceM, turned to face the camera's yaw, and scaled uniformly so their
    // evaluated bounds fit 70% of both viewport axes and lie between the near and far planes.

    const float kDemoMinDistanceM = 10;
    const float kDemoMaxDistanceM = 1000;
    const float kDemoDefaultDistanceM = 60;
    const float kDemoFill = 0.7f;
    const float kDemoTtlSec = 120;
    const array<string> kDemoNames = {"tour", "region", "route", "callout"};

    // Templates. "tour" is the brief's canonical example verbatim, in world coordinates (recentred on its
    // bounds and turned by the camera's yaw, so it keeps the world's handedness). The other three are in
    // local metres: y up, z away from the camera, and x towards SCREEN LEFT, because the game's world is
    // left-handed against the screen: under a pure yaw, world +x lands on screen left (CamSnap.right). Their
    // x coordinates are written negated so that what is drawn on the right here is drawn on screen right
    // (DEV test Demo_TemplateXIsScreenRight).
    string DemoTemplate(const string &in name) {
        if (name == "tour") return """[
{"id":"zone","kind":"box","min":[480,9,520],"max":[544,25,584],"color":"info"},
{"id":"route","kind":"path","points":[[400,10,500],[470,12,540],[520,18,560],[600,10,620]],"smooth":"catmull","stroke":{"style":"screen","widthPx":5},"endCap":"arrow"},
{"id":"ball","kind":"sphere","radiusM":0.8,"follow":{"path":"route","durationSec":4,"loop":"loop"}},
{"id":"note","kind":"callout","anchor":{"object":"ball"},"text":"Shortcut: 1.2 s faster","target":{"screen":[0.72,0.18]}}]""";
        if (name == "region") return """[
{"id":"zone","kind":"box","min":[-32,0,-32],"max":[32,24,32],"color":"accent","fill":{"opacity":0.16},"outline":{"widthPx":3}},
{"id":"door","kind":"ring","center":[0,0.3,-38],"radiusM":6,"color":"focus","pulse":true},
{"id":"note","kind":"callout","anchor":{"object":"zone","at":"top"},"text":"Look at this area","target":{"screen":[0.2,0.2]}}]""";
        if (name == "route") return """[
{"id":"line","kind":"path","points":[[90,0,-30],[55,3,-12],[20,6,14],[-18,6,20],[-52,3,6],[-90,0,-24]],"smooth":"catmull","color":"good","stroke":{"style":"screen","widthPx":4,"halo":{"widthPx":10,"opacity":0.3}},"dash":{"kind":"chevron","onM":4,"offM":3,"speedMps":2},"endCap":"arrow"},
{"id":"note","kind":"callout","anchor":{"object":"line","at":"end"},"text":"Take this line","target":"auto"}]""";
        if (name == "callout") return """[
{"id":"base","kind":"ring","center":[0,0,0],"radiusM":2,"color":"focus"},
{"id":"spot","kind":"sphere","center":[0,6,0],"radiusM":0.4,"color":"focus"},
{"id":"note","kind":"callout","anchor":{"object":"spot"},"text":"This thing, here","target":{"screen":[0.72,0.25]},"offscreen":"pin"}]""";
        return "";
    }

    // A metric field: an object-relative dotted path, its schema range, and whether it is a coordinate.
    class DemoMetric {
        string path;
        float lo;
        float hi;
        DemoMetric(const string &in path, float lo, float hi) {
            this.path = path;
            this.lo = lo;
            this.hi = hi;
        }
    }

    // What scales (spec 05 § Demo): box sizes, radiusM, diameterM, dash onM/offM/speedMps, follow.speedMps.
    // Pixel sizes and times do not. Ranges are spec 05 § Object schemas.
    array<DemoMetric@> DemoMetrics(const string &in kind) {
        array<DemoMetric@> r;
        if (kind == "box") {
            r.InsertLast(DemoMetric("outline.dash.onM", 0.05f, 100));
            r.InsertLast(DemoMetric("outline.dash.offM", 0.05f, 100));
            r.InsertLast(DemoMetric("outline.dash.speedMps", -50, 50));
        } else if (kind == "path") {
            r.InsertLast(DemoMetric("stroke.diameterM", 0.02f, 50));
            r.InsertLast(DemoMetric("dash.onM", 0.05f, 100));
            r.InsertLast(DemoMetric("dash.offM", 0.05f, 100));
            r.InsertLast(DemoMetric("dash.speedMps", -50, 50));
        } else if (kind == "sphere") {
            r.InsertLast(DemoMetric("radiusM", 0.02f, 100));
            r.InsertLast(DemoMetric("follow.speedMps", 0.01f, 1000));
        } else if (kind == "ring") {
            r.InsertLast(DemoMetric("radiusM", 0.05f, 500));
        }
        return r;
    }

    // The camera frame a demo is placed in: the view ray, and the yaw that turns template +z to face away
    // from the camera, horizontally.
    class DemoFrame {
        vec3 origin;     // the template's bounds centre in the world
        float yaw;       // radians about +y; template +z maps to (sin yaw, 0, cos yaw)
        float scale;
        bool ok;

        // Template axes to world directions: a pure yaw (spec 05: turned to face the camera's yaw).
        vec3 Dir(const vec3 &in local) { return RotateYaw(local, yaw); }
    }

    // Template +z is "away from the camera" (spec 05: turned to face the camera's yaw).
    float CameraYaw(CamSnap@ cam) {
        vec3 f = cam.dir;
        if (f.x * f.x + f.z * f.z < 1e-8f) f = cam.up * (f.y > 0 ? -1.0f : 1.0f); // straight down or up: use the screen's up
        return Math::Atan2(f.x, f.z);
    }

    vec3 RotateYaw(const vec3 &in p, float yaw) {
        float c = Math::Cos(yaw), s = Math::Sin(yaw);
        return vec3(p.x * c + p.z * s, p.y, -p.x * s + p.z * c);
    }

    // The largest uniform scale at which every corner of the half-extent box h (in template axes, rotated
    // by yaw and centred at distance d along the view ray) projects inside kDemoFill of both viewport axes
    // and lies between the near and far planes. Each corner gives a linear bound on the scale.
    float DemoFitScale(CamSnap@ cam, float d, const vec3 &in h, float yaw) {
        float best = 1e30f;
        float fx = kDemoFill * cam.tanX, fy = kDemoFill * cam.tanY;
        for (int i = 0; i < 8; i++) {
            vec3 q = RotateYaw(vec3((i & 1) != 0 ? h.x : -h.x, (i & 2) != 0 ? h.y : -h.y, (i & 4) != 0 ? h.z : -h.z), yaw);
            float a = Math::Abs(Math::Dot(q, cam.right)), b = Math::Abs(Math::Dot(q, cam.up)), z = Math::Dot(q, cam.dir);
            // |a s| <= fx (d + z s)  →  s (a - fx z) <= fx d
            float ka = a - fx * z, kb = b - fy * z;
            if (ka > 0) best = Math::Min(best, fx * d / ka);
            if (kb > 0) best = Math::Min(best, fy * d / kb);
            if (z < 0) best = Math::Min(best, (d - cam.nearZ) / -z);
            if (z > 0) best = Math::Min(best, (cam.farZ - d) / z);
        }
        return best * 0.9999f; // stay strictly inside after float rounding
    }

    // The template's evaluated bounds: every object's bounding sphere, at its default sizes, in template
    // axes. Callout anchors count (spec 05), as points.
    bool DemoBounds(Json::Value@ objects, vec3 &out center, vec3 &out half) {
        auto store = SceneStore();
        auto req = Json::Object();
        req["scene"] = "demo-bounds";
        req["layer"] = "overlay"; // bounds evaluation is layer-independent
        req["objects"] = objects;
        req["scope"] = "session";
        req["startPaused"] = true;
        if (!bool(store.Create(kMcpOwner, req)["success"])) return false;
        auto s = store.scenes[0];
        auto snap = FrameSnapshot();
        @snap.cam = g_noCam;
        EvalScene(snap, s, SceneCache(), 0, g_noCar);
        bool any = false;
        vec3 lo, hi;
        for (uint i = 0; i < snap.objs.Length; i++) {
            auto e = snap.objs[i];
            if (!e.resolved) continue;
            vec3 extent = vec3(e.radius, e.radius, e.radius);
            auto box = cast<BoxObj>(e.o);
            if (box !is null && !box.oriented) extent = box.size * 0.5f;
            auto path = cast<PathObj>(e.o);
            if (path !is null && path.geom !is null) {
                for (uint k = 0; k < path.geom.pts.Length; k++) {
                    vec3 p = path.geom.pts[k];
                    if (!any) { lo = p; hi = p; any = true; }
                    lo = vec3(Math::Min(lo.x, p.x), Math::Min(lo.y, p.y), Math::Min(lo.z, p.z));
                    hi = vec3(Math::Max(hi.x, p.x), Math::Max(hi.y, p.y), Math::Max(hi.z, p.z));
                }
                continue;
            }
            // A following sphere can be anywhere on its path; its path's points are already in, so pad by
            // its radius around every point of the path instead.
            auto sphere = cast<SphereObj>(e.o);
            if (sphere !is null && sphere.follow !is null) {
                auto fp = cast<PathObj>(s.Find(sphere.follow.path));
                if (fp !is null && fp.geom !is null) {
                    for (uint k = 0; k < fp.geom.pts.Length; k++) {
                        vec3 p = fp.geom.pts[k];
                        if (!any) { lo = p; hi = p; any = true; }
                        lo = vec3(Math::Min(lo.x, p.x - e.radius), Math::Min(lo.y, p.y - e.radius), Math::Min(lo.z, p.z - e.radius));
                        hi = vec3(Math::Max(hi.x, p.x + e.radius), Math::Max(hi.y, p.y + e.radius), Math::Max(hi.z, p.z + e.radius));
                    }
                    continue;
                }
            }
            auto ring = cast<RingObj>(e.o);
            if (ring !is null && ring.pulse) extent = extent * Math::Max(1.0f, ring.pulseScale.y);
            if (!any) { lo = e.center - extent; hi = e.center + extent; any = true; }
            lo = vec3(Math::Min(lo.x, e.center.x - extent.x), Math::Min(lo.y, e.center.y - extent.y), Math::Min(lo.z, e.center.z - extent.z));
            hi = vec3(Math::Max(hi.x, e.center.x + extent.x), Math::Max(hi.y, e.center.y + extent.y), Math::Max(hi.z, e.center.z + extent.z));
        }
        if (!any) return false;
        center = (lo + hi) * 0.5f;
        half = (hi - lo) * 0.5f;
        return true;
    }

    // Where a demo goes: on the view ray at distance d, facing the camera's yaw, scaled to fit.
    DemoFrame@ PlaceDemo(CamSnap@ cam, float d, const vec3 &in half) {
        auto f = DemoFrame();
        f.ok = cam !is null && cam.ok;
        if (!f.ok) return f;
        f.yaw = CameraYaw(cam);
        f.origin = cam.pos + cam.dir * d;
        f.scale = DemoFitScale(cam, d, half, f.yaw);
        f.ok = f.scale > 0 && f.scale < 1e29f;
        return f;
    }

    vec3 DemoPoint(DemoFrame@ f, const vec3 &in local, const vec3 &in center) {
        return f.origin + f.Dir((local - center) * f.scale);
    }

    vec3 ReadV3(Json::Value@ a) {
        return vec3(float(a[0]), float(a[1]), float(a[2]));
    }

    // Rounded to a millimetre so the returned input reads cleanly and stays finite JSON.
    Json::Value@ DemoV3(const vec3 &in p) {
        auto a = Json::Array();
        a.Add(Json::Value(Math::Round(p.x, 3)));
        a.Add(Json::Value(Math::Round(p.y, 3)));
        a.Add(Json::Value(Math::Round(p.z, 3)));
        return a;
    }

    // Reads an object-relative dotted field, or null.
    Json::Value@ DottedGet(Json::Value@ obj, const string &in dotted) {
        auto parts = dotted.Split(".");
        Json::Value@ cur = obj;
        for (uint i = 0; i < parts.Length; i++) {
            if (cur is null || cur.GetType() != Json::Type::Object || !cur.HasKey(parts[i])) return null;
            @cur = cur[parts[i]];
        }
        return cur;
    }

    void DottedSet(Json::Value@ obj, const string &in dotted, Json::Value@ value) {
        auto parts = dotted.Split(".");
        Json::Value@ cur = obj;
        for (uint i = 0; i + 1 < parts.Length; i++) @cur = cur[parts[i]];
        cur[parts[parts.Length - 1]] = value;
    }

    // Transforms one template object into the world. Box min/max become an oriented box (a rotated
    // axis-aligned box is no longer axis-aligned); positions move with the frame; metric fields scale and
    // clamp into range with a warning naming the field.
    Json::Value@ DemoObject(Json::Value@ src, DemoFrame@ f, const vec3 &in center, float distanceM, array<string> &inout warnings,
                            uint index) {
        auto o = CloneJson(src);
        string kind = string(o["kind"]);
        string at = "objects[" + index + "]";
        float yawDeg = Math::ToDeg(f.yaw);
        if (kind == "box") {
            if (o.HasKey("min")) {
                vec3 mn = ReadV3(o["min"]), mx = ReadV3(o["max"]);
                o.Remove("min");
                o.Remove("max");
                o["center"] = DemoV3(DemoPoint(f, (mn + mx) * 0.5f, center));
                o["size"] = DemoV3((mx - mn) * f.scale);
                o["yawDeg"] = Math::Round(yawDeg, 3);
            } else {
                o["center"] = DemoV3(DemoPoint(f, ReadV3(o["center"]), center));
                o["size"] = DemoV3(ReadV3(o["size"]) * f.scale);
                o["yawDeg"] = Math::Round((o.HasKey("yawDeg") ? float(o["yawDeg"]) : 0) + yawDeg, 3);
            }
        }
        if (kind == "path") {
            auto pts = Json::Array();
            for (uint i = 0; i < o["points"].Length; i++) pts.Add(DemoV3(DemoPoint(f, ReadV3(o["points"][int(i)]), center)));
            o["points"] = pts;
        }
        if ((kind == "sphere" || kind == "ring") && o.HasKey("center")) o["center"] = DemoV3(DemoPoint(f, ReadV3(o["center"]), center));
        if (kind == "ring" && o.HasKey("normal")) o["normal"] = DemoV3(f.Dir(ReadV3(o["normal"])));
        if (o.HasKey("anchor")) {
            auto a = o["anchor"];
            if (a.HasKey("point")) a["point"] = DemoV3(DemoPoint(f, ReadV3(a["point"]), center));
            if (a.HasKey("offset")) a["offset"] = DemoV3(f.Dir(ReadV3(a["offset"])) * f.scale);
        }
        auto metrics = DemoMetrics(kind);
        for (uint m = 0; m < metrics.Length; m++) {
            auto value = DottedGet(o, metrics[m].path);
            if (value is null || value.GetType() != Json::Type::Number) continue;
            float scaled = float(value) * f.scale;
            float clamped = Math::Clamp(scaled, metrics[m].lo, metrics[m].hi);
            if (clamped != scaled)
                warnings.InsertLast(at + "." + metrics[m].path + " clamped from " + scaled + " to " + clamped);
            DottedSet(o, metrics[m].path, Json::Value(clamped));
        }
        // A demo is never hidden by its own distance (spec 05 § Demo).
        if (kind == "callout") o["maxDistanceM"] = Math::Max(800.0f, 3 * distanceM);
        return o;
    }

    // The exact CreateScene input for a demo, or null with an error in `err`.
    Json::Value@ BuildDemoWith(const string &in name, const string &in scene, const string &in layer,
                               float distanceM, CamSnap@ cam,
                               float &out scale, array<string> &out warnings, Json::Value@ &out err) {
        scale = 0;
        warnings = {};
        @err = null;
        auto objects = Json::Parse(DemoTemplate(name));
        vec3 center, half;
        if (!DemoBounds(objects, center, half)) {
            @err = Err("internal", "The '" + name + "' demo template did not evaluate.", "name", "Report this.");
            err["retryable"] = true; // spec 04: internal is retryable
            return null;
        }
        auto f = PlaceDemo(cam, distanceM, half);
        if (!f.ok) {
            @err = Err("renderer_unavailable", "There is no camera to place the demo in front of.", "",
                "Open the map editor or a map, then call Demo again. Status shows camera.available.");
            return null;
        }
        scale = f.scale;
        auto list = Json::Array();
        for (uint i = 0; i < objects.Length; i++) list.Add(DemoObject(objects[int(i)], f, center, distanceM, warnings, i));
        auto input = Json::Object();
        input["scene"] = scene;
        input["layer"] = layer; // spec 05 § Demo: the caller's layer, copied into the returned input
        input["objects"] = list;
        input["replace"] = true;
        input["ttlSec"] = kDemoTtlSec;
        return input;
    }

    // Spec interface: the CreateScene input for a named demo, from Demo's own input fields, at the
    // current camera. Null when the request is invalid or there is no camera.
    Json::Value@ BuildDemo(const string &in name, Json::Value@ input) {
        float scale;
        array<string> warnings;
        Json::Value@ err;
        float d = input !is null && input.HasKey("distanceM") && input["distanceM"].GetType() == Json::Type::Number
            ? float(input["distanceM"]) : kDemoDefaultDistanceM;
        string scene = input !is null && input.HasKey("scene") && input["scene"].GetType() == Json::Type::String
            ? string(input["scene"]) : "demo-" + name;
        if (kDemoNames.Find(name) < 0 || !(d >= kDemoMinDistanceM && d <= kDemoMaxDistanceM)) return null;
        if (input is null || !input.HasKey("layer")) return null;  // layer required (spec 05 § Demo)
        string source;
        return BuildDemoWith(name, scene, string(input["layer"]), d, InspectCamera(source), scale, warnings, err);
    }

    // ---- The tool ------------------------------------------------------------------------------------

    // Demo creates through the normal CreateScene transaction, owned by mcp. An existing scene of that name
    // is replaced only if Demo made it; the marker is Scene.demo, which a CreateScene replace resets.
    Json::Value@ DemoWith(SceneStore@ store, Json::Value@ input, CamSnap@ cam) {
        const array<string> keys = {"name", "scene", "distanceM", "schema", "layer"};
        auto v = store.Begin(input, keys);
        if (v.ok() && !input.HasKey("name")) v.Fail("bad_request", "name", "Missing required field.", "Use tour, region, route or callout.");
        string name = v.Enum(input, "name", kDemoNames, "", "");
        float d = v.Num(input, "distanceM", kDemoDefaultDistanceM, kDemoMinDistanceM, kDemoMaxDistanceM, "");
        string scene = input.HasKey("scene") ? v.Id(input, "scene", "") : "demo-" + name;
        // spec 05 § Demo: layer is required, as for CreateScene — no default (the kLayerHint is verbatim).
        if (v.ok() && !input.HasKey("layer")) v.Fail("layer_required", "layer", "Missing required field.", kLayerHint);
        const array<string> kLayerEnum = {"world", "overlay"};
        string layer = v.Enum(input, "layer", kLayerEnum, "", "");
        if (!v.ok()) return store.Fail(v);

        int existing = store.IndexOf(kMcpOwner, scene);
        if (existing >= 0 && !store.scenes[existing].demo)
            return Err("scene_exists", "A scene named '" + scene + "' exists and was not created by Demo.", "scene",
                "Pass another scene name, or close that scene first.");

        float scale;
        array<string> warnings;
        Json::Value@ err;
        auto create = BuildDemoWith(name, scene, layer, d, cam, scale, warnings, err);
        if (create is null) return err;
        auto r = store.Create(kMcpOwner, CloneJson(create));
        if (!bool(r["success"])) return r;
        int i = store.IndexOf(kMcpOwner, scene);
        if (i >= 0) store.scenes[i].demo = true;

        auto res = Json::Object();
        res["scene"] = scene;
        res["revision"] = r["output"]["revision"];
        res["input"] = create;
        res["scale"] = scale;
        res["distanceM"] = d;
        auto w = Json::Array();
        for (uint k = 0; k < warnings.Length; k++) w.Add(Json::Value(warnings[k]));
        auto createWarnings = r["output"]["warnings"];
        for (uint k = 0; k < createWarnings.Length; k++) w.Add(createWarnings[int(k)]);
        res["warnings"] = w;
        res["render"] = RenderState();
        return Ok(res);
    }

    Json::Value@ DemoTool(Json::Value@ input) {
        string source;
        return DemoWith(g_store, input, InspectCamera(source));
    }
}
