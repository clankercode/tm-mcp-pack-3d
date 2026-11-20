#if DEV
namespace Tests {
    // T14b (R76): the cached encoder must write exactly the bytes of a fresh Build + Encode for the same state,
    // keep the admission rule (whole objects, budgetSkipped), and rebuild a fragment whenever an input changes.

    // The plugin's own handle when native is loaded; otherwise a test-held handle, dropped by ReleaseTestCopyBytes
    // after each test (R76 review m5: no second long-lived handle on the image).
    Import::Library@ g_testLib;

    Import::Function@ TestCopyBytes() {
        if (Draw3D::g_native.lib !is null && Draw3D::g_native.lib.copyBytes !is null) return Draw3D::g_native.lib.copyBytes;
        string why;
        string path = Draw3D::DllPath(why);
        if (path.Length == 0) throw("setup: no staged Draw3D DLL (" + why + ")");
        if (g_testLib is null) @g_testLib = Import::GetLibrary(path);
        if (g_testLib is null) throw("setup: cannot load " + path);
        auto f = g_testLib.GetFunction("D3_CopyBytes");
        if (f is null) throw("setup: the staged DLL has no D3_CopyBytes");
        return f;
    }

    void ReleaseTestCopyBytes() { @g_testLib = null; }

    class CachePair {
        Draw3D::PacketWriter fresh, cached;
        uint freshBytes, cachedBytes, freshSkipped, cachedSkipped;

        CachePair() {
            fresh.useCache = false;
            @cached.cache.copyBytes = TestCopyBytes();
        }

        void Release() {
            cached.Release();
            fresh.Release();
            @cached.cache.copyBytes = null;
            ReleaseTestCopyBytes();
        }

        // Both encoders on the same snapshot; throws on the first differing byte.
        void Same(Draw3D::FrameSnapshot@ s, uint64 seq, const string &in what) {
            freshBytes = fresh.Write(s, seq, freshSkipped);
            cachedBytes = cached.Write(s, seq, cachedSkipped);
            if (freshBytes == 0 || freshBytes != cachedBytes)
                throw(what + ": packet length fresh " + freshBytes + " vs cached " + cachedBytes);
            if (freshSkipped != cachedSkipped)
                throw(what + ": budgetSkipped fresh " + freshSkipped + " vs cached " + cachedSkipped);
            for (uint i = 0; i < freshBytes; i += 4) {
                uint a = Dev::ReadUInt32(fresh.buf + i), b = Dev::ReadUInt32(cached.buf + i);
                if (a != b) throw(what + ": byte " + i + " differs (fresh " + Text::Format("%08x", a) + ", cached "
                    + Text::Format("%08x", b) + ")");
            }
        }
    }

    const string kCacheVariety =
        "{'id':'tbox','kind':'box','min':[-6,-1,18],'max':[-3,2,21],'color':'bad','fill':{'opacity':0.4}},"
        "{'id':'obox','kind':'box','center':[4,0,24],'size':[2,3,2],'yawDeg':30,'fill':{'opacity':1},'outline':{'dash':{}}},"
        "{'id':'osph','kind':'sphere','center':[0,2,22],'radiusM':1.2,'outlinePx':2},"
        "{'id':'tsph','kind':'sphere','center':[2,-1,26],'radiusM':0.8,'opacity':0.5,'outlinePx':0},"
        "{'id':'ring','kind':'ring','center':[-2,0,20],'radiusM':1.5,'color':'good'},"
        "{'id':'scr','kind':'path','points':[[-8,0,30],[-2,1,28],[3,-1,29],[8,0,31]],'smooth':'catmull',"
            "'stroke':{'style':'screen','widthPx':5,'halo':{}},'endCap':'arrow','startCap':'round'},"
        "{'id':'chev','kind':'path','points':[[-8,-2,25],[8,-2,25]],'dash':{'kind':'chevron'},'stroke':{'style':'screen','widthPx':4}},"
        "{'id':'tube','kind':'path','points':[[-6,3,32],[0,4,30],[6,3,32]],'stroke':{'style':'tube','diameterM':0.6},"
            "'opacity':0.7,'dash':{},'endCap':'arrow'},"
        "{'id':'note','kind':'callout','text':'x','anchor':{'object':'osph'}}";

    [Test]
    void Cache_MatchesFreshEncode(Tests::Context@ ctx) {
        CachePair p;
        try {
            auto s = PacketScene(kCacheVariety);
            p.Same(s, 1, "cold cache");
            if (p.cached.cache.misses == 0 || p.cached.cache.hits != 0) throw("cold: every drawable object misses");
            p.Same(s, 2, "warm cache, same state");
            if (p.cached.cache.misses != 0 || p.cached.cache.reusedBodies != 1) throw("warm: all hits and the body reused");
            // One evaluated field changes: that object rebuilds, the rest hit, the bytes still match.
            s.objs[4].pulse = 1.3f;
            p.Same(s, 3, "ring pulse changed");
            if (p.cached.cache.misses != 1) throw("one changed object rebuilds alone, got " + p.cached.cache.misses + " misses");
            s.objs[0].alpha = 0.5f;   // translucent box fades
            s.objs[5].reveal = 0.6f;  // path reveal
            s.objs[7].dashPhase = 1.25f;
            p.Same(s, 4, "fade, reveal and dash phase changed");
            // A dash added before later objects shifts their dash index base: they must rebuild.
            s.objs[6].dashPhase = 0.5f;
            p.Same(s, 5, "chevron phase");
            // The camera moves: every fragment may read it.
            auto moved = Draw3D::CamFromValues(iso4(mat4::Translate(vec3(0.5f, 0.2f, 0)) * mat4::Rotate(0.05f, vec3(0, 1, 0))),
                70, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080));
            @s.cam = moved;
            p.Same(s, 6, "camera moved");
            if (p.cached.cache.hits != 0) throw("a camera change rebuilds every fragment");
            p.Same(s, 7, "warm after the move");
            // Order changes (an object no longer drawable shifts later indices): still the fresh bytes.
            s.objs[2].alpha = 0;
            p.Same(s, 8, "sphere faded out (not drawable)");
            s.objs[2].alpha = 1;
            p.Same(s, 9, "sphere back");
            // The empty packet in between leaves the body to be written again.
            p.cached.EncodeEmpty(10);
            p.fresh.EncodeEmpty(10);
            p.Same(s, 11, "after an empty packet");
        } catch {
            string e = getExceptionInfo();
            p.Release();
            throw(e);
        }
        p.Release();
    }

    // The budget prefix on cached counts: the same whole-object admission and budgetSkipped as Build, the refused
    // object never tessellated, and an unchanged over-budget frame reuses its body.
    [Test]
    void Cache_BudgetMatchesBuild(Tests::Context@ ctx) {
        CachePair p;
        try {
            auto s = PacketScene("{'id':'keep','kind':'box','min':[-1,-1,15],'max':[1,1,17]},"
                "{'id':'huge','kind':'path','points':[[-90000,0,20],[90000,0,20]],'stroke':{'style':'tube'},'dash':{}},"
                "{'id':'after','kind':'ring','center':[0,0,20]},"
                "{'id':'note','kind':'callout','text':'x','anchor':{'point':[0,0,20]}},"
                "{'id':'behind','kind':'box','center':[0,0,-20],'size':[1,1,1]}");
            uint64 before = Time::Now;
            p.Same(s, 1, "over budget, cold");
            if (Time::Now - before >= 1000) throw("the refused tube must not be tessellated");
            if (p.freshSkipped != 2) throw("setup: the tube and the ring are skipped, got " + p.freshSkipped);
            p.Same(s, 2, "over budget, warm");
            if (p.cached.cache.reusedBodies != 1) throw("an unchanged over-budget frame reuses its body");
        } catch {
            string e = getExceptionInfo();
            p.Release();
            throw(e);
        }
        p.Release();
    }

    // The canonical example through the cache: the golden bytes of Packet_GoldenBytes, cold and warm.
    [Test]
    void Cache_GoldenBytes(Tests::Context@ ctx) {
        Draw3D::PacketWriter w;
        try {
            @w.cache.copyBytes = TestCopyBytes();
            mat4 rot = mat4::Rotate(0.17f, vec3(0, 1, 0)) * mat4::Rotate(0.21f, vec3(1, 0, 0)) * mat4::Rotate(-0.06f, vec3(0, 0, 1));
            auto cam = Draw3D::CamFromValues(iso4(mat4::Translate(vec3(475, 60, 350)) * rot),
                78, 1.71f, 0.15f, 4100, vec4(13, 27, 1910, 1007));
            auto s = PacketScene("{'id':'zone','kind':'box','min':[480,9,520],'max':[544,25,584],'color':'info'},"
                "{'id':'route','kind':'path','points':[[400,10,500],[470,12,540],[520,18,560],[600,10,620]],"
                "'smooth':'catmull','stroke':{'style':'screen','widthPx':5},'endCap':'arrow'},"
                "{'id':'ball','kind':'sphere','radiusM':0.8,'follow':{'path':'route','durationSec':4,'loop':'loop'}},"
                "{'id':'note','kind':'callout','anchor':{'object':'ball'},'text':'Shortcut: 1.2 s faster','target':{'screen':[0.72,0.18]}}", cam);
            const string expected = "T17-STEP5-REGENERATED-1.1-GOLDEN-00000000000000000000000000000000000000000000000000";
            for (uint pass = 0; pass < 2; pass++) {
                uint skipped;
                uint bytes = w.Write(s, 42, skipped);
                if (bytes == 0) throw("cached canonical write failed");
                MemoryBuffer data;
                for (uint i = 0; i < bytes; i++) data.Write(uint8(Dev::ReadUInt8(w.buf + i)));
                data.Seek(0);
                string hash = Crypto::Sha256(data.ReadString(data.GetSize()));
                if (hash != expected) throw("cached canonical SHA-256 (pass " + pass + "): " + hash + "; expected " + expected);
            }
            if (w.cache.reusedBodies != 1) throw("the second canonical pass reuses the body");
        } catch {
            string e = getExceptionInfo();
            w.Release();
            @w.cache.copyBytes = null;
            ReleaseTestCopyBytes();
            throw(e);
        }
        w.Release();
        @w.cache.copyBytes = null;
        ReleaseTestCopyBytes();
    }

    // T17 (R77): SetLayer is a revisioned write, and the layer rides on every cached record
    // (PacketCache.Matches' layer input). After SetLayer every fragment rebuilds and the bytes still
    // equal a fresh encode.
    [Test]
    void Cache_LayerChangeRebuilds(Tests::Context@ ctx) {
        CachePair p;
        try {
            Draw3D::SceneStore store;
            OkOut(store.Create("mcp", SceneReq("tour", "'layer':'world','scope':'session','startPaused':true,'fade':0,"
                "'objects':[" + kCacheVariety + "]")), "world scene");
            auto snap = Draw3D::FrameSnapshot();
            @snap.cam = PacketCam();
            Draw3D::EvalScene(snap, store.scenes[0], Draw3D::SceneCache(), 1000, null);
            snap.empty = snap.objs.IsEmpty();
            p.Same(snap, 1, "world, cold");
            if (p.cached.cache.misses == 0) throw("cold: expected misses");
            p.Same(snap, 2, "world, warm");
            if (p.cached.cache.misses != 0 || p.cached.cache.reusedBodies != 1) throw("world, warm: expected all hits");
            OkOut(store.SetLayer("mcp", Jq("{'scene':'tour','layer':'overlay'}")), "to overlay");
            auto after = Draw3D::FrameSnapshot();
            @after.cam = PacketCam();
            Draw3D::EvalScene(after, store.scenes[0], Draw3D::SceneCache(), 1000, null);
            after.empty = after.objs.IsEmpty();
            p.Same(after, 3, "after SetLayer the bytes equal a fresh encode");
            if (p.cached.cache.misses == 0) throw("A layer change must rebuild every fragment, got " + p.cached.cache.misses + " misses");
            p.Same(after, 4, "overlay, warm");
            if (p.cached.cache.misses != 0) throw("overlay, warm: expected all hits");
        } catch {
            string e = getExceptionInfo();
            p.Release();
            throw(e);
        }
        p.Release();
    }
}
#endif
