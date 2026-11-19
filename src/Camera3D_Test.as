#if DEV
namespace Tests {
    // Fixed, asymmetric camera values: translated, yawed, pitched and rolled, with an off-centre viewport
    // whose aspect differs from the projection's. The translation is small so float rounding stays well
    // under the 0.01 px tolerance at 2 m.
    Draw3D::CamSnap@ FixedCam() {
        mat4 rot = mat4::Rotate(0.7f, vec3(0, 1, 0)) * mat4::Rotate(-0.3f, vec3(1, 0, 0)) * mat4::Rotate(0.1f, vec3(0, 0, 1));
        iso4 loc = iso4(mat4::Translate(vec3(12.5f, 7.25f, -20.75f)) * rot);
        return Draw3D::CamFromValues(loc, 72.5f, 1.83f, 0.1f, 5000, vec4(31, 17, 1857, 1043));
    }

    // Unit screen axes perpendicular to the camera forward.
    void CamAxes(Draw3D::CamSnap@ c, vec3 &out right, vec3 &out up) {
        right = Math::Cross(c.dir, vec3(0, 1, 0)).Normalized();
        up = Math::Cross(right, c.dir).Normalized();
    }

    // The DLL's projection (spec 03 § Matrix convention), in float as the shader runs: the 16 wire floats
    // are a row_major matrix, clip = float4(p, 1) × M, then clip.y is negated and the D3D viewport
    // transform maps NDC to pixels (y down).
    bool RefNativeProject(Draw3D::CamSnap@ c, const vec3 &in p, vec2 &out px, float &out w) {
        px = vec2();
        w = 0;
        auto m = Draw3D::WireMatrix(c);
        if (m.Length != 16) return false;
        array<float> clip(4);
        for (uint j = 0; j < 4; j++) clip[j] = p.x * m[j] + p.y * m[4 + j] + p.z * m[8 + j] + m[12 + j];
        clip[1] = -clip[1];
        w = clip[3];
        if (clip[3] == 0) return false;
        float nx = clip[0] / clip[3], ny = clip[1] / clip[3];
        px = vec2(c.viewport.x + (nx + 1) * 0.5f * c.viewport.z, c.viewport.y + (1 - ny) * 0.5f * c.viewport.w);
        return true;
    }

    // Point i of 32, 2 m to about 1.8 km along the view axis (side 1) or behind it (side -1), spread
    // laterally inside the frustum.
    vec3 CamSamplePoint(Draw3D::CamSnap@ c, int i, float side) {
        vec3 right, up;
        CamAxes(c, right, up);
        float depth = 2.0f + float(i * i) * 1.9f;
        float a = float((i * 7) % 11 - 5) / 9.0f;
        float b = float((i * 5) % 9 - 4) / 9.0f;
        return c.pos + c.dir * (depth * side) + right * (a * depth) + up * (b * depth);
    }

    [Test]
    void NativeAndCameraAgree(Tests::Context@ ctx) {
        auto c = FixedCam();
        if (c is null || !c.ok) throw("Expected the fixed camera to be ok");
        // WireMatrix is -vp in the order xx xy xz xw, yx .. yw, zx .. zw, tx .. tw.
        auto m = Draw3D::WireMatrix(c);
        if (m.Length != 16) throw("Expected 16 wire floats, got " + m.Length);
        mat4 v = c.camVp;
        array<float> neg = {-v.xx, -v.xy, -v.xz, -v.xw, -v.yx, -v.yy, -v.yz, -v.yw,
                            -v.zx, -v.zy, -v.zz, -v.zw, -v.tx, -v.ty, -v.tz, -v.tw};
        for (uint k = 0; k < 16; k++) {
            if (m[k] != neg[k]) throw("Wire float " + k + ": expected " + neg[k] + ", got " + m[k]);
        }
        for (int i = 0; i < 32; i++) {
            vec3 p = CamSamplePoint(c, i, 1);
            vec2 a, b;
            float wa, wb;
            if (!Draw3D::ProjectCam(c, p, a, wa)) throw("ProjectCam rejected point " + i + " (w " + wa + ")");
            if (!RefNativeProject(c, p, b, wb)) throw("Native reference rejected point " + i);
            AssertNear(a.x, b.x, 0.01f, "point " + i + " x");
            AssertNear(a.y, b.y, 0.01f, "point " + i + " y");
        }
    }

    [Test]
    void WSignsOpposite(Tests::Context@ ctx) {
        auto c = FixedCam();
        for (int i = 0; i < 32; i++) {
            for (int s = 0; s < 2; s++) {
                float side = s == 0 ? 1.0f : -1.0f;
                vec3 p = CamSamplePoint(c, i, side);
                vec2 a, b;
                float wa, wb;
                Draw3D::ProjectCam(c, p, a, wa);
                RefNativeProject(c, p, b, wb);
                string where = (side > 0 ? "front " : "behind ") + i;
                if (side > 0 && !(wa < 0)) throw("Camera w should be negative in front, " + where + ": " + wa);
                if (side < 0 && !(wa > 0)) throw("Camera w should be positive behind, " + where + ": " + wa);
                if (!(wa * wb < 0)) throw("Native and Camera w should have opposite signs, " + where + ": " + wa + ", " + wb);
            }
        }
    }

    [Test]
    void WZeroInvalid(Tests::Context@ ctx) {
        // At the origin with no rotation, vp is the projection alone, so a point in the camera plane has w = 0.
        auto c = Draw3D::CamFromValues(iso4(mat4::Identity()), 70, 1.5f, 0.1f, 1000, vec4(0, 0, 1920, 1080));
        vec3 p = vec3(5, 3, 0);
        vec4 r = c.camVp * p;
        if (r.w != 0) throw("Test setup: expected w = 0 exactly, got " + r.w);
        vec2 a, b;
        float wa, wb;
        if (Draw3D::ProjectCam(c, p, a, wa)) throw("ProjectCam should reject w = 0");
        if (wa != 0) throw("ProjectCam should report w = 0, got " + wa);
        if (RefNativeProject(c, p, b, wb)) throw("The native path should reject w = 0");
    }

    [Test]
    void CamDir_ProjectsToViewportCentre(Tests::Context@ ctx) {
        auto c = FixedCam();
        AssertNear(c.dir.Length(), 1, 1e-4f, "dir length");
        vec2 px;
        float w;
        if (!Draw3D::ProjectCam(c, c.pos + c.dir * 10, px, w)) throw("Expected pos + dir*10 to project");
        if (!(w < 0)) throw("Expected pos + dir*10 in front (w < 0), got " + w);
        AssertNear(px.x, c.viewport.x + c.viewport.z / 2, 0.01f, "centre x");
        AssertNear(px.y, c.viewport.y + c.viewport.w / 2, 0.01f, "centre y");
        AssertNear(c.pxScale, 1043.0f / 1080, 1e-6f, "pxScale");
    }

    [Test]
    void ReadCamera_LiveIsSafe(Tests::Context@ ctx) {
        // Live: menu (no camera) or editor. Camera::GetCurrent is preferred; the viewport scan is the fallback.
        bool viaDep = Camera::GetCurrent() !is null;
        bool viaScan = Draw3D::ScanCamera() !is null;
        auto c = Draw3D::ReadCamera();
        if (c is null) throw("ReadCamera returned null");
        print("ReadCamera live: ok=" + c.ok + " Camera::GetCurrent=" + (viaDep ? "set" : "null") + " scan=" + (viaScan ? "set" : "null"));
        if (!viaDep && !viaScan && c.ok) throw("Expected no camera to give ok == false");
        if (!c.ok) return;
        vec2 px;
        float w;
        if (!Draw3D::ProjectCam(c, c.pos + c.dir * 10, px, w) || !(w < 0)) throw("Expected pos + dir*10 in front");
        AssertNear(px.x, c.viewport.x + c.viewport.z / 2, 0.5f, "live centre x");
        AssertNear(px.y, c.viewport.y + c.viewport.w / 2, 0.5f, "live centre y");
    }
}
#endif
