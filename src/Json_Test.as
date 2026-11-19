#if DEV
namespace Tests {
    [Test]
    void Err_HasCodeAndPath(Tests::Context@ ctx) {
        auto result = Draw3D::Err("bad_value", "x", "a.b", "h");
        if (string(result["code"]) != "bad_value") throw("Expected code bad_value");
        if (string(result["path"]) != "a.b") throw("Expected path a.b");
        if (bool(result["success"])) throw("Expected success false");
    }
}
#endif
