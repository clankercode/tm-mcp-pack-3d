#if DEV
namespace Tests {
    void AssertNear(float actual, float expected, float tol, const string &in what) {
        if (!Math::IsNaN(actual) && !Math::IsInf(actual) && Math::Abs(actual - expected) <= tol) return;
        throw(what + ": expected " + expected + ", got " + actual);
    }

    // Relative tolerance for float32 results computed along two paths (|a - e| <= rel * max(1, |e|)).
    void AssertNearRel(float actual, float expected, float rel, const string &in what) {
        AssertNear(actual, expected, rel * Math::Max(1.0f, Math::Abs(expected)), what);
    }

    // Live, a key assigned Json::Value() serialises as null but GetType() may not report Json::Type::Null
    // (Inspect_StatesAndCallouts / Project_ScreenAndBehind, T13 live round 1). Test nulls by their JSON.
    bool JIsNull(Json::Value@ v) {
        return v is null || v.GetType() == Json::Type::Null || Json::Write(v) == "null";
    }

    [Test]
    void ParseColor_Named(Tests::Context@ ctx) {
        bool ok;
        vec4 color = Draw3D::ParseColor("accent", ok);
        vec4 expected = vec4(1.0, 0.690, 0.125, 1);
        float tolerance = 1.0f / 255;
        if (!ok || color.w != expected.w) throw("Expected accent to be opaque #FFB020");
        AssertNear(color.x, expected.x, tolerance, "accent red");
        AssertNear(color.y, expected.y, tolerance, "accent green");
        AssertNear(color.z, expected.z, tolerance, "accent blue");
    }

    [Test]
    void ParseColor_HexAlpha(Tests::Context@ ctx) {
        bool ok;
        vec4 color = Draw3D::ParseColor("#FFB02080", ok);
        if (!ok) throw("Expected valid eight-digit hex");
        AssertNear(color.w, 128.0f / 255, 1e-6f, "hex alpha");
        color = Draw3D::ParseColor("#ffb020", ok);
        if (!ok || color.x != 1 || color.w != 1) throw("Expected lowercase hex to be accepted with opaque alpha");
    }

    [Test]
    void ParseColor_RejectsBad(Tests::Context@ ctx) {
        bool ok;
        Draw3D::ParseColor("#FFB020", ok);
        if (!ok) throw("Expected valid hex before rejection checks");
        Draw3D::ParseColor("#12", ok);
        if (ok) throw("Expected short hex to be rejected");
        Draw3D::ParseColor("#FFB02G", ok);
        if (ok) throw("Expected invalid hex digits to be rejected");
        Draw3D::ParseColor("FFB020", ok);
        if (ok) throw("Expected hex without # to be rejected");
        Draw3D::ParseColor("XFFB020", ok);
        if (ok) throw("Expected a non-# prefix to be rejected even at the right length");
    }

    [Test]
    void SrgbToLinear_Endpoints(Tests::Context@ ctx) {
        vec4 color = Draw3D::SrgbToLinear(vec4(0, 1, 0.5, 0.5));
        AssertNear(color.x, 0, 0, "linear black");
        AssertNear(color.y, 1, 1e-6f, "linear white");
        AssertNear(color.z, 0.214f, 1e-3f, "linear mid-grey");
        if (color.w != 0.5f) throw("Expected alpha to stay unchanged");
    }

    [Test]
    void ParseColor_Palette(Tests::Context@ ctx) {
        const array<string> names = {"info", "good", "bad", "focus", "neutral"};
        const array<vec3> rgb = {vec3(60, 200, 255), vec3(54, 211, 153), vec3(255, 84, 112),
            vec3(232, 121, 249), vec3(242, 244, 248)};
        for (uint i = 0; i < names.Length; i++) {
            bool ok;
            vec4 color = Draw3D::ParseColor(names[i], ok);
            if (!ok || color.w != 1) throw("Expected an opaque palette entry for " + names[i]);
            AssertNear(color.x * 255, rgb[i].x, 1e-4f, names[i] + " red");
            AssertNear(color.y * 255, rgb[i].y, 1e-4f, names[i] + " green");
            AssertNear(color.z * 255, rgb[i].z, 1e-4f, names[i] + " blue");
        }
    }

    [Test]
    void ColorName_OnlyPairedDefaults(Tests::Context@ ctx) {
        if (Draw3D::ColorName("bad") != "bad" || Draw3D::ColorName("focus") != "focus"
            || Draw3D::ColorName("neutral") != "neutral") throw("Expected names with colour-paired defaults");
        if (Draw3D::ColorName("#FF5470") != "" || Draw3D::ColorName("good") != ""
            || Draw3D::ColorName("") != "") throw("Expected no colour-paired default");
    }
}
#endif
