#if DEV
namespace Tests {
    Draw3D::FrameSnapshot@ PacketScene(const string &in objects, Draw3D::CamSnap@ cam = null) {
        Draw3D::SceneStore store;
        OkOut(store.Create("mcp", SceneReq("shortcut", "'scope':'session','startPaused':true,'fade':0,'motion':'normal','objects':[" + objects + "]")), "packet fixture");
        auto s = Draw3D::FrameSnapshot();
        @s.cam = cam is null ? Draw3D::CamFromValues(iso4(mat4::Identity()), 70, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080)) : cam;
        Draw3D::EvalScene(s, store.scenes[0], Draw3D::SceneCache(), 1000, null);
        s.empty = s.objs.IsEmpty();
        return s;
    }

    [Test]
    void TessCount_MatchesEncodedObjects(Tests::Context@ ctx) {
        const array<string> objects = {
            "{'id':'a','kind':'box','min':[-2,-2,19],'max':[2,2,21],'color':'bad'}",
            "{'id':'a','kind':'sphere','center':[0,0,20]}",
            "{'id':'a','kind':'sphere','center':[0,0,20],'opacity':0.6}",
            "{'id':'a','kind':'ring','center':[0,0,20]}",
            "{'id':'a','kind':'path','points':[[0,0,20],[7,0,20],[10,3,20]],'endCap':'arrow'}",
            kChevronNear,
            kChevronFar,
            "{'id':'a','kind':'path','points':[[0,0,20],[2,0,20],[9,0,20]],'stroke':{'style':'tube'},'endCap':'arrow'}",
            "{'id':'a','kind':'path','points':[[0,0,20],[2,0,20],[9,0,20]],'opacity':0.6,'stroke':{'style':'tube'},'dash':{'onM':2,'offM':1}}",
            "{'id':'a','kind':'path','points':[[0,0,20],[2,0,20],[9,0,20]],'stroke':{'style':'tube'},'closed':true}",
            "{'id':'a','kind':'callout','text':'sample','anchor':{'point':[0,0,20]}}"
        };
        Draw3D::Tessellator tess;
        PacketProbe p;
        for (uint i = 0; i < objects.Length; i++) {
            auto s = PacketScene(objects[i]);
            if (i == 8) { s.objs[0].dashPhase = 0.5f; s.objs[0].reveal = 0.83f; }
            auto n = tess.Count(s.objs[0], s.cam);
            p.Write(s);
            if (!n.fits || p.skipped != 0 || n.solid != p.counts[0] || n.trans != p.counts[1]
                || (n.trans == 0 ? 0 : 1) != p.counts[2] || n.strokes != p.counts[3] || n.dashes != p.counts[4])
                throw("Pre-count differs from emitted records for fixture " + i);
        }
        p.writer.Release();
    }

    [Test]
    void Budget_WholeObjectsOnly(Tests::Context@ ctx) {
        auto s = PacketScene("{'id':'keep','kind':'box','min':[-1,-1,15],'max':[1,1,17]},"
            "{'id':'huge','kind':'path','points':[[-90000,0,20],[90000,0,20]],'stroke':{'style':'tube'},'dash':{}},"
            "{'id':'after','kind':'ring','center':[0,0,20]}");
        Draw3D::Tessellator tess;
        if (tess.Count(s.objs[1], s.cam).fits) throw("Oversized tube must fail preflight before writing the frame");
        PacketProbe p;
        uint64 before = Time::Now;
        p.Write(s);
        if (Time::Now - before >= 1000) throw("Budget rejection must not tessellate the rejected object");
        if (p.skipped != 2 || p.counts[0] != 0 || p.counts[1] != 36 || p.counts[2] != 1 || p.counts[3] != 12 || p.counts[4] != 0)
            throw("Expected only the box; the over-budget tube and following ring must both be skipped, got " + p.skipped + " skips");
        p.writer.Release();
    }

    [Test]
    void Box_OutsideCullsBack_InsideCullsFront(Tests::Context@ ctx) {
        auto s = PacketScene("{'id':'b','kind':'box','center':[0,0,4],'size':[2,4,6],'yawDeg':35,'rollDeg':12,'outline':false}");
        PacketProbe p;
        p.Write(s);
        if (p.counts[1] != 36 || p.counts[2] != 1 || p.U32(p.at[2] + 8) != 0) throw("Outside should cull back");
        for (uint i = p.at[1]; i < p.at[2]; i += 48) {
            vec3 a = p.P(i), b = p.P(i + 16), c = p.P(i + 32);
            if (Math::Dot(Math::Cross(b - a, c - a), a - s.objs[0].center) <= 0) throw("Box face winding isn't outward");
        }
        s.cam.pos = s.objs[0].center;
        p.Write(s);
        if (p.counts[2] != 1 || p.U32(p.at[2] + 8) != 2) throw("Inside should cull front");
        p.writer.Release();
    }

    [Test]
    void Sphere_TranslucentBakesLighting(Tests::Context@ ctx) {
        auto s = PacketScene("{'id':'sphere','kind':'sphere','center':[0,0,15],'color':'#FFFFFF','outlinePx':0}");
        PacketProbe solid, trans;
        solid.Write(s);
        s.objs[0].alpha = 0.6f;
        trans.Write(s);
        if (solid.counts[0] == 0 || solid.counts[0] != trans.counts[1] || trans.counts[2] != 1)
            throw("Changing alpha alone should move identical sphere geometry between streams");
        vec3 light = (s.cam.up - s.cam.right - s.cam.dir).Normalized();
        float brightest = 0;
        for (uint i = 0; i < solid.counts[0]; i++) {
            uint a = solid.at[0] + 20 * i, b = trans.at[1] + 16 * i;
            vec3 n = vec3(Dev::ReadInt8(solid.writer.buf + a + 12), Dev::ReadInt8(solid.writer.buf + a + 13),
                          Dev::ReadInt8(solid.writer.buf + a + 14)) / 127.0f;
            if (n.LengthSquared() < 0.98f || solid.P(a) != trans.P(b)) throw("Sphere position or normal mismatch");
            float lit = (solid.U8(a + 16) / 255.0f) * (0.55f + 0.45f * Math::Max(0.0f, Math::Dot(n.Normalized(), light)));
            float baked = float(trans.U8(b + 12)) / trans.U8(b + 15);
            AssertNear(baked, lit, 0.007f, "pre-premultiplication lighting");
            brightest = Math::Max(brightest, lit);
        }
        if (brightest < 0.96f) throw("Expected a lit side of the sphere");
        solid.writer.Release();
        trans.writer.Release();
    }

    [Test]
    void TubeDash_CutsPieces(Tests::Context@ ctx) {
        auto s = PacketScene("{'id':'tube','kind':'path','points':[[0,0,20],[9,0,20]],'stroke':{'style':'tube'},"
            "'opacity':0.6,'startCap':'none','endCap':'none','dash':{'onM':2,'offM':1,'speedMps':1}}");
        PacketProbe p;
        for (uint phase = 0; phase <= 1; phase++) {
            s.objs[0].dashPhase = float(phase);
            p.Write(s);
            if (p.counts[1] == 0 || p.counts[2] != 1 || p.U32(p.at[2] + 8) != 1 || p.counts[3] != 0)
                throw("Expected one single-coverage triangle range for the dashed tube");
            bool cut = false;
            for (uint i = p.at[1]; i < p.at[2]; i += 48) {
                float a = p.F(i), b = p.F(i + 16), c = p.F(i + 32);
                float lo = Math::Min(a, Math::Min(b, c)), hi = Math::Max(a, Math::Max(b, c));
                bool samePiece = false;
                for (int j = -1; j < 3; j++) {
                    float on = float(j * 3) + phase;
                    if (lo >= on - 1e-4f && hi <= on + 2 + 1e-4f) samePiece = true;
                    if (on > 0 && Math::Abs(a - on) < 1e-4f && a == b && a == c) cut = true;
                }
                if (!samePiece) throw("Tube triangle crosses a dash gap: " + lo + " to " + hi);
            }
            if (!cut) throw("Expected flat end disc at an interior dash cut");
        }
        p.writer.Release();
    }

    const string kChevronNear = "{'id':'near','kind':'path','points':[[0,0,20],[10,0,20]],'dash':{'kind':'chevron','onM':4,'offM':1}}";
    const string kChevronFar = "{'id':'far','kind':'path','points':[[0,0,2000],[10,0,2000]],'dash':{'kind':'chevron','onM':4,'offM':1}}";

    [Test]
    void Chevron_OverlayFlag_SkipShort(Tests::Context@ ctx) {
        PacketProbe p;
        p.Write(PacketScene(kChevronNear + "," + kChevronFar));
        uint arms = 0;
        for (uint i = 0; i < p.counts[3]; i++) {
            uint at = p.at[3] + 48 * i;
            if ((p.U8(at + 43) & 8) == 0) continue;
            arms++;
            if (p.F(at + 8) > 21 || p.F(at + 24) > 21 || p.U16(at + 40) != 0xFFFF)
                throw("Only the nearby path may emit undashed chevron overlay arms");
        }
        if (arms != 4) throw("Expected two 2-arm marks on the near path, got " + arms + " arms");
        p.writer.Release();
    }

    [Test]
    void Chevron_NewLayerPerPath(Tests::Context@ ctx) {
        PacketProbe p;
        auto s = PacketScene(kChevronNear + "," + kChevronNear.Replace("'near'", "'other'").Replace(",0,20", ",1,20"));
        p.Write(s);
        uint arms = 0;
        for (uint i = 0; i < p.counts[3]; i++) {
            uint flags = p.U8(p.at[3] + 48 * i + 43);
            if ((flags & 8) == 0) continue;
            if (((flags & 2) != 0) != (arms == 0 || arms == 4)) throw("Wrong stencil boundary at overlay arm " + arms);
            arms++;
        }
        if (arms != 8) throw("Expected both paths to contribute four arms");
        p.writer.Release();
    }

    [Test]
    void Bad_ColorDefaultsDashed(Tests::Context@ ctx) {
        PacketProbe p;
        p.Write(PacketScene("{'id':'p','kind':'path','color':'bad','points':[[0,0,20],[10,0,20]]}"));
        if (p.counts[3] != 2 || p.counts[4] != 1 || p.U16(p.at[3] + 40) != 0xFFFF || p.U16(p.at[3] + 88) != 0)
            throw("Expected an undashed halo and dashed core");
        uint d = p.at[4];
        if (p.F(d) != 2 || p.F(d + 4) != 1.5f || p.F(d + 8) != 0 || p.U8(d + 12) != 0)
            throw("Expected the static 'bad' dash style");
        p.writer.Release();
    }

    [Test]
    void SortBackToFront_TiesByCreatedSeq(Tests::Context@ ctx) {
        auto s = PacketScene("{'id':'a','kind':'box','center':[0,0,20],'size':[2,2,2],'outline':false,'color':'#FF0000'},"
            "{'id':'b','kind':'box','center':[0,0,20],'size':[2,2,2],'outline':false,'color':'#00FF00'},"
            "{'id':'c','kind':'box','center':[0,0,20],'size':[2,2,2],'outline':false,'color':'#0000FF'},"
            "{'id':'d','kind':'box','center':[0,0,30],'size':[2,2,2],'outline':false,'color':'#FFFFFF'}");
        s.objs[0].sceneSeq = 3;
        s.objs[1].sceneSeq = 1;
        s.objs[2].sceneSeq = 1;
        PacketProbe p;
        p.Write(s);
        if (p.counts[2] != 4 || p.counts[1] != 144) throw("Expected four translucent boxes");
        const array<uint> rgb = {0x292929, 0x002900, 0x290000, 0x000029};
        for (uint i = 0; i < 4; i++) {
            uint r = p.at[2] + i * 16;
            if (p.U32(r) != 36 * i || p.U32(r + 4) != 36 || (p.U32(p.at[1] + 36 * i * 16 + 12) & 0xFFFFFF) != rgb[i])
                throw("Wrong range order or coverage at " + i);
        }
        p.writer.Release();
    }

    [Test]
    void Colour_ConvertedToLinear(Tests::Context@ ctx) {
        auto s = PacketScene("{'id':'p','kind':'path','points':[[0,0,20],[10,0,20]],'stroke':{'halo':false}}");
        s.objs[0].color = vec4(0.5f, 0.5f, 0.5f, 1);
        PacketProbe p;
        p.Write(s);
        if (p.counts[3] != 1) throw("Expected one grey stroke");
        for (uint i = 0; i < 3; i++) AssertNear(p.U8(p.at[3] + 36 + i) / 255.0f, 0.214f, 1.0f / 255, "linear grey");
        p.writer.Release();
    }
}
#endif
