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
        bool FontReady() override { return true; }
        void Begin(Draw3D::CamSnap@ cam) override { saves++; depth++; }
        void End() override { restores++; depth--; }
        void Draw(Draw3D::CalloutObj@ o, Draw3D::CalloutAnim@ anim, Draw3D::EvalObj@ e,
                  Draw3D::CamSnap@ cam, bool label, bool leader, const vec3 &in weights) override {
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
}
#endif
