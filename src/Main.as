namespace Draw3D {
    void Log(const string &in msg) {
        print(msg);
    }
}

void Main() {
    Draw3D::Log("Draw3D " + Meta::ExecutingPlugin().Version + " ready (renderer: vector)");
#if DEV
    Tests::RunAll();
#endif
    Meta::StartWithRunContext(Meta::RunContext::UpdateSceneEngine, Draw3D::PublishLoop);
}

// dt is milliseconds. Task 7's publish loop also reconciles the epoch at each tick.
void Update(float dt) {
    Draw3D::ReconcileEpoch();
    Draw3D::g_store.Tick(Time::Now, Draw3D::MsToSec(dt));
}

void Render() {
    if (Draw3D::RenderMode() == "vector") Draw3D::RenderVector(Draw3D::g_snap);
    Draw3D::RenderCallouts(Draw3D::g_snap);
    @Draw3D::g_lastDrawnSnap = Draw3D::g_snap;
}

void OnDisabled() { /* No resources to release yet. */ }
void OnDestroyed() { /* No resources to release yet. */ }
