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
}
#endif
