#if DEV
namespace Draw3D {
    // DEV debug picker math: world position of the scene surface under a viewport pixel, from the held
    // scene-depth (HyperZ) texel the debug export reads back (2026-11-22). Pure and fail-closed; the
    // conventions are the depth test's (spec 02 § The depth test) and Camera3D's:
    // - a HyperZ texel dz linearises to view distance ws = nearZ·farZ / (dz·(farZ − nearZ) + nearZ);
    //   reversed-Z: dz is 1 at the near plane, → 0 at the far plane, dz ≤ 0 means no geometry (sky).
    // - camVp's clip w is the forward distance negated (w < 0 in front); the native matrix is -camVp,
    //   so the shader's viewZ (native clip w) equals +ws for the surface at this texel.
    // Every caller-visible failure names a reason; nothing here throws or touches the game.

    class PickHit {
        bool ok;
        vec3 world;
        float ws;        // view distance of the scene surface, metres (0 when !ok)
        string reason;   // when !ok: no_camera, bad_pixel, no_hit, bad_depth, degenerate_ray, off_ray
    }

    // The depth test's linearisation and its inverse (tests use both directions).
    float DepthToViewZ(float dz, float nearZ, float farZ) {
        float denom = dz * (farZ - nearZ) + nearZ;
        if (!(denom > 0)) return 0;
        return nearZ * farZ / denom;
    }

    float ViewZToDepth(float ws, float nearZ, float farZ) {
        if (!(ws > 0)) return 0;
        return (nearZ * farZ / ws - nearZ) / (farZ - nearZ);
    }

    // A ray through one viewport pixel: two distinct world points that project to it, through
    // Inverse(camVp). The clip points are (q·W, q·W, z, W) with ndc.z 0 (W -1, z 0) and 0.5
    // (W -2, z -1) — different ndc.z, so genuinely different points (equal ndc.z would be one
    // projective point and a zero-length ray). p1 + t·dir is the ray; which end is closer to the
    // camera depends on the matrix's z-row convention, so callers must not assume a direction.
    // Works for pixels outside the viewport too; the caller decides what to do with those.
    bool PixelRay(CamSnap@ c, vec2 px, vec3 &out p1, vec3 &out dir) {
        p1 = vec3();
        dir = vec3();
        if (c is null || !c.ok) return false;
        if (!(c.viewport.z > 0) || !(c.viewport.w > 0)) return false;
        float qx = (px.x - c.viewport.x) * 2.0f / c.viewport.z - 1.0f;
        float qy = (px.y - c.viewport.y) * 2.0f / c.viewport.w - 1.0f;
        if (!Finite(qx) || !Finite(qy)) return false;
        mat4 inv = mat4::Inverse(c.camVp);
        if (!FiniteMat(inv)) return false;
        vec4 a = inv * vec4(qx * -1.0f, qy * -1.0f, 0.0f, -1.0f);
        vec4 b = inv * vec4(qx * -2.0f, qy * -2.0f, -1.0f, -2.0f);
        if (a.w == 0 || b.w == 0 || !Finite(a.w) || !Finite(b.w)) return false;
        vec3 w1 = vec3(a.x, a.y, a.z) / a.w;
        vec3 w2 = vec3(b.x, b.y, b.z) / b.w;
        if (!Finite(w1) || !Finite(w2)) return false;
        dir = w2 - w1;
        float len = dir.Length();
        if (!(len > 0) || !Finite(len)) return false;
        p1 = w1;
        dir = dir / len;
        return true;
    }

    // The world point of the scene surface seen at pixel px, given its HyperZ texel value dz.
    // Solves w(t) = -ws along the ray (clip w is affine in world position); t is signed and may be
    // negative (the ray origin's depth depends on the matrix's z-row convention), so the checks are
    // finiteness, ws inside the depth range, and a round-trip through ProjectCam that must land back
    // on the pixel with clip w ≈ -ws. Anything else is rejected with a reason.
    PickHit@ PickAtPixel(CamSnap@ c, vec2 px, float dz) {
        auto hit = PickHit();
        hit.reason = "no_camera";
        if (c is null || !c.ok) return hit;
        vec3 p1, dir;
        if (!PixelRay(c, px, p1, dir)) {
            hit.reason = "degenerate_ray";
            return hit;
        }
        hit.reason = "no_hit";
        if (!(dz > 0)) return hit;  // also catches NaN (all comparisons false)
        hit.reason = "bad_depth";
        if (!Finite(dz) || dz > 1.0f) return hit;  // beyond the near plane is no geometry either
        float ws = DepthToViewZ(dz, c.nearZ, c.farZ);
        if (!Finite(ws) || !(ws >= c.nearZ * 0.999f) || !(ws < c.farZ * 1.0001f)) return hit;
        vec4 rw = c.camVp * vec4(dir, 0);
        if (rw.w == 0 || !Finite(rw.w)) return hit;
        vec4 r1 = c.camVp * vec4(p1, 1);
        if (r1.w == 0 || !Finite(r1.w)) return hit;
        float t = (-ws - r1.w) / rw.w;
        if (!Finite(t)) return hit;
        vec3 world = p1 + dir * t;
        hit.reason = "off_ray";
        if (!Finite(world)) return hit;
        vec2 back;
        float backW;
        if (!ProjectCam(c, world, back, backW)) return hit;
        float tol = 0.5f + 0.001f * Math::Max(Math::Abs(px.x), Math::Abs(px.y));
        if (Math::Abs(back.x - px.x) > tol || Math::Abs(back.y - px.y) > tol) return hit;
        if (Math::Abs(backW + ws) > 0.001f * Math::Max(1.0f, ws)) return hit;
        hit.ok = true;
        hit.world = world;
        hit.ws = ws;
        hit.reason = "";
        return hit;
    }
}
#endif
