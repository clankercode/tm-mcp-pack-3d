#include "fake_fixture.h"
#include <cstring>
#include <cwchar>
#include <vector>

using namespace test;
namespace {
Api a, b;
const Fixture *fixture;
const char *dllPath = "";  // argv[1], for the reload check
char dllBase[MAX_PATH];

void idle(const Api &api) {
    const auto i = api.binding();
    CHECK(i.state == D3_IDLE && !i.device && !i.ctx && !i.swapchain && !i.token);
    const auto s = api.stats();
    CHECK(s.pinned == 1 && s.state == D3_IDLE);
    CHECK(!s.msaa && !s.overlayW && !s.overlayH && !s.backbufferFormat);
}
void bind_detach_zero_refs() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK && token);
    const auto i = a.binding();
    CHECK(i.state == D3_BOUND && i.token == token);
    CHECK(i.device == reinterpret_cast<uint64_t>(&f.device.iface));
    CHECK(i.ctx == reinterpret_cast<uint64_t>(&f.ctx.iface));
    CHECK(i.swapchain == reinterpret_cast<uint64_t>(&f.swap.iface));
    const auto s = a.stats();
    CHECK(s.size == sizeof(D3Stats) && s.abiVersion == D3_ABI_VERSION && s.binds == 1 && s.pinned == 1);
    CHECK(s.msaa == 4 && s.overlayW == 320 && s.overlayH == 200 && s.backbufferFormat == DXGI_FORMAT_B8G8R8A8_UNORM);
    CHECK(f.device.count.refs == 2 && f.ctx.count.refs == 2 && f.swap.count.refs == 2);
    CHECK(f.back.count.refs == 1 && f.back.count.adds == f.back.count.releases);
    CHECK(f.colour.desc.Format == DXGI_FORMAT_R16G16B16A16_FLOAT);
    CHECK(f.colour.desc.Width == 320 && f.colour.desc.Height == 200 && f.colour.desc.SampleDesc.Count == 4);
    CHECK(f.colour.desc.BindFlags & D3D11_BIND_RENDER_TARGET);
    CHECK(f.depth.desc.Format == DXGI_FORMAT_D24_UNORM_S8_UINT);
    CHECK(f.depth.desc.Width == 320 && f.depth.desc.Height == 200 && f.depth.desc.SampleDesc.Count == 4);
    CHECK(f.depth.desc.BindFlags == D3D11_BIND_DEPTH_STENCIL);
    CHECK(f.rtv.count.refs == 2 && f.dsv.count.refs == 2);
    CHECK(a.Detach(token) == D3_OK && a.Detach(token) == D3_OK);
    CHECK(f.balanced());
    idle(a);
}
void releaseall_from_unbound_image_releases_bound() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(b.binding().state == D3_FRESH);
    CHECK(bind(a, f, token) == D3_OK);
    // Drop the loader reference before calling into the registered old image.
    HMODULE m = a.module;
    CHECK(FreeLibrary(m));
    CHECK(b.ReleaseAll() == D3_OK);
    CHECK(b.binding().state == D3_FRESH);
    CHECK(f.balanced());
    CHECK(GetModuleHandleA(dllBase) == m);  // pinned by the registry, not by the loader
    a.module = LoadLibraryA(dllPath);
    CHECK(a.module == m);
    idle(a);
}
void second_image_bind_releases_first() {
    auto old = fixture->make(), next = fixture->make();
    uint64_t first = 0, second = 0;
    CHECK(bind(a, old, first) == D3_OK);
    CHECK(bind(b, next, second) == D3_OK && first != second);
    CHECK(old.balanced());
    idle(a);
    CHECK(b.binding().token == second);
    D3Image entries[2]{};
    CHECK(b.Images(entries, sizeof(entries)) == sizeof(entries));
    CHECK(entries[0].moduleBase == reinterpret_cast<uint64_t>(a.module));
    // Every successful bind of image a so far, this one included.
    CHECK(entries[0].abiVersion == D3_ABI_VERSION && entries[0].state == D3_IDLE &&
          entries[0].bindCount == a.stats().binds);
    CHECK(entries[1].moduleBase == reinterpret_cast<uint64_t>(b.module));
    CHECK(entries[1].state == D3_BOUND && entries[1].bindCount == 1 && entries[1].releaseFn);
    CHECK(b.Detach(second) == D3_OK && next.balanced());
}
void failed_bind_holds_nothing() {
    auto held = fixture->make(), f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, held, token) == D3_OK);
    f.colourResult = E_NOTIMPL;
    CHECK(a.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, &token) == D3_ERR_RESOURCE);
    CHECK(std::strstr(a.LastError(), "CreateTexture2D") != nullptr);
    CHECK(held.balanced() && f.balanced());
    idle(a);
    f.colourResult = S_OK;
    f.depthViewResult = E_FAIL;
    CHECK(a.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, &token) == D3_ERR_RESOURCE);
    CHECK(f.balanced());
    f.depthViewResult = S_OK;
    f.rejectContextQI = true;
    CHECK(a.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, &token) == D3_ERR_BIND);
    CHECK(f.balanced());
    f.rejectContextQI = false;
    f.immediateMismatch = true;
    CHECK(a.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, &token) == D3_ERR_BIND);
    CHECK(f.balanced());
    f.immediateMismatch = false;
    f.swapDeviceMismatch = true;
    CHECK(a.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, &token) == D3_ERR_BIND);
    CHECK(f.balanced());
    idle(a);
}
// ---- T18: D3_DebugTexture (spec 09; only a DRAW3D_DEBUG_TEXTURES DLL exports it) ----------------
//
// Resolved optionally, so this one host covers both builds: a release DLL has no export and the debug
// scenarios skip (loadcheck and the oracle own the split itself).
using DebugTextureFn = int32_t(__cdecl *)(uint32_t, uint64_t, void *, uint32_t);
DebugTextureFn debugTexture = nullptr;
constexpr unsigned kDebugPs = 27, kDebugRaster = 1;  // the DEV pipelines (spec 09 § Its own slots)

// Spec 03 § D3_Bind: Bind creates the pipelines; when it cannot, it fails
// D3_ERR_RESOURCE and holds nothing.
void bind_creates_pipelines() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    // T17: the world layer adds the 1x world shader and the per-count MS
    // variants (2, 4, 8) for every mark pipeline; the base solid/stroke shaders
    // are layer-aware at 1x. T18: a DEV DLL also compiles the debug pipelines
    // (27 pixel shaders, all compiled with the others, and the inset scissor).
    const unsigned dev = debugTexture ? 1u : 0u;
    const unsigned ps = 14 + dev * kDebugPs, raster = 5 + dev * kDebugRaster;
    CHECK(f.created[kFakeVS] == 4 && f.created[kFakePS] == ps && f.created[kFakeLayout] == 3);
    CHECK(f.created[kFakeRaster] == raster && f.created[kFakeDepthState] == 7 && f.created[kFakeBlend] == 4);
    CHECK(f.created[kFakeBuffer] == 1);  // frame constants; vertex streams grow on demand at draw
    CHECK(f.pipelineRefs() == 4 + ps + 3 + raster + 7 + 4 + 1);
    CHECK(a.Detach(token) == D3_OK && f.balanced() && f.pipelineRefs() == 0);
    idle(a);
}
void shader_failure_bind_holds_nothing() {
    // An idle image (pinned by earlier binds) stays idle and holds nothing.
    auto f = fixture->make();
    f.pixelShaderResult = E_OUTOFMEMORY;
    uint64_t token = 0;
    CHECK(a.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, &token) == D3_ERR_RESOURCE);
    CHECK(std::strstr(a.LastError(), "CreatePixelShader") != nullptr);
    CHECK(f.created[kFakeVS] == 1 && f.balanced() && f.pipelineRefs() == 0);
    CHECK(f.colour.count.refs == 1 && f.rtv.count.refs == 1 && f.dsv.count.refs == 1);
    idle(a);
    // A never-bound image stays fresh: not pinned, not registered.
    D3Image before[8]{};
    const int imagesBefore = b.Images(before, sizeof(before));
    CHECK(b.binding().state == D3_FRESH);
    CHECK(b.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, &token) == D3_ERR_RESOURCE);
    CHECK(b.binding().state == D3_FRESH && b.stats().pinned == 0 && f.balanced());
    D3Image after[8]{};
    CHECK(b.Images(after, sizeof(after)) == imagesBefore);
    // The same fixture binds once shader creation works again.
    f.pixelShaderResult = S_OK;
    CHECK(bind(a, f, token) == D3_OK && f.pipelineRefs() > 0);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
}
// Every device creation step in Bind, in order: the overlay targets, then per
// program (solid, translucent, stroke, composite) its shaders and layout, the
// rasterizers, depth-stencil and blend states, and the frame constants. The
// compile steps run the real compiler here; the render host faults those.
const char *const kBindCreations[] = {
    "CreateTexture2D colour", "CreateRenderTargetView", "CreateTexture2D depth", "CreateDepthStencilView",
    // solid: base (1x world test), then the MS variants for 2, 4, 8 samples.
    "CreateVertexShader", "CreatePixelShader", "CreateInputLayout", "CreatePixelShader", "CreatePixelShader",
    "CreatePixelShader",
    // translucent: plain base, then the 1x world shader and the MS trio.
    "CreateVertexShader", "CreatePixelShader", "CreateInputLayout", "CreatePixelShader", "CreatePixelShader",
    "CreatePixelShader", "CreatePixelShader",
    // stroke: base (1x world test), then the MS variants.
    "CreateVertexShader", "CreatePixelShader", "CreateInputLayout", "CreatePixelShader", "CreatePixelShader",
    "CreatePixelShader",
    "CreateVertexShader", "CreatePixelShader",
    "CreateRasterizerState", "CreateRasterizerState", "CreateRasterizerState", "CreateRasterizerState",
    "CreateRasterizerState",
    "CreateDepthStencilState", "CreateDepthStencilState", "CreateDepthStencilState", "CreateDepthStencilState",
    "CreateDepthStencilState", "CreateDepthStencilState", "CreateDepthStencilState",
    "CreateBlendState", "CreateBlendState", "CreateBlendState", "CreateBlendState",
    "CreateBuffer frame constants"};
constexpr unsigned kBindCreationCount = sizeof(kBindCreations) / sizeof(kBindCreations[0]);
// The full ordered list for this DLL: a DEV build's bind appends the debug pixel shaders and the inset
// scissor rasterizer after the frame constants (the order create_all compiles them in).
void bind_creation_list(std::vector<const char *> &out) {
    out.assign(kBindCreations, kBindCreations + kBindCreationCount);
    if (debugTexture) {
        for (unsigned i = 0; i < kDebugPs; ++i) out.push_back("CreatePixelShader");
        for (unsigned i = 0; i < kDebugRaster; ++i) out.push_back("CreateRasterizerState");
    }
}
// Fail creation N for each N; after each, the fixture is at its baseline
// refcounts and the image is as it was (idle, or fresh and unregistered).
void fail_each_bind_creation(const Api &api, bool fresh) {
    std::vector<const char *> creations;
    bind_creation_list(creations);
    const unsigned total = unsigned(creations.size());
    auto f = fixture->make();
    uint64_t token = 0;
    D3Image before[8]{};
    const int imagesBefore = api.Images(before, sizeof(before));
    unsigned held = 0;
    for (unsigned n = 1; n <= total; ++n) {
        f.creates = 0;
        f.failCreateAt = n;
        const int rc = api.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, &token);
        const char *err = api.LastError();
        const bool named = err && std::strstr(err, creations[n - 1]);
        const bool clean = rc == D3_ERR_RESOURCE && named && f.creates == n && f.balanced() && f.pipelineRefs() == 0;
        if (!clean) std::fprintf(stderr, "  creation %u (%s): rc %d, %u calls, %s\n", n, creations[n - 1], rc,
                                 f.creates, err ? err : "");
        held += !clean;
        if (fresh) {
            D3Image after[8]{};
            CHECK(api.binding().state == D3_FRESH && api.stats().pinned == 0);
            CHECK(api.Images(after, sizeof(after)) == imagesBefore);
        } else {
            idle(api);
        }
    }
    CHECK(held == 0);
    // Past the last step: the bind succeeds after exactly that many creations.
    f.creates = 0;
    f.failCreateAt = total + 1;
    if (!fresh) {
        CHECK(bind(api, f, token) == D3_OK && f.creates == total);
        CHECK(api.Detach(token) == D3_OK && f.balanced() && f.pipelineRefs() == 0);
        idle(api);
    }
}
void nth_creation_failure_holds_nothing() {
    fail_each_bind_creation(a, false);
    fail_each_bind_creation(b, true);  // before image b's first successful bind
}
void device_lost_releases() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    f.removed = DXGI_ERROR_DEVICE_REMOVED;
    CHECK(a.DrawNow(token) == D3_ERR_DEVICE_LOST);
    CHECK(std::strstr(a.LastError(), "device_lost") != nullptr);
    CHECK(f.balanced() && a.stats().deviceLost == 1);
    idle(a);
}
DWORD WINAPI other_thread(void *) {
    D3Stats out{};
    D3BindingInfo binding{};
    D3Image image{};
    uint64_t token = 0;
    // Check every return convention, without racing test counters on the main thread.
    return !(a.AbiVersion() == D3_ERR_STATE && a.LastError() == nullptr &&
             a.ReleaseAll() == D3_ERR_STATE && a.Bind(nullptr, nullptr, nullptr, 0, &token) == D3_ERR_STATE &&
             a.BindingInfo(&binding, sizeof(binding)) == D3_ERR_STATE && a.Detach(0) == D3_ERR_STATE &&
             a.SubmitFrame(nullptr, 0, 0) == D3_ERR_STATE && a.DrawNow(0) == D3_ERR_STATE &&
             a.SetOptions(D3_MSAA, 1) == D3_ERR_STATE && a.Stats(&out, sizeof(out)) == D3_ERR_STATE &&
             a.Images(&image, sizeof(image)) == D3_ERR_STATE &&
             a.CopyBytes(&out, &binding, 4) == D3_ERR_STATE &&
             a.SetSceneDepth(nullptr, 0) == D3_ERR_STATE);
}
void wrong_thread_returns_state() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    HANDLE t = CreateThread(nullptr, 0, other_thread, nullptr, 0, nullptr);
    CHECK(t);
    DWORD exit = 1;
    if (t) {
        CHECK(WaitForSingleObject(t, INFINITE) == WAIT_OBJECT_0);
        CHECK(GetExitCodeThread(t, &exit) && exit == 0);
        CloseHandle(t);
    }
    CHECK(a.stats().wrongThreadCalls == 13);
    CHECK(a.binding().token == token);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
}
// Version 1 wire layout. These fixtures edit the named mapping, not DLL globals.
struct TestRegistry {
    volatile LONG version, lock, operation;
    uint32_t count;
    uint64_t lastToken;
    D3Image entries[64];
};
struct RegistryView {
    HANDLE map = nullptr;
    TestRegistry *table = nullptr;
    RegistryView() {
        wchar_t name[64];
        std::swprintf(name, 64, L"Local\\Draw3D-Images-%lu", GetCurrentProcessId());
        map = OpenFileMappingW(FILE_MAP_WRITE, FALSE, name);
        if (map) table = static_cast<TestRegistry *>(MapViewOfFile(map, FILE_MAP_WRITE, 0, 0, sizeof(TestRegistry)));
        CHECK(table);
    }
    ~RegistryView() {
        if (table) UnmapViewOfFile(table);
        if (map) CloseHandle(map);
    }
};
void unknown_registry_version_returns_registry() {
    auto f = fixture->make();
    RegistryView registry;
    if (!registry.table) return;
    auto &version = registry.table->version;
    CHECK(InterlockedExchange(&version, 2) == 1);
    uint64_t token = 0;
    CHECK(a.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, &token) == D3_ERR_REGISTRY);
    CHECK(b.ReleaseAll() == D3_ERR_REGISTRY);
    D3Image image{};
    CHECK(a.Images(&image, sizeof(image)) == D3_ERR_REGISTRY);
    CHECK(f.calls == 0 && f.balanced());
    InterlockedExchange(&version, 1);
}
unsigned staleCalls;
int32_t __cdecl stale_callback(uint32_t) { ++staleCalls; return D3_OK; }
void releaseall_skips_stale_entry() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    RegistryView registry;
    if (!registry.table) { a.Detach(token); return; }
    auto &r = *registry.table;
    const auto count = r.count;
    CHECK(count < 62);
    if (count >= 62) { a.Detach(token); return; }
    // Deliberately pair a callable address with the wrong module. Old code
    // calls it and fails deterministically, without crashing the rest of RED.
    r.entries[r.count++] = {reinterpret_cast<uint64_t>(b.module), D3_ABI_VERSION, D3_BOUND, 1, 0, stale_callback};
    CHECK(b.ReleaseAll() == D3_ERR_REGISTRY);
    CHECK(std::strstr(b.LastError(), "skipped 1") != nullptr);
    CHECK(staleCalls == 0);
    CHECK(f.balanced());  // a valid entry is still released
    r.count = count;

    // Once the mismatch check is known to work, also prove the non-executable
    // page check with matching loader identity and an address in static data.
    if (staleCalls != 0) return;
    r.entries[r.count++] = {reinterpret_cast<uint64_t>(GetModuleHandleW(nullptr)), D3_ABI_VERSION,
                           D3_BOUND, 1, 0, reinterpret_cast<D3ReleaseFn>(&staleCalls)};
    CHECK(b.ReleaseAll() == D3_ERR_REGISTRY);
    CHECK(std::strstr(b.LastError(), "skipped 1") != nullptr);
    r.count = count;
}
// T13 batch item 11: stale entries whose memory is actually gone. (1) An
// executable page that was VirtualFree'd; (2) a DLL image that was unloaded,
// keeping the entry's moduleBase and releaseFn from while it was mapped. Both
// must be skipped without a call (calling either would fault the host).
const char *unloadPath;
void releaseall_skips_freed_regions() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    RegistryView registry;
    if (!registry.table) { a.Detach(token); return; }
    auto &r = *registry.table;
    const auto count = r.count;
    CHECK(count < 61);
    if (count >= 61) { a.Detach(token); return; }

    auto *page = static_cast<unsigned char *>(VirtualAlloc(nullptr, 4096, MEM_COMMIT | MEM_RESERVE,
                                                           PAGE_EXECUTE_READWRITE));
    CHECK(page);
    if (page) {
        page[0] = 0xC3;  // ret: harmless only while mapped
        CHECK(VirtualFree(page, 0, MEM_RELEASE));
        MEMORY_BASIC_INFORMATION info{};
        CHECK(VirtualQuery(page, &info, sizeof(info)) && info.State == MEM_FREE);
        r.entries[r.count++] = {reinterpret_cast<uint64_t>(page), D3_ABI_VERSION, D3_BOUND, 1, 0,
                               reinterpret_cast<D3ReleaseFn>(page)};
    }

    HMODULE gone = unloadPath ? LoadLibraryA(unloadPath) : nullptr;
    CHECK(gone && gone != a.module && gone != b.module);
    if (gone) {
        auto fn = reinterpret_cast<D3ReleaseFn>(GetProcAddress(gone, "D3_ReleaseAll"));
        CHECK(fn);
        CHECK(FreeLibrary(gone));
        HMODULE still = nullptr;
        CHECK(!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                                  reinterpret_cast<LPCWSTR>(fn), &still));
        r.entries[r.count++] = {reinterpret_cast<uint64_t>(gone), D3_ABI_VERSION, D3_BOUND, 1, 0, fn};
    }
    const unsigned stale = (page ? 1u : 0u) + (gone ? 1u : 0u);
    char want[48];
    std::snprintf(want, sizeof(want), "skipped %u", stale);
    CHECK(b.ReleaseAll() == D3_ERR_REGISTRY);
    CHECK(std::strstr(b.LastError(), want) != nullptr);
    CHECK(f.balanced());  // the live entry was still released
    CHECK(a.binding().state == D3_IDLE);
    r.count = count;
}
struct LockHolder {
    volatile LONG *word;
    HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HANDLE done = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HANDLE worker = nullptr;
    static DWORD WINAPI hold(void *ptr) {
        auto &h = *static_cast<LockHolder *>(ptr);
        if (InterlockedCompareExchange(h.word, 1, 0) != 0) return 1;
        SetEvent(h.ready);
        // Self-release even on a regression so the remaining checks still run.
        WaitForSingleObject(h.done, 1400);
        InterlockedExchange(h.word, 0);
        return 0;
    }
    bool start() {
        if (!ready || !done) return false;
        worker = CreateThread(nullptr, 0, hold, this, 0, nullptr);
        return worker && WaitForSingleObject(ready, 2000) == WAIT_OBJECT_0;
    }
    ~LockHolder() {
        if (worker) { SetEvent(done); WaitForSingleObject(worker, INFINITE); CloseHandle(worker); }
        if (ready) CloseHandle(ready);
        if (done) CloseHandle(done);
    }
};
void lock_timeout_does_not_block_teardown() {
    RegistryView registry;
    if (!registry.table) return;
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    {
        LockHolder holder{&registry.table->lock};
        const bool locked = holder.start();
        CHECK(locked);
        if (locked) {
            const auto before = GetTickCount64();
            const int rc = b.ReleaseAll();
            const auto elapsed = GetTickCount64() - before;
            std::printf("contended ReleaseAll: rc=%d, %llu ms\n", rc, static_cast<unsigned long long>(elapsed));
            CHECK(rc == D3_ERR_REGISTRY);
            CHECK(elapsed < 900);
            CHECK(a.binding().token == token);
            D3Image snapshot{};
            CHECK(a.Images(&snapshot, sizeof(snapshot)) == D3_ERR_REGISTRY);
        }
    }
    // Rebind even if ReleaseAll incorrectly succeeded, so Detach tests the
    // contended path with live references on RED as well as GREEN.
    CHECK(bind(a, f, token) == D3_OK);
    {
        LockHolder holder{&registry.table->lock};
        const bool locked = holder.start();
        CHECK(locked);
        if (locked) {
            const auto before = GetTickCount64();
            CHECK(a.Detach(token) == D3_OK);
            CHECK(GetTickCount64() - before < 200);
            CHECK(InterlockedCompareExchange(&registry.table->lock, 0, 0) == 1);
            CHECK(f.balanced());
        }
    }
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    D3Image snapshot{};
    CHECK(a.Images(&snapshot, sizeof(snapshot)) == sizeof(snapshot));
    CHECK(snapshot.state == D3_IDLE);
    CHECK(bind(a, f, token) == D3_OK);
    {
        LockHolder holder{&registry.table->lock};
        const bool locked = holder.start();
        CHECK(locked);
        if (locked) {
            f.removed = DXGI_ERROR_DEVICE_REMOVED;
            const auto before = GetTickCount64();
            CHECK(a.DrawNow(token) == D3_ERR_DEVICE_LOST);
            CHECK(GetTickCount64() - before < 200);
            CHECK(InterlockedCompareExchange(&registry.table->lock, 0, 0) == 1);
            CHECK(f.balanced());
        }
    }
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    CHECK(a.Images(&snapshot, sizeof(snapshot)) == sizeof(snapshot));
    CHECK(snapshot.state == D3_IDLE);
}
void bind_uses_swapchain_desc_without_getbuffer() {
    auto f = fixture->make();
    f.swapDesc.BufferDesc.Width = 384;
    f.swapDesc.BufferDesc.Height = 216;
    f.swapDesc.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    CHECK(f.getDescCalls == 1);
    CHECK(f.getBufferCalls == 0 && f.back.count.adds == 0);
    const auto s = a.stats();
    CHECK(s.overlayW == 384 && s.overlayH == 216 && s.backbufferFormat == DXGI_FORMAT_R8G8B8A8_UNORM);
    CHECK(f.colour.desc.Width == 384 && f.colour.desc.Height == 216);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
}
void stale_token_args() {
    auto f = fixture->make();
    uint64_t first = 0, next = 0;
    CHECK(bind(a, f, first) == D3_OK);
    CHECK(bind(a, f, next) == D3_OK && first && next && next != first);
    CHECK(a.Detach(0) == D3_ERR_ARGS);
    CHECK(a.Detach(first) == D3_ERR_ARGS);
    CHECK(a.DrawNow(first) == D3_ERR_ARGS);
    CHECK(a.SubmitFrame(nullptr, 0, first) == D3_ERR_ARGS);
    CHECK(a.SubmitFrame(nullptr, 0, next) == D3_ERR_PACKET);
    CHECK(std::strstr(a.LastError(), "shorter than the 160-byte header") != nullptr);
    // Nothing pending: a missed opportunity, which draws nothing and touches
    // no backbuffer (spec 02 § Frame freshness).
    const auto missedBefore = a.stats().missedOpportunities;
    CHECK(a.DrawNow(next) == D3_OK);
    CHECK(a.stats().missedOpportunities == missedBefore + 1 && f.getBufferCalls == 0);
    CHECK(a.binding().token == next);
    CHECK(a.Detach(next) == D3_OK && f.balanced());
    CHECK(a.Detach(0) == D3_OK);
    CHECK(a.Detach(next) == D3_OK);
    CHECK(a.Detach(first) == D3_ERR_ARGS);
    CHECK(a.DrawNow(next) == D3_ERR_STATE);
    CHECK(a.SubmitFrame(nullptr, 0, next) == D3_ERR_STATE);
}
void options_and_output_bounds() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(a.SetOptions(D3_MSAA, 2.f) == D3_ERR_ARGS);
    CHECK(a.SetOptions(D3_STATS_ENABLED, 2.f) == D3_ERR_ARGS);
    CHECK(a.SetOptions(0xffffffff, 0.f) == D3_ERR_ARGS);
    CHECK(a.SetOptions(D3_STATS_ENABLED, 0.f) == D3_OK);
    CHECK(a.SetOptions(D3_MSAA, 1.f) == D3_OK);
    CHECK(bind(a, f, token) == D3_OK && a.stats().msaa == 1);
    CHECK(a.SetOptions(D3_MSAA, 4.f) == D3_OK && a.stats().msaa == 1);
    f.msaaDepth = false;
    CHECK(bind(a, f, token) == D3_OK && a.stats().msaa == 1);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    uint64_t sentinel = ~uint64_t{0};
    CHECK(a.Stats(&sentinel, sizeof(sentinel)) == D3_ERR_ARGS && sentinel == ~uint64_t{0});
    CHECK(a.BindingInfo(nullptr, sizeof(D3BindingInfo)) == D3_ERR_ARGS);
    CHECK(a.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 1, &token) == D3_ERR_ARGS);
    CHECK(a.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, nullptr) == D3_ERR_ARGS);
    D3Image one{};
    CHECK(a.Images(&one, sizeof(one)) == sizeof(one));
    CHECK(one.moduleBase == reinterpret_cast<uint64_t>(a.module));
}
// Gate G0 diagnostic (spec 03 § D3Stats): D3_DrawNow called from inside the swapchain's Present routine reports
// nested; called directly, not nested; off by default; a 1.0 reader (92-byte buffer) still gets 1.0 stats.
struct PresentCall { uint64_t token; int rc; };
int draw_from_present(void *arg) {
    auto *call = static_cast<PresentCall *>(arg);
    call->rc = a.DrawNow(call->token);
    return 0;
}
// D3_CopyBytes (additive, R76): a checked memmove for the producer's cached packet bytes; no binding needed.
void copy_bytes_checks() {
    unsigned char src[64], dst[64];
    for (int i = 0; i < 64; ++i) { src[i] = static_cast<unsigned char>(i * 7 + 1); dst[i] = 0; }
    CHECK(a.CopyBytes(dst, src, 64) == D3_OK && std::memcmp(dst, src, 64) == 0);
    CHECK(a.CopyBytes(dst, src, 0) == D3_OK);
    CHECK(a.CopyBytes(dst + 8, dst, 16) == D3_OK && dst[8] == src[0] && dst[23] == src[15]);  // overlap is a memmove
    CHECK(a.CopyBytes(dst, nullptr, 4) == D3_ERR_ARGS);
    CHECK(a.CopyBytes(nullptr, src, 4) == D3_ERR_ARGS);
    CHECK(a.CopyBytes(dst, src, D3_PACKET_MAX_BYTES + 1) == D3_ERR_ARGS);
    // A read-only page is not a destination; a no-access page is not a source.
    void *page = VirtualAlloc(nullptr, 4096, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    CHECK(page != nullptr);
    if (page) {
        DWORD old = 0;
        CHECK(VirtualProtect(page, 4096, PAGE_READONLY, &old));
        CHECK(a.CopyBytes(page, src, 16) == D3_ERR_ARGS);
        CHECK(a.CopyBytes(dst, page, 16) == D3_OK);
        CHECK(VirtualProtect(page, 4096, PAGE_NOACCESS, &old));
        CHECK(a.CopyBytes(dst, page, 16) == D3_ERR_ARGS);
        CHECK(VirtualFree(page, 0, MEM_RELEASE));
    }
    // A range running off the end of the committed region is refused whole.
    unsigned char *two = static_cast<unsigned char *>(VirtualAlloc(nullptr, 8192, MEM_RESERVE, PAGE_NOACCESS));
    CHECK(two != nullptr);
    if (two) {
        CHECK(VirtualAlloc(two, 4096, MEM_COMMIT, PAGE_READWRITE) != nullptr);
        CHECK(a.CopyBytes(two + 4096 - 8, src, 16) == D3_ERR_ARGS);
        CHECK(a.CopyBytes(two + 4096 - 8, src, 8) == D3_OK);
        CHECK(VirtualFree(two, 0, MEM_RELEASE));
    }
}
void present_nesting_diagnostic() {
    using SetCallback = void (*)(int (*)(void *), void *);
    const auto setCallback = reinterpret_cast<SetCallback>(GetProcAddress(fixture->dxgi, "fake_set_present_callback"));
    CHECK(setCallback != nullptr);
    if (!setCallback) return;
    auto f = fixture->make();
    uint64_t token = 0;
    // Off by default: nothing recorded.
    CHECK(bind(a, f, token) == D3_OK);
    CHECK(a.DrawNow(token) == D3_OK);
    CHECK(a.stats().presentNested == D3_NESTED_UNKNOWN && a.stats().drawThreadId == 0);
    CHECK(a.Detach(token) == D3_OK);
    // Direct call: not nested; the thread is recorded.
    CHECK(a.SetOptions(D3_DIAG_PRESENT, 2.f) == D3_ERR_ARGS);
    CHECK(a.SetOptions(D3_DIAG_PRESENT, 1.f) == D3_OK);
    CHECK(bind(a, f, token) == D3_OK);
    CHECK(a.DrawNow(token) == D3_OK);
    auto s = a.stats();
    CHECK(s.presentNested == D3_NESTED_NO && s.drawThreadId == GetCurrentThreadId());
    CHECK(a.Detach(token) == D3_OK);
    // From inside Present (as Openplanet's hook runs Render()): nested. Once per binding: a later direct call
    // does not overwrite it.
    CHECK(bind(a, f, token) == D3_OK);
    PresentCall call{token, -1};
    setCallback(draw_from_present, &call);
    CHECK(f.swap.iface.lpVtbl->Present(&f.swap.iface, 0, 0) == S_OK && call.rc == D3_OK);
    setCallback(nullptr, nullptr);
    CHECK(a.stats().presentNested == D3_NESTED_YES);
    CHECK(a.DrawNow(token) == D3_OK && a.stats().presentNested == D3_NESTED_YES);
    // A 1.0 reader: 92 bytes, size 92.
    unsigned char old[D3_STATS_SIZE_V1_0 + 8];
    std::memset(old, 0xAB, sizeof(old));
    CHECK(a.Stats(old, D3_STATS_SIZE_V1_0) == int(D3_STATS_SIZE_V1_0));
    uint32_t size = 0;
    std::memcpy(&size, old, sizeof(size));
    CHECK(size == D3_STATS_SIZE_V1_0 && old[D3_STATS_SIZE_V1_0] == 0xAB);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    // Cleared with the binding: a rebind reads UNKNOWN until its own first draw, never the old verdict.
    CHECK(a.stats().presentNested == D3_NESTED_UNKNOWN && a.stats().drawThreadId == 0);
    CHECK(bind(a, f, token) == D3_OK);
    CHECK(a.stats().presentNested == D3_NESTED_UNKNOWN && a.stats().drawThreadId == 0);
    CHECK(a.DrawNow(token) == D3_OK && a.stats().presentNested == D3_NESTED_NO);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    CHECK(a.SetOptions(D3_DIAG_PRESENT, 0.f) == D3_OK);
    idle(a);
}
// ---- T17: D3_SetSceneDepth (spec 03 § Exports, 1.1) -------------------------------------------

// The structural checks run before any COM call: a readable, 8-aligned pointer
// with a null vtable slot fails D3_ERR_BIND and makes no call at all.
void set_scene_depth_checks_before_com() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    struct Nod { void *vtable; } nod{nullptr};
    const unsigned calls0 = f.calls;
    CHECK(a.SetSceneDepth(&nod, token) == D3_ERR_BIND);
    CHECK(std::strncmp(a.LastError(), "scene_depth:", 12) == 0);
    CHECK(f.calls == calls0);  // not one COM call
    // A vtable whose first three entries do not agree on one module.
    static void *bogus[] = {reinterpret_cast<void *>(&nod), reinterpret_cast<void *>(&nod), reinterpret_cast<void *>(&nod)};
    nod.vtable = bogus;
    CHECK(a.SetSceneDepth(&nod, token) == D3_ERR_BIND);
    CHECK(f.calls == calls0);
    // A context pointer is a COM object in the right module but not a texture;
    // the failure is at QueryInterface, with every temporary reference balanced.
    CHECK(a.SetSceneDepth(&f.ctx.iface, token) == D3_ERR_BIND);
    CHECK(std::strstr(a.LastError(), "ID3D11Texture2D") != nullptr);
    // Mid-binding the binding itself holds device/context/swapchain references,
    // so balance means: no reference above either baseline, none of them new.
    CHECK(f.pipeline[kFakeSRV].count.refs == 1 && f.sceneDepthA.count.refs == 1);
    CHECK(a.stats().sceneDepthState == D3_SCENE_DEPTH_REJECTED);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    idle(a);
}

void scene_depth_wrong_device() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    f.sceneDepthOtherDevice = true;
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_ERR_BIND);
    CHECK(std::strstr(a.LastError(), "scene_depth:") != nullptr);
    CHECK(f.sceneDepthA.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1);  // nothing held mid-binding
    CHECK(a.stats().sceneDepthState == D3_SCENE_DEPTH_REJECTED && a.stats().sceneDepthW == 0);
    // The failed texture is not held; the same texture on the right device works.
    f.sceneDepthOtherDevice = false;
    f.sceneDepthA.desc.Format = DXGI_FORMAT_R32_FLOAT;  // not viewable as depth either
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_ERR_BIND);
    f.sceneDepthA.desc.Format = DXGI_FORMAT_R32G8X24_TYPELESS;
    f.sceneDepthA.desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;  // no DEPTH_STENCIL
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_ERR_BIND);
    f.sceneDepthA.desc.BindFlags = D3D11_BIND_DEPTH_STENCIL;  // no SHADER_RESOURCE
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_ERR_BIND);
    f.sceneDepthA.desc.BindFlags = D3D11_BIND_DEPTH_STENCIL | D3D11_BIND_SHADER_RESOURCE;
    f.sceneDepthA.desc.ArraySize = 2;
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_ERR_BIND);
    f.sceneDepthA.desc.ArraySize = 1;
    CHECK(f.sceneDepthA.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1);
    CHECK(a.stats().sceneDepthState == D3_SCENE_DEPTH_REJECTED);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    idle(a);
}

// The view (and its texture reference) is released on detach, on D3_ReleaseAll
// through another image's bind, and on device loss: zero references after each.
void scene_depth_view_released_on_detach_and_releaseall_and_device_loss() {
    {   // Detach.
        auto f = fixture->make();
        uint64_t token = 0;
        CHECK(bind(a, f, token) == D3_OK);
        CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_OK);
        CHECK(f.sceneDepthA.count.refs == 2 && f.pipeline[kFakeSRV].count.refs == 2);
        CHECK(a.stats().sceneDepthState == D3_SCENE_DEPTH_VALID && f.created[kFakeSRV] == 1);
        CHECK(a.Detach(token) == D3_OK);
        CHECK(f.sceneDepthA.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1);
        CHECK(f.balanced());
        idle(a);
    }
    {   // Another image's bind releases this one (D3_ReleaseAll's path).
        auto f = fixture->make();
        uint64_t token = 0, second = 0;
        CHECK(bind(a, f, token) == D3_OK);
        CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_OK);
        CHECK(bind(b, f, second) == D3_OK);
        CHECK(f.sceneDepthA.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1);  // b holds the binding refs
        CHECK(b.Detach(second) == D3_OK && f.balanced());
        idle(a);
    }
    {   // Device loss.
        auto f = fixture->make();
        uint64_t token = 0;
        CHECK(bind(a, f, token) == D3_OK);
        CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_OK);
        f.removed = DXGI_ERROR_DEVICE_REMOVED;
        CHECK(a.DrawNow(token) == D3_ERR_DEVICE_LOST);
        CHECK(f.sceneDepthA.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1 && f.balanced());
        idle(a);
    }
}

// A new pointer releases the old view; the same pointer validates once; 0 clears.
void scene_depth_pointer_change_releases_old() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    f.sceneDepthB.desc.Width = f.sceneDepthB.desc.Height = 160;  // a different size, still in band terms
    const unsigned changes0 = a.stats().sceneDepthChanges;  // a lifetime counter, so count deltas
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_OK);
    CHECK(a.stats().sceneDepthChanges == changes0 + 1 && f.created[kFakeSRV] == 1);
    const unsigned comCalls = f.calls;
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_OK);  // cached: no revalidation
    CHECK(f.calls == comCalls && f.created[kFakeSRV] == 1 && a.stats().sceneDepthChanges == changes0 + 1);
    CHECK(a.SetSceneDepth(&f.sceneDepthB.iface, token) == D3_OK);  // new pointer: old released
    CHECK(a.stats().sceneDepthChanges == changes0 + 2 && f.created[kFakeSRV] == 2);
    CHECK(f.sceneDepthA.count.refs == 1 && f.sceneDepthB.count.refs == 2);
    auto s = a.stats();
    CHECK(s.sceneDepthW == 160 && s.sceneDepthH == 160 && s.sceneDepthState == D3_SCENE_DEPTH_VALID);
    CHECK(a.SetSceneDepth(nullptr, token) == D3_OK);  // clear
    CHECK(f.sceneDepthB.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1);
    s = a.stats();
    CHECK(s.sceneDepthState == D3_SCENE_DEPTH_NONE && s.sceneDepthW == 0 && s.sceneDepthChanges == changes0 + 3);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    idle(a);
}

void set_scene_depth_wrong_thread_state() {
    auto f = fixture->make();
    uint64_t token = 0, stale = 0;
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, 0) == D3_ERR_STATE);  // not bound
    CHECK(bind(a, f, token) == D3_OK);
    CHECK(bind(a, f, stale) == D3_OK);  // the rebind retires the first token
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_ERR_ARGS);  // stale token
    CHECK(std::strstr(a.LastError(), "stale token") != nullptr);
    CHECK(f.sceneDepthA.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1);  // nothing held mid-binding
    // The wrong thread is counted with the other exports (wrong_thread_returns_state).
    CHECK(a.Detach(stale) == D3_OK);
    idle(a);
}

// A failed view creation is D3_ERR_RESOURCE, the cache is cleared and the
// texture is not held; the next attempt succeeds.
void set_scene_depth_view_creation_failure() {
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    f.srvResult = E_OUTOFMEMORY;
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_ERR_RESOURCE);
    CHECK(std::strstr(a.LastError(), "scene_depth:") != nullptr);
    CHECK(f.sceneDepthA.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1);  // nothing held mid-binding
    CHECK(a.stats().sceneDepthState == D3_SCENE_DEPTH_REJECTED);
    f.srvResult = S_OK;
    CHECK(a.SetSceneDepth(&f.sceneDepthA.iface, token) == D3_OK);
    CHECK(a.stats().sceneDepthState == D3_SCENE_DEPTH_VALID && f.sceneDepthA.count.refs == 2);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    idle(a);
}

// Mirror of the DLL's D3DebugDesc; draw3d.h stays the release ABI.
struct DbgDesc {
    uint32_t size, width, height, mips, arraySize, format, samples, quality, usage, bindFlags, cpuFlags, miscFlags,
        srvFormat, srvResult;
};
static_assert(sizeof(DbgDesc) == 56);

#define DBG(op, arg, io) debugTexture(op, reinterpret_cast<uint64_t>(arg), io, uint32_t(sizeof(*io)))

// The held texture's reference and every debug object are released on hide, on a new op 2, on Detach, on
// D3_ReleaseAll (through another image's bind), on device loss and on a rebind: zero references after each.
void debug_hold_released_on_hide_detach_releaseall_device_loss_rebind() {
    if (!debugTexture) {
        SKIP("D3_DebugTexture (release DLL)");
        return;
    }
    // While the binding is live, colour/depth/rtv/dsv hold references by design; the hold must leave
    // only the frame constants' buffer reference (the binding's own, never the hold's two).
    const auto holdReleased = [](Fake &f) {
        return f.sceneDepthA.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1 &&
            f.pipeline[kFakeBuffer].count.refs == 2;
    };
    // After full teardown: every counted object back to its baseline.
    const auto holdGone = [](Fake &f) {
        return f.sceneDepthA.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1 &&
            f.pipeline[kFakeBuffer].count.refs == 1 && f.balanced();
    };
    {   // hide (op 2 with arg 0), and a new op 2 replacing the hold.
        auto f = fixture->make();
        uint64_t token = 0;
        CHECK(bind(a, f, token) == D3_OK);
        DbgDesc io[2];
        CHECK(DBG(2, &f.sceneDepthA.iface, io) == D3_OK);
        CHECK(io[0].size == 56 && io[0].srvResult == 0);
        CHECK(f.sceneDepthA.count.refs == 2 && f.pipeline[kFakeSRV].count.refs == 2);
        CHECK(DBG(2, &f.sceneDepthB.iface, &io[1]) == D3_OK);  // a new hold releases the old one
        CHECK(f.sceneDepthA.count.refs == 1 && f.sceneDepthB.count.refs == 2);
        CHECK(DBG(2, nullptr, &io) == D3_OK);  // hide
        CHECK(holdReleased(f));
        CHECK(a.Detach(token) == D3_OK && holdGone(f));
        idle(a);
    }
    {   // D3_ReleaseAll through another image's bind.
        auto f = fixture->make();
        uint64_t token = 0, second = 0;
        CHECK(bind(a, f, token) == D3_OK);
        DbgDesc io;
        CHECK(DBG(2, &f.sceneDepthA.iface, &io) == D3_OK);
        CHECK(f.sceneDepthA.count.refs == 2);
        CHECK(bind(b, f, second) == D3_OK);  // releases every image's binding-held object
        CHECK(f.sceneDepthA.count.refs == 1 && f.pipeline[kFakeSRV].count.refs == 1);
        CHECK(b.Detach(second) == D3_OK && holdGone(f));
        idle(a);
    }
    {   // Device loss.
        auto f = fixture->make();
        uint64_t token = 0;
        CHECK(bind(a, f, token) == D3_OK);
        DbgDesc io;
        CHECK(DBG(2, &f.sceneDepthA.iface, &io) == D3_OK);
        f.removed = DXGI_ERROR_DEVICE_REMOVED;
        CHECK(a.DrawNow(token) == D3_ERR_DEVICE_LOST);
        CHECK(holdGone(f));
        idle(a);
    }
    {   // A rebind of the same image.
        auto f = fixture->make();
        uint64_t token = 0, again = 0;
        CHECK(bind(a, f, token) == D3_OK);
        DbgDesc io;
        CHECK(DBG(2, &f.sceneDepthA.iface, &io) == D3_OK);
        CHECK(bind(a, f, again) == D3_OK);
        CHECK(holdReleased(f));
        CHECK(a.Detach(again) == D3_OK && holdGone(f));
        idle(a);
    }
}

// M1: sample counts outside {1,2,4,8} have no compiled views. The hold succeeds but reports no
// usable view (DXGI_ERROR_UNSUPPORTED, no SRV created), and a sample request is rejected with a
// named error before the invalid MS-to-1x staging copy could run.
void debug_unsupported_sample_count() {
    if (!debugTexture) {
        SKIP("D3_DebugTexture (release DLL)");
        return;
    }
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    f.sceneDepthA.desc.SampleDesc.Count = 16;  // beyond the kDebugSampleCounts ladder
    f.sceneDepthA.desc.SampleDesc.Quality = 0;
    DbgDesc io;
    const unsigned srvRefsBefore = f.pipeline[kFakeSRV].count.refs;
    CHECK(debugTexture(2, reinterpret_cast<uint64_t>(&f.sceneDepthA.iface), &io, sizeof(io)) == D3_OK);
    CHECK(io.srvResult == static_cast<uint32_t>(DXGI_ERROR_UNSUPPORTED));
    CHECK(f.pipeline[kFakeSRV].count.refs == srvRefsBefore);  // no view created for this count
    uint32_t request[4] = {1, 0, 8, 8};
    CHECK(debugTexture(4, 0, request, sizeof(request)) == D3_ERR_ARGS);
    CHECK(std::strstr(a.LastError(), "unsupported sample count") != nullptr);
    CHECK(debugTexture(2, 0, &io, sizeof(io)) == D3_OK);  // hide still releases the hold
    CHECK(a.Detach(token) == D3_OK);
    idle(a);
}

struct DebugThreadArgs {
    const Fake *f;
    int wrongResults;
};

DWORD WINAPI debug_other_thread(void *ptr) {
    auto *args = static_cast<DebugThreadArgs *>(ptr);
    DbgDesc io;
    return !(debugTexture(2, reinterpret_cast<uint64_t>(&args->f->sceneDepthA.iface), &io, sizeof(io)) ==
             D3_ERR_STATE);
}

// Ops need the binding (D3_ERR_STATE) and the owner thread; the structural checks run before any COM call.
void debug_wrong_thread_state() {
    if (!debugTexture) {
        SKIP("D3_DebugTexture (release DLL)");
        return;
    }
    auto f = fixture->make();
    DbgDesc io;
    // Not bound: every op is D3_ERR_STATE and no COM call happens.
    const unsigned calls0 = f.calls;
    CHECK(DBG(1, &f.sceneDepthA.iface, &io) == D3_ERR_STATE);
    CHECK(DBG(2, &f.sceneDepthA.iface, &io) == D3_ERR_STATE);
    CHECK(DBG(3, nullptr, &io) == D3_ERR_STATE);
    CHECK(f.calls == calls0);
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    // The wrong thread is refused and counted.
    const LONG wrong0 = a.stats().wrongThreadCalls;
    DebugThreadArgs args{&f, 0};
    HANDLE thread = CreateThread(nullptr, 0, debug_other_thread, &args, 0, nullptr);
    if (WaitForSingleObject(thread, 5000) != WAIT_OBJECT_0) CHECK(false && "thread join");

    CloseHandle(thread);
    CHECK(a.stats().wrongThreadCalls == wrong0 + 1);
    CHECK(f.sceneDepthA.count.refs == 1);  // nothing held by the refused call
    // Bad shape: io and bytes are checked (D3_ERR_ARGS) with a debug-tagged detail.
    CHECK(debugTexture(2, reinterpret_cast<uint64_t>(&f.sceneDepthA.iface), nullptr, sizeof(io)) == D3_ERR_ARGS);
    CHECK(std::strstr(a.LastError(), "debug:") != nullptr);
    CHECK(DBG(2, nullptr, &io) == D3_OK);  // hide leaves nothing
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    idle(a);
}

// The describe/hold validation reuses D3_SetSceneDepth's checks: a null vtable slot fails D3_ERR_BIND
// before any COM call, and the error is debug-tagged.
void debug_validation_before_com() {
    if (!debugTexture) {
        SKIP("D3_DebugTexture (release DLL)");
        return;
    }
    auto f = fixture->make();
    uint64_t token = 0;
    CHECK(bind(a, f, token) == D3_OK);
    struct Nod { void *vtable; } nod{nullptr};
    const unsigned calls0 = f.calls;
    DbgDesc io;
    CHECK(DBG(1, &nod, &io) == D3_ERR_BIND);
    CHECK(std::strstr(a.LastError(), "debug:") != nullptr);
    CHECK(DBG(2, &nod, &io) == D3_ERR_BIND);
    CHECK(f.calls == calls0);  // not one COM call before the structural checks pass
    CHECK(f.sceneDepthA.count.refs == 1);
    // A non-texture COM object of the device's runtime fails at QueryInterface.
    CHECK(DBG(2, &f.ctx.iface, &io) == D3_ERR_BIND);
    CHECK(std::strstr(a.LastError(), "debug:") != nullptr);
    CHECK(DBG(2, nullptr, &io) == D3_OK);
    CHECK(a.Detach(token) == D3_OK && f.balanced());
    idle(a);
}

}  // namespace

int main(int argc, char **argv) {
    REQUIRE(argc == 4);
    dllPath = argv[1];
    {
        const char *slash = std::strrchr(argv[1], '\\');
        const char *slash2 = std::strrchr(argv[1], '/');
        if (!slash || (slash2 && slash2 > slash)) slash = slash2;
        std::snprintf(dllBase, sizeof(dllBase), "%s", (slash ? slash + 1 : argv[1]));
    }
    REQUIRE(a.open(argv[1]));
    // T18: optional in a release DLL; the DEV DLL exports it (loadcheck owns the oracle split).
    debugTexture = reinterpret_cast<DebugTextureFn>(GetProcAddress(a.module, "D3_DebugTexture"));
    if (!debugTexture) std::printf("D3_DebugTexture: not exported (release DLL); the debug scenarios skip\n");
    REQUIRE(a.AbiVersion() == D3_ABI_VERSION);
    REQUIRE(a.Detach(0) == D3_OK);
    REQUIRE(a.binding().state == D3_FRESH);
    D3Image entry{};
    REQUIRE(a.Images(&entry, sizeof(entry)) == 0);
    char other[MAX_PATH];
    std::snprintf(other, sizeof(other), "build\\generation-%lu.dll", GetCurrentProcessId());
    REQUIRE(CopyFileA(argv[1], other, FALSE));
    REQUIRE(b.open(other) && a.module != b.module);
    const Fixture runtimes(argv[2], argv[3]);
    fixture = &runtimes;
    run("bind_detach_zero_refs", bind_detach_zero_refs);
    run("releaseall_from_unbound_image_releases_bound", releaseall_from_unbound_image_releases_bound);
    run("bind_creates_pipelines", bind_creates_pipelines);
    // Before image b's first successful bind: it must still be fresh.
    run("shader_failure_bind_holds_nothing", shader_failure_bind_holds_nothing);
    run("nth_creation_failure_holds_nothing", nth_creation_failure_holds_nothing);
    run("second_image_bind_releases_first", second_image_bind_releases_first);
    run("failed_bind_holds_nothing", failed_bind_holds_nothing);
    run("device_lost_releases", device_lost_releases);
    run("wrong_thread_returns_state", wrong_thread_returns_state);
    run("unknown_registry_version_returns_registry", unknown_registry_version_returns_registry);
    run("stale_token_args", stale_token_args);
    run("present_nesting_diagnostic", present_nesting_diagnostic);
    run("copy_bytes_checks", copy_bytes_checks);
    {
        char third[MAX_PATH];
        std::snprintf(third, sizeof(third), "build\\unloaded-%lu.dll", GetCurrentProcessId());
        unloadPath = CopyFileA(argv[1], third, FALSE) ? third : nullptr;
        run("releaseall_skips_freed_regions", releaseall_skips_freed_regions);
        if (unloadPath) DeleteFileA(unloadPath);
    }
    run("options_and_output_bounds", options_and_output_bounds);
    run("releaseall_skips_stale_entry", releaseall_skips_stale_entry);
    run("lock_timeout_does_not_block_teardown", lock_timeout_does_not_block_teardown);
    run("bind_uses_swapchain_desc_without_getbuffer", bind_uses_swapchain_desc_without_getbuffer);
    run("set_scene_depth_checks_before_com", set_scene_depth_checks_before_com);
    run("scene_depth_wrong_device", scene_depth_wrong_device);
    run("scene_depth_view_released_on_detach_and_releaseall_and_device_loss",
        scene_depth_view_released_on_detach_and_releaseall_and_device_loss);
    run("scene_depth_pointer_change_releases_old", scene_depth_pointer_change_releases_old);
    run("set_scene_depth_wrong_thread_state", set_scene_depth_wrong_thread_state);
    run("set_scene_depth_view_creation_failure", set_scene_depth_view_creation_failure);
    run("debug_hold_released_on_hide_detach_releaseall_device_loss_rebind",
        debug_hold_released_on_hide_detach_releaseall_device_loss_rebind);
    run("debug_unsupported_sample_count", debug_unsupported_sample_count);
    run("debug_wrong_thread_state", debug_wrong_thread_state);
    run("debug_validation_before_com", debug_validation_before_com);
    CHECK(a.ReleaseAll() == D3_OK);
    return report();
}
