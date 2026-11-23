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
            // Every fragment that reads the camera rebuilds; the two sliceable screen paths ('scr', and 'chev' since
            // perf step 2) keep their strokes and re-check only their caps (and chevron marks).
            if (p.cached.cache.hits != 2) throw("a camera change rebuilds every camera-reading fragment, got "
                + p.cached.cache.hits + " hits (expected 2: the sliceable paths)");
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
            const string expected = "a8a193097b8362ce73311024f87d2ec3bf37e6dcd29b2f4b304dae6bd73e6b9a";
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

    // Perf step 1 (2026-11-23): a screen path without chevrons keeps its encoded strokes across reveal, dash
    // phase and camera changes. Each tick re-encodes only the slice ends (partial spans, caps, layer flags) and
    // the dash record, so 3 x 1000-point animated paths no longer re-encode ~3000 strokes per frame. The bytes
    // still equal a fresh encode on every tick.
    string SlicePathPoints(uint n, float z, float r, bool wave) {
        string pts;
        for (uint i = 0; i < n; i++) {
            float t = 2 * Math::PI * float(i) / float(n);
            float x = r * Math::Cos(t), y = (wave ? 0.6f * Math::Sin(3 * t) : 0) - 1.5f;
            float zz = z + r * 0.5f * Math::Sin(t);
            pts += (i == 0 ? "" : ",") + "[" + x + "," + y + "," + zz + "]";
        }
        return pts;
    }

    [Test]
    void Cache_PathSliceReusesAcrossRevealDashCamera(Tests::Context@ ctx) {
        CachePair p;
        try {
            string open = "{'id':'open','kind':'path','points':[" + SlicePathPoints(200, 30, 8, true) + "],"
                "'stroke':{'style':'screen','widthPx':5,'halo':{}},'dash':{'onM':2,'offM':1},"
                "'reveal':{'durationSec':3},'startCap':'round','endCap':'arrow'}";
            string loop = "{'id':'loop','kind':'path','closed':true,'points':[" + SlicePathPoints(50, 26, 4, false) + "],"
                "'stroke':{'style':'screen','widthPx':3,'halo':false},'dash':{'onM':1,'offM':1},"
                "'reveal':{'durationSec':2,'from':'end'},'endCap':'dot'}";
            string box = "{'id':'box','kind':'box','center':[0,3,24],'size':[1,1,1],'fill':{'opacity':0.5}}";
            auto s = PacketScene(open + "," + loop + "," + box);
            uint iOpen = 0, iLoop = 1, iBox = 2;
            if (s.objs.Length != 3) throw("setup: three objects, got " + s.objs.Length);
            s.objs[iOpen].reveal = 0.3f;
            s.objs[iLoop].reveal = 0.45f;
            p.Same(s, 1, "cold");
            p.Same(s, 2, "warm");
            if (p.cached.cache.misses != 0) throw("warm: all hits");
            // Reveal grows, the dash flows: both paths are hits (their strokes are reused), bytes still fresh.
            const array<float> reveals = {0.31f, 0.5f, 0.77f, 0.999f, 1.0f};
            for (uint i = 0; i < reveals.Length; i++) {
                s.objs[iOpen].reveal = reveals[i];
                s.objs[iLoop].reveal = reveals[i];  // 1.0 closes the loop: every record joins, no caps
                s.objs[iOpen].dashPhase = 0.37f * float(i + 1);
                s.objs[iLoop].dashPhase = -0.21f * float(i + 1);
                p.Same(s, 10 + i, "reveal " + reveals[i]);
                if (p.cached.cache.misses != 0)
                    throw("reveal/dash tick " + i + ": the paths must reuse their strokes, got " + p.cached.cache.misses + " misses");
            }
            // Only the dash flows (reveal and camera fixed): the body must NOT be reused - the dash record moves.
            // (Live 2026-11-23: a byte-string compare missed this and froze the dash; the slice inputs are keyed.)
            for (uint i = 0; i < 3; i++) {
                s.objs[iOpen].dashPhase = 0.11f + 0.4f * float(i);
                p.Same(s, 15 + i, "dash phase only " + i);
                if (p.cached.cache.reusedBodies != 0) throw("a dash-phase-only tick must rewrite the body");
            }
            p.Same(s, 18, "nothing changed");
            if (p.cached.cache.reusedBodies != 1) throw("an unchanged slice tick reuses the body");
            // The camera moves (and turns so the open path's start cap leaves the view): the box rebuilds, the
            // paths keep their strokes and re-check only their caps.
            s.objs[iOpen].reveal = 0.6f;
            s.objs[iLoop].reveal = 0.7f;
            p.Same(s, 20, "before the move");
            auto moved = Draw3D::CamFromValues(iso4(mat4::Translate(vec3(3, 0.4f, -2)) * mat4::Rotate(0.35f, vec3(0, 1, 0))),
                70, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080));
            @s.cam = moved;
            p.Same(s, 21, "camera moved");
            if (p.cached.cache.misses != 1) throw("a camera move rebuilds only the box, got " + p.cached.cache.misses + " misses");
            s.objs[iOpen].reveal = 0.2f;
            p.Same(s, 22, "reveal shrinks after the move");
            if (p.cached.cache.misses != 0) throw("after the move: all hits, got " + p.cached.cache.misses);
            // Caps follow the camera: facing the paths every cap is in view; turned half round, none is. Both paths
            // keep their strokes (only the box misses) and both must re-encode their slices (the cap bits flip).
            @s.cam = PacketCam();
            p.Same(s, 23, "facing the paths");
            @s.cam = Draw3D::CamFromValues(iso4(mat4::Rotate(Math::PI, vec3(0, 1, 0))), 70, 16.0f / 9, 0.1f, 5000,
                vec4(0, 0, 1920, 1080));
            p.Same(s, 24, "turned away: caps leave the view");
            if (p.cached.cache.misses != 1 || p.cached.cache.slicesChanged != 2)
                throw("turned away: want 1 miss (box) and 2 changed slices, got " + p.cached.cache.misses + " / "
                    + p.cached.cache.slicesChanged);
            @s.cam = PacketCam();
            p.Same(s, 25, "facing again: caps return");
            if (p.cached.cache.misses != 1 || p.cached.cache.slicesChanged != 2)
                throw("facing again: want 1 miss (box) and 2 changed slices, got " + p.cached.cache.misses + " / "
                    + p.cached.cache.slicesChanged);
            // An edit that does change the strokes (alpha) still rebuilds that path, and only it.
            s.objs[iOpen].alpha = 0.5f;
            p.Same(s, 26, "open path fades");
            if (p.cached.cache.misses != 1) throw("an alpha change rebuilds the path, got " + p.cached.cache.misses);
            // Reveal 0 (nothing to draw) and back.
            s.objs[iLoop].reveal = 0;
            p.Same(s, 27, "loop hidden by reveal 0");
            s.objs[iLoop].reveal = 0.05f;
            p.Same(s, 28, "loop back");
            // Review 2026-11-23: X -> 0 -> exactly X again. The empty tick must not leave X's fingerprint behind,
            // or the return tick skips its re-encode and the packet comes out short.
            s.objs[iLoop].reveal = 0;
            p.Same(s, 29, "loop hidden again");
            s.objs[iLoop].reveal = 0.05f;
            p.Same(s, 30, "loop back to the same reveal");
            if (p.cached.cache.slicesChanged != 1) throw("the return tick re-encodes the loop's slice");
            if (iBox != 2) throw("unreachable");
        } catch {
            string e = getExceptionInfo();
            p.Release();
            throw(e);
        }
        p.Release();
    }

    // Slice edges on exact knots: four 4 m spans (cum 0,4,8,12,16), so reveals of 0.25/0.5/0.75 put hi (from
    // the start) or lo (from the end) exactly on a knot, giving 1, 2 and 3 spans; 0.1 and 1.0 cover a partial
    // single span and the full length.
    [Test]
    void Cache_PathSliceKnotBoundaries(Tests::Context@ ctx) {
        CachePair p;
        try {
            string pts = "[-8,0,30],[-4,0,30],[0,0,30],[4,0,30],[8,0,30]";
            string a = "{'id':'a','kind':'path','points':[" + pts + "],'stroke':{'style':'screen','widthPx':4,'halo':{}},"
                "'dash':{'onM':1,'offM':0.5},'reveal':{'durationSec':2},'startCap':'arrow','endCap':'dot'}";
            string b = "{'id':'b','kind':'path','points':[[-8,0,34],[-4,0,34],[0,0,34],[4,0,34],[8,0,34]],"
                "'stroke':{'style':'screen','widthPx':3,'halo':false},'dash':{'onM':1,'offM':1},"
                "'reveal':{'durationSec':2,'from':'end'},'startCap':'round','endCap':'arrow'}";
            auto s = PacketScene(a + "," + b);
            if (s.objs.Length != 2) throw("setup: two paths, got " + s.objs.Length);
            s.objs[0].reveal = 0.05f;
            s.objs[1].reveal = 0.05f;
            p.Same(s, 1, "cold");
            const array<float> reveals = {0.1f, 0.25f, 0.5f, 0.75f, 1.0f, 0.75f, 0.5f, 0.25f, 0.1f};
            for (uint i = 0; i < reveals.Length; i++) {
                s.objs[0].reveal = reveals[i];
                s.objs[1].reveal = reveals[i];
                s.objs[0].dashPhase = 0.3f * float(i);
                p.Same(s, 2 + i, "knot reveal " + reveals[i]);
                if (p.cached.cache.misses != 0) throw("knot reveal " + reveals[i] + ": want all hits, got " + p.cached.cache.misses);
            }
        } catch {
            string e = getExceptionInfo();
            p.Release();
            throw(e);
        }
        p.Release();
    }

    // Perf step 2: chevron screen paths are sliceable (halo + core from the base) and append this tick's marks.
    // Byte oracle on every tick against a fresh encode.
    [Test]
    void Cache_ChevronSliceMatchesFresh(Tests::Context@ ctx) {
        CachePair p;
        try {
            string plain = "{'id':'plain','kind':'path','points':[" + SlicePathPoints(60, 34, 6, false) + "],"
                "'stroke':{'style':'screen','widthPx':4,'halo':false},'dash':{'onM':1,'offM':1},'reveal':{'durationSec':2}}";
            string chev = "{'id':'chev','kind':'path','points':[" + SlicePathPoints(200, 30, 8, true) + "],"
                "'stroke':{'style':'screen','widthPx':5,'halo':{}},'dash':{'kind':'chevron','onM':1.5,'offM':2.5},"
                "'reveal':{'durationSec':3},'startCap':'round','endCap':'arrow'}";
            string ghost = "{'id':'ghost','kind':'path','closed':true,'points':[" + SlicePathPoints(80, 26, 4, false) + "],"
                "'stroke':{'style':'screen','widthPx':3,'halo':false},'dash':{'kind':'chevron','onM':1,'offM':1},"
                "'opacity':0.5,'reveal':{'durationSec':2,'from':'end'}}";
            auto s = PacketScene(plain + "," + chev + "," + ghost);
            if (s.objs.Length != 3) throw("setup: three paths");
            for (uint o = 0; o < 3; o++) s.objs[o].reveal = 0.3f;
            p.Same(s, 1, "cold");
            p.Same(s, 2, "warm");
            if (p.cached.cache.misses != 0) throw("warm: all hits, got " + p.cached.cache.misses);
            if (p.cached.cache.reusedBodies != 1) throw("warm and unchanged: the body is reused");
            // Reveal grows and the dash flows: hits, fresh bytes, the marks scroll.
            const array<float> reveals = {0.35f, 0.5f, 0.8f, 1.0f};
            for (uint i = 0; i < reveals.Length; i++) {
                for (uint o = 0; o < 3; o++) {
                    s.objs[o].reveal = reveals[i];
                    s.objs[o].dashPhase = 0.6f * float(i + 1) + 0.2f * float(o);
                }
                p.Same(s, 10 + i, "reveal " + reveals[i]);
                if (p.cached.cache.misses != 0) throw("reveal " + reveals[i] + ": hits, got " + p.cached.cache.misses);
            }
            // Only the chevron phase moves: the marks move, the body must be rewritten.
            s.objs[1].dashPhase += 0.9f;
            p.Same(s, 20, "chevron phase only");
            if (p.cached.cache.reusedBodies != 0 || p.cached.cache.slicesChanged == 0) throw("a phase-only tick rewrites the body");
            // Unchanged (review F3): the body is reused and no marks are generated.
            uint visited = p.cached.cache.scratch.chevronSpansVisited;
            p.Same(s, 21, "unchanged");
            if (p.cached.cache.reusedBodies != 1) throw("an unchanged chevron tick reuses the body");
            if (p.cached.cache.scratch.chevronSpansVisited != visited) throw("an unchanged chevron tick must not regenerate marks");
            // Camera moves (twice, then holds): marks regenerate, no misses, then the body is reused again.
            array<Draw3D::CamSnap@> cams = {
                Draw3D::CamFromValues(iso4(mat4::Translate(vec3(3, 0.5f, -2)) * mat4::Rotate(0.3f, vec3(0, 1, 0))), 70, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080)),
                Draw3D::CamFromValues(iso4(mat4::Translate(vec3(-4, 2, 8)) * mat4::Rotate(-0.5f, vec3(0, 1, 0))), 60, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080))};
            for (uint c = 0; c < cams.Length; c++) {
                @s.cam = cams[c];
                p.Same(s, 30 + c, "camera move " + c);
                if (p.cached.cache.misses != 0) throw("camera move " + c + ": sliceable paths survive, got " + p.cached.cache.misses + " misses");
            }
            visited = p.cached.cache.scratch.chevronSpansVisited;
            p.Same(s, 40, "camera holds");
            if (p.cached.cache.reusedBodies != 1) throw("a held camera reuses the body");
            if (p.cached.cache.scratch.chevronSpansVisited != visited) throw("a held camera must not regenerate marks");
            // Reveal shrinks, goes to 0 and back to exactly the same value; then a colour fade rebuilds that path only.
            s.objs[1].reveal = 0.4f;
            p.Same(s, 41, "chevron reveal shrinks");
            s.objs[1].reveal = 0;
            p.Same(s, 42, "chevron hidden");
            s.objs[1].reveal = 0.4f;
            p.Same(s, 43, "chevron back to the same reveal");
            s.objs[2].alpha = 0.3f;
            p.Same(s, 44, "ghost fades");
            if (p.cached.cache.misses != 1) throw("an alpha change rebuilds that path only, got " + p.cached.cache.misses);
        } catch {
            string e = getExceptionInfo();
            p.Release();
            throw(e);
        }
        p.Release();
    }

    // Review 2026-11-23 (F5): a chevron path on a "world" scene (the world bit on its marks) through the cache, and
    // camera changes that move only the viewport origin, or only pxScale (mark width), not the view.
    // Re-review (r2): an overlay path slices just before it, so the scratch tessellator's world state is 0 when
    // the chevron hit regenerates its marks; ChevronMarks must set the bit itself rather than inherit it.
    [Test]
    void Cache_ChevronWorldLayerViewportAndScale(Tests::Context@ ctx) {
        CachePair p;
        try {
            Draw3D::SceneStore store;
            string lead = "{'id':'lead','kind':'path','points':[" + SlicePathPoints(60, 34, 6, false) + "],"
                "'stroke':{'style':'screen','widthPx':4,'halo':false}}";
            string chev = "{'id':'chev','kind':'path','points':[" + SlicePathPoints(120, 28, 6, true) + "],"
                "'stroke':{'style':'screen','widthPx':6,'halo':{}},'dash':{'kind':'chevron','onM':1.5,'offM':2.5}}";
            OkOut(store.Create("mcp", CreateReq("lead", "'layer':'overlay','scope':'session','startPaused':true,'fade':0,"
                "'motion':'normal','objects':[" + lead + "]")), "overlay scene");
            OkOut(store.Create("mcp", CreateReq("tour", "'layer':'world','scope':'session','startPaused':true,'fade':0,"
                "'motion':'normal','objects':[" + chev + "]")), "world scene");
            auto s = Draw3D::FrameSnapshot();
            @s.cam = PacketCam();
            Draw3D::EvalScene(s, store.scenes[0], Draw3D::SceneCache(), 1000, null);
            Draw3D::EvalScene(s, store.scenes[1], Draw3D::SceneCache(), 1000, null);
            s.empty = s.objs.IsEmpty();
            if (s.objs.Length != 2 || s.objs[0].o.id != "lead" || s.objs[1].o.id != "chev")
                throw("setup: the overlay path, then the world chevron path");
            s.objs[0].reveal = 0.5f;
            s.objs[1].reveal = 0.8f;
            s.objs[1].dashPhase = 0.4f;
            p.Same(s, 1, "mixed, cold");
            uint world = 0, marks = 0;
            for (uint i = 0; i < p.fresh.tess.strokes.Length; i++) {
                auto st = p.fresh.tess.strokes[i];
                if ((st.flags & 8) == 0) continue;
                marks++;
                if ((st.flags & 16) != 0) world++;
            }
            if (marks == 0 || world != marks) throw("setup: world chevron marks carry the world bit, " + world + " of " + marks);
            p.Same(s, 2, "mixed, warm");
            // Both hits re-slice: the overlay path first (its PathLayers leaves world state 0), then the chevron
            // path regenerates its marks in SliceCounts, before its own PathLayers.
            s.objs[0].reveal = 0.6f;
            s.objs[1].dashPhase = 1.1f;
            p.Same(s, 3, "overlay re-slices, then the world marks regenerate");
            if (p.cached.cache.misses != 0 || p.cached.cache.slicesChanged != 2)
                throw("both paths are hits that re-slice, got " + p.cached.cache.misses + " misses, "
                    + p.cached.cache.slicesChanged + " slices changed");
            iso4 loc = iso4(mat4::Identity());
            @s.cam = Draw3D::CamFromValues(loc, 70, 16.0f / 9, 0.1f, 5000, vec4(37, 21, 1920, 1080));
            p.Same(s, 4, "viewport origin only");
            if (p.cached.cache.misses != 0) throw("a viewport move keeps the fragment, got " + p.cached.cache.misses + " misses");
            p.Same(s, 5, "viewport origin held");
            auto scaled = Draw3D::CamFromValues(loc, 70, 16.0f / 9, 0.1f, 5000, vec4(37, 21, 1920, 1080));
            scaled.pxScale = 1.5f;
            @s.cam = scaled;
            p.Same(s, 6, "pxScale only");
            if (p.cached.cache.slicesChanged == 0) throw("a pxScale change resizes the marks");
            p.Same(s, 7, "pxScale held");
            if (p.cached.cache.reusedBodies != 1) throw("a held camera reuses the body");
        } catch {
            string e = getExceptionInfo();
            p.Release();
            throw(e);
        }
        p.Release();
    }

    // Review 2026-11-23 (F1): a chevron path refused over budget on the tick the camera changes, then admitted at
    // that same camera, must not reuse marks built at the older camera. Fifteen unsmoothed haloed screen paths
    // before it fill the stroke budget: 2047 spans x 2 layers = 4094 strokes each. The last filler's reveal is
    // the toggle, so the chevron path (4094 + its marks) is the object the budget refuses, never a filler:
    //   fillers all full: 61410 (fits); + chevron path's 4094 = 65504 > 64000 before its marks (refused);
    //   toggle at 0.3:    57316 + 1230 (615 spans) + 4094 = 62640, leaving 1360 for the marks; the ~30 m path
    //                     at a 4 m period has at most 8 marks, 16 strokes (admitted).
    // The chevron path's phase and reveal are static, so stale marks would persist while the camera holds.
    [Test]
    void Cache_ChevronOverflowThenAdmitAtNewCamera(Tests::Context@ ctx) {
        CachePair p;
        try {
            string zig = "";
            for (uint i = 0; i < 2048; i++)
                zig += (i == 0 ? "" : ",") + "[" + (-30 + 0.03f * float(i)) + "," + ((i % 2) == 0 ? 0 : 0.5f) + ",60]";
            string objs = "";
            const uint kFillers = 15;
            for (uint k = 0; k < kFillers; k++)
                objs += "{'id':'f" + k + "','kind':'path','points':[" + zig + "],'stroke':{'style':'screen','widthPx':2,'halo':{}}},";
            objs += "{'id':'chev','kind':'path','points':[" + SlicePathPoints(2048, 28, 6, true) + "],"
                "'stroke':{'style':'screen','widthPx':6,'halo':{}},'dash':{'kind':'chevron','onM':1.5,'offM':2.5}}";
            auto s = PacketScene(objs);
            if (s.objs.Length != kFillers + 1) throw("setup: " + (kFillers + 1) + " paths, got " + s.objs.Length);
            for (uint k = 0; k < s.objs.Length; k++) s.objs[k].reveal = 1;
            auto toggle = s.objs[kFillers - 1], chev = s.objs[kFillers];
            if (chev.o.id != "chev") throw("setup: the chevron path draws last, got " + chev.o.id);
            toggle.reveal = 0.3f;
            chev.dashPhase = 0.7f;  // static for the whole test
            p.Same(s, 1, "camera A, all fit");
            if (p.freshSkipped != 0) throw("setup: everything fits at first, skipped " + p.freshSkipped
                + " (strokes " + p.fresh.tess.strokes.Length + ")");
            p.Same(s, 2, "camera A, warm");
            // Camera B, and the toggle's full reveal pushes the chevron path (only) over the stroke budget.
            @s.cam = Draw3D::CamFromValues(iso4(mat4::Translate(vec3(2, 1, -1)) * mat4::Rotate(0.2f, vec3(0, 1, 0))),
                70, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080));
            toggle.reveal = 1;
            p.Same(s, 3, "camera B, chevron path refused");
            if (p.freshSkipped != 1) throw("setup: only the chevron path is over budget at camera B, skipped "
                + p.freshSkipped + " (strokes " + p.fresh.tess.strokes.Length + ")");
            // Same camera B, the toggle shrinks: the chevron path fits again. Its marks must be camera B's.
            toggle.reveal = 0.3f;
            p.Same(s, 4, "camera B, chevron path admitted again");
            if (p.freshSkipped != 0) throw("setup: it fits again, skipped " + p.freshSkipped);
            p.Same(s, 5, "camera B, held");
        } catch {
            string e = getExceptionInfo();
            p.Release();
            throw(e);
        }
        p.Release();
    }

    // Perf step 2 measurement (prints, asserts only that work happened): where a 1000-point chevron slice tick
    // spends its time, in process (no frame timing). Wall time varies with host load; compare parts, not totals.
    [Test]
    void Chevron_ProfileSliceTick(Tests::Context@ ctx) {
        CachePair p;
        try {
            string chev = "{'id':'chev','kind':'path','points':[" + SlicePathPoints(1000, 30, 25, true) + "],"
                "'stroke':{'style':'screen','widthPx':6,'halo':{}},'dash':{'kind':'chevron','onM':1.5,'offM':2.5}}";
            auto s = PacketScene(chev);
            s.objs[0].reveal = 1;
            p.Same(s, 1, "cold");
            Draw3D::Tessellator t;
            auto route = Draw3D::TessRoute();
            t.SetCamera(s.cam);
            if (!t.PathRoute(s.objs[0], route)) throw("route");
            uint reps = 20;
            uint64 t0 = Time::MicroStamp;
            uint marks = 0;
            for (uint r = 0; r < reps; r++) {
                s.objs[0].dashPhase = 0.1f * float(r);
                marks = t.ChevronMarks(s.objs[0], route, 2);
            }
            uint64 tMarks = Time::MicroStamp - t0;
            uint visited0 = t.chevronSpansVisited;
            t0 = Time::MicroStamp;
            for (uint r = 0; r < reps; r++) {
                s.objs[0].dashPhase = 0.1f * float(r);
                p.cached.Write(s, 10 + r, p.cachedSkipped);
            }
            uint64 tTick = Time::MicroStamp - t0;
            auto path = cast<Draw3D::PathObj>(s.objs[0].o);
            t0 = Time::MicroStamp;
            uint fits = 0;
            for (uint r = 0; r < reps; r++)
                for (double on = 0; on + 1.5 < path.geom.length; on += 4)
                    if (Draw3D::PathChevronFits(s.cam, path.geom, on, on + 1.5, 6)) fits++;
            uint64 tFits = Time::MicroStamp - t0;
            t.SetCamera(null);
            // Micro costs on this host, per call: a clip point (4x4 transform), a projection, a span walk step.
            uint m = 1000;
            t0 = Time::MicroStamp;
            vec3 acc;
            for (uint r = 0; r < m; r++) acc += Draw3D::VectorClipPoint(s.cam, path.geom.pts[r % path.geom.pts.Length]);
            uint64 tClip = Time::MicroStamp - t0;
            t0 = Time::MicroStamp;
            vec2 px;
            uint ok = 0;
            for (uint r = 0; r < m; r++) if (Draw3D::VectorProjectClip(s.cam, acc * 0.0f + vec3(1, 1, -5), px)) ok++;
            uint64 tProj = Time::MicroStamp - t0;
            t0 = Time::MicroStamp;
            double sum = 0;
            for (uint r = 0; r + 1 < path.geom.cum.Length; r++) sum += path.geom.cum[r + 1] - path.geom.cum[r];
            uint64 tWalk = Time::MicroStamp - t0;
            print("Chevron micro: VectorClipPoint " + (tClip * 1000 / m) + " ns, VectorProjectClip " + (tProj * 1000 / m)
                + " ns, bare span step " + (tWalk * 1000 / (path.geom.cum.Length - 1)) + " ns (" + ok + "," + sum + ")");
            if (marks == 0) throw("the profile path must emit marks");
            print("Chevron profile (1000 pts, " + path.geom.length + " m, " + marks + " mark strokes): ChevronMarks "
                + (tMarks / reps) + " us/tick (" + (visited0 / reps) + " spans visited), whole cached tick "
                + (tTick / reps) + " us, PathChevronFits over all on-intervals " + (tFits / reps) + " us (" + (fits / reps) + " fit)");
        } catch {
            string e = getExceptionInfo();
            p.Release();
            throw(e);
        }
        p.Release();
    }

    // Perf step 2: Chevrons() skips spans that hold no mark midpoint. The packet must not change by a byte.
    // Two uncached writers, one with the skip (the default) and one without, on the same snapshots.
    [Test]
    void Chevron_SpanSkipIsByteIdentical(Tests::Context@ ctx) {
        Draw3D::PacketWriter skip, full;
        skip.useCache = false;
        full.useCache = false;
        full.tess.chevronSkipEmptySpans = false;
        try {
            // Many short spans (0.5 m) against a 2.5 m period; knots at every 0.5 m, so with onM 1 / offM 1.5 the
            // midpoints (0.5 + 2.5k) land exactly on knots. A closed loop, a far path (small marks), a hairpin.
            string dense = "", ring = "";
            for (uint i = 0; i <= 80; i++) dense += (i == 0 ? "" : ",") + "[" + (-20 + 0.5f * float(i)) + "," + (0.3f * Math::Sin(0.4f * float(i))) + ",30]";
            for (uint i = 0; i < 120; i++) {
                float t = 2 * Math::PI * float(i) / 120;
                ring += (i == 0 ? "" : ",") + "[" + (12 * Math::Cos(t)) + ",-1," + (40 + 12 * Math::Sin(t)) + "]";
            }
            string objs = "{'id':'dense','kind':'path','points':[" + dense + "],'dash':{'kind':'chevron','onM':1,'offM':1.5},'stroke':{'style':'screen','widthPx':5,'halo':{}},'reveal':{'durationSec':3}},"
                "{'id':'ring','kind':'path','closed':true,'points':[" + ring + "],'dash':{'kind':'chevron','onM':1.5,'offM':2.5},'stroke':{'style':'screen','widthPx':4},'reveal':{'durationSec':3,'from':'end'}},"
                "{'id':'far','kind':'path','points':[[-400,0,1500],[-200,0,1500],[0,0,1500],[200,0,1500],[400,0,1500]],'dash':{'kind':'chevron','onM':4,'offM':1}},"
                "{'id':'opaque','kind':'path','points':[[-6,2,22],[-2,2.4,21],[2,1.8,23],[6,2,22]],'smooth':'catmull','dash':{'kind':'chevron','onM':0.8,'offM':0.7},'opacity':1},"
                // Straight, 20 spans 1 m apart (length 20), period 4 (onM 2 / offM 2) so most spans hold no midpoint
                // and are jumped over. Midpoints sit at phase + 1 + 4k: phase 0 gives knots 1, 5, 9... and reveal 0.25
                // puts hi on knot 5, a midpoint exactly at hi; phase 1 with reveal 0.5 does the same at 10.
                "{'id':'knots','kind':'path','points':[[-10,-2,26],[-9,-2,26],[-8,-2,26],[-7,-2,26],[-6,-2,26],[-5,-2,26],[-4,-2,26],"
                "[-3,-2,26],[-2,-2,26],[-1,-2,26],[0,-2,26],[1,-2,26],[2,-2,26],[3,-2,26],[4,-2,26],[5,-2,26],[6,-2,26],[7,-2,26],"
                "[8,-2,26],[9,-2,26],[10,-2,26]],'dash':{'kind':'chevron','onM':2,'offM':2},'stroke':{'style':'screen','widthPx':6}},"
                + kChevronHairpin + ","
                // 'knots' revealed from the end (review F5): reveal 0.75 puts lo on knot 5, phase 0 a midpoint at lo.
                "{'id':'knotsEnd','kind':'path','points':[[-10,2,26],[-9,2,26],[-8,2,26],[-7,2,26],[-6,2,26],[-5,2,26],[-4,2,26],"
                "[-3,2,26],[-2,2,26],[-1,2,26],[0,2,26],[1,2,26],[2,2,26],[3,2,26],[4,2,26],[5,2,26],[6,2,26],[7,2,26],"
                "[8,2,26],[9,2,26],[10,2,26]],'dash':{'kind':'chevron','onM':2,'offM':2},'stroke':{'style':'screen','widthPx':6},"
                "'reveal':{'durationSec':3,'from':'end'}}";
            auto s = PacketScene(objs);
            const array<float> reveals = {0.05f, 0.2f, 0.5f, 0.75f, 1.0f};
            const array<float> phases = {0, 0.25f, 0.5f, 1.0f, 1.25f, 2.5f, -0.75f};
            array<Draw3D::CamSnap@> cams = {PacketCam(),
                Draw3D::CamFromValues(iso4(mat4::Translate(vec3(4, 1, 6)) * mat4::Rotate(0.4f, vec3(0, 1, 0))), 70, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080)),
                Draw3D::CamFromValues(iso4(mat4::Translate(vec3(-10, 3, 20)) * mat4::Rotate(-0.9f, vec3(0, 1, 0))), 50, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080)),
                Draw3D::CamFromValues(iso4(mat4::Translate(vec3(0, 0, 29))), 90, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080))};
            uint cases = 0, marks = 0;
            for (uint c = 0; c < cams.Length; c++) {
                @s.cam = cams[c];
                for (uint r = 0; r < reveals.Length; r++) {
                    for (uint ph = 0; ph < phases.Length; ph++) {
                        for (uint o = 0; o < s.objs.Length; o++) {
                            s.objs[o].reveal = o == 2 || o == 5 ? 1.0f : reveals[r];
                            // 'knots' (4) and 'knotsEnd' (6) take exact phases so midpoints and reveal ends land on knots.
                            s.objs[o].dashPhase = o == 4 || o == 6 ? phases[ph] : phases[ph] + 0.13f * float(o);
                        }
                        uint skipped0, skipped1;
                        uint a = skip.Write(s, 1, skipped0), b = full.Write(s, 1, skipped1);
                        string what = "cam " + c + " reveal " + reveals[r] + " phase " + phases[ph];
                        if (a != b || skipped0 != skipped1) throw(what + ": length " + a + " vs " + b);
                        for (uint i = 0; i < a; i += 4)
                            if (Dev::ReadUInt32(skip.buf + i) != Dev::ReadUInt32(full.buf + i))
                                throw(what + ": byte " + i + " differs");
                        for (uint i = 0; i < full.tess.strokes.Length; i++)
                            if ((full.tess.strokes[i].flags & 8) != 0) marks++;
                        cases++;
                    }
                }
            }
            if (marks < 200) throw("the cases must emit chevron marks; got " + marks + " arms over " + cases + " cases");
            // Work: the jump visits only spans that hold a midpoint (plus one per gap), not every span.
            uint vs = skip.tess.chevronSpansVisited, vf = full.tess.chevronSpansVisited;
            if (vs * 2 > vf) throw("the span jump must visit far fewer spans: " + vs + " vs " + vf + " unskipped");
            print("Chevron span jump: " + vs + " spans visited vs " + vf + " unskipped over " + cases + " cases");
        } catch {
            string e = getExceptionInfo();
            skip.Release();
            full.Release();
            throw(e);
        }
        skip.Release();
        full.Release();
    }

    // T17 (R77): SetLayer is a revisioned write, and the layer rides on every cached record
    // (PacketCache.Matches' layer input). After SetLayer every fragment rebuilds and the bytes still
    // equal a fresh encode.
    [Test]
    void Cache_LayerChangeRebuilds(Tests::Context@ ctx) {
        CachePair p;
        try {
            Draw3D::SceneStore store;
            OkOut(store.Create("mcp", CreateReq("tour", "'layer':'world','scope':'session','startPaused':true,'fade':0,"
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
