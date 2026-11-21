#if DEV
namespace Tests {
    // T18 (spec 09): the DebugTextures tool without a game or a DLL. The fakes below stand in for the
    // D3_DebugTexture export (writing real bytes into the tool's real DevMem block, which tests may
    // allocate: the test runner is this plugin's own context) and the viewport reads. The fixture swaps
    // the tool's seams and the globals it reads (g_native.profile/statsJson/token, g_renderer.mode,
    // g_epoch.epoch, g_devMem's backend) and restores them on destruction.
    class FakeDebugDll : Draw3D::DebugDll {
        bool available = true;
        array<string> ops;        // "1:<tex>", "2:<tex>", "2:hide", "3", "4", "5", per call in order
        uint64 holdTex = 0;
        // The scripted descs: what op 1/2 write for texture pointers (the key "" is the default).
        uint descW = 1920, descH = 1058, descFormat = 19, descSamples = 1, descSrvResult = 0;
        uint samplesReady = 0, samplesCount = 0, samplesFrame = 0;
        float sampleValue = 0.f;
        uint64 sampleRawLo = 0x3c23d70a, sampleRawHi = 0x5a;
        uint previewCalls = 0, requestCalls = 0;
        float lastMaxRangeM = -1.f;           // R100: the preview struct's maxRangeM, per op 3
        array<uint> submittedX, submittedY;   // the coordinates op 4 received, per point in order

        bool Available() { return available; }
        string LastError() { return "fake"; }

        void WriteDesc() {
            uint64 p = Draw3D::g_debugTex.block + Draw3D::kDbOffDesc;
            Dev::Write(p, uint(Draw3D::kDbDescBytes));
            Dev::Write(p + 4, descW);
            Dev::Write(p + 8, descH);
            Dev::Write(p + 12, 1);   // mips
            Dev::Write(p + 16, 1);   // array
            Dev::Write(p + 20, descFormat);
            Dev::Write(p + 24, descSamples);
            Dev::Write(p + 48, descFormat == 19 ? uint(21) : descFormat);  // srvFormat
            Dev::Write(p + 52, descSrvResult);
        }

        int Op(uint op, uint64 arg, uint64 io, uint bytes) {
            if (op == 1) {
                ops.InsertLast("1:" + arg);
                WriteDesc();
            } else if (op == 2) {
                if (arg == 0) {
                    ops.InsertLast("2:hide");
                } else {
                    ops.InsertLast("2:" + arg);
                    holdTex = arg;
                    WriteDesc();
                }
            } else if (op == 3) {
                ops.InsertLast("3");
                previewCalls++;
                // R100: the preview struct's maxRangeM (offset 52) - the default-resolution test
                // asserts the DLL always receives a real value.
                lastMaxRangeM = Dev::ReadFloat(io + 52);
            } else if (op == 4) {
                ops.InsertLast("4");
                requestCalls++;
                // Record what the tool submitted: the uv -> texel mapping is the AS side's job.
                uint count = Dev::ReadUInt32(io);
                for (uint i = 0; i < count && i < 8; i++) {
                    submittedX.InsertLast(Dev::ReadUInt32(io + 8 + 8 * i));
                    submittedY.InsertLast(Dev::ReadUInt32(io + 12 + 8 * i));
                }
            } else if (op == 5) {
                ops.InsertLast("5");
                uint64 p = Draw3D::g_debugTex.block + Draw3D::kDbOffDesc;
                Dev::Write(p, uint(Draw3D::kDbSamplesBytes));
                Dev::Write(p + 4, samplesReady);
                Dev::Write(p + 8, samplesCount);
                Dev::Write(p + 12, samplesFrame);
                for (uint i = 0; i < samplesCount && i < 8; i++) {
                    Dev::Write(p + 16 + 20 * i, 10 + i);          // x
                    Dev::Write(p + 20 + 20 * i, 20 + i);          // y
                    Dev::Write(p + 24 + 20 * i, sampleRawLo);
                    Dev::Write(p + 28 + 20 * i, sampleRawHi);
                    Dev::Write(p + 32 + 20 * i, sampleValue);
                }
            } else {
                ops.InsertLast("?" + op);
            }
            return Draw3D::kD3Ok;
        }
    }

    class FakeDebugEnv : Draw3D::DebugEnv {
        array<uint64> viewport;    // the value at byte offset 8*i
        uint64 seed = 0x141ba4718;
        uint64 bitmap = 0x500000, renderInfo = 0x600000, texture = 0x700000;
        // M6: the DepthBuffer alias's own chain at the profile's depthBufferOff (0x16C0).
        uint64 bitmap2 = 0x510000, renderInfo2 = 0x610000, texture2 = 0x710000;
        uint64 hyperzNod = 0, hyperzFirst = 0;  // the cross-check nod (hyperzFirst: its first qword)
        uint viewportReads = 0;

        void Put(uint off, uint64 v) {
            uint i = off / 8;
            while (viewport.Length <= i) viewport.InsertLast(0);
            viewport[i] = v;
        }

        uint64 ViewportAddr() { return 0x1f2a4c0; }
        uint64 ViewportRead(uint off) {
            viewportReads++;
            uint i = off / 8;
            return i < viewport.Length ? viewport[i] : 0;
        }
        uint64 SafeRead(uint64 ptr, uint off) {
            if (ptr == bitmap) {
                if (off == 0) return seed;
                if (off == Draw3D::kDebugHopRenderInfo) return renderInfo;
                return 0;
            }
            if (ptr == bitmap2) {
                if (off == 0) return seed;  // both bitmaps carry the same vtable
                if (off == Draw3D::kDebugHopRenderInfo) return renderInfo2;
                return 0;
            }
            if (ptr == renderInfo && off == Draw3D::kDebugHopTexture) return texture;
            if (ptr == renderInfo2 && off == Draw3D::kDebugHopTexture) return texture2;
            if (ptr == hyperzNod && off == 0) return hyperzFirst;
            return 0;
        }
        uint64 VtableSeed() { return seed; }
        uint64 HyperZNod() { return hyperzNod; }
        string NodId(uint64 nod) {
            if (nod == bitmap) return "HyperZ";
            if (nod == bitmap2) return "DepthBuffer";
            return "";
        }
    }

    // Counts the block allocations while delegating to the real allocator: the fake DLL writes its
    // scripted descs through Dev::Write into the tool's block, so the block must be real memory
    // (allocated here in this plugin's own context, exactly as the publish coroutine would).
    class CountingDevMem : Draw3D::DevMemBackend {
        Draw3D::DevMemBackend@ inner = Draw3D::LiveDevMem();
        uint allocs = 0, frees = 0;

        uint64 Allocate(uint size) {
            allocs++;
            return inner.Allocate(size);
        }
        void Free(uint64 ptr) {
            frees++;
            inner.Free(ptr);
        }
    }

    class DebugTexFixture {
        FakeDebugDll dll;
        FakeDebugEnv env;
        CountingDevMem mem;
        Draw3D::DebugDll@ savedDll;
        Draw3D::DebugEnv@ savedEnv;
        Draw3D::DevMemBackend@ savedMem;
        Draw3D::BuildProfile@ savedProfile;
        Draw3D::FrameSnapshot@ savedSnap;
        uint64 savedToken;
        string savedMode;
        uint savedEpoch;
        Json::Value@ savedStats;

        DebugTexFixture() {
            // Save FRESH live seams, not whatever is installed: if a previous fixture ever leaked
            // (its restore skipped), saving the current handles would propagate the fakes into
            // every later test and - worse - into the running game after the suite.
            @savedDll = Draw3D::LiveDebugDll();
            @savedEnv = Draw3D::LiveDebugEnv();
            @savedMem = Draw3D::g_devMem.backend;
            @savedProfile = Draw3D::g_native.profile;
            savedToken = Draw3D::g_native.token;
            savedMode = Draw3D::g_renderer.mode;
            savedEpoch = Draw3D::g_epoch.epoch;
            @savedStats = Draw3D::g_native.statsJson;
            @savedSnap = Draw3D::g_snap;
            Draw3D::g_debugTex.Stop();  // clears any state and frees any real block
            // The result ring and the id counter persist across tests (one global tool); a fresh
            // fixture must not read a previous test's entries back.
            Draw3D::g_debugTex.results.Resize(0);
            Draw3D::g_debugTex.nextId = 1;
            @Draw3D::g_debugTex.dll = dll;
            @Draw3D::g_debugTex.env = env;
            @Draw3D::g_devMem.backend = mem;
            @Draw3D::g_native.profile = Draw3D::g_buildProfiles[0];
            Draw3D::g_native.token = 7;
            Draw3D::g_renderer.mode = "native";
            auto stats = Json::Object();
            stats["overlayW"] = 1920.0;
            stats["overlayH"] = 1058.0;
            stats["deviceLost"] = 0.0;
            @Draw3D::g_native.statsJson = stats;
            // The HyperZ chain lives at the profile's first scene-depth hop.
            env.Put(Draw3D::g_buildProfiles[0].sceneDepth[0], env.bitmap);
            // A snapshot with the T17 probe's planes (0.05 / 50000): sample's linearM needs a camera,
            // and the live snapshot may be absent or stale at suite time.
            auto cam = Draw3D::CamSnap();
            cam.ok = true;
            cam.nearZ = 0.05f;
            cam.farZ = 50000.f;
            @Draw3D::g_snap = Draw3D::BuildSnapshotWith(cam, 1000);
        }

        // Explicit, not the destructor: Openplanet defers local-object destruction past the
        // function's return (observed live: the next test ran before the last fixture's destructor
        // fired), so RAII restores leave the fakes installed between tests and after the suite.
        void Restore() {
            Draw3D::g_debugTex.Stop();
            @Draw3D::g_debugTex.dll = savedDll;
            @Draw3D::g_debugTex.env = savedEnv;
            @Draw3D::g_devMem.backend = savedMem;
            @Draw3D::g_native.profile = savedProfile;
            @Draw3D::g_snap = savedSnap;
            Draw3D::g_native.token = savedToken;
            Draw3D::g_renderer.mode = savedMode;
            Draw3D::g_epoch.epoch = savedEpoch;
            @Draw3D::g_native.statsJson = savedStats;
        }

        // Queue an action through the tool's own dispatch (the validation path included). Call returns
        // the tool envelope (error codes live at its top level); Out unwraps a success's output.
        Json::Value@ Call(const string &in action) {
            auto input = Json::Object();
            input["action"] = action;
            return Draw3D::DebugTexturesTool(input);
        }
        Json::Value@ Call(const string &in action, const string &in key, Json::Value@ value) {
            auto input = Json::Object();
            input["action"] = action;
            input[key] = value;
            return Draw3D::DebugTexturesTool(input);
        }
        Json::Value@ Out(const string &in action) {
            auto r = Call(action);
            if (!bool(r["success"])) throw("action '" + action + "' failed: " + string(r["code"]));
            return r["output"];
        }
        // A show carrying one intentionally-bad field (a valid offset keeps the missing-field
        // checks out of the way, so the field's own validation is what answers).
        Json::Value@ BadShow(const string &in key, Json::Value@ value) {
            auto input = Json::Object();
            input["action"] = "show";
            input["offset"] = "0x1640";
            input[key] = value;
            return Draw3D::DebugTexturesTool(input);
        }
        // A show for the HyperZ alias (the fixture wired its bitmap there).
        Json::Value@ ShowHyperZ() {
            auto input = Json::Object();
            input["action"] = "show";
            input["name"] = "HyperZ";
            return Draw3D::DebugTexturesTool(input);
        }
        // Runs a show to completion: tick (resolve), render (walk + hold + preview), tick (done).
        Json::Value@ ShowDone() {
            ShowHyperZ();
            Draw3D::g_debugTex.Tick(1000.0);
            Draw3D::g_debugTex.BeforeDraw();
            Draw3D::g_debugTex.Tick(1010.0);
            if (Draw3D::g_debugTex.results.Length == 0) throw("show did not finish");
            return Draw3D::g_debugTex.results[Draw3D::g_debugTex.results.Length - 1];
        }
    };

    [Test]
    void DebugTex_ValidateActions(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            // Unknown action.
            auto r = f.Call("poke");
            if (string(r["code"]) != "bad_request") throw("unknown action must be bad_request");
            // show: both or neither of offset/name.
            auto input = Json::Object();
            input["action"] = "show";
            input["name"] = "HyperZ";
            input["offset"] = "0x1640";
            if (string(Draw3D::DebugTexturesTool(input)["code"]) != "bad_value") throw("both offset and name");
            input.Remove("offset");
            input.Remove("name");
            if (string(Draw3D::DebugTexturesTool(input)["code"]) != "bad_request") throw("neither offset nor name");
            // Offsets: misaligned, out of the viewport, bad hex.
            if (string(f.Call("show", "offset", Json::Value("0x1644"))["code"]) != "bad_value") throw("misaligned offset");
            if (string(f.Call("show", "offset", Json::Value("0x8000"))["code"]) != "bad_value") throw("offset past the viewport");
            if (string(f.Call("show", "offset", Json::Value("zzz"))["code"]) != "bad_value") throw("bad hex");
            // Unknown alias.
            if (string(f.Call("show", "name", Json::Value("Nope"))["code"]) != "bad_value") throw("unknown name");
            // occlude outside depth-fullscreen: an explicit non-fullscreen mode answers bad_state at
            // dispatch; occlude alone queues (a depth texture defaults to depth-fullscreen, and the
            // hold re-checks what a colour format resolves to).
            auto occIn = Json::Object();
            occIn["action"] = "show";
            occIn["offset"] = "0x1640";
            occIn["mode"] = "depth-inset";
            occIn["occlude"] = true;
            if (string(Draw3D::DebugTexturesTool(occIn)["code"]) != "bad_state") throw("occlude outside depth-fullscreen");
            // rect, range, contourM, maxRangeM, planes.
            auto rect = Json::Array();
            rect.Add(0.5); rect.Add(0.9); rect.Add(0.2); rect.Add(0.95);
            if (string(f.BadShow("rect", rect)["code"]) != "bad_value") throw("inverted rect");
            auto range = Json::Array();
            range.Add(2.0); range.Add(1.0);
            if (string(f.BadShow("range", range)["code"]) != "bad_value") throw("inverted range");
            if (string(f.BadShow("contourM", Json::Value(0.2))["code"]) != "bad_value") throw("contourM below 0.5");
            if (string(f.BadShow("maxRangeM", Json::Value(1.0))["code"]) != "bad_value") throw("maxRangeM below 2");
            auto planes = Json::Array();
            planes.Add(10.0); planes.Add(5.0);
            if (string(f.BadShow("planes", planes)["code"]) != "bad_value") throw("inverted planes");
            // sample without a hold.
            auto points = Json::Array();
            auto p0 = Json::Array();
            p0.Add(0.5); p0.Add(0.5);
            points.Add(p0);
            if (string(f.Call("sample", "points", points)["code"]) != "bad_state") throw("sample with nothing held");
            // Unknown result id.
            auto res = f.Call("result", "request", Json::Value(99.0));
            if (string(res["code"]) != "bad_request") throw("unknown request id");
            // The queue limit: 4 pending, then limit_requests (retryable).
            for (uint i = 0; i < 4; i++) f.Call("list");
            auto limited = f.Call("list");
            if (string(limited["code"]) != "limit_requests" || !bool(limited["retryable"])) throw("queue limit");
            // The list range check.
            auto wide = Json::Array();
            wide.Add(0.0); wide.Add(99999.0);
            if (string(f.Call("list", "range", wide)["code"]) != "bad_value") throw("range past the viewport");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_QueueAndResult(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            auto r = f.Out("hide");
            if (string(r["request"]["state"]) != "queued" || double(r["request"]["id"]) != 1.0)
                throw("a queued action returns {request: {id, state: queued}}");
            if (string(Draw3D::g_debugTex.pending[0]["action"]) != "hide") throw("the request carries its action");
            // result reads it back while pending, with the queued state.
            auto q = f.Call("result", "request", r["request"]["id"]);
            if (string(q["output"]["request"]["state"]) != "queued") throw("result of a pending request");
            // A tick finishes hide; result then reports done.
            Draw3D::g_debugTex.Tick(100.0);
            auto done = f.Call("result", "request", r["request"]["id"]);
            if (string(done["output"]["request"]["state"]) != "done") throw("result of a finished request");
            // Ids increment and the results ring keeps 8 (two rounds of 4: at most 4 may be pending).
            for (uint round = 0; round < 2; round++) {
                for (uint i = 0; i < 4; i++) f.Call("hide");
                Draw3D::g_debugTex.Tick(200.0 + 100.0 * round);
            }
            if (Draw3D::g_debugTex.results.Length != 8)
                throw("results ring of 8, got " + Draw3D::g_debugTex.results.Length);
            // The ring keeps the 8 newest (ids 2..9; the tick retires newest-first). Order inside a tick
            // is an implementation detail, so assert the SET: exactly 2..9, the oldest (1) dropped.
            for (uint v = 2; v <= 9; v++) {
                bool found = false;
                for (uint i = 0; i < Draw3D::g_debugTex.results.Length; i++)
                    if (double(Draw3D::g_debugTex.results[i]["id"]) == double(v)) found = true;
                if (!found) throw("the ring keeps ids 2..9; " + v + " is missing");
            }
            for (uint i = 0; i < Draw3D::g_debugTex.results.Length; i++)
                if (double(Draw3D::g_debugTex.results[i]["id"]) == 1.0) throw("the oldest result is dropped");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_ListScan(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            f.Call("list");
            Draw3D::g_debugTex.Tick(1000.0);
            auto done = Draw3D::g_debugTex.results[0];
            if (string(done["state"]) != "done") throw("list finishes in one tick");
            auto o = done["output"];
            if (string(o["viewport"]) != "0x1f2a4c0") throw("the viewport address is reported");
            if (o["bitmaps"].Length != 1) throw("one bitmap found, got " + o["bitmaps"].Length);
            auto e = o["bitmaps"][0];
            if (string(e["offset"]) != "0x1640") throw("the HyperZ offset: " + string(e["offset"]));
            if (string(e["alias"]) != "HyperZ" || string(e["nodId"]) != "HyperZ") throw("alias and nodId");
            if (string(e["texture"]) != "0x700000") throw("the walked texture pointer");
            if (!bool(e["viewable"]) || string(e["plausible"]) != "scene depth") throw("described: viewable, scene depth");
            if (string(e["desc"]["formatName"]) != "R32G8X24_TYPELESS") throw("the format name");
            if (double(Draw3D::g_debugTex.lastList["bitmaps"]) != 1.0) throw("lastList counts bitmaps");
            // The vtable seed the cross-check keys on: non-zero and 8-aligned (a vtable pointer), or
            // the list fails internal outright (M6's non-zero half, by behaviour).
            if (f.env.seed == 0 || f.env.seed % 8 != 0) throw("the scripted seed must model a real vtable pointer");
            f.env.seed = 0;
            f.Call("list");
            Draw3D::g_debugTex.Tick(1500.0);
            if (string(Draw3D::g_debugTex.results[1]["reason"]) != "internal")
                throw("a zero seed must fail internal, got " + string(Draw3D::g_debugTex.results[1]["reason"]));
            f.env.seed = 0x141ba4718;
            // M6: the DepthBuffer alias at the profile's depthBufferOff (0x16C0) - its own chain, its
            // own nod name, AliasAt's second branch.
            f.env.Put(0x16C0, f.env.bitmap2);
            f.Call("list");
            Draw3D::g_debugTex.Tick(2000.0);
            auto two = Draw3D::g_debugTex.results[2]["output"];
            if (two["bitmaps"].Length != 2) throw("two bitmaps after the DepthBuffer plant, got " + two["bitmaps"].Length);
            auto db = two["bitmaps"][1];
            if (string(db["offset"]) != "0x16c0") throw("the DepthBuffer offset: " + string(db["offset"]));
            if (string(db["alias"]) != "DepthBuffer" || string(db["nodId"]) != "DepthBuffer") throw("DepthBuffer alias and nodId");
            if (string(db["texture"]) != "0x710000") throw("the second chain's texture: " + string(db["texture"]));
            // The vtable seed cross-check: a disagreeing reflected HyperZ nod fails the list, internal.
            f.env.hyperzNod = 0x800000;
            f.env.hyperzFirst = 0xdeadbeef;
            f.Call("list");
            Draw3D::g_debugTex.Tick(3000.0);
            if (string(Draw3D::g_debugTex.results[3]["reason"]) != "internal")
                throw("a disagreeing seed must fail internal, got " + string(Draw3D::g_debugTex.results[3]["reason"]));
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_ListNoDll(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            f.dll.available = false;
            f.Call("list");
            Draw3D::g_debugTex.Tick(1000.0);
            auto o = Draw3D::g_debugTex.results[0]["output"];
            if (bool(o["described"])) throw("no export: not described");
            if (string(o["rendererReason"]) != "no_debug_export") throw("the renderer reason says which");
            auto e = o["bitmaps"][0];
            if (!(e["desc"] is null) && e["desc"].GetType() != Json::Type::Null)
                throw("desc is null without a binding (a null value or a null handle)");
            if (string(e["plausible"]) != "unknown (no binding)") throw("the unknown label");
            // Vector mode scans too (spec 09 § Gating) and also makes no DLL call.
            f.dll.available = true;
            Draw3D::g_renderer.mode = "vector";
            f.Call("list");
            Draw3D::g_debugTex.Tick(2000.0);
            auto out2 = Draw3D::g_debugTex.results[1]["output"];
            if (bool(out2["described"]) || string(out2["rendererReason"]) != "not_native") throw("vector: described false, not_native");
            if (f.dll.ops.Length != 0) throw("no DLL call in either list");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_ShowHoldsInRenderOnly(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            f.ShowHyperZ();
            // Publish ticks resolve the alias but make no pointer walk and no DLL call.
            Draw3D::g_debugTex.Tick(1000.0);
            if (Draw3D::g_debugTex.pending.Length != 1) throw("the show waits for the render side");
            if (f.dll.ops.Length != 0) throw("the publish tick must not call the DLL");
            if (f.env.viewportReads != 0) throw("the publish tick must not read pointers");
            if (Draw3D::g_debugTex.heldOffset != Draw3D::g_buildProfiles[0].sceneDepth[0]) throw("the alias resolved to the profile hop");
            // Render walks, holds and previews; no DLL call before that.
            Draw3D::g_debugTex.BeforeDraw();
            if (f.dll.ops.Length != 2 || f.dll.ops[0] != "2:" + f.env.texture || f.dll.ops[1] != "3")
                throw("hold then preview from Render, got " + f.dll.ops.Length + " ops");
            if (!Draw3D::g_debugTex.holding) throw("held");
            // The next tick finishes the show done.
            Draw3D::g_debugTex.Tick(1010.0);
            auto done = Draw3D::g_debugTex.results[0];
            if (string(done["state"]) != "done") throw("show done");
            if (string(done["output"]["mode"]) != "depth-fullscreen") throw("a depth format defaults to depth-fullscreen");
            if (string(done["output"]["alias"]) != "HyperZ") throw("the output carries the alias");
            if (double(done["output"]["desc"]["samples"]) != 1.0) throw("the output carries the desc");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_ShowAutoModeAndBadState(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            // A colour format defaults to color-inset.
            f.dll.descFormat = 28;
            auto done = f.ShowDone();
            if (string(done["state"]) != "done" || string(done["output"]["mode"]) != "color-inset")
                throw("a colour format defaults to color-inset, got " + string(done["output"]["mode"]));
            // depth-fullscreen on a colour format fails bad_state.
            f.dll.descFormat = 28;
            auto input = Json::Object();
            input["action"] = "show";
            input["name"] = "HyperZ";
            input["mode"] = "depth-fullscreen";
            Draw3D::DebugTexturesTool(input);
            Draw3D::g_debugTex.Tick(1000.0);
            Draw3D::g_debugTex.BeforeDraw();
            Draw3D::g_debugTex.Tick(1010.0);
            auto r = Draw3D::g_debugTex.results[Draw3D::g_debugTex.results.Length - 1];
            if (string(r["state"]) != "failed" || string(r["reason"]) != "bad_state")
                throw("depth-fullscreen on a colour format: bad_state, got " + string(r["reason"]));
            // A depth texture outside the scene band cannot go fullscreen either.
            f.dll.descFormat = 19;
            f.dll.descW = 960;
            f.dll.descH = 529;
            f.ShowHyperZ();
            Draw3D::g_debugTex.Tick(1000.0);
            Draw3D::g_debugTex.BeforeDraw();
            Draw3D::g_debugTex.Tick(1010.0);
            auto r2 = Draw3D::g_debugTex.results[Draw3D::g_debugTex.results.Length - 1];
            if (string(r2["reason"]) != "bad_state") throw("out of the scene band: bad_state, got " + string(r2["reason"]));
            // A viewless texture (srvResult set) is bad_state, not a crash.
            f.dll.descW = 1920;
            f.dll.descH = 1058;
            f.dll.descSrvResult = 0x80070057;
            f.ShowHyperZ();
            Draw3D::g_debugTex.Tick(1000.0);
            Draw3D::g_debugTex.BeforeDraw();
            Draw3D::g_debugTex.Tick(1010.0);
            auto r3 = Draw3D::g_debugTex.results[Draw3D::g_debugTex.results.Length - 1];
            if (string(r3["reason"]) != "bad_state") throw("unviewable: bad_state");
            // occlude with no mode on a colour format: the default resolves to color-inset -> bad_state.
            f.dll.descSrvResult = 0;
            f.dll.descFormat = 28;
            auto occIn = Json::Object();
            occIn["action"] = "show";
            occIn["name"] = "HyperZ";
            occIn["occlude"] = true;
            Draw3D::DebugTexturesTool(occIn);
            Draw3D::g_debugTex.Tick(1000.0);
            Draw3D::g_debugTex.BeforeDraw();
            Draw3D::g_debugTex.Tick(1010.0);
            auto r4 = Draw3D::g_debugTex.results[Draw3D::g_debugTex.results.Length - 1];
            if (string(r4["state"]) != "failed" || string(r4["reason"]) != "bad_state" || string(r4["path"]) != "occlude")
                throw("occlude on a colour default: bad_state at the hold, got " + string(r4["reason"]));
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    // R100: a show with no maxRangeM sends min(far, 500) m (floored at 2); no camera means the flat
    // 500. The DLL always receives a real value - never the 0 the DLL would floor to a 2 m black view.
    [Test]
    void DebugTex_DefaultMaxRange(Tests::Context@ ctx) {
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            f.ShowDone();  // the fixture camera's far is 50000: capped at 500
            if (Math::Abs(f.dll.lastMaxRangeM - 500.f) > 0.5f) throw("far 50000 must cap at 500, got " + f.dll.lastMaxRangeM);
            // A nearer camera far: the default follows it down.
            auto cam = Draw3D::CamSnap();
            cam.ok = true;
            cam.nearZ = 0.05f;
            cam.farZ = 300.f;
            @Draw3D::g_snap = Draw3D::BuildSnapshotWith(cam, 2000);
            f.ShowDone();
            if (Math::Abs(f.dll.lastMaxRangeM - 300.f) > 0.5f) throw("far 300 must send 300, got " + f.dll.lastMaxRangeM);
            // The 2 m floor: a camera far below it still sends 2, never less.
            cam.farZ = 1.f;
            @Draw3D::g_snap = Draw3D::BuildSnapshotWith(cam, 2100);
            f.ShowDone();
            if (Math::Abs(f.dll.lastMaxRangeM - 2.f) > 0.5f) throw("far 1 must floor at 2, got " + f.dll.lastMaxRangeM);
            // No camera at all: the flat 500 default.
            @Draw3D::g_snap = null;
            f.ShowDone();
            if (Math::Abs(f.dll.lastMaxRangeM - 500.f) > 0.5f) throw("no camera must send 500, got " + f.dll.lastMaxRangeM);
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_StaleAutoOff(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            f.ShowDone();
            uint hides = 0;
            for (uint i = 0; i < f.dll.ops.Length; i++) if (f.dll.ops[i] == "2:hide") hides++;
            if (hides != 0) throw("no hide while held");
            // The texture pointer changes at the held offset: stale, auto-off with a hide call.
            f.env.texture = 0x710000;
            Draw3D::g_debugTex.BeforeDraw();
            if (Draw3D::g_debugTex.holding) throw("a changed pointer must auto-off");
            bool hid = false;
            for (uint i = 0; i < f.dll.ops.Length; i++) if (f.dll.ops[i] == "2:hide") hid = true;
            if (!hid) throw("the auto-off hides (op 2 arg 0)");
            if (Draw3D::g_debugTex.lastOffReason != "stale") throw("the reason is recorded: " + Draw3D::g_debugTex.lastOffReason);
            if (string(Draw3D::g_debugTex.Warning()) != "") throw("no warning while nothing is held");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_AutoOffEvents(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            // ttl: show with ttlSec 5 at t=1000, off at 6001.
            auto input = Json::Object();
            input["action"] = "show";
            input["name"] = "HyperZ";
            input["ttlSec"] = 5.0;
            Draw3D::DebugTexturesTool(input);
            Draw3D::g_debugTex.Tick(1000.0);
            Draw3D::g_debugTex.BeforeDraw();
            Draw3D::g_debugTex.Tick(1010.0);
            if (!Draw3D::g_debugTex.holding) throw("held");
            Draw3D::g_debugTex.Tick(5000.0);
            if (!Draw3D::g_debugTex.holding) throw("ttl has not passed at 5000");
            Draw3D::g_debugTex.Tick(6001.0);
            if (Draw3D::g_debugTex.holding || Draw3D::g_debugTex.lastOffReason != "ttl") throw("ttl auto-off");
            // A map-epoch change.
            auto done2 = f.ShowDone();
            if (string(done2["state"]) != "done") throw("show again");
            Draw3D::g_epoch.epoch = Draw3D::g_epoch.epoch + 1;
            Draw3D::g_debugTex.Tick(7000.0);
            if (Draw3D::g_debugTex.lastOffReason != "map_epoch") throw("epoch auto-off");
            // Leaving native mode.
            f.ShowDone();
            Draw3D::g_renderer.mode = "vector";
            Draw3D::g_debugTex.Tick(8000.0);
            if (Draw3D::g_debugTex.lastOffReason != "not_native") throw("not_native auto-off");
            Draw3D::g_renderer.mode = "native";
            // A rebind (token change).
            f.ShowDone();
            Draw3D::g_native.token = 8;
            Draw3D::g_debugTex.Tick(9000.0);
            if (Draw3D::g_debugTex.lastOffReason != "rebind") throw("rebind auto-off");
            Draw3D::g_native.token = 7;
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_SampleLifecycle(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            f.dll.sampleValue = 0.045f;
            f.ShowDone();
            auto points = Json::Array();
            auto a = Json::Array();
            a.Add(0.5); a.Add(0.25);
            auto b = Json::Array();
            b.Add(0.0); b.Add(1.0);
            points.Add(a);
            points.Add(b);
            auto r = f.Call("sample", "points", points);
            if (!bool(r["success"])) throw("sample dispatch failed: " + Json::Write(r, true));
            if (string(r["output"]["request"]["state"]) != "queued") throw("sample queues");
            // The tick takes it; the REQUEST goes to the DLL from Render only.
            Draw3D::g_debugTex.Tick(2000.0);
            if (f.dll.requestCalls != 0) throw("op 4 belongs to Render");
            Draw3D::g_debugTex.BeforeDraw();
            if (f.dll.requestCalls != 1) throw("op 4 submitted before the draw");
            // The mapping is in the submitted request: (0.5, 0.25) of 1920x1058 -> (960, 264), and the
            // v=1.0 edge clamps to the last row rather than one past it.
            if (f.dll.submittedX.Length != 2 || f.dll.submittedX[0] != 960 || f.dll.submittedY[0] != 264
                || f.dll.submittedX[1] != 0 || f.dll.submittedY[1] != 1057)
                throw("screen points map through the held texture (submitted): " + f.dll.submittedX[0] + ","
                    + f.dll.submittedY[0] + " " + f.dll.submittedX[1] + "," + f.dll.submittedY[1]);
            // Not ready yet, then ready: the values, texels (screen mapped through the held size) and raw.
            f.dll.samplesReady = 0;
            Draw3D::g_debugTex.Tick(2010.0);
            if (string(Draw3D::g_debugTex.pending[0]["state"]) != "running")
                throw("still running while not ready: " + Json::Write(Draw3D::g_debugTex.pending[0], true));
            f.dll.samplesReady = 1;
            f.dll.samplesCount = 2;
            f.dll.samplesFrame = 33;
            Draw3D::g_debugTex.Tick(2020.0);
            auto done = Draw3D::g_debugTex.results[Draw3D::g_debugTex.results.Length - 1];
            if (string(done["state"]) != "done") throw("done when ready: " + Json::Write(done, true));
            auto s = done["output"]["samples"];
            if (s.Length != 2) throw("two samples");
            // The output's texel is the DLL's authoritative read (the fake echoes 10, 20 - what the
            // harness above checked is that the tool SUBMITTED the right texel).
            if (double(s[0]["texel"][0]) != 10.0 || double(s[0]["texel"][1]) != 20.0)
                throw("the sample echoes the texel actually read: " + double(s[0]["texel"][0]) + "," + double(s[0]["texel"][1]));
            if (string(s[0]["raw"]) != "0x3c23d70a" || string(s[0]["rawHi"]) != "0x0000005a") throw("raw bytes and stencil");
            if (float(double(s[0]["value"])) != 0.045f) throw("the decoded value");
            if (!s[0].HasKey("linearM")) throw("linearM on a depth format");
            // The fixture's planes are the T17 probe pair (0.05 / 50000): z = nf / (n + d(f-n)).
            double wantM = 0.05 * 50000.0 / (0.045 * (50000.0 - 0.05) + 0.05);
            if (Math::Abs(double(s[0]["linearM"]) - wantM) > 0.01)
                throw("linearM matches the finite reversed-Z form, got " + double(s[0]["linearM"]) + " want " + wantM);
            if (double(done["output"]["frame"]) != 33.0) throw("the copy frame");
            // A newer sample supersedes a pending one.
            f.ShowDone();
            f.dll.samplesReady = 0;
            f.Call("sample", "points", points);
            Draw3D::g_debugTex.Tick(3000.0);
            Draw3D::g_debugTex.BeforeDraw();
            f.Call("sample", "points", points);
            Draw3D::g_debugTex.Tick(3010.0);
            if (string(Draw3D::g_debugTex.results[Draw3D::g_debugTex.results.Length - 1]["reason"]) != "superseded")
                throw("the older sample is superseded: "
                      + Json::Write(Draw3D::g_debugTex.results[Draw3D::g_debugTex.results.Length - 1], true));
            // A stalled readback times out: the window starts at the first poll after Render submitted it.
            Draw3D::g_debugTex.BeforeDraw();  // the superseding sample's op 4
            Draw3D::g_debugTex.Tick(4000.0);  // anchors the window
            Draw3D::g_debugTex.Tick(4600.0);  // 600 ms later: still nothing
            auto last = Draw3D::g_debugTex.results[Draw3D::g_debugTex.results.Length - 1];
            if (string(last["reason"]) != "timeout")
                throw("timeout after 500 ms: " + Json::Write(last, true));
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_DevMemBlockOnce(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            f.dll.available = false;
            f.Call("list");
            Draw3D::g_debugTex.Tick(1000.0);
            if (f.mem.allocs != 0) throw("list without a binding allocates nothing");
            f.dll.available = true;
            f.Call("list");
            Draw3D::g_debugTex.Tick(2000.0);  // the first describe allocates the block
            if (f.mem.allocs != 1) throw("one allocation on first use, got " + f.mem.allocs);
            f.ShowDone();
            auto points = Json::Array();
            auto a = Json::Array();
            a.Add(0.5); a.Add(0.5);
            points.Add(a);
            f.Call("sample", "points", points);
            Draw3D::g_debugTex.Tick(3000.0);
            Draw3D::g_debugTex.BeforeDraw();
            if (f.mem.allocs != 1) throw("the block is allocated exactly once");
            // Stop frees it (from the owning context; the fixture restores the real backend after).
            Draw3D::g_debugTex.Stop();
            if (f.mem.frees != 1 || f.mem.allocs != 1) throw("Stop frees the one block");
            if (Draw3D::g_debugTex.block != 0) throw("the block pointer is cleared");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_StatusAndWarnings(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            auto status = Draw3D::DebugTexturesStatusJson();
            if (!bool(status["available"])) throw("available with a native binding and the export");
            if (string(Draw3D::DebugTexturesWarning()) != "") throw("no warning while nothing is held");
            f.ShowDone();
            auto st2 = Draw3D::DebugTexturesStatusJson();
            if (!st2["held"].HasKey("offset") || string(st2["held"]["mode"]) != "depth-fullscreen")
                throw("held carries offset and mode");
            if (bool(st2["held"]["stale"])) throw("stale only after a pointer change");
            if (!st2["held"].HasKey("ttlRemainingSec")) throw("ttl remaining while held");
            if (Draw3D::DebugTexturesWarning() != "DEV depth view replaces the game image (Draw3D.DebugTextures hide)")
                throw("the fullscreen warning");
            // An inset shows the calmer warning.
            f.dll.descFormat = 28;
            f.ShowDone();
            if (Draw3D::DebugTexturesWarning() != "debug texture preview is on (DEV)") throw("the inset warning");
            // Unavailable reasons.
            Draw3D::g_renderer.mode = "vector";
            if (string(Draw3D::DebugTexturesStatusJson()["reason"]) != "not_native") throw("not_native reason");
            @Draw3D::g_native.profile = null;
            if (string(Draw3D::DebugTexturesStatusJson()["reason"]) != "unsupported_build") throw("unsupported_build reason");
            @Draw3D::g_native.profile = Draw3D::g_buildProfiles[0];
            f.dll.available = false;
            if (string(Draw3D::DebugTexturesStatusJson()["reason"]) != "no_debug_export") throw("no_debug_export reason");
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }

    [Test]
    void DebugTex_StopFailsPending(Tests::Context@ ctx) {
        // Frame_Test's pattern: restore the seams on every path (see Restore()).
        DebugTexFixture@ f = DebugTexFixture();
        string err;
        try {
            f.ShowDone();
            for (uint i = 0; i < 3; i++) f.Call("list");
            Draw3D::g_debugTex.Stop();
            if (Draw3D::g_debugTex.holding) throw("Stop hides");
            if (Draw3D::g_debugTex.pending.Length != 0) throw("Stop clears the queue");
            uint detached = 0;
            for (uint i = 0; i < Draw3D::g_debugTex.results.Length; i++)
                if (string(Draw3D::g_debugTex.results[i]["action"]) == "list") {
                    detached++;
                    if (string(Draw3D::g_debugTex.results[i]["reason"]) != "detached")
                        throw("pending requests fail detached");
                }
            if (detached != 3) throw("the three queued lists failed, got " + detached);
            // The hide reached the DLL exactly once (the earlier holds aside).
            uint hides = 0;
            for (uint i = 0; i < f.dll.ops.Length; i++) if (f.dll.ops[i] == "2:hide") hides++;
            if (hides != 1) throw("one hide call from Stop, got " + hides);
        } catch {
            err = getExceptionInfo();
        }
        f.Restore();
        if (err.Length > 0) throw(err);
    }
    // Registered LAST: the suite must leave the live seams in place. A fixture that leaks its fakes
    // poisons every live Draw3D.DebugTextures call after the suite (seen live: a held "texture"
    // of 0x700000 - the fake's scripted pointer - and no view ever drawn).
    [Test]
    void DebugTex_LiveSeamsRestored(Tests::Context@ ctx) {
        if (cast<Draw3D::LiveDebugDll>(Draw3D::g_debugTex.dll) is null
            || cast<Draw3D::LiveDebugEnv>(Draw3D::g_debugTex.env) is null)
            throw("the live seams are restored after the last DebugTex test (a fixture leaked)");
    }

}
#endif
