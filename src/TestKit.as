#if DEV
// Adapted from tm-mcp-pack-visual/src/TestKit.as. Openplanet's own [Test]
// runner supplies a context; the DEV driver passes null. Test bodies must
// ignore the context and throw on assertion failures.
namespace Tests {
    funcdef void TestFn(Tests::Context@ ctx);

    class TestEntry {
        string name;
        TestFn@ fn;
        TestEntry(const string &in name, TestFn@ fn) {
            this.name = name;
            @this.fn = fn;
        }
    }

    TestEntry@[] g_registry;

    void Reg(const string &in name, TestFn@ fn) {
        g_registry.InsertLast(TestEntry(name, fn));
    }

    void RegisterAll() {
        if (g_registry.Length > 0) return;
        Reg("Err_HasCodeAndPath", Err_HasCodeAndPath);
        Reg("ParseColor_Named", ParseColor_Named);
        Reg("ParseColor_HexAlpha", ParseColor_HexAlpha);
        Reg("ParseColor_RejectsBad", ParseColor_RejectsBad);
        Reg("SrgbToLinear_Endpoints", SrgbToLinear_Endpoints);
        Reg("ParseColor_Palette", ParseColor_Palette);
        Reg("ColorName_OnlyPairedDefaults", ColorName_OnlyPairedDefaults);
        Reg("Num_OutOfRangeRecordsPath", Num_OutOfRangeRecordsPath);
        Reg("Num_DistinguishesMissingFromWrongType", Num_DistinguishesMissingFromWrongType);
        Reg("Num_BoundsAtFloatPrecision", Num_BoundsAtFloatPrecision);
        Reg("Bool_DoesNotCoerce", Bool_DoesNotCoerce);
        Reg("Enum_RequiresAllowedString", Enum_RequiresAllowedString);
        Reg("Id_RejectsLeadingDot", Id_RejectsLeadingDot);
        Reg("Id_EnforcesLengthAndAlphabet", Id_EnforcesLengthAndAlphabet);
        Reg("NoUnknownKeys_NamesTheKey", NoUnknownKeys_NamesTheKey);
        Reg("Vec3_RejectsNonFinite", Vec3_RejectsNonFinite);
        Reg("Vec3_RejectsNonFiniteNumber", Vec3_RejectsNonFiniteNumber);
        Reg("Vec3_RejectsOverCoordinateLimit", Vec3_RejectsOverCoordinateLimit);
        Reg("Vec3_RequiresThreeComponents", Vec3_RequiresThreeComponents);
        Reg("Vec3_OnlyRequiresPresentWhenRequested", Vec3_OnlyRequiresPresentWhenRequested);
        Reg("V_KeepsFirstErrorAndDefaultsLaterReads", V_KeepsFirstErrorAndDefaultsLaterReads);
        Reg("V_RejectsNonObjectRoot", V_RejectsNonObjectRoot);
    }

    Json::Value@ RunAll() {
        RegisterAll();
        const string suite = "tm-mcp-pack-3d";
        auto results = Json::Array();
        int passed = 0;
        int failed = 0;
        print("SELFCHECK BEGIN: " + suite + ", " + g_registry.Length + " registered");
        for (uint i = 0; i < g_registry.Length; i++) {
            auto entry = g_registry[i];
            auto row = Json::Object();
            row["name"] = entry.name;
            try {
                entry.fn(null);
                passed++;
                row["passed"] = true;
                print("SELFCHECK PASS: " + suite + " / " + entry.name);
            } catch {
                string error = getExceptionInfo();
                failed++;
                row["passed"] = false;
                row["error"] = error;
                warn("SELFCHECK FAIL: " + suite + " / " + entry.name + ": " + error);
            }
            results.Add(row);
        }
        print("SELFCHECK SUITE: " + suite + ", " + passed + " passed, " + failed + " failed");
        auto result = Json::Object();
        result["passed"] = passed;
        result["failed"] = failed;
        result["results"] = results;
        return result;
    }
}
#endif
