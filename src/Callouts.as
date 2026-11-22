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
        uint64 sceneSeq;
        void BeginUse(uint64 seq, uint pass) {
            if (sceneSeq != seq || (seen != pass && seen + 1 != pass)) {
                quadrant = -1;
                from = vec3();
                to = vec3();
            }
            seen = pass;
            sceneSeq = seq;
        }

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

    float CalloutFit(const vec2 &in text, const vec2 &in padding, const vec4 &in safe) {
        float x = text.x > 0 ? (safe.z - safe.x - padding.x) / text.x : 1;
        float y = text.y > 0 ? (safe.w - safe.y - padding.y) / text.y : 1;
        return Math::Clamp(Math::Min(x, y), 0.6f, 1.0f);
    }

    class CalloutMetrics {
        float nominalPx, fontPx, lineHeight;
        vec2 available, size;
        bool clipped, scaled;

        float Width(CalloutObj@ o, uint lines, float px) {
            nvg::FontSize(px);
            float w = 0;
            for (uint i = 0; i < lines; i++) w = Math::Max(w, nvg::TextBounds(o.lines[i]).x);
            return w;
        }

        void Measure(CalloutObj@ o, CamSnap@ c, bool chip) {
            vec4 safe = CalloutSafeRect(c.viewport);
            float nominal = o.sizePx * c.pxScale;
            vec2 area(safe.z - safe.x, safe.w - safe.y);
            if (nominalPx == nominal && available == area) return;
            nominalPx = nominal;
            available = area;
            uint lines = chip ? 1 : o.lines.Length;
            // Label: accent bar at x 4..7, text from x 17 (10 px clear of the bar), 10 px right pad
            // (Max 2026-11-22: text crowded the bar, 4 px gap).
            vec2 pad = vec2(chip ? 40 : kCalloutTextX + 10, 12) * c.pxScale;
            float width = Width(o, lines, nominal);
            float fit = CalloutFit(vec2(width, nominal * 1.25f * lines), pad, safe);
            fontPx = nominal * fit;
            if (fit < 1) {
                width = Width(o, lines, fontPx);
                // NanoVG can quantize metrics. Find a size that actually fits, if the 60% floor permits.
                if (width + pad.x > area.x && fit > 0.6f) {
                    float low = nominal * 0.6f, high = fontPx;
                    width = Width(o, lines, low);
                    for (uint step = 0; step < 8 && width + pad.x <= area.x; step++) {
                        float mid = (low + high) * 0.5f;
                        float candidate = Width(o, lines, mid);
                        if (candidate + pad.x <= area.x) { low = mid; width = candidate; }
                        else high = mid;
                    }
                    fontPx = low;
                }
            }
            lineHeight = fontPx * 1.25f;
            size = vec2(width, lineHeight * lines) + pad;
            scaled = fontPx < nominal;
            clipped = size.x > area.x || size.y > area.y;
        }

        void Begin(CamSnap@ c) {
            nvg::FontSize(fontPx);
            if (!clipped) return;
            vec4 safe = CalloutSafeRect(c.viewport);
            nvg::Scissor(safe.x, safe.y, safe.z - safe.x, safe.w - safe.y);
        }

        void End(CamSnap@ c) {
            if (clipped) nvg::Scissor(c.viewport.x, c.viewport.y, c.viewport.z, c.viewport.w);
        }
    }

    class CalloutMeasureCache {
        CalloutMetrics label, chip;
    }

    class CalloutPass {
        void Save() { nvg::Save(); }
        void Setup(CamSnap@ c) {
            VectorSetup(c);
            nvg::FontFace(g_calloutFont);
            nvg::TextAlign(int(nvg::Align::Left) | int(nvg::Align::Middle));
        }
        void End() { nvg::Restore(); }
        void Fault(const string &in error) { warn("Draw3D callout pass: " + error); }
        void Draw(CalloutObj@ o, CalloutAnim@ anim, EvalObj@ e, CamSnap@ cam, bool label, bool leader,
                  const vec3 &in weights) {
            if (o.renderCache is null) @o.renderCache = CalloutMeasureCache();
            vec4 accent = VectorColor(e);
            if (label || weights.x > 0 || weights.y > 0) DrawCalloutLabel(o, anim, e, cam, label, leader, weights, accent);
            if (weights.z > 0) DrawCalloutChip(o, anim, cam, VectorAlpha(accent, weights.z));
        }
        bool FontReady() {
            if (!g_calloutFontTried) {
                g_calloutFontTried = true;
                g_calloutFont = nvg::LoadFont("DroidSans-Bold.ttf");
                if (g_calloutFont < 0) warn("Draw3D: could not load DroidSans-Bold.ttf");
            }
            return g_calloutFont >= 0;
        }
    }

    CalloutPass g_calloutDraw;

    void DrawCalloutLabel(CalloutObj@ o, CalloutAnim@ anim, EvalObj@ e, CamSnap@ cam,
                          bool label, bool leader, const vec3 &in weights, const vec4 &in accent) {
        auto metrics = o.renderCache.label;
        metrics.Measure(o, cam, false);
        float scale = cam.pxScale;
        vec2 size = metrics.size;
        if (label) {
            int q;
            anim.origin = CalloutOrigin(o, e.screen, size, cam.viewport, scale, anim.quadrant, q);
            anim.quadrant = q;
        }
        if (metrics.scaled || metrics.clipped) anim.origin = ClampLabel(anim.origin, size, CalloutSafeRect(cam.viewport));
        if (leader) anim.leader = e.screen;
        if (weights.y > 0) DrawCalloutLeader(anim.leader, anim.origin, size, scale, VectorAlpha(accent, weights.y));
        if (!(weights.x > 0)) return;
        float a = accent.w * weights.x;
        metrics.Begin(cam);
        DrawCalloutPill(anim.origin, size, scale, VectorAlpha(accent, weights.x));
        nvg::FillColor(vec4(1, 1, 1, a));
        for (uint i = 0; i < o.lines.Length; i++)
            nvg::Text(anim.origin + vec2(kCalloutTextX * scale, 6 * scale + (i + 0.5f) * metrics.lineHeight), o.lines[i]);
        metrics.End(cam);
    }

    const float kCalloutTextX = 17;  // label text x inside the pill, at 1x scale

    void DrawCalloutPill(const vec2 &in p, const vec2 &in size, float scale, const vec4 &in accent) {
        nvg::BeginPath();
        nvg::RoundedRect(p, size, 6 * scale);
        nvg::FillColor(vec4(12.0f / 255, 14.0f / 255, 18.0f / 255, 0.82f * accent.w));
        nvg::Fill();
        nvg::BeginPath();
        nvg::RoundedRect(p + vec2(4, 6) * scale, vec2(3 * scale, size.y - 12 * scale), 1.5f * scale);
        nvg::FillColor(accent);
        nvg::Fill();
    }

    void DrawCalloutChip(CalloutObj@ o, CalloutAnim@ anim, CamSnap@ cam, const vec4 &in accent) {
        auto metrics = o.renderCache.chip;
        metrics.Measure(o, cam, true);
        float scale = cam.pxScale;
        vec2 dir = anim.chipDir, size = metrics.size;
        vec2 p = CalloutChipOrigin(dir, size, CalloutSafeRect(cam.viewport));
        metrics.Begin(cam);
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
        nvg::Text(p + vec2(30 * scale, size.y * 0.5f), o.lines[0]);
        metrics.End(cam);
    }

    void RenderCallouts(FrameSnapshot@ s) { RenderCalloutsWith(s, g_calloutDraw); }

    // What the shared admission gate hands the draw path (a null from CalloutAdmits = not admitted).
    class CalloutAdmit {
        CalloutObj@ o;
        string state;
        bool label, leader;
        vec3 weights;
    }

    // The shared callout admission gate (review M6: one predicate for the draw path and the seam, the
    // way Vector shares VectorAdmit): the scene skip, the object shape, the display state and colour/
    // alpha. `forDraw` also touches the animation (BeginUse, weights, chip direction); the seam passes
    // false — the fade-weights sub-condition is draw-only, everything else is shared verbatim.
    CalloutAdmit@ CalloutAdmits(FrameSnapshot@ s, EvalObj@ e, bool forDraw) {
        if (e is null || e.o is null) return null;
        // A skipped world scene's callouts are skipped with it (R77: the scene never x-rays).
        if (SceneSkipped(e.scene)) return null;
        auto o = cast<CalloutObj>(e.o);
        // The normalized object owns the immutable wrapped lines and its render cache.
        if (o is null || o.lines.IsEmpty()) return null;
        string state = CalloutDisplayState(e);
        bool leader = state == "shown";
        bool label = leader || state == "leaderHidden";
        bool chip = state == "chip";
        vec3 weights = vec3();
        auto anim = o.animation;
        if (forDraw) {
            anim.BeginUse(e.sceneSeq, g_calloutPass);
            weights = anim.Weights(s.nowMs, vec3(label ? 1 : 0, leader ? 1 : 0, chip ? 1 : 0));
            if (chip) anim.chipDir = CalloutChipDirection(e, s.cam);
        }
        if (e.color.w * e.alpha <= 0 || (!label && !chip && (!forDraw || weights == vec3()))) return null;
        auto a = CalloutAdmit();
        @a.o = o;
        a.state = state;
        a.label = label;
        a.leader = leader;
        a.weights = weights;
        return a;
    }

    // Test seam: how many callouts of this snapshot would draw (the shared admission gate, not the
    // font or the draw itself).
    uint CalloutAdmissions(FrameSnapshot@ s) {
        uint n = 0;
        if (s is null || s.cam is null || !s.cam.ok || s.objs.IsEmpty()) return 0;
        for (uint i = 0; i < s.objs.Length; i++)
            if (CalloutAdmits(s, s.objs[i], false) !is null) n++;
        return n;
    }

    void RenderCalloutsWith(FrameSnapshot@ s, CalloutPass@ pass) {
        ++g_calloutPass;
        if (s is null || s.cam is null || !s.cam.ok || s.objs.IsEmpty()) return;
        bool drawing = false;
        try {
            for (uint i = 0; i < s.objs.Length; i++) {
                auto adm = CalloutAdmits(s, s.objs[i], true);
                if (adm is null) continue;
                auto o = adm.o;
                string state = adm.state;
                bool label = adm.label, leader = adm.leader, chip = state == "chip";
                vec3 weights = adm.weights;
                if (!pass.FontReady()) continue;
                if (!drawing) {
                    pass.Save();
                    drawing = true;
                    pass.Setup(s.cam);
                }
                pass.Draw(o, o.animation, s.objs[i], s.cam, label, leader, weights);
            }
        } catch {
            if (drawing) pass.End();
            pass.Fault(getExceptionInfo());
            return;
        }
        if (drawing) pass.End();
    }
}
