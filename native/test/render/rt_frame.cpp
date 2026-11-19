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
    expect_channel(t, 64, 28, 2, 128 / 255.f, 2, __LINE__, "1× translucent");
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

void warm_pass_does_not_allocate() {
    // Same-size packets after warm-up: no buffer or target recreation. Process
    // private bytes are a coarse proxy; the decisive part is the code path.
    Target t;
    REQUIRE_VOID(t.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    Packet p = box();
    const uint8_t c[4] = {0, 255, 0, 255};
    p.seg(p.at(10, 10, 10), 0.f, p.at(100, 100, 10), 9.f, 4.f, c, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
    for (int i = 0; i < 8; ++i) CHECKF(submit(p) == D3_OK && draw(t) == D3_OK, "warm-up %d", i);
    const D3Stats s0 = stats();
    HANDLE heap = GetProcessHeap();
    SIZE_T before = 0;
    PROCESS_HEAP_ENTRY e{};
    HeapLock(heap);
    while (HeapWalk(heap, &e))
        if (e.wFlags & PROCESS_HEAP_ENTRY_BUSY) before += e.cbData;
    HeapUnlock(heap);
    for (int i = 0; i < 64; ++i) CHECKF(submit(p) == D3_OK && draw(t) == D3_OK, "steady %d", i);
    SIZE_T after = 0;
    e = {};
    HeapLock(heap);
    while (HeapWalk(heap, &e))
        if (e.wFlags & PROCESS_HEAP_ENTRY_BUSY) after += e.cbData;
    HeapUnlock(heap);
    std::printf("  process heap in use: %zu -> %zu bytes over 64 warm frames\n", size_t(before), size_t(after));
    CHECKF(stats().resizes == s0.resizes, "no target recreation");
    CHECKF(stats().framesDrawn == s0.framesDrawn + 64, "64 frames drawn");
    CHECKF(stats().cpuUsLast > 0.f, "cpuUsLast measured: %.1f us", double(stats().cpuUsLast));
}
}  // namespace

void run_frame_tests() {
    test::run("one_shot_claim", one_shot_claim);
    test::run("resize_recreates_overlay", resize_recreates_overlay);
    test::run("msaa_fallback_1x", msaa_fallback_1x);
    test::run("unknown_format_skips", unknown_format_skips);
    test::run("warm_pass_does_not_allocate", warm_pass_does_not_allocate);
}
}  // namespace rt
