#if DEV
namespace Tests {
    void ExpectRenderer(Draw3D::RendererState@ r, const string &in mode, const string &in reason, const string &in what) {
        if (r.mode != mode || r.reason != reason)
            throw(what + ": expected " + mode + "/" + reason + ", got " + r.mode + "/" + r.reason);
    }

    string RequestState(Draw3D::RendererState@ r) {
        return r.request is null ? "none" : string(r.request["state"]);
    }

    [Test]
    void Renderer_ReasonsFollowSetting(Tests::Context@ ctx) {
        auto r = Draw3D::RendererState();
        ExpectRenderer(r, "vector", "not_started", "before the first tick");
        r.Tick(Draw3D::RendererChoice::Auto, true, "dll_missing", 0);
        ExpectRenderer(r, "vector", "dll_missing", "auto without a DLL");
        r.Tick(Draw3D::RendererChoice::Native, true, "dll_missing", 0);
        ExpectRenderer(r, "vector", "dll_missing", "native requested without a DLL");
        r.Tick(Draw3D::RendererChoice::Vector, true, "dll_missing", 0);
        ExpectRenderer(r, "vector", "disabled_by_setting", "vector setting");
        r.Tick(Draw3D::RendererChoice::Vector, true, "", 0);
        ExpectRenderer(r, "vector", "disabled_by_setting", "vector setting with native available");
        r.Tick(Draw3D::RendererChoice::Auto, true, "", 0);
        ExpectRenderer(r, "native", "", "auto with native available");
        if (r.RenderJson().HasKey("reason")) throw("A native render output must omit reason: " + Json::Write(r.RenderJson()));
        r.Tick(Draw3D::RendererChoice::Auto, false, "bad_format:R10G10B10A2", 0);
        ExpectRenderer(r, "vector", "bad_format:R10G10B10A2", "a native reason passes through");
        auto j = r.RenderJson();
        if (string(j["mode"]) != "vector" || string(j["reason"]) != "bad_format:R10G10B10A2") throw("render json: " + Json::Write(j));
    }

    [Test]
    void Renderer_RebindQueuesAndCoalesces(Tests::Context@ ctx) {
        auto r = Draw3D::RendererState();
        auto a = r.QueueRebind(100);
        auto b = r.QueueRebind(250);
        if (a !is b) throw("A second rebind while one is queued must coalesce");
        if (string(a["kind"]) != "rebind" || RequestState(r) != "queued" || double(a["queuedAtMs"]) != 100)
            throw("queued request: " + Json::Write(a));
        // Without a camera tick it stays queued, and says so after 10 s.
        r.Tick(Draw3D::RendererChoice::Auto, false, "dll_missing", 5000);
        if (RequestState(r) != "queued" || r.request.HasKey("waiting")) throw("5 s without a camera: " + Json::Write(r.request));
        r.Tick(Draw3D::RendererChoice::Auto, false, "dll_missing", 10100);
        if (RequestState(r) != "queued" || !r.request.HasKey("waiting")) throw("10 s without a camera: " + Json::Write(r.request));
        // The first camera tick processes it; with no native renderer it fails with that reason.
        r.Tick(Draw3D::RendererChoice::Auto, true, "dll_missing", 10200);
        if (RequestState(r) != "failed" || string(r.request["reason"]) != "dll_missing" || r.request.HasKey("waiting")
            || double(r.request["finishedAtMs"]) != 10200)
            throw("processed request: " + Json::Write(r.request));
        // A finished request does not coalesce with a new one.
        auto c = r.QueueRebind(10300);
        if (c is a || RequestState(r) != "queued") throw("Expected a new queued request after a finished one");
        r.Tick(Draw3D::RendererChoice::Auto, true, "", 10400);
        if (RequestState(r) != "done" || r.request.HasKey("reason")) throw("native available: " + Json::Write(r.request));
        r.QueueRebind(10500);
        r.Tick(Draw3D::RendererChoice::Vector, true, "", 10600);
        if (RequestState(r) != "failed" || string(r.request["reason"]) != "disabled_by_setting")
            throw("vector setting: " + Json::Write(r.request));
    }

    [Test]
    void Renderer_StatusJsonIsDetached(Tests::Context@ ctx) {
        auto r = Draw3D::RendererState();
        r.QueueRebind(1);
        auto s = r.StatusJson();
        s["request"]["state"] = "done";
        if (RequestState(r) != "queued") throw("Status output must not alias the live request");
        if (string(Draw3D::RenderState()["mode"]) != Draw3D::g_renderer.mode) throw("RenderState must report g_renderer");
        if (Draw3D::RenderMode() != Draw3D::g_renderer.mode) throw("RenderMode must report g_renderer");
    }

    // M1 (final review): through WorldReasonText itself, not the hand-fed WorldLayerReason. A vector
    // renderer whose own reason is one of the passthrough families (unsupported_build:<exe>, the native
    // table's gate_failed:G<n>, device_lost) reports it; every other vector reason collapses to
    // not_native, exactly as before.
    [Test]
    void World_ReasonPassthroughThroughWorldReasonText(Tests::Context@ ctx) {
        string savedMode = Draw3D::g_renderer.mode;
        string savedReason = Draw3D::g_native.reason;
        Draw3D::WorldChoice savedLayer = Draw3D::WorldLayer;
        string err = "";
        try {
            Draw3D::WorldLayer = Draw3D::WorldChoice::Auto;
            Draw3D::g_renderer.mode = "vector";
            Draw3D::g_native.reason = "unsupported_build:2099-01-01_00_00";
            string got = Draw3D::WorldReasonText();
            if (got != "unsupported_build:2099-01-01_00_00") throw("unsupported_build must pass through, got " + got);
            Draw3D::g_native.reason = "gate_failed:G0";
            got = Draw3D::WorldReasonText();
            if (got != "gate_failed:G0") throw("the native gate reason must pass through, got " + got);
            Draw3D::g_native.reason = "device_lost";
            got = Draw3D::WorldReasonText();
            if (got != "device_lost") throw("device_lost must pass through, got " + got);
            Draw3D::g_native.reason = "binding";
            got = Draw3D::WorldReasonText();
            if (got != "not_native") throw("a vector reason collapses to not_native, got " + got);
            Draw3D::g_native.reason = "";
            got = Draw3D::WorldReasonText();
            if (got != "not_native") throw("vector with no reason of its own is not_native, got " + got);
        } catch {
            err = getExceptionInfo();
        }
        Draw3D::g_renderer.mode = savedMode;
        Draw3D::g_native.reason = savedReason;
        Draw3D::WorldLayer = savedLayer;
        if (err.Length > 0) throw(err);
    }
}
#endif
