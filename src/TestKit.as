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
