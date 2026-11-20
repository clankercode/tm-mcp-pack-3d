#if DEV
namespace Tests {
    const string kBall = "{'id':'ball','kind':'sphere','center':[0,0,0]}";
    const string kRoute = "{'id':'route','kind':'path','points':[[0,0,0],[10,0,0]]}";
    const string kRoute2 = "{'id':'route2','kind':'path','points':[[0,0,5],[10,0,5]]}";

    // Test JSON uses single quotes so it can be written inline.
    Json::Value@ Jq(const string &in q) {
        auto r = Json::Parse(q.Replace("'", "\""));
        if (r is null || r.GetType() != Json::Type::Object) throw("Bad test JSON: " + q);
        return r;
    }

    Json::Value@ JClone(Json::Value@ v) {
        return Json::Parse(Json::Write(v));
    }

    Json::Value@ SceneReq(const string &in name, const string &in rest = "") {
        return Jq("{'scene':'" + name + "'" + (rest.Length > 0 ? "," + rest : "") + "}");
    }

    // Create requests carry the required layer (R77); an explicit 'layer' in rest wins.
    Json::Value@ CreateReq(const string &in name, const string &in rest = "") {
        string extra = rest;
        if (!extra.Contains("'layer'")) extra = "'layer':'overlay'" + (extra.Length > 0 ? "," + extra : "");
        return SceneReq(name, extra);
    }

    Json::Value@ OkOut(Json::Value@ r, const string &in what) {
        if (r is null || !r.HasKey("success") || !bool(r["success"]) || !r.HasKey("output"))
            throw(what + ": expected success, got " + (r is null ? "null" : Json::Write(r)));
        return JClone(r["output"]);
    }

    void ExpectErr(Json::Value@ r, const string &in code, const string &in path, const string &in what) {
        if (r is null || !r.HasKey("success") || bool(r["success"]) || !r.HasKey("code"))
            throw(what + ": expected " + code + ", got " + (r is null ? "null" : Json::Write(r)));
        string got = string(r["code"]);
        string gotPath = r.HasKey("path") ? string(r["path"]) : "";
        if (got != code || gotPath != path)
            throw(what + ": expected " + code + " at '" + path + "', got " + got + " at '" + gotPath + "': " + Json::Write(r));
    }

    Json::Value@ GetQ(Draw3D::SceneStore@ store, const string &in owner, const string &in name) {
        return OkOut(store.Get(owner, SceneReq(name)), "GetScene " + owner + "/" + name);
    }

    uint Revision(Draw3D::SceneStore@ store, const string &in owner, const string &in name) {
        auto g = GetQ(store, owner, name);
        return uint(int(g["revision"]));
    }

    string Ids(Draw3D::SceneStore@ store, const string &in owner, const string &in name) {
        auto g = GetQ(store, owner, name);
        auto objects = g["objects"];
        array<string> ids;
        for (uint i = 0; i < objects.Length; i++) ids.InsertLast(string(objects[int(i)]["id"]));
        return Text::Join(ids, ",");
    }

    Json::Value@ SceneObject(Draw3D::SceneStore@ store, const string &in owner, const string &in name, const string &in id) {
        auto g = GetQ(store, owner, name);
        auto objects = g["objects"];
        for (uint i = 0; i < objects.Length; i++) {
            if (string(objects[int(i)]["id"]) == id) return JClone(objects[int(i)]);
        }
        throw("No object " + id + " in " + name);
        return null;
    }

    void ExpectNoScene(Draw3D::SceneStore@ store, const string &in owner, const string &in name, const string &in what) {
        ExpectErr(store.Get(owner, SceneReq(name)), "no_such_scene", "scene", what);
    }

    bool HasWarning(Json::Value@ output, const string &in needle) {
        if (!output.HasKey("warnings")) return false;
        auto warnings = output["warnings"];
        for (uint i = 0; i < warnings.Length; i++) {
            if (string(warnings[int(i)]).Contains(needle)) return true;
        }
        return false;
    }

    [Test]
    void Create_DuplicateName_SceneExists(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        auto res = OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kBall + "]")), "first create");
        if (int(res["revision"]) != 1 || int(res["objectCount"]) != 1 || string(res["owner"]) != "mcp")
            throw("Unexpected create output " + Json::Write(res));
        if (!res.HasKey("render") || string(res["render"]["mode"]) != "vector" || !res.HasKey("motion"))
            throw("Expected render and motion in the write output: " + Json::Write(res));
        ExpectErr(store.Create("mcp", CreateReq("tour", "'objects':[" + kRoute + "]")), "scene_exists", "scene", "second create");
        if (Revision(store, "mcp", "tour") != 1 || Ids(store, "mcp", "tour") != "ball") throw("Expected the original scene to be untouched");
    }

    [Test]
    void Create_ReplaceTrue(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kBall + "]")), "first create");
        OkOut(store.Apply("mcp", SceneReq("tour", "'ops':[]")), "bump to revision 2");
        auto res = OkOut(store.Create("mcp", CreateReq("tour", "'replace':true,'objects':[" + kRoute + "]")), "replace");
        if (int(res["revision"]) != 3) throw("Expected a replace to continue the revision sequence, got " + Json::Write(res));
        if (Ids(store, "mcp", "tour") != "route") throw("Expected the replaced objects, got " + Ids(store, "mcp", "tour"));
        res = OkOut(store.Create("mcp", CreateReq("other", "'replace':true")), "replace:true without an existing scene");
        if (int(res["revision"]) != 1 || int(res["objectCount"]) != 0) throw("Expected a new empty scene at revision 1");
    }

    [Test]
    void Namespaces_AreIsolated(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kBall + "]")), "mcp create");
        ExpectNoScene(store, "plugin:a", "tour", "plugin GetScene");
        ExpectErr(store.Apply("plugin:a", SceneReq("tour", "'ops':[{'op':'remove','id':'ball'}]")), "no_such_scene", "scene", "plugin ApplyScene");
        ExpectErr(store.SetPlayback("plugin:a", SceneReq("tour", "'action':'pause'")), "no_such_scene", "scene", "plugin SetPlayback");
        auto closed = OkOut(store.Close("plugin:a", SceneReq("tour")), "plugin CloseScene");
        if (closed["closed"].Length != 0 || !HasWarning(closed, "no_such_scene")) throw("Expected nothing closed: " + Json::Write(closed));
        auto listed = OkOut(store.List("plugin:a", Json::Object()), "plugin ListScenes");
        if (listed["scenes"].Length != 0) throw("Expected no plugin scenes");
        OkOut(store.Create("plugin:a", CreateReq("tour", "'objects':[" + kRoute + "]")), "plugin create with the same name");
        if (Ids(store, "mcp", "tour") != "ball" || Ids(store, "plugin:a", "tour") != "route") throw("Expected two separate scenes");
        OkOut(store.Close("plugin:a", Jq("{'all':true}")), "plugin closes all");
        if (Ids(store, "mcp", "tour") != "ball") throw("Expected the mcp scene to survive");
        auto counts = store.Counts();
        if (!counts.HasKey("mcp") || int(counts["mcp"]) != 1 || counts.HasKey("plugin:a")) throw("Unexpected counts " + Json::Write(counts));
    }

    [Test]
    void ApplyScene_IsAtomic(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        store.Tick(1000, 0);
        OkOut(store.Create("mcp", CreateReq("tour", "'ttlSec':60,'objects':[" + kBall + "]")), "create");
        auto r = store.Apply("mcp", SceneReq("tour", "'ops':["
            "{'op':'put','object':{'id':'r1','kind':'ring','center':[0,0,0]}},"
            "{'op':'patch','id':'ball','set':{'color':'focus'}},"
            "{'op':'put','object':{'id':'big','kind':'sphere','center':[0,0,0],'radiusM':1000}}],"
            "'set':{'ttlSec':5,'visible':false}"));
        ExpectErr(r, "bad_value", "ops[2].object.radiusM", "third op");
        auto g = GetQ(store, "mcp", "tour");
        if (int(g["revision"]) != 1 || !bool(g["visible"]) || float(g["ttlRemainingSec"]) != 60)
            throw("Expected an unchanged scene, got " + Json::Write(g));
        if (Ids(store, "mcp", "tour") != "ball") throw("Expected unchanged objects, got " + Ids(store, "mcp", "tour"));
        auto ball = SceneObject(store, "mcp", "tour", "ball");
        if (string(ball["color"]) != "accent") throw("Expected the patch to be discarded");
    }

    [Test]
    void ApplyScene_RemoveWithRetargetSucceeds(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kRoute + "," + kRoute2 + ","
            "{'id':'ball','kind':'sphere','follow':{'path':'route'}},"
            "{'id':'note','kind':'callout','anchor':{'object':'ball'},'text':'Here'}]")), "create");
        auto res = OkOut(store.Apply("mcp", SceneReq("tour", "'expectRevision':1,'ops':["
            "{'op':'remove','id':'route'},{'op':'patch','id':'ball','set':{'follow.path':'route2'}}]")), "remove then retarget");
        if (int(res["revision"]) != 2 || int(res["objectCount"]) != 3) throw("Unexpected output " + Json::Write(res));
        auto ball = SceneObject(store, "mcp", "tour", "ball");
        if (string(ball["follow"]["path"]) != "route2" || Ids(store, "mcp", "tour") != "route2,ball,note")
            throw("Expected ball to follow route2, got " + Json::Write(ball));
        auto scene = store.Visible()[0];
        auto typed = cast<Draw3D::SphereObj>(scene.byId["ball"]);
        if (typed is null || typed.follow.path != "route2" || scene.byId.Exists("route") || scene.byId.GetSize() != 3)
            throw("Expected byId to hold the committed object handles");
        OkOut(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'put','object':" + kRoute + "},"
            "{'op':'patch','id':'ball','set':{'follow.path':'route'}},{'op':'remove','id':'route2'}]")), "retarget then remove");
        OkOut(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'remove','id':'route'},{'op':'removeWhere','kind':'sphere'},"
            "{'op':'remove','id':'note'}]")), "remove the whole chain");
        if (Revision(store, "mcp", "tour") != 4 || Ids(store, "mcp", "tour") != "") throw("Expected an empty scene at revision 4");
    }

    [Test]
    void ApplyScene_RemoveDependencyRejected(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kRoute + ","
            "{'id':'ball','kind':'sphere','follow':{'path':'route'}},"
            "{'id':'note','kind':'callout','anchor':{'object':'ball'},'text':'Here'}]")), "create");
        ExpectErr(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'remove','id':'route'}]")), "bad_reference", "ops[0].id", "remove followed path");
        ExpectErr(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'remove','id':'ball'}]")), "bad_reference", "ops[0].id", "remove anchor target");
        ExpectErr(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'removeWhere','kind':'path'}]")), "bad_reference", "ops[0].kind", "removeWhere");
        ExpectErr(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'put','object':{'id':'route','kind':'ring','center':[0,0,0]}}]")),
            "bad_reference", "ops[0].object.kind", "replace the path with a ring");
        if (Revision(store, "mcp", "tour") != 1 || Ids(store, "mcp", "tour") != "route,ball,note") throw("Expected an unchanged scene");
    }

    [Test]
    void References_CycleRejected(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        ExpectErr(store.Create("mcp", CreateReq("loop", "'objects':[{'id':'a','kind':'sphere','anchor':{'object':'b'}},"
            "{'id':'b','kind':'ring','anchor':{'object':'a'}}]")), "bad_reference", "objects[0].anchor.object", "a to b to a");
        ExpectNoScene(store, "mcp", "loop", "a rejected create makes no scene");
        ExpectErr(store.Create("mcp", CreateReq("self", "'objects':[{'id':'a','kind':'ring','anchor':{'object':'a'}}]")),
            "bad_reference", "objects[0].anchor.object", "self anchor");
        ExpectErr(store.Create("mcp", CreateReq("missing", "'objects':[{'id':'a','kind':'sphere','follow':{'path':'nope'}}]")),
            "bad_reference", "objects[0].follow.path", "missing follow target");
        ExpectErr(store.Create("mcp", CreateReq("kind", "'objects':[{'id':'r','kind':'ring','center':[0,0,0]},"
            "{'id':'a','kind':'sphere','follow':{'path':'r'}}]")), "bad_reference", "objects[1].follow.path", "follow a ring");
        ExpectErr(store.Create("mcp", CreateReq("at", "'objects':[" + kBall + ",{'id':'n','kind':'callout','anchor':{'object':'ball','at':'top'},'text':'x'}]")),
            "bad_reference", "objects[1].anchor.at", "top of a sphere");
        OkOut(store.Create("mcp", CreateReq("ok", "'objects':[" + kRoute + ",{'id':'n','kind':'callout','anchor':{'object':'route','at':{'t':0.5}},'text':'x'}]")),
            "{t} on a path");
    }

    [Test]
    void References_ChainOver4Rejected(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("chain", "'objects':[{'id':'s0','kind':'sphere','center':[0,0,0]},"
            "{'id':'r1','kind':'ring','anchor':{'object':'s0'}},{'id':'s2','kind':'sphere','anchor':{'object':'r1'}},"
            "{'id':'r3','kind':'ring','anchor':{'object':'s2'}},{'id':'s4','kind':'sphere','anchor':{'object':'r3'}}]")), "4 links");
        ExpectErr(store.Apply("mcp", SceneReq("chain", "'ops':[{'op':'put','object':{'id':'r5','kind':'ring','anchor':{'object':'s4'}}}]")),
            "bad_reference", "ops[0].object.anchor.object", "5 links");
        if (Revision(store, "mcp", "chain") != 1) throw("Expected the revision to stay at 1");
        OkOut(store.Create("mcp", CreateReq("follow", "'objects':[" + kRoute + ",{'id':'s1','kind':'sphere','follow':{'path':'route'}},"
            "{'id':'r2','kind':'ring','anchor':{'object':'s1'}},{'id':'s3','kind':'sphere','anchor':{'object':'r2'}},"
            "{'id':'c4','kind':'callout','anchor':{'object':'s3'},'text':'x'}]")), "4 links including a follow");
        ExpectErr(store.Apply("mcp", SceneReq("follow", "'ops':[{'op':'put','object':{'id':'c5','kind':'callout','anchor':{'object':'c4'},'text':'x'}}]")),
            "bad_reference", "ops[0].object.anchor.object", "5 links including a follow");
    }

    [Test]
    void ExpectRevision_Conflict(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kBall + "]")), "create");
        OkOut(store.Apply("mcp", SceneReq("tour", "'expectRevision':1,'set':{'fade':0}")), "matching revision");
        auto r = store.Apply("mcp", SceneReq("tour", "'expectRevision':1,'ops':[{'op':'remove','id':'ball'}]"));
        ExpectErr(r, "revision_conflict", "expectRevision", "stale ApplyScene");
        if (!r.HasKey("currentRevision") || int(r["currentRevision"]) != 2) throw("Expected currentRevision 2: " + Json::Write(r));
        ExpectErr(store.SetPlayback("mcp", SceneReq("tour", "'expectRevision':1,'action':'pause'")), "revision_conflict", "expectRevision", "stale SetPlayback");
        ExpectErr(store.Close("mcp", SceneReq("tour", "'expectRevision':3")), "revision_conflict", "expectRevision", "stale CloseScene");
        if (Revision(store, "mcp", "tour") != 2 || Ids(store, "mcp", "tour") != "ball") throw("Expected the scene unchanged at revision 2");
    }

    // schema, expectRevision and count are published as JSON numbers, so the pack rejects fractions itself.
    // T17 (R77): the pack supports schema 2 only; schema 1 is rejected with the migration hint.
    [Test]
    void IntegerFields_RejectFractions(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kBall + "],'schema':2")), "schema 2");
        ExpectErr(store.Create("mcp", CreateReq("frac", "'schema':1.5")), "bad_value", "schema", "fractional schema");
        ExpectErr(store.Create("mcp", CreateReq("old", "'schema':1")), "bad_request", "schema", "schema 1");
        ExpectErr(store.Apply("mcp", SceneReq("tour", "'expectRevision':1.5")), "bad_value", "expectRevision", "fractional revision");
        ExpectErr(Draw3D::SamplePathTool("mcp", Jq("{'points':[[0,0,0],[10,0,0]],'count':2.5}")), "bad_value", "count", "fractional count");
        if (Revision(store, "mcp", "tour") != 1) throw("Expected the scene unchanged at revision 1");
    }

    [Test]
    void CloseMissing_SucceedsWithWarning(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        auto res = OkOut(store.Close("mcp", SceneReq("nope")), "close missing");
        if (res["closed"].Length != 0 || res["warnings"].Length != 1 || string(res["warnings"][0]) != "no_such_scene")
            throw("Expected closed [] and warnings [no_such_scene], got " + Json::Write(res));
        OkOut(store.Create("mcp", CreateReq("a")), "create a");
        OkOut(store.Create("mcp", CreateReq("b")), "create b");
        OkOut(store.Create("plugin:x", CreateReq("a")), "create plugin a");
        @res = OkOut(store.Close("mcp", SceneReq("a")), "close a");
        if (res["closed"].Length != 1 || string(res["closed"][0]) != "a") throw("Expected closed [a]: " + Json::Write(res));
        ExpectNoScene(store, "mcp", "a", "closed scene");
        @res = OkOut(store.Close("mcp", Jq("{'all':true}")), "close all");
        if (res["closed"].Length != 1 || string(res["closed"][0]) != "b") throw("Expected closed [b]: " + Json::Write(res));
        GetQ(store, "plugin:x", "a");
        ExpectErr(store.Close("mcp", Json::Object()), "bad_request", "scene", "neither scene nor all");
        ExpectErr(store.Close("mcp", Jq("{'scene':'a','all':true}")), "bad_value", "all", "both scene and all");
    }

    [Test]
    void Ttl_Expires(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        store.Tick(1000, 0);
        OkOut(store.Create("mcp", CreateReq("short", "'ttlSec':2")), "create");
        OkOut(store.Create("mcp", CreateReq("paused", "'ttlSec':1,'startPaused':true")), "create paused");
        auto g = GetQ(store, "mcp", "short");
        if (float(g["ttlRemainingSec"]) != 2) throw("Expected 2 s remaining, got " + Json::Write(g));
        store.Tick(1999, 0.999);
        GetQ(store, "mcp", "paused");
        store.Tick(2000, 0.001);
        GetQ(store, "mcp", "short");
        ExpectNoScene(store, "mcp", "paused", "a paused scene still expires");
        store.Tick(2999, 0.999);
        GetQ(store, "mcp", "short");
        store.Tick(3000, 0.001);
        ExpectNoScene(store, "mcp", "short", "expired scene");
        if (store.expired != 2) throw("Expected 2 expired scenes, got " + store.expired);

        // Before real time is known, a TTL starts at the first Tick rather than at time 0.
        auto fresh = Draw3D::SceneStore();
        OkOut(fresh.Create("mcp", CreateReq("early", "'ttlSec':2")), "create before any Tick");
        fresh.Tick(5000000, 0);
        @g = GetQ(fresh, "mcp", "early");
        if (float(g["ttlRemainingSec"]) != 2) throw("Expected the TTL to start at the first Tick: " + Json::Write(g));
        fresh.Tick(5001999, 0);
        GetQ(fresh, "mcp", "early");
        fresh.Tick(5002000, 0);
        ExpectNoScene(fresh, "mcp", "early", "expired 2 s after the first Tick");
        ExpectErr(store.Create("mcp", CreateReq("bad", "'ttlSec':0.5")), "bad_value", "ttlSec", "TTL below 1 s");
        ExpectErr(store.Create("mcp", CreateReq("bad", "'ttlSec':86401")), "bad_value", "ttlSec", "TTL above a day");
    }

    // T13 batch items 2 and 3: SetNow alone ends an expired scene (no Tick, so no clock advance), and a
    // scene copy carries its whole clock.
    [Test]
    void Ttl_SetNowExpires_CopyKeepsClock(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        store.SetNow(1000);
        OkOut(store.Create("mcp", CreateReq("short", "'ttlSec':1")), "create");
        store.SetNow(1999);
        GetQ(store, "mcp", "short");
        store.SetNow(2000);
        ExpectNoScene(store, "mcp", "short", "expired by SetNow alone");
        if (store.expired != 1) throw("Expected 1 expired scene, got " + store.expired);

        auto sc = Draw3D::Scene();
        sc.clock.state = "manual";
        sc.clock.timeSec = 12.5;
        sc.clock.rate = 3;
        auto copy = sc.Copy();
        if (copy.clock.state != "manual" || copy.clock.timeSec != 12.5 || copy.clock.rate != 3)
            throw("Copy lost the clock: " + copy.clock.state + " " + copy.clock.timeSec + " " + copy.clock.rate);
        copy.clock.timeSec = 1;
        if (sc.clock.timeSec != 12.5) throw("The copy's clock must be its own");
    }

    [Test]
    void Ttl0_McpWarns(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        store.Tick(1000, 0);
        auto res = OkOut(store.Create("mcp", CreateReq("forever", "'ttlSec':0")), "mcp create");
        if (!HasWarning(res, "TTL")) throw("Expected a TTL warning: " + Json::Write(res));
        @res = OkOut(store.Create("plugin:a", CreateReq("forever", "'ttlSec':0")), "plugin create");
        if (res["warnings"].Length != 0) throw("Expected no warning for a plugin scene: " + Json::Write(res));
        auto warnings = store.StatusWarnings();
        if (warnings.Length != 1 || warnings[0] != "mcp scene 'forever' has no TTL") throw("Unexpected Status warnings: " + Text::Join(warnings, "; "));
        store.Tick(1e12, 0);
        auto g = GetQ(store, "mcp", "forever");
        if (g["ttlRemainingSec"].GetType() != Json::Type::Null) throw("Expected ttlRemainingSec null: " + Json::Write(g));
        OkOut(store.Create("mcp", CreateReq("later")), "create with the default TTL");
        @res = OkOut(store.Apply("mcp", SceneReq("later", "'set':{'ttlSec':0}")), "apply ttlSec 0");
        if (!HasWarning(res, "TTL")) throw("Expected a TTL warning from ApplyScene: " + Json::Write(res));
    }

    [Test]
    void Epoch_ClearsMapScope_KeepsSession(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("m")), "map scene");
        OkOut(store.Create("mcp", CreateReq("s", "'scope':'session'")), "session scene");
        store.OnEpoch(0);
        GetQ(store, "mcp", "m");
        store.OnEpoch(1);
        ExpectNoScene(store, "mcp", "m", "map scene after an epoch change");
        GetQ(store, "mcp", "s");
        OkOut(store.Create("mcp", CreateReq("m2")), "map scene in epoch 1");
        store.OnEpoch(1);
        GetQ(store, "mcp", "m2");
        OkOut(store.Apply("mcp", SceneReq("s", "'set':{'scope':'map'}")), "session to map");
        store.OnEpoch(2);
        ExpectNoScene(store, "mcp", "s", "rescoped scene");
        ExpectNoScene(store, "mcp", "m2", "map scene from epoch 1");
    }

    [Test]
    void DropOwner_RemovesOnlyThatOwner(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour")), "mcp");
        OkOut(store.Create("plugin:a", CreateReq("tour")), "plugin:a");
        OkOut(store.Create("plugin:a", CreateReq("intro")), "plugin:a intro");
        OkOut(store.Create("plugin:b", CreateReq("tour")), "plugin:b");
        store.DropOwner("plugin:a");
        ExpectNoScene(store, "plugin:a", "tour", "dropped owner");
        ExpectNoScene(store, "plugin:a", "intro", "dropped owner");
        GetQ(store, "mcp", "tour");
        GetQ(store, "plugin:b", "tour");
        store.ClearAll();
        ExpectNoScene(store, "mcp", "tour", "after ClearAll");
        if (store.Counts().GetKeys().Length != 0) throw("Expected no counts after ClearAll");
    }

    [Test]
    void CreatedSeq_Monotonic(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("a")), "a");
        OkOut(store.Create("plugin:x", CreateReq("b")), "b");
        OkOut(store.Create("mcp", CreateReq("hidden", "'visible':false")), "hidden");
        OkOut(store.Create("mcp", CreateReq("c")), "c");
        OkOut(store.Create("mcp", CreateReq("a", "'replace':true")), "replace a");
        auto visible = store.Visible();
        array<string> names;
        for (uint i = 0; i < visible.Length; i++) {
            names.InsertLast(visible[i].name);
            if (i > 0 && visible[i].createdSeq <= visible[i - 1].createdSeq) throw("Expected strictly increasing createdSeq");
        }
        if (Text::Join(names, ",") != "b,c,a") throw("Expected draw order b,c,a, got " + Text::Join(names, ","));
        auto other = Draw3D::SceneStore();
        OkOut(other.Create("mcp", CreateReq("d")), "d in another store");
        if (other.Visible()[0].createdSeq <= visible[2].createdSeq) throw("Expected a process-wide counter");
    }

    [Test]
    void Clock_AdvanceAndSeek(Tests::Context@ ctx) {
        Draw3D::Clock clock;
        if (clock.state != "playing" || clock.timeSec != 0 || clock.rate != 1) throw("Expected a playing clock at 0 with rate 1");
        clock.rate = 2;
        clock.Advance(Draw3D::MsToSec(250));
        if (clock.timeSec != 0.5) throw("Expected 250 ms at rate 2 to advance exactly 0.5 s, got " + Text::Format("%.17g", clock.timeSec));
        clock.state = "paused";
        clock.Advance(1);
        if (clock.timeSec != 0.5) throw("Expected a paused clock to hold");

        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kRoute + ",{'id':'ball','kind':'sphere','follow':{'path':'route','delaySec':1}}]")), "create");
        auto res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'rate','rate':2")), "rate");
        if (int(res["revision"]) != 2 || string(res["state"]) != "playing" || float(res["durationSec"]) != 5)
            throw("Unexpected rate output " + Json::Write(res));
        store.Tick(0, 0.25);
        auto g = GetQ(store, "mcp", "tour");
        if (float(g["playback"]["timeSec"]) != 0.5) throw("Expected scene time 0.5, got " + Json::Write(g));
        OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'pause'")), "pause");
        store.Tick(0, 1);
        @res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','timeSec':2.4")), "seek timeSec");
        if (string(res["state"]) != "paused" || float(res["rate"]) != 2) throw("Expected seek to keep state and rate: " + Json::Write(res));
        AssertNear(float(res["timeSec"]), 2.4f, 1e-6f, "seek timeSec");
        @res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','t':0.5")), "seek t");
        AssertNear(float(res["timeSec"]), 2.5f, 1e-6f, "seek t against horizon 5");
        ExpectErr(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','t':0.5,'timeSec':1")), "bad_value", "timeSec", "seek with both");
        @res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'manual','timeSec':1")), "manual");
        store.Tick(0, 1);
        @g = GetQ(store, "mcp", "tour");
        if (string(res["state"]) != "manual" || float(g["playback"]["timeSec"]) != 1) throw("Expected a manual still at 1 s");
        @res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'play'")), "play");
        if (string(res["state"]) != "playing" || int(res["revision"]) != 7) throw("Expected playing at revision 7: " + Json::Write(res));

        OkOut(store.Create("mcp", CreateReq("still", "'startPaused':true")), "start paused");
        ExpectErr(store.SetPlayback("mcp", SceneReq("still", "'action':'seek','t':0.5")), "bad_value", "t", "t seek with horizon 0");
        @res = OkOut(store.SetPlayback("mcp", SceneReq("still", "'action':'seek','timeSec':3")), "timeSec seek with horizon 0");
        if (string(res["state"]) != "paused" || float(res["timeSec"]) != 3) throw("Expected a paused scene at 3 s");
    }

    [Test]
    void Create_WarnsOnLikelyMistakes(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        auto res = OkOut(store.Create("mcp", CreateReq("ok", "'objects':[{'id':'b','kind':'box','min':[0,0,0],'max':[5000,1,1]},"
            "{'id':'p','kind':'path','points':[[0,0,0],[5000,0,0]]}]")), "5 km is not a mistake");
        if (res["warnings"].Length != 0) throw("Expected no warnings: " + Json::Write(res));
        @res = OkOut(store.Create("mcp", CreateReq("odd", "'objects':[{'id':'b','kind':'box','center':[0,0,0],'size':[1,6000,1]},"
            "{'id':'p','kind':'path','points':[[0,0,0],[1,0,0],[1,0,5001]]}]")), "likely mistakes");
        if (!HasWarning(res, "box 'b'") || !HasWarning(res, "path 'p'") || res["warnings"].Length != 2)
            throw("Expected a box and a path warning: " + Json::Write(res));
        @res = OkOut(store.Apply("mcp", SceneReq("odd", "'ops':[{'op':'put','object':" + kBall + "}]")), "untouched objects");
        if (res["warnings"].Length != 0) throw("Expected warnings only for objects this request wrote: " + Json::Write(res));
    }

    [Test]
    void Patch_DottedPathsKindAndNull(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kRoute + ",{'id':'ball','kind':'sphere','follow':{'path':'route'}},"
            "{'id':'p','kind':'path','color':'bad','points':[[0,0,0],[1,0,0]],'dash':{'kind':'dash','speedMps':3}}]")), "create");
        OkOut(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'patch','id':'ball','set':{'follow.durationSec':6,'radiusM':1}}]")), "dotted patch");
        auto ball = SceneObject(store, "mcp", "tour", "ball");
        if (float(ball["follow"]["durationSec"]) != 6 || float(ball["radiusM"]) != 1 || string(ball["follow"]["path"]) != "route")
            throw("Expected the dotted fields to be set: " + Json::Write(ball));
        OkOut(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'patch','id':'p','set':{'dash':null}}]")), "null reverts to the default");
        auto p = SceneObject(store, "mcp", "tour", "p");
        ExpectStaticDash(p["dash"], "derived dash after null");
        ExpectErr(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'patch','id':'ball','set':{'kind':'ring'}}]")),
            "bad_value", "ops[0].set.kind", "kind change");
        ExpectErr(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'patch','id':'ball','set':{'id':'other'}}]")),
            "bad_value", "ops[0].set.id", "id change");
        ExpectErr(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'patch','id':'ball','set':{'follow.durationSec':99999}}]")),
            "bad_value", "ops[0].set.follow.durationSec", "out of range through a dotted path");
        ExpectErr(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'patch','id':'nope','set':{}}]")), "no_such_object", "ops[0].id", "patch missing");
        ExpectErr(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'remove','id':'nope'}]")), "no_such_object", "ops[0].id", "remove missing");
        if (Revision(store, "mcp", "tour") != 3) throw("Expected revision 3 after two patches");
    }

    // ---- T17 (R77): the scene layer --------------------------------------------------------------------------------

    // The layer has no default: CreateScene without it is layer_required, and no scene is created.
    [Test]
    void Create_LayerRequired(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        auto r = store.Create("mcp", Jq("{'scene':'nl','objects':[" + kBall + "]}"));
        ExpectErr(r, "layer_required", "layer", "no layer");
        if (!r.HasKey("hint") || !string(r["hint"]).Contains("world") || !string(r["hint"]).Contains("overlay"))
            throw("layer_required hint must name both layers: " + Json::Write(r));
        ExpectNoScene(store, "mcp", "nl", "a rejected create makes no scene");
        ExpectErr(store.Create("mcp", Jq("{'scene':'nr'}")), "layer_required", "layer", "no layer without objects either");
        ExpectErr(store.Create("mcp", Jq("{'scene':'nr2','replace':true}")), "layer_required", "layer", "a replace still needs a layer");
    }

    [Test]
    void Create_LayerBadValue(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        ExpectErr(store.Create("mcp", Jq("{'scene':'b','layer':'terrain'}")), "bad_value", "layer", "unknown layer");
        ExpectErr(store.Create("mcp", Jq("{'scene':'b','layer':5}")), "bad_value", "layer", "wrong type");
        ExpectErr(store.Create("mcp", Jq("{'scene':'b','layer':'Overlay'}")), "bad_value", "layer", "case-sensitive");
        ExpectNoScene(store, "mcp", "b", "no scene after a bad layer");
        auto res = OkOut(store.Create("mcp", Jq("{'scene':'w','layer':'world'}")), "world scene");
        if (!res.HasKey("layer") || string(res["layer"]) != "world") throw("Create output must carry the layer");
        if (!res["render"].HasKey("world") || !res["render"]["world"].HasKey("available"))
            throw("Create output render.world: " + Json::Write(res["render"]));
    }

    // SetLayer is a revisioned write that touches the layer only: the clock, TTL and objects stay.
    [Test]
    void SetLayer_BumpsRevision_KeepsClockAndObjects(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        store.Tick(1000, 0);
        OkOut(store.Create("mcp", CreateReq("tour", "'layer':'world','ttlSec':60,'objects':[" + kRoute + ","
            "{'id':'ball','kind':'sphere','follow':{'path':'route'}}]")), "world scene");
        auto res = OkOut(store.SetLayer("mcp", Jq("{'scene':'tour','layer':'overlay'}")), "to overlay");
        if (int(res["revision"]) != 2 || string(res["layer"]) != "overlay")
            throw("Unexpected SetLayer output " + Json::Write(res));
        if (!res.HasKey("render") || !res["render"].HasKey("world") || !res["render"]["world"].HasKey("available"))
            throw("render.world missing from SetLayer output: " + Json::Write(res["render"]));
        store.Tick(1500, 0.5);
        auto g = GetQ(store, "mcp", "tour");
        if (Ids(store, "mcp", "tour") != "route,ball") throw("Objects are untouched by SetLayer");
        if (float(g["playback"]["timeSec"]) != 0.5 || string(g["playback"]["state"]) != "playing")
            throw("The clock is untouched: " + Json::Write(g["playback"]));
        if (float(g["ttlRemainingSec"]) != 59.5) throw("The TTL is untouched: " + Json::Write(g));
        // The same layer again is still a revisioned write, so expectRevision chains stay simple.
        @res = OkOut(store.SetLayer("mcp", Jq("{'scene':'tour','layer':'overlay'}")), "same layer again");
        if (int(res["revision"]) != 3 || string(res["layer"]) != "overlay") throw("Expected revision 3, overlay");
        @res = OkOut(store.SetLayer("mcp", Jq("{'scene':'tour','layer':'world'}")), "back to world");
        if (int(res["revision"]) != 4 || string(res["layer"]) != "world") throw("Expected revision 4, world");
    }

    [Test]
    void SetLayer_ExpectRevision(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'layer':'world'")), "create");
        OkOut(store.SetLayer("mcp", Jq("{'scene':'tour','layer':'overlay','expectRevision':1}")), "matching revision");
        auto r = store.SetLayer("mcp", Jq("{'scene':'tour','layer':'world','expectRevision':1}"));
        ExpectErr(r, "revision_conflict", "expectRevision", "stale SetLayer");
        if (!r.HasKey("currentRevision") || int(r["currentRevision"]) != 2) throw("Expected currentRevision 2: " + Json::Write(r));
        if (Revision(store, "mcp", "tour") != 2) throw("Expected the scene unchanged at revision 2");
    }

    // ApplyScene set does not accept layer: changing a layer is always a call whose name says so.
    [Test]
    void ApplySet_LayerRejected(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'layer':'world'")), "create");
        auto r = store.Apply("mcp", SceneReq("tour", "'set':{'layer':'overlay'}"));
        ExpectErr(r, "bad_request", "set.layer", "set.layer rejected");
        if (!r.HasKey("hint") || !string(r["hint"]).Contains("Draw3D.SetLayer"))
            throw("Expected the hint to name Draw3D.SetLayer: " + Json::Write(r));
        if (Revision(store, "mcp", "tour") != 1) throw("Expected the revision untouched");
        if (string(GetQ(store, "mcp", "tour")["layer"]) != "world") throw("Expected the layer unchanged");
    }

    [Test]
    void SetLayer_NoSuchScene(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        ExpectErr(store.SetLayer("mcp", Jq("{'scene':'nope','layer':'world'}")), "no_such_scene", "scene", "missing scene");
        ExpectErr(store.SetLayer("mcp", Jq("{'scene':'nope'}")), "no_such_scene", "scene", "missing scene, missing layer");
        ExpectErr(store.SetLayer("mcp", Jq("{'scene':'nope','layer':'world','expectRevision':9}")), "no_such_scene", "scene",
            "a missing scene has no revision to conflict");
    }

    [Test]
    void GetScene_ListScenes_CarryLayer(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("w", "'layer':'world','objects':[" + kBall + "]")), "world");
        OkOut(store.Create("mcp", CreateReq("o")), "overlay");
        if (string(GetQ(store, "mcp", "w")["layer"]) != "world") throw("GetScene must carry the world layer");
        if (string(GetQ(store, "mcp", "o")["layer"]) != "overlay") throw("GetScene must carry the overlay layer");
        auto listed = OkOut(store.List("mcp", Json::Object()), "list");
        auto scenes = listed["scenes"];
        if (scenes.Length != 2) throw("Expected two scenes");
        uint worlds = 0, overlays = 0;
        for (uint i = 0; i < scenes.Length; i++) {
            string layer = string(scenes[int(i)]["layer"]);
            if (layer == "world") worlds++;
            else if (layer == "overlay") overlays++;
        }
        if (worlds != 1 || overlays != 1) throw("ListScenes entries must carry the layer");
        // A world scene that cannot draw now is accepted, with the skip warning on the write.
        auto fresh = Draw3D::SceneStore();
        auto res = OkOut(fresh.Create("mcp", CreateReq("w2", "'layer':'world'")), "world create");
        if (!HasWarning(res, "world layer unavailable"))
            throw("Expected a world-unavailable warning on the create: " + Json::Write(res["warnings"]));
        @res = OkOut(fresh.Create("mcp", CreateReq("o2")), "overlay create");
        if (HasWarning(res, "world layer unavailable"))
            throw("Overlay create must not warn about the world layer: " + Json::Write(res["warnings"]));
    }
}
#endif
