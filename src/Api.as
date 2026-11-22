namespace Draw3D {
    const string kMcpOwner = "mcp";

    funcdef Json::Value@ ApiHandler(const string &in owner, const string &in tool, Json::Value@ input);

    namespace Api {
        // The single entry for MCP tools and exports (spec 06): the same input reaches the same function,
        // and only the owner differs. Never throws.
        Json::Value@ Call(const string &in owner, const string &in tool, Json::Value@ input) {
            return Guarded(owner, tool, input, Dispatch);
        }

        // A null input is {} (spec 06). The request is size-checked and the map epoch reconciled before
        // dispatch; anything thrown becomes code "internal" (spec 04 § Errors), logged with the message.
        Json::Value@ Guarded(const string &in owner, const string &in tool, Json::Value@ input, ApiHandler@ handler,
                             bool log = true) {
            Json::Value@ outerChecked = g_sizeChecked; // restored on the way out, for a nested call
            try {
                if (input is null) @input = Json::Object();
                // The only serialisation for the size check: handlers see the input as already measured.
                uint bytes = RequestBytes(input);
                if (bytes > kMaxRequestBytes) return RequestTooLarge(bytes);
                ReconcileEpoch();
                ReconcileOwners();
                @g_sizeChecked = input;
                auto r = handler(owner, tool, input);
                @g_sizeChecked = outerChecked;
                if (r is null) throw("no result");
                return r;
            } catch {
                @g_sizeChecked = outerChecked;
                return Internal(tool, getExceptionInfo(), log);
            }
        }

        Json::Value@ Internal(const string &in tool, const string &in info, bool log) {
            if (log) {
                // OpenplanetCore exposes only getExceptionInfo() (the message) and PrintActiveContextStack().
                // By the catch the stack has unwound, so the printed stack is the path to Guarded, not the
                // throw site; the message is the only throw-site detail available.
                error("Draw3D: internal error in " + tool + ": " + info);
                PrintActiveContextStack(true);
            }
            auto r = Err("internal", "Internal error in " + tool + ": " + info, "",
                "Retry the call. If it fails again, report it with Openplanet.log.");
            r["retryable"] = true;
            return r;
        }

        Json::Value@ Dispatch(const string &in owner, const string &in tool, Json::Value@ input) {
            if (tool == "Status") return StatusTool(input, owner);  // spec 05: sceneLayers is the caller's
            if (tool == "CreateScene") return g_store.Create(owner, input);
            if (tool == "ApplyScene") return g_store.Apply(owner, input);
            if (tool == "SetLayer") return g_store.SetLayer(owner, input);
            if (tool == "SetPlayback") return g_store.SetPlayback(owner, input);
            if (tool == "GetScene") return g_store.Get(owner, input);
            if (tool == "ListScenes") return g_store.List(owner, input);
            if (tool == "CloseScene") return g_store.Close(owner, input);
            if (tool == "Inspect") return InspectTool(owner, input);
            if (tool == "SamplePath") return SamplePathTool(owner, input);
            if (tool == "Project") return ProjectTool(input);
            if (tool == "Demo") {
                // Demo is MCP-only (spec 06): compositions belong to the consumer.
                if (owner != kMcpOwner) return Err("bad_request", "Demo is an MCP tool with no export.", "",
                    "Build the scene with CreateScene; the typed builders in Exports/Draw3DBuild.as help.");
                return DemoTool(input);
            }
#if DEV
            if (tool == "DebugTextures") {
                // T18 (spec 09 § Gating): a DEV MCP tool and not an export - debugging belongs to the
                // agent; native state must not be reachable from another plugin's context.
                if (owner != kMcpOwner)
                    return Err("bad_request", "DebugTextures is a DEV MCP tool with no export.", "",
                        "Run it over MCP; the pack's exports are the spec 06 surface.");
                return DebugTexturesTool(input);
            }
#endif
            return Err("bad_request", "Unknown tool '" + tool + "'.", "", "Use one of: " + Text::Join(kToolNames, ", ") + ".");
        }
    }

    // ---- Status (spec 05 § Status) ------------------------------------------------------------------

    // Handlers are named <Tool>Tool so the Task 13 exports can own the plain names.
    Json::Value@ StatusTool(Json::Value@ input, const string &in owner = kMcpOwner) {
        const array<string> keys = {"rebind", "picker", "schema"};
        auto v = g_store.Begin(input, keys);
        bool rebind = v.Bool(input, "rebind", false, "");
        if (!v.ok()) return g_store.Fail(v);
        if (rebind) g_renderer.QueueRebind(double(Time::Now));
#if DEV
        // The DEV debug picker's toggle, reachable without the status window (PickDev.as). Agents
        // and demos drive the same state the checkbox does.
        if (v.ok() && input.HasKey("picker")) g_picker.SetEnabled(v.Bool(input, "picker", false, ""));
#endif
        auto res = StatusOutput();
        res["sceneLayers"] = SceneLayersJson(owner);  // spec 05 § Status: the caller's namespace
#if DEV
        auto pk = Json::Object();
        pk["enabled"] = g_picker.enabled;
        pk["state"] = g_picker.StateLabel();
        pk["diag"] = g_picker.DiagJson();
        pk["uiMouse"] = JVec2(UI::GetMousePos());
        pk["uiScale"] = UI::GetScale();
        res["picker"] = pk;
#endif
        return Ok(res);
    }

    string g_statusExe;          // refreshed once per second with the pack reconciliation
    array<string> g_statusEpp;   // EppLines / EppFxDev plugins that are loaded and enabled

    // The parts of Status that are not free to read, refreshed once per second (spec 05: Status {} is a
    // cached snapshot, cheap from any callback).
    void RefreshStatusCache() {
        g_native.RefreshStatus();
        auto app = GetApp();
        g_statusExe = app is null || app.SystemPlatform is null ? "" : app.SystemPlatform.ExeVersion;
        g_statusEpp.Resize(0);
        auto plugins = Meta::AllPlugins();
        for (uint i = 0; i < plugins.Length; i++) {
            auto p = plugins[i];
            if (p is null || !p.Enabled) continue;
            string id = p.ID;
            if (id == "tm-epp-lines" || id == "EppLines" || p.Name == "Epp Lines") g_statusEpp.InsertLast("EppLines");
            else if (id == "tm-epp-fx-dev" || id == "EppFxDev" || p.Name == "Epp FX Dev") g_statusEpp.InsertLast("EppFxDev");
        }
    }

    string CameraContext() {
        auto app = GetApp();
        if (app is null) return "none";
        if (app.CurrentPlayground !is null) return "playground";
        if (app.Editor !is null) return "editor";
        return "menu";
    }

    Json::Value@ StatusOutput() {
        auto o = Json::Object();
        o["renderer"] = g_renderer.StatusJson();
        auto build = Json::Object();
        build["exe"] = g_statusExe;
        build["profile"] = g_native.profile is null ? Json::Value() : Json::Value(g_native.profile.exe);
        if (g_native.profileUnverified) build["profileUnverified"] = true;
        build["openplanet"] = Meta::OpenplanetVersion();
        o["build"] = build;
        o["native"] = CloneJson(g_native.statsJson);   // D3Stats fields (camelCase), cached; {} before the DLL loads
        o["images"] = CloneJson(g_native.imagesJson);  // D3_Images entries, cached once per second
        auto camera = Json::Object();
        camera["available"] = CurrentCamera() !is null;
        camera["context"] = CameraContext();
        o["camera"] = camera;
        auto frame = Json::Object();  // AngelScript costs (µs) and this tick's producer budget skips
        frame["evalUs"] = g_frameTimes.evalUs;
        frame["evalMeanUs"] = g_frameTimes.evalMeanUs;
        frame["publishUs"] = g_frameTimes.publishUs;  // tessellation + encode + D3_SubmitFrame
        frame["publishMeanUs"] = g_frameTimes.publishMeanUs;
        frame["renderUs"] = g_frameTimes.renderUs;    // Render(): D3_DrawNow (or vector) + callouts
        frame["renderMeanUs"] = g_frameTimes.renderMeanUs;
        frame["gameFrame"] = double(Time::FrameCount); // the game's frame counter, for windows in either mode
        frame["budgetSkipped"] = int(g_native.budgetSkipped);
        // The producer cache's last tick (PacketCache.as): fragments reused vs rebuilt, and whether the whole
        // body was reused, so a perf regression reads as "misses every tick" rather than as a bare publishUs.
        auto pc = g_native.writer.cache;
        frame["cacheHits"] = int(pc.hits);
        frame["cacheMisses"] = int(pc.misses);
        frame["reusedBodies"] = int(pc.reusedBodies);
        frame["slicesChanged"] = int(pc.slicesChanged);  // sliceable paths whose reveal/dash/caps moved this tick
        o["frame"] = frame;
        o["mapEpoch"] = int(g_epoch.epoch);
        o["scenes"] = g_store.Counts();
        o["expired"] = int(g_store.expired);
        o["layers"] = LayersJson();
        // sceneLayers is per-call (spec 05: the CALLER's scenes per layer) — StatusTool injects it.
        auto warnings = Json::Array();
        auto sceneWarnings = g_store.StatusWarnings();
        for (uint i = 0; i < sceneWarnings.Length; i++) warnings.Add(Json::Value(sceneWarnings[i]));
        // While any world scene is skipped, warnings says so (spec 05 § Status).
        uint skippedWorlds = 0;
        string skipReason = "";
        for (uint i = 0; i < g_store.scenes.Length; i++) {
            if (!SceneSkipped(g_store.scenes[i])) continue;
            skippedWorlds++;
            if (skipReason.Length == 0) skipReason = WorldReasonText();
        }
        if (skippedWorlds > 0)
            warnings.Add(Json::Value(skippedWorlds + " world scene" + (skippedWorlds == 1 ? "" : "s")
                + " skipped: " + skipReason));
        for (uint i = 0; i < g_statusEpp.Length; i++)
            warnings.Add(Json::Value(g_statusEpp[i] + " is loaded; both draw onto the same frame and their draw order is not guaranteed."));
        if (g_pack.collision.Length > 0)
            warnings.Add(Json::Value("pack id Draw3D is registered by '" + g_pack.collision + "'; Draw3D tools are unavailable over MCP until it is free."));
        string hint = g_native.ReasonHint();
        if (hint.Length > 0) warnings.Add(Json::Value(hint));
#if DEV
        // T18 (spec 09 § Status): the debug view's warning, so a capture with it on is never mistaken
        // for a clean one; the key itself is DEV-only (release builds omit it).
        string dbgWarn = DebugTexturesWarning();
        if (dbgWarn.Length > 0) warnings.Add(Json::Value(dbgWarn));
#endif
        o["warnings"] = warnings;
        auto capture = Json::Object();
        capture["nativeScreenshot"] = false;
        capture["recommended"] = "window grab";
        capture["note"] = kFactCapture + " " + kFactLayer;
        o["capture"] = capture;
#if DEV
        o["debugTextures"] = DebugTexturesStatusJson();  // T18 (spec 09 § Status); omitted in release
#endif
        o["pack"] = g_pack.StatusJson();
        return o;
    }

    // ---- SamplePath (spec 05 § SamplePath) ----------------------------------------------------------

    const uint kMaxSamples = 4096;

    Json::Value@ SamplePathTool(const string &in owner, Json::Value@ input) {
        const array<string> keys = {"scene", "id", "at", "count", "spacingM", "points", "pointsRef", "closed", "smooth", "schema"};
        auto v = g_store.Begin(input, keys);
        if (!v.ok()) return g_store.Fail(v);

        // Exactly one form: {scene, id} or inline {points | pointsRef, closed, smooth}.
        string sceneKey = input.HasKey("scene") ? "scene" : input.HasKey("id") ? "id" : "";
        string inlineKey = input.HasKey("points") ? "points" : input.HasKey("pointsRef") ? "pointsRef"
            : input.HasKey("closed") ? "closed" : input.HasKey("smooth") ? "smooth" : "";
        if (sceneKey.Length > 0 && inlineKey.Length > 0)
            return Err("bad_value", "Use {scene, id} or inline {points | pointsRef, closed, smooth}, not both.", inlineKey,
                "Remove " + inlineKey + " to sample the scene's path, or remove scene and id to sample inline points.");
        if (sceneKey.Length == 0 && inlineKey.Length == 0)
            return Err("bad_request", "Missing the path to sample.", "points",
                "Give {scene, id} for a path in a scene, or inline points [[x,y,z], ...].");
        const array<string> selectors = {"at", "count", "spacingM"};
        string selector = "";
        for (uint i = 0; i < selectors.Length; i++) {
            if (!input.HasKey(selectors[i])) continue;
            if (selector.Length > 0)
                return Err("bad_value", "Use exactly one of at, count or spacingM.", selectors[i], "Remove " + selectors[i] + " or " + selector + ".");
            selector = selectors[i];
        }
        if (selector.Length == 0)
            return Err("bad_request", "Missing the sampling.", "at", "Give at: [0, 0.5, 1], count: 10, or spacingM: 5.");

        PathGeom@ g;
        if (sceneKey.Length > 0) {
            auto s = g_store.Lookup(v, owner, g_store.SceneName(v, input));
            string id = v.Id(input, "id", "");
            if (!v.ok()) return g_store.Fail(v);
            auto o = s.Find(id);
            if (o is null) return g_store.NoSuchObject(id, "id");
            auto p = cast<PathObj>(o);
            if (p is null) return Err("bad_reference", "'" + id + "' is a " + o.kind + ", not a path.", "id", "Name a path object.");
            @g = p.geom;
        } else {
            if (!input.HasKey("points") && !input.HasKey("pointsRef"))
                return Err("bad_request", "Missing required field.", "points", "Give 2 to 2048 points [[x,y,z], ...], or pointsRef {file, at}.");
            auto sparse = Json::Object();
            sparse["id"] = "inline";
            sparse["kind"] = "path";
            const array<string> pathKeys = {"points", "pointsRef", "closed", "smooth"};
            for (uint i = 0; i < pathKeys.Length; i++) {
                if (input.HasKey(pathKeys[i])) sparse[pathKeys[i]] = input[pathKeys[i]];
            }
            auto p = cast<PathObj>(NormalizeObject(sparse, v, ""));
            if (p is null) return g_store.Fail(v);
            @g = p.geom;
        }

        array<double> s;
        array<double> t;
        double length = g.length;
        if (selector == "at") {
            auto at = input["at"];
            if (at.GetType() != Json::Type::Array || at.Length == 0 || at.Length > kMaxSamples)
                return Err("bad_value", "Expected an array of 1 to " + kMaxSamples + " fractions.", "at", "Use for example [0, 0.25, 0.5, 1].");
            for (uint i = 0; i < at.Length; i++) {
                auto f = at[int(i)];
                double x = f.GetType() == Json::Type::Number ? double(f) : -1.0;
                if (!(x >= 0 && x <= 1))
                    return Err("bad_value", "Expected a fraction from 0 to 1.", "at[" + i + "]", "Fractions are of the path's arc length.");
                t.InsertLast(x);
                s.InsertLast(x * length);
            }
        } else if (selector == "count") {
            float n = v.Num(input, "count", 1, 1, float(kMaxSamples), "");
            if (v.ok() && n != Math::Floor(n)) v.Fail("bad_value", "count", "Expected a whole number.", "Use 1 to " + kMaxSamples + ".");
            if (!v.ok()) return g_store.Fail(v);
            uint count = uint(n);
            for (uint i = 0; i < count; i++) {
                double x = count == 1 ? 0.0 : double(i) / double(count - 1);
                t.InsertLast(x);
                s.InsertLast(x * length);
            }
        } else {
            float spacing = v.Num(input, "spacingM", 1, 0, 100000, "");
            if (v.ok() && !(spacing > 0)) v.Fail("bad_value", "spacingM", "Expected a positive spacing.", "Use for example 5.");
            if (!v.ok()) return g_store.Fail(v);
            string errCode;
            s = SpacedS(g, double(spacing), kMaxSamples, errCode);
            if (errCode.Length > 0)
                return Err("bad_value", "The spacing gives more than " + kMaxSamples + " samples on a " + length + " m path.", "spacingM",
                    "Use a spacing of at least " + (length / double(kMaxSamples - 1)) + " m.");
            for (uint i = 0; i < s.Length; i++) t.InsertLast(length > 0 ? s[i] / length : 0.0);
        }

        auto samples = Json::Array();
        for (uint i = 0; i < s.Length; i++) {
            vec3 pos, tangent;
            Sample(g, s[i], pos, tangent);
            auto e = Json::Object();
            e["t"] = t[i];
            e["s"] = s[i];
            e["pos"] = JVec3(pos);
            e["tangent"] = JVec3(tangent);
            samples.Add(e);
        }
        auto res = Json::Object();
        res["lengthM"] = length;
        res["closed"] = g.closed;
        res["samples"] = samples;
        return Ok(res);
    }
}
