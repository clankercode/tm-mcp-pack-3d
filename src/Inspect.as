namespace Draw3D {
    // Inspect and Project (spec 05): read the latest frame snapshot, the one the renderer drew with.

    const float kViewMargin = 1.15f;         // suggestedView frames the bounding sphere with a 15% margin
    const float kMinViewRadiusM = 1;         // a lone point is framed as a 1 m sphere
    const vec3 kLookAtOffset = vec3(0, 8, -16); // Visual.LookAt's default cameraOffset (tm-mcp-pack-visual Tools.as)
    const uint kMaxProjectPoints = 256;

    Json::Value@ JXyz(const vec3 &in p) {
        auto o = Json::Object();
        o["x"] = p.x;
        o["y"] = p.y;
        o["z"] = p.z;
        return o;
    }

    // The latest frame's camera when the frame read one; otherwise (nothing was visible, so the publish
    // tick did not read the camera) the live camera, so a freshly created scene can still be inspected.
    // While idle (no scenes; Frame.as IdleTick) g_snap is rebuilt only by the 1 s full tick, but it then holds
    // g_noCam, so this reads the live camera.
    CamSnap@ InspectCamera(string &out source) {
        if (g_snap !is null && g_snap.cam !is null && g_snap.cam.ok) {
            source = "frame";
            return g_snap.cam;
        }
        source = "live";
        return ReadCamera();
    }

    // Evaluates one scene into a private snapshot, leaving the live frame state (caches, ghosts, pools)
    // untouched. Used when the latest frame does not hold the scene's current revision.
    FrameSnapshot@ EvaluateScene(Scene@ s, CamSnap@ cam, double nowMs, CarPose@ car) {
        auto snap = FrameSnapshot();
        @snap.cam = cam is null ? g_noCam : cam;
        snap.nowMs = nowMs;
        EvalScene(snap, s, SceneCache(), nowMs, car is null ? g_noCar : car);
        snap.empty = snap.objs.IsEmpty();
        return snap;
    }

    // suggestedView (spec 05 § Inspect): Visual.LookAt's field names. The sphere, grown by 15%, is tangent
    // to the tighter of the two frustum half-angles, so it fits both viewport axes at the current FOV.
    float SuggestedDistance(float radius, CamSnap@ cam) {
        float half = Math::Min(Math::Atan(cam.tanX), Math::Atan(cam.tanY));
        return kViewMargin * Math::Max(radius, kMinViewRadiusM) / Math::Sin(half);
    }

    // The bounding sphere of evaluated spheres: the centre of their box, and the farthest reach from it.
    bool BoundingSphere(const array<EvalObj@> &in objs, vec3 &out center, float &out radius) {
        center = vec3();
        radius = 0;
        bool any = false;
        vec3 lo, hi;
        for (uint i = 0; i < objs.Length; i++) {
            auto e = objs[i];
            vec3 r = vec3(e.radius, e.radius, e.radius);
            if (!any) {
                lo = e.center - r;
                hi = e.center + r;
                any = true;
                continue;
            }
            lo = vec3(Math::Min(lo.x, e.center.x - e.radius), Math::Min(lo.y, e.center.y - e.radius), Math::Min(lo.z, e.center.z - e.radius));
            hi = vec3(Math::Max(hi.x, e.center.x + e.radius), Math::Max(hi.y, e.center.y + e.radius), Math::Max(hi.z, e.center.z + e.radius));
        }
        if (!any) return false;
        center = (lo + hi) * 0.5f;
        for (uint i = 0; i < objs.Length; i++) radius = Math::Max(radius, (objs[i].center - center).Length() + objs[i].radius);
        return true;
    }

    Json::Value@ InspectObject(EvalObj@ e, CamSnap@ cam, bool sceneVisible, const string &in forcedState = "") {
        auto o = Json::Object();
        o["id"] = e.o.id;
        o["kind"] = e.o.kind;
        // A skipped world scene's objects report layerUnavailable (R77); the spatial state stays behind it.
        string state = forcedState.Length > 0 ? forcedState : sceneVisible ? e.state : kStHidden;
        o["state"] = state;
        // pointsRef receipt: the file as sent and a digest of the points read, so a log proves what was drawn.
        auto path = cast<PathObj>(e.o);
        if (path !is null && path.pointsFile.Length > 0) {
            auto ref = Json::Object();
            ref["file"] = path.pointsFile;
            ref["at"] = path.pointsAt;
            o["pointsRef"] = ref;
            o["pointsLoaded"] = PointsLoadedJson(path);
        }
        bool camOk = cam !is null && cam.ok;
        if (camOk && e.resolved && state != kStHidden) o["distanceM"] = e.distanceM;
        bool projected = camOk && e.w < 0 && (state == kStOnscreen || state == kStPartial || state == kStOffscreen || state == kStTooSmall);
        vec4 vp = camOk ? cam.viewport : vec4(0, 0, 1, 1);
        if (e.o.kind == "callout") {
            o["callout"] = sceneVisible ? CalloutDisplayState(e) : "hiddenAnchor";
            if (projected) o["screen"] = JVec2(vec2((e.screen.x - vp.x) / vp.z, (e.screen.y - vp.y) / vp.w));
        } else if (projected && e.radiusPx > 0) {
            auto box = Json::Array();
            box.Add(Json::Value((e.screen.x - e.radiusPxX - vp.x) / vp.z));
            box.Add(Json::Value((e.screen.y - e.radiusPxY - vp.y) / vp.w));
            box.Add(Json::Value((e.screen.x + e.radiusPxX - vp.x) / vp.z));
            box.Add(Json::Value((e.screen.y + e.radiusPxY - vp.y) / vp.w));
            o["screenBox"] = box;
            o["pixelSize"] = 2 * e.radiusPx / cam.pxScale; // reference pixels
        }
        return o;
    }

    // ids: null for every object. frame: the latest snapshot (may be null); cam: the camera to evaluate
    // with when the frame does not hold this scene's current revision.
    Json::Value@ InspectWith(Scene@ s, array<string>@ ids, FrameSnapshot@ frame, CamSnap@ cam, CarPose@ car, double nowMs) {
        array<EvalObj@> evals;
        string source = "";
        if (frame !is null && s.visible) {
            for (uint i = 0; i < frame.objs.Length; i++) {
                auto e = frame.objs[i];
                if (!e.ghost && e.scene is s) evals.InsertLast(e);
            }
            if (evals.Length == s.objects.Length && frame.cam !is null && frame.cam.ok) {
                source = "frame";
                @cam = frame.cam;
            }
        }
        if (source.Length == 0) {
            evals = EvaluateScene(s, cam, nowMs, car).objs;
            source = "evaluated";
        }
        bool camOk = cam !is null && cam.ok;

        auto res = Json::Object();
        res["scene"] = s.name;
        res["revision"] = int(s.revision);
        res["frame"] = camOk ? int(cam.frame) : 0;
        res["source"] = source;
        // R77 (spec 05 § Inspect): the scene's layer and whether the layer can draw right now
        // (a skipped world scene reports layerReason; overlay never skips).
        res["layer"] = s.layer;
        bool layerAvail = !SceneSkipped(s);
        res["layerAvailable"] = layerAvail;
        if (!layerAvail) res["layerReason"] = WorldReasonText();
        auto camera = Json::Object();
        camera["available"] = camOk;
        if (camOk) {
            camera["pos"] = JVec3(cam.pos);
            camera["dir"] = JVec3(cam.dir);
            camera["fovDeg"] = cam.fovDeg;
        }
        res["camera"] = camera;

        auto objects = Json::Array();
        array<EvalObj@> framed;
        array<EvalObj@> callouts;
        // R77: a world scene that is being skipped reports layerUnavailable per object.
        string skipState = SceneSkipped(s) ? kStLayerUnavailable : "";
        for (uint i = 0; i < evals.Length; i++) {
            auto e = evals[i];
            if (ids !is null && ids.Find(e.o.id) < 0) continue;
            objects.Add(InspectObject(e, cam, s.visible, skipState));
            if (!e.resolved || !e.o.visible) continue;
            framed.InsertLast(e);
            if (e.o.kind == "callout") callouts.InsertLast(e);
        }
        res["objects"] = objects;

        auto warnings = Json::Array();
        vec3 center;
        float radius;
        if (!BoundingSphere(framed, center, radius)) {
            res["suggestedView"] = Json::Value();
            res["center"] = Json::Value();
            warnings.Add(Json::Value("no visible object has a position to frame"));
        } else {
            res["center"] = JVec3(center);
            if (!camOk) {
                res["suggestedView"] = Json::Value();
                warnings.Add(Json::Value("no camera: suggestedView needs the current field of view"));
            } else {
                float d = SuggestedDistance(radius, cam);
                auto view = Json::Object();
                view["target"] = JXyz(center);
                view["targetDistance"] = d;
                res["suggestedView"] = view;
                // Visual.LookAt keeps its default offset direction when only targetDistance is given.
                vec3 eye = center + kLookAtOffset.Normalized() * d;
                for (uint i = 0; i < callouts.Length; i++) {
                    auto c = cast<CalloutObj>(callouts[i].o);
                    if ((callouts[i].center - eye).Length() > c.maxDistanceM)
                        warnings.Add(Json::Value("callout '" + c.id + "' would be hidden by maxDistanceM at the suggested view"));
                }
            }
        }
        if (!s.visible) warnings.Add(Json::Value("the scene is hidden (visible:false)"));
        res["occlusion"] = "unknown";
        res["warnings"] = warnings;
        return res;
    }

    Json::Value@ InspectTool(const string &in owner, Json::Value@ input) {
        const array<string> keys = {"scene", "ids", "schema"};
        auto v = g_store.Begin(input, keys);
        auto s = g_store.Lookup(v, owner, g_store.SceneName(v, input));
        if (!v.ok()) return g_store.Fail(v);
        array<string>@ ids = null;
        if (input.HasKey("ids")) {
            auto list = input["ids"];
            if (list.GetType() != Json::Type::Array || list.Length == 0)
                return Err("bad_value", "Expected a non-empty array of object ids.", "ids", "Omit ids to inspect every object.");
            @ids = array<string>();
            auto holder = Json::Object();
            for (uint i = 0; i < list.Length; i++) {
                holder["id"] = list[int(i)];
                string id = v.Id(holder, "id", "");
                if (!v.ok()) return Err("bad_value", "Invalid identifier.", "ids[" + i + "]", "Use the object ids from GetScene.");
                if (s.Find(id) is null) return g_store.NoSuchObject(id, "ids[" + i + "]");
                ids.InsertLast(id);
            }
        }
        string camSource;
        auto cam = InspectCamera(camSource);
        auto car = CarPose();
        car.lazy = true;
        return Ok(InspectWith(s, ids, g_snap, cam, car, double(Time::Now)));
    }

    // ---- Project (spec 05 § Project) ----------------------------------------------------------------

    Json::Value@ ProjectWith(const array<vec3> &in points, CamSnap@ cam, const string &in source) {
        bool camOk = cam !is null && cam.ok;
        auto res = Json::Object();
        vec4 vp = camOk ? cam.viewport : vec4();
        if (camOk) {
            auto viewport = Json::Object();
            viewport["x"] = vp.x;
            viewport["y"] = vp.y;
            viewport["w"] = vp.z;
            viewport["h"] = vp.w;
            res["viewport"] = viewport;
        } else {
            res["viewport"] = Json::Value();
        }
        auto camera = Json::Object();
        camera["available"] = camOk;
        camera["source"] = camOk ? source : "none";
        if (camOk) camera["frame"] = int(cam.frame);
        res["camera"] = camera;
        auto list = Json::Array();
        for (uint i = 0; i < points.Length; i++) {
            auto p = Json::Object();
            vec2 px;
            float w;
            bool ok = camOk && ProjectCam(cam, points[i], px, w);
            // Camera convention: w < 0 is in front of the camera.
            bool front = ok && w < 0 && Math::Dot(points[i] - cam.pos, cam.dir) > cam.nearZ;
            p["behind"] = camOk && !front;
            if (front) {
                vec2 uv = vec2((px.x - vp.x) / vp.z, (px.y - vp.y) / vp.w);
                p["screen"] = JVec2(uv);
                p["px"] = JVec2(px);
                p["onScreen"] = uv.x >= 0 && uv.x <= 1 && uv.y >= 0 && uv.y <= 1;
            } else {
                p["screen"] = Json::Value();
                p["px"] = Json::Value();
                p["onScreen"] = false;
            }
            list.Add(p);
        }
        res["points"] = list;
        auto warnings = Json::Array();
        if (!camOk) warnings.Add(Json::Value("no camera: there is nothing to project onto"));
        res["warnings"] = warnings;
        return res;
    }

    Json::Value@ ProjectTool(Json::Value@ input) {
        const array<string> keys = {"points", "schema"};
        auto v = g_store.Begin(input, keys);
        if (v.ok() && !input.HasKey("points")) v.Fail("bad_request", "points", "Missing required field.", "Give 1 to 256 points [[x,y,z], ...].");
        if (!v.ok()) return g_store.Fail(v);
        auto list = input["points"];
        if (list.GetType() != Json::Type::Array || list.Length == 0 || list.Length > kMaxProjectPoints)
            return Err("bad_value", "Expected an array of 1 to " + kMaxProjectPoints + " points.", "points", "Use [[x,y,z], ...].");
        array<vec3> points;
        auto holder = Json::Object();
        for (uint i = 0; i < list.Length; i++) {
            holder["p"] = list[int(i)];
            points.InsertLast(v.Vec3(holder, "p", "", true));
            if (!v.ok()) {
                v.err.path = "points[" + i + "]" + v.err.path.SubStr(1);
                return g_store.Fail(v);
            }
        }
        string source;
        auto cam = InspectCamera(source);
        return Ok(ProjectWith(points, cam, source));
    }
}
