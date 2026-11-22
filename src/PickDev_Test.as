#if DEV
namespace Tests {
    // The DEV debug picker without a game, DLL or UI: PickDev_Test's fakes write real bytes into
    // g_picker's own DevMem block (the DebugTextures fakes' pattern, scoped to the picker), the
    // camera and mouse position are BeforeDraw parameters. The fixture saves every global the
    // picker reads and restores it explicitly (never in a destructor — see DebugTexFixture).
    class FakePickDll : Draw3D::DebugDll {
        bool available = true;
        array<string> ops;       // "2:<tex>", "2:hide", "4", "5", in call order
        uint64 holdTex = 0;
        uint descW = 1920, descH = 1058, descSamples = 1;
        uint samplesReady = 0, samplesCount = 0;
        float sampleValue = 0.f;
        uint requestCalls = 0;
        array<uint> submittedX, submittedY;

        bool Available() { return available; }
        string LastError() { return "fake"; }

        void WriteDesc() {
            uint64 p = Draw3D::g_picker.block + Draw3D::kDbOffDesc;
            Dev::Write(p, uint(Draw3D::kDbDescBytes));
            Dev::Write(p + 4, descW);
            Dev::Write(p + 8, descH);
            Dev::Write(p + 12, 1);   // mips
            Dev::Write(p + 16, 1);   // array
            Dev::Write(p + 20, 19);  // R32G8X24_TYPELESS
            Dev::Write(p + 24, descSamples);
            Dev::Write(p + 48, 21);  // R32_FLOAT_X8X24_TYPELESS
            Dev::Write(p + 52, 0);   // srvResult
        }

        int Op(uint op, uint64 arg, uint64 io, uint bytes) {
            if (op == 2) {
                if (arg == 0) {
                    ops.InsertLast("2:hide");
                    holdTex = 0;
                } else {
                    ops.InsertLast("2:" + arg);
                    holdTex = arg;
                    WriteDesc();
                }
            } else if (op == 4) {
                ops.InsertLast("4");
                requestCalls++;
                uint count = Dev::ReadUInt32(io);
                for (uint i = 0; i < count && i < 8; i++) {
                    submittedX.InsertLast(Dev::ReadUInt32(io + 8 + 8 * i));
                    submittedY.InsertLast(Dev::ReadUInt32(io + 12 + 8 * i));
                }
            } else if (op == 5) {
                ops.InsertLast("5");
                uint64 p = Draw3D::g_picker.block + Draw3D::kDbOffDesc;
                Dev::Write(p, uint(Draw3D::kDbSamplesBytes));
                Dev::Write(p + 4, samplesReady);
                Dev::Write(p + 8, samplesCount);
                Dev::Write(p + 12, uint(0));  // frame
                for (uint i = 0; i < samplesCount && i < 8; i++) {
                    Dev::Write(p + 16 + 20 * i, uint(960));   // x (the centre texel)
                    Dev::Write(p + 20 + 20 * i, uint(529));   // y
                    Dev::Write(p + 24 + 20 * i, uint(0));     // rawLo
                    Dev::Write(p + 28 + 20 * i, uint(0));     // rawHi
                    Dev::Write(p + 32 + 20 * i, sampleValue);
                }
            } else {
                ops.InsertLast("?" + op);
            }
            return Draw3D::kD3Ok;
        }

        void ResetSamples() {
            samplesReady = 0;
            samplesCount = 0;
            submittedX.Resize(0);
            submittedY.Resize(0);
            requestCalls = 0;
        }
    }

    class PickFixture {
        FakePickDll dll;
        FakeDebugEnv env;
        CountingDevMem mem;
        Draw3D::DebugDll@ savedDll;
        Draw3D::DebugEnv@ savedEnv;
        Draw3D::DevMemBackend@ savedMem;
        Draw3D::BuildProfile@ savedProfile;
        uint64 savedToken;
        string savedMode;
        uint savedEpoch;
        Json::Value@ savedStats;
        bool savedDebugTexHolding;
        Json::Value@ savedShowReq;

        // A camera whose viewport equals the fake desc's size, so the band check passes and the
        // texel mapping is the identity: mouse px * desc size / viewport size.
        Draw3D::CamSnap@ cam;
        PickFixture() {
            // The camera first: nothing below may throw after the global swaps (a ctor throw would
            // leave the fakes installed). The try is deliberate: CamSnap construction has been seen
            // to trip a context GC quirk here ("Null pointer access" without it, 2026-11-22); the
            // check below fails the test loudly if the camera really did not come back.
            try {
                @cam = Draw3D::CamFromValues(iso4(mat4::Translate(vec3(10, 5, 0))), 70, 1.8155f,
                                             0.1f, 5000, vec4(0, 0, 1920, 1058));
            } catch {
                // swallow; the null/ok check below fails the test loudly
            }
            if (cam is null || !cam.ok) throw("Test setup: fixture camera must be ok");
            @savedDll = Draw3D::g_picker.dll;
            @savedEnv = Draw3D::g_picker.env;
            @savedMem = Draw3D::g_devMem.backend;
            @savedProfile = Draw3D::g_native.profile;
            savedToken = Draw3D::g_native.token;
            savedMode = Draw3D::g_renderer.mode;
            savedEpoch = Draw3D::g_epoch.epoch;
            @savedStats = Draw3D::g_native.statsJson;
            savedDebugTexHolding = Draw3D::g_debugTex.holding;
            @savedShowReq = Draw3D::g_debugTex.showReq;
            Draw3D::g_picker.ReleaseHold("");  // clears any state a previous test left
            Draw3D::g_picker.lastSceneMs = 0;  // every test starts its scene-write clock fresh
            @Draw3D::g_picker.dll = dll;
            @Draw3D::g_picker.env = env;
            @Draw3D::g_devMem.backend = mem;
            @Draw3D::g_native.profile = Draw3D::g_buildProfiles[0];
            Draw3D::g_native.token = 7;
            Draw3D::g_renderer.mode = "native";
            auto stats = Json::Object();
            stats["overlayW"] = 1920.0;
            stats["overlayH"] = 1058.0;
            stats["deviceLost"] = 0.0;
            @Draw3D::g_native.statsJson = stats;
            // The HyperZ chain at the profile's first scene-depth hop (the walk's viewport field).
            env.Put(Draw3D::g_buildProfiles[0].sceneDepth[0], env.bitmap);
        }

        // Explicit, not the destructor (see DebugTexFixture.Restore).
        void Restore() {
            Draw3D::g_picker.enabled = false;
            Draw3D::g_picker.Tick(1e12);  // releases and drops the debug scene if one was written
            Draw3D::g_picker.ReleaseHold("");
            @Draw3D::g_picker.dll = savedDll;
            @Draw3D::g_picker.env = savedEnv;
            @Draw3D::g_devMem.backend = savedMem;
            @Draw3D::g_native.profile = savedProfile;
            Draw3D::g_native.token = savedToken;
            Draw3D::g_renderer.mode = savedMode;
            Draw3D::g_epoch.epoch = savedEpoch;
            @Draw3D::g_native.statsJson = savedStats;
            Draw3D::g_debugTex.holding = savedDebugTexHolding;
            @Draw3D::g_debugTex.showReq = savedShowReq;
        }

        // One enabled frame at the viewport centre with the depth of `ws`, then the publish tick that
        // resolves it. Returns the hit the picker reports afterwards.
        Draw3D::PickHit@ Frame(float ws, double nowMs) {
            Draw3D::g_picker.enabled = true;
            dll.ResetSamples();
            dll.sampleValue = ws == 0 ? 0.f : Draw3D::ViewZToDepth(ws, 0.1f, 5000.f);
            dll.samplesReady = 0;
            vec2 centre = vec2(960, 529);
            Draw3D::g_picker.BeforeDraw(centre, cam);
            dll.samplesReady = 1;
            dll.samplesCount = 1;
            Draw3D::g_picker.Tick(nowMs);
            return Draw3D::g_picker.hit;
        }

        int DebugPickObjects() {
            int at = Draw3D::g_store.IndexOf(Draw3D::g_picker.SceneOwner(), "DebugPick");
            return at < 0 ? -1 : Draw3D::g_store.scenes[at].objects.Length;
        }
    }

    void PickDev_SkipState(FakePickDll@ dll, const string &in op) {
        bool found = false;
        for (uint i = 0; i < dll.ops.Length; i++) {
            if (dll.ops[i] == op) { found = true; break; }
        }
        if (!found) throw("Expected the op sequence to contain " + op + " (last ops: "
            + (dll.ops.Length > 0 ? dll.ops[dll.ops.Length - 1] : "none") + ")");
    }

    [Test]
    void PickDev_HoldSampleResolveScene(Tests::Context@ ctx) {
        PickFixture@ f = PickFixture();
        string err;
        try {
            auto hit = f.Frame(50.0f, 1000.0);
            if (hit is null || !hit.ok) throw("Expected a hit at ws 50, reason " + (hit is null ? "null" : hit.reason));
            AssertNear(hit.ws, 50.0f, 0.05f, "resolved ws");
            PickDev_SkipState(f.dll, "2:" + f.env.texture);
            PickDev_SkipState(f.dll, "4");
            PickDev_SkipState(f.dll, "5");
            // The sample went to the centre texel of the identity mapping.
            if (f.dll.submittedX.Length != 1 || f.dll.submittedX[0] != 960 || f.dll.submittedY[0] != 529)
                throw("Sample must target the centre texel");
            // The scene exists with the marker plus the trail point the hit seeded.
            int objects = f.DebugPickObjects();
            if (objects != 2) throw("Expected marker + one trail point in DebugPick, got " + objects);
            int at = Draw3D::g_store.IndexOf(Draw3D::g_picker.SceneOwner(), "DebugPick");
            auto marker = Draw3D::g_store.scenes[at].Find("pick-marker");
            if (marker is null) throw("Expected a pick-marker object");
            auto sphere = cast<Draw3D::SphereObj>(marker);
            float lift = (vec3(sphere.center.x, sphere.center.y, sphere.center.z) - hit.world).Length();
            AssertNear(lift, 0.25f, 0.01f, "marker lift");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void PickDev_SkyKeepsLastHit(Tests::Context@ ctx) {
        PickFixture@ f = PickFixture();
        string err;
        try {
            if (f.Frame(50.0f, 1000.0) is null || Draw3D::g_picker.hit is null) throw("Test setup: first frame must hit");
            // dz 0 = no geometry: the hit stays (the marker does not flicker over sky).
            f.Frame(0.0f, 1010.0);
            auto hit = Draw3D::g_picker.hit;
            if (hit is null || !hit.ok) throw("A no_hit frame must keep the last hit");
            AssertNear(hit.ws, 50.0f, 0.05f, "kept ws");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void PickDev_ShowHoldPausesAndResumes(Tests::Context@ ctx) {
        PickFixture@ f = PickFixture();
        string err;
        try {
            Draw3D::g_picker.enabled = true;
            vec2 centre = vec2(960, 529);
            Draw3D::g_picker.BeforeDraw(centre, f.cam);
            PickDev_SkipState(f.dll, "2:" + f.env.texture);
            if (!Draw3D::g_picker.held) throw("Test setup: the picker must hold");
            // A DebugTextures show takes the shared slot: the picker releases and waits.
            f.dll.ops.Resize(0);
            Draw3D::g_debugTex.holding = true;
            Draw3D::g_picker.BeforeDraw(centre, f.cam);
            PickDev_SkipState(f.dll, "2:hide");
            if (Draw3D::g_picker.held) throw("The picker must not hold while a show holds the slot");
            if (Draw3D::g_picker.pausedReason != "show") throw("Expected paused reason show, got " + Draw3D::g_picker.pausedReason);
            // The show ends: the picker re-holds on the next frame.
            f.dll.ops.Resize(0);
            Draw3D::g_debugTex.holding = false;
            Draw3D::g_picker.BeforeDraw(centre, f.cam);
            PickDev_SkipState(f.dll, "2:" + f.env.texture);
            if (!Draw3D::g_picker.held) throw("The picker must resume after the show ends");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void PickDev_AutoOffOnEpochAndToggle(Tests::Context@ ctx) {
        PickFixture@ f = PickFixture();
        string err;
        try {
            if (f.Frame(50.0f, 1000.0) is null) throw("Test setup: first frame must hold");
            if (f.DebugPickObjects() < 0) throw("Test setup: the scene must exist");
            // A map change drops the hold and the scene.
            Draw3D::g_epoch.epoch = f.savedEpoch + 1;
            Draw3D::g_picker.Tick(1100.0);
            if (Draw3D::g_picker.held) throw("A map epoch change must release the hold");
            PickDev_SkipState(f.dll, "2:hide");
            if (f.DebugPickObjects() >= 0) throw("A map epoch change must drop the debug scene");
            // Toggling off does the same, without an epoch change.
            f.Frame(50.0f, 1200.0);
            if (f.DebugPickObjects() < 0) throw("Test setup: the scene must exist again");
            Draw3D::g_picker.enabled = false;
            Draw3D::g_picker.Tick(1300.0);
            if (Draw3D::g_picker.held) throw("Toggling off must release the hold");
            if (f.DebugPickObjects() >= 0) throw("Toggling off must drop the debug scene");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void PickDev_OffViewportSubmitsNothing(Tests::Context@ ctx) {
        PickFixture@ f = PickFixture();
        string err;
        try {
            Draw3D::g_picker.enabled = true;
            Draw3D::g_picker.BeforeDraw(vec2(-50, 300), f.cam);
            Draw3D::g_picker.BeforeDraw(vec2(2000, 300), f.cam);
            if (f.dll.requestCalls != 0) throw("A mouse outside the viewport must not sample");
            if (!Draw3D::g_picker.held) throw("The hold stays up while the mouse is off-viewport");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void PickDev_TrailGrowsFadesAndPrunes(Tests::Context@ ctx) {
        PickFixture@ f = PickFixture();
        string err;
        try {
            // One real frame seeds the hit, its trail point (at t=2200) and the scene. A second,
            // older point is inserted at the front (the live path only ever appends newer points,
            // so a seam is the honest way to age one); 1.2 s of age makes the fade visible (it is
            // linear over 1.5 s).
            if (f.Frame(50.0f, 2200.0) is null || Draw3D::g_picker.hit is null) throw("Test setup: frame must hit");
            auto oldP = Draw3D::PickTrailPoint(Draw3D::g_picker.hit.world + vec3(10, 0, 0), 1000.0);
            Draw3D::g_picker.trail.InsertAt(0, oldP);
            Draw3D::g_picker.Tick(2301.0);  // past the 100 ms scene-write throttle
            if (Draw3D::g_picker.trail.Length != 2) throw("Expected two trail points, got "
                + Draw3D::g_picker.trail.Length);
            int at = Draw3D::g_store.IndexOf(Draw3D::g_picker.SceneOwner(), "DebugPick");
            if (at < 0) throw("Expected the DebugPick scene");
            auto newest = cast<Draw3D::SphereObj>(Draw3D::g_store.scenes[at].Find("pick-trail-1"));
            auto oldest = cast<Draw3D::SphereObj>(Draw3D::g_store.scenes[at].Find("pick-trail-0"));
            if (newest is null || oldest is null) throw("Expected trail spheres in the scene");
            if (!(newest.opacity > oldest.opacity + 0.3f)) throw("The trail must fade toward its tail ("
                + newest.opacity + " vs " + oldest.opacity + ")");
            // The older point ages out first; the hit's own point and the marker stay.
            Draw3D::g_picker.Tick(3200.0);
            if (Draw3D::g_picker.trail.Length != 1) throw("The aged point must prune, got "
                + Draw3D::g_picker.trail.Length);
            if (f.DebugPickObjects() != 2) throw("Expected marker + young point, got " + f.DebugPickObjects());
            // Then the rest of the trail prunes, and with no sample delivered for >2× the sample
            // timeout the marker itself expires (stale-marker rule) — one sentinel speck remains.
            Draw3D::g_picker.Tick(4800.0);
            if (Draw3D::g_picker.trail.Length != 0) throw("Aged trail points must prune");
            int left = f.DebugPickObjects();
            if (left != 1) throw("Expected exactly one object left (marker or sentinel), got " + left);
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void PickDev_StatusToolTogglesPicker(Tests::Context@ ctx) {
        PickFixture@ f = PickFixture();
        string err;
        try {
            Draw3D::g_renderer.mode = "native";
            auto r = Draw3D::StatusTool(Json::Parse("{\"picker\": true}"), "test-owner");
            if (!bool(r["success"])) throw("Status tool call failed: " + Json::Write(r, true));
            if (!Draw3D::g_picker.enabled) throw("Status {picker:true} must enable the picker");
            if (string(r["output"]["picker"]["state"]) != "holding…") throw("Expected the picker state in the output, got "
                + string(r["output"]["picker"]["state"]));
            // And back off.
            r = Draw3D::StatusTool(Json::Parse("{\"picker\": false}"), "test-owner");
            if (!bool(r["success"])) throw("Status tool call failed: " + Json::Write(r, true));
            if (Draw3D::g_picker.enabled) throw("Status {picker:false} must disable the picker");
            if (bool(r["output"]["picker"]["enabled"])) throw("The output must report the new state");
            // A manual off replaces any older auto-off reason (live 2026-11-23: a stale not_native from
            // load showed as "last off" after the user unticked the box).
            if (Draw3D::g_picker.lastOffReason != "user") throw("Expected lastOffReason user after a manual off, got "
                + Draw3D::g_picker.lastOffReason);
            if (r["output"]["picker"]["diag"].GetType() != Json::Type::Object) throw("The output must carry picker.diag");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void PickDev_NoDllStaysSafe(Tests::Context@ ctx) {
        PickFixture@ f = PickFixture();
        string err;
        try {
            f.dll.available = false;
            Draw3D::g_picker.enabled = true;
            Draw3D::g_picker.BeforeDraw(vec2(960, 529), f.cam);
            if (Draw3D::g_picker.held) throw("No DLL must not hold");
            if (Draw3D::g_picker.enabled) throw("A terminal unavailability must disable the toggle");
            if (Draw3D::g_picker.lastOffReason != "no_debug_export")
                throw("Expected the reason recorded, got " + Draw3D::g_picker.lastOffReason);
            // Re-enabling in vector mode disables again: enabled-but-never-held must not churn.
            f.dll.available = true;
            Draw3D::g_renderer.mode = "vector";
            Draw3D::g_picker.enabled = true;
            Draw3D::g_picker.BeforeDraw(vec2(960, 529), f.cam);
            if (Draw3D::g_picker.enabled) throw("not_native must disable the toggle");
            if (Draw3D::g_picker.lastOffReason != "not_native") throw("Expected not_native recorded, got "
                + Draw3D::g_picker.lastOffReason);
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }
}
#endif
