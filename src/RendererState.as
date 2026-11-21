namespace Draw3D {
    // Renderer mode and reason (spec 02 § table and reasons), and the Status {rebind:true} request (spec 05
    // § Status). Tick is pure: it takes the setting, camera and native inputs, so tests drive it directly.
    // The publish loop feeds g_renderer once per tick. Mode is vector or native (Task 9 ruling); a missing
    // camera shows as Status camera.available false, and Demo reports it as renderer_unavailable.

    const double kRebindWaitNoteMs = 10000; // a queued request says it is waiting after 10 s without a camera tick

    class RendererState {
        string mode = "vector";
        string reason = "not_started";
        Json::Value@ request;   // the latest request: {kind, state, queuedAtMs, reason?, finishedAtMs?, waiting?}

        // One publish tick. camera: a camera exists. nativeReason: "" when the native renderer is bound and
        // drawing, else why it is not. A queued request the native renderer has taken is "running" and is
        // finished by Native.as after its bind; one it could not take is finished here with the reason.
        void Tick(RendererChoice setting, bool camera, const string &in nativeReason, double nowMs) {
            if (setting == RendererChoice::Vector) {
                mode = "vector";
                reason = "disabled_by_setting";
            } else if (nativeReason.Length == 0) {
                mode = "native";
                reason = "";
            } else {
                // An unavailable native renderer stays vector even when the setting asks for native.
                mode = "vector";
                reason = nativeReason;
            }
            if (request is null || string(request["state"]) != "queued") return;
            // Binding needs a publish tick with a camera (spec 02 § Binding). Without one the request stays
            // queued, and after 10 s it says so.
            if (!camera) {
                if (nowMs - double(request["queuedAtMs"]) >= kRebindWaitNoteMs && !request.HasKey("waiting"))
                    request["waiting"] = "no publish tick with a camera for 10 s; the request stays queued";
                return;
            }
            Finish(setting == RendererChoice::Vector ? "disabled_by_setting" : nativeReason, nowMs);
        }

        // A request still to be taken or finished (Status keeps the finished one for the caller to read).
        bool Pending() {
            if (request is null) return false;
            string state = string(request["state"]);
            return state == "queued" || state == "running";
        }

        // Queues one rebind, coalescing with a request that is still queued or running.
        Json::Value@ QueueRebind(double nowMs) {
            if (request !is null) {
                string state = string(request["state"]);
                if (state == "queued" || state == "running") return request;
            }
            @request = Json::Object();
            request["kind"] = "rebind";
            request["state"] = "queued";
            request["queuedAtMs"] = nowMs;
            return request;
        }

        // Ends the request: done, or failed with the reason.
        void Finish(const string &in failure, double nowMs) {
            request["state"] = failure.Length == 0 ? "done" : "failed";
            if (failure.Length > 0) request["reason"] = failure;
            if (request.HasKey("waiting")) request.Remove("waiting");
            request["finishedAtMs"] = nowMs;
        }

        // Write outputs: {mode, reason?, world} (spec 05: the six write tools carry the layer state).
        Json::Value@ RenderJson() {
            auto r = Json::Object();
            r["mode"] = mode;
            if (reason.Length > 0) r["reason"] = reason;
            r["world"] = WorldJson();
            return r;
        }

        // Status: {mode, reason?, request?}, detached from the live request.
        Json::Value@ StatusJson() {
            auto r = RenderJson();
            if (request !is null) r["request"] = CloneJson(request);
            return r;
        }
    }

    RendererState g_renderer;

    // The native renderer's state for Tick: "" when bound and drawing, else why not (Native.as).
    string NativeReason() { return g_native.reason; }

    // Feeds g_renderer from the live setting and camera, once per publish tick.
    void TickRenderer() {
        g_renderer.Tick(Renderer, CurrentCamera() !is null, NativeReason(), double(Time::Now));
        RefreshWorldReason();
    }

    string RenderMode() { return g_renderer.mode; }

    Json::Value@ RenderState() { return g_renderer.RenderJson(); }

    // ---- The world layer's draw state (R77, spec 02 § World layer, spec 05 § Status) ------------------

    // Pure: the world-layer reason (spec 02 § World layer Reasons). "" when world marks can draw now.
    // nativeReason: the renderer's own reason (the vector renderer chosen = the world layer's
    // not_native; the world layer's own setting turns it off with disabled_by_setting). depthState is
    // the DLL's D3SceneDepthState; with the renderer native and no valid view the specific depth-side
    // reason is reported (not_found / bad_texture:<detail> / out_of_band:<w>x<h> / unsupported_build),
    // never collapsed to not_native. worldGate: FirstFailedWorldGate's result — a release build whose
    // world gate table fails skips world scenes with gate_failed:<gate> while overlay keeps drawing.
    string WorldLayerReason(const string &in nativeReason, int depthState, const string &in depthDetail,
                            const string &in worldGate) {
        if (WorldLayer == WorldChoice::Off) return "disabled_by_setting";
        if (worldGate.Length > 0) return "gate_failed:" + worldGate;
        if (nativeReason.StartsWith("unsupported_build")) return nativeReason;
        if (nativeReason.StartsWith("gate_failed:")) return nativeReason;  // the NATIVE table's gate
        if (nativeReason == "device_lost") return "device_lost";
        if (nativeReason.Length == 0) {
            if (depthState == 1) return "";  // D3_SCENE_DEPTH_VALID
            if (depthDetail.StartsWith("unsupported_build")) return "unsupported_build";
            if (depthDetail.StartsWith("not_found")) return "not_found";
            if (depthState == 2) return "bad_texture:" + depthDetail;  // D3_SCENE_DEPTH_REJECTED
            if (depthState == 3) return "out_of_band:" + depthDetail;  // D3_SCENE_DEPTH_OUT_OF_BAND
            return "not_found";
        }
        return "not_native";
    }

    // The scene depth in use (from the cached D3Stats), zeroed before the DLL loads.
    Json::Value@ DepthJson() {
        auto d = Json::Object();
        d["w"] = g_native.SceneDepthW();
        d["h"] = g_native.SceneDepthH();
        d["format"] = g_native.SceneDepthFormat();
        d["samples"] = g_native.SceneDepthSamples();
        return d;
    }

    // {available, reason?, overUi: true, depth} — overUi states the v1 limitation that world marks are
    // hidden behind the game's world but still drawn over the game's UI.
    Json::Value@ WorldJson() {
        auto w = Json::Object();
        w["overUi"] = true;
        w["depth"] = DepthJson();
        string reason = WorldReasonText();
        if (reason.Length > 0) {
            w["available"] = false;
            w["reason"] = reason;
        } else {
            w["available"] = true;
        }
        return w;
    }

    string worldGateOverride = "";  // DEV test seam: a fake FirstFailedWorldGate result ("" = the real table)

    // The world gate table's input (I1): the build flag, the same one native's Gate() feeds
    // FirstFailedGate — not Meta::IsDeveloperMode(), which is true in every state where the world layer
    // could draw (native needs developer mode), so the compiled table could never take effect.
    string WorldGateText() {
        return worldGateOverride.Length > 0 ? worldGateOverride : FirstFailedWorldGate(IsDevBuild());
    }

    string WorldReasonText() {
        string gate = WorldGateText();
        // Not drawing natively (vector renderer or before the bind): the world layer is not_native —
        // except when the renderer's own reason is one of the families that pass through (M1:
        // unsupported_build:<exe>, the native table's gate_failed:G<n>, device_lost), so a release
        // build sees the real reason instead of a collapsed not_native. The depth-chain reasons only
        // apply while the native path is the one drawing.
        string nativeReason = NativeReason();
        if (g_renderer.mode != "native" && !(nativeReason.StartsWith("unsupported_build")
            || nativeReason.StartsWith("gate_failed:") || nativeReason == "device_lost")) {
            nativeReason = "not_native";
        }
        return WorldLayerReason(nativeReason, int(g_native.SceneDepthState()), g_native.DepthDetail(), gate);
    }

    // M4: the world reason is computed once per publish tick and cached; the per-object hot paths
    // (vector admission, up to 512 objects, and callout admission, both modes) read the cache instead
    // of rebuilding the gate walk and its strings per object. "not_native" before the first tick,
    // which is what a fresh compute says then (mode starts vector). Status, the write outputs, Inspect
    // and UpdateSceneDepth keep the fresh WorldReasonText (each reads it once per call).
    string g_worldReasonCache = "not_native";

    void RefreshWorldReason() { g_worldReasonCache = WorldReasonText(); }

    bool WorldDraws() { return g_worldReasonCache.Length == 0; }

    // A world scene is skipped (never x-ray) whenever the world layer cannot draw; overlay never is.
    bool SceneSkipped(Scene@ s) {
        return s !is null && s.layer == "world" && !WorldDraws();
    }

    // Status: {overlay: {available: true}, world: <WorldJson>}.
    Json::Value@ LayersJson() {
        auto o = Json::Object();
        auto overlay = Json::Object();
        overlay["available"] = true;
        o["overlay"] = overlay;
        o["world"] = WorldJson();
        return o;
    }

    // The caller's scenes per layer, for Status sceneLayers.
    Json::Value@ SceneLayersJson(const string &in owner) {
        auto o = Json::Object();
        for (uint i = 0; i < g_store.scenes.Length; i++) {
            if (g_store.scenes[i].owner != owner) continue;
            string layer = g_store.scenes[i].layer;
            o[layer] = (o.HasKey(layer) ? int(o[layer]) : 0) + 1;
        }
        return o;
    }
}
