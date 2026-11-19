namespace Draw3D {
    // One frame's camera (spec 01 § The frame pipeline, step 2). camVp is the Camera dependency's matrix
    // (w < 0 in front), used for NanoVG; nativeVp is -camVp for the DLL (spec 03 § Matrix convention).
    class CamSnap {
        bool ok;
        mat4 camVp;
        mat4 nativeVp;
        vec3 pos;
        vec3 dir;
        float fovDeg;
        float nearZ;
        float farZ;
        vec4 viewport;   // x, y, width, height in px
        float pxScale;   // viewport height / 1080: px values are relative to 1080
        float focalPx;   // px per metre at 1 m depth, vertically
        uint frame;
    }

    uint g_camFrames = 0;

    bool Finite(float f) {
        return !Math::IsNaN(f) && !Math::IsInf(f);
    }

    bool Finite(const vec3 &in v) {
        return Finite(v.x) && Finite(v.y) && Finite(v.z);
    }

    bool FiniteMat(const mat4 &in m) {
        return Finite(m.xx) && Finite(m.xy) && Finite(m.xz) && Finite(m.xw)
            && Finite(m.yx) && Finite(m.yy) && Finite(m.yz) && Finite(m.yw)
            && Finite(m.zx) && Finite(m.zy) && Finite(m.zz) && Finite(m.zw)
            && Finite(m.tx) && Finite(m.ty) && Finite(m.tz) && Finite(m.tw);
    }

    // The Camera dependency's reconstruction, copied from Openplanet/Plugins/Camera/Main.as (RenderEarly).
    // Never throws: bad input gives ok == false.
    CamSnap@ CamFromValues(const iso4 &in loc, float fovDeg, float aspect, float nearZ, float farZ, const vec4 &in viewport) {
        auto c = CamSnap();
        c.fovDeg = fovDeg;
        c.nearZ = nearZ;
        c.farZ = farZ;
        c.viewport = viewport;
        c.pxScale = viewport.w / 1080.0f;
        c.pos = vec3(loc.tx, loc.ty, loc.tz);
        if (!Finite(fovDeg) || !Finite(aspect) || !Finite(nearZ) || !Finite(farZ) || !Finite(c.pos)
            || !(fovDeg > 0) || !(aspect > 0) || !(nearZ > 0) || !(farZ > nearZ)
            || !Finite(viewport.x) || !Finite(viewport.y) || !(viewport.z > 0) || !(viewport.w > 0)
            || !Finite(viewport.z) || !Finite(viewport.w))
            return c;
        mat4 projection = mat4::Perspective(fovDeg, aspect, nearZ, farZ);
        mat4 translation = mat4::Translate(c.pos);
        mat4 rotation = mat4::Inverse(mat4::Inverse(translation) * mat4(loc));
        c.camVp = projection * mat4::Inverse(translation * rotation);
        // -vp. The diagonal matrix is the same in either constructor order.
        c.nativeVp = c.camVp * mat4(vec4(-1, 0, 0, 0), vec4(0, -1, 0, 0), vec4(0, 0, -1, 0), vec4(0, 0, 0, -1));
        // The diagonal yy of a perspective matrix is cot(yFov / 2), whatever the fov unit.
        c.focalPx = Math::Abs(projection.yy) * viewport.w * 0.5f;
        // Forward from vp alone: the direction d with clip x = clip y = 0 and w < 0, so pos + t·d stays at
        // the viewport centre. Directions ignore translation, and the basis images avoid any layout guess.
        vec4 bx = c.camVp * vec4(1, 0, 0, 0), by = c.camVp * vec4(0, 1, 0, 0), bz = c.camVp * vec4(0, 0, 1, 0);
        vec3 h = Math::Cross(vec3(bx.x, by.x, bz.x), vec3(bx.y, by.y, bz.y));
        if (Math::Dot(vec3(bx.w, by.w, bz.w), h) > 0) h = h * -1.0f;
        float len = h.Length();
        if (!(len > 0) || !Finite(len)) return c;
        c.dir = h / len;
        c.ok = FiniteMat(c.camVp) && Finite(c.dir) && Finite(c.focalPx) && c.focalPx > 0;
        return c;
    }

    // The current camera, found as Openplanet/Plugins/Camera/Main.as FindCurrentCamera and RenderEarly do:
    // the last viewport camera that is not an overlay, and the draw rectangle scaled to the display.
    CamSnap@ ReadCamera() {
        auto app = GetApp();
        CHmsCamera@ cam = null;
        auto viewport = app is null ? null : app.Viewport;
        if (viewport !is null) {
            for (int i = int(viewport.Cameras.Length) - 1; i >= 0; i--) {
                auto camera = viewport.Cameras[i];
                if (camera is null || camera.m_IsOverlay3d) continue;
                @cam = camera;
                break;
            }
        }
        if (cam is null) {
            auto none = CamSnap();
            none.frame = ++g_camFrames;
            return none;
        }
        vec2 topLeft = 1 - (cam.DrawRectMax + 1) / 2;
        vec2 bottomRight = 1 - (cam.DrawRectMin + 1) / 2;
        vec2 dispSize = Display::GetSize();
        vec2 xy = topLeft * dispSize;
        vec2 zw = dispSize * (bottomRight - topLeft);
        auto c = CamFromValues(cam.Location, cam.Fov, cam.Width_Height, cam.NearZ, cam.FarZ, vec4(xy.x, xy.y, zw.x, zw.y));
        c.frame = ++g_camFrames;
        return c;
    }

    // Camera/Impl.as convention: screen = viewport.xy + (r.xy / r.w + 1) / 2 · viewport.zw, with r = vp · p.
    // w < 0 is in front of the camera, w > 0 behind; w == 0 cannot be projected and returns false.
    bool ProjectCam(CamSnap@ c, vec3 world, vec2 &out px, float &out w) {
        px = vec2();
        w = 0;
        if (c is null || !c.ok) return false;
        vec4 r = c.camVp * world;
        w = r.w;
        if (r.w == 0 || !Finite(r.w)) return false;
        px = vec2(c.viewport.x, c.viewport.y) + (vec2(r.x, r.y) / r.w + 1) / 2 * vec2(c.viewport.z, c.viewport.w);
        return Finite(px.x) && Finite(px.y);
    }

    // The 64 wire bytes: -vp as xx xy xz xw, yx yy yz yw, zx zy zz zw, tx ty tz tw, with no transpose.
    array<float> WireMatrix(CamSnap@ c) {
        array<float> r;
        if (c is null) return r;
        mat4 m = c.nativeVp;
        r = {m.xx, m.xy, m.xz, m.xw, m.yx, m.yy, m.yz, m.yw, m.zx, m.zy, m.zz, m.zw, m.tx, m.ty, m.tz, m.tw};
        return r;
    }
}
