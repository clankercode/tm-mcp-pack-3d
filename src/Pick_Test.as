#if DEV
namespace Tests {
    // Pick.as: synthetic-camera tests (no game state). FixedCam is Camera3D_Test's asymmetric camera.

    void Pick_SkipReason(Draw3D::PickHit@ hit, const string &in reason) {
        if (hit is null) throw("Expected a PickHit, got null");
        if (hit.ok) throw("Expected no hit, got world " + hit.world.x + "," + hit.world.y + "," + hit.world.z);
        if (hit.reason != reason) throw("Expected reason " + reason + ", got " + hit.reason);
    }

    [Test]
    void DepthToViewZ_EndpointsAndMonotonic(Tests::Context@ ctx) {
        const float n = 0.1f, f = 5000.0f;
        AssertNear(Draw3D::DepthToViewZ(1.0f, n, f), n, 1e-4f, "dz 1 at near");
        AssertNear(Draw3D::DepthToViewZ(0.0f, n, f), f, 1e-3f, "dz 0 at far");
        // dz descending from 1 (near) to 0 (far): ws grows monotonically.
        float prev = 0;
        for (int i = 20; i >= 0; i--) {
            float dz = float(i) / 20.0f;
            float ws = Draw3D::DepthToViewZ(dz, n, f);
            if (!(ws >= prev)) throw("ws must grow as dz falls, dz " + dz + ": " + ws + " after " + prev);
            prev = ws;
            // The inverse round-trips at float precision.
            float back = Draw3D::ViewZToDepth(ws, n, f);
            AssertNear(back, dz, 1e-5f, "ViewZToDepth at dz " + dz);
        }
        if (Draw3D::DepthToViewZ(-1.0f, n, f) != 0) throw("Negative dz must give 0 (caller treats as no hit)");
        if (Draw3D::ViewZToDepth(-1.0f, n, f) != 0) throw("ViewZToDepth must reject ws <= 0");
    }

    [Test]
    void ClipW_IsNegatedForwardDistance(Tests::Context@ ctx) {
        // The relation the picker's t-solve relies on: camVp's w of pos + dir·d is -d.
        auto c = FixedCam();
        for (int i = 0; i < 16; i++) {
            float d = 2.0f + float(i * i) * 1.9f;
            vec4 r = c.camVp * vec4(c.pos + c.dir * d, 1);
            AssertNear(r.w, -d, 1e-3f * Math::Max(1.0f, d), "clip w at depth " + d);
        }
    }

    [Test]
    void PixelRay_PassesThroughProjectedPixel(Tests::Context@ ctx) {
        auto c = FixedCam();
        vec2 vp = vec2(c.viewport.z, c.viewport.w);
        for (int i = 0; i < 25; i++) {
            // A grid over the viewport plus one point well outside it.
            vec2 px = vec2(c.viewport.x + vp.x * (float((i * 3) % 5) / 4.0f),
                           c.viewport.y + vp.y * (float((i * 7) % 5) / 4.0f));
            if (i == 24) px = vec2(c.viewport.x - 400, c.viewport.y + vp.y + 900);
            vec3 p1, dir;
            if (!Draw3D::PixelRay(c, px, p1, dir)) throw("PixelRay rejected pixel " + i);
            if (Math::Abs(dir.Length() - 1) > 1e-4f) throw("dir must be unit, pixel " + i);
            // Convention-independent checks: the ray origin itself projects back to the pixel
            // (loose tolerance — the ndc.z=0 point can sit kilometres away in float32)...
            vec2 back;
            float w;
            if (!Draw3D::ProjectCam(c, p1, back, w)) throw("Ray origin must project, pixel " + i);
            AssertNear(back.x, px.x, 0.1f, "origin x round-trip, pixel " + i);
            AssertNear(back.y, px.y, 0.1f, "origin y round-trip, pixel " + i);
            // ...and so does the point 100 m in front (clip w = -100) along the ray, whichever way
            // dir points relative to the camera's forward.
            vec4 rw = c.camVp * vec4(dir, 0);
            vec4 r1 = c.camVp * vec4(p1, 1);
            if (rw.w == 0 || r1.w == 0) throw("Degenerate ray against camVp, pixel " + i);
            float t = (-100.0f - r1.w) / rw.w;
            vec3 deep = p1 + dir * t;
            if (!Draw3D::ProjectCam(c, deep, back, w)) throw("The 100 m point must project, pixel " + i);
            AssertNear(back.x, px.x, 0.1f, "100 m x round-trip, pixel " + i);
            AssertNear(back.y, px.y, 0.1f, "100 m y round-trip, pixel " + i);
            if (!(w < 0)) throw("The 100 m point must be in front, pixel " + i + " (w " + w + ")");
            AssertNear(-w, 100.0f, 0.05f, "100 m point clip w, pixel " + i);
        }
    }

    [Test]
    void PickAtPixel_RecoversSurfacePoints(Tests::Context@ ctx) {
        auto c = FixedCam();
        for (int i = 0; i < 12; i++) {
            // Sample points like Camera3D_Test, at depths from 2 m to ~1.4 km.
            vec3 right = Math::Cross(c.dir, vec3(0, 1, 0)).Normalized();
            vec3 up = Math::Cross(right, c.dir).Normalized();
            float d = 2.0f + float(i * i) * 12.0f;
            float a = float((i * 7) % 11 - 5) / 11.0f;
            float b = float((i * 5) % 9 - 4) / 9.0f;
            vec3 p = c.pos + c.dir * d + right * (a * d) + up * (b * d);
            vec2 px;
            float w;
            if (!Draw3D::ProjectCam(c, p, px, w) || !(w < 0)) throw("Test setup: point " + i + " must project");
            float dz = Draw3D::ViewZToDepth(d, c.nearZ, c.farZ);
            if (!(dz > 0 && dz <= 1)) throw("Test setup: dz out of range at point " + i + ": " + dz);
            auto hit = Draw3D::PickAtPixel(c, px, dz);
            if (!hit.ok) throw("Point " + i + " (depth " + d + "): expected a hit, reason " + hit.reason);
            float err = (hit.world - p).Length();
            if (!(err < 1e-3f * Math::Max(1.0f, d))) throw("Point " + i + ": recovered " + err + " m off at depth " + d);
            AssertNear(hit.ws, d, 1e-3f * Math::Max(1.0f, d), "ws, point " + i);
            // The hit projects back onto the pixel exactly (PickAtPixel already checked; assert tighter here).
            vec2 back;
            float bw;
            if (!Draw3D::ProjectCam(c, hit.world, back, bw)) throw("Hit " + i + " must project");
            AssertNear(back.x, px.x, 0.01f, "hit x, point " + i);
            AssertNear(back.y, px.y, 0.01f, "hit y, point " + i);
        }
    }

    [Test]
    void PickAtPixel_FailClosed(Tests::Context@ ctx) {
        auto c = FixedCam();
        vec2 px = vec2(c.viewport.x + c.viewport.z / 2, c.viewport.y + c.viewport.w / 2);
        Pick_SkipReason(Draw3D::PickAtPixel(null, px, 0.5f), "no_camera");
        auto bad = Draw3D::CamSnap();
        Pick_SkipReason(Draw3D::PickAtPixel(bad, px, 0.5f), "no_camera");
        Pick_SkipReason(Draw3D::PickAtPixel(c, px, 0.0f), "no_hit");
        Pick_SkipReason(Draw3D::PickAtPixel(c, px, -0.25f), "no_hit");
        // NaN needs no case of its own: it fails `dz > 0` exactly like the negative dz above, and
        // the game compiler rejects a literal 0/0 at compile time (see todo-cover-cases-next.txt).
        // Beyond-far depths encode as NEGATIVE dz (ViewZToDepth leaves [0,1] past far), so the
        // depth-range guard surfaces as no_hit, not bad_depth.
        float past = Draw3D::ViewZToDepth(c.farZ * 1.001f, c.nearZ, c.farZ);
        if (!(past < 0)) throw("Test setup: expected a negative dz past the far plane, got " + past);
        Pick_SkipReason(Draw3D::PickAtPixel(c, px, past), "no_hit");
        // dz above 1 (inside the near plane) is out of the depth range: bad_depth.
        Pick_SkipReason(Draw3D::PickAtPixel(c, px, 1.5f), "bad_depth");
    }

    [Test]
    void PickAtPixel_LiveCameraIsSafe(Tests::Context@ ctx) {
        // Live seam: whatever the machine's camera state is, the picker must return, not throw.
        auto c = Draw3D::ReadCamera();
        auto hit = Draw3D::PickAtPixel(c, vec2(960, 540), 0.5f);
        if (hit is null) throw("PickAtPixel must always return a PickHit");
        if (hit.ok && !Draw3D::Finite(hit.world)) throw("A reported hit must be finite");
        print("Pick live: ok=" + hit.ok + " reason=" + hit.reason + " ws=" + hit.ws);
    }
}
#endif
