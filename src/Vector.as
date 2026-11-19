namespace Draw3D {
    float VectorW(CamSnap@ c, const vec3 &in p) {
        vec4 clip = c.camVp * p;
        return clip.w;
    }

    vec3 VectorNearPoint(const vec3 &in outside, const vec3 &in inside, float wo, float wi, float nearZ) {
        return outside + (inside - outside) * ((-nearZ - wo) / (wi - wo));
    }

    // AngelScript value types can use &in and &out, but the game rejects &inout for vec3.
    bool ClipSegmentCam(const vec3 &in a, const vec3 &in b, CamSnap@ c, vec3 &out clippedA, vec3 &out clippedB) {
        if (c is null || !c.ok) return false;
        float wa = VectorW(c, a), wb = VectorW(c, b);
        if (!Finite(wa) || !Finite(wb)) return false;
        bool ina = wa <= -c.nearZ, inb = wb <= -c.nearZ;
        if (!ina && !inb) return false;
        clippedA = ina ? a : VectorNearPoint(a, b, wa, wb, c.nearZ);
        clippedB = inb ? b : VectorNearPoint(b, a, wb, wa, c.nearZ);
        return true;
    }

    array<vec3> ClipPolygonCam(const array<vec3> &in poly, CamSnap@ c) {
        array<vec3> outPoly;
        if (c is null || !c.ok || poly.IsEmpty()) return outPoly;
        vec3 a = poly[poly.Length - 1];
        float wa = VectorW(c, a);
        for (uint i = 0; i < poly.Length; i++) {
            vec3 b = poly[i];
            float wb = VectorW(c, b);
            if (!Finite(wa) || !Finite(wb)) return array<vec3>();
            bool ina = wa <= -c.nearZ, inb = wb <= -c.nearZ;
            if (ina != inb && wa != -c.nearZ && wb != -c.nearZ)
                outPoly.InsertLast(ina ? VectorNearPoint(b, a, wb, wa, c.nearZ) : VectorNearPoint(a, b, wa, wb, c.nearZ));
            if (inb) outPoly.InsertLast(b);
            a = b;
            wa = wb;
        }
        return outPoly;
    }

    void VectorBegin(CamSnap@ c) {
        nvg::Save();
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
        float wa, wb;
        return ClipSegmentCam(a, b, c, ca, cb) && ProjectCam(c, ca, x, wa) && ProjectCam(c, cb, y, wb)
            && wa < 0 && wb < 0;
    }

    // Build a single NanoVG stroke per layer. Break at near cuts and dash gaps, but not at a visible join.
    class VectorStrokePath {
        vec2 last;
        bool open;

        void Add(const vec2 &in a, const vec2 &in b, bool join = true) {
            if ((b - a).LengthSquared() < 1e-8f) return;
            if (!open || !join || (a - last).LengthSquared() > 1e-6f) nvg::MoveTo(a);
            nvg::LineTo(b);
            last = b;
            open = true;
        }

        void Add(CamSnap@ c, const vec3 &in a, const vec3 &in b, bool join = true) {
            vec2 x, y;
            if (!VectorProjectSegment(c, a, b, x, y)) { open = false; return; }
            Add(x, y, join && VectorW(c, a) <= -c.nearZ);
            if (VectorW(c, b) > -c.nearZ) open = false;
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

    // Clip the interval while retaining metres along the uncut span, so dash phase doesn't move with the camera.
    bool VectorDashSpan(CamSnap@ c, const vec3 &in a, const vec3 &in b, float pad,
                        float &out first, float &out last) {
        float wa = VectorW(c, a), wb = VectorW(c, b), nearW = -c.nearZ;
        if (!Finite(wa) || !Finite(wb) || (wa > nearW && wb > nearW)) return false;
        float ta = wa > nearW ? (nearW - wa) / (wb - wa) : 0;
        float tb = wb > nearW ? (nearW - wa) / (wb - wa) : 1;
        vec2 x, y;
        float w0, w1;
        if (!ProjectCam(c, a + (b - a) * ta, x, w0) || !ProjectCam(c, a + (b - a) * tb, y, w1)
            || w0 >= 0 || w1 >= 0) return false;
        vec4 v = c.viewport;
        float x0, x1, y0, y1;
        if (!VectorScreenAxis(x.x, y.x, v.x - pad, v.x + v.z + pad, x0, x1)
            || !VectorScreenAxis(x.y, y.y, v.y - pad, v.y + v.w + pad, y0, y1)) return false;
        first = ta + (tb - ta) * VectorWorldT(Math::Max(x0, y0), w0, w1);
        last = ta + (tb - ta) * VectorWorldT(Math::Min(x1, y1), w0, w1);
        return first < last;
    }

    double VectorOnStart(double s, Dash@ dash, double phase) {
        double period = double(dash.onM) + double(dash.offM);
        return FloorD((s + phase) / period) * period - phase;
    }

    void VectorDashLine(VectorStrokePath@ path, CamSnap@ c, const vec3 &in a, const vec3 &in b,
                        double s0, double s1, Dash@ dash, double phase, float width, bool join = true) {
        float ta, tb;
        if (!VectorDashSpan(c, a, b, width, ta, tb)) { path.open = false; return; }
        double length = s1 - s0;
        double first = s0 + length * ta, last = s0 + length * tb;
        double period = double(dash.onM) + double(dash.offM);
        for (double on = VectorOnStart(first, dash, phase); on < last; on += period) {
            double lo = on > first ? on : first, hi = on + dash.onM < last ? on + dash.onM : last;
            if (hi <= lo) continue;
            vec3 p = a + (b - a) * float((lo - s0) / length);
            vec3 q = a + (b - a) * float((hi - s0) / length);
            path.Add(c, p, q, join && lo == s0);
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

    bool VectorBoxFace(const array<vec3> &in p, CamSnap@ c, const vec4 &in color) {
        auto clipped = ClipPolygonCam(p, c);
        if (clipped.Length < 3) return false;
        nvg::BeginPath();
        for (uint j = 0; j < clipped.Length; j++) {
            vec2 px;
            float w;
            if (!ProjectCam(c, clipped[j], px, w) || w >= 0) return false;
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
        array<vec3> corners(8);
        for (uint i = 0; i < 8; i++) {
            vec3 p = size * vec3((i & 1) != 0 ? 0.5f : -0.5f, (i & 2) != 0 ? 0.5f : -0.5f, (i & 4) != 0 ? 0.5f : -0.5f);
            if (o.oriented) p = VectorDirection(rot, p);
            corners[i] = e.center + p;
        }
        if (o.fill && o.fillOpacity > 0) {
            // Select the front shell (the inner shell when enclosed); four coplanar vertices per face.
            vec3 eye = c.pos - e.center;
            if (o.oriented) eye = VectorDirection(mat4::Inverse(rot), eye);
            bool inside = Math::Abs(eye.x) < size.x * 0.5f && Math::Abs(eye.y) < size.y * 0.5f && Math::Abs(eye.z) < size.z * 0.5f;
            array<float> depths(6);
            array<uint> faces;
            for (uint i = 0; i < 6; i++) {
                uint f = i * 4;
                vec3 a = corners[kVectorBoxFaces[f]], b = corners[kVectorBoxFaces[f + 1]];
                vec3 d = corners[kVectorBoxFaces[f + 2]];
                float side = Math::Dot(Math::Cross(b - a, d - a), c.pos - a);
                if (inside ? side >= 0 : side <= 0) continue;
                vec3 rel = (a + d) * 0.5f - c.pos;
                depths[i] = rel.LengthSquared();
                uint j = faces.Length;
                while (j > 0 && depths[faces[j - 1]] < depths[i]) j--;
                faces.InsertAt(j, i);
            }
            for (uint i = 0; i < faces.Length; i++) {
                uint f = faces[i] * 4;
                array<vec3> p = {corners[kVectorBoxFaces[f]], corners[kVectorBoxFaces[f + 1]],
                                 corners[kVectorBoxFaces[f + 2]], corners[kVectorBoxFaces[f + 3]]};
                VectorBoxFace(p, c, VectorAlpha(color, o.fillOpacity));
            }
        }
        if (!o.outline) return;
        VectorStrokePath edges;
        nvg::BeginPath();
        float width = o.outlineWidthPx * c.pxScale;
        for (uint i = 0; i < 8; i++) {
            for (uint bit = 1; bit <= 4; bit *= 2) {
                if ((i & bit) != 0) continue;
                vec3 a = corners[i], b = corners[i | bit];
                if (o.outlineDash is null) edges.Add(c, a, b, false);
                else VectorDashLine(edges, c, a, b, 0, PathEdgeLength(a, b), o.outlineDash, e.dashPhase, width, false);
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

    class VectorCap {
        string kind;
        vec2 tip, dir;
        float width;
        float trim;

        void Draw(float extra, bool tube, const vec4 &in color) {
            if (!(width > 0) || kind == "none") return;
            if (kind != "arrow") {
                VectorCircle(tip, width * (kind == "dot" && !tube ? 1.0f : 0.5f) + extra, color);
                return;
            }
            vec2 side(-dir.y, dir.x);
            vec2 base = tip - dir * trim;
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
        double lo, hi, phase;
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
                Endpoint(start, o.startCap, lo, true);
                Endpoint(end, o.endCap, hi, false);
            }
        }

        float Width(float w) {
            return tube ? o.diameterM * cam.focalPx / Math::Max(cam.nearZ, -w) : o.widthPx * cam.pxScale;
        }

        void Endpoint(VectorCap@ cap, const string &in kind, double s, bool first) {
            if (kind == "none") return;
            vec3 p, tangent;
            Sample(g, s, p, tangent);
            vec4 v = cam.viewport;
            vec2 px, dir;
            float w;
            if (!ProjectCam(cam, p, px, w) || w < -cam.farZ || w > -cam.nearZ
                || px.x < v.x || px.x > v.x + v.z || px.y < v.y || px.y > v.y + v.w) return;
            if (kind == "arrow" && !ScreenTangent(cam, p, tangent, dir)) return;
            cap.kind = kind;
            cap.tip = px;
            cap.dir = first ? dir * -1.0f : dir;
            cap.width = Width(w);
            cap.trim = kind == "arrow" ? cap.width * (tube ? 2.0f : 2.6f) : 0;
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
                vec3 a, b, p, tangent;
                Sample(g, on > lo ? on : lo, a, tangent);
                Sample(g, on + dash.onM < hi ? on + dash.onM : hi, b, tangent);
                vec2 x, y, tip, dir;
                if (!VectorProjectSegment(cam, a, b, x, y) || (y - x).LengthSquared() < 16 * width * width) continue;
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

        // Trim against each arrow's base plane for spans at the corresponding visible endpoint.
        bool Trim(double from, double to, const vec3 &in a, const vec3 &in b, float wa, float wb,
                  float &out t0, float &out t1) {
            t0 = 0; t1 = 1;
            float trim0 = from == lo ? start.trim : 0, trim1 = to == hi ? end.trim : 0;
            if (!(trim0 > 0 || trim1 > 0)) return true;
            vec2 x, y;
            if (!VectorProjectSegment(cam, a, b, x, y)) return false;
            float span = (y - x).Length();
            if (!(span > trim0 + trim1)) return false;
            float na = Math::Min(wa, -cam.nearZ), nb = Math::Min(wb, -cam.nearZ);
            float ta = wa > -cam.nearZ ? (-cam.nearZ - wa) / (wb - wa) : 0;
            float tb = wb > -cam.nearZ ? (-cam.nearZ - wa) / (wb - wa) : 1;
            t0 = ta + (tb - ta) * VectorWorldT(trim0 / span, na, nb);
            t1 = ta + (tb - ta) * VectorWorldT(1 - trim1 / span, na, nb);
            return true;
        }

        void Layer(bool halo, const vec4 &in color) {
            bool dashed = o.dash !is null && o.dash.kind == "dash" && (!halo || tube);
            float width = (halo ? o.haloWidthPx : o.widthPx) * cam.pxScale;
            float extra = halo ? (tube ? cam.pxScale : Math::Max(0.0f, (o.haloWidthPx - o.widthPx) * cam.pxScale * 0.5f)) : 0;
            VectorStrokePath route;
            if (!tube) nvg::BeginPath();
            bool uncut = loop && !dashed;
            for (uint i = 0; i + 1 < g.cum.Length; i++) {
                double sa = g.cum[i], sb = g.cum[i + 1];
                if (sb <= lo) continue;
                if (sa >= hi) break;
                double from = sa < lo ? lo : sa, to = sb > hi ? hi : sb;
                vec3 a = g.pts[i], b = g.pts[(i + 1) % g.pts.Length];
                vec3 d = b - a;
                b = a + d * float((to - sa) / (sb - sa));
                a += d * float((from - sa) / (sb - sa));
                float wa = VectorW(cam, a), wb = VectorW(cam, b);
                uncut = uncut && wa <= -cam.nearZ && wb <= -cam.nearZ;
                if (wa > -cam.nearZ && wb > -cam.nearZ) { route.open = false; continue; }
                if (tube) {
                    width = Width((Math::Min(wa, -cam.nearZ) + Math::Min(wb, -cam.nearZ)) * 0.5f) + 2 * extra;
                    nvg::BeginPath();
                    route.open = false;
                }
                float t0, t1;
                if (!Trim(from, to, a, b, wa, wb, t0, t1)) { route.open = false; continue; }
                d = b - a;
                b = a + d * t1;
                a += d * t0;
                double length = to - from;
                to = from + length * t1;
                from += length * t0;
                if (dashed) VectorDashLine(route, cam, a, b, from, to, o.dash, phase, width);
                else route.Add(cam, a, b);
                if (tube) {
                    VectorStroke(width, color);
                    // Varying-width strokes are submitted separately; join only at actual vertices.
                    if ((to < hi || loop) && to == sb && wb <= -cam.nearZ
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
        VectorItem(uint index, EvalObj@ e, CamSnap@ c) {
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

    void RenderVector(FrameSnapshot@ s) {
        g_vectorBudgetSkipped = 0;
        if (s is null || s.cam is null || !s.cam.ok || s.empty) return;
        array<VectorItem@> items;
        double work = 0;
        for (uint i = 0; i < s.objs.Length; i++) {
            auto e = s.objs[i];
            if (e.state != kStOnscreen && e.state != kStPartial && e.state != kStTooSmall) continue;
            if (!(e.alpha * e.color.w > 0) || e.o.kind == "callout") continue;
            auto path = cast<PathObj>(e.o);
            if (path !is null && (!(e.reveal > 0) || path.geom is null)) continue;
            // Admit a whole-object prefix in scene order before sorting for painter's order.
            work += VectorWork(e);
            if (work > kVectorWorkLimit) { g_vectorBudgetSkipped++; continue; }
            items.InsertLast(VectorItem(i, e, s.cam));
        }
        if (items.IsEmpty()) return;
        items.SortAsc();
        VectorBegin(s.cam);
        for (uint i = 0; i < items.Length; i++) {
            auto e = s.objs[items[i].index];
            vec4 color = VectorColor(e);
            if (e.o.kind == "path") VectorPath(e, s.cam, color);
            else if (e.o.kind == "box") VectorBox(e, s.cam, color);
            else if (e.o.kind == "sphere") VectorSphere(e, s.cam, color);
            else if (e.o.kind == "ring") VectorRing(e, s.cam, color);
        }
        nvg::Restore();
    }
}
