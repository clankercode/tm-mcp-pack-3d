namespace Draw3D {
    // The native renderer's AngelScript side (spec 02 § Binding, spec 03, spec 07 § Loading the DLL):
    // build profile and eligibility, the DLL import, the stability window, D3_Bind / D3_DrawNow from Render(),
    // the per-tick packet publish, the bad_format and device-loss checks, and the queued rebind request.
    // Every DLL call runs on the plugin callback thread (spec 03 § Threading).

    // Copied from tm-control-mcp/src/McpTools.as `IsLoadingLike` (XertroV): loading progress showing, or the
    // editor's "Updating data..." wait dialog. The pure form takes the values so tests can drive it.
    bool IsLoadingLikeState(bool hasApp, bool loadProgressShown, bool waitMessage) {
        if (!hasApp) return true; // spec 02 § Binding step 0: a missing app counts as loading
        return loadProgressShown || waitMessage;
    }

    bool IsLoadingLike() {
        auto app = cast<CTrackMania>(GetApp());
        if (app is null) return IsLoadingLikeState(false, false, false);
        auto lp = app.LoadProgress;
        auto bd = app.BasicDialogs;
        return IsLoadingLikeState(true, lp !is null && lp.State != NGameLoadProgress::EState::Disabled,
            bd !is null && bd.Dialog == CGameDialogs::EDialog::WaitMessage);
    }

    // Binding step 0: the three sampled pointers identical on 30 consecutive non-loading publish ticks. A loading
    // tick, a zero pointer, or any change clears the window.
    class StabilityWindow {
        uint64 dev, ctx, sc;
        uint count;

        void Reset() {
            dev = 0; ctx = 0; sc = 0;
            count = 0;
        }

        // True once the window is complete (and on every later equal sample).
        bool Feed(bool loading, uint64 dev, uint64 ctx, uint64 sc) {
            if (loading || dev == 0 || ctx == 0 || sc == 0) {
                Reset();
                return false;
            }
            if (count == 0 || dev != this.dev || ctx != this.ctx || sc != this.sc) {
                this.dev = dev; this.ctx = ctx; this.sc = sc;
                count = 1;
                return false;
            }
            if (count < kStableTicks) count++;
            return count >= kStableTicks;
        }

        bool Same(uint64 dev, uint64 ctx, uint64 sc) {
            return count > 0 && dev == this.dev && ctx == this.ctx && sc == this.sc;
        }
    }

    const uint kStableTicks = 30;

    // The private reads, behind a seam: tests count calls to prove an unknown build reads nothing.
    interface NativeEnv {
        string Exe();
        bool Loading();
        // Samples the device, immediate context and swapchain through the profile's offsets. Every hop must be
        // non-null and 8-byte aligned; any failure returns false with err "read" (or "viewport").
        bool Sample(BuildProfile@ p, uint64 &out dev, uint64 &out ctx, uint64 &out sc, string &out err);
        // R77/T17: the scene-depth ID3D11Texture2D through the profile's sceneDepth hops (the first is a
        // field of the live viewport nod, the rest fault-safe pointer hops). Only called when the profile
        // has hops; an empty chain reads nothing.
        bool SampleDepth(BuildProfile@ p, uint64 &out tex, string &out err);
    }

    class LiveNativeEnv : NativeEnv {
        string Exe() {
            auto app = GetApp();
            return app is null || app.SystemPlatform is null ? "" : app.SystemPlatform.ExeVersion;
        }

        bool Loading() { return IsLoadingLike(); }

        bool Hop(uint64 ptr, uint off, uint64 &out value) {
            value = 0;
            if (ptr == 0 || ptr % 8 != 0) return false;
            value = Dev::SafeReadUInt64(ptr + off);
            return value != 0 && value % 8 == 0;
        }

        bool Sample(BuildProfile@ p, uint64 &out dev, uint64 &out ctx, uint64 &out sc, string &out err) {
            dev = 0; ctx = 0; sc = 0; err = "";
            auto app = GetApp();
            // cast<> rather than a direct handle conversion: the game compiler rejects `CDx11Viewport@ = app.Viewport`.
            auto vp = app is null ? null : cast<CDx11Viewport>(app.Viewport);
            if (vp is null) { err = "viewport"; return false; }
            // The first read is a field of the live viewport nod at the profile's offset; every hop through a raw
            // pointer after it is fault-safe.
            uint64 rs = Dev::GetOffsetUint64(vp, p.viewportOff);
            if (rs == 0 || rs % 8 != 0 || !Hop(rs, p.deviceOff, dev) || !Hop(rs, p.ctxOff, ctx) || !Hop(rs, p.swapOff, sc)) {
                dev = 0; ctx = 0; sc = 0;
                err = "read";
                return false;
            }
            return true;
        }

        // The scene-depth texture (R77/T17): viewport nod + sceneDepth[0], then the pointer hops. The
        // world layer re-resolves the chain every frame in Render (spec 02 § World layer); this never
        // runs from the publish tick.
        bool SampleDepth(BuildProfile@ p, uint64 &out tex, string &out err) {
            tex = 0; err = "";
            if (p.sceneDepth.Length == 0) { err = "chain"; return false; }
            auto app = GetApp();
            auto vp = app is null ? null : cast<CDx11Viewport>(app.Viewport);
            if (vp is null) { err = "viewport"; return false; }
            uint64 cur = Dev::GetOffsetUint64(vp, p.sceneDepth[0]);
            for (uint i = 1; i < p.sceneDepth.Length; i++) {
                if (cur == 0 || cur % 8 != 0 || !Hop(cur, p.sceneDepth[i], cur)) { err = "read"; return false; }
            }
            if (cur == 0 || cur % 8 != 0) { err = "read"; return false; }
            tex = cur;
            return true;
        }
    }

    // D3_* results (spec 03 § Exports).
    const int kD3Ok = 0, kD3ErrArgs = 1, kD3ErrBind = 2, kD3ErrState = 3, kD3ErrDeviceLost = 4, kD3ErrPacket = 5,
        kD3ErrResource = 6, kD3ErrRegistry = 7;
    const uint kAbiMajor = 0x01, kAbiMinMinor = 0x01; // 1.1 since R77/T17 (D3_SetSceneDepth)
    const uint kScratchBytes = 4096; // D3Stats (132), D3BindingInfo (40), the token (8), D3_Images (64 × 32 = 2048)
    const uint kStatsBytes = 132;      // 1.1 with the trailing world-layer fields; older images write less and say so in `size`
    const uint kStatsBytesV10 = 92;
    const uint kD3DiagPresent = 3;     // D3_SetOptions key: the G0 nesting diagnostic (spec 03 § D3Stats)
    const uint kImageBytes = 32;

    // The D3Stats field names in wire order (M4: a namespace-level const; ReadStats used to rebuild
    // this array on every non-idle publish tick while bound).
    const array<string> kStatNames = {"size", "abiVersion", "state", "msaa", "overlayW", "overlayH", "backbufferFormat",
        "drawOpportunities", "framesDrawn", "missedOpportunities", "packetsAccepted", "packetsRejected",
        "lastPacketBytes", "solidVerts", "translucentVerts", "strokeSegs", "gpuMsLast", "cpuUsLast",
        "resizes", "deviceLost", "binds", "wrongThreadCalls", "pinned", "presentNested", "drawThreadId",
        "sceneDepthState", "sceneDepthW", "sceneDepthH", "sceneDepthFormat", "sceneDepthSamples",
        "worldRecordsDrawn", "worldSkipped", "sceneDepthChanges"};

    // The backbuffer view formats the composite supports (spec 02 § Colour and the composite), DXGI_FORMAT values.
    const array<uint> kCompositeFormats = {
        28,  // R8G8B8A8_UNORM
        29,  // R8G8B8A8_UNORM_SRGB
        87,  // B8G8R8A8_UNORM
        91,  // B8G8R8A8_UNORM_SRGB
        24,  // R10G10B10A2_UNORM
        10   // R16G16B16A16_FLOAT
    };

    // 0 means "not seen yet" (no frame drawn since the bind), which is not a bad format.
    bool CompositeFormatOk(uint fmt) {
        return fmt == 0 || kCompositeFormats.Find(fmt) >= 0;
    }

    // The DLL's file in bin/, named by bin/current.txt (spec 07 § Loading the DLL step 4).
    bool ValidDllName(const string &in name) {
        // ^draw3d_[0-9a-f]{4}_[0-9a-f]{8}\.dll$
        if (name.Length != 24 || !name.StartsWith("draw3d_") || !name.EndsWith(".dll") || name[11] != 0x5F) return false;
        for (uint i = 7; i < 20; i++) {
            if (i == 11) continue;
            uint8 c = name[i];
            if (!((c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x66))) return false;
        }
        return true;
    }

    // R98 (G6): the loader's file access, behind a seam. A zip install has no bin/ on disk, so the
    // content-addressed DLL is extracted once into the plugin's own storage folder and loaded from
    // there; the DEV suite drives the extraction through a fake. No Dev:: memory on this path (the
    // deferred-free hazard): IO and MemoryBuffer only.
    interface NativeDllIo {
        bool ZipInstall();
        // Reads a plugin-relative text file (the zip's or the folder's contents); false when unreadable.
        bool ReadPluginText(const string &in path, string &out text);
        // A plugin-relative binary file, or null when unreadable.
        MemoryBuffer@ ReadPluginBytes(const string &in path);
        // The absolute path for a storage-relative path (the plugin's own storage folder).
        string StoragePath(const string &in rel);
        bool StorageExists(const string &in abs);
        uint64 StorageFileSize(const string &in abs); // 0 when unreadable
        bool StorageWriteAll(const string &in abs, MemoryBuffer@ bytes);
        bool StorageMove(const string &in from, const string &in to);
    }

    class LiveNativeDllIo : NativeDllIo {
        bool ZipInstall() {
            auto self = Meta::ExecutingPlugin();
            return self !is null && self.Type == Meta::PluginType::Zip;
        }

        bool ReadPluginText(const string &in path, string &out text) {
            text = "";
            try {
                IO::FileSource fs(path);
                text = fs.ReadToEnd();
                return true;
            } catch {
                return false; // unreadable (missing or locked)
            }
        }

        MemoryBuffer@ ReadPluginBytes(const string &in path) {
            try {
                IO::FileSource fs(path);
                return fs.Read(fs.Size());
            } catch {
                return null; // unreadable (missing or locked)
            }
        }

        string StoragePath(const string &in rel) { return IO::FromStorageFolder(rel); }

        bool StorageExists(const string &in abs) { return IO::FileExists(abs); }

        uint64 StorageFileSize(const string &in abs) {
            try {
                IO::File f(abs, IO::FileMode::Read);
                uint64 size = f.Size();
                f.Close();
                return size;
            } catch {
                return 0; // unreadable
            }
        }

        bool StorageWriteAll(const string &in abs, MemoryBuffer@ bytes) {
            if (bytes is null) return false;
            try {
                int slash = abs.LastIndexOf("/");
                if (slash > 0) {
                    string parent = abs.SubStr(0, uint(slash));
                    if (!IO::FolderExists(parent)) IO::CreateFolder(parent, true);
                }
                bytes.Seek(0); // write from the start, whatever position the read left
                IO::File f(abs, IO::FileMode::Write);
                f.Write(bytes);
                f.Close();
                return true;
            } catch {
                return false; // unwritable
            }
        }

        bool StorageMove(const string &in from, const string &in to) {
            try {
                IO::Move(from, to);
                return true;
            } catch {
                return false; // unmovable (locked by a mapped image, say)
            }
        }
    }

    // The loader's file seam; swapped only by the DEV suite (null means the live one, created lazily).
    NativeDllIo@ g_dllIo;

    string PluginFolder() {
        auto self = Meta::ExecutingPlugin();
        if (self is null) return "";
        string path = self.SourcePath.Replace("\\", "/");
        if (path.Length > 0 && !path.EndsWith("/")) path += "/";
        return path;
    }

    // The artifact path, or "" with a reason (for callers that don't need the failure detail).
    string DllPath(string &out reason) {
        string detail;
        return DllPath(reason, detail);
    }

    // The artifact path, or "" with a reason and a specific detail (spec 07 § Loading the DLL step 4;
    // R98/G6 for the zip branch). Folder installs read bin/ in place, unchanged. A zip install has no
    // bin/ on disk, so the DLL named by the zip's bin/current.txt is extracted once into the plugin's
    // own storage folder (write .tmp, size check, move) and the storage path is returned. An existing
    // target is never overwritten: the name carries the content hash's first 8 hex, so "exists" means
    // "the same bytes" (a pinned earlier generation may have it mapped). Every failure is dll_missing
    // with a detail; the loader never throws.
    string DllPath(string &out reason, string &out detail) {
        reason = "dll_missing";
        detail = "";
        NativeDllIo@ io = g_dllIo;
        if (io is null) {
            @io = LiveNativeDllIo();
            @g_dllIo = io;
        }
        if (io.ZipInstall()) {
            try {
                string name;
                if (!io.ReadPluginText("bin/current.txt", name)) {
                    detail = "bin/current.txt unreadable in the zip";
                    return "";
                }
                name = name.Trim();
                if (!ValidDllName(name)) {
                    detail = "bad dll name '" + name + "' in bin/current.txt";
                    return "";
                }
                string target = io.StoragePath("bin/" + name);
                if (!io.StorageExists(target)) {
                    MemoryBuffer@ bytes = io.ReadPluginBytes("bin/" + name);
                    if (bytes is null) {
                        detail = "bin/" + name + " unreadable in the zip";
                        return "";
                    }
                    string tmp = target + ".tmp";
                    if (!io.StorageWriteAll(tmp, bytes)) {
                        detail = "cannot write " + tmp;
                        return "";
                    }
                    if (io.StorageFileSize(tmp) != bytes.GetSize()) {
                        detail = "size mismatch extracting " + name;
                        return "";
                    }
                    if (!io.StorageMove(tmp, target)) {
                        detail = "cannot move " + tmp;
                        return "";
                    }
                }
                reason = "";
                return target;
            } catch {
                detail = "zip extract failed: " + getExceptionInfo();
                return "";
            }
        }
        // Folder install (unchanged): read bin/current.txt in the plugin folder.
        string folder = PluginFolder();
        if (folder.Length == 0) { detail = "no plugin folder"; return ""; }
        string listing = folder + "bin/current.txt";
        if (!IO::FileExists(listing)) { detail = "no " + listing; return ""; }
        string name;
        try {
            IO::File f(listing, IO::FileMode::Read);
            name = f.ReadToEnd().Trim();
            f.Close();
        } catch {
            return ""; // unreadable listing: dll_missing
        }
        if (!ValidDllName(name)) { detail = "bad dll name '" + name + "'"; return ""; }
        if (!IO::FileExists(folder + "bin/" + name)) { detail = "no bin/" + name; return ""; }
        reason = "";
        return folder + "bin/" + name;
    }

    // The imported DLL: every oracle export resolved, ABI checked.
    class Draw3DLib {
        Import::Library@ lib;
        Import::Function@ abiVersion, releaseAll, bind, bindingInfo, detach, submitFrame, drawNow, setOptions, stats,
            images, lastError;
        Import::Function@ copyBytes;    // additive (T14b, R76); a DLL without it keeps the uncached encoder
        Import::Function@ setSceneDepth; // 1.1 (R77/T17); a DLL without it cannot draw world marks
#if DEV
        Import::Function@ debugTexture; // T18 (spec 09): DEV DLLs only; a release DLL simply lacks it
#endif
        string path;
        uint abi;

        // "" when loaded, else dll_missing or abi_mismatch.
        string Load(const string &in dllPath) {
            path = dllPath;
            @lib = Import::GetLibrary(dllPath);
            if (lib is null) return "dll_missing";
            @abiVersion = lib.GetFunction("D3_AbiVersion");
            @releaseAll = lib.GetFunction("D3_ReleaseAll");
            @bind = lib.GetFunction("D3_Bind");
            @bindingInfo = lib.GetFunction("D3_BindingInfo");
            @detach = lib.GetFunction("D3_Detach");
            @submitFrame = lib.GetFunction("D3_SubmitFrame");
            @drawNow = lib.GetFunction("D3_DrawNow");
            @setOptions = lib.GetFunction("D3_SetOptions");
            @stats = lib.GetFunction("D3_Stats");
            @images = lib.GetFunction("D3_Images");
            @lastError = lib.GetFunction("D3_LastError");
            @copyBytes = lib.GetFunction("D3_CopyBytes");
            @setSceneDepth = lib.GetFunction("D3_SetSceneDepth");
#if DEV
            @debugTexture = lib.GetFunction("D3_DebugTexture");
#endif
            if (abiVersion is null || releaseAll is null || bind is null || bindingInfo is null || detach is null
                || submitFrame is null || drawNow is null || setOptions is null || stats is null || images is null
                || lastError is null) return "abi_mismatch";
            abi = abiVersion.CallUInt32();
            if (((abi >> 16) & 0xFF) != kAbiMajor || ((abi >> 8) & 0xFF) < kAbiMinMinor) return "abi_mismatch";
            if (setSceneDepth is null) return "abi_mismatch"; // 1.1 without the world-layer export
            return "";
        }

        string LastError() {
            uint64 p = lastError.CallPointer();
            return p == 0 ? "" : Dev::ReadCString(p);
        }
    }

    class NativeRenderer {
        NativeEnv@ env;
        Draw3DLib@ lib;
        string libReason = "not_loaded"; // "" once loaded
        bool libTried = false;
        BuildProfile@ profile;
        bool profileUnverified = false;
        string exe;

        string reason = "not_started";
        bool bound = false;
        uint64 token = 0;
        uint64 boundDev, boundCtx, boundSc;
        uint64 seq = 0;
        bool lastSubmitEmpty = true;  // nothing (or an empty packet) was the last thing submitted
        bool bindDue = false;         // the window completed; Render() binds
        string bindFailure;           // the last bind's detail, kept until the pointers change or a rebind
        uint64 failedDev, failedCtx, failedSc; // the tuple that failed; a bind is retried only once it changes
        StabilityWindow window;
        uint64 scratch = 0;
        PacketWriter writer;
        uint budgetSkipped = 0;
        uint submitErrors = 0;
        string lastSubmitError;
        Json::Value@ statsJson = Json::Object();
        Json::Value@ imagesJson = Json::Array();
        bool requestRunning = false;
        // R77/T17: the scene-depth pointer last handed to D3_SetSceneDepth, and why the world layer
        // cannot draw now ("" when it can). Set only from Render(); never from the publish tick.
        uint64 lastDepthPtr = 0;
        string depthDetail = "";  // the last depth-side failure detail (spec 02 Reasons), "" when fine

        NativeRenderer() {
            @env = LiveNativeEnv();
        }

        NativeRenderer(NativeEnv@ env) {
            @this.env = env;
        }

        void Fail(const string &in failure, uint64 d, uint64 c, uint64 s) {
            bindFailure = failure;
            failedDev = d; failedCtx = c; failedSc = s;
            reason = failure;
        }

        // Status warning for a reason that will not clear by itself (spec 02 § Composite formats, § Device loss).
        string ReasonHint() {
            if (reason.StartsWith("bad_format:"))
                return "Native renderer: " + reason + " stays vector on this swapchain. A ResizeBuffers to a supported"
                    + " format keeps the same swapchain pointer, so it is retried only when the pointers change or on"
                    + " Status {rebind:true}.";
            return "";
        }

        // Allocated from the owning plugin context; freed only by Release() (never from a destructor).
        bool Scratch() {
            if (scratch == 0) scratch = g_devMem.Allocate(kScratchBytes);
            return scratch != 0;
        }

        // OnDisabled / OnDestroyed: detach, then free this plugin's Dev blocks. Idempotent. A running rebind
        // request ends "detached" (RendererState only finishes queued ones, and g_renderer survives a disable).
        void Release(RendererState@ rs = null, double nowMs = 0) {
            Detach("");
            if (rs !is null) FinishRequest(rs, "detached", nowMs);
            requestRunning = false;
            writer.Release();
            if (scratch != 0) g_devMem.Free(scratch);
            scratch = 0;
        }

        bool EnsureLib() {
            if (libTried) return libReason.Length == 0;
            libTried = true;
            string why;
            string detail;
            string path = DllPath(why, detail);
            if (path.Length == 0) {
                libReason = why;
                // R98 (G6): a specific log line for a specific load failure (which read or write failed).
                warn("Draw3D: native renderer unavailable: " + why + (detail.Length > 0 ? " (" + detail + ")" : ""));
                return false;
            }
            @lib = Draw3DLib();
            libReason = lib.Load(path);
            if (libReason.Length > 0) warn("Draw3D: native renderer unavailable: " + libReason + " (" + path + ")");
            else print("Draw3D: loaded " + path + " (ABI " + Text::Format("0x%08x", lib.abi) + ")");
            if (libReason.Length == 0) @writer.cache.copyBytes = lib.copyBytes;
            return libReason.Length == 0;
        }

        // Spec 07 § Loading the DLL: release whatever a previous script generation left bound. No profile and no
        // game memory read, so it runs on every build.
        void StartupReleaseAll() {
            if (!Meta::IsDeveloperMode()) return; // signature mode: nothing native can have been bound
            if (!EnsureLib() || lib.releaseAll is null) return;
            int rc = lib.releaseAll.CallInt32();
            if (rc != kD3Ok) warn("Draw3D: D3_ReleaseAll at start returned " + rc + " (" + lib.LastError() + ")");
            else print("Draw3D: released any leftover Draw3D binding");
        }

        void Detach(const string &in why) {
            bindDue = false;
            window.Reset();
            lastDepthPtr = 0; // a new binding holds no scene-depth view
            if (bound && lib !is null) {
                int rc = lib.detach.CallInt32(token);
                if (rc != kD3Ok) warn("Draw3D: D3_Detach returned " + rc + " (" + lib.LastError() + ")");
            }
            bound = false;
            lastSubmitEmpty = true;
            if (why.Length > 0) reason = why;
        }

        // The gates before any private read (spec 07 § Loading the DLL, steps 1–5). "" when native may proceed.
        string Gate(RendererChoice setting, bool developer, bool dev, bool trustUnverified) {
            if (setting == RendererChoice::Vector) return "disabled_by_setting";
            if (!developer) return "signature_mode";
            exe = env.Exe();
            @profile = FindProfile(exe, trustUnverified, profileUnverified);
            if (profile is null) return "unsupported_build:" + exe;
            string gate = FirstFailedGate(dev);
            if (gate.Length > 0) return "gate_failed:" + gate;
            if (!EnsureLib()) return libReason;
            return "";
        }

        // One publish tick: gates, the queued request, the bound checks, sampling and the packet. The device is
        // sampled only while the snapshot has content (visible objects or fading ghosts), while a packet must
        // still clear the screen, while bound, or while a rebind request runs.
        void Tick(RendererChoice setting, bool developer, bool dev, bool trustUnverified, FrameSnapshot@ snap,
                  RendererState@ rs, double nowMs) {
            string gate = Gate(setting, developer, dev, trustUnverified);
            if (gate.Length > 0) {
                if (bound) Detach(gate);
                reason = gate;
                window.Reset();
                FinishRequest(rs, gate, nowMs); // a running one; RendererState fails a queued one with this reason
                return;
            }

            // A queued rebind: detach and bind again after the stability window (spec 05 § Status). Taken here
            // whenever the native path is eligible, so RendererState only finishes requests native cannot take.
            if (rs.request !is null && string(rs.request["state"]) == "queued") {
                rs.request["state"] = "running";
                requestRunning = true;
                Detach("binding");
                bindFailure = "";
            }

            if (bound) {
                ReadStats();
                uint state = statsJson.HasKey("state") ? uint(double(statsJson["state"])) : 1;
                if (state != 1) {
                    // The image released everything (device loss). Bind again only once the pointers change and
                    // settle, or on a rebind request (spec 02 § Device loss).
                    LostDevice();
                    FinishRequest(rs, "device_lost", nowMs);
                    return;
                }
                uint fmt = statsJson.HasKey("backbufferFormat") ? uint(double(statsJson["backbufferFormat"])) : 0;
                if (!CompositeFormatOk(fmt)) {
                    uint64 d = boundDev, c = boundCtx, sc = boundSc;
                    Detach("");
                    Fail("bad_format:" + fmt, d, c, sc);
                    FinishRequest(rs, reason, nowMs);
                    return;
                }
            }

            bool sample = snap !is null && (!snap.empty || bound || requestRunning || !lastSubmitEmpty);
            if (bound) {
                uint64 d, c, s;
                string err;
                if (sample && (!env.Sample(profile, d, c, s, err) || d != boundDev || c != boundCtx || s != boundSc)) {
                    // Swapchain or device replaced (or unreadable): detach, then bind again after the window.
                    Detach("binding");
                } else {
                    reason = "";
                    Publish(snap);
                    return;
                }
            }

            // Not bound: the stability window, only while there is something to draw or a request runs.
            if (!sample) {
                if (bindFailure.Length == 0) reason = "binding";
                return;
            }
            uint64 d, c, s;
            string err;
            bool loading = env.Loading();
            bool ok = !loading && env.Sample(profile, d, c, s, err);
            if (!loading && !ok) {
                window.Reset();
                Fail("bind_failed:" + err, 0, 0, 0);
                FinishRequest(rs, reason, nowMs);
                return;
            }
            // A failed bind is not retried on the same pointers, only after they change (or on a rebind request,
            // which cleared the failure above).
            if (bindFailure.Length > 0) {
                if (loading || (d == failedDev && c == failedCtx && s == failedSc)) {
                    reason = bindFailure;
                    return;
                }
                bindFailure = "";
            }
            bindDue = window.Feed(loading, d, c, s);
            reason = "binding";
        }

        // From Render(): the last sample and D3_Bind in the same call, no yield between (spec 02 § Binding step 0).
        void BindIfDue(RendererState@ rs, double nowMs) {
            if (!bindDue || bound || lib is null || profile is null) return;
            bindDue = false;
            uint64 d, c, s;
            string err;
            if (env.Loading() || !env.Sample(profile, d, c, s, err) || !window.Same(d, c, s)) {
                window.Reset(); // moved since the window: start again
                return;
            }
            if (!Scratch()) { Fail("bind_failed:alloc", d, c, s); FinishRequest(rs, reason, nowMs); return; }
            Dev::Write(scratch, uint64(0));
            // Gate G0: DEV builds ask the DLL to record, once per binding, whether D3_DrawNow runs nested inside
            // the swapchain's Present (D3Stats.presentNested). An older image rejects the key; that is harmless.
            if (IsDevBuild()) lib.setOptions.CallInt32(kD3DiagPresent, 1.0f);
            int rc = lib.bind.CallInt32(d, c, s, uint(0), scratch);
            if (rc != kD3Ok) {
                string detail = lib.LastError();
                Fail("bind_failed:" + (detail.Length > 0 ? detail : "rc " + rc), d, c, s);
                window.Reset();
                warn("Draw3D: D3_Bind failed: " + rc + " " + detail);
                FinishRequest(rs, reason, nowMs);
                return;
            }
            token = Dev::ReadUInt64(scratch);
            bound = true;
            boundDev = d; boundCtx = c; boundSc = s;
            seq = 0;
            lastSubmitEmpty = true;
            bindFailure = "";
            reason = "";
            print("Draw3D: native renderer bound (build " + exe + (profileUnverified ? ", UNVERIFIED profile" : "") + ")");
            FinishRequest(rs, "", nowMs);
        }

        // The image already released everything; no D3_Detach. The lost tuple is not bound again.
        void LostDevice() {
            uint64 d = boundDev, c = boundCtx, sc = boundSc;
            bound = false;
            Detach("");
            Fail("device_lost", d, c, sc);
        }

        void FinishRequest(RendererState@ rs, const string &in failure, double nowMs) {
            if (!requestRunning) return;
            requestRunning = false;
            if (rs.request !is null && string(rs.request["state"]) == "running") rs.Finish(failure, nowMs);
        }

        // Spec 02 § Frame freshness: one packet per tick with the next seq; when visible content becomes empty,
        // exactly one empty packet, then nothing.
        void Publish(FrameSnapshot@ snap) {
            uint bytes = 0;
            bool empty = snap is null || snap.empty || snap.cam is null || !snap.cam.ok;
            if (empty) {
                budgetSkipped = 0; // nothing visible, nothing skipped (Status.frame must not keep the last count)
                if (lastSubmitEmpty) return;
                bytes = writer.EncodeEmpty(seq + 1);
            } else {
                bytes = writer.Write(snap, seq + 1, budgetSkipped);
            }
            if (bytes == 0) return;
            seq++;
            int rc = lib.submitFrame.CallInt32(writer.buf, bytes, token);
            if (rc == kD3Ok) {
                lastSubmitEmpty = empty;
                return;
            }
            submitErrors++;
            string detail = lib.LastError();
            if (detail != lastSubmitError) warn("Draw3D: D3_SubmitFrame " + rc + ": " + detail);
            lastSubmitError = detail;
            if (rc == kD3ErrState || rc == kD3ErrArgs) Detach("binding"); // the binding went away under us
        }

        // From Render() in native mode.
        void DrawNow() {
            if (!bound) return;
            // R90 idle trim: while the DLL's current packet is the empty one (nothing to composite and
            // nothing new published), the per-frame depth re-resolve and D3_SetSceneDepth are idle-path
            // cost — the DLL draws no world records from an empty packet, so the never-x-ray rule and
            // the world reasons are unaffected (they refresh before the next non-empty draw). The
            // D3_DrawNow call itself still runs: the frame hook draws into the game's Present.
            if (!lastSubmitEmpty) UpdateSceneDepth(); // re-resolve the chain and hand it to the DLL, no yield
#if DEV
            // The DEV debug picker runs first: when a show is pending it must relinquish the shared
            // hold slot before DebugTextures acquires it (the reverse order would let the picker's
            // release land on the show's fresh hold). While the overlay captures the mouse (a
            // window hover) the game pixel under the cursor is meaningless to pick, so skip the
            // frame; WantCaptureMouse itself is not faked in tests, so the gate lives here.
            // GetMousePos is already game-window pixels here, NOT UI-scaled units: measured on l6
            // 2026-11-23 at UI scale 0.925, it read the X pointer's window-relative position exactly
            // (956,510); multiplying by GetScale put the marker at 0.925x the cursor, drifting to 0,0.
            if (g_picker.enabled && !UI::WantCaptureMouse())
                DebugPickerBeforeDraw(UI::GetMousePos(), ReadCamera());
            // T18 (spec 09): hold (on a pointer change), preview and the sample request, after
            // D3_SetSceneDepth and immediately before D3_DrawNow - every hop read and consumed in
            // this callback, nothing sampled in the publish tick.
            DebugTexturesBeforeDraw();
#endif
            int rc = lib.drawNow.CallInt32(token);
            if (rc == kD3Ok) return;
            if (rc == kD3ErrDeviceLost) {
                LostDevice();
                warn("Draw3D: device lost; vector until the pointers change and settle, or Status {rebind:true}");
                return;
            }
            if (rc == kD3ErrState || rc == kD3ErrArgs) Detach("binding"); // one teardown path, as in Publish
            // Other failures are per-frame (recorded in D3_LastError and Stats); the binding stays.
        }

        // The cached D3Stats scene-depth fields (the world layer's Status depth block).
        uint SceneDepthState() { return statsJson.HasKey("sceneDepthState") ? uint(double(statsJson["sceneDepthState"])) : 0; }
        uint SceneDepthW() { return statsJson.HasKey("sceneDepthW") ? uint(double(statsJson["sceneDepthW"])) : 0; }
        uint SceneDepthH() { return statsJson.HasKey("sceneDepthH") ? uint(double(statsJson["sceneDepthH"])) : 0; }
        uint SceneDepthFormat() { return statsJson.HasKey("sceneDepthFormat") ? uint(double(statsJson["sceneDepthFormat"])) : 0; }
        uint SceneDepthSamples() { return statsJson.HasKey("sceneDepthSamples") ? uint(double(statsJson["sceneDepthSamples"])) : 0; }
        uint WorldSkipped() { return statsJson.HasKey("worldSkipped") ? uint(double(statsJson["worldSkipped"])) : 0; }

        // Reads the profile's sceneDepth chain (spec 02 § World layer: re-resolved every frame, from
        // Render only). An empty chain reads nothing and makes the world layer unsupported_build.
        uint64 ReadSceneDepth() {
            depthDetail = "";
            if (profile is null || profile.sceneDepth.Length == 0) {
                depthDetail = "unsupported_build";
                return 0;
            }
            uint64 tex;
            string err;
            if (env.SampleDepth(profile, tex, err)) return tex;
            depthDetail = "not_found";
            return 0;
        }

        // The depth-side detail for Status.layers.world.reason (spec 02 Reasons): the DLL's last
        // SetSceneDepth error text, or the out-of-band depth size. "" when the depth is fine.
        string DepthDetail() {
            if (SceneDepthState() == 3) return SceneDepthW() + "x" + SceneDepthH();  // OUT_OF_BAND: <w>x<h>
            return depthDetail;
        }

        // From DrawNow: re-resolve the depth and hand it to the DLL (or 0 to clear). The DLL keeps the
        // view on an equal pointer, so only a change calls COM. Render() never yields between this and
        // D3_DrawNow, so the view is this frame's (Gate G8/P3). I1: a failed world gate also hands 0,
        // exactly as the setting check always has — the DLL then discards world records and counts
        // worldSkipped, so a gate failure can never leave a scene half drawn (spec 02 § When the scene
        // depth is unavailable): Status reports the skip and the native side enforces it with it.
        void UpdateSceneDepth() {
            uint64 ptr = 0;
            if (WorldLayer != WorldChoice::Off && !WorldDepthBlockedByGate()) {
                ptr = ReadSceneDepth();
            }
            if (ptr != lastDepthPtr) SubmitSceneDepth(ptr);
        }

        // The gate part of the world reason (I1); the setting part is the WorldLayer check above. The
        // depth-side reasons (not_found / bad_texture / out_of_band) are deliberately NOT this: the DLL
        // reports and enforces those itself once handed a real pointer.
        bool WorldDepthBlockedByGate() {
            string reason = WorldReasonText();
            return reason.StartsWith("gate_failed:");
        }

        // The D3_SetSceneDepth call and its bookkeeping, split out so the DEV suite can observe the
        // pointer handed to the DLL through a recording subclass of NativeRenderer (I1's test).
        // R90/M3: the pointer is remembered either way, so a persistently-rejected texture is retried
        // only when the pointer changes (no per-frame COM call and no warn spam). The DLL cleared its
        // cache on the failure, so the scene stays skipped (never x-ray).
        void SubmitSceneDepth(uint64 ptr) {
            int rc = SetSceneDepthCall(ptr);
            lastDepthPtr = ptr;
            if (rc == kD3Ok) {
                depthDetail = "";
                return;
            }
            if (lib !is null) depthDetail = lib.LastError();
            warn("Draw3D: D3_SetSceneDepth returned " + rc + " (" + depthDetail + ")");
        }

        // The export call, behind a seam: not loaded means nothing to clear (kD3ErrState; unreachable
        // while bound, which is the only caller state).
        int SetSceneDepthCall(uint64 ptr) {
            if (lib is null || lib.setSceneDepth is null) return kD3ErrState;
            return lib.setSceneDepth.CallInt32(ptr, token);
        }

        void ReadStats() {
            if (lib is null || !Scratch()) return;
            int n = lib.stats.CallInt32(scratch, kStatsBytes);
            if (n < int(kStatsBytesV10)) return;
            uint fields = Math::Min(kStatNames.Length, uint(n) / 4);
            auto o = Json::Object();
            for (uint i = 0; i < fields; i++) {
                if (i == 16 || i == 17) o[kStatNames[i]] = Dev::ReadFloat(scratch + 4 * i);
                else o[kStatNames[i]] = double(Dev::ReadUInt32(scratch + 4 * i));
            }
            @statsJson = o;
        }

        void ReadImages() {
            if (lib is null || !Scratch()) return;
            int n = lib.images.CallInt32(scratch + 1024, kScratchBytes - 1024);
            auto a = Json::Array();
            for (int at = 0; at + int(kImageBytes) <= n; at += int(kImageBytes)) {
                uint64 p = scratch + 1024 + uint64(at);
                auto e = Json::Object();
                e["moduleBase"] = Text::FormatPointer(Dev::ReadUInt64(p));
                e["abiVersion"] = double(Dev::ReadUInt32(p + 8));
                uint state = Dev::ReadUInt32(p + 12);
                e["state"] = state == 1 ? "bound" : state == 2 ? "idle" : "fresh";
                e["bindCount"] = double(Dev::ReadUInt32(p + 16));
                a.Add(e);
            }
            @imagesJson = a;
        }

        // Once per second for Status (spec 05 § Status: a cached snapshot).
        void RefreshStatus() {
            if (lib is null || libReason.Length > 0) return;
            ReadStats();
            ReadImages();
        }
    }

    NativeRenderer g_native;

    bool IsDevBuild() {
#if DEV
        return true;
#else
        return false;
#endif
    }

    namespace Native {
        bool g_releasedAtStart = false;

        // Main and OnEnabled, before anything else native.
        void StartupReleaseAll() {
            if (g_releasedAtStart) return;
            g_releasedAtStart = true;
            try {
                g_native.StartupReleaseAll();
            } catch {
                warn("Draw3D: start-up release failed: " + getExceptionInfo()); // continues in vector if it must
            }
        }

        // The publish coroutine, after the snapshot is built.
        void PublishTick(FrameSnapshot@ snap) {
            g_native.Tick(Renderer, Meta::IsDeveloperMode(), IsDevBuild(), TrustUnverifiedBuildOffsets, snap,
                g_renderer, double(Time::Now));
#if DEV
            DebugTexturesTick(double(Time::Now));  // T18 (spec 09): list/hide/show resolution and polls
            DebugPickerTick(double(Time::Now));    // the DEV debug picker: poll, auto-off, scene writes
#endif
        }

        // Render(), before callouts: bind when the window completed, then draw in native mode.
        void RenderTick() {
            g_native.BindIfDue(g_renderer, double(Time::Now));
            if (RenderMode() == "native") g_native.DrawNow();
        }

        // OnDisabled / OnDestroyed: D3_Detach and free this plugin's blocks, from the owning context.
        void Detach() {
#if DEV
            g_picker.Stop();  // release the shared hold slot and the block before native teardown
            DebugTexturesStop();  // T18 (spec 09): hide before D3_Detach, then free the block (LIFO)
#endif
            g_native.Release(g_renderer, double(Time::Now));
            g_native.reason = "not_started";
        }
    }
}
