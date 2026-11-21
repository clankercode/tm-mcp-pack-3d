namespace Draw3D {
    void Log(const string &in msg) {
        print(msg);
    }

    bool g_started = false;
    bool g_publishStarted = false; // the coroutine pauses while the plugin is disabled, so it starts once

    // Main and OnEnabled (spec 07 § Plugin lifecycle), idempotently.
    void Start() {
        if (g_started) return;
        g_started = true;
        // The publish coroutine first, so drawing never depends on the bridge.
        if (!g_publishStarted) {
            g_publishStarted = true;
            Meta::StartWithRunContext(Meta::RunContext::UpdateSceneEngine, PublishLoop);
        }
        StartPack();
    }

    // OnDisabled and OnDestroyed: clear all scenes and unregister the pack, once.
    void Stop() {
        if (!g_started) return;
        g_started = false;
        g_store.ClearAll();
        Native::Detach();
        StopPack();
    }
}

void Main() {
    Draw3D::CacheSelfId(); // first, in this plugin's own context (export calls run in the caller's)
    // Before anything else native: release a binding an earlier script generation left behind (spec 07).
    Draw3D::Native::StartupReleaseAll();
    Draw3D::Log("Draw3D " + Meta::ExecutingPlugin().Version + " ready");
#if DEV
    Tests::RunAll();
#endif
    Draw3D::Start();
}

void OnEnabled() {
    Draw3D::Native::StartupReleaseAll();
    Draw3D::Start();
}

// dt is milliseconds. The publish loop also reconciles the epoch at each tick.
void Update(float dt) {
    Draw3D::ReconcileEpoch();
    Draw3D::ReconcileOwnersEverySecond(Time::Now);
    Draw3D::g_store.Tick(Time::Now, Draw3D::MsToSec(dt));
    Draw3D::ReconcilePack(Time::Now);
}

void Render() {
    int64 t0 = Time::MicroStamp;
    Draw3D::Native::RenderTick(); // D3_Bind when the window completed, D3_DrawNow in native mode
    if (Draw3D::RenderMode() == "vector") Draw3D::RenderVector(Draw3D::g_snap);
    Draw3D::RenderCallouts(Draw3D::g_snap);
#if DEV
    Draw3D::DebugTexturesDrawLabel();  // T18 (spec 09): the DEV view's border and label
#endif
    @Draw3D::g_lastDrawnSnap = Draw3D::g_snap;
    Draw3D::g_frameTimes.Render(Time::MicroStamp - t0);
}

void RenderMenu() { Draw3D::RenderStatusMenu(); }

void RenderInterface() { Draw3D::RenderStatusWindow(); }

void OnDisabled() { Draw3D::Stop(); }
void OnDestroyed() { Draw3D::Stop(); }
