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
}
#endif
