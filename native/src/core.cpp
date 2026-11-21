#include "internal.h"
#include "pass.h"
#include "test_seams.h"
#ifdef DRAW3D_DEBUG_TEXTURES
#include "debug_textures.h"
#endif
#include <cstdio>
#include <cstring>

namespace draw3d {
namespace {
// No constructors/destructors at image load/unload. In particular, nothing
// releases COM under the loader lock; all COM ownership ends synchronously.
struct ImageState {
    HMODULE pin{};
    D3Image *entry{};
    volatile LONG ownerThread{}, wrongThreadCalls{}, inApi{};
    uint64_t lastToken{};
    ID3D11Device *device{};
    ID3D11DeviceContext *ctx{};
    IDXGISwapChain *swapchain{};
    uint32_t requestedMsaa = 4;
    bool statsEnabled = true;
    bool diagPresent = false;      // D3_DIAG_PRESENT: run the G0 nesting check once per binding
    bool diagDone = false;
    D3Stats stats{};
    char error[160]{};
};
ImageState g{};

bool check_thread() {
    const LONG thread = static_cast<LONG>(GetCurrentThreadId());
    const LONG first = InterlockedCompareExchange(&g.ownerThread, thread, 0);
    if (!first || first == thread) return true;
    InterlockedIncrement(&g.wrongThreadCalls);
    return false;
}
class ApiGuard {
    bool entered_ = false;
public:
    ApiGuard() {
        if (!check_thread()) return;
        const LONG entrants = InterlockedIncrement(&g.inApi);
        if (entrants == 1) {
            entered_ = true;
            g.error[0] = '\0';
        } else {
            InterlockedDecrement(&g.inApi);
        }
    }
    ~ApiGuard() { if (entered_) InterlockedDecrement(&g.inApi); }
    explicit operator bool() const { return entered_; }
    ApiGuard(const ApiGuard &) = delete;
    ApiGuard &operator=(const ApiGuard &) = delete;
};

template <typename T> void release(T *&p) { Com<T> owner(p); p = nullptr; }

void release_binding() {
    // Every unbind path (detach, rebind, device loss) clears the slot and seq.
    packet_reset();
    if (!g.device) return;
    pass_release();
    release(g.swapchain);
    release(g.ctx);
    release(g.device);
    g.stats.msaa = g.stats.overlayW = g.stats.overlayH = g.stats.backbufferFormat = 0;
    // The scene-depth view went with the pass; its per-binding stats follow (the
    // world counters are lifetime counts, like framesDrawn).
    g.stats.sceneDepthState = g.stats.sceneDepthW = g.stats.sceneDepthH = 0;
    g.stats.sceneDepthFormat = g.stats.sceneDepthSamples = 0;
    // The G0 diagnostic belongs to this binding: unknown until the next binding's first draw.
    g.stats.presentNested = D3_NESTED_UNKNOWN;
    g.stats.drawThreadId = 0;
    g.diagDone = false;
    registry_mark_idle(g.entry);
}

int32_t __cdecl release_registered(uint32_t registryVersion) {
    if (registryVersion != D3_REGISTRY_VERSION) return D3_ERR_REGISTRY;
    // This internal thunk also runs for this image, while its export guard
    // is held. Foreign images use the same callback thread by contract.
    if (!check_thread()) return D3_ERR_STATE;
    // Count the thunk in flight without the public guard's nested-call refusal
    // or error reset. This also rejects reentrant public calls during Release.
    InterlockedIncrement(&g.inApi);
    release_binding();
    InterlockedDecrement(&g.inApi);
    return D3_OK;
}

uint32_t state() { return g.device ? D3_BOUND : g.pin ? D3_IDLE : D3_FRESH; }

int32_t validate_bound(uint64_t token) {
    if (!g.device) return fail(D3_ERR_STATE, "not bound");
    if (token != g.lastToken) return fail(D3_ERR_ARGS, "stale token");
    return D3_OK;
}

template <typename T> int32_t write_record(void *out, uint32_t capacity, const T &record) {
    if (capacity < sizeof(T) || !writable(out, sizeof(T)))
        return fail(D3_ERR_ARGS, "output buffer too small or not writable");
    std::memcpy(out, &record, sizeof(T));
    return sizeof(T);
}
}  // namespace

int32_t fail(int32_t code, const char *detail) {
    std::snprintf(g.error, sizeof(g.error), "%s", detail);
    return code;
}
int32_t resource_failure(const char *step, HRESULT hr) {
    std::snprintf(g.error, sizeof(g.error), "%s (0x%08lx)", step, static_cast<unsigned long>(hr));
    return D3_ERR_RESOURCE;
}
}  // namespace draw3d

using namespace draw3d;

BOOL WINAPI DllMain(HINSTANCE image, DWORD reason, LPVOID reserved) {
    if (reason == DLL_PROCESS_ATTACH) DisableThreadLibraryCalls(image);
    if (reason == DLL_PROCESS_DETACH && !reserved) registry_unmap();
    return TRUE;
}

uint32_t __cdecl D3_AbiVersion() {
    ApiGuard api;
    return api ? D3_ABI_VERSION : static_cast<uint32_t>(D3_ERR_STATE);
}
int32_t __cdecl D3_ReleaseAll() {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    auto *registry = registry_open();
    RegistryOperation operation(registry);
    if (!operation) return fail(D3_ERR_REGISTRY, "image registry unavailable or busy");
    return registry_release_all(*registry);
}
int32_t __cdecl D3_Bind(void *device, void *ctx, void *swapchain, uint32_t flags, void *outToken) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    auto *registry = registry_open();
    RegistryOperation operation(registry);
    // Even when the table can't be used, an unsuccessful rebind must not
    // leave this image holding the previous binding.
    if (!operation) {
        release_binding();
        return fail(D3_ERR_REGISTRY, "image registry unavailable or busy");
    }
    const int32_t released = registry_release_all(*registry);
    if (released != D3_OK) {
        release_binding();
        return released;
    }
    if (flags || !writable(outToken, sizeof(uint64_t))) return fail(D3_ERR_ARGS, "flags or token output");
    PreparedBinding binding;
    int32_t rc = prepare_binding(device, ctx, swapchain, g.requestedMsaa, binding);
    if (rc != D3_OK) return rc;
    rc = registry_register_bound(*registry, g.pin, g.entry, release_registered, g.lastToken);
    if (rc != D3_OK) return rc;
    g.device = binding.device.take();
    g.ctx = binding.ctx.take();
    g.swapchain = binding.swapchain.take();
    g.stats.msaa = binding.overlay.msaa;
    g.stats.overlayW = binding.overlay.width;
    g.stats.overlayH = binding.overlay.height;
    g.stats.backbufferFormat = binding.format;
    pass_adopt(binding.overlay, binding.pipelines);
    ++g.stats.binds;
    std::memcpy(outToken, &g.lastToken, sizeof(g.lastToken));
    return D3_OK;
}
int32_t __cdecl D3_BindingInfo(void *out, uint32_t capacity) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    const D3BindingInfo info{state(), reinterpret_cast<uint64_t>(g.device),
        reinterpret_cast<uint64_t>(g.ctx), reinterpret_cast<uint64_t>(g.swapchain),
        g.device ? g.lastToken : 0};
    return write_record(out, capacity, info);
}
int32_t __cdecl D3_Detach(uint64_t token) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    if (!g.device && !token) return D3_OK;
    if (token != g.lastToken) return fail(D3_ERR_ARGS, "stale token");
    release_binding();
    return D3_OK;
}
int32_t __cdecl D3_CopyBytes(void *dst, const void *src, uint32_t bytes) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    if (bytes == 0) return D3_OK;
    if (bytes > D3_PACKET_MAX_BYTES) return fail(D3_ERR_ARGS, "copy larger than the packet limit");
    if (!readable(src, bytes)) return fail(D3_ERR_ARGS, "copy source not readable");
    if (!writable(dst, bytes)) return fail(D3_ERR_ARGS, "copy destination not writable");
    std::memmove(dst, src, bytes);
    return D3_OK;
}
int32_t __cdecl D3_SubmitFrame(const void *packet, uint32_t bytes, uint64_t token) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    const int32_t rc = validate_bound(token);
    return rc != D3_OK ? rc : packet_submit(packet, bytes, readable, g.stats, g.error, sizeof(g.error));
}
namespace draw3d {
namespace {
int32_t device_lost() {
    ++g.stats.deviceLost;
    release_binding();
    return fail(D3_ERR_DEVICE_LOST, "device_lost");
}
// One draw opportunity (spec 02 § Pass order, § Frame freshness). `target`
// replaces the swapchain's buffer 0 only in the render test host.
int32_t draw_now(uint64_t token, ID3D11Texture2D *target) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    const int32_t rc = validate_bound(token);
    if (rc != D3_OK) return rc;
    if (g.device->GetDeviceRemovedReason() != S_OK) return device_lost();
    if (g.diagPresent && !g.diagDone) {
        g.diagDone = true;
        g.stats.drawThreadId = GetCurrentThreadId();
        g.stats.presentNested = present_nesting(g.swapchain, g.stats.drawThreadId);
    }
    ++g.stats.drawOpportunities;
    const PendingFrame *frame = nullptr;
    const bool claimed = packet_claim(&frame) && frame;
#ifdef DRAW3D_DEBUG_TEXTURES
    // Spec 09 § show (the pass order's DEV exception): while a preview is on, the draw runs without a
    // claimable packet too; marks still come only from a packet claimed this frame.
    if (!claimed && !debug_fullscreen_on() && !debug_inset_on()) {
        ++g.stats.missedOpportunities;
        return D3_OK;
    }
#else
    if (!claimed) {
        ++g.stats.missedOpportunities;
        return D3_OK;
    }
#endif
    LARGE_INTEGER start{}, end{}, frequency{};
    if (g.statsEnabled) QueryPerformanceCounter(&start);
    const PassInput in{g.device, g.ctx, g.swapchain, target, g.requestedMsaa, g.statsEnabled};
    bool composited = false;
    const int32_t drawn = pass_draw(in, frame, g.stats, composited);
    if (drawn == D3_ERR_DEVICE_LOST || g.device->GetDeviceRemovedReason() != S_OK) return device_lost();
    if (composited) ++g.stats.framesDrawn;
    if (g.statsEnabled && QueryPerformanceCounter(&end) && QueryPerformanceFrequency(&frequency) &&
        frequency.QuadPart)
        g.stats.cpuUsLast = float(double(end.QuadPart - start.QuadPart) * 1e6 / double(frequency.QuadPart));
    return drawn;
}
}  // namespace
#ifdef DRAW3D_TEST_SEAMS
int32_t test_draw_to(uint64_t token, ID3D11Texture2D *target) { return draw_now(token, target); }
#endif
}  // namespace draw3d

int32_t __cdecl D3_DrawNow(uint64_t token) { return draw_now(token, nullptr); }
// 1.1 (R77/R78): only when bound, with the current token, on the owner thread, immediately before
// D3_DrawNow (spec 02 § World layer, Sampling; spec 03 § D3_SetSceneDepth).
int32_t __cdecl D3_SetSceneDepth(void *texture, uint64_t token) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    const int32_t rc = validate_bound(token);
    return rc != D3_OK ? rc : pass_set_scene_depth(g.device, texture, g.stats);
}
int32_t __cdecl D3_SetOptions(uint32_t key, float value) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    switch (key) {
    case D3_MSAA:
        if (value == 1.f || value == 4.f) { g.requestedMsaa = static_cast<uint32_t>(value); return D3_OK; }
        break;
    case D3_STATS_ENABLED:
        if (value == 0.f || value == 1.f) { g.statsEnabled = value == 1.f; return D3_OK; }
        break;
    case D3_DIAG_PRESENT:
        if (value == 0.f || value == 1.f) { g.diagPresent = value == 1.f; g.diagDone = false; return D3_OK; }
        break;
    }
    return fail(D3_ERR_ARGS, "invalid option or value");
}
int32_t __cdecl D3_Stats(void *out, uint32_t capacity) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    D3Stats stats = g.stats;
    // Size-prefixed: a 1.0 reader passing 92 bytes gets the 1.0 fields (size 92);
    // 100 bytes adds the G0 pair; 132 or more the 1.1 world-layer fields too.
    const uint32_t bytes = capacity >= D3_STATS_SIZE_V1_1 ? D3_STATS_SIZE_V1_1
        : capacity >= D3_STATS_SIZE_G0 ? D3_STATS_SIZE_G0 : D3_STATS_SIZE_V1_0;
    stats.size = bytes;
    stats.abiVersion = D3_ABI_VERSION;
    stats.state = state();
    stats.wrongThreadCalls = static_cast<uint32_t>(InterlockedCompareExchange(&g.wrongThreadCalls, 0, 0));
    stats.pinned = g.pin != nullptr;
    if (capacity < bytes || !writable(out, bytes)) return fail(D3_ERR_ARGS, "output buffer too small or not writable");
    std::memcpy(out, &stats, bytes);
    return static_cast<int32_t>(bytes);
}
int32_t __cdecl D3_Images(void *out, uint32_t capacity) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    auto *registry = registry_open();
    if (!registry) return fail(D3_ERR_REGISTRY, "image registry unavailable");
    return registry_images(*registry, out, capacity);
}
const char *__cdecl D3_LastError() {
    return check_thread() ? g.error : nullptr;
}

// DEV only (spec 09): the debug-texture export exists in a DRAW3D_DEBUG_TEXTURES build and nowhere else;
// the release oracle must not list it.
#ifdef DRAW3D_DEBUG_TEXTURES
extern "C" __declspec(dllexport) int32_t __cdecl D3_DebugTexture(uint32_t op, uint64_t arg, void *io,
                                                                 uint32_t bytes) {
    ApiGuard api;
    if (!api) return D3_ERR_STATE;
    if (!g.device) return fail(D3_ERR_STATE, "debug: not bound");
    return debug_call(g.device, g.ctx, op, arg, io, bytes);
}
#endif
