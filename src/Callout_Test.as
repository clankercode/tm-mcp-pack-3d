#if DEV
namespace Tests {
    [Test]
    void Wrap_Boundaries(Tests::Context@ ctx) {
        const string word = "12345678901234567890123456789012";
        ExpectLines(Draw3D::WrapText(word + "X"), word + "|X", "33-character word");
        ExpectLines(Draw3D::WrapText("a\nb"), "a|b", "explicit newline");
        const string unicode = "éééééééééééééééééééééééééééééééé";
        ExpectLines(Draw3D::WrapText(unicode + "é"), unicode + "|é", "wrap counts code points, not bytes");
        auto store = Draw3D::SceneStore();
        auto req = SceneReq("wrap", "'objects':[{'id':'label','kind':'callout','anchor':{'point':[0,0,0]},'text':'x'}]");
        auto objects = req["objects"];
        auto label = objects[0];
        label["text"] = "a\nb\nc\nd";
        OkOut(store.Create("mcp", req), "four lines accepted");
        req["scene"] = "too-many-lines";
        label["text"] = "a\nb\nc\nd\ne";
        ExpectErr(store.Create("mcp", req), "bad_value", "objects[0].text", "five lines rejected");
    }

    [Test]
    void PinnedCorner_FixedByPoint(Tests::Context@ ctx) {
        auto o = Draw3D::CalloutObj();
        o.target = "screen";
        o.targetScreen = vec2(0.72f, 0.18f);
        vec4 viewport(0, 0, 1000, 1000);
        vec2 size(150, 40);
        const array<vec2> anchors = {vec2(100, 100), vec2(900, 900)};
        int quadrant = -1;
        for (uint i = 0; i < anchors.Length; i++) {
            vec2 topLeft = Draw3D::CalloutOrigin(o, anchors[i], size, viewport, 1, quadrant, quadrant);
            AssertNear(topLeft.x + size.x, 720, 1e-3f, "right edge is pinned");
            AssertNear(topLeft.y, 180, 1e-3f, "top edge is pinned");
        }
    }

    [Test]
    void Auto_TriesNEFirst(Tests::Context@ ctx) {
        auto o = Draw3D::CalloutObj();
        vec4 viewport(0, 0, 1000, 1000);
        vec2 size(150, 40);
        int quadrant = -1;
        vec2 topLeft = Draw3D::CalloutOrigin(o, vec2(500, 500), size, viewport, 1, quadrant, quadrant);
        AssertNear(topLeft.x, 550.9117f, 1e-3f, "NE nearest corner x");
        AssertNear(topLeft.y + size.y, 449.0883f, 1e-3f, "NE nearest corner y");
        topLeft = Draw3D::CalloutOrigin(o, vec2(950, 500), size, viewport, 1, quadrant, quadrant);
        AssertNear(topLeft.x, 749.0883f, 1e-3f, "NW fits after NE stops fitting");
        topLeft = Draw3D::CalloutOrigin(o, vec2(500, 500), size, viewport, 1, quadrant, quadrant);
        AssertNear(topLeft.x, 299.0883f, 1e-3f, "NW retained when it still fits");
    }

    void CheckCalloutDisplay(const string &in state, const string &in offscreen, const string &in target,
                             const string &in expected, bool beyond = false) {
        auto o = Draw3D::CalloutObj();
        o.offscreen = offscreen;
        o.target = target;
        auto e = Draw3D::EvalObj();
        @e.o = o;
        e.state = state;
        e.beyondMaxDistance = beyond;
        e.resolved = state != "anchorUnavailable";
        string actual = Draw3D::CalloutDisplayState(e);
        if (actual != expected) throw(state + "/" + offscreen + "/" + target + ": expected " + expected + ", got " + actual);
    }

    [Test]
    void DisplayTable(Tests::Context@ ctx) {
        CheckCalloutDisplay("onscreen", "hide", "auto", "shown");
        CheckCalloutDisplay("onscreen", "pin", "auto", "shown");
        CheckCalloutDisplay("offscreen", "hide", "screen", "leaderHidden");
        CheckCalloutDisplay("offscreen", "hide", "auto", "hiddenOffscreen");
        CheckCalloutDisplay("offscreen", "hide", "offset", "hiddenOffscreen");
        CheckCalloutDisplay("offscreen", "pin", "auto", "chip");
        CheckCalloutDisplay("offscreen", "pin", "screen", "chip");
        CheckCalloutDisplay("behind", "hide", "screen", "hiddenBehind");
        CheckCalloutDisplay("behind", "pin", "auto", "chip");
        CheckCalloutDisplay("partial", "hide", "screen", "hiddenBehind");
        CheckCalloutDisplay("partial", "pin", "auto", "chip");
        CheckCalloutDisplay("onscreen", "hide", "screen", "hiddenDistance", true);
        CheckCalloutDisplay("behind", "pin", "auto", "hiddenDistance", true);
        CheckCalloutDisplay("anchorUnavailable", "hide", "screen", "hiddenAnchor");
        CheckCalloutDisplay("anchorUnavailable", "pin", "auto", "hiddenAnchor");
    }
    [Test]
    void Callout_WideTextFitsInset(Tests::Context@ ctx) {
        auto o = Draw3D::CalloutObj();
        o.sizePx = 40;
        o.lines = Draw3D::WrapText(Text::Repeat("W", 32));
        o.target = "screen";
        o.targetScreen = vec2(0.72f, 0.18f);
        vec4 viewport(0, 0, 640, 360);
        vec4 safe = Draw3D::CalloutSafeRect(viewport);
        // A wide bold glyph can occupy more than nominal line height in width.
        vec2 text(610, 1.25f * o.sizePx * o.lines.Length / 3), padding(20.0f / 3, 4);
        float fit = Draw3D::CalloutFit(text, padding, safe);
        vec2 box = text * fit + padding;
        int q;
        vec2 p = Draw3D::CalloutOrigin(o, vec2(300, 180), box, viewport, 1.0f / 3, -1, q);
        if (!(p.x >= 25.599f && p.x + box.x <= 614.401f && p.y >= 14.399f && p.y + box.y <= 345.601f))
            throw("32 wide glyphs at 40 reference pixels must fit the 4% inset: origin=" + p.ToString()
                + ", box=" + box.ToString() + ", fit=" + fit);
        AssertNear(Draw3D::CalloutFit(vec2(2000, text.y), padding, safe), 0.6f, 1e-6f, "minimum text scale");
    }

    class CountCalloutPass : Draw3D::CalloutPass {
        uint saves, restores, submitted, depth;
        vec3 weightsSeen;
        bool FontReady() override { return true; }
        void Save() override { saves++; depth++; }
        void Setup(Draw3D::CamSnap@ cam) override { /* No NVG outside Render. */ }
        void End() override { restores++; depth--; }
        void Draw(Draw3D::CalloutObj@ o, Draw3D::CalloutAnim@ anim, Draw3D::EvalObj@ e,
                  Draw3D::CamSnap@ cam, bool label, bool leader, const vec3 &in weights) override {
            weightsSeen = weights;
            if (depth == 1 && label) submitted++;
        }
    }

    Draw3D::EvalObj@ CountableCallout(const string &in id) {
        auto e = Draw3D::EvalObj();
        auto o = Draw3D::CalloutObj();
        o.id = id;
        o.lines.InsertLast(id);
        @e.o = o;
        e.state = "onscreen";
        e.resolved = true;
        e.alpha = 1;
        e.color.w = 1;
        return e;
    }

    [Test]
    void Callout_MalformedEntriesDoNotUnbalanceBatch(Tests::Context@ ctx) {
        auto s = Draw3D::FrameSnapshot();
        @s.cam = FrameCam();
        auto pass = CountCalloutPass();
        s.objs = {CountableCallout("one"), null, Draw3D::EvalObj(), CountableCallout("two")};
        string error;
        try { Draw3D::RenderCalloutsWith(s, pass); }
        catch { error = getExceptionInfo(); }
        // Clear transient animation state, including on the RED throw.
        Draw3D::RenderCalloutsWith(null, pass);
        if (pass.submitted != 2 || pass.saves == 0 || pass.saves != pass.restores || pass.depth != 0)
            throw("expected both valid renders with balanced Save/Restore: submitted=" + pass.submitted
                + ", saves=" + pass.saves + ", restores=" + pass.restores + ", error=" + error);
    }
    class FaultAfterCalloutSave : CountCalloutPass {
        string fault;
        void Setup(Draw3D::CamSnap@ cam) override { throw("selfcheck setup fault after Save"); }
        void Fault(const string &in error) override { fault = error; }
    }

    [Test]
    void Callout_SetupFaultRestoresSave(Tests::Context@ ctx) {
        auto s = Draw3D::FrameSnapshot();
        @s.cam = FrameCam();
        s.objs = {CountableCallout("setup")};
        auto pass = FaultAfterCalloutSave();
        Draw3D::RenderCalloutsWith(s, pass);
        if (pass.saves != 1 || pass.restores != 1 || pass.depth != 0 || pass.submitted != 0
            || pass.fault != "selfcheck setup fault after Save")
            throw("fault after Save must restore exactly once: saves=" + pass.saves + ", restores=" + pass.restores);
    }

    void RenderCalloutRevision(Draw3D::Scene@ scene, const string &in state, double now, CountCalloutPass@ pass) {
        auto e = CountableCallout("note");
        @e.o = scene.Find("note");
        @e.scene = scene;
        e.sceneSeq = scene.createdSeq;
        e.state = state;
        auto s = Draw3D::FrameSnapshot();
        @s.cam = FrameCam();
        s.nowMs = now;
        s.objs = {e};
        Draw3D::RenderCalloutsWith(s, pass);
    }

    [Test]
    void Callout_RevisionKeepsAnimation(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        auto req = SceneReq("fade", "'objects':[{'id':'note','kind':'callout','text':'a','offscreen':'pin','anchor':{'point':[0,0,0]}}]");
        OkOut(store.Create("mcp", req), "create callout");
        auto pass = CountCalloutPass();
        RenderCalloutRevision(store.scenes[0], "onscreen", 0, pass);
        RenderCalloutRevision(store.scenes[0], "onscreen", 200, pass);
        AssertNear(pass.weightsSeen.x, 1, 1e-6f, "initial fade settled");
        auto old = store.scenes[0].Find("note");
        OkOut(store.Apply("mcp", SceneReq("fade", "'ops':[{'op':'patch','id':'note','set':{'color':'bad'}}]")), "color-only patch");
        if (store.scenes[0].Find("note") is old) throw("fixture must replace the object handle");
        RenderCalloutRevision(store.scenes[0], "onscreen", 201, pass);
        AssertNear(pass.weightsSeen.x, 1, 1e-6f, "colour patch must not restart fade");
        OkOut(store.Apply("mcp", SceneReq("fade", "'ops':[{'op':'put','object':{'id':'note','kind':'callout','text':'b','offscreen':'pin','anchor':{'point':[0,0,0]}}}]")), "same-ID put");
        RenderCalloutRevision(store.scenes[0], "offscreen", 202, pass);
        AssertNear(pass.weightsSeen.x, 1, 1e-6f, "state change starts from the drawn label");
        AssertNear(pass.weightsSeen.z, 0, 1e-6f, "chip starts transparent");
        RenderCalloutRevision(store.scenes[0], "offscreen", 277, pass);
        AssertNear(pass.weightsSeen.x, 0.5f, 1e-6f, "old label fades out");
        AssertNear(pass.weightsSeen.z, 0.5f, 1e-6f, "new chip fades in");
    }
    // Fix round 4 #4 decisive probe (not a [Test]): started after the suite. Closes a callout scene with no other
    // reference, then logs the live CalloutAnim count right after Close and after each of 10 yields (frames, where
    // AngelScript's GC runs). Back to baseline after a yield => GC-deferred destruction of the GC-tracked
    // CalloutObj (the destructor-counter test assumption is wrong). Never back => something holds the object (leak).
    uint ProbeVariant(const string &in variant) {
        uint before = Draw3D::g_liveCalloutAnimations;
        auto store = Draw3D::SceneStore();
        store.SetNow(0);
        OkOut(store.Create("mcp", SceneReq("probe", "'objects':[{'id':'note','kind':'callout','text':'a','anchor':{'point':[0,0,0]}}]")), "probe create");
        auto sc = store.scenes[0];
        if (variant == "objects+byId" || variant == "objects") sc.objects.Resize(0);
        if (variant == "objects+byId" || variant == "byId") sc.byId.DeleteAll();
        @sc = null;
        OkOut(store.Close("mcp", SceneReq("probe")), "probe close");
        uint after = Draw3D::g_liveCalloutAnimations;
        print("CALLOUT-ANIM-PROBE: variant " + variant + ": before " + before + ", right after Close " + after
            + (after == before ? " (released)" : " (HELD)"));
        return after - before;
    }

    void CalloutAnimProbe() {
        uint baseline = Draw3D::g_liveCalloutAnimations;
        print("CALLOUT-ANIM-PROBE: baseline (leaked by earlier tests) " + baseline);
        {
            uint b0 = Draw3D::g_liveCalloutAnimations;
            { auto bare = Draw3D::CalloutObj(); }
            print("CALLOUT-ANIM-PROBE: bare CalloutObj() dropped: " + b0 + " -> " + Draw3D::g_liveCalloutAnimations);
            b0 = Draw3D::g_liveCalloutAnimations;
            { auto anim = Draw3D::CalloutAnim(); }
            print("CALLOUT-ANIM-PROBE: bare CalloutAnim() dropped: " + b0 + " -> " + Draw3D::g_liveCalloutAnimations);
            b0 = Draw3D::g_liveCalloutAnimations;
            {
                auto sparse = Jq("{'id':'note','kind':'callout','text':'a','anchor':{'point':[0,0,0]}}");
                auto v = Draw3D::V(sparse);
                auto o = Draw3D::NormalizeObject(sparse, v, "objects[0]");
                if (o is null) print("CALLOUT-ANIM-PROBE: NormalizeObject returned null");
            }
            print("CALLOUT-ANIM-PROBE: NormalizeObject callout dropped: " + b0 + " -> " + Draw3D::g_liveCalloutAnimations);
        }
        ProbeVariant("close-only");
        ProbeVariant("byId");
        ProbeVariant("objects");
        ProbeVariant("objects+byId");
        uint held = Draw3D::g_liveCalloutAnimations;
        for (uint i = 1; i <= 10; i++) {
            yield();
            if (Draw3D::g_liveCalloutAnimations != held) {
                print("CALLOUT-ANIM-PROBE: changed after yield " + i + ": " + Draw3D::g_liveCalloutAnimations);
                return;
            }
        }
        print("CALLOUT-ANIM-PROBE: unchanged after 10 frames: " + held);
    }

    [Test]
    void Callout_AnimationReleasedWithObject(Tests::Context@ ctx) {
        uint baseline = Draw3D::g_liveCalloutAnimations;
        auto store = Draw3D::SceneStore();
        store.SetNow(0);
        auto req = SceneReq("fade", "'ttlSec':1,'objects':[{'id':'note','kind':'callout','text':'a','anchor':{'point':[0,0,0]}}]");
        auto patch = SceneReq("fade", "'ops':[{'op':'patch','id':'note','set':{'color':'bad'}}]");
        auto close = SceneReq("fade");
        for (uint i = 0; i < 100; i++) {
            OkOut(store.Create("mcp", req), "create");
            OkOut(store.Apply("mcp", patch), "patch");
            if (Draw3D::g_liveCalloutAnimations != baseline + 1) throw("patch must retain exactly one animation");
            OkOut(store.Close("mcp", close), "close");
            if (Draw3D::g_liveCalloutAnimations != baseline) throw("closed callout retained its animation at iteration " + i);
        }
        OkOut(store.Create("mcp", req), "create before removal");
        OkOut(store.Apply("mcp", SceneReq("fade", "'ops':[{'op':'remove','id':'note'}]")), "remove");
        if (Draw3D::g_liveCalloutAnimations != baseline) throw("removed callout retained its animation");
        OkOut(store.Close("mcp", close), "close empty scene");
        OkOut(store.Create("mcp", req), "create before TTL expiry");
        store.Tick(1000, 0);
        if (Draw3D::g_liveCalloutAnimations != baseline) throw("expired callout retained its animation");
        OkOut(store.Create("mcp", req), "create before map change");
        store.OnEpoch(1);
        if (Draw3D::g_liveCalloutAnimations != baseline) throw("epoch-cleared callout retained its animation");
    }
}
#endif
