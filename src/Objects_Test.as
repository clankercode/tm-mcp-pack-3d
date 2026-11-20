#if DEV
namespace Tests {
    const string kTwoPoints = "'points':[[0,0,0],[10,0,0]]";

    Draw3D::Obj@ NormQ(const string &in q, Draw3D::V@ &out v) {
        auto obj = Jq(q);
        @v = Draw3D::V(obj);
        return Draw3D::NormalizeObject(obj, v, "o");
    }

    Draw3D::Obj@ NormOk(const string &in q) {
        Draw3D::V@ v;
        auto o = NormQ(q, v);
        if (o is null || !v.ok())
            throw("Expected a valid object, got " + (v.ok() ? "null" : v.err.code + " at " + v.err.path) + " for " + q);
        return o;
    }

    void ExpectNormError(const string &in q, const string &in code, const string &in path) {
        Draw3D::V@ v;
        if (NormQ(q, v) !is null) throw("Expected " + code + " at " + path + " for " + q);
        ExpectValidationError(v, code, path);
    }

    Json::Value@ CanonOf(Draw3D::Obj@ o, array<string> &out defaulted) {
        auto c = Draw3D::CanonicalJson(o, defaulted);
        if (c is null || c.GetType() != Json::Type::Object) throw("Expected a canonical object for " + o.id);
        return c;
    }

    void ExpectStaticDash(Json::Value@ dash, const string &in what) {
        if (dash is null || dash.GetType() != Json::Type::Object || dash.GetKeys().Length != 4 || !dash.HasKey("kind")
            || string(dash["kind"]) != "dash")
            throw(what + ": expected {kind:dash,onM:2,offM:1.5,speedMps:0}, got " + (dash is null ? "null" : Json::Write(dash)));
        AssertNear(float(dash["onM"]), 2, 0, what + ".onM");
        AssertNear(float(dash["offM"]), 1.5f, 0, what + ".offM");
        AssertNear(float(dash["speedMps"]), 0, 0, what + ".speedMps");
    }

    bool JsonEq(Json::Value@ a, Json::Value@ b) {
        if (a is null || b is null) return a is b;
        auto type = a.GetType();
        if (type != b.GetType()) return false;
        if (type == Json::Type::Object) {
            auto keys = a.GetKeys();
            if (keys.Length != b.GetKeys().Length) return false;
            for (uint i = 0; i < keys.Length; i++) {
                if (!b.HasKey(keys[i]) || !JsonEq(a[keys[i]], b[keys[i]])) return false;
            }
            return true;
        }
        if (type == Json::Type::Array) {
            if (a.Length != b.Length) return false;
            for (uint i = 0; i < a.Length; i++) {
                if (!JsonEq(a[int(i)], b[int(i)])) return false;
            }
            return true;
        }
        if (type == Json::Type::Number) return double(a) == double(b);
        if (type == Json::Type::String) return string(a) == string(b);
        if (type == Json::Type::Boolean) return bool(a) == bool(b);
        return true;
    }

    [Test]
    void Box_ExactlyOneForm(Tests::Context@ ctx) {
        NormOk("{'id':'b','kind':'box','min':[0,0,0],'max':[1,2,3]}");
        auto oriented = cast<Draw3D::BoxObj>(NormOk("{'id':'b','kind':'box','center':[0,0,0],'size':[1,2,3],'yawDeg':30}"));
        if (oriented is null || !oriented.oriented || oriented.yawDeg != 30) throw("Expected the oriented form with its yaw");
        ExpectNormError("{'id':'b','kind':'box','min':[0,0,0],'max':[1,1,1],'center':[0,0,0],'size':[1,1,1]}", "bad_value", "o.center");
        ExpectNormError("{'id':'b','kind':'box','min':[0,0,0],'max':[1,1,1],'yawDeg':10}", "bad_value", "o.yawDeg");
        ExpectNormError("{'id':'b','kind':'box'}", "bad_value", "o");
        ExpectNormError("{'id':'b','kind':'box','min':[0,0,0]}", "bad_value", "o.max");
        ExpectNormError("{'id':'b','kind':'box','size':[1,1,1]}", "bad_value", "o.center");
        ExpectNormError("{'id':'b','kind':'box','min':[0,0,0],'max':[1,0,1]}", "degenerate_geometry", "o.max");
    }

    // T13 batch item 1: a zero size is degenerate_geometry, reported before the range check.
    [Test]
    void ZeroSize_IsDegenerate(Tests::Context@ ctx) {
        ExpectNormError("{'id':'s','kind':'sphere','center':[0,0,0],'radiusM':0}", "degenerate_geometry", "o.radiusM");
        ExpectNormError("{'id':'r','kind':'ring','center':[0,0,0],'radiusM':0}", "degenerate_geometry", "o.radiusM");
        ExpectNormError("{'id':'p','kind':'path'," + kTwoPoints + ",'stroke':{'style':'tube','diameterM':0}}",
            "degenerate_geometry", "o.stroke.diameterM");
        // Non-zero values outside the range stay bad_value.
        ExpectNormError("{'id':'s','kind':'sphere','center':[0,0,0],'radiusM':0.01}", "bad_value", "o.radiusM");
        ExpectNormError("{'id':'s','kind':'sphere','center':[0,0,0],'radiusM':-1}", "bad_value", "o.radiusM");
        ExpectNormError("{'id':'p','kind':'path'," + kTwoPoints + ",'stroke':{'style':'tube','diameterM':0.01}}",
            "bad_value", "o.stroke.diameterM");
    }

    [Test]
    void Path_ChevronOnTubeRejected(Tests::Context@ ctx) {
        ExpectNormError("{'id':'p','kind':'path'," + kTwoPoints + ",'stroke':{'style':'tube'},'dash':{'kind':'chevron'}}",
            "bad_value", "o.dash.kind");
        NormOk("{'id':'p','kind':'path'," + kTwoPoints + ",'stroke':{'style':'tube'},'dash':{'kind':'dash'}}");
        NormOk("{'id':'p','kind':'path'," + kTwoPoints + ",'dash':{'kind':'chevron'}}");
    }

    [Test]
    void Sphere_ExactlyOneOfCenterFollowAnchor(Tests::Context@ ctx) {
        NormOk("{'id':'s','kind':'sphere','center':[0,0,0]}");
        NormOk("{'id':'s','kind':'sphere','anchor':{'point':[0,1,0]}}");
        auto s = cast<Draw3D::SphereObj>(NormOk("{'id':'s','kind':'sphere','follow':{'path':'route'}}"));
        if (s.follow is null || s.follow.bySpeed || s.follow.durationSec != 4 || s.follow.loop != "loop" || s.follow.ease != "linear")
            throw("Expected follow defaults: durationSec 4, loop, linear");
        @s = cast<Draw3D::SphereObj>(NormOk("{'id':'s','kind':'sphere','follow':{'path':'route','loop':'once','speedMps':5}}"));
        if (!s.follow.bySpeed || s.follow.speedMps != 5 || s.follow.ease != "inOut") throw("Expected speedMps and inOut for once");
        ExpectNormError("{'id':'s','kind':'sphere'}", "bad_value", "o");
        ExpectNormError("{'id':'s','kind':'sphere','center':[0,0,0],'follow':{'path':'route'}}", "bad_value", "o.follow");
        ExpectNormError("{'id':'s','kind':'sphere','center':[0,0,0],'anchor':{'point':[0,1,0]}}", "bad_value", "o.anchor");
        ExpectNormError("{'id':'s','kind':'sphere','follow':{'path':'route'},'anchor':{'point':[0,1,0]}}", "bad_value", "o.anchor");
        ExpectNormError("{'id':'s','kind':'sphere','follow':{'path':'route','durationSec':2,'speedMps':5}}",
            "bad_value", "o.follow.speedMps");
    }

    [Test]
    void Bad_PathDefaultsToStaticDash(Tests::Context@ ctx) {
        auto o = NormOk("{'id':'p','kind':'path','color':'bad'," + kTwoPoints + "}");
        array<string> defaulted;
        auto c = CanonOf(o, defaulted);
        ExpectStaticDash(c["dash"], "path dash");
        if (defaulted.Find("dash") < 0) throw("Expected dash in defaulted, got " + Text::Join(defaulted, ","));
        auto p = cast<Draw3D::PathObj>(o);
        if (p.dash is null || p.dash.kind != "dash" || p.dash.speedMps != 0) throw("Expected a static typed dash");

        auto b = NormOk("{'id':'b','kind':'box','color':'bad','min':[0,0,0],'max':[1,1,1],'outline':{'widthPx':3}}");
        c = CanonOf(b, defaulted);
        ExpectStaticDash(c["outline"]["dash"], "box outline.dash");
        if (defaulted.Find("outline.dash") < 0) throw("Expected outline.dash in defaulted, got " + Text::Join(defaulted, ","));

        auto hex = cast<Draw3D::PathObj>(NormOk("{'id':'p','kind':'path','color':'#FF5470'," + kTwoPoints + "}"));
        if (hex.dash !is null) throw("Expected a solid path for a hex colour; only the name 'bad' pairs a dash");
    }

    [Test]
    void Focus_WidthIs1_5x(Tests::Context@ ctx) {
        auto p = cast<Draw3D::PathObj>(NormOk("{'id':'p','kind':'path','color':'focus'," + kTwoPoints + "}"));
        AssertNear(p.widthPx, 6, 0, "focus path widthPx");
        AssertNear(p.haloWidthPx, 10, 0, "focus halo width");
        array<string> defaulted;
        auto canon = CanonOf(p, defaulted);
        AssertNear(float(canon["stroke"]["widthPx"]), 6, 0, "canonical stroke.widthPx");
        auto b = cast<Draw3D::BoxObj>(NormOk("{'id':'b','kind':'box','color':'focus','min':[0,0,0],'max':[1,1,1]}"));
        AssertNear(b.outlineWidthPx, 3.75f, 0, "focus box outline.widthPx");
        auto r = cast<Draw3D::RingObj>(NormOk("{'id':'r','kind':'ring','color':'focus','center':[0,0,0]}"));
        AssertNear(r.widthPx, 4.5f, 0, "focus ring widthPx");
        @p = cast<Draw3D::PathObj>(NormOk("{'id':'p','kind':'path','color':'focus'," + kTwoPoints + ",'stroke':{'widthPx':5}}"));
        AssertNear(p.widthPx, 5, 0, "explicit widthPx is kept");
    }

    [Test]
    void Neutral_RingWidthIs0_6x(Tests::Context@ ctx) {
        auto r = cast<Draw3D::RingObj>(NormOk("{'id':'r','kind':'ring','color':'neutral','center':[0,0,0]}"));
        AssertNear(r.widthPx, 1.8f, 1e-6f, "neutral ring widthPx");
        array<string> defaulted;
        auto canon = CanonOf(r, defaulted);
        AssertNear(float(canon["widthPx"]), 1.8f, 1e-6f, "canonical ring widthPx");
        auto p = cast<Draw3D::PathObj>(NormOk("{'id':'p','kind':'path','color':'neutral'," + kTwoPoints + "}"));
        AssertNear(p.widthPx, 2.4f, 1e-6f, "neutral path widthPx");
        auto b = cast<Draw3D::BoxObj>(NormOk("{'id':'b','kind':'box','color':'neutral','min':[0,0,0],'max':[1,1,1]}"));
        AssertNear(b.outlineWidthPx, 1.5f, 1e-6f, "neutral box outline.widthPx");
    }

    [Test]
    void Patch_BadToGood_ClearsDerivedDash(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", Jq("{'scene':'s','layer':'overlay','objects':[{'id':'p','kind':'path','color':'bad'," + kTwoPoints + "}]}")), "create");
        auto before = SceneObject(store, "mcp", "s", "p");
        ExpectStaticDash(before["dash"], "dash before the patch");
        OkOut(store.Apply("mcp", Jq("{'scene':'s','ops':[{'op':'patch','id':'p','set':{'color':'good'}}]}")), "patch");
        auto after = SceneObject(store, "mcp", "s", "p");
        auto dash = after["dash"];
        if (dash.GetType() != Json::Type::Boolean || bool(dash)) throw("Expected dash false after patching to good, got " + Json::Write(dash));
    }

    [Test]
    void Put_CanonicalKeepsDash(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", Jq("{'scene':'s','layer':'overlay','objects':[{'id':'p','kind':'path','color':'bad'," + kTwoPoints + "}]}")), "create");
        auto put = Jq("{'scene':'s','ops':[{'op':'put'}]}");
        put["ops"][0]["object"] = SceneObject(store, "mcp", "s", "p");
        OkOut(store.Apply("mcp", put), "put canonical");
        OkOut(store.Apply("mcp", Jq("{'scene':'s','ops':[{'op':'patch','id':'p','set':{'color':'good'}}]}")), "patch");
        auto after = SceneObject(store, "mcp", "s", "p");
        ExpectStaticDash(after["dash"], "dash after put and patch");
        auto g = GetQ(store, "mcp", "s");
        auto defaulted = g["defaultedById"]["p"];
        if (defaulted.Length != 0) throw("Expected no defaulted fields after a canonical put, got " + Json::Write(defaulted));
    }

    [Test]
    void Callout_SizeRange(Tests::Context@ ctx) {
        const string base = "{'id':'c','kind':'callout','anchor':{'point':[0,0,0]},'text':'Hi',";
        ExpectNormError(base + "'sizePx':13}", "bad_value", "o.sizePx");
        NormOk(base + "'sizePx':14}");
        NormOk(base + "'sizePx':40}");
        ExpectNormError(base + "'sizePx':41}", "bad_value", "o.sizePx");
    }

    // T17 (R77): object `visibility` is removed; occlusion is the scene's layer (spec 04 § Objects).
    [Test]
    void Visibility_Removed(Tests::Context@ ctx) {
        Draw3D::V@ v;
        if (NormQ("{'id':'s','kind':'sphere','center':[0,0,0],'visibility':'terrain'}", v) !is null)
            throw("Expected visibility to be rejected");
        if (v.err.code != "bad_request" || v.err.path != "o.visibility")
            throw("Expected bad_request at o.visibility, got " + v.err.code + " at " + v.err.path);
        if (!v.err.hint.Contains("layer")) throw("The hint must name the scene's layer: " + v.err.hint);
        ExpectNormError("{'id':'s','kind':'sphere','center':[0,0,0],'visibility':'always'}", "bad_request", "o.visibility");
    }

    [Test]
    void Canonical_RoundTripsThroughPut(Tests::Context@ ctx) {
        const array<string> inputs = {
            "{'id':'b','kind':'box','color':'bad','min':[0,0,0],'max':[1,1,1]}",
            "{'id':'b','kind':'box','color':'focus','center':[0,0,0],'size':[1,2,3],'fill':false}",
            "{'id':'p','kind':'path','smooth':'catmull','points':[[0,0,0],[5,1,0],[10,0,3]],'endCap':'arrow','reveal':{'durationSec':3}}",
            "{'id':'p','kind':'path'," + kTwoPoints + ",'stroke':{'style':'tube'},'dash':{'speedMps':1}}",
            "{'id':'s','kind':'sphere','follow':{'path':'route','loop':'pingpong'}}",
            "{'id':'s','kind':'sphere','anchor':{'car':'viewed'}}",
            "{'id':'r','kind':'ring','anchor':{'object':'s','at':{'t':0.5}},'pulse':true}",
            "{'id':'c','kind':'callout','anchor':{'object':'p','at':'end'},'text':'Line one','target':{'screen':[0.72,0.18]}}"
        };
        for (uint i = 0; i < inputs.Length; i++) {
            array<string> first, second;
            auto c1 = CanonOf(NormOk(inputs[i]), first);
            if (first.IsEmpty()) throw("Expected defaulted fields for " + inputs[i]);
            Draw3D::V@ v = Draw3D::V(c1);
            auto again = Draw3D::NormalizeObject(c1, v, "o");
            if (again is null) throw("Canonical object rejected: " + v.err.code + " at " + v.err.path + " in " + Json::Write(c1));
            auto c2 = CanonOf(again, second);
            if (!JsonEq(c1, c2)) throw("Round trip changed " + Json::Write(c1) + " into " + Json::Write(c2));
            if (!second.IsEmpty()) throw("Expected nothing defaulted after a canonical put, got " + Text::Join(second, ","));
        }
    }
}
#endif
