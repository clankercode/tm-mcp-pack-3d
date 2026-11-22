#if DEV
namespace Draw3D {
    // DEV-only (spec 09, ruling R84): the Draw3D.DebugTextures tool. Dispatch only validates and queues
    // (one queue, at most 4 pending); the publish coroutine runs list, hide, show's alias resolution and
    // the sample polling; Render() reads every texture-pointer hop (viewport -> bitmap -> +0xA8 ->
    // +0x258) and runs hold (only on a pointer change), preview and request immediately before
    // D3_DrawNow, never from the publish tick. Never registered in a release build (Pack.as, Schemas.as).

    // The DLL request/response block (spec 09 § AngelScript side, DevMem): one 256-byte block, sequential
    // ops. desc @0 (56 bytes; D3DebugSamples' 176 also overlay from 0), preview @64 (56), request @112 (72).
    const uint kDebugBlockBytes = 256;
    const uint kDbDescBytes = 56, kDbPreviewBytes = 56, kDbSamplesBytes = 176;
    const uint kDbOffDesc = 0, kDbOffPreview = 64, kDbOffRequest = 112;

    const uint kDebugViewportBytes = 0x7240;  // E++ DDx11Viewport size 29248 (spec 09 § list)
    const uint kDebugHopRenderInfo = 0xA8;    // CPlugBitmap -> DRenderInfo
    const uint kDebugHopTexture = 0x258;      // DRenderInfo -> ID3D11Texture2D
    const uint kDebugHyperZNod = 0x1170;      // the reflected CVisionResourceFile.BitmapHyperZ cross-check
    const uint kDebugMaxPending = 4;          // spec 09 § Tool: one queue, at most 4 pending
    const uint kDebugKeepResults = 8;
    const double kDebugSampleTimeoutMs = 500;
    const double kDebugShowTimeoutMs = 2000;  // M5: a pending show whose Render walk never came

    // DXGI format values (no game headers here): the viewable depth families and list()'s labels.
    bool DebugIsDepthFormat(uint f) {
        return f == 19 /*R32G8X24_TYPELESS*/ || f == 44 /*R24G8_TYPELESS*/ || f == 39 /*R32_TYPELESS*/
            || f == 53 /*R16_TYPELESS*/;
    }
    string DebugFormatName(uint f) {
        if (f == 19) return "R32G8X24_TYPELESS";
        if (f == 44) return "R24G8_TYPELESS";
        if (f == 39) return "R32_TYPELESS";
        if (f == 53) return "R16_TYPELESS";
        if (f == 41) return "R32_FLOAT";
        if (f == 55) return "R16_UNORM";
        if (f == 26) return "R11G11B10_FLOAT";
        if (f == 10) return "R16G16B16A16_FLOAT";
        if (f == 28) return "R8G8B8A8_UNORM";
        if (f == 29) return "R8G8B8A8_UNORM_SRGB";
        if (f == 87) return "B8G8R8A8_UNORM";
        if (f == 91) return "B8G8R8A8_UNORM_SRGB";
        if (f == 24) return "R10G10B10A2_UNORM";
        if (f == 54) return "R16_FLOAT";
        if (f == 60) return "R8_UNORM";
        if (f == 34) return "R16G16_FLOAT";
        return "" + f;
    }

    // ---- The seams (tests drive the tool without a game or a DLL) -----------------------------------

    interface DebugDll {
        bool Available();  // the loaded DLL resolves D3_DebugTexture
        int Op(uint op, uint64 arg, uint64 io, uint bytes);
        string LastError();
    }

    class LiveDebugDll : DebugDll {
        bool Available() { return g_native.lib !is null && g_native.lib.debugTexture !is null; }
        int Op(uint op, uint64 arg, uint64 io, uint bytes) {
            if (g_native.lib is null || g_native.lib.debugTexture is null) return kD3ErrState;
            return g_native.lib.debugTexture.CallInt32(op, arg, io, bytes);
        }
        string LastError() { return g_native.lib is null ? "" : g_native.lib.LastError(); }
    }

    interface DebugEnv {
        uint64 ViewportAddr();             // the live CDx11Viewport nod address, 0 when there is none
        uint64 ViewportRead(uint off);     // a field of the live viewport nod, 0 on failure
        uint64 SafeRead(uint64 ptr, uint off);  // a fault-safe pointer hop, 0 on failure
        uint64 VtableSeed();               // the first qword of a fresh CPlugBitmap nod
        uint64 HyperZNod();                // viewport + 0x1170, 0 when null
        string NodId(uint64 nod);          // the nod's IdName, "" when not readable
    }

    class LiveDebugEnv : DebugEnv {
        CDx11Viewport@ Vp() {
            auto app = GetApp();
            return app is null ? null : cast<CDx11Viewport>(app.Viewport);
        }
        uint64 ViewportAddr() {
            auto vp = Vp();
            if (vp is null) return 0;
            try { return Dev::ForceCast<uint64>(vp).Get(); } catch { return 0; }
        }
        uint64 ViewportRead(uint off) {
            auto vp = Vp();
            if (vp is null) return 0;
            try { return Dev::GetOffsetUint64(vp, off); } catch { return 0; }
        }
        uint64 SafeRead(uint64 ptr, uint off) {
            try { return Dev::SafeReadUInt64(ptr + off); } catch { return 0; }
        }
        uint64 VtableSeed() {
            try { return Dev::GetOffsetUint64(CPlugBitmap(), 0); } catch { return 0; }
        }
        uint64 HyperZNod() { return ViewportRead(kDebugHyperZNod); }
        // No verified IdName offset exists yet: names surface only through the profile alias
        // (spec 09 § list, "when non-empty").
        string NodId(uint64 nod) { return ""; }
    }

    // The probe's plausibility rule (docs/evidence/gallery-hyperz/probe/HzProbe-main.as).
    bool DebugPlausible(uint64 p) { return p > 0x10000 && p < uint64(0x7fffffffffff) && (p & 7) == 0; }

    // A real JSON null. Json::Value() constructs an empty value that is NOT Type::Null, so outputs
    // that mean "absent" (desc without a binding, held after hide) use this instead.
    Json::Value@ DebugJsonNull() { return Json::Parse("null"); }

    // A hex string like "1640" or "0x1640" to a byte offset; -1 when malformed.
    int DebugParseHex(const string &in s) {
        string h = s.StartsWith("0x") || s.StartsWith("0X") ? s.SubStr(2) : s;
        if (h.Length == 0 || h.Length > 8) return -1;
        int v = 0;
        for (int i = 0; i < h.Length; i++) {
            int d = -1;
            uint8 c = h[i];
            if (c >= 0x30 && c <= 0x39) d = c - 0x30;
            else if (c >= 0x61 && c <= 0x66) d = c - 0x61 + 10;
            else if (c >= 0x41 && c <= 0x46) d = c - 0x41 + 10;
            if (d < 0) return -1;
            v = v * 16 + d;
        }
        return v;
    }

    // ---- The tool -----------------------------------------------------------------------------------

    class DebugTex {
        DebugDll@ dll;
        DebugEnv@ env;
        array<Json::Value@> pending;   // spec 09 § Tool: one queue, at most 4
        array<Json::Value@> results;   // the last 8 finished requests
        uint64 nextId = 1;

        // The held view (spec 09 § show). holding stays true across frames until an auto-off event.
        bool holding = false;
        uint heldOffset = 0;
        string heldAlias = "";
        uint64 heldTexture = 0;       // the pointer last handed to op 2
        Json::Value@ heldDesc = null; // its desc at hold time
        string mode = "";             // "" | depth-fullscreen | depth-inset | color-inset
        bool occlude = false;
        double ttlAtMs = 0;
        float planesNear = 0, planesFar = 0;  // 0: the packet's (the DLL binds its own default)
        float rangeLo = 0.f, rangeHi = 1.f;
        array<float> rect = {0.70f, 0.70f, 0.98f, 0.98f};
        uint64 heldToken = 0;
        uint heldEpoch = 0;
        uint heldDeviceLost = 0;
        string lastOffReason = "";
        double lastOffAtMs = 0;
        Json::Value@ lastList = null;

        // A show whose alias the publish side resolved, waiting for the render walk and hold.
        Json::Value@ showReq = null;
        double showAtMs = 0;  // anchored at StartShow (M5): the pending show's own timeout
        // A sample whose points were validated, waiting for op 4 (Render) then op 5 (publish).
        Json::Value@ sampleReq = null;
        bool sampleSent = false;
        bool sampleAnchored = false;
        double sampleAtMs = 0;
        // The render side's verdict on the pending show ("" until decided).
        string showFailCode = "";
        string showFailPath = "";

        uint64 block = 0;  // the DevMem block: allocated from the publish context, never from dispatch

        DebugTex() { @dll = LiveDebugDll(); @env = LiveDebugEnv(); }

        // ---- DevMem (spec 09 § AngelScript side): allocated once, from the publish context ----
        bool Block() {
            if (block != 0) return true;
            block = g_devMem.Allocate(kDebugBlockBytes);
            return block != 0;
        }

        // ---- Availability (spec 09 § Status) ----
        // release_build never appears here: a release build has no DebugTextures at all.
        string UnavailableReason() {
            if (g_native.profile is null) return "unsupported_build";
            if (!dll.Available()) return "no_debug_export";
            if (RenderMode() != "native") return "not_native";
            return "";
        }

        // ---- The block readers/writers ----
        Json::Value@ DescAt(uint64 p) {
            auto o = Json::Object();
            o["width"] = double(Dev::ReadUInt32(p + 4));
            o["height"] = double(Dev::ReadUInt32(p + 8));
            o["mips"] = double(Dev::ReadUInt32(p + 12));
            o["array"] = double(Dev::ReadUInt32(p + 16));
            o["format"] = double(Dev::ReadUInt32(p + 20));
            o["formatName"] = DebugFormatName(Dev::ReadUInt32(p + 20));
            o["samples"] = double(Dev::ReadUInt32(p + 24));
            o["usage"] = double(Dev::ReadUInt32(p + 32));
            o["bindFlags"] = "0x" + Text::Format("%x", Dev::ReadUInt32(p + 36));
            o["misc"] = "0x" + Text::Format("%x", Dev::ReadUInt32(p + 44));
            o["srvFormat"] = double(Dev::ReadUInt32(p + 48));
            o["srvResult"] = double(Dev::ReadUInt32(p + 52));
            return o;
        }

        void WritePreview() {
            uint64 p = block + kDbOffPreview;
            uint modeOp = uint(mode == "depth-fullscreen" ? 1 : mode == "depth-inset" ? 2 : 3);
            float lo = rangeLo, hi = rangeHi;
            if (mode == "depth-inset" && lo <= 0) lo = 0.5f;
            Dev::Write(p, uint(kDbPreviewBytes));
            Dev::Write(p + 4, modeOp);
            Dev::Write(p + 8, occlude ? 1 : 0);
            Dev::Write(p + 12, 0);
            Dev::Write(p + 16, rect[0]); Dev::Write(p + 20, rect[1]);
            Dev::Write(p + 24, rect[2]); Dev::Write(p + 28, rect[3]);
            Dev::Write(p + 32, lo); Dev::Write(p + 36, hi);
            Dev::Write(p + 40, planesNear); Dev::Write(p + 44, planesFar);
            Dev::Write(p + 48, contourM); Dev::Write(p + 52, maxRangeM);
        }

        // ---- The hop walk (Render only; spec 09 § AngelScript side) ----
        // 0 when the offset holds no bitmap or the chain breaks; the texture pointer otherwise.
        uint64 WalkTexture(uint off) {
            uint64 bmp = env.ViewportRead(off);
            if (!DebugPlausible(bmp)) return 0;
            if (env.SafeRead(bmp, 0) != env.VtableSeed()) return 0;
            uint64 ri = env.SafeRead(bmp, kDebugHopRenderInfo);
            if (!DebugPlausible(ri)) return 0;
            uint64 tex = env.SafeRead(ri, kDebugHopTexture);
            return DebugPlausible(tex) ? tex : 0;
        }

        // ---- Render(): hold (on pointer change), preview, request - before D3_DrawNow ----
        void BeforeDraw() {
            if (showReq !is null) {
                uint64 tex = WalkTexture(heldOffset);
                if (tex == 0) {
                    showFailCode = "no_such_object";
                    showFailPath = "offset";
                } else if (HoldNow(tex)) {
                    // held; the tick that sees holding finish the show
                }
            } else if (holding) {
                uint64 tex = WalkTexture(heldOffset);
                if (tex != heldTexture) { AutoOff("stale"); return; }
            }
            if (!holding) return;
            WritePreview();
            int rc = dll.Op(3, 0, block + kDbOffPreview, kDbPreviewBytes);
            if (rc != kD3Ok) warn("Draw3D: D3_DebugTexture preview " + rc + " (" + dll.LastError() + ")");
            if (sampleReq !is null && !sampleSent) SubmitSample();
        }

        // Hold tex and settle the pending show's mode. False with showFailCode set on failure.
        bool HoldNow(uint64 tex) {
            if (!Block()) { showFailCode = "internal"; showFailPath = ""; return false; }
            int rc = dll.Op(2, tex, block + kDbOffDesc, kDbDescBytes);
            if (rc != kD3Ok) {
                showFailCode = "bad_texture";
                showFailPath = "offset";
                return false;
            }
            auto desc = DescAt(block + kDbOffDesc);
            uint format = uint(double(desc["format"]));
            if (uint(double(desc["srvResult"])) != 0) {
                showFailCode = "bad_state";  // no view of this format (spec 09 § Views)
                // M1: a sample count outside 1/2/4/8 has no compiled views (the DLL reports
                // DXGI_ERROR_UNSUPPORTED); the hold is fine, the show is not viewable.
                uint samples = uint(double(desc["samples"]));
                showFailPath = samples == 1 || samples == 2 || samples == 4 || samples == 8 ? "offset" : "samples";
                return false;
            }
            string want = modeWanted;
            if (want.Length == 0) want = DebugIsDepthFormat(format) ? "depth-fullscreen" : "color-inset";
            if ((want == "depth-fullscreen" || want == "depth-inset") && !DebugIsDepthFormat(format)) {
                showFailCode = "bad_state";
                showFailPath = "mode";
                return false;
            }
            if (want == "depth-fullscreen") {
                if (SceneBackbufferW() == 0 || SceneBackbufferH() == 0) {
                    // M2: no frame has drawn yet (overlayW/H still 0), so the band cannot be judged;
                    // its own path says "retry once a frame has drawn", not "the texture is out of band".
                    showFailCode = "bad_state";
                    showFailPath = "scene_size_unknown";
                    return false;
                }
                if (!InSceneBand(desc)) {
                    showFailCode = "bad_state";
                    showFailPath = "mode";
                    return false;
                }
            }
            if (occlude && want != "depth-fullscreen") {  // e.g. occlude on a colour texture's default
                showFailCode = "bad_state";
                showFailPath = "occlude";
                return false;
            }
            holding = true;
            heldTexture = tex;
            @heldDesc = desc;
            mode = want;
            heldToken = g_native.token;
            heldEpoch = g_epoch.epoch;
            heldDeviceLost = g_native.statsJson.HasKey("deviceLost") ? uint(double(g_native.statsJson["deviceLost"])) : 0;
            return true;
        }

        // The scene band (spec 09 § list/show, "at scene size"): the overlay's own size, ±2%. This is
        // deliberately NOT spec 02's render-scale band (aspect ±1 % + scale 0.5–2.0): at a render scale
        // other than 1.0 the HyperZ texture is not scene-sized, `show HyperZ` answers bad_state (path
        // "mode") and `list` labels it "other". The world layer keeps spec 02's wider band (M2).
        uint SceneBackbufferW() {
            return g_native.statsJson.HasKey("overlayW") ? uint(double(g_native.statsJson["overlayW"])) : 0;
        }

        uint SceneBackbufferH() {
            return g_native.statsJson.HasKey("overlayH") ? uint(double(g_native.statsJson["overlayH"])) : 0;
        }

        bool InSceneBand(Json::Value@ desc) {
            uint bw = SceneBackbufferW(), bh = SceneBackbufferH();
            if (bw == 0 || bh == 0) return false;
            float w = float(double(desc["width"])), h = float(double(desc["height"]));
            return Math::Abs(w / float(bw) - 1.f) < 0.02f && Math::Abs(h / float(bh) - 1.f) < 0.02f;
        }

        // ---- The sample submission (op 4, from Render only) ----
        void SubmitSample() {
            if (!Block()) return;
            auto points = sampleReq["points"];
            uint64 p = block + kDbOffRequest;
            Dev::Write(p, uint(points.Length));
            Dev::Write(p + 4, uint(double(sampleReq.HasKey("sampleIndex") ? sampleReq["sampleIndex"] : Json::Value(0.0))));
            for (uint i = 0; i < points.Length && i < 8; i++) {
                Dev::Write(p + 8 + 8 * i, uint64(TexelX(double(points[int(i)][0]))));
                Dev::Write(p + 12 + 8 * i, uint64(TexelY(double(points[int(i)][1]))));
            }
            int rc = dll.Op(4, 0, block + kDbOffRequest, uint(8 + 8 * points.Length));
            if (rc == kD3Ok) {
                sampleSent = true;
                sampleAnchored = false;  // anchored at the first poll after this submission
            } else {
                warn("Draw3D: D3_DebugTexture request " + rc + " (" + dll.LastError() + ")");
            }
        }

        // screen [u, v] maps through the scene band like the depth test (spec 02 § The depth test):
        // the whole backbuffer spans the whole texture, clamped to its edges (uv 1.0 is the last
        // texel, not one past it); texel points are used as they are.
        int TexelX(double u) {
            if (space == "texel") return int(u);
            if (heldDesc is null) return 0;
            double w = double(heldDesc["width"]);
            return int(Math::Clamp(Math::Floor(u * w), 0.0, w - 1.0));
        }
        int TexelY(double v) {
            if (space == "texel") return int(v);
            if (heldDesc is null) return 0;
            double h = double(heldDesc["height"]);
            return int(Math::Clamp(Math::Floor(v * h), 0.0, h - 1.0));
        }

        // ---- Auto-off (spec 09 § show): as hide, with the reason recorded ----
        void AutoOff(const string &in reason) {
            HideHeld();
            lastOffReason = reason;
            lastOffAtMs = double(Time::Now);
        }

        // The DLL call; the AS state is cleared either way (op 2 arg 0 is idempotent). The native
        // hold slot is shared with the DEV debug picker: while the picker owns it (a show cannot be
        // held then — they are mutually exclusive), a hide must not send op 2 arg 0, or it would
        // release the picker's hold out from under it.
        void HideHeld() {
            if (block != 0 && !g_picker.held) {
                int rc = dll.Op(2, 0, block + kDbOffDesc, kDbDescBytes);
                if (rc != kD3Ok) warn("Draw3D: D3_DebugTexture hide " + rc + " (" + dll.LastError() + ")");
            }
            holding = false;
            heldTexture = 0;
            @heldDesc = null;
            mode = "";
            occlude = false;
            ttlAtMs = 0;
            sampleSent = false;
        }

        // ---- The publish tick: list, hide, show resolution, auto-off, sample polling ----
        void Tick(double nowMs) {
            // Auto-off checks (spec 09 § show): ttl, map epoch, native mode, token (rebind), device loss.
            if (holding) {
                if (ttlAtMs > 0 && nowMs >= ttlAtMs) AutoOff("ttl");
                else if (g_epoch.epoch != heldEpoch) AutoOff("map_epoch");
                else if (RenderMode() != "native") AutoOff("not_native");
                else if (g_native.token != heldToken) AutoOff("rebind");
                else if (g_native.statsJson.HasKey("deviceLost")
                         && uint(double(g_native.statsJson["deviceLost"])) != heldDeviceLost) AutoOff("device_lost");
            }
            // Downward: retiring a request removes it from pending mid-loop, and a rising index
            // would skip the element shifted into the just-vacated slot.
            for (int i = int(pending.Length) - 1; i >= 0; i--) {
                Json::Value@ req = pending[uint(i)];
                if (string(req["state"]) == "queued") req["state"] = "running";
                string action = string(req["action"]);
                if (action == "list") {
                    DoList(req, nowMs);
                } else if (action == "hide") {
                    if (showReq !is null) {  // a pending show never survives the hide (spec 09 § hide)
                        FinishFailed(showReq, "superseded", "", nowMs);
                        @showReq = null;
                        showFailCode = "";
                        showFailPath = "";
                    }
                    if (holding) AutoOff("hide");
                    else HideHeld();  // idempotent: release the DLL side even if only it held something
                    lastOffReason = "hide";
                    lastOffAtMs = nowMs;
                    auto o = Json::Object();
                    o["held"] = DebugJsonNull();  // hide is idempotent; nothing is held after it
                    FinishDone(req, o, nowMs);
                } else if (action == "show") {
                    if (showReq !is null && showReq !is req) {
                        // show again replaces it (spec 09 § show): one texture is held at a time.
                        // The pending loop runs newest-first, so the already-started show is only
                        // superseded when THIS request is the newer one (ids are monotonic).
                        if (double(showReq["id"]) < double(req["id"])) {
                            FinishFailed(showReq, "superseded", "", nowMs);
                            @showReq = null;
                            showFailCode = "";
                            showFailPath = "";
                        } else {
                            FinishFailed(req, "superseded", "", nowMs);
                            continue;
                        }
                    }
                    if (showReq is null) StartShow(req, nowMs);
                    if (showReq is req) {
                        if (showFailCode.Length > 0) {
                            FinishFailed(req, showFailCode, showFailPath, nowMs);
                            @showReq = null;
                            showFailCode = "";
                            showFailPath = "";
                        } else if (holding) {
                            FinishDone(req, ShowOutput(), nowMs);
                            @showReq = null;
                        } else if (nowMs - showAtMs >= kDebugShowTimeoutMs) {
                            // M5: Render never walked it - the renderer left native (or never drew).
                            // The show fails rather than squatting on a queue slot; a retry after the
                            // renderer is back is the obvious next step.
                            FinishFailed(req, "bad_state", "renderer_left_native", nowMs);
                            @showReq = null;
                        }
                    }
                } else if (action == "sample") {
                    string gate = UnavailableReason();
                    if (gate.Length > 0) { FinishFailed(req, "renderer_unavailable", "", nowMs); continue; }
                    if (!holding) { FinishFailed(req, "bad_state", "points", nowMs); continue; }
                    if (sampleReq is null) {
                        @sampleReq = req;  // Render submits op 4 at the next draw
                        space = req.HasKey("space") ? string(req["space"]) : "screen";
                        sampleAnchored = false;
                    } else if (sampleReq !is req) {
                        // A newer sample supersedes a pending one (spec 09 § sample).
                        FinishFailed(sampleReq, "superseded", "points", nowMs);
                        @sampleReq = req;
                        space = req.HasKey("space") ? string(req["space"]) : "screen";
                        sampleSent = false;
                        sampleAnchored = false;
                    } else if (sampleSent) {
                        if (!Block()) { FinishFailed(req, "internal", "", nowMs); continue; }
                        if (!sampleAnchored) {
                            // The timeout window starts at the first poll after Render submitted it.
                            sampleAnchored = true;
                            sampleAtMs = nowMs;
                        }
                        if (dll.Op(5, 0, block + kDbOffDesc, kDbSamplesBytes) != kD3Ok) {
                            FinishFailed(req, "internal", "", nowMs);
                            continue;
                        }
                        if (Dev::ReadUInt32(block + 4) == 1) {
                            FinishDone(req, SamplesOutput(req), nowMs);
                        } else if (nowMs - sampleAtMs >= kDebugSampleTimeoutMs) {
                            FinishFailed(req, "timeout", "points", nowMs);
                        }
                    }
                }
            }
        }

        // ---- list (one publish tick; spec 09 § list) ----
        void DoList(Json::Value@ req, double nowMs) {
            uint lo = 0, hi = kDebugViewportBytes;
            if (req.HasKey("range")) {
                lo = uint(double(req["range"][0]));
                hi = uint(double(req["range"][1]));
            }
            uint64 seed = env.VtableSeed();
            uint64 hyperz = env.HyperZNod();
            if (seed == 0 || (hyperz != 0 && env.SafeRead(hyperz, 0) != seed)) {
                FinishFailed(req, "internal", "", nowMs);
                return;
            }
            bool describe = dll.Available() && RenderMode() == "native";
            if (describe && !Block()) describe = false;
            auto bitmaps = Json::Array();
            uint found = 0;
            for (uint off = lo; off + 8 <= hi; off += 8) {
                uint64 bmp = env.ViewportRead(off);
                if (!DebugPlausible(bmp) || env.SafeRead(bmp, 0) != seed) continue;
                found++;
                auto e = Json::Object();
                e["offset"] = "0x" + Text::Format("%x", off);
                string alias = AliasAt(off);
                if (alias.Length > 0) e["alias"] = alias;
                string nodId = env.NodId(bmp);
                if (nodId.Length > 0) e["nodId"] = nodId;
                uint64 ri = env.SafeRead(bmp, kDebugHopRenderInfo);
                uint64 tex = DebugPlausible(ri) ? env.SafeRead(ri, kDebugHopTexture) : 0;
                if (!DebugPlausible(tex)) tex = 0;
                e["texture"] = tex == 0 ? DebugJsonNull() : Json::Value("0x" + Text::Format("%llx", tex));
                if (tex == 0) {
                    e["reason"] = DebugPlausible(ri) ? "no texture" : "no render info";
                }
                if (tex != 0 && describe) {
                    if (dll.Op(1, tex, block + kDbOffDesc, kDbDescBytes) == kD3Ok) {
                        auto desc = DescAt(block + kDbOffDesc);
                        e["desc"] = desc;
                        e["viewable"] = uint(double(desc["srvResult"])) == 0;
                        e["plausible"] = PlausibleLabel(desc);
                    } else {
                        e["desc"] = Json::Object();
                        e["viewable"] = false;
                        e["plausible"] = "other";
                        e["reason"] = "rejected: " + dll.LastError();
                    }
                } else if (tex != 0) {
                    e["desc"] = DebugJsonNull();
                    e["viewable"] = DebugJsonNull();
                    e["plausible"] = "unknown (no binding)";
                }
                bitmaps.Add(e);
            }
            auto o = Json::Object();
            uint64 vpAddr = env.ViewportAddr();
            o["viewport"] = vpAddr == 0 ? "" : "0x" + Text::Format("%llx", vpAddr);
            o["build"] = g_statusExe;
            auto scanned = Json::Array();
            scanned.Add(double(lo));
            scanned.Add(double(hi));
            o["scanned"] = scanned;
            o["described"] = describe;
            if (!describe) o["rendererReason"] = UnavailableReason();
            o["bitmaps"] = bitmaps;
            auto ll = Json::Object();
            ll["atMs"] = nowMs;
            ll["bitmaps"] = found;
            @lastList = ll;
            FinishDone(req, o, nowMs);
        }

        // The profile alias for a viewport offset, or "" (spec 09 § Tool).
        string AliasAt(uint off) {
            BuildProfile@ p = g_native.profile;
            if (p is null) return "";
            if (p.sceneDepth.Length > 0 && p.sceneDepth[0] == off) return "HyperZ";
            if (p.depthBufferOff == off) return "DepthBuffer";
            return "";
        }

        // The plausible heuristic (spec 09 § list): a label, never a decision.
        string PlausibleLabel(Json::Value@ desc) {
            uint w = uint(double(desc["width"])), h = uint(double(desc["height"]));
            uint format = uint(double(desc["format"]));
            uint bw = g_native.statsJson.HasKey("overlayW") ? uint(double(g_native.statsJson["overlayW"])) : 0;
            uint bh = g_native.statsJson.HasKey("overlayH") ? uint(double(g_native.statsJson["overlayH"])) : 0;
            if (bw == 0 || bh == 0) return "other";
            bool sceneSize = w == bw && h == bh;
            if (DebugIsDepthFormat(format)) return sceneSize ? "scene depth" : "other";
            if ((format == 26 || format == 10) && sceneSize) return "scene colour";
            if (w * 2 == bw && h * 2 == bh) return "half-size";
            if (sceneSize) return "backbuffer-sized";
            return "other";
        }

        // ---- show's publish side: the alias -> offset resolution and the parameters ----
        void StartShow(Json::Value@ req, double nowMs) {
            string gate = UnavailableReason();
            if (gate.Length > 0) { FinishFailed(req, "renderer_unavailable", "", nowMs); return; }
            string name = req.HasKey("name") ? string(req["name"]) : "";
            uint off = 0;
            if (name.Length > 0) {
                BuildProfile@ p = g_native.profile;
                if (name == "HyperZ" && p !is null && p.sceneDepth.Length > 0) {
                    off = p.sceneDepth[0];
                } else if (name == "DepthBuffer" && p !is null) {
                    off = p.depthBufferOff;
                } else {
                    FinishFailed(req, "bad_value", "name", nowMs);
                    return;
                }
            } else {
                auto v = req["offset"];
                off = v.GetType() == Json::Type::Number ? uint(double(v)) : uint(DebugParseHex(string(v)));
            }
            if (off == 0 || off >= kDebugViewportBytes || off % 8 != 0) {
                FinishFailed(req, "bad_value", "offset", nowMs);
                return;
            }
            // A new show replaces the current hold (spec 09 § show: one texture at a time). Not an
            // auto-off event: the old view yields; the new one is described when Render walks it.
            if (holding) HideHeld();
            heldOffset = off;
            heldAlias = name;
            modeWanted = req.HasKey("mode") ? string(req["mode"]) : "";
            occlude = req.HasKey("occlude") && bool(req["occlude"]);
            contourM = req.HasKey("contourM") ? float(double(req["contourM"])) : 8.f;
            if (req.HasKey("maxRangeM")) {
                maxRangeM = float(double(req["maxRangeM"]));
            } else {
                // R100: the default range is min(far, 500) m, floored at 2 - the raw 50 km far plane
                // leaves an ~18-level grey spread at editor distances, 500 m gives ~50; no camera yet
                // (or an unset far) means 500. The DLL also maps <= 0 to 500 (defence in depth).
                float far = 500.f;
                if (g_snap !is null && g_snap.cam !is null && g_snap.cam.ok && g_snap.cam.farZ > 0) far = g_snap.cam.farZ;
                maxRangeM = Math::Max(2.f, Math::Min(far, 500.f));
            }
            if (req.HasKey("planes")) {
                planesNear = float(double(req["planes"][0]));
                planesFar = float(double(req["planes"][1]));
            } else {
                planesNear = 0; planesFar = 0;
            }
            if (req.HasKey("rect")) {
                for (uint i = 0; i < 4; i++) rect[i] = float(double(req["rect"][int(i)]));
            } else {
                rect = {0.70f, 0.70f, 0.98f, 0.98f};
            }
            rangeLo = 0.f; rangeHi = 1.f;
            if (req.HasKey("range")) {
                rangeLo = float(double(req["range"][0]));
                rangeHi = float(double(req["range"][1]));
            } else if (req.HasKey("mode") && string(req["mode"]) == "depth-inset") {
                rangeLo = 0.f;  // the DLL clamps lo to >= 0.5; hi is maxRangeM (always real since R100)
                rangeHi = maxRangeM;
            }
            double ttl = req.HasKey("ttlSec") ? double(req["ttlSec"]) : 300.0;
            ttlAtMs = ttl > 0 ? nowMs + ttl * 1000.0 : 0;
            showFailCode = "";
            showFailPath = "";
            showAtMs = nowMs;
            @showReq = req;
        }

        Json::Value@ ShowOutput() {
            auto o = Json::Object();
            o["offset"] = "0x" + Text::Format("%x", heldOffset);
            if (heldAlias.Length > 0) o["alias"] = heldAlias;
            o["texture"] = "0x" + Text::Format("%llx", heldTexture);
            o["desc"] = heldDesc;
            o["mode"] = mode;
            if (mode == "depth-fullscreen") o["occlude"] = occlude;
            if (mode != "color-inset") o["maxRangeM"] = maxRangeM;  // the resolved range (R100 default included)
            if (mode == "depth-inset") {
                auto r = Json::Array();
                r.Add(rangeLo);
                r.Add(rangeHi);
                o["range"] = r;
            }
            if (mode != "depth-fullscreen") {
                auto r = Json::Array();
                r.Add(rect[0]); r.Add(rect[1]); r.Add(rect[2]); r.Add(rect[3]);
                o["rect"] = r;
            }
            if (heldDesc !is null && uint(double(heldDesc["samples"])) > 1) o["msaa"] = "sample 0";
            o["ttlSec"] = ttlAtMs > 0 ? Math::Max(0.0, (ttlAtMs - double(Time::Now)) / 1000.0) : 0.0;
            return o;
        }

        // ---- sample's output (spec 09 § sample) ----
        Json::Value@ SamplesOutput(Json::Value@ req) {
            auto o = Json::Object();
            o["frame"] = double(Dev::ReadUInt32(block + 12));
            uint count = Dev::ReadUInt32(block + 8);
            auto points = req["points"];
            auto samples = Json::Array();
            bool depth = heldDesc !is null && DebugIsDepthFormat(uint(double(heldDesc["format"])));
            bool single = heldDesc !is null && uint(double(heldDesc["samples"])) == 1;
            float n = planesNear, f = planesFar;
            if (req.HasKey("planes")) {  // the sample's own planes override the show's (spec 09 § sample)
                n = float(double(req["planes"][0]));
                f = float(double(req["planes"][1]));
            }
            // The snapshot is a handle and its camera may be absent (Inspect.as guards the same way);
            // without planes, linearM is simply omitted.
            if (!(n > 0 && f > n) && g_snap !is null && g_snap.cam !is null && g_snap.cam.ok) {
                n = g_snap.cam.nearZ;
                f = g_snap.cam.farZ;
            }
            for (uint i = 0; i < count && i < 8; i++) {
                uint64 p = block + 16 + 20 * i;
                auto s = Json::Object();
                auto point = Json::Array();
                point.Add(double(points[int(i)][0]));
                point.Add(double(points[int(i)][1]));
                s["point"] = point;
                auto texel = Json::Array();
                texel.Add(double(Dev::ReadUInt32(p)));
                texel.Add(double(Dev::ReadUInt32(p + 4)));
                s["texel"] = texel;
                s["raw"] = "0x" + Text::Format("%08x", Dev::ReadUInt32(p + 8));
                if (single) s["rawHi"] = "0x" + Text::Format("%08x", Dev::ReadUInt32(p + 12));
                float v = Dev::ReadFloat(p + 16);
                s["value"] = v;
                if (depth && n > 0 && f > n)
                    s["linearM"] = double(n * f / Math::Max(v * (f - n) + n, 1e-6f));
                samples.Add(s);
            }
            o["samples"] = samples;
            @sampleReq = null;
            sampleSent = false;
            return o;
        }

        // ---- The request bookkeeping ----
        Json::Value@ Queue(const string &in action, Json::Value@ input, double nowMs) {
            auto req = Json::Object();
            req["id"] = nextId;
            req["action"] = action;
            req["state"] = "queued";
            req["queuedAtMs"] = nowMs;
            const array<string> copy = {"offset", "name", "mode", "contourM", "maxRangeM", "occlude", "planes",
                "ttlSec", "range", "rect", "points", "space", "sampleIndex"};
            for (uint i = 0; i < copy.Length; i++)
                if (input.HasKey(copy[i])) req[copy[i]] = input[copy[i]];
            nextId++;
            pending.InsertLast(req);
            auto o = Json::Object();
            auto r = Json::Object();
            r["id"] = req["id"];
            r["state"] = "queued";
            o["request"] = r;
            return o;
        }

        void FinishDone(Json::Value@ req, Json::Value@ output, double nowMs) {
            req["state"] = "done";
            req["finishedAtMs"] = nowMs;
            if (output !is null) req["output"] = output;
            Retire(req);
        }

        void FinishFailed(Json::Value@ req, const string &in code, const string &in path, double nowMs) {
            req["state"] = "failed";
            req["reason"] = code;
            if (path.Length > 0) req["path"] = path;
            req["finishedAtMs"] = nowMs;
            Retire(req);
        }

        void Retire(Json::Value@ req) {
            if (req is sampleReq) { @sampleReq = null; sampleSent = false; sampleAnchored = false; }
            int at = -1;
            for (uint i = 0; i < pending.Length; i++)
                if (pending[i] is req) { at = int(i); break; }
            if (at >= 0) pending.RemoveAt(uint(at));
            results.InsertLast(req);
            while (results.Length > kDebugKeepResults) results.RemoveAt(0);
        }

        // ---- Status (spec 09 § Status) ----
        Json::Value@ StatusJson() {
            auto o = Json::Object();
            string reason = UnavailableReason();
            o["available"] = reason.Length == 0;
            if (reason.Length > 0) o["reason"] = reason;
            if (holding) {
                auto h = Json::Object();
                h["offset"] = "0x" + Text::Format("%x", heldOffset);
                if (heldAlias.Length > 0) h["alias"] = heldAlias;
                h["texture"] = "0x" + Text::Format("%llx", heldTexture);
                h["mode"] = mode;
                h["occlude"] = occlude;
                h["stale"] = false;
                if (ttlAtMs > 0) h["ttlRemainingSec"] = Math::Max(0.0, (ttlAtMs - double(Time::Now)) / 1000.0);
                o["held"] = h;
            } else {
                o["held"] = DebugJsonNull();
            }
            if (lastOffReason.Length > 0) {
                auto off = Json::Object();
                off["reason"] = lastOffReason;
                off["atMs"] = lastOffAtMs;
                o["lastOff"] = off;
            } else {
                o["lastOff"] = DebugJsonNull();
            }
            o["lastList"] = lastList is null ? DebugJsonNull() : lastList;
            return o;
        }

        // Status warnings (spec 09 § Status): a capture with a view on is never mistaken for a clean one.
        string Warning() {
            if (!holding) return "";
            if (mode == "depth-fullscreen") return "DEV depth view replaces the game image (Draw3D.DebugTextures hide)";
            return "debug texture preview is on (DEV)";
        }

        // ---- Stop / teardown ----
        // Native::Detach runs this before D3_Detach (spec 09 § AngelScript side). The block is freed
        // here, from the owning context, while it is still the newest live allocation (LIFO).
        void Stop() {
            HideHeld();
            for (uint i = 0; i < pending.Length; i++) {
                pending[i]["state"] = "failed";
                pending[i]["reason"] = "detached";
                pending[i]["finishedAtMs"] = double(Time::Now);
                results.InsertLast(pending[i]);
            }
            pending.Resize(0);
            while (results.Length > kDebugKeepResults) results.RemoveAt(0);
            @sampleReq = null;
            @showReq = null;
            sampleSent = false;
            sampleAnchored = false;
            if (block != 0) g_devMem.Free(block);
            block = 0;
        }

        // The show parameters, filled by StartShow and consumed by WritePreview.
        string modeWanted = "";
        float contourM = 8.f, maxRangeM = 500.f;  // R100 default: min(far, 500) m, floored at 2 (set at StartShow)
        string space = "screen";
    }

    DebugTex g_debugTex;

    // ---- The tool's published surface (Schemas.as picks these up in DEV builds only) -----------------

    const array<string> kDevToolNames = {"DebugTextures"};

    const string kDescDebugTextures = "DEV only. Inspect the game's live D3D11 textures: list the viewport's bitmaps (offsets, descs), show one (depth-fullscreen replaces the image with a distance view; the insets keep the game visible), sample up to 8 texels (async), hide. Every action is queued; {action:\"result\"} reads it back. Marks still draw over the view.";

    const string kInputDebugTextures = "{\"type\":\"object\",\"additionalProperties\":false,\"required\":[\"action\"],\"properties\":{\"action\":{\"enum\":[\"list\",\"show\",\"sample\",\"hide\",\"result\"]},\"request\":{\"type\":\"number\"},\"offset\":{\"type\":[\"string\",\"number\"]},\"name\":{\"type\":\"string\"},\"mode\":{\"enum\":[\"depth-fullscreen\",\"depth-inset\",\"color-inset\"]},\"contourM\":{\"type\":\"number\"},\"maxRangeM\":{\"type\":\"number\"},\"occlude\":{\"type\":\"boolean\"},\"planes\":{\"type\":\"array\"},\"ttlSec\":{\"type\":\"number\"},\"range\":{\"type\":\"array\"},\"rect\":{\"type\":\"array\"},\"points\":{\"type\":\"array\"},\"space\":{\"enum\":[\"screen\",\"texel\"]},\"sampleIndex\":{\"type\":\"number\"}}}";

    const string kAnnotationsDebugTextures = "{\"destructiveHint\":false,\"readOnlyHint\":false,\"openWorldHint\":false}";

    const string kOutputDebugTextures = "{\"type\":\"object\",\"required\":[\"request\"],\"properties\":{\"request\":{\"type\":\"object\",\"required\":[\"id\",\"state\"],\"properties\":{\"id\":{\"type\":\"integer\"},\"state\":{\"enum\":[\"queued\",\"running\",\"done\",\"failed\"]},\"reason\":{\"type\":\"string\"},\"output\":{\"type\":\"object\"}}}}}";

    // ---- The dispatch (validate + queue; spec 09 § Tool) ---------------------------------------------

    Json::Value@ DebugTexturesTool(Json::Value@ input) {
        const array<string> keys = {"action", "request", "offset", "name", "mode", "contourM", "maxRangeM",
            "occlude", "planes", "ttlSec", "range", "rect", "points", "space", "sampleIndex"};
        auto v = g_store.Begin(input, keys);
        if (!v.ok()) return g_store.Fail(v);
        string action = input.HasKey("action") ? string(input["action"]) : "";
        if (action == "result") {
            double id = input.HasKey("request") && input["request"].GetType() == Json::Type::Number
                ? double(input["request"]) : -1.0;
            if (id < 0 || id != Math::Floor(id))
                return Err("bad_request", "Missing or malformed field.", "request",
                    "Give the id a previous call returned, as a number.");
            for (uint i = 0; i < g_debugTex.results.Length; i++) {
                if (double(g_debugTex.results[i]["id"]) != id) continue;
                auto o = Json::Object();
                o["request"] = CloneJson(g_debugTex.results[i]);
                return Ok(o);
            }
            for (uint i = 0; i < g_debugTex.pending.Length; i++) {
                if (double(g_debugTex.pending[i]["id"]) != id) continue;
                auto o = Json::Object();
                o["request"] = CloneJson(g_debugTex.pending[i]);
                return Ok(o);
            }
            return Err("bad_request", "Unknown request " + int64(id) + ".", "request",
                "Results are kept for the last " + kDebugKeepResults + " requests; run the action again.");
        }
        if (action == "list") {
            if (input.HasKey("range")) {
                auto r = input["range"];
                if (r.GetType() != Json::Type::Array || r.Length != 2)
                    return Err("bad_value", "Expected [lo, hi] byte offsets.", "range",
                        "Default [0, " + kDebugViewportBytes + ").");
                for (uint i = 0; i < 2; i++) {
                    double d = double(r[int(i)]);
                    if (d != Math::Floor(d) || d < 0 || d > 4294967295.0)
                        return Err("bad_value", "Expected byte offsets.", "range[" + i + "]", "Whole numbers.");
                }
                uint lo = uint(double(r[0])), hi = uint(double(r[1]));
                if (lo % 8 != 0 || lo >= hi || hi > kDebugViewportBytes)
                    return Err("bad_value", "The scan range is 8-byte aligned and inside the viewport.", "range",
                        "Use [0, " + kDebugViewportBytes + ").");
            }
        } else if (action == "show") {
            Json::Value@ e = ValidateShow(input);
            if (e !is null) return e;
        } else if (action == "sample") {
            Json::Value@ e = ValidateSample(input);
            if (e !is null) return e;
        } else if (action != "hide") {
            return Err("bad_request", "Unknown action '" + action + "'.", "action",
                "list, show, sample, hide or result.");
        }
        if (g_debugTex.pending.Length >= kDebugMaxPending) {
            auto r = Err("limit_requests", kDebugMaxPending + " requests are already pending.", "",
                "Read one back with {action: \"result\"} and retry.");
            r["retryable"] = true;
            return r;
        }
        return Ok(g_debugTex.Queue(action, input, double(Time::Now)));
    }

    Json::Value@ ValidateShow(Json::Value@ input) {
        bool hasOffset = input.HasKey("offset"), hasName = input.HasKey("name");
        if (hasOffset && hasName)
            return Err("bad_value", "Use exactly one of offset or name.", "name", "Run list first and pick one.");
        if (!hasOffset && !hasName)
            return Err("bad_request", "Missing required field.", "offset",
                "Give offset (from list) or name (HyperZ, DepthBuffer).");
        if (hasName) {
            string name = string(input["name"]);
            if (name != "HyperZ" && name != "DepthBuffer")
                return Err("bad_value", "Unknown name '" + name + "'.", "name",
                    "Run list for the viewport's offsets; known aliases: HyperZ, DepthBuffer.");
        } else {
            auto o = input["offset"];
            int off = o.GetType() == Json::Type::Number ? (double(o) == Math::Floor(double(o)) ? int(double(o)) : -1)
                                                        : DebugParseHex(string(o));
            if (off < 0 || uint(off) >= kDebugViewportBytes || off % 8 != 0)
                return Err("bad_value", "The offset is 8-byte aligned and inside the viewport.", "offset",
                    "Run list; its offsets can be sent back unchanged.");
        }
        if (input.HasKey("mode")) {
            string m = string(input["mode"]);
            if (m != "depth-fullscreen" && m != "depth-inset" && m != "color-inset")
                return Err("bad_value", "Unknown mode '" + m + "'.", "mode",
                    "depth-fullscreen, depth-inset or color-inset.");
            if (input.HasKey("occlude") && bool(input["occlude"]) && m != "depth-fullscreen")
                return Err("bad_state", "occlude applies to depth-fullscreen only.", "occlude",
                    "Drop occlude or use mode depth-fullscreen.");
        }
        // occlude without a mode is fine: a depth texture defaults to depth-fullscreen (HoldNow
        // rejects the combination a colour format resolves to).
        if (input.HasKey("contourM")) {
            double c = double(input["contourM"]);
            if (c != 0 && (!(c >= 0.5) || c > 1000))
                return Err("bad_value", "contourM is 0 or 0.5 to 1000 metres.", "contourM", "Default 8.");
        }
        if (input.HasKey("maxRangeM")) {
            double m = double(input["maxRangeM"]);
            if (!(m >= 2) || m > 100000)
                return Err("bad_value", "maxRangeM is 2 to 100000 metres.", "maxRangeM",
                    "Default min(far, 500) metres (R100).");
        }
        if (input.HasKey("planes")) {
            auto p = input["planes"];
            if (p.GetType() != Json::Type::Array || p.Length != 2)
                return Err("bad_value", "planes is [near, far].", "planes", "Default: the world layer's mapping.");
            double n = double(p[0]), f = double(p[1]);
            if (!(n > 0) || !(f > n))
                return Err("bad_value", "planes is [near, far] with 0 < near < far.", "planes", "");
        }
        if (input.HasKey("rect")) {
            auto r = input["rect"];
            if (r.GetType() != Json::Type::Array || r.Length != 4)
                return Err("bad_value", "rect is [x0, y0, x1, y1] in 0..1.", "rect", "");
            double x0 = double(r[0]), y0 = double(r[1]), x1 = double(r[2]), y1 = double(r[3]);
            if (!(x0 >= 0) || !(y0 >= 0) || !(x0 < x1) || !(y0 < y1) || x1 > 1 || y1 > 1)
                return Err("bad_value", "rect is [x0, y0, x1, y1] with 0 <= x0 < x1 <= 1.", "rect", "");
        }
        if (input.HasKey("range")) {
            auto r = input["range"];
            if (r.GetType() != Json::Type::Array || r.Length != 2)
                return Err("bad_value", "range is two numbers.", "range", "");
            if (!(double(r[1]) > double(r[0])))
                return Err("bad_value", "range is [lo, hi] with lo < hi.", "range", "");
        }
        if (input.HasKey("ttlSec")) {
            double t = double(input["ttlSec"]);
            if (t < 0 || t > 86400 || t != Math::Floor(t))
                return Err("bad_value", "ttlSec is 0 to 86400 whole seconds.", "ttlSec", "0 = until hide; default 300.");
        }
        return null;
    }

    Json::Value@ ValidateSample(Json::Value@ input) {
        if (!g_debugTex.holding)
            return Err("bad_state", "Nothing is held.", "points", "show a texture first; hide releases it.");
        if (!input.HasKey("points") || input["points"].GetType() != Json::Type::Array
            || input["points"].Length < 1 || input["points"].Length > 8)
            return Err("bad_value", "points is 1 to 8 [x, y] pairs.", "points", "");
        for (uint i = 0; i < input["points"].Length; i++) {
            auto p = input["points"][int(i)];
            if (p.GetType() != Json::Type::Array || p.Length != 2)
                return Err("bad_value", "Each point is [x, y].", "points[" + i + "]", "");
        }
        if (input.HasKey("space") && string(input["space"]) != "screen" && string(input["space"]) != "texel")
            return Err("bad_value", "space is screen or texel.", "space", "Default screen.");
        if (input.HasKey("planes")) {  // same shape as show's (SamplesOutput reads it unguarded)
            auto p = input["planes"];
            if (p.GetType() != Json::Type::Array || p.Length != 2)
                return Err("bad_value", "planes is [near, far].", "planes", "Default: the world layer's mapping.");
            double n = double(p[0]), f = double(p[1]);
            if (!(n > 0) || !(f > n))
                return Err("bad_value", "planes is [near, far] with 0 < near < far.", "planes", "");
        }
        if (input.HasKey("sampleIndex")) {
            double si = double(input["sampleIndex"]);
            if (si != Math::Floor(si) || si < 0)
                return Err("bad_value", "sampleIndex is a whole number from 0.", "sampleIndex", "");
            if (g_debugTex.heldDesc !is null && si >= double(g_debugTex.heldDesc["samples"]))
                return Err("bad_value", "sampleIndex exceeds the texture's sample count.", "sampleIndex", "");
        }
        return null;
    }

    // ---- The hook entry points (Native.as, Api.as, Main.as call these in DEV builds only) -------------

    void DebugTexturesTick(double nowMs) { g_debugTex.Tick(nowMs); }

    void DebugTexturesBeforeDraw() { g_debugTex.BeforeDraw(); }

    void DebugTexturesStop() { g_debugTex.Stop(); }

    Json::Value@ DebugTexturesStatusJson() { return g_debugTex.StatusJson(); }
    string DebugTexturesWarning() { return g_debugTex.Warning(); }

    // ---- The NanoVG label and border (spec 09 § show) ------------------------------------------------

    void DebugTexturesDrawLabel() {
        if (!g_debugTex.holding || g_debugTex.mode.Length == 0) return;
        if (g_snap is null) return;  // M7: the two-level guard Callouts and SamplesOutput use
        auto cam = g_snap.cam;
        if (cam is null) return;
        if (!g_calloutDraw.FontReady()) return;
        vec4 vp = cam.viewport;
        nvg::FontFace(g_calloutFont);
        nvg::FontSize(15);
        nvg::TextAlign(int(nvg::Align::Left) | int(nvg::Align::Middle));
        nvg::FillColor(vec4(1, 1, 1, 0.92));
        if (g_debugTex.mode == "depth-fullscreen") {
            nvg::Text(vp.x + 10, vp.y + 16, "DEV depth view (Draw3D.DebugTextures hide)");
            return;
        }
        // The insets: a 1 px white border and a label at the rect's top-left.
        float x0 = vp.x + g_debugTex.rect[0] * vp.z, y0 = vp.y + g_debugTex.rect[1] * vp.w;
        float x1 = vp.x + g_debugTex.rect[2] * vp.z, y1 = vp.y + g_debugTex.rect[3] * vp.w;
        nvg::BeginPath();
        nvg::Rect(x0, y0, x1 - x0, y1 - y0);
        nvg::StrokeWidth(1);
        nvg::StrokeColor(vec4(1, 1, 1, 0.85));
        nvg::Stroke();
        nvg::Text(x0 + 8, y0 + 12, "DEV texture view (Draw3D.DebugTextures hide)");
    }
}
#endif
