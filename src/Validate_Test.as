#if DEV
namespace Tests {
    void ExpectValidationError(Draw3D::V@ v, const string &in code, const string &in path) {
        if (v.ok() || v.err is null) throw("Expected " + code + " at " + path);
        if (v.err.code != code || v.err.path != path)
            throw("Expected " + code + " at " + path + ", got " + v.err.code + " at " + v.err.path);
    }

    [Test]
    void Num_OutOfRangeRecordsPath(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"r\":5}");
        auto v = Draw3D::V(obj);
        if (v.Num(obj, "r", 0.25f, 0, 1, "obj") != 0.25f) throw("Expected number fallback");
        ExpectValidationError(v, "bad_value", "obj.r");
    }

    [Test]
    void Num_DistinguishesMissingFromWrongType(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"n\":0.75,\"r\":null}");
        auto v = Draw3D::V(obj);
        if (v.Num(obj, "n", 0.25f, 0, 1, "") != 0.75f) throw("Expected supplied number");
        if (v.Num(obj, "missing", 0.25f, 0, 1, "") != 0.25f || !v.ok()) throw("Expected default without error");
        v.Num(obj, "r", 0.25f, 0, 1, "");
        ExpectValidationError(v, "bad_value", "r");
    }

    [Test]
    void Num_BoundsAtFloatPrecision(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"near\":1.00000001,\"over\":1.001,\"min\":0.05}");
        auto v = Draw3D::V(obj);
        AssertNear(v.Num(obj, "near", 0, 0, 1, ""), 1.0f, 0, "Value rounds to the upper bound");
        if (!v.ok()) throw("Expected no error when the value rounds to the bound");
        AssertNear(v.Num(obj, "min", 0, 0.05f, 1, ""), 0.05f, 0, "Inclusive decimal minimum");
        if (!v.ok()) throw("Expected no error at the decimal minimum");
        v.Num(obj, "over", 0, 0, 1, "");
        ExpectValidationError(v, "bad_value", "over");
    }

    [Test]
    void Bool_DoesNotCoerce(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"enabled\":false,\"wrong\":1}");
        auto v = Draw3D::V(obj);
        if (v.Bool(obj, "enabled", true, "") || !v.Bool(obj, "missing", true, "") || !v.ok())
            throw("Expected supplied boolean, or default when missing");
        if (v.Bool(obj, "wrong", false, "")) throw("Expected boolean fallback");
        ExpectValidationError(v, "bad_value", "wrong");
    }

    [Test]
    void Enum_RequiresAllowedString(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"mode\":\"reduced\",\"wrong\":\"Reduced\"}");
        const array<string> allowed = {"normal", "reduced"};
        auto v = Draw3D::V(obj);
        if (v.Enum(obj, "mode", allowed, "normal", "") != "reduced"
            || v.Enum(obj, "missing", allowed, "normal", "") != "normal" || !v.ok())
            throw("Expected supplied enum, or default when missing");
        if (v.Enum(obj, "wrong", allowed, "normal", "") != "normal") throw("Expected enum fallback");
        ExpectValidationError(v, "bad_value", "wrong");
    }

    [Test]
    void Id_RejectsLeadingDot(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"id\":\".ball\"}");
        auto v = Draw3D::V(obj);
        if (v.Id(obj, "id", "obj") != "") throw("Expected empty ID fallback");
        ExpectValidationError(v, "bad_value", "obj.id");
    }

    [Test]
    void Id_EnforcesLengthAndAlphabet(Tests::Context@ ctx) {
        auto obj = Json::Object();
        string maxId = "0aZ_-.123456789012345678901234567890123456789012";
        obj["id"] = maxId;
        auto v = Draw3D::V(obj);
        if (maxId.Length != 48 || v.Id(obj, "id", "") != maxId || !v.ok()) throw("Expected a valid 48-character ID");
        const array<string> invalid = {"", maxId + "0", "a/b", "a b", "-a", "_a"};
        for (uint i = 0; i < invalid.Length; i++) {
            obj["id"] = invalid[i];
            @v = Draw3D::V(obj);
            v.Id(obj, "id", "");
            ExpectValidationError(v, "bad_value", "id");
        }
    }

    [Test]
    void NoUnknownKeys_NamesTheKey(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"id\":\"ball\",\"zzz\":1}");
        auto v = Draw3D::V(obj);
        const array<string> allowed = {"id"};
        v.NoUnknownKeys(obj, allowed, "obj");
        ExpectValidationError(v, "bad_request", "obj.zzz");
    }

    [Test]
    void Vec3_RejectsNonFinite(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"at\":[\"nan\",0,0]}");
        auto v = Draw3D::V(obj);
        v.Vec3(obj, "at", "obj", true);
        ExpectValidationError(v, "bad_value", "obj.at[0]");
    }

    [Test]
    void Vec3_RejectsNonFiniteNumber(Tests::Context@ ctx) {
        const array<string> values = {"inf", "-inf", "nan"};
        for (uint i = 0; i < values.Length; i++) {
            auto obj = Json::Parse("{\"at\":[0,0,0]}");
            double nonFinite = Text::ParseDouble(values[i]);
            obj["at"][1] = nonFinite;
            auto fixture = obj["at"][1];
            if (fixture.GetType() != Json::Type::Number) throw("Expected a JSON number fixture");
            float number = float(fixture);
            if (!Math::IsInf(number) && !Math::IsNaN(number)) throw("Expected a non-finite number fixture");
            auto v = Draw3D::V(obj);
            v.Vec3(obj, "at", "obj", true);
            ExpectValidationError(v, "bad_value", "obj.at[1]");
        }
    }

    [Test]
    void Vec3_RejectsOverCoordinateLimit(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"at\":[100001,0,0]}");
        auto v = Draw3D::V(obj);
        v.Vec3(obj, "at", "obj", true);
        ExpectValidationError(v, "bad_value", "obj.at[0]");
    }

    [Test]
    void Vec3_RequiresThreeComponents(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"short\":[1,2],\"long\":[1,2,3,4],\"valid\":[-100000,1.5,100000]}");
        auto v = Draw3D::V(obj);
        vec3 pos = v.Vec3(obj, "valid", "objects[2]", true);
        if (pos.x != -100000 || pos.y != 1.5f || pos.z != 100000 || !v.ok()) throw("Expected all three components");
        v.Vec3(obj, "short", "objects[2]", true);
        ExpectValidationError(v, "bad_value", "objects[2].short[2]");
        @v = Draw3D::V(obj);
        v.Vec3(obj, "long", "objects[2]", true);
        ExpectValidationError(v, "bad_value", "objects[2].long[3]");
    }

    [Test]
    void Vec3_OnlyRequiresPresentWhenRequested(Tests::Context@ ctx) {
        auto obj = Json::Object();
        auto v = Draw3D::V(obj);
        vec3 pos = v.Vec3(obj, "at", "", false);
        if (pos.LengthSquared() != 0 || !v.ok()) throw("Expected optional missing vector to default to zero");
        v.Vec3(obj, "at", "", true);
        ExpectValidationError(v, "bad_request", "at");
    }

    [Test]
    void V_KeepsFirstErrorAndDefaultsLaterReads(Tests::Context@ ctx) {
        auto obj = Json::Parse("{\"r\":5,\"enabled\":true,\"id\":\"ball\"}");
        auto v = Draw3D::V(obj);
        v.Num(obj, "r", 0, 0, 1, "obj");
        if (v.Bool(obj, "enabled", false, "obj") || v.Id(obj, "id", "obj") != "")
            throw("Expected later reads to return defaults");
        v.Vec3(obj, "missing", "obj", true);
        ExpectValidationError(v, "bad_value", "obj.r");
    }

    [Test]
    void V_RejectsNonObjectRoot(Tests::Context@ ctx) {
        auto v = Draw3D::V(Json::Array());
        ExpectValidationError(v, "bad_request", "");
    }

    // T17 (R77): schema 1 is rejected; this pack supports schema 2 only (06-exports.md).
    [Test]
    void Schema1_Rejected(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        const array<string> keys = {"scene", "layer", "objects", "schema"};
        auto v = store.Begin(Jq("{'scene':'a','layer':'overlay','schema':1}"), keys);
        ExpectValidationError(v, "bad_request", "schema");
        if (v.err.hint.Contains("schema 2") == false) throw("Expected the hint to name schema 2: " + v.err.hint);
        const array<string> schemaKey = {"schema"}; // Begin's keys come from the caller; CreateScene's list includes schema.
        @v = store.Begin(Jq("{'schema':3}"), schemaKey);
        ExpectValidationError(v, "bad_request", "schema");
        @v = store.Begin(Jq("{'schema':1.5}"), schemaKey);
        ExpectValidationError(v, "bad_value", "schema");
        @v = store.Begin(Jq("{'schema':2}"), schemaKey);
        if (!v.ok()) throw("schema 2 must be accepted, got " + v.err.code + " at " + v.err.path);
        ExpectErr(store.Create("mcp", Jq("{'scene':'old','layer':'overlay','schema':1}")), "bad_request", "schema",
            "a create declaring schema 1");
    }
}
#endif
