namespace Draw3D {
    // The camera is exactly the origin for homogeneous x, y and w. Use the matrix's
    // linear part on a camera-relative input, without its rounded translation terms.
    vec3 VectorClipPoint(CamSnap@ c, const vec3 &in p) {
        vec4 delta(float(double(p.x) - double(c.pos.x)), float(double(p.y) - double(c.pos.y)),
                   float(double(p.z) - double(c.pos.z)), 0);
        vec4 clip = c.camVp * delta;
        return vec3(clip.x, clip.y, clip.w);
    }

    float VectorW(CamSnap@ c, const vec3 &in p) { return VectorClipPoint(c, p).z; }

    bool VectorProjectClip(CamSnap@ c, const vec3 &in clip, vec2 &out px) {
        if (!Finite(clip) || !(clip.z < 0)) return false;
        px = vec2(c.viewport.x, c.viewport.y) + (vec2(clip.x, clip.y) / clip.z + 1) / 2 * vec2(c.viewport.z, c.viewport.w);
        return Finite(px.x) && Finite(px.y);
    }

    vec3 VectorLerp(const vec3 &in a, const vec3 &in b, double t) {
        return vec3(float(double(a.x) + (double(b.x) - double(a.x)) * t),
                    float(double(a.y) + (double(b.y) - double(a.y)) * t),
                    float(double(a.z) + (double(b.z) - double(a.z)) * t));
    }

    double VectorNearT(float wa, float wb, float nearZ) {
        return (-double(nearZ) - double(wa)) / (double(wb) - double(wa));
    }

    bool VectorNearRange(float wa, float wb, float nearZ, double &out ta, double &out tb) {
        if (!Finite(wa) || !Finite(wb) || (wa > -nearZ && wb > -nearZ)) return false;
        ta = wa > -nearZ ? VectorNearT(wa, wb, nearZ) : 0.0;
        tb = wb > -nearZ ? VectorNearT(wa, wb, nearZ) : 1.0;
        return true;
    }

    vec3 VectorNearClip(const vec3 &in a, const vec3 &in b, double t, float nearZ) {
        vec3 point = VectorLerp(a, b, t);
        point.z = -nearZ;
        return point;
    }

    // Input is world space; output is homogeneous (clip x, clip y, clip w), not world-space
    // floats, which cannot represent a sub-millimetre near-plane offset far from the origin.
    bool ClipSegmentCam(const vec3 &in a, const vec3 &in b, CamSnap@ c, vec3 &out clippedA, vec3 &out clippedB) {
        double ta, tb;
        return VectorClipSpan(c, a, b, clippedA, clippedB, ta, tb);
    }

    bool VectorClipSpan(CamSnap@ c, const vec3 &in a, const vec3 &in b, vec3 &out ca, vec3 &out cb,
                        double &out ta, double &out tb) {
        if (c is null || !c.ok) return false;
        return VectorClipSpanAt(c, VectorClipPoint(c, a), VectorClipPoint(c, b), ca, cb, ta, tb);
    }

    // The same near cut from the span's clip points (VectorClipPoint), for callers that already hold them.
    bool VectorClipSpanAt(CamSnap@ c, const vec3 &in x, const vec3 &in y, vec3 &out ca, vec3 &out cb,
                          double &out ta, double &out tb) {
        if (c is null || !c.ok) return false;
        if (!Finite(x) || !Finite(y) || !VectorNearRange(x.z, y.z, c.nearZ, ta, tb)) return false;
        ca = ta == 0.0 ? x : VectorNearClip(x, y, ta, c.nearZ);
        cb = tb == 1.0 ? y : VectorNearClip(x, y, tb, c.nearZ);
        return true;
    }

    void VectorPutPoint(array<vec3>@ poly, uint i, const vec3 &in p) {
        if (i == poly.Length) poly.InsertLast(p);
        else poly[i] = p;
    }

    uint ClipPolygonInto(const array<vec3> &in poly, CamSnap@ c, array<vec3>@ outPoly) {
        if (c is null || !c.ok || poly.IsEmpty()) return 0;
        array<vec3> clip(poly.Length);
        for (uint i = 0; i < poly.Length; i++) clip[i] = VectorClipPoint(c, poly[i]);
        return ClipPolygonClipInto(clip, c, outPoly);
    }

    // The same near cut from the polygon's clip points (VectorClipPoint).
    uint ClipPolygonClipInto(const array<vec3> &in poly, CamSnap@ c, array<vec3>@ outPoly) {
        uint n = 0;
        if (c is null || !c.ok || poly.IsEmpty()) return 0;
        vec3 a = poly[poly.Length - 1];
        float wa = a.z;
        for (uint i = 0; i < poly.Length; i++) {
            vec3 b = poly[i];
            float wb = b.z;
            if (!Finite(a) || !Finite(b)) return 0;
            bool ina = wa <= -c.nearZ, inb = wb <= -c.nearZ;
            if (ina != inb && wa != -c.nearZ && wb != -c.nearZ)
                VectorPutPoint(outPoly, n++, VectorNearClip(a, b, VectorNearT(wa, wb, c.nearZ), c.nearZ));
            if (inb) VectorPutPoint(outPoly, n++, b);
            a = b;
            wa = wb;
        }
        return n;
    }

    array<vec3> ClipPolygonCam(const array<vec3> &in poly, CamSnap@ c) {
        array<vec3> outPoly;
        uint n = ClipPolygonInto(poly, c, outPoly);
        outPoly.Resize(n);
        return outPoly;
    }

    void VectorBegin(CamSnap@ c) {
        nvg::Save();
        VectorSetup(c);
    }

    void VectorSetup(CamSnap@ c) {
        nvg::Reset();
        nvg::Scissor(c.viewport.x, c.viewport.y, c.viewport.z, c.viewport.w);
        nvg::LineCap(nvg::LineCapType::Butt);
        nvg::LineJoin(nvg::LineCapType::Round);
    }

    vec4 VectorAlpha(vec4 color, float alpha) {
        color.w *= alpha;
        return color;
    }

    vec4 VectorColor(EvalObj@ e) {
        // The snapshot stores unpremultiplied sRGB, as expected by NanoVG. Only the native writer linearizes.
        return VectorAlpha(e.color, e.alpha);
    }

    vec4 VectorDark(float alpha) { return vec4(12.0f / 255, 14.0f / 255, 18.0f / 255, alpha); }

    void VectorStroke(float width, const vec4 &in color) {
        if (!(width > 0 && color.w > 0)) return;
        nvg::StrokeWidth(width);
        nvg::StrokeColor(color);
        nvg::Stroke();
    }

    void VectorCircle(const vec2 &in center, float radius, const vec4 &in color) {
        nvg::BeginPath();
        nvg::Circle(center, radius);
        nvg::FillColor(color);
        nvg::Fill();
    }

    bool VectorProjectSegment(CamSnap@ c, const vec3 &in a, const vec3 &in b, vec2 &out x, vec2 &out y) {
        vec3 ca, cb;
        return ClipSegmentCam(a, b, c, ca, cb) && VectorProjectClip(c, ca, x) && VectorProjectClip(c, cb, y);
    }

    // Build a single NanoVG stroke per layer. Break at near cuts and dash gaps, but not at a visible join.
    class VectorStrokePath {
        vec2 last;
        bool open;
        // AddClip: the previous span's unclipped end and its pixel, reused when the next span starts there.
        vec3 lastClip;
        bool haveLastClip;

        void Add(const vec2 &in a, const vec2 &in b, bool join = true) {
            if ((b - a).LengthSquared() < 1e-8f) return;
            if (!open || !join || (a - last).LengthSquared() > 1e-6f) nvg::MoveTo(a);
            nvg::LineTo(b);
            last = b;
            open = true;
        }

        void Add(CamSnap@ c, const vec3 &in a, const vec3 &in b, bool join = true) {
            if (c is null || !c.ok) { open = false; return; }
            AddClip(c, VectorClipPoint(c, a), VectorClipPoint(c, b), join);
        }

        // From the span's clip points: each vertex is transformed once (T14b, R76).
        void AddClip(CamSnap@ c, const vec3 &in x, const vec3 &in y, bool join = true) {
            vec3 ca, cb;
            double ta, tb;
            vec2 p, q;
            bool reuse = haveLastClip && x.x == lastClip.x && x.y == lastClip.y && x.z == lastClip.z;
            haveLastClip = false;
            if (!VectorClipSpanAt(c, x, y, ca, cb, ta, tb)) { open = false; return; }
            if (reuse && ta == 0.0) p = last;
            else if (!VectorProjectClip(c, ca, p)) { open = false; return; }
            if (!VectorProjectClip(c, cb, q)) { open = false; return; }
            Add(p, q, join && x.z <= -c.nearZ);
            if (y.z > -c.nearZ) open = false;
            else { lastClip = y; haveLastClip = last == q; }
        }
    }

    // Restrict dash iteration to what may touch the viewport. t is linear in world space, not screen space.
    bool VectorScreenAxis(float a, float b, float lo, float hi, float &out first, float &out last) {
        if (a == b) { first = 0; last = 1; return a >= lo && a <= hi; }
        float u = (lo - a) / (b - a), v = (hi - a) / (b - a);
        first = Math::Max(0.0f, Math::Min(u, v));
        last = Math::Min(1.0f, Math::Max(u, v));
        return first <= last;
    }

    float VectorWorldT(float t, float wa, float wb) {
        return t * wa / ((1 - t) * wb + t * wa);
    }

    // Project the near-clipped span and keep its original world fractions for dash phase, caps and reveal.
    bool VectorProjectedSpan(CamSnap@ c, const vec3 &in a, const vec3 &in b, vec2 &out x, vec2 &out y,
                             double &out ta, double &out tb, float &out w0, float &out w1) {
        vec3 ca, cb;
        if (!VectorClipSpan(c, a, b, ca, cb, ta, tb)) return false;
        w0 = ca.z;
        w1 = cb.z;
        return VectorProjectClip(c, ca, x) && VectorProjectClip(c, cb, y);
    }

    bool VectorDashBounds(CamSnap@ c, const vec3 &in ca, const vec3 &in cb, float pad,
                          double &out first, double &out last) {
        vec2 x, y;
        if (!VectorProjectClip(c, ca, x) || !VectorProjectClip(c, cb, y)) return false;
        vec4 v = c.viewport;
        float x0, x1, y0, y1;
        if (!VectorScreenAxis(x.x, y.x, v.x - pad, v.x + v.z + pad, x0, x1)
            || !VectorScreenAxis(x.y, y.y, v.y - pad, v.y + v.w + pad, y0, y1)) return false;
        first = VectorWorldT(Math::Max(x0, y0), ca.z, cb.z);
        last = VectorWorldT(Math::Min(x1, y1), ca.z, cb.z);
        return first < last;
    }

    bool VectorDashSpan(CamSnap@ c, const vec3 &in a, const vec3 &in b, float pad,
                        double &out first, double &out last) {
        vec3 ca, cb;
        double ta, tb, lo, hi;
        if (!VectorClipSpan(c, a, b, ca, cb, ta, tb) || !VectorDashBounds(c, ca, cb, pad, lo, hi)) return false;
        first = ta + (tb - ta) * lo;
        last = ta + (tb - ta) * hi;
        return first < last;
    }

    // The start of the "on" interval containing s: on-intervals start at phase + k·period, as in the native
    // shader and the producer (coverage of s − phaseM), so a growing phase scrolls the dashes forward.
    double VectorOnStart(double s, Dash@ dash, double phase) {
        double period = double(dash.onM) + double(dash.offM);
        return phase + FloorD((s - phase) / period) * period;
    }

    // From the span's clip points (VectorClipPoint): each vertex is transformed once by the caller (T14b, R76).
    void VectorDashLineClip(VectorStrokePath@ path, CamSnap@ c, const vec3 &in x, const vec3 &in y,
                            double s0, double s1, Dash@ dash, double phase, float width, bool join = true) {
        vec3 ca, cb;
        double ta, tb, head, tail;
        path.haveLastClip = false;
        if (!VectorClipSpanAt(c, x, y, ca, cb, ta, tb) || !VectorDashBounds(c, ca, cb, width, head, tail)) {
            path.open = false;
            return;
        }
        double length = s1 - s0;
        double nearStart = s0 + length * ta, nearLength = length * (tb - ta);
        double first = nearStart + nearLength * head, last = nearStart + nearLength * tail;
        double period = double(dash.onM) + double(dash.offM);
        for (double on = VectorOnStart(first, dash, phase); on < last; on += period) {
            double lo = on > first ? on : first, hi = on + dash.onM < last ? on + dash.onM : last;
            if (hi <= lo) continue;
            vec2 p, q;
            if (VectorProjectClip(c, VectorLerp(ca, cb, (lo - nearStart) / nearLength), p)
                && VectorProjectClip(c, VectorLerp(ca, cb, (hi - nearStart) / nearLength), q))
                path.Add(p, q, join && lo == s0);
            join = false;
        }
        if (last < s1 || s1 >= VectorOnStart(s1, dash, phase) + dash.onM) path.open = false;
    }

    float VectorSphereRadius(float w, SphereObj@ o, CamSnap@ c) {
        if (w > -c.nearZ) return 0;
        return Math::Max(o.minRadiusPx * c.pxScale, c.focalPx * o.radiusM / -w);
    }

    void VectorSphere(EvalObj@ e, CamSnap@ c, const vec4 &in color) {
        auto o = cast<SphereObj>(e.o);
        vec2 center;
        float w;
        if (!ProjectCam(c, e.center, center, w) || w > -c.nearZ || w < -c.farZ) return;
        float r = VectorSphereRadius(w, o, c);
        if (!(r > 0)) return;
        vec4 shade(color.x * 0.55f, color.y * 0.55f, color.z * 0.55f, color.w);
        nvg::BeginPath();
        nvg::Circle(center, r);
        nvg::FillPaint(nvg::RadialGradient(center - vec2(0.32f, 0.32f) * r, r * 0.12f, r * 1.15f, color, shade));
        nvg::Fill();
        VectorStroke(o.outlinePx * c.pxScale, VectorDark(color.w));
    }

    void VectorRing(EvalObj@ e, CamSnap@ c, const vec4 &in color) {
        auto o = cast<RingObj>(e.o);
        vec3 n = o.normal.Normalized();
        vec3 u = Math::Cross(n, Math::Abs(n.y) < 0.9f ? vec3(0, 1, 0) : vec3(1, 0, 0)).Normalized() * (o.radiusM * e.pulse);
        vec3 v = Math::Cross(n, u);
        vec3 start = e.center + u, a = start;
        nvg::BeginPath();
        VectorStrokePath path;
        bool closed = VectorW(c, a) <= -c.nearZ;
        for (uint i = 1; i <= 48; i++) {
            float angle = Math::PI * 2 * (float(i) / 48);
            vec3 b = i == 48 ? start : e.center + u * Math::Cos(angle) + v * Math::Sin(angle);
            path.Add(c, a, b);
            closed = closed && VectorW(c, b) <= -c.nearZ;
            a = b;
        }
        if (closed && path.open) nvg::ClosePath();
        VectorStroke(o.widthPx * c.pxScale, VectorAlpha(color, e.pulseAlpha));
    }

    const array<uint> kVectorBoxFaces = {0,4,6,2, 1,3,7,5, 0,1,5,4, 2,6,7,3, 0,2,3,1, 4,5,7,6};

    // Render is serial and does not yield; one scratch set serves every box and face.
    // g_vectorCornerClip: each corner transformed once (VectorClipPoint) for every face and edge (T14b, R76).
    array<vec3> g_vectorCorners(8), g_vectorCornerClip(8), g_vectorFace(4), g_vectorClipped(5);
    array<float> g_vectorFaceDepths(6);
    array<uint> g_vectorFaceOrder(6);

    bool VectorBoxFace(CamSnap@ c, const vec4 &in color) {
        uint count = ClipPolygonClipInto(g_vectorFace, c, g_vectorClipped);
        if (count < 3) return false;
        nvg::BeginPath();
        for (uint j = 0; j < count; j++) {
            vec2 px;
            if (!VectorProjectClip(c, g_vectorClipped[j], px)) return false;
            if (j == 0) nvg::MoveTo(px);
            else nvg::LineTo(px);
        }
        nvg::ClosePath();
        nvg::FillColor(color);
        nvg::Fill();
        return true;
    }

    vec3 VectorDirection(const mat4 &in m, const vec3 &in p) {
        vec4 q = m * vec4(p.x, p.y, p.z, 0);
        return vec3(q.x, q.y, q.z);
    }

    void VectorBox(EvalObj@ e, CamSnap@ c, const vec4 &in color) {
        auto o = cast<BoxObj>(e.o);
        vec3 size = o.oriented ? o.size : o.max - o.min;
        mat4 rot;
        if (o.oriented) rot = BoxRotation(o);
        auto@ corners = g_vectorCorners;
        for (uint i = 0; i < 8; i++) {
            vec3 p = size * vec3((i & 1) != 0 ? 0.5f : -0.5f, (i & 2) != 0 ? 0.5f : -0.5f, (i & 4) != 0 ? 0.5f : -0.5f);
            if (o.oriented) p = VectorDirection(rot, p);
            corners[i] = e.center + p;
            g_vectorCornerClip[i] = VectorClipPoint(c, corners[i]);
        }
        if (o.fill && o.fillOpacity > 0) {
            // Select the front shell (the inner shell when enclosed); four coplanar vertices per face.
            vec3 eye = c.pos - e.center;
            if (o.oriented) eye = VectorDirection(mat4::Inverse(rot), eye);
            bool inside = Math::Abs(eye.x) < size.x * 0.5f && Math::Abs(eye.y) < size.y * 0.5f && Math::Abs(eye.z) < size.z * 0.5f;
            auto@ depths = g_vectorFaceDepths;
            auto@ faces = g_vectorFaceOrder;
            uint faceCount = 0;
            for (uint i = 0; i < 6; i++) {
                uint f = i * 4;
                vec3 a = corners[kVectorBoxFaces[f]], b = corners[kVectorBoxFaces[f + 1]];
                vec3 d = corners[kVectorBoxFaces[f + 2]];
                float side = Math::Dot(Math::Cross(b - a, d - a), c.pos - a);
                if (inside ? side >= 0 : side <= 0) continue;
                vec3 rel = (a + d) * 0.5f - c.pos;
                depths[i] = rel.LengthSquared();
                uint j = faceCount++;
                while (j > 0 && depths[faces[j - 1]] < depths[i]) {
                    faces[j] = faces[j - 1];
                    j--;
                }
                faces[j] = i;
            }
            for (uint i = 0; i < faceCount; i++) {
                uint f = faces[i] * 4;
                for (uint j = 0; j < 4; j++) g_vectorFace[j] = g_vectorCornerClip[kVectorBoxFaces[f + j]];
                VectorBoxFace(c, VectorAlpha(color, o.fillOpacity));
            }
        }
        if (!o.outline) return;
        VectorStrokePath edges;
        nvg::BeginPath();
        float width = o.outlineWidthPx * c.pxScale;
        for (uint i = 0; i < 8; i++) {
            for (uint bit = 1; bit <= 4; bit *= 2) {
                if ((i & bit) != 0) continue;
                vec3 x = g_vectorCornerClip[i], y = g_vectorCornerClip[i | bit];
                if (o.outlineDash is null) edges.AddClip(c, x, y, false);
                else VectorDashLineClip(edges, c, x, y, 0, PathEdgeLength(corners[i], corners[i | bit]), o.outlineDash,
                    e.dashPhase, width, false);
            }
        }
        VectorStroke(width, VectorAlpha(color, 0.95f));
    }

    bool ScreenTangent(CamSnap@ c, const vec3 &in p, const vec3 &in tangent, vec2 &out dir) {
        // Derivative of clip.xy / clip.w, evaluated at p (no second perspective divide).
        vec4 a = c.camVp * p, b = c.camVp * vec4(tangent.x, tangent.y, tangent.z, 0);
        dir = (vec2(b.x, b.y) * a.w - vec2(a.x, a.y) * b.w) * vec2(c.viewport.z, c.viewport.w);
        float len = dir.Length();
        if (!(len > 0) || !Finite(len)) return false;
        dir /= len;
        return true;
    }

    // Spec 02 § Strokes and caps: a chevron is drawn only if its "on" interval [from, to] projects to at
    // least 4 × width px ALONG the path (the summed projected, near-clipped sub-spans, not the chord, so a
    // hairpin keeps its mark). The vector renderer and the native producer share it to skip identically.
    bool PathChevronFits(CamSnap@ cam, PathGeom@ g, double from, double to, float width) {
        uint i = 0, last = g.cum.Length - 1;
        while (last - i > 1) {
            uint mid = i + (last - i) / 2;
            if (g.cum[mid] <= from) i = mid;
            else last = mid;
        }
        if (cam is null || !cam.ok) return false;
        float length = 0;
        // Perf step 2: a knot's clip point is the same for the span that ends there and the span that starts there,
        // so it is computed once (VectorProjectSegment's arithmetic on the same values: the sum is unchanged).
        vec3 carry;
        bool haveCarry = false;
        for (; i + 1 < g.cum.Length && g.cum[i] < to; i++) {
            double sa = g.cum[i], sb = g.cum[i + 1];
            vec3 p = g.pts[i], q = g.pts[(i + 1) % g.pts.Length];
            bool cutA = sa < from, cutB = sb > to;
            vec3 xa = haveCarry && !cutA ? carry : VectorClipPoint(cam, cutA ? VectorLerp(p, q, (from - sa) / (sb - sa)) : p);
            vec3 xb = VectorClipPoint(cam, cutB ? VectorLerp(p, q, (to - sa) / (sb - sa)) : q);
            carry = xb;
            haveCarry = !cutB;
            vec3 ca, cb;
            double ta, tb;
            vec2 x, y;
            if (VectorClipSpanAt(cam, xa, xb, ca, cb, ta, tb) && VectorProjectClip(cam, ca, x) && VectorProjectClip(cam, cb, y)) {
                length += (y - x).Length();
                if (length >= 4 * width) return true;
            }
        }
        return false;
    }

    class VectorCap {
        string kind;
        vec2 tip, dir, base;
        float width;
        float trim;

        vec2 Base() { return base; }

        double FitArrow(const vec2 &in p, double trimmedEnd, double originalEnd) {
            vec2 chord = tip - p;
            float len = chord.Length();
            // A reversal can make the chord vanish despite consuming the entire trim distance.
            // Ignore subpixel rounding noise and keep the original core if no head will draw.
            if (!(len > 0.01f) || !Finite(len)) {
                width = 0;
                return originalEnd;
            }
            base = p;
            dir = chord / len;
            return trimmedEnd;
        }

        void Draw(float extra, bool tube, const vec4 &in color) {
            if (!(width > 0) || kind == "none") return;
            if (kind != "arrow") {
                VectorCircle(tip, width * (kind == "dot" && !tube ? 1.0f : 0.5f) + extra, color);
                return;
            }
            vec2 side(-dir.y, dir.x);
            nvg::BeginPath();
            nvg::MoveTo(tip);
            nvg::LineTo(base + side * (1.5f * width));
            nvg::LineTo(base - side * (1.5f * width));
            nvg::ClosePath();
            nvg::FillColor(color);
            nvg::Fill();
            VectorStroke(2 * extra, color);
        }
    }

    // The route is a distance interval on the flattened PathGeom. Clipping and reveal
    // leave the original metre coordinates intact, including for reveal from the end.
    class VectorRoute {
        PathObj@ o;
        PathGeom@ g;
        CamSnap@ cam;
        double lo, hi, coreLo, coreHi, phase;
        bool loop, tube;
        VectorCap start, end;

        VectorRoute(PathObj@ o, EvalObj@ e, CamSnap@ c) {
            @this.o = o;
            @g = o.geom;
            @cam = c;
            phase = e.dashPhase;
            tube = o.style == "tube";
            bool fromEnd = o.reveal !is null && o.reveal.from == "end";
            lo = fromEnd ? (1.0 - e.reveal) * g.length : 0.0;
            hi = fromEnd ? g.length : e.reveal * g.length;
            loop = o.closed && e.reveal >= 1;
            if (!loop) {
                Endpoint(start, o.startCap, lo);
                Endpoint(end, o.endCap, hi);
            }
            coreLo = CoreEnd(true);
            coreHi = CoreEnd(false);
        }

        float Width(float w) {
            return tube ? o.diameterM * cam.focalPx / Math::Max(cam.nearZ, -w) : o.widthPx * cam.pxScale;
        }

        void Endpoint(VectorCap@ cap, const string &in kind, double s) {
            if (kind == "none") return;
            vec3 p, tangent;
            Sample(g, s, p, tangent);
            vec4 v = cam.viewport;
            vec2 px;
            vec3 clip = VectorClipPoint(cam, p);
            float w = clip.z;
            if (!VectorProjectClip(cam, clip, px) || w < -cam.farZ || w > -cam.nearZ
                || px.x < v.x || px.x > v.x + v.z || px.y < v.y || px.y > v.y + v.w) return;
            cap.kind = kind;
            cap.tip = px;
            cap.width = Width(w);
            cap.trim = kind == "arrow" ? cap.width * (tube ? 2.0f : 2.6f) : 0;
        }

        uint SpanAt(double s) {
            uint a = 0, b = g.cum.Length - 1;
            while (b - a > 1) {
                uint m = a + (b - a) / 2;
                if (g.cum[m] <= s) a = m;
                else b = m;
            }
            return a;
        }

        void RouteSpan(uint i, double lo, double hi, double &out from, double &out to,
                       vec3 &out a, vec3 &out b) {
            double sa = g.cum[i], sb = g.cum[i + 1];
            from = sa < lo ? lo : sa;
            to = sb > hi ? hi : sb;
            vec3 p = g.pts[i], q = g.pts[(i + 1) % g.pts.Length];
            a = from == sa ? p : VectorLerp(p, q, (from - sa) / (sb - sa));
            b = to == sb ? q : VectorLerp(p, q, (to - sa) / (sb - sa));
        }

        bool ChevronIntervalFits(double from, double to, float width) {
            return PathChevronFits(cam, g, from, to, width);
        }

        // Consume projected spans from that endpoint, then convert the partial span back to metres.
        double CoreEnd(bool first) {
            VectorCap@ cap = first ? start : end;
            float remaining = cap.trim;
            double originalEnd = first ? lo : hi;
            if (!(remaining > 0)) return originalEnd;
            int i = int(SpanAt(originalEnd));
            vec2 base = cap.tip;
            for (; i >= 0 && uint(i + 1) < g.cum.Length; i += first ? 1 : -1) {
                double from, to, ta, tb;
                vec3 a, b;
                RouteSpan(uint(i), lo, hi, from, to, a, b);
                if (from >= to) {
                    if (!first && from == hi) continue; // exact join: start on its incoming span
                    break;
                }
                vec2 x, y;
                float w0, w1;
                // Never trim a disconnected run across the near plane.
                if (!VectorProjectedSpan(cam, a, b, x, y, ta, tb, w0, w1))
                    return cap.FitArrow(base, first ? from : to, originalEnd);
                float span = (y - x).Length();
                if (span >= remaining) {
                    float u = first ? remaining / span : 1 - remaining / span;
                    double trimmedEnd = from + (to - from) * (ta + (tb - ta) * VectorWorldT(u, w0, w1));
                    return cap.FitArrow(x + (y - x) * u, trimmedEnd, originalEnd);
                }
                remaining -= span;
                base = first ? y : x;
                if (first && tb < 1.0) return cap.FitArrow(base, from + (to - from) * tb, originalEnd);
                if (!first && ta > 0.0) return cap.FitArrow(base, from + (to - from) * ta, originalEnd);
            }
            return cap.FitArrow(base, first ? hi : lo, originalEnd);
        }

        void ChevronMarks(const vec4 &in color) {
            Dash@ dash = o.dash;
            if (dash is null || dash.kind != "chevron") return;
            float width = o.widthPx * cam.pxScale, arm = 1.5f * width / Math::Sqrt(2.0f);
            double period = double(dash.onM) + double(dash.offM);
            nvg::BeginPath();
            for (double on = VectorOnStart(lo, dash, phase); on < hi; on += period) {
                double mid = on + double(dash.onM) * 0.5;
                if (mid < lo || mid > hi) continue;
                if (!ChevronIntervalFits(on > lo ? on : lo, on + dash.onM < hi ? on + dash.onM : hi, width)) continue;
                vec3 p, tangent;
                vec2 tip, dir;
                Sample(g, mid, p, tangent);
                float w;
                if (!ProjectCam(cam, p, tip, w) || w > -cam.nearZ || !ScreenTangent(cam, p, tangent, dir)) continue;
                vec2 side(-dir.y, dir.x);
                nvg::MoveTo(tip + (side - dir) * arm);
                nvg::LineTo(tip);
                nvg::LineTo(tip - (side + dir) * arm);
            }
            VectorStroke(width, VectorDark(color.w));
        }

        void Layer(bool halo, const vec4 &in color) {
            bool dashed = o.dash !is null && o.dash.kind == "dash" && (!halo || tube);
            float width = (halo ? o.haloWidthPx : o.widthPx) * cam.pxScale;
            float extra = halo ? (tube ? cam.pxScale : Math::Max(0.0f, (o.haloWidthPx - o.widthPx) * cam.pxScale * 0.5f)) : 0;
            VectorStrokePath route;
            if (!tube) nvg::BeginPath();
            bool uncut = loop && !dashed;
            // Each span vertex is transformed once: a span starting on a vertex reuses the previous span's end.
            vec3 next;
            bool haveNext = false;
            for (uint i = SpanAt(coreLo); coreLo < coreHi && i + 1 < g.cum.Length && g.cum[i] < coreHi; i++) {
                double from, to;
                vec3 a, b;
                RouteSpan(i, coreLo, coreHi, from, to, a, b);
                vec3 x = haveNext && from == g.cum[i] ? next : VectorClipPoint(cam, a), y = VectorClipPoint(cam, b);
                haveNext = to == g.cum[i + 1];
                next = y;
                float wa = x.z, wb = y.z;
                uncut = uncut && wa <= -cam.nearZ && wb <= -cam.nearZ;
                if (wa > -cam.nearZ && wb > -cam.nearZ) { route.open = false; continue; }
                if (tube) {
                    width = Width((Math::Min(wa, -cam.nearZ) + Math::Min(wb, -cam.nearZ)) * 0.5f) + 2 * extra;
                    nvg::BeginPath();
                    route.open = false;
                }
                if (dashed) VectorDashLineClip(route, cam, x, y, from, to, o.dash, phase, width);
                else route.AddClip(cam, x, y);
                if (tube) {
                    VectorStroke(width, color);
                    // Varying-width strokes are submitted separately; join only at actual vertices.
                    if ((to < coreHi || loop) && to == g.cum[i + 1] && wb <= -cam.nearZ
                        && (!dashed || to < VectorOnStart(to, o.dash, phase) + o.dash.onM)) {
                        float w;
                        vec2 join;
                        if (ProjectCam(cam, b, join, w)) VectorCircle(join, Width(w) * 0.5f + extra, color);
                    }
                }
            }
            if (!tube) {
                if (uncut && route.open) nvg::ClosePath();
                VectorStroke(width, color);
            }
            start.Draw(extra, tube, color);
            end.Draw(extra, tube, color);
        }
    }

    void VectorPath(EvalObj@ e, CamSnap@ c, const vec4 &in color) {
        auto o = cast<PathObj>(e.o);
        VectorRoute route(o, e, c);
        if (route.tube) route.Layer(true, VectorDark(color.w));
        else if (o.halo) route.Layer(true, VectorAlpha(VectorDark(color.w), o.haloOpacity));
        route.Layer(false, color);
        route.ChevronMarks(color);
    }

    class VectorItem {
        uint index;
        float distSq;
        uint64 seq;
        void Set(uint index, EvalObj@ e, CamSnap@ c) {
            this.index = index;
            distSq = (e.center - c.pos).LengthSquared();
            seq = e.sceneSeq;
        }
        int opCmp(const VectorItem@ other) const {
            if (distSq != other.distSq) return distSq > other.distSq ? -1 : 1;
            if (seq != other.seq) return seq < other.seq ? -1 : 1;
            return index < other.index ? -1 : index > other.index ? 1 : 0;
        }
    }

    array<VectorItem@> g_vectorItems;
    uint g_vectorBudgetSkipped;
    const double kVectorWorkLimit = 8192; // guard a single pathological object as well as the frame budget

    double VectorWork(EvalObj@ e) {
        auto path = cast<PathObj>(e.o);
        if (path !is null) {
            double work = double(path.geom.cum.Length);
            if (path.dash !is null) work += e.reveal * path.geom.length / (double(path.dash.onM) + double(path.dash.offM));
            return work;
        }
        auto box = cast<BoxObj>(e.o);
        if (box !is null && box.outline && box.outlineDash !is null) {
            vec3 size = box.oriented ? box.size : box.max - box.min;
            return 24 + 4 * double(size.x + size.y + size.z) / (double(box.outlineDash.onM) + double(box.outlineDash.offM));
        }
        return e.o.kind == "ring" ? 48 : e.o.kind == "box" ? 24 : 1;
    }

    // The vector renderer has no depth, so a world scene is skipped, never x-ray (R77): nothing from a
    // skipped scene is admitted (marks; callouts are skipped in the callout pass).
    uint VectorAdmit(FrameSnapshot@ s) {
        uint count = 0;
        double work = 0;
        for (uint i = 0; i < s.objs.Length; i++) {
            auto e = s.objs[i];
            if (e is null || e.o is null) continue;
            if (SceneSkipped(e.scene)) continue;
            if (e.state != kStOnscreen && e.state != kStPartial && e.state != kStTooSmall) continue;
            if (!(e.alpha * e.color.w > 0) || e.o.kind == "callout") continue;
            auto path = cast<PathObj>(e.o);
            if (path !is null && (!(e.reveal > 0) || path.geom is null)) continue;
            // Admit a whole-object prefix in scene order before sorting for painter's order.
            work += VectorWork(e);
            if (work > kVectorWorkLimit) { g_vectorBudgetSkipped++; continue; }
            if (count == g_vectorItems.Length) g_vectorItems.InsertLast(VectorItem());
            g_vectorItems[count++].Set(i, e, s.cam);
        }
        return count;
    }

    // Test seam: how many objects the vector renderer would admit for this snapshot.
    uint VectorAdmissions(FrameSnapshot@ s) {
        if (s is null || s.cam is null || !s.cam.ok || s.empty) return 0;
        g_vectorBudgetSkipped = 0;
        return VectorAdmit(s);
    }

    void RenderVector(FrameSnapshot@ s) {
        g_vectorBudgetSkipped = 0;
        if (s is null || s.cam is null || !s.cam.ok || s.empty) return;
        uint count = VectorAdmit(s);
        if (count == 0) return;
        g_vectorItems.SortAsc(0, count);
        VectorBegin(s.cam);
        for (uint i = 0; i < count; i++) {
            auto e = s.objs[g_vectorItems[i].index];
            vec4 color = VectorColor(e);
            if (e.o.kind == "path") VectorPath(e, s.cam, color);
            else if (e.o.kind == "box") VectorBox(e, s.cam, color);
            else if (e.o.kind == "sphere") VectorSphere(e, s.cam, color);
            else if (e.o.kind == "ring") VectorRing(e, s.cam, color);
        }
        nvg::Restore();
    }
}
