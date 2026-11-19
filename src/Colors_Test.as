#if DEV
namespace Tests {
    [Test]
    void ParseColor_Named(Tests::Context@ ctx) {
        bool ok;
        vec4 color = Draw3D::ParseColor("accent", ok);
        vec4 expected = vec4(1.0, 0.690, 0.125, 1);
        float tolerance = 1.0f / 255;
        if (!ok || Math::Abs(color.x - expected.x) > tolerance || Math::Abs(color.y - expected.y) > tolerance
            || Math::Abs(color.z - expected.z) > tolerance || color.w != expected.w)
            throw("Expected accent to be opaque #FFB020");
    }

    [Test]
    void ParseColor_HexAlpha(Tests::Context@ ctx) {
        bool ok;
        vec4 color = Draw3D::ParseColor("#FFB02080", ok);
        if (!ok || Math::Abs(color.w - 128.0f / 255) > 1e-6f) throw("Expected alpha 128/255");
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
    }

    [Test]
    void SrgbToLinear_Endpoints(Tests::Context@ ctx) {
        vec4 color = Draw3D::SrgbToLinear(vec4(0, 1, 0.5, 0.5));
        if (color.x != 0 || Math::Abs(color.y - 1) > 1e-6f || Math::Abs(color.z - 0.214f) > 1e-3f)
            throw("Expected 0, 1 and 0.214 in linear RGB");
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
            if (!ok || Math::Abs(color.x * 255 - rgb[i].x) > 1e-4f || Math::Abs(color.y * 255 - rgb[i].y) > 1e-4f
                || Math::Abs(color.z * 255 - rgb[i].z) > 1e-4f || color.w != 1)
                throw("Incorrect palette entry for " + names[i]);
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
