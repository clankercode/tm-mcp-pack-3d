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
        float focalPxX;  // px per metre at 1 m depth, horizontally (projection and viewport aspects can differ)
        // World direction in which clip x grows; this is SCREEN LEFT (w < 0 in front). Screen right is -right.
        vec3 right;
        vec3 up;         // camera-space unit axis in world space, from vp
        float tanX;      // half-extent of the frustum per metre of depth, horizontally and vertically
        float tanY;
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
        FillCam(c, loc, fovDeg, aspect, nearZ, farZ, viewport);
        return c;
    }

    // Fills c in place (the snapshot pool reuses one CamSnap per slot).
    void FillCam(CamSnap@ c, const iso4 &in loc, float fovDeg, float aspect, float nearZ, float farZ, const vec4 &in viewport) {
        c.ok = false;
        c.camVp = mat4::Identity();
        c.nativeVp = mat4::Identity();
        c.dir = vec3();
        c.right = vec3();
        c.up = vec3();
        c.focalPx = 0;
        c.focalPxX = 0;
        c.tanX = 0;
        c.tanY = 0;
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
            return;
        mat4 projection = mat4::Perspective(fovDeg, aspect, nearZ, farZ);
        mat4 translation = mat4::Translate(c.pos);
        mat4 rotation = mat4::Inverse(mat4::Inverse(translation) * mat4(loc));
        c.camVp = projection * mat4::Inverse(translation * rotation);
        // -vp. The diagonal matrix is the same in either constructor order.
        c.nativeVp = c.camVp * mat4(vec4(-1, 0, 0, 0), vec4(0, -1, 0, 0), vec4(0, 0, -1, 0), vec4(0, 0, 0, -1));
        // The diagonals xx and yy of a perspective matrix are cot(xFov / 2) and cot(yFov / 2).
        c.focalPx = Math::Abs(projection.yy) * viewport.w * 0.5f;
        c.focalPxX = Math::Abs(projection.xx) * viewport.z * 0.5f;
        c.tanX = 1.0f / Math::Abs(projection.xx);
        c.tanY = 1.0f / Math::Abs(projection.yy);
        // Camera axes from vp alone. The images of the world basis give each clip row as a world vector
        // (directions ignore translation, so no layout guess is needed). Forward d has clip x = clip y = 0
        // and w < 0, so pos + t·d stays at the viewport centre. right and up are the clip-x and clip-y rows
        // with their forward part removed: the directions in which clip x and clip y grow.
        vec4 bx = c.camVp * vec4(1, 0, 0, 0), by = c.camVp * vec4(0, 1, 0, 0), bz = c.camVp * vec4(0, 0, 1, 0);
        vec3 rowX = vec3(bx.x, by.x, bz.x), rowY = vec3(bx.y, by.y, bz.y), rowW = vec3(bx.w, by.w, bz.w);
        vec3 h = Math::Cross(rowX, rowY);
        if (Math::Dot(rowW, h) > 0) h = h * -1.0f;
        float len = h.Length();
        if (!(len > 0) || !Finite(len)) return;
        c.dir = h / len;
        c.right = rowX - c.dir * Math::Dot(rowX, c.dir);
        c.up = rowY - c.dir * Math::Dot(rowY, c.dir);
        float rl = c.right.Length(), ul = c.up.Length();
        if (!(rl > 0) || !(ul > 0)) return;
        c.right = c.right / rl;
        c.up = c.up / ul;
        c.ok = FiniteMat(c.camVp) && Finite(c.dir) && Finite(c.right) && Finite(c.up) && Finite(c.focalPx) && c.focalPx > 0
            && Finite(c.focalPxX) && c.focalPxX > 0;
    }

    // The last viewport camera that is not an overlay: Openplanet/Plugins/Camera/Main.as FindCurrentCamera.
    CHmsCamera@ ScanCamera() {
        auto app = GetApp();
        auto viewport = app is null ? null : app.Viewport;
        if (viewport is null) return null;
        for (int i = int(viewport.Cameras.Length) - 1; i >= 0; i--) {
            auto camera = viewport.Cameras[i];
            if (camera !is null && !camera.m_IsOverlay3d) return camera;
        }
        return null;
    }

    // Spec 01: Camera::GetCurrent(), the dependency's camera from its RenderEarly. Before the dependency's
    // first RenderEarly it is null while the viewport already has a camera, so the scan is the fallback.
    CHmsCamera@ CurrentCamera() {
        auto cam = Camera::GetCurrent();
        return cam !is null ? cam : ScanCamera();
    }

    // Fills c from the current camera, with the draw rectangle scaled to the display as Camera/Main.as
    // RenderEarly does. No camera gives ok == false.
    void ReadCameraInto(CamSnap@ c) {
        auto cam = CurrentCamera();
        if (cam is null) {
            c.ok = false;
        } else {
            vec2 topLeft = 1 - (cam.DrawRectMax + 1) / 2;
            vec2 bottomRight = 1 - (cam.DrawRectMin + 1) / 2;
            vec2 dispSize = Display::GetSize();
            vec2 xy = topLeft * dispSize;
            vec2 zw = dispSize * (bottomRight - topLeft);
            FillCam(c, cam.Location, cam.Fov, cam.Width_Height, cam.NearZ, cam.FarZ, vec4(xy.x, xy.y, zw.x, zw.y));
        }
        c.frame = ++g_camFrames;
    }

    CamSnap@ ReadCamera() {
        auto c = CamSnap();
        ReadCameraInto(c);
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
