// Frame freshness, resize, MSAA fallback and format handling (spec 02 § Frame
// freshness, § Device loss, resize, and failures; § Colour and the composite).
#include "render_harness.h"

namespace rt {
namespace {
const uint8_t kWhite[3] = {255, 255, 255};

Packet box(unsigned size = kSize) {
    Packet p(size, size);
    const float q = float(size) / 4.f;
    p.solid_rect(q, q, 3.f * q, 3.f * q, 10.f, kWhite);
    return p;
}
unsigned covered(const Target &t, const Target &before) {
    unsigned n = 0;
    for (unsigned y = 0; y < t.h; ++y)
        for (unsigned x = 0; x < t.w; ++x) n += t.covered(x, y, before);
    return n;
}

void one_shot_claim() {
    Target t, before;
    REQUIRE_VOID(t.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    t.clear(0.f, 0.f, 0.f, 1.f);
    REQUIRE_VOID(read_texture(t.tex, before));
    const D3Stats s0 = stats();
    CHECKF(submit(box()) == D3_OK, "submit");
    CHECKF(draw(t) == D3_OK && t.read(), "first draw");
    const unsigned first = covered(t, before);
    CHECKF(first > 3000, "first draw covers the box: %u px", first);
    t.clear(0.f, 0.f, 0.f, 1.f);
    CHECKF(draw(t) == D3_OK && t.read(), "second draw");
    CHECKF(covered(t, before) == 0, "second DrawNow without a submit draws nothing: %u px", covered(t, before));
    const D3Stats s1 = stats();
    CHECKF(s1.drawOpportunities == s0.drawOpportunities + 2, "two opportunities: %u -> %u", s0.drawOpportunities,
           s1.drawOpportunities);
    CHECKF(s1.framesDrawn == s0.framesDrawn + 1, "one frame drawn: %u -> %u", s0.framesDrawn, s1.framesDrawn);
    CHECKF(s1.missedOpportunities == s0.missedOpportunities + 1, "one missed: %u -> %u", s0.missedOpportunities,
           s1.missedOpportunities);
    // Only the newest of two submits is drawn; an empty packet draws nothing.
    Packet left(kSize, kSize), empty(kSize, kSize);
    left.solid_rect(0, 0, 32, 128, 10.f, kWhite);
    CHECKF(submit(left) == D3_OK && submit(box()) == D3_OK, "two submits");
    CHECKF(draw(t) == D3_OK && t.read(), "draw newest");
    CHECKF(!t.covered(8, 64, before) && t.covered(64, 64, before), "newest packet wins");
    t.clear(0.f, 0.f, 0.f, 1.f);
    CHECKF(submit(box()) == D3_OK && submit(empty) == D3_OK, "geometry then a clear");
    CHECKF(draw(t) == D3_OK && t.read() && covered(t, before) == 0, "a newer empty packet supersedes geometry");
    CHECKF(stats().framesDrawn == s1.framesDrawn + 1, "an empty packet is not a drawn frame");
}

void resize_recreates_overlay() {
    const D3Stats s0 = stats();
    Target big;
    REQUIRE_VOID(big.create(200, 150, DXGI_FORMAT_R8G8B8A8_UNORM));
    big.clear(0.f, 0.f, 0.f, 1.f);
    Packet p(200, 150);
    p.solid_rect(150, 100, 190, 140, 10.f, kWhite);  // outside the old 128×128 overlay
    CHECKF(submit(p) == D3_OK && draw(big) == D3_OK && big.read(), "draw into a larger backbuffer");
    CHECKF(big.code(170, 120, 0) == 255, "drawn beyond the old overlay size: %u", big.code(170, 120, 0));
    const D3Stats s1 = stats();
    CHECKF(s1.overlayW == 200 && s1.overlayH == 150, "overlay %ux%u", s1.overlayW, s1.overlayH);
    CHECKF(s1.resizes == s0.resizes + 1, "one recreation: %u -> %u", s0.resizes, s1.resizes);
    CHECKF(submit(p) == D3_OK && draw(big) == D3_OK, "same size again");
    CHECKF(stats().resizes == s1.resizes, "no recreation without a change");
    Target back;
    REQUIRE_VOID(back.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    CHECKF(submit(box()) == D3_OK && draw(back) == D3_OK, "back to the swapchain size");
    CHECKF(stats().overlayW == kSize && stats().resizes == s1.resizes + 1, "recreated again");
}

void msaa_fallback_1x() {
    // With MSAA 1 requested, the overlay is 1× and composites without a resolve.
    CHECKF(D3_SetOptions(D3_MSAA, 1.f) == D3_OK, "SetOptions MSAA 1");
    CHECKF(rebind() == D3_OK, "rebind at 1×");
    CHECKF(stats().msaa == 1, "msaa %u", stats().msaa);
    Target t, before;
    REQUIRE_VOID(t.create(kSize, kSize, DXGI_FORMAT_R16G16B16A16_FLOAT));
    t.clear(0.f, 0.f, 0.f, 1.f);
    REQUIRE_VOID(read_texture(t.tex, before));
    Packet p = box();
    const uint8_t half[4] = {0, 0, 128, 128};
    p.trans_rect(16, 16, 112, 40, 5.f, half, 0);
    CHECKF(submit(p) == D3_OK && draw(t) == D3_OK && t.read(), "draw at 1×");
    expect_channel(t, 64, 64, 0, 1.f, 1, __LINE__, "1× solid");
    expect_channel(t, 64, 28, 2, 128 / 255.f, 1, __LINE__, "1× translucent");
    // Below the translucent band (y 16..40) the solid box's edges are hard at
    // 1×: every red value is 0 or 1.
    unsigned partial = 0;
    for (unsigned y = 44; y < kSize; ++y)
        for (unsigned x = 0; x < kSize; ++x) {
            const float v = t.value(x, y, 0);
            partial += v > 0.02f && v < 0.98f;
        }
    CHECKF(partial == 0, "no partially covered edge texels at 1×: %u", partial);
    write_png("msaa_fallback_1x.png", t);
    CHECKF(D3_SetOptions(D3_MSAA, 4.f) == D3_OK && rebind() == D3_OK, "rebind at 4×");
    std::printf("  msaa after rebind: %u\n", stats().msaa);
    // At 4× (when supported), the same edge shows coverage-weighted texels.
    if (stats().msaa == 4) {
        Packet slant(kSize, kSize);
        slant.solid_tri(slant.at(10, 10, 10), slant.at(118, 30, 10), slant.at(10, 118, 10), kWhite, {0, 0, 0});
        t.clear(0.f, 0.f, 0.f, 1.f);
        CHECKF(submit(slant) == D3_OK && draw(t) == D3_OK && t.read(), "draw at 4×");
        unsigned soft = 0;
        for (unsigned y = 0; y < kSize; ++y)
            for (unsigned x = 0; x < kSize; ++x) {
                const float v = t.value(x, y, 0);
                soft += v > 0.02f && v < 0.98f;
            }
        CHECKF(soft > 20, "4× resolves partially covered edge texels: %u", soft);
    }
}

void unknown_format_skips() {
    Target t, before;
    REQUIRE_VOID(t.create(kSize, kSize, DXGI_FORMAT_R16G16B16A16_UNORM));
    t.clear(0.2f, 0.2f, 0.2f, 1.f);
    REQUIRE_VOID(read_texture(t.tex, before));
    const D3Stats s0 = stats();
    CHECKF(submit(box()) == D3_OK, "submit");
    const int32_t rc = draw(t);
    const char *reason = D3_LastError();
    CHECKF(rc == D3_OK, "an unlisted format does not fail the call: %d", rc);
    char want[32];
    std::snprintf(want, sizeof(want), "bad_format:%u", unsigned(DXGI_FORMAT_R16G16B16A16_UNORM));
    CHECKF(reason && std::strcmp(reason, want) == 0, "reason %s, want %s", reason ? reason : "(null)", want);
    CHECKF(t.read() && covered(t, before) == 0, "nothing drawn on an unlisted format");
    const D3Stats s1 = stats();
    CHECKF(s1.framesDrawn == s0.framesDrawn, "not a drawn frame");
    CHECKF(s1.backbufferFormat == DXGI_FORMAT_R16G16B16A16_UNORM, "stats report the format: %u",
           s1.backbufferFormat);
    // The binding stays usable.
    Target ok;
    REQUIRE_VOID(ok.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    CHECKF(submit(box()) == D3_OK && draw(ok) == D3_OK && stats().framesDrawn == s1.framesDrawn + 1,
           "a listed format draws again");
}

ULONG device_refs() {
    dev->AddRef();
    return dev->Release();
}

// Spec 03 § D3_Bind: shaders are compiled by Bind; no draw ever compiles.
void bind_compiles_draw_never_does() {
    const uint32_t beforeBind = draw3d::test_seams.compiles;
    CHECKF(rebind() == D3_OK, "rebind");
    const uint32_t atBind = draw3d::test_seams.compiles;
#ifdef DRAW3D_DEBUG_TEXTURES
    const uint32_t wantCompiles = 18u + 27u;  // + spec 09's DEV shaders: 6 per sample count + 3 sample loads
#else
    const uint32_t wantCompiles = 18u;
#endif
    CHECKF(atBind == beforeBind + wantCompiles, "Bind compiles 4 vertex + 14 pixel (world variants; %u with"
           " the DEV debug shaders): %u", wantCompiles, atBind - beforeBind);
    Target t;
    REQUIRE_VOID(t.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    Packet p = box();
    const uint8_t c[4] = {0, 128, 0, 128};
    p.trans_rect(10, 10, 60, 60, 5.f, c, D3_RANGE_SINGLE_COVERAGE);
    p.seg(p.at(10, 100, 10), 0.f, p.at(110, 100, 10), 5.f, 3.f, c, D3_STROKE_NEW_LAYER, D3_CAP_ROUND);
    for (int i = 0; i < 5; ++i) CHECKF(submit(p) == D3_OK && draw(t) == D3_OK, "draw %d", i);
    CHECKF(draw(t) == D3_OK, "missed opportunity");
    CHECKF(draw3d::test_seams.compiles == atBind, "DrawNow never compiles: %u calls after bind",
           draw3d::test_seams.compiles - atBind);
    CHECKF(stats().framesDrawn >= 5, "frames drawn");
}

ULONG refs(IUnknown *o) {
    o->AddRef();
    return o->Release();
}

// Task 12 fix round 2 (+ T13 batch item 12): each of Bind's 18 compile steps
// (every program's VS and PS, incl. the world and per-count MS variants)
// failing in turn leaves the image in `state` with the device, the immediate
// context and the swapchain at their baselines. The device creation steps are
// faulted one by one in lifecheck.
void compile_faults(uint32_t state, const char *what) {
    const ULONG devBase = refs(dev), ctxBase = refs(ctx), swapBase = refs(swap);
    for (uint32_t n = 1; n <= 18; ++n) {
        const uint32_t start = draw3d::test_seams.compiles;
        draw3d::test_seams.failCompileAt = start + n;
        const int32_t rc = rebind();
        const char *err = D3_LastError();
        const uint32_t made = draw3d::test_seams.compiles - start;
        CHECKF(rc == D3_ERR_RESOURCE && err && std::strstr(err, "compile draw3d_") && made == n,
               "%s: compile %u fails the bind after %u compiles: %d %s", what, n, made, rc, err ? err : "");
        const D3Stats s = stats();
        CHECKF(s.state == state && s.pinned == (state != D3_FRESH ? 1u : 0u), "%s: compile %u leaves state %u pinned %u",
               what, n, s.state, s.pinned);
        CHECKF(refs(dev) == devBase && refs(ctx) == ctxBase && refs(swap) == swapBase,
               "%s: compile %u holds nothing (device %lu/%lu, context %lu/%lu, swapchain %lu/%lu)", what, n,
               refs(dev), devBase, refs(ctx), ctxBase, refs(swap), swapBase);
    }
    draw3d::test_seams.failCompileAt = 0;
}

void nth_compile_failure_holds_nothing() {
    CHECKF(D3_Detach(token) == D3_OK && stats().state == D3_IDLE, "detach");
    compile_faults(D3_IDLE, "idle image");
    CHECKF(rebind() == D3_OK, "rebind");
}

// Minor 1: a failed composite-source view releases the resolve texture, and
// the retry on the next frame rebuilds it without leaking the first one.
void composite_source_failure_releases_resolve() {
    CHECKF(rebind() == D3_OK, "rebind");
    if (stats().msaa != 4) {
        std::printf("  SKIP: 4x MSAA unsupported, no resolve texture\n");
        return;
    }
    Target t;
    REQUIRE_VOID(t.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    // Control: the device references one successful first draw adds on a fresh
    // binding (resolve texture, its view, the solid vertex buffer). Each D3D11
    // child holds one device reference, so a leaked object shows up here.
    const ULONG control0 = device_refs();
    CHECKF(submit(box()) == D3_OK && draw(t) == D3_OK, "control draw");
    const ULONG firstDraw = device_refs() - control0;
    CHECKF(rebind() == D3_OK, "rebind");
    const ULONG base = device_refs();
    CHECKF(base == control0, "rebind returns to the same device refs: %lu vs %lu", base, control0);
    draw3d::test_seams.failCompositeView = true;
    CHECKF(submit(box()) == D3_OK && draw(t) == D3_ERR_RESOURCE, "the composite source fails once: %s",
           D3_LastError());
    CHECKF(device_refs() == base, "nothing half-built survives the failure: device refs %lu -> %lu", base,
           device_refs());
    CHECKF(submit(box()) == D3_OK && draw(t) == D3_OK, "the next frame rebuilds it: %s", D3_LastError());
    const ULONG after = device_refs();
    CHECKF(after - base == firstDraw, "the retry holds what one clean first draw holds: +%lu vs +%lu",
           after - base, firstDraw);
    CHECKF(t.read() && t.code(64, 64, 0) == 255, "drawn after the retry");
}

SIZE_T heap_in_use() {
    HANDLE heap = GetProcessHeap();
    SIZE_T busy = 0;
    PROCESS_HEAP_ENTRY e{};
    HeapLock(heap);
    while (HeapWalk(heap, &e))
        if (e.wFlags & PROCESS_HEAP_ENTRY_BUSY) busy += e.cbData;
    HeapUnlock(heap);
    return busy;
}

// What this proves: after Wine's allocator has warmed up, process-heap growth
// does not scale with the frame count, so the pass has no per-frame heap
// allocation. Measured (PROGRESS.md): the first ~1000 frames grow the heap by
// ~700 B/frame, and a raw Map(WRITE_DISCARD) loop with no Draw3D code shows the
// same (Wine renames DISCARD buffers from a pool). After that pool fills,
// 1024-frame windows oscillate by about ±140 KB around a plateau. Also: no
// target recreation, every frame drawn. DRAW3D_HEAP_BISECT=1 prints the bisect.
void warm_pass_heap_bounded() {
    Target t;
    REQUIRE_VOID(t.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    Packet p = box();
    const uint8_t c[4] = {0, 255, 0, 255}, h[4] = {0, 0, 128, 128};
    p.seg(p.at(10, 10, 10), 0.f, p.at(100, 100, 10), 9.f, 4.f, c, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
    p.trans_rect(20, 90, 110, 120, 5.f, h, D3_RANGE_SINGLE_COVERAGE);
    if (GetEnvironmentVariableA("DRAW3D_HEAP_BISECT", nullptr, 0)) {
        struct { const char *what; int mode; } modes[] = {{"submit only", 0}, {"DrawNow, nothing pending", 1},
                                                         {"submit + DrawNow", 2}, {"raw Map DISCARD (no Draw3D)", 3}};
        D3D11_BUFFER_DESC bd{};
        bd.ByteWidth = 65536, bd.Usage = D3D11_USAGE_DYNAMIC, bd.BindFlags = D3D11_BIND_VERTEX_BUFFER;
        bd.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
        ID3D11Buffer *raw = nullptr;
        dev->CreateBuffer(&bd, nullptr, &raw);
        for (const auto &m : modes) {
            const SIZE_T before = heap_in_use();
            for (int i = 0; i < 512; ++i) {
                if (m.mode == 0) submit(p);
                if (m.mode == 1) draw(t);
                if (m.mode == 2) submit(p), draw(t);
                D3D11_MAPPED_SUBRESOURCE map{};
                if (m.mode == 3 && raw && SUCCEEDED(ctx->Map(raw, 0, D3D11_MAP_WRITE_DISCARD, 0, &map)))
                    ctx->Unmap(raw, 0);
            }
            std::printf("  bisect %-28s 512 frames: %lld bytes\n", m.what,
                        static_cast<long long>(heap_in_use()) - static_cast<long long>(before));
        }
        if (raw) raw->Release();
    }
    int warm = 0;
    for (int i = 0; i < 2048; ++i) warm += submit(p) == D3_OK && draw(t) == D3_OK;
    CHECKF(warm == 2048, "warm-up: %d of 2048 frames drew", warm);
    const D3Stats s0 = stats();
    const SIZE_T start = heap_in_use();
    long long g64 = 0, windows[4] = {};
    int ok = 0;
    for (int i = 0; i < 64; ++i) ok += submit(p) == D3_OK && draw(t) == D3_OK;
    g64 = static_cast<long long>(heap_in_use()) - static_cast<long long>(start);
    for (int w = 0; w < 4; ++w) {
        const SIZE_T before = heap_in_use();
        for (int i = 0; i < 1024; ++i) ok += submit(p) == D3_OK && draw(t) == D3_OK;
        windows[w] = static_cast<long long>(heap_in_use()) - static_cast<long long>(before);
    }
    const long long net = static_cast<long long>(heap_in_use()) - static_cast<long long>(start);
    std::printf("  heap growth after a 2048-frame warm-up: 64 frames %lld B; 1024-frame windows %lld, %lld, %lld, "
                "%lld B; net over 4160 frames %lld B\n", g64, windows[0], windows[1], windows[2], windows[3], net);
    CHECKF(ok == 64 + 4096, "%d of 4160 warm frames drew", ok);
    // A per-frame allocation of even 128 B would add 532 KB here; the
    // measured pre-plateau rate (~700 B/frame) would add 2.9 MB.
    CHECKF(net < 512 * 1024, "heap growth bounded over 4160 warm frames: %lld B", net);
    CHECKF(stats().resizes == s0.resizes, "no target recreation");
    CHECKF(stats().framesDrawn == s0.framesDrawn + 64 + 4096, "every warm frame drawn");
    CHECKF(stats().cpuUsLast > 0.f, "cpuUsLast measured: %.1f us", double(stats().cpuUsLast));
}
}  // namespace

// Before the host's first bind: the fresh image (never bound, unpinned).
void run_fresh_image_tests() {
    CHECKF(stats().state == D3_FRESH, "the image is fresh before the first bind: %u", stats().state);
    rt::run("nth_compile_failure_fresh_image", [] { compile_faults(D3_FRESH, "fresh image"); });
}

void run_frame_tests() {
    rt::run("one_shot_claim", one_shot_claim);
    rt::run("resize_recreates_overlay", resize_recreates_overlay);
    rt::run("msaa_fallback_1x", msaa_fallback_1x);
    rt::run("unknown_format_skips", unknown_format_skips);
    rt::run("bind_compiles_draw_never_does", bind_compiles_draw_never_does);
    rt::run("nth_compile_failure_holds_nothing", nth_compile_failure_holds_nothing);
    rt::run("composite_source_failure_releases_resolve", composite_source_failure_releases_resolve);
    rt::run("warm_pass_heap_bounded", warm_pass_heap_bounded);
}
}  // namespace rt
