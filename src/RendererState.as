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

        // Write outputs: {mode, reason?}.
        Json::Value@ RenderJson() {
            auto r = Json::Object();
            r["mode"] = mode;
            if (reason.Length > 0) r["reason"] = reason;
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
    }

    string RenderMode() { return g_renderer.mode; }

    Json::Value@ RenderState() { return g_renderer.RenderJson(); }
}
