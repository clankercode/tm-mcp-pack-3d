#if DEV
namespace Tests {
    [Test]
    void SegmentCrossingNear_Clipped(Tests::Context@ ctx) {
        auto c = FrameCam();
        vec3 back = c.pos - c.dir, front = c.pos + c.dir;
        vec3 a, b;
        if (!Draw3D::ClipSegmentCam(back, front, c, a, b)) throw("crossing segment must survive");
        vec2 px;
        float w;
        if (!Draw3D::ProjectCam(c, a, px, w) || w >= 0) throw("clipped endpoint must not project mirrored");
        AssertNear(w, -c.nearZ, 1e-5f, "clipped endpoint at near plane");
        AssertNear(px.x, 960, 1e-3f, "clipped endpoint x");
        AssertNear(px.y, 540, 1e-3f, "clipped endpoint y");
        AssertNear((b - front).Length(), 0, 0, "front endpoint unchanged");
        if (!Draw3D::ClipSegmentCam(front, back, c, b, a)) throw("reversed crossing segment must survive");
        AssertNear((b - front).Length(), 0, 0, "reversed front endpoint unchanged");
    }

    [Test]
    void PolygonBehind_Empty(Tests::Context@ ctx) {
        auto c = FrameCam();
        vec3 p = c.pos - c.dir;
        array<vec3> poly = {p, p + vec3(1, 0, 0), p + vec3(0, 1, 0)};
        if (!Draw3D::ClipPolygonCam(poly, c).IsEmpty()) throw("polygon entirely behind the camera must be empty");
        poly[0] = c.pos + c.dir;
        auto clipped = Draw3D::ClipPolygonCam(poly, c);
        if (clipped.Length != 3) throw("one front vertex should leave a triangle");
        for (uint i = 0; i < clipped.Length; i++) {
            vec4 clip = c.camVp * clipped[i];
            if (clip.w > -c.nearZ + 1e-5f) throw("clipped polygon contains a vertex behind the near plane");
        }
    }

    [Test]
    void SphereCenterBehind_Culled(Tests::Context@ ctx) {
        auto c = FrameCam();
        auto o = Draw3D::SphereObj();
        auto e = Draw3D::EvalObj();
        @e.o = o;
        e.resolved = true;
        e.center = c.pos + c.dir * (c.nearZ * 0.5f);
        e.radius = o.radiusM;
        Draw3D::Classify(e, c);
        if (e.state != "partial") throw("setup: sphere straddles the near plane");
        float w;
        vec2 px;
        Draw3D::ProjectCam(c, e.center, px, w);
        if (Draw3D::VectorSphereRadius(w, o, c) != 0) throw("sphere whose centre is behind the near plane must not draw");
        AssertNear(Draw3D::VectorSphereRadius(-2, o, c), c.focalPx * o.radiusM / 2, 1e-4f,
            "front sphere radius projects at center depth");
    }
    vec3 TestRoutePoint(Draw3D::CamSnap@ c, float x, float y) {
        return c.pos + c.dir * 10 - c.right * (10 * x / c.focalPxX) - c.up * (10 * y / c.focalPx);
    }

    Draw3D::VectorRoute@ TestRoute(Draw3D::CamSnap@ c, const array<vec3> &in points, const string &in cap) {
        auto o = Draw3D::PathObj();
        o.startCap = cap;
        o.endCap = cap;
        string err;
        @o.geom = Draw3D::BuildPath(points, false, false, err);
        if (o.geom is null) throw("setup: path failed: " + err);
        auto e = Draw3D::EvalObj();
        e.reveal = 1;
        return Draw3D::VectorRoute(o, e, c);
    }

    [Test]
    void Chevron_HairpinKeepsMark(Tests::Context@ ctx) {
        auto c = FrameCam();
        vec3 p = TestRoutePoint(c, 0, 0);
        auto r = TestRoute(c, {p, TestRoutePoint(c, 60, 0), TestRoutePoint(c, 50, 20), p}, "none");
        if (!r.ChevronIntervalFits(r.lo, r.hi, 4)) throw("hairpin projects long enough despite its zero chord");
        if (r.ChevronIntervalFits(r.lo, r.lo + (r.hi - r.lo) / 100, 4)) throw("tiny intervals should still be skipped");
    }

    [Test]
    void Arrow_TrimCrossesShortSpans(Tests::Context@ ctx) {
        auto c = FrameCam();
        auto r = TestRoute(c, {TestRoutePoint(c, 0, 0), TestRoutePoint(c, 3, 0),
            TestRoutePoint(c, 37, 0), TestRoutePoint(c, 40, 0)}, "arrow");
        vec3 a, b, tangent;
        Draw3D::Sample(r.g, r.coreLo, a, tangent);
        Draw3D::Sample(r.g, r.coreHi, b, tangent);
        vec2 px;
        float w;
        Draw3D::ProjectCam(c, a, px, w);
        AssertNear(px.x, 970.4f, 0.01f, "start arrow: cut at 2.6 × 4 px, not at the end of the first span");
        Draw3D::ProjectCam(c, b, px, w);
        AssertNear(px.x, 989.6f, 0.01f, "end arrow: cut at 2.6 × 4 px, not at the start of the last span");
    }

    [Test]
    void NearClip_LongSpanDoesNotCancel(Tests::Context@ ctx) {
        auto c = Draw3D::CamFromValues(iso4(mat4::Translate(vec3())), 70, 16.0f / 9, 0.0005f, 50000, vec4(0, 0, 1920, 1080));
        vec3 back = c.dir * -20000, front = c.dir * 20000;
        vec3 a, b;
        if (!Draw3D::ClipSegmentCam(back, front, c, a, b)) throw("straddling 40 km span should survive");
        vec2 px;
        float w;
        if (!Draw3D::ProjectCam(c, a, px, w) || w >= 0) throw("crossing rounded to w=0 instead of the near plane");
        AssertNear(w, -0.0005f, 1e-6f, "near depth for a long straddling span");
        double t0, t1;
        if (!Draw3D::VectorDashSpan(c, back, front, 4, t0, t1)) throw("long straddling dash span should survive");
    }
}
#endif
