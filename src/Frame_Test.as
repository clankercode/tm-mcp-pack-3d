#if DEV
namespace Tests {
    // These tests drive the live g_store (as Update_TicksStore does) with session scenes named
    // selfcheck-frame-*, and remove them, their ghosts and the frame caches before returning.
    // The suite runs at load without yielding, before the publish loop starts.

    Draw3D::CamSnap@ FrameCam() {
        return Draw3D::CamFromValues(iso4(mat4::Translate(vec3(3, 2, 1))), 70, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080));
    }

    // A JSON point in front of (side > 0) or behind the camera, offset sideways by `lateral` metres.
    string FramePt(Draw3D::CamSnap@ c, float depth, float lateral = 0) {
        vec3 right = Math::Cross(c.dir, vec3(0, 1, 0)).Normalized();
        vec3 p = c.pos + c.dir * depth + right * lateral;
        return "[" + p.x + "," + p.y + "," + p.z + "]";
    }

    void FrameCreate(const string &in name, const string &in objects, const string &in extra = "") {
        Draw3D::g_store.Close("mcp", SceneReq(name));
        OkOut(Draw3D::g_store.Create("mcp", SceneReq(name, "'scope':'session','ttlSec':60,'startPaused':true" + extra
            + ",'objects':[" + objects + "]")), "create " + name);
    }

    void FrameDone(const string &in name) {
        Draw3D::g_store.Close("mcp", SceneReq(name));
        Draw3D::ClearFrameState();
    }

    Draw3D::Scene@ FrameScene(const string &in name) {
        int i = Draw3D::g_store.IndexOf("mcp", name);
        return i < 0 ? null : Draw3D::g_store.scenes[i];
    }

    Draw3D::EvalObj@ FindEval(Draw3D::FrameSnapshot@ s, const string &in scene, const string &in id) {
        if (s is null) throw("Expected a snapshot");
        for (uint i = 0; i < s.objs.Length; i++) {
            auto e = s.objs[i];
            if (e !is null && e.o !is null && e.scene !is null && e.scene.name == scene && e.o.id == id) return e;
        }
        return null;
    }

    Draw3D::EvalObj@ MustEval(Draw3D::FrameSnapshot@ s, const string &in scene, const string &in id) {
        auto e = FindEval(s, scene, id);
        if (e is null) throw("Expected '" + id + "' in the snapshot for " + scene);
        return e;
    }

    void ExpectState(Draw3D::FrameSnapshot@ s, const string &in scene, const string &in id, const string &in state) {
        auto e = MustEval(s, scene, id);
        if (e.state != state) throw("'" + id + "': expected state " + state + ", got " + e.state);
    }

    void ExpectAt(Draw3D::EvalObj@ e, const vec3 &in p, const string &in what) {
        AssertNear(e.center.x, p.x, 1e-4f, what + " x");
        AssertNear(e.center.y, p.y, 1e-4f, what + " y");
        AssertNear(e.center.z, p.z, 1e-4f, what + " z");
    }

    [Test]
    void Snapshot_NoCameraIsSafe(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-nocam";
        string err = "";
        try {
            FrameCreate(name, "{'id':'route','kind':'path','points':[[0,0,0],[10,0,0]],'reveal':{'durationSec':2},'dash':{}},"
                "{'id':'ball','kind':'sphere','follow':{'path':'route'}},"
                "{'id':'halo','kind':'ring','anchor':{'object':'ball'},'pulse':true},"
                "{'id':'tag','kind':'callout','text':'car','anchor':{'car':'viewed'}},"
                "{'id':'crate','kind':'box','min':[0,0,0],'max':[1,1,1]},"
                "{'id':'note','kind':'callout','text':'hi','anchor':{'point':[1,2,3]}}");
            auto bad = Draw3D::CamFromValues(iso4(mat4::Identity()), Math::Sqrt(-1.0f), 1.5f, 0.1f, 1000, vec4(0, 0, 1920, 1080));
            if (bad is null || bad.ok) err = "Expected a camera with a NaN field of view to be not ok";
            array<Draw3D::CamSnap@> cams = {null, bad};
            for (uint k = 0; k < cams.Length && err.Length == 0; k++) {
                auto s = Draw3D::BuildSnapshotWith(cams[k], 1000);
                if (s is null || s.cam is null || s.cam.ok) { err = "Expected cam.ok == false (case " + k + ")"; break; }
                uint n = 0;
                for (uint i = 0; i < s.objs.Length; i++) {
                    if (s.objs[i].scene is null || s.objs[i].scene.name != name) continue;
                    n++;
                    if (s.objs[i].state != "noCamera") err = "'" + s.objs[i].o.id + "': expected noCamera, got " + s.objs[i].state;
                }
                if (err.Length == 0 && n != 6) err = "Expected 6 evaluated objects, got " + n;
            }
        } catch {
            err = "threw: " + getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Anchor_ChainResolvesInOrder(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-chain";
        string err = "";
        try {
            // Dependents come before their targets, so only dependency-order resolution gets them right.
            FrameCreate(name, "{'id':'note','kind':'callout','text':'hi','anchor':{'object':'halo'}},"
                "{'id':'halo','kind':'ring','anchor':{'object':'ball'}},"
                "{'id':'ball','kind':'sphere','follow':{'path':'route','startT':0.25}},"
                "{'id':'endNote','kind':'callout','text':'end','anchor':{'object':'route','at':'end'}},"
                "{'id':'midRing','kind':'ring','anchor':{'object':'route','at':{'t':0.5}}},"
                "{'id':'startNote','kind':'callout','text':'start','anchor':{'object':'route','at':'start'}},"
                "{'id':'lid','kind':'callout','text':'top','anchor':{'object':'crate','at':'top'}},"
                "{'id':'route','kind':'path','points':[[0,0,0],[10,0,0]]},"
                "{'id':'crate','kind':'box','min':[0,0,0],'max':[2,4,2]}");
            auto cam = FrameCam();
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            ExpectAt(MustEval(s, name, "ball"), vec3(2.5f, 0, 0), "ball at startT");
            ExpectAt(MustEval(s, name, "halo"), vec3(2.5f, 0, 0), "ring on ball");
            ExpectAt(MustEval(s, name, "note"), vec3(2.5f, 0, 0), "callout on ring");
            ExpectAt(MustEval(s, name, "endNote"), vec3(10, 0, 0), "path end");
            ExpectAt(MustEval(s, name, "midRing"), vec3(5, 0, 0), "path t 0.5");
            ExpectAt(MustEval(s, name, "startNote"), vec3(0, 0, 0), "path start");
            ExpectAt(MustEval(s, name, "lid"), vec3(1, 4, 1), "box top");
            // Advance the clock: the whole chain reads this frame's follow position.
            FrameScene(name).clock.timeSec = 1;
            @s = Draw3D::BuildSnapshotWith(cam, 1016);
            ExpectAt(MustEval(s, name, "ball"), vec3(5, 0, 0), "ball after 1 s");
            ExpectAt(MustEval(s, name, "note"), vec3(5, 0, 0), "callout on ring after 1 s");
            auto ball = MustEval(s, name, "ball");
            AssertNear(ball.tangent.x, 1, 1e-4f, "follow tangent");
            for (uint i = 0; i < s.objs.Length; i++) {
                if (s.objs[i].scene.name == name && s.objs[i].state == "anchorUnavailable")
                    throw("'" + s.objs[i].o.id + "' should resolve");
            }
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void CarAnchor_NoCar_AnchorUnavailable(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-car";
        string err = "";
        try {
            FrameCreate(name, "{'id':'tag','kind':'callout','text':'car','anchor':{'car':'viewed','offset':[0,2,0]}},"
                "{'id':'mark','kind':'ring','anchor':{'car':'viewed','offset':[1,0,0],'frame':'car'}},"
                "{'id':'bead','kind':'sphere','anchor':{'object':'mark'}},"
                "{'id':'fixed','kind':'sphere','center':[0,0,0]}");
            auto cam = FrameCam();
            auto noCar = Draw3D::CarPose();
            array<Draw3D::CarPose@> none = {null, noCar};
            for (uint k = 0; k < none.Length; k++) {
                auto s = Draw3D::BuildSnapshotWith(cam, 1000, none[k]);
                ExpectState(s, name, "tag", "anchorUnavailable");
                ExpectState(s, name, "mark", "anchorUnavailable");
                ExpectState(s, name, "bead", "anchorUnavailable");
                if (MustEval(s, name, "fixed").state == "anchorUnavailable") throw("A fixed sphere does not need the car");
            }
            auto car = Draw3D::CarPose();
            car.ok = true;
            car.pos = vec3(100, 10, 50);
            car.dir = vec3(1, 0, 0);
            car.up = vec3(0, 1, 0);
            car.left = vec3(0, 0, -1);
            auto s = Draw3D::BuildSnapshotWith(cam, 1000, car);
            ExpectAt(MustEval(s, name, "tag"), vec3(100, 12, 50), "world-frame offset");
            ExpectAt(MustEval(s, name, "mark"), vec3(100, 10, 49), "car-frame offset along Left");
            ExpectAt(MustEval(s, name, "bead"), vec3(100, 10, 49), "sphere on the car ring");
            if (MustEval(s, name, "tag").state == "anchorUnavailable") throw("Expected the car anchor to resolve");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void FadeOnClose_KeepsLastStateForFade(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-fade";
        string err = "";
        try {
            auto cam = FrameCam();
            FrameCreate(name, "{'id':'ball','kind':'sphere','center':" + FramePt(cam, 20) + ",'opacity':0.8}", ",'fade':0.2");
            Draw3D::BuildSnapshotWith(cam, 1000);
            auto s = Draw3D::BuildSnapshotWith(cam, 1500); // faded in
            auto live = MustEval(s, name, "ball");
            AssertNear(live.alpha, 0.8f, 1e-5f, "live alpha");
            vec3 at = live.center;
            OkOut(Draw3D::g_store.Close("mcp", SceneReq(name)), "close");
            if (FrameScene(name) !is null) throw("Expected the scene to leave the store at once");
            @s = Draw3D::BuildSnapshotWith(cam, 1600);
            auto g = MustEval(s, name, "ball");
            if (!g.ghost) throw("Expected a ghost");
            ExpectAt(g, at, "ghost keeps its position");
            if (g.state != "onscreen") throw("Expected the ghost onscreen, got " + g.state);
            AssertNear(g.alpha, 0.8f, 1e-4f, "ghost alpha at the fade start");
            @s = Draw3D::BuildSnapshotWith(cam, 1700);
            AssertNear(MustEval(s, name, "ball").alpha, 0.4f, 1e-3f, "ghost alpha half way");
            @s = Draw3D::BuildSnapshotWith(cam, 1800);
            auto gone = FindEval(s, name, "ball");
            if (gone !is null && gone.alpha > 0) throw("Expected alpha 0 by 0.2 s, got " + gone.alpha);
            @s = Draw3D::BuildSnapshotWith(cam, 1900);
            if (FindEval(s, name, "ball") !is null) throw("Expected the ghost purged after the fade");

            // fade 0 removes the marks at once.
            FrameCreate(name, "{'id':'ball','kind':'sphere','center':" + FramePt(cam, 20) + "}", ",'fade':0");
            @s = Draw3D::BuildSnapshotWith(cam, 2000);
            AssertNear(MustEval(s, name, "ball").alpha, 1, 1e-6f, "fade 0 shows at once");
            OkOut(Draw3D::g_store.Close("mcp", SceneReq(name)), "close fade 0");
            @s = Draw3D::BuildSnapshotWith(cam, 2016);
            if (FindEval(s, name, "ball") !is null) throw("Expected fade 0 to remove the marks at once");
            if (!s.empty) throw("Expected an empty snapshot");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void TooSmall_BelowOnePx(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-small";
        string err = "";
        try {
            auto cam = FrameCam();
            FrameCreate(name, "{'id':'speck','kind':'sphere','center':" + FramePt(cam, 1500) + ",'radiusM':0.02,'minRadiusPx':0},"
                "{'id':'dot','kind':'sphere','center':" + FramePt(cam, 1500) + ",'radiusM':0.02},"
                "{'id':'ball','kind':'sphere','center':" + FramePt(cam, 20) + "},"
                "{'id':'tinyRing','kind':'ring','center':" + FramePt(cam, 3000) + ",'radiusM':0.05}", ",'fade':0");
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            auto speck = MustEval(s, name, "speck");
            if (!(speck.radiusPx < 1)) throw("Expected speck under 1 px, got " + speck.radiusPx);
            ExpectState(s, name, "speck", "tooSmall");
            ExpectState(s, name, "tinyRing", "tooSmall");
            // minRadiusPx keeps a distant ball visible.
            ExpectState(s, name, "dot", "onscreen");
            AssertNear(MustEval(s, name, "dot").radiusPx, 4 * cam.pxScale, 1e-4f, "dot min radius");
            ExpectState(s, name, "ball", "onscreen");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Callout_BeyondMaxDistance(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-far";
        string err = "";
        try {
            auto cam = FrameCam();
            FrameCreate(name, "{'id':'far','kind':'callout','text':'far','anchor':{'point':" + FramePt(cam, 900) + "}},"
                "{'id':'near','kind':'callout','text':'near','anchor':{'point':" + FramePt(cam, 500) + "}},"
                "{'id':'wide','kind':'callout','text':'wide','maxDistanceM':2000,'anchor':{'point':" + FramePt(cam, 900) + "}}");
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            ExpectState(s, name, "far", "beyondMaxDistance");
            ExpectState(s, name, "near", "onscreen");
            ExpectState(s, name, "wide", "onscreen");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Classify_BehindOffscreenPartialHidden(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-classify";
        string err = "";
        try {
            auto cam = FrameCam();
            FrameCreate(name, "{'id':'back','kind':'sphere','center':" + FramePt(cam, -20) + "},"
                "{'id':'side','kind':'sphere','center':" + FramePt(cam, 20, 500) + "},"
                "{'id':'edge','kind':'sphere','center':" + FramePt(cam, 20, 0) + ",'radiusM':40},"
                "{'id':'off','kind':'sphere','center':" + FramePt(cam, 20) + ",'visible':false},"
                "{'id':'onOff','kind':'callout','text':'x','anchor':{'object':'off'}}", ",'fade':0");
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            ExpectState(s, name, "back", "behind");
            ExpectState(s, name, "side", "offscreen");
            ExpectState(s, name, "edge", "partial");
            ExpectState(s, name, "off", "hidden");
            ExpectState(s, name, "onOff", "anchorUnavailable");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }
}
#endif
