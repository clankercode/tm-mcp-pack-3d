#if DEV
namespace Tests {
    // In-memory PluginStorage for pointsRef: file name -> text. size is reported separately so the 4 MiB
    // cap can be tested without building 4 MiB.
    class FakePoints : Draw3D::PointsSource {
        dictionary files;
        dictionary sizes;
        uint reads;
        string failRead;  // this file's Read fails after Size succeeded (locked, or removed in between)
        void Put(const string &in file, const string &in text) { files.Set(file, text); sizes.Set(file, int64(text.Length)); }
        void Remove(const string &in file) { files.Delete(file); sizes.Delete(file); }
        int64 Size(const string &in file) override {
            int64 n;
            return sizes.Get(file, n) ? n : -1;
        }
        bool Read(const string &in file, string &out text) override {
            reads++;
            if (file == failRead) { text = ""; return false; }
            return files.Get(file, text);
        }
        string Folder() override { return "<fake>/PluginStorage/"; }
    }

    // A car_path.py-shaped file: {"draw": [{"points": [...]}, ...]} plus a bare-array file.
    FakePoints@ UseFakePoints() {
        auto f = FakePoints();
        f.Put("tm-mcp-pack-presentations/car-paths/a.json",
            "{\"log\":\"x\",\"draw\":[{\"id\":\"carPath0\",\"points\":[[0,0,0],[10,0,0],[10,0,10]]},"
            "{\"id\":\"carPath1\",\"points\":[[0,1,0],[5,1,0]]}],\"samples\":[]}");
        f.Put("bare.json", "[[0,0,0],[0,0,20]]");
        f.Put("bad.json", "{\"draw\": [");
        f.Put("obj.json", "{\"draw\":[{\"points\":{\"x\":1}}]}");
        f.Put("one.json", "[[0,0,0]]");
        f.Put("badpt.json", "[[0,0,0],[1,2],[3,3,3]]");
        f.Put("big.json", "[[0,0,0],[1,0,0]]");
        f.sizes.Set("big.json", int64(4 * 1024 * 1024 + 1));
        string many = "[";
        for (uint i = 0; i < 2049; i++) many += (i == 0 ? "" : ",") + "[" + i + ",0,0]";
        f.Put("many.json", many + "]");
        @Draw3D::g_pointsSource = f;
        return f;
    }

    void RestorePoints() { @Draw3D::g_pointsSource = Draw3D::StoragePoints(); }

    const string kRefA = "'pointsRef':{'file':'tm-mcp-pack-presentations/car-paths/a.json','at':'/draw/0/points'}";

    [Test]
    void PointsRef_LoadsAtPointerAndRoot(Tests::Context@ ctx) {
        auto f = UseFakePoints();
        try {
            auto p = cast<Draw3D::PathObj>(NormOk("{'id':'p','kind':'path'," + kRefA + "}"));
            if (p.points.Length != 3 || p.points[2].z != 10) throw("pointer /draw/0/points: " + p.points.Length + " points");
            if (p.geom is null || Math::Abs(p.geom.length - 20) > 1e-6) throw("geometry from the file");
            if (p.pointsCount != 3 || p.pointsBytes == 0 || p.pointsDigest.Length != 8) throw("pointsLoaded: " + p.pointsCount + " / " + p.pointsDigest);
            auto second = cast<Draw3D::PathObj>(NormOk("{'id':'q','kind':'path','pointsRef':{'file':'tm-mcp-pack-presentations/car-paths/a.json','at':'/draw/1/points'}}"));
            if (second.points.Length != 2 || second.points[0].y != 1) throw("pointer /draw/1/points");
            if (second.pointsDigest == p.pointsDigest) throw("different arrays must digest differently");
            auto bare = cast<Draw3D::PathObj>(NormOk("{'id':'r','kind':'path','pointsRef':{'file':'bare.json'}}"));
            if (bare.points.Length != 2 || bare.points[1].z != 20) throw("root array (at defaults to \"\")");
            // Canonical keeps the reference (so GetScene output can be sent back) and never inlines the points.
            array<string> defaulted;
            auto c = CanonOf(p, defaulted);
            if (c.HasKey("points") || !c.HasKey("pointsRef")) throw("canonical: " + Json::Write(c));
            if (string(c["pointsRef"]["at"]) != "/draw/0/points") throw("canonical at");
            auto cb = CanonOf(bare, defaulted);
            if (string(cb["pointsRef"]["at"]) != "" || defaulted.Find("pointsRef.at") < 0) throw("defaulted at: " + Text::Join(defaulted, ","));
            // Inline paths report no reference.
            auto inl = cast<Draw3D::PathObj>(NormOk("{'id':'i','kind':'path'," + kTwoPoints + "}"));
            if (inl.pointsCount != 0 || inl.pointsDigest.Length != 0) throw("inline paths have no pointsLoaded");
        } catch {
            string e = getExceptionInfo();
            RestorePoints();
            throw(e);
        }
        RestorePoints();
    }

    [Test]
    void PointsRef_Errors(Tests::Context@ ctx) {
        UseFakePoints();
        try {
            ExpectNormError("{'id':'p','kind':'path'," + kTwoPoints + "," + kRefA + "}", "bad_request", "o.pointsRef");
            ExpectNormError("{'id':'p','kind':'path'}", "bad_value", "o.points");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':'a.json'}", "bad_value", "o.pointsRef");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{}}", "bad_value", "o.pointsRef.file");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'a.json','extra':1}}", "bad_request", "o.pointsRef.extra");
            const array<string> badNames = {"../x.json", "a/../b.json", "/abs.json", "C:/x.json", "a//b.json", "a.txt",
                "a\\\\b.json", "a b.json", "", "./a.json", "dir./a.json", "nul.json", "a/CON.json", "Com1.json",
                "lpt9.x.json", "aux/a.json"};
            for (uint i = 0; i < badNames.Length; i++)
                ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'" + badNames[i] + "'}}", "bad_value", "o.pointsRef.file");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'missing.json'}}", "bad_reference", "o.pointsRef.file");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'big.json'}}", "limit_file", "o.pointsRef.file");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'bad.json'}}", "bad_value", "o.pointsRef.file");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'bare.json','at':'/draw/0'}}", "bad_value", "o.pointsRef.at");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'bare.json','at':'draw'}}", "bad_value", "o.pointsRef.at");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'obj.json','at':'/draw/0/points'}}", "bad_value", "o.pointsRef.at");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'tm-mcp-pack-presentations/car-paths/a.json','at':'/draw/9/points'}}",
                "bad_value", "o.pointsRef.at");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'one.json'}}", "bad_value", "o.pointsRef.at");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'many.json'}}", "limit_points", "o.pointsRef.at");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'badpt.json'}}", "bad_value", "o.pointsRef.at[1][2]");
            // 256 characters is the longest name; 257 is refused.
            string longDir = "";
            while (longDir.Length < 251) longDir += "d";
            string name256 = longDir.SubStr(0, 251) + ".json";
            if (name256.Length != 256) throw("setup: a 256-character name, got " + name256.Length);
            auto f = cast<FakePoints>(Draw3D::g_pointsSource);
            f.Put(name256, "[[0,0,0],[1,0,0]]");
            NormOk("{'id':'p','kind':'path','pointsRef':{'file':'" + name256 + "'}}");
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'x" + name256 + "'}}", "bad_value", "o.pointsRef.file");
            // Size succeeded but the read failed (locked, or removed in between).
            f.failRead = "bare.json";
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'bare.json'}}", "bad_reference", "o.pointsRef.file");
            f.failRead = "";
            // The file grew past the cap between Size and Read: the length is re-checked after the read.
            string grown = "[[0,0,0],[1,0,0]";
            while (grown.Length <= 4 * 1024 * 1024) grown += ",[1,0,0],[1,0,0],[1,0,0],[1,0,0],[1,0,0],[1,0,0],[1,0,0],[1,0,0]";
            f.files.Set("grown.json", grown + "]");
            f.sizes.Set("grown.json", int64(100));
            ExpectNormError("{'id':'p','kind':'path','pointsRef':{'file':'grown.json'}}", "limit_file", "o.pointsRef.file");
            // JSON pointer escapes: ~1 is '/', ~0 is '~'.
            f.Put("esc.json", "{\"a/b\":{\"~k\":[[0,0,0],[3,0,0]]}}");
            auto p = cast<Draw3D::PathObj>(NormOk("{'id':'p','kind':'path','pointsRef':{'file':'esc.json','at':'/a~1b/~0k'}}"));
            if (p.points.Length != 2) throw("escaped pointer");
        } catch {
            string e = getExceptionInfo();
            RestorePoints();
            throw(e);
        }
        RestorePoints();
    }

    [Test]
    void PointsRef_SceneInspectSample(Tests::Context@ ctx) {
        auto f = UseFakePoints();
        try {
            auto store = Draw3D::SceneStore();
            OkOut(store.Create("mcp", CreateReq("s", "'objects':[{'id':'car','kind':'path'," + kRefA + "}]")), "create with a ref");
            // A snapshot: editing the file does not change the committed scene.
            f.Put("tm-mcp-pack-presentations/car-paths/a.json", "{\"draw\":[{\"points\":[[0,0,0],[1,0,0]]}]}");
            auto car = cast<Draw3D::PathObj>(store.scenes[0].Find("car"));
            if (car.points.Length != 3) throw("the committed scene must keep the points it read");
            auto res = Draw3D::InspectWith(store.scenes[0], null, null, DemoCam(), null, 0);
            auto o = res["objects"][0];
            if (!o.HasKey("pointsLoaded") || int(o["pointsLoaded"]["count"]) != 3 || string(o["pointsLoaded"]["fnv1a"]).Length != 8
                || !o.HasKey("pointsRef") || string(o["pointsRef"]["file"]) != "tm-mcp-pack-presentations/car-paths/a.json")
                throw("Inspect: " + Json::Write(o));
            // GetScene output round-trips: re-sending the scene's own canonical objects gives the same points.
            auto got = OkOut(store.Get("mcp", Jq("{'scene':'s'}")), "get scene");
            auto again = Draw3D::SceneStore();
            f.Put("tm-mcp-pack-presentations/car-paths/a.json",
                "{\"draw\":[{\"points\":[[0,0,0],[10,0,0],[10,0,10]]}]}");
            OkOut(again.Create("mcp", CreateReq("s", "'objects':" + Json::Write(got["objects"]))), "re-send GetScene objects");
            auto back = cast<Draw3D::PathObj>(again.scenes[0].Find("car"));
            if (back.points.Length != 3 || back.pointsDigest != car.pointsDigest) throw("GetScene round trip: " + back.points.Length + " / " + back.pointsDigest);
            // A patch of any field re-normalizes the object, so it re-reads the file (spec: not file-independent).
            f.Put("tm-mcp-pack-presentations/car-paths/a.json", "{\"draw\":[{\"points\":[[0,0,0],[2,0,0]]}]}");
            OkOut(store.Apply("mcp", SceneReq("s", "'ops':[{'op':'patch','id':'car','set':{'stroke.widthPx':7}}]")), "patch re-reads");
            if (cast<Draw3D::PathObj>(store.scenes[0].Find("car")).points.Length != 2) throw("a patch must re-read the file");
            // Once the file is gone, even a style-only patch fails, and the scene keeps its last points.
            f.Remove("tm-mcp-pack-presentations/car-paths/a.json");
            ExpectErr(store.Apply("mcp", SceneReq("s", "'ops':[{'op':'patch','id':'car','set':{'stroke.widthPx':8}}]")),
                "bad_reference", "ops[0].set.pointsRef.file", "patch after the file is removed");
            if (cast<Draw3D::PathObj>(store.scenes[0].Find("car")).points.Length != 2) throw("a rejected patch changes nothing");
            // A rejected request reads the file but changes nothing.
            ExpectErr(store.Create("mcp", CreateReq("t", "'objects':[{'id':'x','kind':'path','pointsRef':{'file':'missing.json'}}]")),
                "bad_reference", "objects[0].pointsRef.file", "missing file");
            if (store.scenes.Length != 1) throw("a rejected create must not add a scene");
            // SamplePath's inline form takes a ref in place of points.
            auto s = OkOut(Draw3D::SamplePathTool("mcp", Jq("{'pointsRef':{'file':'bare.json'},'at':[0.5]}")), "sample a ref");
            AssertNear(float(s["lengthM"]), 20, 1e-6f, "sampled length");
            ExpectErr(Draw3D::SamplePathTool("mcp", Jq("{'pointsRef':{'file':'bare.json'},'points':[[0,0,0],[1,0,0]],'count':2}")),
                "bad_request", "pointsRef", "both points and pointsRef");
        } catch {
            string e = getExceptionInfo();
            RestorePoints();
            throw(e);
        }
        RestorePoints();
    }

    // The real source: a file this plugin writes into its own PluginStorage folder, named relative to PluginStorage.
    [Test]
    void PointsRef_StorageRoundTrip(Tests::Context@ ctx) {
        string rel = "tm-mcp-pack-3d/selftest/points-ref.json";
        string abs = IO::FromStorageFolder("selftest/points-ref.json");
        auto src = Draw3D::StoragePoints();
        if (src.Folder() + rel != abs.Replace("\\", "/"))
            throw("PluginStorage root: " + src.Folder() + rel + " vs " + abs);
        MemoryBuffer mb;
        mb.Write("[[1,2,3],[4,2,3],[4,2,9]]");
        if (!Draw3D::LiveNativeDllIo().StorageWriteAll(abs, mb)) throw("could not write " + abs);
        auto p = cast<Draw3D::PathObj>(NormOk("{'id':'p','kind':'path','pointsRef':{'file':'" + rel + "'}}"));
        if (p.points.Length != 3 || p.points[2].z != 9) throw("read back " + p.points.Length + " points");
    }
}
#endif
