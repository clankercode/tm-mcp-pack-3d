#if DEV
namespace Tests {
    Json::Value@ RingObjects(uint count, const string &in prefix = "r") {
        auto objects = Json::Array();
        for (uint i = 0; i < count; i++) {
            auto o = Jq("{'kind':'ring','center':[0,0,0]}");
            o["id"] = prefix + i;
            objects.Add(o);
        }
        return objects;
    }

    Json::Value@ PathWithPoints(uint count) {
        auto points = Json::Array();
        for (uint i = 0; i < count; i++) {
            auto p = Json::Array();
            p.Add(Json::Value(float(i % 1000)));
            p.Add(Json::Value(float(i / 1000)));
            p.Add(Json::Value(0));
            points.Add(p);
        }
        auto o = Jq("{'id':'p','kind':'path'}");
        o["points"] = points;
        return o;
    }

    [Test]
    void Limits_ExactBoundaries(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        auto req = CreateReq("big");
        req["objects"] = RingObjects(512);
        auto res = OkOut(store.Create("mcp", req), "512 objects");
        if (int(res["objectCount"]) != 512) throw("Expected 512 objects");
        auto apply = SceneReq("big", "'ops':[{'op':'put','object':{'id':'one-more','kind':'ring','center':[0,0,0]}}]");
        ExpectErr(store.Apply("mcp", apply), "limit_objects", "ops", "513th object through ApplyScene");
        @req = CreateReq("bigger");
        req["objects"] = RingObjects(513);
        ExpectErr(store.Create("mcp", req), "limit_objects", "objects", "513 objects through CreateScene");
        if (Revision(store, "mcp", "big") != 1) throw("Expected the full scene unchanged");

        for (uint i = 1; i < 64; i++) OkOut(store.Create("mcp", CreateReq("s" + i)), "scene " + (i + 1));
        auto counts = store.Counts();
        if (int(counts["mcp"]) != 64) throw("Expected 64 mcp scenes, got " + Json::Write(counts));
        ExpectErr(store.Create("mcp", CreateReq("s64")), "limit_scenes", "scene", "65th scene for one owner");
        OkOut(store.Create("mcp", CreateReq("s1", "'replace':true")), "a replace at the limit");
        OkOut(store.Create("plugin:other", CreateReq("s64")), "another owner has its own budget");

        auto objects = Json::Array();
        objects.Add(PathWithPoints(2048));
        @req = CreateReq("points");
        req["objects"] = objects;
        OkOut(store.Create("plugin:other", req), "2048 points");
        @objects = Json::Array();
        objects.Add(PathWithPoints(2049));
        @req = CreateReq("points2");
        req["objects"] = objects;
        ExpectErr(store.Create("plugin:other", req), "limit_points", "objects[0].points", "2049 points");
    }

    [Test]
    void Limits_TotalBudgets(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        for (uint i = 0; i < 8; i++) {
            auto req = CreateReq("full" + i);
            req["objects"] = RingObjects(512);
            OkOut(store.Create("plugin:o" + i, req), "scene of 512 for owner " + i);
        }
        if (store.TotalObjects() != 4096) throw("Expected 4096 objects in total, got " + store.TotalObjects());
        auto req = CreateReq("extra", "'objects':[{'id':'x','kind':'ring','center':[0,0,0]}]");
        ExpectErr(store.Create("mcp", req), "limit_objects", "objects", "object 4097 in total");
        OkOut(store.Create("mcp", CreateReq("empty")), "an empty scene still fits");
        @req = CreateReq("full0", "'replace':true");
        req["objects"] = RingObjects(512);
        OkOut(store.Create("plugin:o0", req), "a replace does not count the old objects twice");

        store.ClearAll();
        for (uint owner = 0; owner < 4; owner++) {
            for (uint i = 0; i < 64; i++) OkOut(store.Create("plugin:o" + owner, CreateReq("s" + i)), "scene " + i + " for owner " + owner);
        }
        ExpectErr(store.Create("mcp", CreateReq("s257")), "limit_scenes", "scene", "scene 257 in total");
    }

    // {"p":"xxx..."} serialised to exactly `bytes` bytes (the 8 bytes of {"p":""} plus the filler).
    Json::Value@ SizedRequest(uint bytes) {
        auto r = Json::Object();
        r["p"] = Text::Repeat("x", int(bytes - 8));
        uint got = uint(Json::Write(r).Length);
        if (got != bytes) throw("Sized request is " + got + " bytes, wanted " + bytes);
        return r;
    }

    // T13 batch item 4: the limit is inclusive. Exactly 1 MiB reaches the handler; one byte more is
    // request_too_large at the Api entry (both MCP and the exports pass through it).
    [Test]
    void RequestLimit_ExactBoundary(Tests::Context@ ctx) {
        auto atLimit = SizedRequest(1048576);
        if (!Draw3D::RequestFits(atLimit)) throw("1048576 bytes must fit");
        auto echo = OkOut(Draw3D::Api::Guarded("mcp", "Probe", atLimit, EchoHandler, false), "exactly 1 MiB");
        if (string(echo["input"]["p"]).Length != 1048568) throw("The handler must see the whole 1 MiB input");
        auto over = SizedRequest(1048577);
        if (Draw3D::RequestFits(over)) throw("1048577 bytes must not fit");
        auto r = Draw3D::Api::Guarded("mcp", "Probe", over, EchoHandler, false);
        if (bool(r["success"]) || string(r["code"]) != "request_too_large" || string(r["error"]).IndexOf("1048577 bytes") < 0)
            throw("Expected request_too_large naming 1048577 bytes: " + Json::Write(r));
    }

    [Test]
    void RequestTooLarge(Tests::Context@ ctx) {
        if (Draw3D::kMaxRequestBytes != 1048576) throw("Expected a 1 MiB request limit");
        auto store = Draw3D::SceneStore();
        auto req = SceneReq("huge");
        auto objects = Json::Array();
        auto callout = Jq("{'id':'c','kind':'callout','anchor':{'point':[0,0,0]}}");
        string text = Text::Repeat("x", 250);
        uint size = 0;
        for (uint i = 0; size <= Draw3D::kMaxRequestBytes; i++) {
            auto c = JClone(callout);
            c["id"] = "c" + i;
            c["text"] = text;
            objects.Add(c);
            size += 300;
        }
        req["objects"] = objects;
        uint bytes = uint(Json::Write(req).Length);
        if (bytes <= Draw3D::kMaxRequestBytes) throw("Fixture is only " + bytes + " bytes");
        ExpectErr(store.Create("mcp", req), "request_too_large", "", "over 1 MiB");
        ExpectNoScene(store, "mcp", "huge", "a too-large request creates nothing");
        if (!Draw3D::RequestFits(Jq("{'scene':'a'}")) || Draw3D::RequestFits(req)) throw("Expected RequestFits to match the size");
    }
}
#endif
