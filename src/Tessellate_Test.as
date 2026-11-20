#if DEV
namespace Tests {
    Draw3D::CamSnap@ PacketCam() {
        return Draw3D::CamFromValues(iso4(mat4::Identity()), 70, 16.0f / 9, 0.1f, 5000, vec4(0, 0, 1920, 1080));
    }

    Draw3D::FrameSnapshot@ PacketScene(const string &in objects, Draw3D::CamSnap@ cam = null, const string &in layer = "overlay") {
        Draw3D::SceneStore store;
        OkOut(store.Create("mcp", CreateReq("shortcut", "'layer':'" + layer + "','scope':'session','startPaused':true,'fade':0,'motion':'normal','objects':[" + objects + "]")), "packet fixture");
        auto s = Draw3D::FrameSnapshot();
        @s.cam = cam is null ? PacketCam() : cam;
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
            "{'id':'a','kind':'callout','text':'sample','anchor':{'point':[0,0,20]}}",
            "{'id':'a','kind':'ring','center':[0,0,20],'normal':[0,2,0]}",
            kChevronHairpin,
            "{'id':'a','kind':'sphere','center':[0,0,0.5],'radiusM':3}",
            "{'id':'a','kind':'sphere','center':[0,0,0.5],'radiusM':3,'opacity':0.6}"
        };
        Draw3D::Tessellator tess;
        PacketProbe p;
        try {
            for (uint i = 0; i < objects.Length; i++) {
                auto s = PacketScene(objects[i]);
                if (i == 8) { s.objs[0].dashPhase = 0.5f; s.objs[0].reveal = 0.83f; }
                auto n = tess.Count(s.objs[0], s.cam);
                p.Write(s);
                if (!n.fits || p.skipped != 0 || n.solid != p.counts[0] || n.trans != p.counts[1]
                    || uint(n.trans == 0 ? 0 : 1) != p.counts[2] || n.strokes != p.counts[3] || n.dashes != p.counts[4])
                    throw("Pre-count differs from emitted records for fixture " + i);
            }
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    [Test]
    void Budget_WholeObjectsOnly(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            // budgetSkipped counts only objects that would have drawn: not the callout or the culled box.
            auto s = PacketScene("{'id':'keep','kind':'box','min':[-1,-1,15],'max':[1,1,17]},"
                "{'id':'huge','kind':'path','points':[[-90000,0,20],[90000,0,20]],'stroke':{'style':'tube'},'dash':{}},"
                "{'id':'after','kind':'ring','center':[0,0,20]},"
                "{'id':'note','kind':'callout','text':'x','anchor':{'point':[0,0,20]}},"
                "{'id':'behind','kind':'box','center':[0,0,-20],'size':[1,1,1]}");
            if (s.objs.Length != 5 || s.objs[4].state != "behind") throw("setup: expected five objects, the last behind the camera");
            Draw3D::Tessellator tess;
            if (tess.Count(s.objs[1], s.cam).fits) throw("Oversized tube must fail preflight before writing the frame");
            uint64 before = Time::Now;
            p.Write(s);
            if (Time::Now - before >= 1000) throw("Budget rejection must not tessellate the rejected object");
            if (p.skipped != 2 || p.counts[0] != 0 || p.counts[1] != 36 || p.counts[2] != 1 || p.counts[3] != 12 || p.counts[4] != 0)
                throw("Expected only the box; the over-budget tube and following ring must both be skipped, got " + p.skipped + " skips");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    [Test]
    void Box_OutsideCullsBack_InsideCullsFront(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            auto s = PacketScene("{'id':'b','kind':'box','center':[0,0,4],'size':[2,4,6],'yawDeg':35,'rollDeg':12,'outline':false}");
            p.Write(s);
            if (p.counts[1] != 36 || p.counts[2] != 1 || p.U32(p.at[2] + 8) != 0) throw("Outside should cull back");
            for (uint i = p.at[1]; i < p.at[2]; i += 48) {
                vec3 a = p.P(i), b = p.P(i + 16), c = p.P(i + 32);
                if (Math::Dot(Math::Cross(b - a, c - a), a - s.objs[0].center) <= 0) throw("Box face winding isn't outward");
            }
            s.cam.pos = s.objs[0].center;
            p.Write(s);
            if (p.counts[2] != 1 || p.U32(p.at[2] + 8) != 2) throw("Inside should cull front");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    // R55: an enclosing sphere culls front faces, like a box, so it stays visible from inside.
    [Test]
    void Sphere_InsideCullsFront(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            auto s = PacketScene("{'id':'s','kind':'sphere','center':[0,0,0.5],'radiusM':3,'color':'#FFFFFF'}");
            if (s.objs.Length != 1 || s.objs[0].state != "partial") throw("setup: the camera must be inside a drawable sphere");
            vec3 center = s.objs[0].center;
            p.Write(s);
            if (p.counts[0] == 0 || p.counts[1] != 0 || p.counts[3] != 0) throw("Opaque enclosing sphere: expected solid vertices only, no outline");
            // The solid pipeline always culls back faces, so the opaque shell is reversed (faces inward).
            for (uint i = 0; i < p.counts[0]; i += 3) {
                uint at = p.at[0] + 20 * i;
                vec3 a = p.P(at), b = p.P(at + 20), c = p.P(at + 40);
                if (Math::Dot(Math::Cross(b - a, c - a), a + b + c - center * 3.0f) >= 0)
                    throw("Opaque shell around the camera must face inward at triangle " + i / 3);
            }
            s.objs[0].alpha = 0.6f;
            p.Write(s);
            if (p.counts[1] == 0 || p.counts[2] != 1 || p.U32(p.at[2] + 8) != 2 || p.counts[3] != 0)
                throw("Translucent enclosing sphere must set cullFront and have no outline");
            for (uint i = 0; i < p.counts[1]; i += 3) {
                uint at = p.at[1] + 16 * i;
                vec3 a = p.P(at), b = p.P(at + 16), c = p.P(at + 32);
                if (Math::Dot(Math::Cross(b - a, c - a), a + b + c - center * 3.0f) <= 0)
                    throw("Translucent shell keeps its outward winding at triangle " + i / 3);
            }
            p.Write(PacketScene("{'id':'s','kind':'sphere','center':[0,0,15],'radiusM':3,'opacity':0.6}"));
            if (p.counts[2] != 1 || p.U32(p.at[2] + 8) != 0 || p.counts[3] != 48)
                throw("From outside, a translucent sphere culls back faces and keeps its outline");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    // The DLL's light (native pass.cpp camera_frame), from the 16 wire floats alone: A maps a world offset
    // to (clip x, flipped clip y, clip w); the rows of A^-1 are screen right, screen up and forward.
    vec3 NativeLight(Draw3D::CamSnap@ c) {
        auto m = Draw3D::WireMatrix(c);
        vec3 c0(m[0], m[4], m[8]), c1(-m[1], -m[5], -m[9]), c2(m[3], m[7], m[11]);
        float det = Math::Dot(c0, Math::Cross(c1, c2));
        vec3 right = Math::Cross(c1, c2) / det, up = Math::Cross(c2, c0) / det, forward = Math::Cross(c0, c1) / det;
        return (up.Normalized() - right.Normalized() - forward.Normalized()).Normalized();
    }

    [Test]
    void Light_UpperLeftThroughWireMatrix(Tests::Context@ ctx) {
        array<Draw3D::CamSnap@> cams = {PacketCam(), FixedCam()};
        for (uint i = 0; i < cams.Length; i++) {
            auto c = cams[i];
            vec3 light = Draw3D::TessLight(c), expected = NativeLight(c);
            if ((light - expected).Length() > 1e-4f)
                throw("cam " + i + ": producer light " + light.ToString() + " differs from the DLL's " + expected.ToString());
            // Spec 02: the light comes from the upper left. Toward the light must move up and left on screen.
            vec3 base = c.pos + c.dir * 10;
            vec2 a, b;
            float wa, wb;
            if (!RefNativeProject(c, base, a, wa) || !RefNativeProject(c, base + light * 0.5f, b, wb)) throw("cam " + i + ": projection failed");
            if (!(b.x < a.x - 1) || !(b.y < a.y - 1))
                throw("cam " + i + ": light must point to the screen's upper left, moved " + a.ToString() + " -> " + b.ToString());
        }
    }

    [Test]
    void Sphere_TranslucentBakesLighting(Tests::Context@ ctx) {
        PacketProbe solid, trans;
        try {
            auto s = PacketScene("{'id':'sphere','kind':'sphere','center':[0,0,15],'color':'#FFFFFF','outlinePx':0}");
            solid.Write(s);
            s.objs[0].alpha = 0.6f;
            trans.Write(s);
            if (solid.counts[0] == 0 || solid.counts[0] != trans.counts[1] || trans.counts[2] != 1)
                throw("Changing alpha alone should move identical sphere geometry between streams");
            vec3 light = NativeLight(s.cam);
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
        } catch {
            string error = getExceptionInfo();
            solid.writer.Release();
            trans.Fail(error);
        }
        solid.writer.Release();
        trans.writer.Release();
    }

    void ExpectRingCircle(PacketProbe@ p, const vec3 &in center, float radius, const vec3 &in axis, const string &in what) {
        if (p.counts[3] != 48) throw(what + ": expected 48 ring segments, got " + p.counts[3]);
        for (uint i = 0; i < 48; i++) {
            for (uint end = 0; end < 2; end++) {
                vec3 q = p.P(p.at[3] + 48 * i + 16 * end) - center;
                if (!Draw3D::Finite(q)) throw(what + ": non-finite ring point at segment " + i);
                AssertNear(q.Length(), radius, 1e-3f, what + " radius at segment " + i);
                AssertNear(Math::Dot(q, axis), 0, 1e-3f, what + " plane at segment " + i);
            }
        }
    }

    [Test]
    void Ring_NormalNormalized(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            const array<string> normals = {"[0,2,0]", "[0,0.5,0]"};
            for (uint k = 0; k < normals.Length; k++) {
                p.Write(PacketScene("{'id':'r','kind':'ring','center':[0,0,20],'radiusM':2,'normal':" + normals[k] + "}"));
                ExpectRingCircle(p, vec3(0, 0, 20), 2, vec3(0, 1, 0), "normal " + normals[k]);
            }
            // Validation rejects a zero normal; the producer must still never emit NaN for one.
            auto s = PacketScene("{'id':'r','kind':'ring','center':[0,0,20],'radiusM':2}");
            auto ring = cast<Draw3D::RingObj>(s.objs[0].o);
            ring.normal = vec3(0, 1e-30f, 0);
            p.Write(s);
            ExpectRingCircle(p, vec3(0, 0, 20), 2, vec3(0, 1, 0), "tiny normal");
            if (p.writer.tess.degenerate != 0) throw("A tiny but usable normal is not degenerate");
            ring.normal = vec3();
            p.Write(s);
            if (p.counts[3] != 0 || p.writer.tess.degenerate != 1) throw("A zero ring normal must emit nothing and count as degenerate");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    [Test]
    void TubeDash_CutsPieces(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            auto s = PacketScene("{'id':'tube','kind':'path','points':[[0,0,20],[9,0,20]],'stroke':{'style':'tube'},"
                "'opacity':0.6,'startCap':'none','endCap':'none','dash':{'onM':2,'offM':1,'speedMps':1}}");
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
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    // T13 batch item 7a (R56): for the same phase, the vector renderer's on-intervals start where the
    // producer cuts its dashed tube (phase + k·period), so both draw the same dashes and a growing phase
    // scrolls them forward in both.
    [Test]
    void DashPhase_VectorMatchesProducer(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            auto s = PacketScene("{'id':'tube','kind':'path','points':[[0,0,20],[9,0,20]],'stroke':{'style':'tube'},"
                "'opacity':0.6,'startCap':'none','endCap':'none','dash':{'onM':2,'offM':1,'speedMps':1}}");
            auto dash = cast<Draw3D::PathObj>(s.objs[0].o).dash;
            const array<float> phases = {0.0f, 0.5f, 1.0f, 2.25f};
            for (uint k = 0; k < phases.Length; k++) {
                float phase = phases[k];
                s.objs[0].dashPhase = phase;
                p.Write(s);
                // Producer: the x of every flat cut disc (all three vertices at one x) is an on-start or on-end.
                array<float> cuts;
                for (uint i = p.at[1]; i < p.at[2]; i += 48) {
                    float a = p.F(i), b = p.F(i + 16), c = p.F(i + 32);
                    if (a == b && a == c && a > 1e-3f && a < 9 - 1e-3f && cuts.Find(a) < 0) cuts.InsertLast(a);
                }
                for (int j = -1; j < 4; j++) {
                    double on = double(phase) + 3.0 * j;
                    // Vector: the on-interval containing a point just inside it starts exactly there.
                    double inside = Draw3D::VectorOnStart(on + 0.25, dash, phase);
                    if (Math::Abs(inside - on) > 1e-6) throw("phase " + phase + ": vector on-start " + inside + ", producer " + on);
                    if (on <= 1e-3 || on >= 9 - 1e-3) continue;
                    bool found = false;
                    for (uint c = 0; c < cuts.Length; c++) found = found || Math::Abs(cuts[c] - float(on)) < 1e-4f;
                    if (!found) throw("phase " + phase + ": no producer cut at on-start " + on);
                }
            }
            // Scrolling: one more metre of phase moves the vector's interval start one metre forward.
            double a = Draw3D::VectorOnStart(4.5, dash, 0.5), b = Draw3D::VectorOnStart(4.5, dash, 1.5);
            if (Math::Abs((b - a) - 1.0) > 1e-9) throw("Expected the dash to move forward by 1 m, moved " + (b - a));
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    const string kChevronNear = "{'id':'near','kind':'path','points':[[0,0,20],[10,0,20]],'dash':{'kind':'chevron','onM':4,'offM':1}}";
    const string kChevronFar = "{'id':'far','kind':'path','points':[[0,0,2000],[10,0,2000]],'dash':{'kind':'chevron','onM':4,'offM':1}}";
    // One "on" interval [0, 5.9] that doubles back: its chord is about 4 px, its projected length about 230 px.
    const string kChevronHairpin = "{'id':'hairpin','kind':'path','points':[[0,0,20],[3,0,20],[0,0.05,20]],'dash':{'kind':'chevron','onM':5.9,'offM':1}}";

    [Test]
    void Chevron_OverlayFlag_SkipShort(Tests::Context@ ctx) {
        PacketProbe p;
        try {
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
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    // Spec 02 parity with the vector renderer: the skip rule is the projected length along the path.
    [Test]
    void Chevron_HairpinIntervalKeepsMark(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            auto s = PacketScene(kChevronHairpin);
            auto path = cast<Draw3D::PathObj>(s.objs[0].o);
            vec3 a, b, t;
            Draw3D::Sample(path.geom, 0, a, t);
            Draw3D::Sample(path.geom, 5.9, b, t);
            vec2 x, y;
            if (!Draw3D::VectorProjectSegment(s.cam, a, b, x, y) || (y - x).Length() >= 16)
                throw("setup: the interval's chord must project under 4 x widthPx (16 px)");
            if (!Draw3D::PathChevronFits(s.cam, path.geom, 0, 5.9, 4)) throw("The shared rule must keep the hairpin's mark");
            p.Write(s);
            uint arms = 0;
            for (uint i = 0; i < p.counts[3]; i++) if ((p.U8(p.at[3] + 48 * i + 43) & 8) != 0) arms++;
            if (arms != 2) throw("Expected one 2-arm mark on the hairpin, got " + arms + " arms");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    [Test]
    void Chevron_NewLayerPerPath(Tests::Context@ ctx) {
        PacketProbe p;
        try {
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
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    [Test]
    void Bad_ColorDefaultsDashed(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            p.Write(PacketScene("{'id':'p','kind':'path','color':'bad','points':[[0,0,20],[10,0,20]]}"));
            if (p.counts[3] != 2 || p.counts[4] != 1 || p.U16(p.at[3] + 40) != 0xFFFF || p.U16(p.at[3] + 88) != 0)
                throw("Expected an undashed halo and dashed core");
            uint d = p.at[4];
            if (p.F(d) != 2 || p.F(d + 4) != 1.5f || p.F(d + 8) != 0 || p.U8(d + 12) != 0)
                throw("Expected the static 'bad' dash style");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    [Test]
    void SortBackToFront_TiesByCreatedSeq(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            auto s = PacketScene("{'id':'a','kind':'box','center':[0,0,20],'size':[2,2,2],'outline':false,'color':'#FF0000'},"
                "{'id':'b','kind':'box','center':[0,0,20],'size':[2,2,2],'outline':false,'color':'#00FF00'},"
                "{'id':'c','kind':'box','center':[0,0,20],'size':[2,2,2],'outline':false,'color':'#0000FF'},"
                "{'id':'d','kind':'box','center':[0,0,30],'size':[2,2,2],'outline':false,'color':'#FFFFFF'}");
            s.objs[0].sceneSeq = 3;
            s.objs[1].sceneSeq = 1;
            s.objs[2].sceneSeq = 1;
            p.Write(s);
            if (p.counts[2] != 4 || p.counts[1] != 144) throw("Expected four translucent boxes");
            const array<uint> rgb = {0x292929, 0x002900, 0x290000, 0x000029};
            for (uint i = 0; i < 4; i++) {
                uint r = p.at[2] + i * 16;
                if (p.U32(r) != 36 * i || p.U32(r + 4) != 36 || (p.U32(p.at[1] + 36 * i * 16 + 12) & 0xFFFFFF) != rgb[i])
                    throw("Wrong range order or coverage at " + i);
            }
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    [Test]
    void Colour_ConvertedToLinear(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            auto s = PacketScene("{'id':'p','kind':'path','points':[[0,0,20],[10,0,20]],'stroke':{'halo':false}}");
            s.objs[0].color = vec4(0.5f, 0.5f, 0.5f, 1);
            p.Write(s);
            if (p.counts[3] != 1) throw("Expected one grey stroke");
            for (uint i = 0; i < 3; i++) AssertNear(p.U8(p.at[3] + 36 + i) / 255.0f, 0.214f, 1.0f / 255, "linear grey");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    // T17 (R77): the scene's layer rides on every record: the solid triangle's normal.w (byte 15),
    // the translucent range's world bit (4) and the stroke flags' world bit (16).
    [Test]
    void LayerBits_PerRecord(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            const string objs = "{'id':'solid','kind':'box','center':[0,0,20],'size':[2,2,2],'fill':{'opacity':1},'outline':false},"
                "{'id':'trans','kind':'box','center':[0,0,24],'size':[2,2,2],'fill':{'opacity':0.4},'outline':{}}";
            p.Write(PacketScene(objs, null, "world"));
            if (p.counts[0] == 0 || p.counts[1] == 0 || p.counts[2] != 1 || p.counts[3] == 0)
                throw("setup: expected solid, translucent, range and stroke records, got " + p.counts[0] + "/" + p.counts[1]
                    + "/" + p.counts[2] + "/" + p.counts[3]);
            if (p.U8(p.at[0] + 15) != 1) throw("World solid triangles must set byte 15 (normal.w)");
            if ((p.U32(p.at[2] + 8) & 4) == 0) throw("World translucent ranges must set the world bit 4");
            for (uint i = 0; i < p.counts[3]; i++)
                if ((p.U8(p.at[3] + 48 * i + 43) & 16) == 0) throw("World stroke segments must set flag 16 at segment " + i);
            p.Write(PacketScene(objs, null, "overlay"));
            if (p.U8(p.at[0] + 15) != 0 || (p.U32(p.at[2] + 8) & 4) != 0) throw("Overlay records must carry no world bits");
            for (uint i = 0; i < p.counts[3]; i++)
                if ((p.U8(p.at[3] + 48 * i + 43) & 16) != 0) throw("Overlay stroke carries the world bit at segment " + i);
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    // T17: two layers in one frame keep the translucent range sort exactly (distance, sceneSeq, order);
    // the world bit changes a range's flags, not its place.
    [Test]
    void Sort_InterleavesLayers(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            Draw3D::SceneStore store;
            OkOut(store.Create("mcp", CreateReq("wld", "'layer':'world','scope':'session','startPaused':true,'fade':0,"
                "'objects':[{'id':'a','kind':'box','center':[0,0,20],'size':[2,2,2],'outline':false,'color':'#FF0000'}]")), "world");
            OkOut(store.Create("mcp", CreateReq("ovr", "'layer':'overlay','scope':'session','startPaused':true,'fade':0,"
                "'objects':[{'id':'b','kind':'box','center':[0,0,20],'size':[2,2,2],'outline':false,'color':'#00FF00'}]")), "overlay");
            auto s = Draw3D::FrameSnapshot();
            @s.cam = PacketCam();
            Draw3D::EvalScene(s, store.scenes[0], Draw3D::SceneCache(), 1000, null);
            Draw3D::EvalScene(s, store.scenes[1], Draw3D::SceneCache(), 1000, null);
            s.empty = s.objs.IsEmpty();
            p.Write(s);
            if (p.counts[2] != 2 || p.counts[1] != 72) throw("Expected two translucent boxes as two ranges, got " + p.counts[2]);
            // Same distance, same createdSeq order: the world scene's range first (admission order breaks the tie).
            if (p.U32(p.at[2]) != 0 || p.U32(p.at[2] + 4) != 36) throw("Range 0 must be the world scene's box");
            if ((p.U32(p.at[2] + 8) & 4) == 0) throw("Range 0 must carry the world bit");
            if (p.U32(p.at[2] + 16) != 36 || p.U32(p.at[2] + 20) != 36) throw("Range 1 must start at vertex 36 with 36 vertices");
            if ((p.U32(p.at[2] + 24) & 4) != 0) throw("Range 1 (overlay) must not carry the world bit");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }
}
#endif
