#if DEV
namespace Draw3D {
    // DEV debug picker (2026-11-22): holds the scene-depth (HyperZ) texture *invisibly* — the native
    // preview stays at mode 0, so nothing on screen changes — and once per frame samples the texel
    // under the mouse (debug op 4/5, the exact-byte readback). The result resolves through Pick.as
    // to a world point, drawn as a marker sphere plus a fading trail of spheres in an internal
    // scene ("DebugPick", layer world, ttl 0: the marker is itself occluded by the world, which is
    // the point). The native hold slot is shared with the DebugTextures tool: the picker pauses
    // (releasing its own hold) while a show is held or pending, and resumes when the slot is free.
    // Hooks: DrawNow (hold + sample submit, Render context) and PublishTick (poll + scene, publish
    // context), both from Native.as; the status window reads the public fields.

    const uint kPickerBlockBytes = 256;        // desc @0 (56), samples overlay @0 (176), request @112 (72)
    const uint kPickerTrailMax = 24;           // trail points kept
    const double kPickerTrailGapMs = 50.0;     // minimum time (and distance) between trail points
    const double kPickerTrailAgeMs = 1500.0;   // points older than this are dropped (the fade length)
    const float kPickerTrailGapM = 0.4f;       // metres a new trail point must add
    const float kPickerMarkerRadiusM = 0.35f;
    const float kPickerTrailRadiusM = 0.22f;
    const double kPickerSceneUpdateMs = 100.0; // scene writes at 10 Hz
    const double kPickerSampleTimeoutMs = 500.0;

    class PickTrailPoint {
        vec3 world;
        double atMs;
        PickTrailPoint(const vec3 &in w, double t) { world = w; atMs = t; }
    }

    class PickDev {
        DebugDll@ dll;
        DebugEnv@ env;

        // The status window toggle. Runtime-only on purpose: a debug view must not surprise-persist.
        bool enabled = false;

        // Hold state (mirror of the DebugTex fields the auto-off needs).
        bool held = false;
        uint64 heldTexture = 0;
        Json::Value@ heldDesc = null;
        uint heldEpoch = 0;
        uint64 heldToken = 0;
        uint heldDeviceLost = 0;
        string pausedReason = "";   // "" while running; why the hold is currently released
        string lastOffReason = "";  // the last auto-off, for the readout
        uint64 block = 0;

        // The pending sample: submitted in DrawNow with that frame's camera, polled in the publish tick.
        bool sampleSent = false;
        bool sampleAnchored = false;
        double sampleAtMs = 0;
        CamSnap@ sampleCam;
        vec2 samplePx;
        int reqTexelX = -1, reqTexelY = -1;

        // The latest resolved result, for the readout and the scene. hitCam is the camera that
        // produced the hit (the marker's lift uses it; sampleCam keeps changing with each submit).
        PickHit@ hit;
        CamSnap@ hitCam;
        float lastDz = 0;
        int lastTexelX = -1, lastTexelY = -1;
        vec2 lastMousePx;  // the mouse px the last SubmitSample saw (Status diagnostics)
        double lastHitMs = 0;
        double lastSampleMs = 0;
        string sceneError = "";     // the last store error, so a silent scene failure is visible

        array<PickTrailPoint@> trail;

        // Scene bookkeeping: writes happen in the publish tick only; a release from Render just marks it.
        bool sceneOpen = false;
        bool needSceneDrop = false;
        double lastSceneMs = 0;

        PickDev() { @dll = LiveDebugDll(); @env = LiveDebugEnv(); }

        bool Block() {
            if (block != 0) return true;
            block = g_devMem.Allocate(kPickerBlockBytes);
            return block != 0;
        }

        // ---- The hold --------------------------------------------------------------------------------

        // True while the shared native hold slot belongs to the DebugTextures tool (or a show of its
        // is on its way): the picker must not hold, and must release if it did.
        bool DebugTexOwnsHold() {
            return g_debugTex.holding || g_debugTex.showReq !is null;
        }

        string UnavailableReason() {
            if (g_native.profile is null) return "unsupported_build";
            if (!dll.Available()) return "no_debug_export";
            if (RenderMode() != "native") return "not_native";
            return "";
        }

        // The overlay's own size, ±2 % of which is "scene-sized" (spec 09; the depth test's mapping
        // assumes the texture spans the backbuffer).
        uint SceneBackbufferW() {
            return g_native.statsJson.HasKey("overlayW") ? uint(double(g_native.statsJson["overlayW"])) : 0;
        }
        uint SceneBackbufferH() {
            return g_native.statsJson.HasKey("overlayH") ? uint(double(g_native.statsJson["overlayH"])) : 0;
        }

        bool DescInSceneBand() {
            if (heldDesc is null) return false;
            uint bw = SceneBackbufferW(), bh = SceneBackbufferH();
            if (bw == 0 || bh == 0) return false;
            float w = float(double(heldDesc["width"])), h = float(double(heldDesc["height"]));
            return Math::Abs(w / float(bw) - 1.f) < 0.02f && Math::Abs(h / float(bh) - 1.f) < 0.02f;
        }

        // The hop walk (viewport + first scene-depth hop → bitmap → render info → texture), on this
        // picker's own env so tests can fake it independently of the DebugTextures tool's.
        uint64 WalkTexture(uint off) {
            uint64 bmp = env.ViewportRead(off);
            if (!DebugPlausible(bmp)) return 0;
            if (env.SafeRead(bmp, 0) != env.VtableSeed()) return 0;
            uint64 ri = env.SafeRead(bmp, kDebugHopRenderInfo);
            if (!DebugPlausible(ri)) return 0;
            uint64 tex = env.SafeRead(ri, kDebugHopTexture);
            return DebugPlausible(tex) ? tex : 0;
        }

        Json::Value@ DescAt(uint64 p) {
            auto o = Json::Object();
            o["width"] = double(Dev::ReadUInt32(p + 4));
            o["height"] = double(Dev::ReadUInt32(p + 8));
            o["samples"] = double(Dev::ReadUInt32(p + 24));
            o["format"] = double(Dev::ReadUInt32(p + 20));
            o["srvResult"] = double(Dev::ReadUInt32(p + 52));
            return o;
        }

        // Releases the hold. `disable` marks a terminal event (map change, rebind, device loss,
        // not native): the toggle clears and the user re-enables it, instead of the picker
        // resuming onto changed state on its own.
        void ReleaseHold(const string &in reason, bool disable = false) {
            // Scene dropping never happens here (this runs in Render): the tick does it.
            if (held && block != 0) {
                int rc = dll.Op(2, 0, block + kDbOffDesc, kDbDescBytes);
                if (rc != kD3Ok) warn("Draw3D: picker hold release " + rc + " (" + dll.LastError() + ")");
            }
            if (reason.Length > 0 && reason != lastOffReason) lastOffReason = reason;
            held = false;
            @heldDesc = null;
            heldTexture = 0;
            sampleSent = false;
            if (disable) enabled = false;
            if (hit !is null || trail.Length > 0 || sceneOpen) needSceneDrop = true;
            @hit = null;
            @hitCam = null;
            trail.RemoveRange(0, trail.Length);
        }

        // The user toggle (status checkbox, Draw3D.Status {"picker"}): a manual off replaces any older
        // auto-off reason, so the readout never blames a stale one. The tick does the release.
        void SetEnabled(bool on) {
            if (enabled && !on) lastOffReason = "user";
            enabled = on;
        }

        // Plugin disable / suite teardown: everything above plus the DevMem block (the allocator is
        // LIFO; freeing here keeps a pinned block from deferring older frees).
        void Stop() {
            ReleaseHold("");
            sceneOpen = false;
            needSceneDrop = false;
            if (block != 0) g_devMem.Free(block);
            block = 0;
        }

        // From DrawNow (Render, native mode, before D3_DrawNow): hold on a pointer change, then submit
        // one sample at the mouse texel. The mouse position (backbuffer px) and the frame's camera are
        // parameters, so tests drive the whole loop without UI or live-camera seams. Never yields;
        // every failure just skips the frame.
        void BeforeDraw(const vec2 &in mousePx, CamSnap@ cam) {
            pausedReason = "";
            string why = UnavailableReason();
            if (!enabled || why.Length > 0) {
                // Terminal unavailability (wrong build, no export, not native) disables the toggle:
                // enabled-but-never-held would churn the sentinel scene forever.
                ReleaseHold(why.Length > 0 ? why : "", why == "not_native" || why == "no_debug_export"
                    || why == "unsupported_build");
                return;
            }
            if (DebugTexOwnsHold()) {
                ReleaseHold("paused:show");
                pausedReason = "show";
                return;
            }
            // The picker resumes only onto the same texture the chain still exposes.
            uint64 tex = WalkTexture(HyperZOffset());
            if (tex == 0) {
                ReleaseHold("no_texture");
                return;
            }
            if (!held || tex != heldTexture) {
                ReleaseHold(held ? "stale" : "");
                if (!Block()) { pausedReason = "internal"; return; }
                int rc = dll.Op(2, tex, block + kDbOffDesc, kDbDescBytes);
                if (rc != kD3Ok) { pausedReason = "hold"; return; }
                // Native ownership starts here: everything after this that fails must release.
                held = true;
                heldTexture = tex;
                @heldDesc = DescAt(block + kDbOffDesc);
                if (heldDesc is null || uint(double(heldDesc["samples"])) == 0
                    || uint(double(heldDesc["srvResult"])) != 0) {
                    ReleaseHold("bad_desc");
                    return;
                }
                heldEpoch = g_epoch.epoch;
                heldToken = g_native.token;
                heldDeviceLost = g_native.statsJson.HasKey("deviceLost") ? uint(double(g_native.statsJson["deviceLost"])) : 0;
            }
            if (!DescInSceneBand()) return;  // render scale: hold stays up, the marker waits
            SubmitSample(mousePx, cam);
        }

        // The sceneDepth chain's first hop is a live viewport field; the profile owns the offset.
        uint HyperZOffset() {
            auto p = g_native.profile;
            return p !is null && p.sceneDepth.Length > 0 ? p.sceneDepth[0] : 0x1640;
        }

        // The mouse position in backbuffer texel space, or false when it maps nowhere usable.
        bool MouseTexel(CamSnap@ c, const vec2 &in mouse, int &out tx, int &out ty, vec2 &out px) {
            tx = -1; ty = -1;
            px = mouse;
            if (c is null || !c.ok) return false;
            if (!(c.viewport.z > 0) || !(c.viewport.w > 0)) return false;
            if (heldDesc is null) return false;
            float u = (mouse.x - c.viewport.x) / c.viewport.z;
            float v = (mouse.y - c.viewport.y) / c.viewport.w;
            double w = double(heldDesc["width"]), h = double(heldDesc["height"]);
            if (!(u >= 0 && u < 1 && v >= 0 && v < 1)) return false;
            tx = int(Math::Clamp(Math::Floor(u * w), 0.0, w - 1.0));
            ty = int(Math::Clamp(Math::Floor(v * h), 0.0, h - 1.0));
            return true;
        }

        void SubmitSample(const vec2 &in mousePx, CamSnap@ cam) {
            if (sampleSent || heldDesc is null || !Block()) return;
            vec2 px;
            int tx, ty;
            lastMousePx = mousePx;
            if (!MouseTexel(cam, mousePx, tx, ty, px)) return;
            uint64 p = block + kDbOffRequest;
            // The request layout: count, sampleIndex, then one 8-byte point (x, y). Four u32 writes —
            // the u64 pairs the DebugTextures tool uses overlap, which is correct but not clearer.
            Dev::Write(p, uint(1));
            Dev::Write(p + 4, uint(0));  // sample 0
            Dev::Write(p + 8, uint(tx));
            Dev::Write(p + 12, uint(ty));
            int rc = dll.Op(4, 0, block + kDbOffRequest, uint(16));
            if (rc != kD3Ok) {
                warn("Draw3D: picker sample request " + rc + " (" + dll.LastError() + ")");
                return;
            }
            sampleSent = true;
            sampleAnchored = false;
            @sampleCam = cam;
            samplePx = px;
            reqTexelX = tx;
            reqTexelY = ty;
        }

        // ---- The publish tick: poll, resolve, auto-off, scene -----------------------------------------

        void Tick(double nowMs) {
            // Lifecycle invalidation first, then the scene bookkeeping it may queue.
            if (held) {
                if (g_epoch.epoch != heldEpoch) ReleaseHold("map_epoch", true);
                else if (RenderMode() != "native") ReleaseHold("not_native", true);
                else if (g_debugTex.holding || g_debugTex.showReq !is null) ReleaseHold("paused:show");
                else if (g_native.token != heldToken) ReleaseHold("rebind", true);
                else if (g_native.statsJson.HasKey("deviceLost")
                         && uint(double(g_native.statsJson["deviceLost"])) != heldDeviceLost) ReleaseHold("device_lost", true);
            }
            if (!enabled) ReleaseHold("");
            if (needSceneDrop) {
                needSceneDrop = false;
                DropScene();
            }
            if (!enabled) return;
            // The marker expires when samples stop flowing (draws stopped, hold went away) — a sky
            // miss keeps it, since those still deliver a dz each frame.
            if (hit !is null && nowMs - lastSampleMs > 2 * kPickerSampleTimeoutMs) {
                @hit = null;
                @hitCam = null;
            }
            if (sampleSent && held && heldDesc !is null) PollSample(nowMs);
            // While enabled the scene is always maintained (at worst the sentinel below): a non-empty
            // packet keeps the native pass running, which is what performs the depth readback —
            // without it, an empty scene would never produce the first hit.
            if (nowMs - lastSceneMs >= kPickerSceneUpdateMs) {
                lastSceneMs = nowMs;
                UpdateScene(nowMs);
            }
        }

        void PollSample(double nowMs) {
            if (!sampleAnchored) {
                sampleAnchored = true;
                sampleAtMs = nowMs;
            }
            if (!Block()) { sampleSent = false; return; }
            if (dll.Op(5, 0, block + kDbOffDesc, kDbSamplesBytes) != kD3Ok) { sampleSent = false; return; }
            if (Dev::ReadUInt32(block) != kDbSamplesBytes) { sampleSent = false; return; }
            if (Dev::ReadUInt32(block + 4) != 1) {
                if (nowMs - sampleAtMs >= kPickerSampleTimeoutMs) sampleSent = false;  // re-request next frame
                return;
            }
            if (Dev::ReadUInt32(block + 8) != 1) { sampleSent = false; return; }
            // The band gate applies to acceptance as well as submission: a render-scale change must
            // not let a pending result publish against the new mapping.
            if (!DescInSceneBand()) { sampleSent = false; return; }
            uint64 at = block + 16;
            int rx = int(Dev::ReadUInt32(at)), ry = int(Dev::ReadUInt32(at + 4));
            float value = Dev::ReadFloat(at + 16);
            sampleSent = false;
            if (rx != reqTexelX || ry != reqTexelY) return;  // not our sample; re-request next frame
            lastTexelX = rx;
            lastTexelY = ry;
            lastDz = value;
            lastSampleMs = nowMs;
            if (sampleCam is null || !sampleCam.ok) return;
            auto h = PickAtPixel(sampleCam, samplePx, value);
            if (h !is null && h.ok) {
                @hit = h;
                @hitCam = sampleCam;
                lastHitMs = nowMs;
                PushTrail(h.world, nowMs);
            } else if (h !is null && h.reason != "no_hit") {
                // A miss over sky keeps the last hit; anything else (camera lost, off ray) clears it.
                @hit = null;
                @hitCam = null;
            }
        }

        void PushTrail(const vec3 &in world, double nowMs) {
            if (trail.Length > 0) {
                auto last = trail[trail.Length - 1];
                if (nowMs - last.atMs < kPickerTrailGapMs) return;
                if ((world - last.world).Length() < kPickerTrailGapM) return;
            }
            trail.InsertLast(PickTrailPoint(world, nowMs));  // (PickTrailPoint takes world, atMs)
            // Prune from the front (oldest first) once past the fade length or the cap.
            while (trail.Length > 0 && nowMs - trail[0].atMs > kPickerTrailAgeMs) trail.RemoveAt(0);
            if (trail.Length > kPickerTrailMax) trail.RemoveAt(0);
        }

        // ---- The debug scene ------------------------------------------------------------------------

        string SceneOwner() { return SelfId(); }

        void DropScene() {
            if (!sceneOpen) return;
            sceneOpen = false;
            auto r = g_store.Close(SceneOwner(), SceneJson());
            sceneError = r is null ? "internal" : (r.HasKey("error") ? string(r["error"]) : "");
        }

        Json::Value@ SceneJson() {
            auto o = Json::Object();
            o["scene"] = "DebugPick";
            return o;
        }

        Json::Value@ SphereJson(const string &in id, const vec3 &in p, float radius, float opacity,
                                const string &in color) {
            auto o = Json::Object();
            o["id"] = id;
            o["kind"] = "sphere";
            auto c = Json::Array();
            c.Add(double(p.x)); c.Add(double(p.y)); c.Add(double(p.z));
            o["center"] = c;
            o["radiusM"] = double(radius);
            o["color"] = color;
            o["opacity"] = double(opacity);
            return o;
        }

        // The marker is lifted a little toward the camera that produced the hit, so it is not
        // embedded in the surface it sits on.
        vec3 MarkerPos() {
            if (hitCam is null || !hitCam.ok) return hit.world;
            vec3 dir = hit.world - hitCam.pos;
            float len = dir.Length();
            if (!(len > 0)) return hit.world;
            return hit.world - (dir / len) * 0.25f;
        }

        // A near-invisible speck that keeps the scene (and therefore the native pass) non-empty
        // while the picker is enabled: the depth readback runs inside the pass, so an empty scene
        // would never produce the first hit.
        Json::Value@ SentinelJson() {
            vec3 p = vec3(0, 50, 0);
            if (sampleCam !is null && sampleCam.ok) p = sampleCam.pos + sampleCam.dir * 20.0f;
            return SphereJson("pick-sentinel", p, 0.02f, 0.01f, "neutral");
        }

        void UpdateScene(double nowMs) {
            string owner = SceneOwner();
            auto objects = Json::Array();
            if (hit !is null) {
                objects.Add(SphereJson("pick-marker", MarkerPos(), kPickerMarkerRadiusM, 0.9f, "bad"));
            }
            for (uint i = 0; i < trail.Length; i++) {
                float age = float((nowMs - trail[i].atMs) / kPickerTrailAgeMs);
                float fade = 1.f - Math::Clamp(age, 0.f, 1.f);
                if (fade <= 0.02f) continue;
                objects.Add(SphereJson("pick-trail-" + i, trail[i].world, kPickerTrailRadiusM, 0.6f * fade, "accent"));
            }
            // Prune aged-out points so their ids are removed on the next write.
            while (trail.Length > 0 && nowMs - trail[0].atMs > kPickerTrailAgeMs) trail.RemoveAt(0);
            if (objects.Length == 0) objects.Add(SentinelJson());

            auto input = Json::Object();
            input["scene"] = "DebugPick";
            input["layer"] = "world";
            input["scope"] = "map";
            input["ttlSec"] = 0;  // until closed; the picker owns the lifetime
            input["fade"] = 0;    // no ghost: an off or invalidated picker leaves nothing behind
            input["replace"] = true;
            input["objects"] = objects;
            auto r = g_store.Create(owner, input);
            if (r is null) { sceneError = "internal"; return; }
            sceneError = r.HasKey("error") ? string(r["error"]) : "";
            // A failed rebuild leaves the previous scene (if any) untouched; sceneOpen stays
            // truthful about whether a scene of ours exists.
            if (!r.HasKey("error")) sceneOpen = true;
            // Trail ids shift as points age out; stale ids (pick-trail-N beyond the new length) are
            // removed by the replace above, which rebuilds the whole scene each write.
        }

        // ---- Readout helpers (status window) ----------------------------------------------------------

        string StateLabel() {
            if (!enabled) return "off";
            string why = UnavailableReason();
            if (why.Length > 0) return why;
            if (pausedReason.Length > 0) return "paused (" + pausedReason + ")";
            if (!held) return "holding…";
            if (!DescInSceneBand()) return "render_scale";
            return sampleSent ? "sampling" : "live";
        }

        // The pipeline's own numbers for the Status tool: mouse in, sample pixel, mapping, depth, hit
        // and where the hit reprojects with the camera it was sampled under (should equal samplePx).
        Json::Value@ DiagJson() {
            auto d = Json::Object();
            d["mousePx"] = JVec2(lastMousePx);
            d["samplePx"] = JVec2(samplePx);
            d["texel"] = JVec2(vec2(float(lastTexelX), float(lastTexelY)));
            d["dz"] = lastDz;
            if (sampleCam !is null) {
                auto vp = Json::Array();
                vp.Add(sampleCam.viewport.x); vp.Add(sampleCam.viewport.y);
                vp.Add(sampleCam.viewport.z); vp.Add(sampleCam.viewport.w);
                d["viewport"] = vp;
            }
            if (heldDesc !is null) d["tex"] = JVec2(vec2(float(double(heldDesc["width"])), float(double(heldDesc["height"]))));
            if (hit !is null) {
                d["hit"] = JVec3(hit.world);
                d["ws"] = hit.ws;
                vec2 back;
                float w;
                if (hitCam !is null && ProjectCam(hitCam, hit.world, back, w)) d["hitPx"] = JVec2(back);
            }
            return d;
        }
    }

    PickDev g_picker;

    // DrawNow passes the mouse in backbuffer pixels and the frame's camera; see BeforeDraw.
    void DebugPickerBeforeDraw(const vec2 &in mousePx, CamSnap@ cam) { g_picker.BeforeDraw(mousePx, cam); }
    void DebugPickerTick(double nowMs) { g_picker.Tick(nowMs); }
}
#endif
