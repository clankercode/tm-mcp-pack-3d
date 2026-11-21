#if DEV
namespace Tests {
    // A NativeEnv that never touches the game: a fixed exe string, a loading flag, a fixed tuple, and a count
    // of Sample calls (the private reads).
    class FakeNativeEnv : Draw3D::NativeEnv {
        string exe = "2026-02-02_17_51";
        bool loading = false;
        uint64 dev = 0x1000, ctx = 0x2000, sc = 0x3000;
        uint samples = 0;
        uint depthSamples = 0;
        uint64 depth = 0x4000;

        string Exe() { return exe; }
        bool Loading() { return loading; }
        bool Sample(Draw3D::BuildProfile@ p, uint64 &out d, uint64 &out c, uint64 &out s, string &out err) {
            samples++;
            d = dev; c = ctx; s = sc; err = "";
            return true;
        }
        bool SampleDepth(Draw3D::BuildProfile@ p, uint64 &out tex, string &out err) {
            depthSamples++;
            tex = depth; err = "";
            return true;
        }
    }

    bool StableAfter(Draw3D::StabilityWindow@ w, uint ticks, bool loading, uint64 d, uint64 c, uint64 s) {
        bool r = false;
        for (uint i = 0; i < ticks; i++) r = w.Feed(loading, d, c, s);
        return r;
    }

    [Test]
    void Stability_30Ticks(Tests::Context@ ctx) {
        Draw3D::StabilityWindow w;
        if (StableAfter(w, 29, false, 0x10, 0x20, 0x30)) throw("Stable after 29 samples; the window is 30");
        if (!w.Feed(false, 0x10, 0x20, 0x30)) throw("Expected stable on the 30th equal sample");
        if (!w.Feed(false, 0x10, 0x20, 0x30)) throw("Expected to stay stable on a 31st equal sample");
        // A zero pointer is never stable.
        Draw3D::StabilityWindow z;
        if (StableAfter(z, 40, false, 0x10, 0, 0x30)) throw("A zero pointer must never complete the window");
    }

    [Test]
    void Stability_WaitDialogResets(Tests::Context@ ctx) {
        // Step 0: LoadProgress Disabled but the editor's WaitMessage dialog up counts as loading.
        if (!Draw3D::IsLoadingLikeState(true, false, true)) throw("WaitMessage must count as loading");
        if (!Draw3D::IsLoadingLikeState(true, true, false)) throw("A load progress screen must count as loading");
        if (!Draw3D::IsLoadingLikeState(false, false, false)) throw("A missing app must count as loading");
        if (Draw3D::IsLoadingLikeState(true, false, false)) throw("Neither: not loading");
        // A stable tuple with the wait dialog up never binds; one loading tick clears the window.
        Draw3D::StabilityWindow w;
        bool waiting = Draw3D::IsLoadingLikeState(true, false, true);
        if (StableAfter(w, 60, waiting, 0x10, 0x20, 0x30)) throw("No bind while WaitMessage is up");
        StableAfter(w, 29, false, 0x10, 0x20, 0x30);
        w.Feed(waiting, 0x10, 0x20, 0x30);
        if (StableAfter(w, 29, false, 0x10, 0x20, 0x30)) throw("A loading tick must restart the window");
        if (!w.Feed(false, 0x10, 0x20, 0x30)) throw("Expected stable 30 samples after the loading tick");

        // Through the renderer: a fake env that is loading never makes a bind due.
        auto env = FakeNativeEnv();
        env.loading = true;
        auto n = Draw3D::NativeRenderer(env);
        @n.lib = Draw3D::Draw3DLib(); // stands in for a loaded DLL; no export is called before a bind
        n.libTried = true;
        n.libReason = "";
        auto rs = Draw3D::RendererState();
        auto snap = NativeTestSnap(false);
        for (uint i = 0; i < 60; i++) n.Tick(Draw3D::RendererChoice::Auto, true, true, false, snap, rs, 0);
        if (n.bindDue || n.reason != "binding") throw("Loading: expected no bind due and reason binding, got " + n.reason);
    }

    [Test]
    void Stability_ChangeResets(Tests::Context@ ctx) {
        Draw3D::StabilityWindow w;
        StableAfter(w, 29, false, 0x10, 0x20, 0x30);
        if (w.Feed(false, 0x10, 0x20, 0x38)) throw("A swapchain change must restart the window");
        if (StableAfter(w, 28, false, 0x10, 0x20, 0x38)) throw("Stable too early after a change");
        if (!w.Feed(false, 0x10, 0x20, 0x38)) throw("Expected stable 30 samples after the change");
        if (w.Feed(false, 0x18, 0x20, 0x38)) throw("A device change must restart the window");
        if (w.Feed(false, 0x18, 0x28, 0x38)) throw("A context change must restart the window");
        if (!w.Same(0x18, 0x28, 0x38) || w.Same(0x18, 0x20, 0x38)) throw("Same() must compare the current tuple");
    }

    // A snapshot with (content) or without visible objects; its camera is not needed for gating.
    Draw3D::FrameSnapshot@ NativeTestSnap(bool empty) {
        auto s = Draw3D::FrameSnapshot();
        s.empty = empty;
        return s;
    }

    [Test]
    void UnknownBuild_NoRead(Tests::Context@ ctx) {
        auto env = FakeNativeEnv();
        env.exe = "2099-01-01_00_00";
        auto n = Draw3D::NativeRenderer(env);
        auto rs = Draw3D::RendererState();
        auto snap = NativeTestSnap(false);
        rs.QueueRebind(0);
        for (uint i = 0; i < 40; i++) n.Tick(Draw3D::RendererChoice::Native, true, true, false, snap, rs, 0);
        if (env.samples != 0) throw("An unknown build made " + env.samples + " private reads");
        if (n.reason != "unsupported_build:2099-01-01_00_00") throw("Unexpected reason " + n.reason);
        if (n.libTried) throw("An unknown build must not load the DLL from the tick");
        n.Release();
        // The renderer state fails the queued request with that reason.
        rs.Tick(Draw3D::RendererChoice::Native, true, n.reason, 1);
        if (string(rs.request["state"]) != "failed" || string(rs.request["reason"]) != n.reason)
            throw("Expected the rebind to fail with the unsupported build: " + Json::Write(rs.request));

        // The trust setting tries the newest profile on an unknown build, and Status says it is unverified.
        bool unverified;
        auto p = Draw3D::FindProfile("2099-01-01_00_00", true, unverified);
        if (p is null || !unverified || p.exe != "2026-02-02_17_51") throw("Trust: expected the newest profile, unverified");
        @p = Draw3D::FindProfile("2026-02-02_17_51", false, unverified);
        if (p is null || unverified || p.viewportOff != 0x6E0 || p.deviceOff != 0xF0 || p.ctxOff != 0xF8 || p.swapOff != 0x110)
            throw("The first profile must be 2026-02-02_17_51 with 0x6E0 -> 0xF0/0xF8/0x110");
    }

    [Test]
    void Native_GatesInOrder(Tests::Context@ ctx) {
        auto env = FakeNativeEnv();
        auto n = Draw3D::NativeRenderer(env);
        string r = n.Gate(Draw3D::RendererChoice::Vector, true, true, false);
        if (r != "disabled_by_setting") throw("vector setting: " + r);
        r = n.Gate(Draw3D::RendererChoice::Auto, false, true, false);
        if (r != "signature_mode") throw("signature mode: " + r);
        if (n.libTried) throw("No DLL load before the gates pass");
        // Release: the first of G0–G3 missing from the table, in order; the compiled table has all four.
        const array<string> noG0 = {"G1", "G2", "G3", "G4"}, noG2 = {"G0", "G1", "G3"};
        if (Draw3D::FirstFailedGate(false, noG0) != "G0") throw("release without G0 evidence");
        if (Draw3D::FirstFailedGate(false, noG2) != "G2") throw("release without G2 evidence");
        if (Draw3D::FirstFailedGate(false) != "") throw("release with G0–G3 compiled in is eligible");
        if (env.samples != 0) throw("Gating made private reads");
        if (Draw3D::FirstFailedGate(true) != "") throw("DEV builds are eligible so the gates can run");
    }

    [Test]
    void Native_FormatTableAndDllName(Tests::Context@ ctx) {
        const array<uint> ok = {0, 10, 24, 28, 29, 87, 91};
        for (uint i = 0; i < ok.Length; i++) {
            if (!Draw3D::CompositeFormatOk(ok[i])) throw("Format " + ok[i] + " is in the composite table");
        }
        const array<uint> bad = {2, 11, 25, 26, 88, 90, 13};
        for (uint i = 0; i < bad.Length; i++) {
            if (Draw3D::CompositeFormatOk(bad[i])) throw("Format " + bad[i] + " is not in the composite table");
        }
        if (!Draw3D::ValidDllName("draw3d_0100_e2ffd49f.dll")) throw("A content-addressed name must be valid");
        const array<string> names = {"draw3d_0100_e2ffd49.dll", "draw3d_0100_E2FFD49F.dll", "draw3d_01000_e2ffd49f.dll",
            "draw3d-0100_e2ffd49f.dll", "draw3d_0100_e2ffd49f.dll.bak", "../draw3d_0100_e2ffd49f.dll", "draw3d_0100xe2ffd49f.dll"};
        for (uint i = 0; i < names.Length; i++) {
            if (Draw3D::ValidDllName(names[i])) throw("Expected an invalid DLL name: " + names[i]);
        }
    }

    // R36 / batch item 6: a bound renderer whose backbuffer format leaves the composite table switches to vector
    // with bad_format:<fmt> on the next status poll, and does not rebind on the same pointers.
    [Test]
    void Native_BadFormatSwitchesToVector(Tests::Context@ ctx) {
        auto env = FakeNativeEnv();
        auto n = Draw3D::NativeRenderer(env);
        @n.lib = Draw3D::Draw3DLib();
        n.libTried = true;
        n.libReason = "";
        auto rs = Draw3D::RendererState();
        auto snap = NativeTestSnap(true); // nothing visible: no packet to publish
        // As if bound, with stats already read (the DLL is not loaded here, so ReadStats is a no-op).
        n.bound = true;
        n.boundDev = env.dev; n.boundCtx = env.ctx; n.boundSc = env.sc;
        n.statsJson["state"] = 1;
        n.statsJson["backbufferFormat"] = 2; // R32G32B32A32_FLOAT: not in the table
        @n.lib = null; // Detach must not call into a missing DLL
        n.Tick(Draw3D::RendererChoice::Auto, true, true, false, snap, rs, 0);
        if (n.bound || n.reason != "bad_format:2") throw("Expected vector with bad_format:2, got " + n.reason);
        rs.Tick(Draw3D::RendererChoice::Auto, true, n.reason, 0);
        if (rs.mode != "vector" || rs.reason != "bad_format:2") throw("RendererState: " + rs.mode + "/" + rs.reason);
        // Same pointers, content visible: no new window.
        @n.lib = Draw3D::Draw3DLib();
        auto content = NativeTestSnap(false);
        for (uint i = 0; i < 40; i++) n.Tick(Draw3D::RendererChoice::Auto, true, true, false, content, rs, 0);
        if (n.bindDue || n.reason != "bad_format:2") throw("A bad format must not rebind on the same pointers: " + n.reason);
        // New pointers: the window runs again.
        env.sc = 0x3800;
        for (uint i = 0; i < 30; i++) n.Tick(Draw3D::RendererChoice::Auto, true, true, false, content, rs, 0);
        if (!n.bindDue || n.reason != "binding") throw("Expected a bind due after the pointers changed: " + n.reason);
    }

    // A queued Status {rebind:true} is taken by the native renderer (running), and finished by it.
    [Test]
    void Native_RebindRequestRuns(Tests::Context@ ctx) {
        auto env = FakeNativeEnv();
        auto n = Draw3D::NativeRenderer(env);
        @n.lib = Draw3D::Draw3DLib();
        n.libTried = true;
        n.libReason = "";
        auto rs = Draw3D::RendererState();
        rs.QueueRebind(5);
        n.Tick(Draw3D::RendererChoice::Auto, true, true, false, NativeTestSnap(true), rs, 10);
        if (string(rs.request["state"]) != "running") throw("Expected running: " + Json::Write(rs.request));
        rs.Tick(Draw3D::RendererChoice::Auto, true, n.reason, 10);
        if (string(rs.request["state"]) != "running") throw("RendererState must leave a running request alone");
        // With nothing visible, a running request still samples (so it can finish).
        for (uint i = 0; i < 30; i++) n.Tick(Draw3D::RendererChoice::Auto, true, true, false, NativeTestSnap(true), rs, 10);
        if (!n.bindDue) throw("A running request must drive the stability window");
        n.FinishRequest(rs, "bind_failed:test", 20);
        if (string(rs.request["state"]) != "failed" || string(rs.request["reason"]) != "bind_failed:test")
            throw("Expected the request to fail with the bind detail: " + Json::Write(rs.request));
    }

    // I1: a running request never wedges. A gate that fails mid-request finishes it with the gate reason, and a
    // Release (disable/unload) finishes it "detached"; a later Status {rebind:true} then queues a fresh one.
    // M3: a bad_format reason carries a Status hint that the same swapchain is not retried by itself.
    [Test]
    void Native_RunningRequestAlwaysFinishes(Tests::Context@ ctx) {
        auto env = FakeNativeEnv();
        auto n = Draw3D::NativeRenderer(env);
        @n.lib = Draw3D::Draw3DLib();
        n.libTried = true;
        n.libReason = "";
        auto rs = Draw3D::RendererState();
        rs.QueueRebind(5);
        n.Tick(Draw3D::RendererChoice::Auto, true, true, false, NativeTestSnap(true), rs, 10);
        if (string(rs.request["state"]) != "running") throw("setup: expected running");
        n.Tick(Draw3D::RendererChoice::Vector, true, true, false, NativeTestSnap(true), rs, 11);
        if (string(rs.request["state"]) != "failed" || string(rs.request["reason"]) != "disabled_by_setting" || n.requestRunning)
            throw("Gate fail must finish the running request: " + Json::Write(rs.request));
        auto again = rs.QueueRebind(12);
        if (string(again["state"]) != "queued") throw("A new rebind must queue after the finish: " + Json::Write(again));
        n.Tick(Draw3D::RendererChoice::Auto, true, true, false, NativeTestSnap(true), rs, 13);
        if (string(rs.request["state"]) != "running") throw("setup: expected the second request running");
        n.Release(rs, 14);
        if (string(rs.request["state"]) != "failed" || string(rs.request["reason"]) != "detached" || n.requestRunning)
            throw("Release must finish the running request as detached: " + Json::Write(rs.request));
        n.reason = "bad_format:2";
        if (!n.ReasonHint().Contains("rebind:true")) throw("bad_format needs the same-swapchain hint: " + n.ReasonHint());
        n.reason = "binding";
        if (n.ReasonHint() != "") throw("Only reasons that do not clear by themselves get a hint");
    }

    // Spec 06 § Owner and spec 04 § Scenes (G4).
    [Test]
    void ExportOwner_Rules(Tests::Context@ ctx) {
        string code;
        string o = Draw3D::ExportOwner("consumer", "tm-mcp-pack-3d", "CreateScene", Jq("{'scene':'a'}"), true, code);
        if (o != "plugin:consumer" || code != "") throw("DEV attributes: " + o + " " + code);
        const array<string> noGates = {};
        o = Draw3D::ExportOwner("consumer", "tm-mcp-pack-3d", "CreateScene", Jq("{'scene':'a'}"), false, noGates, code);
        if (o != "" || code != "owner_unavailable") throw("Release before G4: " + o + " " + code);
        const array<string> g4 = {"G4"};
        o = Draw3D::ExportOwner("consumer", "tm-mcp-pack-3d", "CreateScene", Jq("{'scene':'a'}"), false, g4, code);
        if (o != "plugin:consumer" || code != "") throw("Release after G4: " + o + " " + code);
        o = Draw3D::ExportOwner("", "tm-mcp-pack-3d", "GetScene", Jq("{'scene':'a'}"), true, code);
        if (code != "owner_unavailable") throw("No caller id: " + code);
        o = Draw3D::ExportOwner("tm-mcp-pack-3d", "tm-mcp-pack-3d", "ListScenes", Json::Object(), true, code);
        if (code != "owner_unavailable") throw("The pack's own id: " + code);
        // Status, Project and inline SamplePath work in every case.
        const array<string> free = {"Status", "Project"};
        for (uint i = 0; i < free.Length; i++) {
            Draw3D::ExportOwner("consumer", "tm-mcp-pack-3d", free[i], Json::Object(), false, code);
            if (code != "") throw(free[i] + " must not need an owner");
            Draw3D::ExportOwner("", "tm-mcp-pack-3d", free[i], Json::Object(), false, code);
            if (code != "") throw(free[i] + " must work without a caller id");
        }
        Draw3D::ExportOwner("consumer", "tm-mcp-pack-3d", "SamplePath", Jq("{'points':[[0,0,0],[1,0,0]],'count':2}"), false, code);
        if (code != "") throw("Inline SamplePath must not need an owner");
        Draw3D::ExportOwner("consumer", "tm-mcp-pack-3d", "SamplePath", Jq("{'scene':'a','id':'p','count':2}"), false, noGates, code);
        if (code != "owner_unavailable") throw("Scene-form SamplePath is a scene operation");
        const array<string> sceneOps = {"CreateScene", "ApplyScene", "SetLayer", "SetPlayback", "GetScene", "ListScenes", "CloseScene", "Inspect"};
        for (uint i = 0; i < sceneOps.Length; i++) {
            if (!Draw3D::ResolvesScene(sceneOps[i], Json::Object())) throw(sceneOps[i] + " resolves a scene");
        }
        if (Draw3D::ApiVersion() != 2 || Draw3D::SchemaVersion() != 2) throw("ApiVersion and SchemaVersion are 2 since R77");
    }

    // C1: inside an export Meta::ExecutingPlugin() is the caller, so the gate must compare against the id cached
    // in Main. This test runs in the pack's own context, where a fresh ExecutingPlugin() is the pack: swapping the
    // cache to the caller's id must flip the result, which a fresh read would not.
    [Test]
    void ExportCall_UsesCachedSelfId(Tests::Context@ ctx) {
        string saved = Draw3D::g_selfId;
        try {
            auto self = Meta::ExecutingPlugin();
            if (saved.Length == 0 || self is null || saved != self.ID) throw("Main must cache the pack id first: '" + saved + "'");
            auto r = Draw3D::ExportCallAs("d3-test-consumer", "ListScenes", Json::Object());
            if (!r.HasKey("success") || !bool(r["success"])) throw("A consumer's ListScenes must be attributed: " + Json::Write(r));
            Draw3D::g_selfId = "d3-test-consumer";
            r = Draw3D::ExportCallAs("d3-test-consumer", "ListScenes", Json::Object());
            if (bool(r["success"]) || string(r["code"]) != "owner_unavailable") throw("Gate must use the cached id: " + Json::Write(r));
        } catch {
            Draw3D::g_selfId = saved;
            throw(getExceptionInfo());
        }
        Draw3D::g_selfId = saved;
    }

    bool g_aliveA = true;
    bool AliveForTest(const string &in id) { return id == "a" ? g_aliveA : true; }

    // Spec 04 § Lifetimes: an owner that is unloaded or disabled loses its scenes, and only its scenes.
    [Test]
    void OwnerLoss_DropsOnlyThatOwner(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("plugin:a", CreateReq("tour")), "a tour");
        OkOut(store.Create("plugin:b", CreateReq("tour")), "b tour");
        OkOut(store.Create("mcp", CreateReq("tour")), "mcp tour");
        g_aliveA = true;
        store.DropLostOwners(AliveForTest);
        if (store.scenes.Length != 3) throw("Nothing is lost while every owner is alive");
        g_aliveA = false;
        store.DropLostOwners(AliveForTest);
        ExpectNoScene(store, "plugin:a", "tour", "a's scene after a unloads");
        GetQ(store, "plugin:b", "tour");
        GetQ(store, "mcp", "tour");
        g_aliveA = true;
    }

    // T17 (R77): the export contract is version 2.
    [Test]
    void ApiVersion_2(Tests::Context@ ctx) {
        if (Draw3D::ApiVersion() != 2 || Draw3D::SchemaVersion() != 2)
            throw("ApiVersion and SchemaVersion are 2 since R77, got " + Draw3D::ApiVersion() + "/" + Draw3D::SchemaVersion());
    }

    // T17: the world gates are their own table (G8-G10). A failed world gate leaves the native/overlay path
    // eligible while making the world layer unavailable (spec 02 § World layer).
    [Test]
    void WorldGateTable_Separate(Tests::Context@ ctx) {
        const array<string> overlayOk = {"G0", "G1", "G2", "G3", "G4"};
        if (Draw3D::FirstFailedGate(false, overlayOk) != "") throw("setup: the native gates pass without the world gates");
        if (Draw3D::FirstFailedWorldGate(false, overlayOk) != "G8") throw("The world layer needs G8 first");
        const array<string> withG8 = {"G0", "G1", "G2", "G3", "G4", "G8"};
        if (Draw3D::FirstFailedWorldGate(false, withG8) != "G9") throw("The world layer then needs G9");
        const array<string> withG8G9 = {"G0", "G1", "G2", "G3", "G4", "G8", "G9"};
        if (Draw3D::FirstFailedWorldGate(false, withG8G9) != "G10") throw("The world layer then needs G10");
        const array<string> all = {"G0", "G1", "G2", "G3", "G4", "G8", "G9", "G10"};
        if (Draw3D::FirstFailedWorldGate(false, all) != "") throw("The world layer is eligible with G8-G10");
        if (Draw3D::FirstFailedWorldGate(true, overlayOk) != "") throw("DEV builds run the gates so they can pass");
        const array<string> noG2 = {"G0", "G1", "G8", "G9"};
        if (Draw3D::FirstFailedGate(false, noG2) != "G2") throw("The native gates stay independent of the world table");
    }

    // T17: a build profile without scene-depth hops reads nothing: zero hops, world unsupported_build
    // (spec 02 § Binding: a profile without it makes the world layer unsupported_build).
    [Test]
    void SceneDepth_EmptyProfileNoRead(Tests::Context@ ctx) {
        auto env = FakeNativeEnv();
        auto n = Draw3D::NativeRenderer(env);
        auto p = Draw3D::BuildProfile("2026-02-02_17_51", 0x6E0, 0xF0, 0xF8, 0x110);
        if (p.sceneDepth.Length != 0) throw("A directly built profile has no scene-depth hops");
        @n.profile = p;
        uint64 tex = n.ReadSceneDepth();
        if (tex != 0) throw("No hops: no texture");
        if (env.depthSamples != 0) throw("An empty sceneDepth chain made " + env.depthSamples + " reads");
        if (n.DepthDetail() != "unsupported_build") throw("Expected unsupported_build, got " + n.DepthDetail());
        // With hops the read happens (through the seam), once per call, and the reason clears.
        p.sceneDepth.InsertLast(0x1640);
        p.sceneDepth.InsertLast(0xA8);
        p.sceneDepth.InsertLast(0x258);
        @n.profile = p;
        tex = n.ReadSceneDepth();
        if (env.depthSamples != 1 || tex != env.depth) throw("Expected one depth read through the seam, got " + env.depthSamples);
        if (n.DepthDetail().Length != 0) throw("A successful read clears the depth detail, got " + n.DepthDetail());
    }

    // I1 (final review): a world gate failure must stop the native side too. The renderer subclass
    // records every D3_SetSceneDepth pointer instead of calling the export, so the test sees exactly
    // what the DLL would be handed.
    class RecordingSetDepth : Draw3D::NativeRenderer {
        array<uint64> sent;
        int SetSceneDepthCall(uint64 ptr) override {
            sent.InsertLast(ptr);
            return Draw3D::kD3Ok;
        }
    }

    [Test]
    void Native_WorldGateBlocksSceneDepth(Tests::Context@ ctx) {
        string err = "";
        Draw3D::worldGateOverride = "G8";
        Draw3D::WorldChoice savedLayer = Draw3D::WorldLayer;
        try {
            auto n = RecordingSetDepth();
            auto env = FakeNativeEnv();
            @n.env = env;
            bool unverified;
            @n.profile = Draw3D::FindProfile("2026-02-02_17_51", false, unverified);
            if (n.profile is null || n.profile.sceneDepth.Length == 0) throw("setup: the profile has depth hops");
            // The gate passes (a DEV build): the chain's pointer is handed through, once (unchanged
            // pointers make no further calls).
            Draw3D::worldGateOverride = "";
            n.UpdateSceneDepth();
            if (n.sent.Length != 1 || n.sent[0] != env.depth)
                throw("gate passing: expected the chain pointer " + env.depth + ", sent " + n.sent.Length);
            n.UpdateSceneDepth();
            if (n.sent.Length != 1) throw("an unchanged pointer must not call the DLL again");
            // A failed world gate hands 0 (as the DLL's worldSkipped path expects), and recovery hands
            // the chain pointer back.
            Draw3D::worldGateOverride = "G8";
            n.UpdateSceneDepth();
            if (n.sent.Length != 2 || n.sent[1] != 0)
                throw("gate failed: expected 0 (the DLL discards world records), sent " + n.sent.Length);
            Draw3D::worldGateOverride = "";
            n.UpdateSceneDepth();
            if (n.sent.Length != 3 || n.sent[2] != env.depth) throw("gate recovered: expected the chain pointer again");
            // The setting part: World layer Off hands 0 the same way (spec 02 § When the scene depth is
            // unavailable: the scene is never half drawn).
            Draw3D::WorldLayer = Draw3D::WorldChoice::Off;
            n.UpdateSceneDepth();
            if (n.sent.Length != 4 || n.sent[3] != 0) throw("layer off: expected 0, sent " + n.sent.Length);
            // Reads happen only on the three gate-passing, layer-on calls (1st, 2nd, 4th); the gate-failed
            // and layer-off calls read no depth chain.
            if (env.depthSamples != 3)
                throw("a blocked frame reads no depth chain (3 reads: the three passing calls), got " + env.depthSamples);
        } catch {
            err = getExceptionInfo();
        }
        Draw3D::WorldLayer = savedLayer;
        Draw3D::worldGateOverride = "";
        if (err.Length > 0) throw(err);
    }

    // I1: the table's input is the build flag, the one native's Gate() uses. A DEV build bypasses the
    // table so the gates can be run; a release build enforces it. The wiring itself (WorldGateText calls
    // FirstFailedWorldGate(IsDevBuild()), never Meta::IsDeveloperMode()) is pinned host-side in
    // tests/test_static_pack.py, where the release profile is inspectable.
    [Test]
    void WorldGate_FlagIsTheBuildFlag(Tests::Context@ ctx) {
        const array<string> noG8 = {"G0", "G1", "G2", "G3", "G4", "G9", "G10"};
        if (Draw3D::FirstFailedWorldGate(false, noG8) != "G8") throw("A release build enforces the world table");
        if (Draw3D::FirstFailedWorldGate(true, noG8) != "") throw("The build flag bypasses the table");
        if (Draw3D::IsDevBuild() && Draw3D::WorldGateText() != "")
            throw("In the DEV suite the real table is bypassed: " + Draw3D::WorldGateText());
        string saved = Draw3D::worldGateOverride;
        Draw3D::worldGateOverride = "G9";
        if (Draw3D::WorldGateText() != "G9") throw("The seam overrides the table: " + Draw3D::WorldGateText());
        Draw3D::worldGateOverride = saved;
    }

    // R98 (G6): the zip-extraction loader seam. The fake records the storage-side effects so the tests
    // can prove the path chosen, the never-overwrite rule, and the failure details, without a zip install.
    class FakeZipDllIo : Draw3D::NativeDllIo {
        bool zip = true;
        string currentTxt = "draw3d_0101_aabbccdd.dll\n";
        bool currentReadable = true;
        uint64 dllSize = 100000;
        bool dllReadable = true;
        uint64 writeSize = 100000; // what a written .tmp reports (the mismatch test lowers this)
        bool targetExists = false;
        bool moveOk = true;
        uint reads = 0, writes = 0, moves = 0;
        string lastWritePath, lastMoveFrom, lastMoveTo;

        bool ZipInstall() { return zip; }

        bool ReadPluginText(const string &in path, string &out text) {
            text = "";
            if (!currentReadable || path != "bin/current.txt") return false;
            text = currentTxt;
            return true;
        }

        MemoryBuffer@ ReadPluginBytes(const string &in path) {
            reads++;
            if (!dllReadable || path != "bin/draw3d_0101_aabbccdd.dll") return null;
            return MemoryBuffer(dllSize);
        }

        string StoragePath(const string &in rel) { return "STORAGE/" + rel; }

        bool StorageExists(const string &in abs) {
            return targetExists && abs == "STORAGE/bin/draw3d_0101_aabbccdd.dll";
        }

        uint64 StorageFileSize(const string &in abs) {
            if (abs.EndsWith(".tmp")) return writeSize;
            return targetExists ? dllSize : 0;
        }

        bool StorageWriteAll(const string &in abs, MemoryBuffer@ bytes) {
            writes++;
            lastWritePath = abs;
            return true;
        }

        bool StorageMove(const string &in from, const string &in to) {
            moves++;
            lastMoveFrom = from;
            lastMoveTo = to;
            return moveOk;
        }
    }

    // A zip install extracts the content-addressed DLL into the plugin's own storage folder
    // (.tmp write, then move) and returns the storage path.
    [Test]
    void Native_ZipDllExtractsToStorage(Tests::Context@ ctx) {
        Draw3D::NativeDllIo@ saved = Draw3D::g_dllIo;
        string err;
        try {
            auto io = FakeZipDllIo();
            @Draw3D::g_dllIo = io;
            string reason, detail;
            string path = Draw3D::DllPath(reason, detail);
            if (reason.Length > 0 || detail.Length > 0) throw("reason '" + reason + "' detail '" + detail + "'");
            if (path != "STORAGE/bin/draw3d_0101_aabbccdd.dll") throw("path " + path);
            if (io.reads != 1 || io.writes != 1 || io.moves != 1)
                throw("reads " + io.reads + " writes " + io.writes + " moves " + io.moves);
            if (!io.lastWritePath.EndsWith("draw3d_0101_aabbccdd.dll.tmp")) throw("tmp " + io.lastWritePath);
            if (io.lastMoveFrom != io.lastWritePath || io.lastMoveTo != path)
                throw("move " + io.lastMoveFrom + " -> " + io.lastMoveTo);
        } catch { err = getExceptionInfo(); }
        @Draw3D::g_dllIo = saved;
        if (err.Length > 0) throw(err);
    }

    // An existing storage target is never rewritten: the content-addressed name means the bytes are
    // the same, and a pinned earlier generation may have the file mapped.
    [Test]
    void Native_ZipDllExistingTargetNotRewritten(Tests::Context@ ctx) {
        Draw3D::NativeDllIo@ saved = Draw3D::g_dllIo;
        string err;
        try {
            auto io = FakeZipDllIo();
            io.targetExists = true;
            @Draw3D::g_dllIo = io;
            string reason, detail;
            string path = Draw3D::DllPath(reason, detail);
            if (reason.Length > 0 || detail.Length > 0) throw("reason '" + reason + "' detail '" + detail + "'");
            if (path != "STORAGE/bin/draw3d_0101_aabbccdd.dll") throw("path " + path);
            if (io.reads != 0 || io.writes != 0 || io.moves != 0)
                throw("an existing target must not be read again or rewritten: reads " + io.reads
                    + " writes " + io.writes + " moves " + io.moves);
        } catch { err = getExceptionInfo(); }
        @Draw3D::g_dllIo = saved;
        if (err.Length > 0) throw(err);
    }

    // A bin/current.txt that names anything but a content-addressed DLL is dll_missing, with the
    // offending name in the detail, and nothing is written.
    [Test]
    void Native_ZipDllBadNameGivesDllMissing(Tests::Context@ ctx) {
        Draw3D::NativeDllIo@ saved = Draw3D::g_dllIo;
        string err;
        try {
            auto io = FakeZipDllIo();
            io.currentTxt = "trojan.dll\n";
            @Draw3D::g_dllIo = io;
            string reason, detail;
            string path = Draw3D::DllPath(reason, detail);
            if (path.Length > 0 || reason != "dll_missing") throw("path '" + path + "' reason '" + reason + "'");
            if (detail.IndexOf("bad dll name") < 0 || detail.IndexOf("trojan.dll") < 0) throw("detail '" + detail + "'");
            if (io.writes != 0 || io.moves != 0) throw("a bad name must write nothing");
        } catch { err = getExceptionInfo(); }
        @Draw3D::g_dllIo = saved;
        if (err.Length > 0) throw(err);
    }

    // A .tmp whose size does not match the zip entry is never promoted: dll_missing, no move.
    [Test]
    void Native_ZipDllSizeMismatchGivesDllMissing(Tests::Context@ ctx) {
        Draw3D::NativeDllIo@ saved = Draw3D::g_dllIo;
        string err;
        try {
            auto io = FakeZipDllIo();
            io.writeSize = io.dllSize - 1;
            @Draw3D::g_dllIo = io;
            string reason, detail;
            string path = Draw3D::DllPath(reason, detail);
            if (path.Length > 0 || reason != "dll_missing") throw("path '" + path + "' reason '" + reason + "'");
            if (detail.IndexOf("size mismatch") < 0) throw("detail '" + detail + "'");
            if (io.moves != 0) throw("a size-mismatched tmp must not be moved onto the target");
        } catch { err = getExceptionInfo(); }
        @Draw3D::g_dllIo = saved;
        if (err.Length > 0) throw(err);
    }

    // An unreadable bin/current.txt inside the zip is dll_missing with its own detail.
    [Test]
    void Native_ZipDllUnreadableListingGivesDllMissing(Tests::Context@ ctx) {
        Draw3D::NativeDllIo@ saved = Draw3D::g_dllIo;
        string err;
        try {
            auto io = FakeZipDllIo();
            io.currentReadable = false;
            @Draw3D::g_dllIo = io;
            string reason, detail;
            string path = Draw3D::DllPath(reason, detail);
            if (path.Length > 0 || reason != "dll_missing") throw("path '" + path + "' reason '" + reason + "'");
            if (detail.IndexOf("current.txt") < 0) throw("detail '" + detail + "'");
            if (io.writes != 0) throw("an unreadable listing must write nothing");
        } catch { err = getExceptionInfo(); }
        @Draw3D::g_dllIo = saved;
        if (err.Length > 0) throw(err);
    }

    // Folder installs are unchanged through the new seam: the staged bin/ path is returned as before.
    // Only meaningful when the executing plugin IS a folder install: under a zip DEV install (the .op
    // lease workaround) the folder branch correctly finds no bin/ on disk, so the test skips with a note.
    [Test]
    void Native_DllPathFolderUnchanged(Tests::Context@ ctx) {
        auto self = Meta::ExecutingPlugin();
        if (self !is null && self.Type == Meta::PluginType::Zip) {
            print("SELFCHECK NOTE: tm-mcp-pack-3d / Native_DllPathFolderUnchanged skips: zip install");
            return;
        }
        Draw3D::NativeDllIo@ saved = Draw3D::g_dllIo;
        string err;
        try {
            auto io = FakeZipDllIo();
            io.zip = false;
            @Draw3D::g_dllIo = io;
            string reason, detail;
            string path = Draw3D::DllPath(reason, detail);
            string folder = Draw3D::PluginFolder();
            if (reason.Length > 0) throw("a staged folder install must resolve: '" + reason + "' '" + detail + "'");
            if (!path.StartsWith(folder) || !path.EndsWith(".dll")) throw("path " + path);
            if (io.reads != 0 || io.writes != 0 || io.moves != 0)
                throw("a folder install must not touch storage: reads " + io.reads + " writes " + io.writes);
        } catch { err = getExceptionInfo(); }
        @Draw3D::g_dllIo = saved;
        if (err.Length > 0) throw(err);
    }
}
#endif
