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
        OkOut(Draw3D::g_store.Create("mcp", CreateReq(name, "'scope':'session','ttlSec':60,'startPaused':true" + extra
            + ",'objects':[" + objects + "]")), "create " + name);
    }

    // CloseScene at a given store time, restoring the live store clock afterwards.
    void CloseAt(const string &in name, double nowMs) {
        double savedNow = Draw3D::g_store.nowMs;
        bool savedHas = Draw3D::g_store.hasNow;
        Draw3D::g_store.SetNow(nowMs);
        auto r = Draw3D::g_store.Close("mcp", SceneReq(name));
        Draw3D::g_store.nowMs = savedNow;
        Draw3D::g_store.hasNow = savedHas;
        OkOut(r, "close " + name);
    }

    void FrameDone(const string &in name) {
        Draw3D::g_store.Close("mcp", SceneReq(name));
        Draw3D::ClearFrameState();
    }

    Draw3D::Scene@ FrameScene(const string &in name) {
        int i = Draw3D::g_store.IndexOf("mcp", name);
        return i < 0 ? null : Draw3D::g_store.scenes[i];
    }

    // Live objects by default; ghost = true finds a closed scene's fading copy instead.
    Draw3D::EvalObj@ FindEval(Draw3D::FrameSnapshot@ s, const string &in scene, const string &in id, bool ghost = false) {
        if (s is null) throw("Expected a snapshot");
        for (uint i = 0; i < s.objs.Length; i++) {
            auto e = s.objs[i];
            if (e !is null && e.o !is null && e.scene !is null && e.ghost == ghost && e.scene.name == scene && e.o.id == id) return e;
        }
        return null;
    }

    Draw3D::EvalObj@ MustEval(Draw3D::FrameSnapshot@ s, const string &in scene, const string &in id, bool ghost = false) {
        auto e = FindEval(s, scene, id, ghost);
        if (e is null) throw("Expected " + (ghost ? "a ghost of " : "") + "'" + id + "' in the snapshot for " + scene);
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
            // The fade starts when CloseScene runs (store time 1550), not at the next snapshot.
            CloseAt(name, 1550);
            if (FrameScene(name) !is null) throw("Expected the scene to leave the store at once");
            @s = Draw3D::BuildSnapshotWith(cam, 1600);
            auto g = MustEval(s, name, "ball", true);
            if (!g.ghost) throw("Expected a ghost");
            ExpectAt(g, at, "ghost keeps its position");
            if (g.state != "onscreen") throw("Expected the ghost onscreen, got " + g.state);
            AssertNear(g.alpha, 0.6f, 1e-4f, "ghost alpha 50 ms after the close");
            @s = Draw3D::BuildSnapshotWith(cam, 1650);
            AssertNear(MustEval(s, name, "ball", true).alpha, 0.4f, 1e-3f, "ghost alpha half way");
            @s = Draw3D::BuildSnapshotWith(cam, 1750);
            auto gone = FindEval(s, name, "ball", true);
            if (gone !is null && gone.alpha > 0) throw("Expected alpha 0 by 0.2 s, got " + gone.alpha);
            @s = Draw3D::BuildSnapshotWith(cam, 1800);
            if (FindEval(s, name, "ball", true) !is null) throw("Expected the ghost purged after the fade");

            // fade 0 removes the marks at once.
            FrameCreate(name, "{'id':'ball','kind':'sphere','center':" + FramePt(cam, 20) + "}", ",'fade':0");
            @s = Draw3D::BuildSnapshotWith(cam, 2000);
            AssertNear(MustEval(s, name, "ball").alpha, 1, 1e-6f, "fade 0 shows at once");
            OkOut(Draw3D::g_store.Close("mcp", SceneReq(name)), "close fade 0");
            @s = Draw3D::BuildSnapshotWith(cam, 2016);
            if (FindEval(s, name, "ball") !is null || FindEval(s, name, "ball", true) !is null) throw("Expected fade 0 to remove the marks at once");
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
            // The spatial state is kept; the distance rule is a separate field (spec 05 § Callout display).
            ExpectState(s, name, "far", "onscreen");
            ExpectState(s, name, "near", "onscreen");
            ExpectState(s, name, "wide", "onscreen");
            if (!MustEval(s, name, "far").beyondMaxDistance) throw("Expected 'far' beyond maxDistanceM");
            if (MustEval(s, name, "near").beyondMaxDistance) throw("Expected 'near' within maxDistanceM");
            if (MustEval(s, name, "wide").beyondMaxDistance) throw("Expected 'wide' within its 2000 m");
            AssertNear(MustEval(s, name, "far").distanceM, 900, 1e-2f, "far distanceM");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Ghost_PublishedSnapshotUnchanged(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-ghostcopy";
        string err = "";
        try {
            auto cam = FrameCam();
            FrameCreate(name, "{'id':'ball','kind':'sphere','center':" + FramePt(cam, 20) + "}", ",'fade':0.2");
            Draw3D::BuildSnapshotWith(cam, 1000);
            Draw3D::BuildSnapshotWith(cam, 1500);
            CloseAt(name, 1550);
            auto a = Draw3D::BuildSnapshotWith(cam, 1600);
            auto ga = MustEval(a, name, "ball", true);
            float alpha = ga.alpha;
            vec2 screen = ga.screen;
            string state = ga.state;
            // A different camera and a later time must not reach the published snapshot.
            auto moved = Draw3D::CamFromValues(iso4(mat4::Translate(vec3(40, 2, 1))), 70, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080));
            auto b = Draw3D::BuildSnapshotWith(moved, 1650);
            auto gb = MustEval(b, name, "ball", true);
            if (gb is ga) throw("Expected each snapshot to hold its own ghost copy");
            if (ga.alpha != alpha || ga.screen.x != screen.x || ga.screen.y != screen.y || ga.state != state)
                throw("The published ghost changed: alpha " + alpha + " -> " + ga.alpha + ", screen x " + screen.x + " -> " + ga.screen.x);
            AssertNear(ga.alpha, 0.75f, 1e-3f, "ghost alpha 50 ms after the close");
            AssertNear(gb.alpha, 0.5f, 1e-3f, "the newer ghost fades on");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Motion_ExplicitNormalIgnoresSetting(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-motion";
        const string route = "{'id':'route','kind':'path','points':[[0,0,0],[10,0,0]]},"
            "{'id':'ball','kind':'sphere','follow':{'path':'route','durationSec':4}}";
        bool saved = Draw3D::ReduceMotion;
        string err = "";
        try {
            Draw3D::ReduceMotion = true;
            auto cam = FrameCam();
            // The setting is only the create-time default: an explicit normal scene moves continuously.
            FrameCreate(name, route, ",'motion':'normal'");
            FrameScene(name).clock.timeSec = 1.3;
            ExpectAt(MustEval(Draw3D::BuildSnapshotWith(cam, 1000), name, "ball"), vec3(3.25f, 0, 0), "normal under the setting");
            // Without motion, the setting makes the scene reduced: quantised to D / 4.
            FrameCreate(name, route);
            FrameScene(name).clock.timeSec = 1.3;
            ExpectAt(MustEval(Draw3D::BuildSnapshotWith(cam, 1000), name, "ball"), vec3(2.5f, 0, 0), "default reduced");
        } catch {
            err = getExceptionInfo();
        }
        Draw3D::ReduceMotion = saved;
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    vec3 FrameRight(Draw3D::CamSnap@ c) {
        return Math::Cross(c.dir, vec3(0, 1, 0)).Normalized();
    }

    string Jv(const vec3 &in p) {
        return "[" + p.x + "," + p.y + "," + p.z + "]";
    }

    [Test]
    void Classify_NearPlaneSidesAndFar(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-planes";
        string err = "";
        try {
            auto cam = FrameCam();
            vec3 right = FrameRight(cam);
            FrameCreate(name,
                // Crossing the near plane but wholly outside a side plane.
                "{'id':'nearSide','kind':'sphere','center':" + Jv(cam.pos + cam.dir * 0.5f + right * 50) + ",'radiusM':2},"
                // Crossing the near plane and inside the frustum.
                "{'id':'nearIn','kind':'sphere','center':" + Jv(cam.pos + cam.dir * 0.5f + right * 0.5f) + ",'radiusM':2},"
                // Beyond the far plane (5000 m), and crossing it.
                "{'id':'far','kind':'sphere','center':" + FramePt(cam, 6000) + ",'radiusM':2},"
                "{'id':'farEdge','kind':'sphere','center':" + FramePt(cam, 4999) + ",'radiusM':2},"
                // Callouts are drawn on screen, so the far plane does not apply to them.
                "{'id':'farNote','kind':'callout','text':'x','maxDistanceM':20000,'anchor':{'point':" + FramePt(cam, 6000) + "}}", ",'fade':0");
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            ExpectState(s, name, "nearSide", "offscreen");
            ExpectState(s, name, "nearIn", "partial");
            ExpectState(s, name, "far", "offscreen");
            ExpectState(s, name, "farEdge", "partial");
            ExpectState(s, name, "farNote", "onscreen");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Classify_AspectRadii(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-aspect";
        string err = "";
        try {
            // Projection aspect 1 on a 16:9 viewport: a metre spans 1920/1080 more pixels across than down.
            auto cam = Draw3D::CamFromValues(iso4(mat4::Translate(vec3(3, 2, 1))), 70, 1.0f, 0.1f, 5000, vec4(0, 0, 1920, 1080));
            vec3 right = FrameRight(cam);
            float cot = 1.0f / Math::Tan(Math::ToRad(35.0f));
            float perM = cot * 960 / 20; // horizontal px per metre at 20 m
            // Centre 50 px beyond a side edge: inside the horizontal radius (68.6 px), outside the vertical (38.6 px).
            float lateral = (960 + 50) / perM;
            FrameCreate(name, "{'id':'mid','kind':'sphere','center':" + FramePt(cam, 20) + ",'radiusM':1,'minRadiusPx':0},"
                "{'id':'edge','kind':'sphere','center':" + Jv(cam.pos + cam.dir * 20 + right * lateral) + ",'radiusM':1,'minRadiusPx':0}", ",'fade':0");
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            auto mid = MustEval(s, name, "mid");
            AssertNear(mid.radiusPxX, perM, 1e-2f, "horizontal radius");
            AssertNear(mid.radiusPxY, cot * 540 / 20, 1e-2f, "vertical radius");
            ExpectState(s, name, "edge", "partial");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Classify_ProjectFailureIsNotDrawn(Tests::Context@ ctx) {
        auto cam = FrameCam();
        auto ball = Draw3D::SphereObj();
        ball.id = "ball";
        ball.kind = "sphere";
        auto e = Draw3D::EvalObj();
        e.Reset();
        @e.o = ball;
        e.resolved = true;
        e.center = cam.pos + cam.dir * 20;
        e.radius = 0.6f;
        // An in-front point whose matrix gives w = 0 cannot be projected: never use its pixels.
        cam.camVp = mat4(vec4(0, 0, 0, 0), vec4(0, 0, 0, 0), vec4(0, 0, 0, 0), vec4(0, 0, 0, 0));
        Draw3D::Classify(e, cam);
        if (e.state != "behind") throw("w = 0: expected behind, got " + e.state);
        if (e.radiusPx != 0 || e.screen.x != 0 || e.screen.y != 0) throw("w = 0: expected no pixels");
        float nan = Math::Sqrt(-1.0f);
        cam.camVp = mat4(vec4(nan, 0, 0, 0), vec4(0, nan, 0, 0), vec4(0, 0, nan, 0), vec4(0, 0, 0, nan));
        Draw3D::Classify(e, cam);
        if (e.state != "noCamera") throw("NaN w: expected noCamera, got " + e.state);
        // A matrix that puts an in-front point behind (w > 0) is behind.
        cam.camVp = mat4(vec4(1, 0, 0, 0), vec4(0, 1, 0, 0), vec4(0, 0, 1, 0), vec4(0, 0, 0, 1));
        Draw3D::Classify(e, cam);
        if (e.state != "behind") throw("w > 0: expected behind, got " + e.state);
        // The same failures for a bound wholly outside a side plane keep their state, not offscreen.
        vec3 right = Math::Cross(cam.dir, vec3(0, 1, 0)).Normalized();
        e.center = cam.pos + cam.dir * 20 + right * 500;
        cam.camVp = mat4(vec4(0, 0, 0, 0), vec4(0, 0, 0, 0), vec4(0, 0, 0, 0), vec4(0, 0, 0, 0));
        Draw3D::Classify(e, cam);
        if (e.state != "behind") throw("side, w = 0: expected behind, got " + e.state);
        cam.camVp = mat4(vec4(nan, 0, 0, 0), vec4(0, nan, 0, 0), vec4(0, 0, nan, 0), vec4(0, 0, 0, nan));
        Draw3D::Classify(e, cam);
        if (e.state != "noCamera") throw("side, NaN w: expected noCamera, got " + e.state);
    }

    string ZigZag(uint n) {
        string r = "[";
        for (uint i = 0; i < n; i++) r += (i > 0 ? "," : "") + "[" + (i * 0.5f) + ",0," + ((i % 2) * 0.3f) + "]";
        return r + "]";
    }

    [Test]
    void Retention_PathRecreateBounded(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-retain";
        string err = "";
        try {
            auto cam = FrameCam();
            string obj = "{'id':'route','kind':'path','points':" + ZigZag(2000) + "}";
            for (int k = 0; k < 20; k++) {
                FrameCreate(name, obj, ",'fade':0.2");
                Draw3D::BuildSnapshotWith(cam, 1000 + k);
                CloseAt(name, 1000 + k);
                Draw3D::BuildSnapshotWith(cam, 1000 + k);
                if (Draw3D::BoundsCacheSize() > 0) throw("Cycle " + k + ": expected no cached bounds without a live path, got " + Draw3D::BoundsCacheSize());
            }
            FrameCreate(name, obj, ",'fade':0.2");
            Draw3D::BuildSnapshotWith(cam, 1100);
            if (Draw3D::BoundsCacheSize() != 1) throw("Expected one cached bound for the live path, got " + Draw3D::BoundsCacheSize());
            if (Draw3D::GhostObjectCount() > 20) throw("Expected at most 20 ghost objects, got " + Draw3D::GhostObjectCount());
            // Snapshot slots release the handles of slots they no longer use.
            FrameCreate(name, "{'id':'a','kind':'sphere','center':[0,0,0]}", ",'fade':0");
            Draw3D::ClearFrameState();
            for (int k = 0; k < 6; k++) Draw3D::BuildSnapshotWith(cam, 1200 + k);
            for (uint i = 0; i < Draw3D::g_snapPool.Length; i++) {
                auto s = Draw3D::g_snapPool[i];
                if (s is null) continue;
                for (uint j = s.used; j < s.pool.Length; j++) {
                    if (s.pool[j].o !is null || s.pool[j].scene !is null) throw("Slot " + i + " keeps a handle at " + j + " (used " + s.used + ")");
                }
            }
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Ghosts_CappedByObjectBudget(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-ghostcap";
        string err = "";
        try {
            auto cam = FrameCam();
            string objs = "";
            for (uint i = 0; i < Draw3D::kMaxObjectsPerScene; i++)
                objs += (i > 0 ? "," : "") + "{'id':'b" + i + "','kind':'sphere','center':[" + i + ",0,0]}";
            // Nine closes of a full scene would leave 9 × 512 ghost objects; the oldest are dropped first.
            uint64 lastSeq = 0;
            for (int k = 0; k < 9; k++) {
                FrameCreate(name, objs, ",'fade':2");
                lastSeq = FrameScene(name).createdSeq;
                Draw3D::BuildSnapshotWith(cam, 1000);
                CloseAt(name, 1000);
            }
            uint budget = Draw3D::kMaxObjectsTotal - Draw3D::g_store.TotalObjects();
            uint ghosts = Draw3D::GhostObjectCount();
            if (ghosts == 0 || ghosts > budget) throw("Expected 1.." + budget + " ghost objects, got " + ghosts);
            auto s = Draw3D::BuildSnapshotWith(cam, 1001);
            if (s.objs.Length > Draw3D::kMaxObjectsTotal) throw("Snapshot holds " + s.objs.Length + " objects");
            bool newest = false;
            for (uint i = 0; i < s.objs.Length && !newest; i++) newest = s.objs[i].ghost && s.objs[i].sceneSeq == lastSeq;
            if (!newest) throw("Expected the newest ghost to be kept");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Ghost_FullStoreCloseFades(Tests::Context@ ctx) {
        // Fill the live store to kMaxObjectsTotal, then close one scene: its fade must not be capped away
        // by its own (still counted) objects.
        array<string> names;
        string err = "";
        try {
            auto cam = FrameCam();
            uint free = Draw3D::kMaxObjectsTotal - Draw3D::g_store.TotalObjects();
            for (uint k = 0; free > 0; k++) {
                uint n = Math::Min(free, Draw3D::kMaxObjectsPerScene);
                string objs = "";
                for (uint i = 0; i < n; i++) objs += (i > 0 ? "," : "") + "{'id':'b" + i + "','kind':'sphere','center':[" + i + ",0," + k + "]}";
                names.InsertLast("selfcheck-frame-full-" + k);
                FrameCreate(names[names.Length - 1], objs, ",'fade':2");
                free -= n;
            }
            if (Draw3D::g_store.TotalObjects() != Draw3D::kMaxObjectsTotal) throw("Expected a full store, got " + Draw3D::g_store.TotalObjects());
            Draw3D::BuildSnapshotWith(cam, 1000);
            string last = names[names.Length - 1];
            uint closing = FrameScene(last).objects.Length;
            CloseAt(last, 1000);
            if (Draw3D::GhostObjectCount() != closing) throw("Expected " + closing + " ghost objects after the close, got " + Draw3D::GhostObjectCount());
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            MustEval(s, last, "b0", true);
            if (s.objs.Length != Draw3D::kMaxObjectsTotal) throw("Expected " + Draw3D::kMaxObjectsTotal + " objects in the snapshot, got " + s.objs.Length);
        } catch {
            err = getExceptionInfo();
        }
        for (uint i = 0; i < names.Length; i++) Draw3D::g_store.Close("mcp", SceneReq(names[i]));
        Draw3D::ClearFrameState();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Classify_MinRadiusBeforeSides(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-minpx";
        string err = "";
        try {
            auto cam = FrameCam();
            vec3 right = FrameRight(cam);
            // A 0.05 m ball 1 km away projects to well under a pixel; minRadiusPx 4 makes it 4 px. Centred
            // 2 px beyond the right edge it still overlaps the viewport; 6 px beyond, it does not.
            float depth = 1000;
            vec3 in2 = cam.pos + cam.dir * depth + right * ((960 + 2) * depth / cam.focalPxX);
            vec3 out6 = cam.pos + cam.dir * depth + right * ((960 + 6) * depth / cam.focalPxX);
            FrameCreate(name, "{'id':'edge','kind':'sphere','center':" + Jv(in2) + ",'radiusM':0.05,'minRadiusPx':4},"
                "{'id':'beyond','kind':'sphere','center':" + Jv(out6) + ",'radiusM':0.05,'minRadiusPx':4}", ",'fade':0");
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            auto edge = MustEval(s, name, "edge");
            AssertNear(edge.radiusPx, 4 * cam.pxScale, 1e-4f, "edge min radius");
            AssertNear(edge.screen.x, 1922, 0.05f, "edge centre x");
            ExpectState(s, name, "edge", "partial");
            ExpectState(s, name, "beyond", "offscreen");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Cache_IdIndexStableAcrossBuilds(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-idcache";
        string err = "";
        try {
            auto cam = FrameCam();
            // A pathless scene with an object anchor: its id index is built once per revision.
            FrameCreate(name, "{'id':'ball','kind':'sphere','center':" + FramePt(cam, 20) + "},"
                "{'id':'note','kind':'callout','text':'hi','anchor':{'object':'ball'}}", ",'fade':0");
            Draw3D::BuildSnapshotWith(cam, 1000);
            auto a = Draw3D::IdIndexOf(FrameScene(name));
            if (a is null) throw("Expected an id index after the first build");
            Draw3D::BuildSnapshotWith(cam, 1016);
            auto b = Draw3D::IdIndexOf(FrameScene(name));
            if (b !is a) throw("Expected the same id index across builds of an unchanged scene");
            OkOut(Draw3D::g_store.Apply("mcp", SceneReq(name, "'ops':[{'op':'put','object':{'id':'ball','kind':'sphere','center':"
                + FramePt(cam, 25) + "}}]")), "change the scene");
            auto s = Draw3D::BuildSnapshotWith(cam, 1032);
            auto c = Draw3D::IdIndexOf(FrameScene(name));
            if (c is null || c is a) throw("Expected a new id index for the new revision");
            ExpectAt(MustEval(s, name, "note"), cam.pos + cam.dir * 25, "anchor follows the new revision");
            if (Draw3D::SceneCacheCount() > Draw3D::g_store.scenes.Length) throw("More scene caches than live scenes");
            FrameDone(name);
            Draw3D::BuildSnapshotWith(cam, 1048);
            if (Draw3D::SceneCacheCount() > Draw3D::g_store.scenes.Length) throw("A closed scene's cache was kept");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }

    [Test]
    void Cache_HiddenSceneDropsRemovedPaths(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-hiddenprune";
        string err = "";
        try {
            auto cam = FrameCam();
            FrameCreate(name, "{'id':'route','kind':'path','points':" + ZigZag(2000) + "},"
                "{'id':'ball','kind':'sphere','center':" + FramePt(cam, 20) + "},"
                "{'id':'note','kind':'callout','text':'hi','anchor':{'object':'ball'}}", ",'fade':0");
            Draw3D::BuildSnapshotWith(cam, 1000);
            if (Draw3D::BoundsCacheSize() != 1) throw("Expected the path's bounds cached, got " + Draw3D::BoundsCacheSize());
            if (Draw3D::IdIndexOf(FrameScene(name)) is null) throw("Expected an id index after the first build");
            // Hide the scene, then remove its path: the next build evaluates nothing for it, but the
            // removed path's bounds (and the stale id index) must still go.
            OkOut(Draw3D::g_store.Apply("mcp", SceneReq(name, "'set':{'visible':false}")), "hide");
            Draw3D::BuildSnapshotWith(cam, 1016);
            OkOut(Draw3D::g_store.Apply("mcp", SceneReq(name, "'ops':[{'op':'remove','id':'route'}]")), "remove the path");
            auto s = Draw3D::BuildSnapshotWith(cam, 1032);
            if (FindEval(s, name, "ball") !is null) throw("A hidden scene must not be evaluated");
            if (Draw3D::BoundsCacheSize() != 0) throw("Expected no bounds for the removed path, got " + Draw3D::BoundsCacheSize());
            if (Draw3D::IdIndexOf(FrameScene(name)) !is null) throw("Expected the stale id index dropped");
            if (Draw3D::SceneCacheCount() > Draw3D::g_store.scenes.Length) throw("More scene caches than live scenes");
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
    // Spec 01 / spec 08 no-scenes budget: the idle tick skips the snapshot and native work only while nothing can
    // change what is drawn, and a full tick still runs once a second.
    [Test]
    void Publish_IdleTickRules(Tests::Context@ ctx) {
        auto savedSnap = Draw3D::g_snap;
        double savedFull = Draw3D::g_lastFullTickMs;
        auto savedSetting = Draw3D::g_lastTickSetting;
        bool savedEmpty = Draw3D::g_native.lastSubmitEmpty, savedBound = Draw3D::g_native.bound;
        bool savedRunning = Draw3D::g_native.requestRunning;
        auto savedRequest = Draw3D::g_renderer.request;
        string err;
        try {
            if (!Draw3D::g_store.scenes.IsEmpty() || !Draw3D::g_ghosts.IsEmpty()) throw("the suite expects an empty store");
            auto empty = Draw3D::BuildSnapshotWith(null, 1000);
            @Draw3D::g_snap = empty;
            Draw3D::g_lastFullTickMs = 1000;
            Draw3D::g_lastTickSetting = Draw3D::RendererChoice::Auto;
            Draw3D::g_native.lastSubmitEmpty = true;
            Draw3D::g_native.bound = true;
            Draw3D::g_native.requestRunning = false;
            @Draw3D::g_renderer.request = null;
            auto Auto = Draw3D::RendererChoice::Auto;
            if (!Draw3D::IdleTick(1500, Auto)) throw("idle: no scenes, empty packet sent");
            if (Draw3D::IdleTick(2000, Auto)) throw("a full tick at least once a second");
            if (Draw3D::IdleTick(1500, Draw3D::RendererChoice::Vector)) throw("a setting change runs a full tick");
            Draw3D::g_native.lastSubmitEmpty = false;
            if (Draw3D::IdleTick(1500, Auto)) throw("the one empty packet still to send");
            Draw3D::g_native.bound = false;
            if (!Draw3D::IdleTick(1500, Auto)) throw("not bound: nothing to clear");
            Draw3D::g_native.lastSubmitEmpty = true;
            Draw3D::g_native.bound = true;
            Draw3D::g_renderer.QueueRebind(1000);
            if (Draw3D::IdleTick(1500, Auto)) throw("a queued rebind runs full ticks");
            Draw3D::g_renderer.Finish("", 1000);
            if (!Draw3D::IdleTick(1500, Auto)) throw("a finished request no longer blocks idle");
            Draw3D::g_native.requestRunning = true;
            if (Draw3D::IdleTick(1500, Auto)) throw("a running request runs full ticks");
            Draw3D::g_native.requestRunning = false;
            FrameCreate("selfcheck-frame-idle", "{'id':'b','kind':'box','center':[0,0,0],'size':[1,1,1]}");
            if (Draw3D::IdleTick(1500, Auto)) throw("a scene in the store runs full ticks");
        } catch {
            err = getExceptionInfo();
        }
        FrameDone("selfcheck-frame-idle");
        @Draw3D::g_snap = savedSnap;
        Draw3D::g_lastFullTickMs = savedFull;
        Draw3D::g_lastTickSetting = savedSetting;
        Draw3D::g_native.lastSubmitEmpty = savedEmpty;
        Draw3D::g_native.bound = savedBound;
        Draw3D::g_native.requestRunning = savedRunning;
        @Draw3D::g_renderer.request = savedRequest;
        if (err.Length > 0) throw(err);
    }

    // M3 (final review): DebugTextures advances only on the publish tick (list/hide/show resolution,
    // sample polling, the auto-offs), so a pending request or a hold keeps the full ticks coming — with
    // no scene open (spec 09 supports inspecting there) the tool answers per tick, not per second.
    [Test]
    void Publish_IdleTickKeepsDebugTexTicks(Tests::Context@ ctx) {
        auto savedSnap = Draw3D::g_snap;
        double savedFull = Draw3D::g_lastFullTickMs;
        auto savedSetting = Draw3D::g_lastTickSetting;
        bool savedEmpty = Draw3D::g_native.lastSubmitEmpty, savedBound = Draw3D::g_native.bound;
        bool savedRunning = Draw3D::g_native.requestRunning;
        auto savedRequest = Draw3D::g_renderer.request;
        bool savedHolding = Draw3D::g_debugTex.holding;
        string err;
        try {
            if (!Draw3D::g_store.scenes.IsEmpty() || !Draw3D::g_ghosts.IsEmpty()) throw("the suite expects an empty store");
            auto empty = Draw3D::BuildSnapshotWith(null, 1000);
            @Draw3D::g_snap = empty;
            Draw3D::g_lastFullTickMs = 1000;
            Draw3D::g_lastTickSetting = Draw3D::RendererChoice::Auto;
            Draw3D::g_native.lastSubmitEmpty = true;
            Draw3D::g_native.bound = true;
            Draw3D::g_native.requestRunning = false;
            @Draw3D::g_renderer.request = null;
            Draw3D::g_debugTex.holding = false;
            auto Auto = Draw3D::RendererChoice::Auto;
            if (!Draw3D::IdleTick(1500, Auto)) throw("setup: idle with nothing pending");
            auto input = Json::Object();
            Draw3D::g_debugTex.Queue("list", input, 1000);
            if (Draw3D::IdleTick(1500, Auto)) throw("a pending DebugTextures request runs full ticks");
            Draw3D::g_debugTex.pending.RemoveAt(0);
            if (!Draw3D::IdleTick(1500, Auto)) throw("idle again once the queue empties");
            Draw3D::g_debugTex.holding = true;
            if (Draw3D::IdleTick(1500, Auto)) throw("a held debug texture runs full ticks (auto-offs and TTL)");
            Draw3D::g_debugTex.holding = false;
        } catch {
            err = getExceptionInfo();
        }
        Draw3D::g_debugTex.pending.Resize(0);  // a synthetic queued request never ran; drop it
        Draw3D::g_debugTex.holding = savedHolding;
        @Draw3D::g_snap = savedSnap;
        Draw3D::g_lastFullTickMs = savedFull;
        Draw3D::g_lastTickSetting = savedSetting;
        Draw3D::g_native.lastSubmitEmpty = savedEmpty;
        Draw3D::g_native.bound = savedBound;
        Draw3D::g_native.requestRunning = savedRunning;
        @Draw3D::g_renderer.request = savedRequest;
        if (err.Length > 0) throw(err);
    }

    // ---- T17 (R77): world scenes are skipped, never x-ray ---------------------------------------------

    // In vector mode (and on any build without the world layer) a world scene is skipped: no marks in
    // the vector draw list, no callouts, and Inspect reports layerUnavailable. Skipped is not culled:
    // the snapshot states stay, and overlay scenes are untouched.
    // I1 (fix round 1): the compiled world gate table is wired into the eligibility path. A failed
    // world gate (injected through the worldGateOverride seam — the real table reads kGatesPassed,
    // which passes) skips world scenes with gate_failed:<gate> while overlay keeps drawing.
    [Test]
    void World_GateFailsSkips(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-worldgate";
        string err = "";
        Draw3D::worldGateOverride = "G8";
        Draw3D::RefreshWorldReason();  // the skip paths read the per-tick cache (M4), so tick it here
        try {
            auto cam = FrameCam();
            FrameCreate(name, "{'id':'wbox','kind':'box','center':" + FramePt(cam, 20) + ",'size':[2,2,2]}",
                ",'fade':0,'layer':'world'");
            FrameCreate(name + "-o", "{'id':'obox','kind':'box','center':" + FramePt(cam, 20) + ",'size':[2,2,2]}",
                ",'fade':0,'layer':'overlay'");
            auto store = Draw3D::SceneStore();
            auto res = OkOut(store.Create("mcp", CreateReq("gw", "'layer':'world'")), "world create under a failed gate");
            auto world = res["render"]["world"];
            if (!world.HasKey("available") || bool(world["available"])) throw("the failed gate must make world unavailable");
            if (string(world["reason"]) != "gate_failed:G8")
                throw("Expected gate_failed:G8, got " + string(world["reason"]));
            if (!HasWarning(res, "world layer unavailable")) throw("the skipped-world warning must carry the gate reason");
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            if (!Draw3D::SceneSkipped(FrameScene(name))) throw("A world scene is skipped under a failed world gate");
            if (Draw3D::SceneSkipped(FrameScene(name + "-o"))) throw("An overlay scene is never skipped");
            uint admitted = Draw3D::VectorAdmissions(s);
            if (admitted != 1) throw("Only the overlay box draws under a failed world gate, got " + admitted);
            auto resW = Draw3D::InspectWith(FrameScene(name), null, s, cam, null, 1000);
            if (string(resW["layerReason"]) != "gate_failed:G8") throw("Inspect.layerReason carries the gate reason");
        } catch {
            err = getExceptionInfo();
        }
        Draw3D::worldGateOverride = "";
        Draw3D::RefreshWorldReason();
        FrameDone(name);
        FrameDone(name + "-o");
        if (err.Length > 0) throw(err);
    }

    [Test]
    void World_SkippedInVector(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-worldskip";
        string err = "";
        try {
            auto cam = FrameCam();
            FrameCreate(name, "{'id':'wbox','kind':'box','center':" + FramePt(cam, 20) + ",'size':[2,2,2]}",
                ",'fade':0,'layer':'world'");
            FrameCreate(name + "-o", "{'id':'obox','kind':'box','center':" + FramePt(cam, 20) + ",'size':[2,2,2]}",
                ",'fade':0,'layer':'overlay'");
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            if (!Draw3D::SceneSkipped(FrameScene(name)))
                throw("A world scene is skipped while the world layer cannot draw");
            if (Draw3D::SceneSkipped(FrameScene(name + "-o"))) throw("An overlay scene is never skipped");
            ExpectState(s, name, "wbox", "onscreen"); // accepted; the skip happens at draw time
            ExpectState(s, name + "-o", "obox", "onscreen");
            uint admitted = Draw3D::VectorAdmissions(s);
            if (admitted != 1) throw("Expected only the overlay box in the vector draw list, got " + admitted);
            auto res = Draw3D::InspectWith(FrameScene(name), null, s, cam, null, 1000);
            if (string(res["objects"][0]["state"]) != "layerUnavailable")
                throw("Inspect must report layerUnavailable for a skipped world scene: " + Json::Write(res["objects"]));
            // I2 (fix round 1, spec 05 § Inspect): the top-level layer fields.
            if (!res.HasKey("layer") || string(res["layer"]) != "world") throw("Inspect.layer must name the layer");
            if (!res.HasKey("layerAvailable") || bool(res["layerAvailable"])) throw("Inspect.layerAvailable false for a skipped world scene");
            if (!res.HasKey("layerReason") || string(res["layerReason"]).Length == 0) throw("Inspect.layerReason present when the layer is unavailable");
            auto resO = Draw3D::InspectWith(FrameScene(name + "-o"), null, s, cam, null, 1000);
            if (string(resO["objects"][0]["state"]) != "onscreen") throw("Overlay inspect is unaffected");
            if (!resO.HasKey("layer") || string(resO["layer"]) != "overlay") throw("Inspect.layer on an overlay scene");
            if (!resO.HasKey("layerAvailable") || !bool(resO["layerAvailable"])) throw("Overlay layerAvailable is true");
            if (resO.HasKey("layerReason")) throw("No layerReason when the layer is available: " + Json::Write(resO));
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        FrameDone(name + "-o");
        if (err.Length > 0) throw(err);
    }

    [Test]
    void World_SkippedCalloutsToo(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-worldcallout";
        string err = "";
        try {
            auto cam = FrameCam();
            FrameCreate(name, "{'id':'note','kind':'callout','text':'w','anchor':{'point':" + FramePt(cam, 20) + "}}",
                ",'fade':0,'layer':'world'");
            FrameCreate(name + "-o", "{'id':'note','kind':'callout','text':'o','anchor':{'point':" + FramePt(cam, 20) + "}}",
                ",'fade':0,'layer':'overlay'");
            auto s = Draw3D::BuildSnapshotWith(cam, 1000);
            uint admitted = Draw3D::CalloutAdmissions(s);
            if (admitted != 1) throw("Expected only the overlay scene's callout to draw, got " + admitted);
            auto res = Draw3D::InspectWith(FrameScene(name), null, s, cam, null, 1000);
            if (string(res["objects"][0]["state"]) != "layerUnavailable")
                throw("Inspect must report layerUnavailable for a skipped world scene's callout: " + Json::Write(res["objects"]));
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        FrameDone(name + "-o");
        if (err.Length > 0) throw(err);
    }

    // A build without a usable scene depth never draws world marks. The pure reason mapping passes the
    // renderer's reason through; a created world scene says so in render.world and its warning.
    [Test]
    void World_UnknownBuildUnsupported(Tests::Context@ ctx) {
        const string name = "selfcheck-frame-worldunknown";
        string err = "";
        try {
            auto cam = FrameCam();
            FrameCreate(name, "{'id':'wbox','kind':'box','center':" + FramePt(cam, 20) + ",'size':[2,2,2]}",
                ",'fade':0,'layer':'world'");
            if (Draw3D::WorldLayerReason("not_native", 0, "", "") != "not_native")
                throw("Expected not_native passthrough, got " + Draw3D::WorldLayerReason("not_native", 0, "", ""));
            if (Draw3D::WorldLayerReason("unsupported_build:2099-01-01_00_00", 0, "", "") != "unsupported_build:2099-01-01_00_00")
                throw("Expected the build reason passthrough");
            if (Draw3D::WorldLayerReason("gate_failed:G0", 0, "", "") != "gate_failed:G0") throw("Expected the native gate reason passthrough");
            if (Draw3D::WorldLayerReason("", 1, "", "").Length != 0) throw("Bound native with a valid depth: the world layer is available");
            if (Draw3D::WorldLayerReason("", 0, "", "") != "not_found") throw("Bound native, no valid depth, no detail: not_found");
            if (Draw3D::WorldLayerReason("", 2, "bad fmt", "") != "bad_texture:bad fmt") throw("REJECTED: bad_texture:<detail>");
            if (Draw3D::WorldLayerReason("", 3, "1920x1058", "") != "out_of_band:1920x1058") throw("OUT_OF_BAND: out_of_band:<w>x<h>");
            if (Draw3D::WorldLayerReason("", 0, "not_found", "") != "not_found") throw("chain read null: not_found");
            if (Draw3D::WorldLayerReason("", 0, "unsupported_build", "") != "unsupported_build") throw("empty chain: unsupported_build");
            if (Draw3D::WorldLayerReason("", 1, "", "G8") != "gate_failed:G8") throw("a failed world gate gates the layer");
            if (Draw3D::WorldLayerReason("", 1, "", "G10") != "gate_failed:G10") throw("G10 is a world gate too");
            if (Draw3D::WorldLayerReason("", 0, "", "G8") != "gate_failed:G8") throw("the world gate wins over the depth state");
            auto store = Draw3D::SceneStore();
            auto res = OkOut(store.Create("mcp", CreateReq("w", "'layer':'world'")), "world create");
            if (!res["render"].HasKey("world") || !res["render"]["world"].HasKey("available")
                || bool(res["render"]["world"]["available"]))
                throw("render.world.available must be false in the DEV suite (vector): " + Json::Write(res["render"]));
            if (!HasWarning(res, "world layer unavailable"))
                throw("Expected the skip warning: " + Json::Write(res["warnings"]));
            @res = OkOut(store.Create("mcp", CreateReq("o")), "overlay create");
            if (HasWarning(res, "world layer unavailable"))
                throw("Overlay create must not warn about the world layer: " + Json::Write(res["warnings"]));
        } catch {
            err = getExceptionInfo();
        }
        FrameDone(name);
        if (err.Length > 0) throw(err);
    }
}
#endif
