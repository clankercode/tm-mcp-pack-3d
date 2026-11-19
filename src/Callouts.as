namespace Draw3D {
    bool CalloutBeyondDistance(EvalObj@ e) {
        return e.beyondMaxDistance || e.state == kStBeyondMaxDistance;
    }

    string CalloutDisplayState(EvalObj@ e) {
        if (e is null) return "hiddenAnchor";
        if (CalloutBeyondDistance(e)) return "hiddenDistance";
        auto o = cast<CalloutObj>(e.o);
        if (o is null || !e.resolved || e.state == kStHidden || e.state == kStNoCamera) return "hiddenAnchor";
        // Point bounds cannot straddle a screen edge. Task 7 uses partial for a point too near to project.
        if (e.state == kStBehind || e.state == kStPartial) return o.offscreen == "pin" ? "chip" : "hiddenBehind";
        if (e.state == kStOffscreen) {
            if (o.offscreen == "pin") return "chip";
            return o.target == "screen" ? "leaderHidden" : "hiddenOffscreen";
        }
        return e.state == kStOnscreen ? "shown" : "hiddenAnchor";
    }

    // Absolute x0,y0,x1,y1 in viewport pixels; NanoVG takes the same screen pixels.
    vec4 CalloutSafeRect(const vec4 &in viewport) {
        return vec4(viewport.x + viewport.z * 0.04f, viewport.y + viewport.w * 0.04f,
                    viewport.x + viewport.z * 0.96f, viewport.y + viewport.w * 0.96f);
    }

    vec2 ClampLabel(const vec2 &in origin, const vec2 &in size, const vec4 &in safe) {
        return vec2(Math::Clamp(origin.x, safe.x, Math::Max(safe.x, safe.z - size.x)),
                    Math::Clamp(origin.y, safe.y, Math::Max(safe.y, safe.w - size.y)));
    }

    vec2 CalloutQuadrant(const vec2 &in anchor, const vec2 &in size, float scale, int quadrant) {
        float delta = 72.0f * scale / Math::Sqrt(2.0f);
        bool west = (quadrant & 1) != 0, north = quadrant < 2;
        return anchor + vec2(west ? -delta - size.x : delta, north ? -delta - size.y : delta);
    }

    vec2 CalloutOrigin(CalloutObj@ o, const vec2 &in anchor, const vec2 &in size, const vec4 &in viewport,
                       float scale, int previous, int &out quadrant) {
        quadrant = -1;
        vec4 safe = CalloutSafeRect(viewport);
        if (o.target == "screen") {
            vec2 p = vec2(viewport.x, viewport.y) + o.targetScreen * vec2(viewport.z, viewport.w);
            if (o.targetScreen.x >= 0.5f) p.x -= size.x;
            if (o.targetScreen.y >= 0.5f) p.y -= size.y;
            return ClampLabel(p, size, safe);
        }
        if (o.target == "offset") {
            vec2 d = o.targetOffsetPx * scale;
            return anchor + d - vec2(d.x < 0 ? size.x : 0, d.y < 0 ? size.y : 0);
        }
        for (int pass = -1; pass < 4; pass++) {
            int q = pass < 0 ? previous : pass;
            if (q < 0 || (pass >= 0 && q == previous)) continue;
            vec2 p = CalloutQuadrant(anchor, size, scale, q);
            if (p.x >= safe.x && p.y >= safe.y && p.x + size.x <= safe.z && p.y + size.y <= safe.w) {
                quadrant = q;
                return p;
            }
        }
        quadrant = 0;
        return ClampLabel(CalloutQuadrant(anchor, size, scale, 0), size, safe);
    }

    vec2 CalloutChipDirection(EvalObj@ e, CamSnap@ cam) {
        // Negative clip xy are the screen axes in Camera's w < 0 convention. Never divide by w
        // here: doing so for a behind-camera anchor would point the arrow in the opposite direction.
        vec4 clip = cam.camVp * e.center;
        vec2 d(-clip.x * cam.viewport.z, -clip.y * cam.viewport.w);
        float len = d.Length();
        return len > 1e-5f && Finite(len) ? d / len : vec2(0, 1);
    }

    vec2 CalloutChipOrigin(const vec2 &in dir, const vec2 &in size, const vec4 &in safe) {
        vec2 halfRange(Math::Max(0.0f, (safe.z - safe.x - size.x) * 0.5f),
                       Math::Max(0.0f, (safe.w - safe.y - size.y) * 0.5f));
        float tx = dir.x == 0 ? 1e9f : halfRange.x / Math::Abs(dir.x);
        float ty = dir.y == 0 ? 1e9f : halfRange.y / Math::Abs(dir.y);
        return ClampLabel(vec2(safe.x, safe.y) + halfRange + dir * Math::Min(tx, ty), size, safe);
    }

    class CalloutAnim {
        int quadrant = -1;
        double sinceMs;
        vec3 from, to; // label, leader, chip, blended independently (the pinned label stays put)
        vec2 origin, leader, chipDir;
        uint seen;

        vec3 Weights(double nowMs, const vec3 &in target) {
            float f = Math::Clamp(float((nowMs - sinceMs) / 150.0), 0.0f, 1.0f);
            vec3 current = from + (to - from) * f;
            if (target != to) {
                from = current;
                to = target;
                sinceMs = nowMs;
            }
            return current;
        }
    }

    dictionary g_calloutAnim;
    uint g_calloutPass = 0;
    bool g_calloutFontTried = false;
    int g_calloutFont = -1;

    void DrawCalloutLeader(const vec2 &in anchor, const vec2 &in p, const vec2 &in size, float scale,
                           const vec4 &in accent) {
        // The pill is an inset core rectangle swept by its corner radius. This also
        // handles diagonals: the leader meets the rounded corner, not its empty square.
        float r = Math::Min(6 * scale, Math::Min(size.x, size.y) * 0.5f);
        vec2 core(Math::Clamp(anchor.x, p.x + r, p.x + size.x - r),
                  Math::Clamp(anchor.y, p.y + r, p.y + size.y - r));
        vec2 delta = anchor - core;
        float len = delta.Length();
        if (!(len > r)) return;
        vec2 edge = core + delta * (r / len);
        nvg::BeginPath();
        nvg::MoveTo(anchor);
        nvg::LineTo(edge);
        VectorStroke(4 * scale, VectorDark(accent.w)); // 1 px outline on either side of a 2 px core
        VectorStroke(2 * scale, accent);
        VectorCircle(anchor, 2 * scale, accent);
    }

    void DrawCalloutLabel(CalloutObj@ o, CalloutAnim@ anim, EvalObj@ e, CamSnap@ cam,
                          bool label, bool leader, const vec3 &in weights, const vec4 &in accent) {
        float scale = cam.pxScale, lineHeight = 1.25f * o.sizePx * scale;
        float width = 0;
        for (uint i = 0; i < o.lines.Length; i++) width = Math::Max(width, nvg::TextBounds(o.lines[i]).x);
        vec2 size = vec2(width + 20 * scale, o.lines.Length * lineHeight + 12 * scale);
        if (label) {
            int q;
            anim.origin = CalloutOrigin(o, e.screen, size, cam.viewport, scale, anim.quadrant, q);
            anim.quadrant = q;
        }
        if (leader) anim.leader = e.screen;
        if (weights.y > 0) DrawCalloutLeader(anim.leader, anim.origin, size, scale, VectorAlpha(accent, weights.y));
        if (!(weights.x > 0)) return;
        float a = accent.w * weights.x;
        DrawCalloutPill(anim.origin, size, scale, VectorAlpha(accent, weights.x));
        nvg::FillColor(vec4(1, 1, 1, a));
        for (uint i = 0; i < o.lines.Length; i++)
            nvg::Text(anim.origin + vec2(10 * scale, 6 * scale + (i + 0.5f) * lineHeight), o.lines[i]);
    }

    void DrawCalloutPill(const vec2 &in p, const vec2 &in size, float scale, const vec4 &in accent) {
        nvg::BeginPath();
        nvg::RoundedRect(p, size, 6 * scale);
        nvg::FillColor(vec4(12.0f / 255, 14.0f / 255, 18.0f / 255, 0.82f * accent.w));
        nvg::Fill();
        nvg::BeginPath();
        nvg::RoundedRect(p + vec2(3, 6) * scale, vec2(3 * scale, size.y - 12 * scale), 1.5f * scale);
        nvg::FillColor(accent);
        nvg::Fill();
    }

    void DrawCalloutChip(const string &in line, const vec2 &in dir, float lineHeight, CamSnap@ cam,
                         const vec4 &in accent) {
        float scale = cam.pxScale;
        vec4 safe = CalloutSafeRect(cam.viewport);
        vec2 size(nvg::TextBounds(line).x + 40 * scale, lineHeight + 12 * scale);
        vec2 p = CalloutChipOrigin(dir, size, safe);
        DrawCalloutPill(p, size, scale, accent);
        vec2 mid = p + vec2(16 * scale, size.y * 0.5f);
        vec2 side(-dir.y, dir.x);
        nvg::BeginPath();
        nvg::MoveTo(mid + dir * (5 * scale));
        nvg::LineTo(mid - dir * (4 * scale) + side * (4 * scale));
        nvg::LineTo(mid - dir * (4 * scale) - side * (4 * scale));
        nvg::ClosePath();
        nvg::FillColor(accent);
        nvg::Fill();
        nvg::FillColor(vec4(1, 1, 1, accent.w));
        nvg::Text(p + vec2(30 * scale, size.y * 0.5f), line);
    }

    void RenderCallouts(FrameSnapshot@ s) {
        if (s is null || s.cam is null || !s.cam.ok || s.objs.IsEmpty()) {
            g_calloutAnim.DeleteAll();
            return;
        }
        ++g_calloutPass;
        bool drawing = false;
        for (uint i = 0; i < s.objs.Length; i++) {
            auto e = s.objs[i];
            auto o = cast<CalloutObj>(e.o);
            // lines were wrapped once by WrapText during validation, never per Render.
            if (o is null || o.lines.IsEmpty()) continue;
            string state = CalloutDisplayState(e);
            bool leader = state == "shown", label = leader || state == "leaderHidden", chip = state == "chip";
            string key = SeqKey(e.sceneSeq) + "/" + o.id;
            CalloutAnim@ anim = null;
            if (g_calloutAnim.Exists(key)) @anim = cast<CalloutAnim>(g_calloutAnim[key]);
            if (anim is null) {
                if (!label && !chip) continue;
                @anim = CalloutAnim();
                @g_calloutAnim[key] = anim;
            }
            anim.seen = g_calloutPass;
            vec3 weights = anim.Weights(s.nowMs, vec3(label ? 1 : 0, leader ? 1 : 0, chip ? 1 : 0));
            if (chip) anim.chipDir = CalloutChipDirection(e, s.cam);
            // Compute layout even on the first transparent frame, so an immediate reversal has a pose.
            if (e.color.w * e.alpha <= 0 || (!label && !chip && weights == vec3())) continue;
            if (!g_calloutFontTried) {
                g_calloutFontTried = true;
                g_calloutFont = nvg::LoadFont("DroidSans-Bold.ttf");
                if (g_calloutFont < 0) warn("Draw3D: could not load DroidSans-Bold.ttf");
            }
            if (g_calloutFont < 0) continue;
            if (!drawing) {
                VectorBegin(s.cam);
                drawing = true;
                nvg::FontFace(g_calloutFont);
                nvg::TextAlign(int(nvg::Align::Left) | int(nvg::Align::Middle));
            }
            nvg::FontSize(o.sizePx * s.cam.pxScale);
            vec4 accent = VectorColor(e);
            if (label || weights.x > 0 || weights.y > 0) DrawCalloutLabel(o, anim, e, s.cam, label, leader, weights, accent);
            if (weights.z > 0) DrawCalloutChip(o.lines[0], anim.chipDir, 1.25f * o.sizePx * s.cam.pxScale,
                                              s.cam, VectorAlpha(accent, weights.z));
        }
        if (drawing) nvg::Restore();
        auto keys = g_calloutAnim.GetKeys();
        for (uint i = 0; i < keys.Length; i++) {
            auto anim = cast<CalloutAnim>(g_calloutAnim[keys[i]]);
            if (anim.seen != g_calloutPass) g_calloutAnim.Delete(keys[i]);
        }
    }
}
