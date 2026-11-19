// Pipeline readback (spec 02 § Pipelines, § Single coverage, § Strokes and
// caps, § Colour and the composite). Interior pixels only, so MSAA edges never
// decide a result; values within the 1 LSB the composite table allows.
#include "render_harness.h"
#include <cmath>

namespace rt {
namespace {
const uint8_t kRed[3] = {200, 30, 10}, kBlue[3] = {20, 40, 220}, kGrey[3] = {128, 128, 128};

struct Frame {
    Target out, before;
    explicit Frame(DXGI_FORMAT f = DXGI_FORMAT_R8G8B8A8_UNORM, float bg = 0.25f, unsigned size = kSize) {
        CHECKF(out.create(size, size, f), "create %u target", unsigned(f));
        // Alpha 0.4 is distinct from anything the overlay writes (0 or 1 for
        // solids), so a composite that touched alpha shows up.
        out.clear(bg, bg, bg, 0.4f);
        CHECKF(before.create(size, size, f) && read_texture(out.tex, before), "snapshot target");
    }
    bool render(const Packet &p) {
        const int32_t s = submit(p), d = draw(out);
        CHECKF(s == D3_OK && d == D3_OK, "submit %d draw %d (%s)", s, d, D3_LastError());
        return out.read();
    }
};
// Linear overlay value v over a background b in an SDR UNORM view:
// (a × enc(P/a)) + (1 - a) × b, all in encoded space.
float sdr_over(float premul, float a, float bgEncoded) {
    return (a > 0.f ? a * srgb_encode(premul / a) : 0.f) + (1.f - a) * bgEncoded;
}

void solid_box_readback() {
    Frame f;
    Packet p;
    p.solid_rect(32, 32, 96, 96, 10.f, kRed);
    REQUIRE_VOID(f.render(p));
    for (unsigned y : {40u, 64u, 90u})
        for (unsigned x : {40u, 64u, 90u})
            EXPECT_RGB(f.out, x, y, srgb_encode(kRed[0] / 255.f), srgb_encode(kRed[1] / 255.f),
                       srgb_encode(kRed[2] / 255.f), 1, "unlit solid, encoded for UNORM");
    for (unsigned xy : {4u, 20u, 110u}) EXPECT_SAME(f.out, f.before, xy, xy, 0, "outside the box");
    EXPECT_SAME(f.out, f.before, 64, 10, 0, "above the box");
    // Backbuffer alpha is never written (RGB mask): the clear left 0.4 (102).
    CHECKF(f.out.code(64, 64, 3) == 102, "alpha untouched: %u", f.out.code(64, 64, 3));
    // A lit cube: the face toward the camera is shaded by the camera light,
    // and back faces are culled whatever the camera's handedness.
    Frame lit(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet c;
    const uint8_t faces[6][3] = {{255, 255, 255}, {255, 0, 0}, {0, 255, 0}, {0, 255, 0}, {0, 0, 255}, {0, 0, 255}};
    cube(c, {0, 0, 10}, 2.f, faces);
    REQUIRE_VOID(lit.render(c));
    const float k = shade({0, 0, -1});
    EXPECT_RGB(lit.out, 64, 64, k, k, k, 2, "front face lit 0.55 + 0.45 n.l");
    write_png("solid_box_readback.png", f.out);
}

void translucent_premul_over() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    // Two premultiplied quads, back (blue, a 0.5) then front (red, a 0.5).
    const uint8_t back[4] = {0, 0, 128, 128}, front[4] = {128, 0, 0, 128};
    Packet p;
    p.trans_rect(16, 16, 80, 80, 20.f, back, 0);
    p.trans_rect(48, 48, 112, 112, 10.f, front, 0);
    REQUIRE_VOID(f.render(p));
    const float a = 128 / 255.f;
    EXPECT_RGB(f.out, 30, 30, 0.f, 0.f, a, 2, "back only: premultiplied over black");
    EXPECT_RGB(f.out, 100, 100, a, 0.f, 0.f, 2, "front only");
    EXPECT_RGB(f.out, 64, 64, a, 0.f, a * (1.f - a), 2, "front over back, ONE/INV_SRC_ALPHA");
    // Over a grey SDR backbuffer the composite blends in encoded space.
    Frame sdr(DXGI_FORMAT_B8G8R8A8_UNORM, 0.5f);
    REQUIRE_VOID(sdr.render(p));
    const float overlapA = 1.f - (1.f - a) * (1.f - a), bg = sdr.before.value(64, 64, 0);
    EXPECT_RGB(sdr.out, 64, 64, sdr_over(a, overlapA, bg), sdr_over(0.f, overlapA, bg),
               sdr_over(a * (1.f - a), overlapA, bg), 1, "overlap over grey, SDR encode");
    // A translucent quad behind an opaque one is hidden (LESS against solid depth).
    Frame hidden(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet q;
    q.solid_rect(40, 40, 88, 88, 5.f, kGrey);
    q.trans_rect(16, 16, 112, 112, 30.f, front, 0);
    REQUIRE_VOID(hidden.render(q));
    const float grey = 128 / 255.f;
    EXPECT_RGB(hidden.out, 64, 64, grey, grey, grey, 2, "nearer solid hides the translucent fill");
    EXPECT_RGB(hidden.out, 24, 24, a, 0.f, 0.f, 2, "fill around the solid");
    write_png("translucent_premul_over.png", sdr.out);
}

void stencil_no_double_alpha_at_joint() {
    // One translucent screen path of two segments meeting at (64, 64) with a
    // round join, in one layer: the joint has the same alpha as each segment.
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    const uint8_t c[4] = {0, 102, 0, 102};  // a 0.4 premultiplied
    Packet p;
    p.seg(p.at(16, 64, 10), 0.f, p.at(64, 64, 10), 4.8f, 8.f, c, D3_STROKE_NEW_LAYER);
    p.seg(p.at(64, 64, 10), 4.8f, p.at(64, 16, 10), 9.6f, 8.f, c, D3_STROKE_JOIN_AT_START);
    REQUIRE_VOID(f.render(p));
    const float a = 102 / 255.f;
    EXPECT_RGB(f.out, 30, 64, 0.f, a, 0.f, 2, "first segment");
    EXPECT_RGB(f.out, 64, 30, 0.f, a, 0.f, 2, "second segment");
    EXPECT_RGB(f.out, 64, 64, 0.f, a, 0.f, 2, "joint: single coverage, no doubled alpha");
    EXPECT_RGB(f.out, 68, 68, 0.f, a, 0.f, 2, "round join disc");
    // Two layers (halo, then core) do overlap: the core composites over the halo.
    Frame two(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet q;
    const uint8_t halo[4] = {0, 0, 51, 51}, core[4] = {102, 0, 0, 102};
    q.seg(q.at(16, 64, 10), 0.f, q.at(112, 64, 10), 9.6f, 12.f, halo, D3_STROKE_NEW_LAYER);
    q.seg(q.at(16, 64, 10), 0.f, q.at(112, 64, 10), 9.6f, 4.f, core, D3_STROKE_NEW_LAYER);
    REQUIRE_VOID(two.render(q));
    const float ha = 51 / 255.f;
    EXPECT_RGB(two.out, 64, 54, 0.f, 0.f, ha, 2, "halo outside the core");
    EXPECT_RGB(two.out, 64, 64, a, 0.f, ha * (1.f - a), 2, "core over halo (separate layers)");
    // A translucent tube range with singleCoverage: overlapping walls once.
    Frame tube(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet t;
    const uint8_t wall[4] = {0, 0, 102, 102};
    t.trans_tri(t.at(20, 20, 10), t.at(100, 20, 10), t.at(100, 100, 10), wall);
    t.trans_tri(t.at(20, 20, 12), t.at(100, 20, 12), t.at(100, 100, 12), wall);
    t.close_range(D3_RANGE_SINGLE_COVERAGE);
    t.trans_tri(t.at(20, 20, 14), t.at(100, 20, 14), t.at(100, 100, 14), wall);
    t.trans_tri(t.at(20, 20, 16), t.at(100, 20, 16), t.at(100, 100, 16), wall);
    t.close_range(0);
    REQUIRE_VOID(tube.render(t));
    // Range 0 (single coverage) leaves one wall: a. Range 1 has no stencil, so
    // both of its walls blend over that.
    float acc = a;
    acc = a + (1.f - a) * acc;
    acc = a + (1.f - a) * acc;
    EXPECT_RGB(tube.out, 85, 40, 0.f, 0.f, acc, 3, "single-coverage range once, plain range twice");
    write_png("stencil_no_double_alpha_at_joint.png", f.out);
}

void chevron_visible_over_opaque_core() {
    // An opaque core and a chevron overlay segment lying exactly on it, at the
    // same depth: LESS_EQUAL draws the mark where LESS would reject it.
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    const uint8_t core[4] = {200, 200, 200, 255}, mark[4] = {10, 10, 10, 255};
    Packet p;
    p.seg(p.at(16, 64, 10), 0.f, p.at(112, 64, 10), 10.f, 6.f, core, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
    p.seg(p.at(52, 52, 10), 4.f, p.at(64, 64, 10), 5.f, 2.f, mark, D3_STROKE_OPAQUE | D3_STROKE_OVERLAY);
    p.seg(p.at(64, 64, 10), 5.f, p.at(52, 76, 10), 4.f, 2.f, mark, D3_STROKE_OPAQUE | D3_STROKE_OVERLAY);
    REQUIRE_VOID(f.render(p));
    const float c = 200 / 255.f, m = 10 / 255.f;
    EXPECT_RGB(f.out, 30, 64, c, c, c, 2, "core");
    EXPECT_RGB(f.out, 60, 60, m, m, m, 2, "chevron arm on the core (LESS_EQUAL)");
    EXPECT_RGB(f.out, 63, 64, m, m, m, 2, "chevron tip on the core");
    // The same with translucent cores: halo/core/chevron order of step 4.
    Frame t(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    const uint8_t tcore[4] = {0, 128, 0, 128}, tmark[4] = {5, 5, 5, 128};
    Packet q;
    q.seg(q.at(16, 64, 10), 0.f, q.at(112, 64, 10), 10.f, 6.f, tcore, D3_STROKE_NEW_LAYER);
    q.seg(q.at(52, 52, 10), 4.f, q.at(64, 64, 10), 5.f, 2.f, tmark, D3_STROKE_OVERLAY);
    q.seg(q.at(64, 64, 10), 5.f, q.at(52, 76, 10), 4.f, 2.f, tmark, D3_STROKE_OVERLAY);
    REQUIRE_VOID(t.render(q));
    const float a = 128 / 255.f;
    const float m5 = 5 / 255.f;
    EXPECT_RGB(t.out, 60, 60, m5, m5 + (1.f - a) * a, m5, 3, "translucent chevron over translucent core");
    write_png("chevron_visible_over_opaque_core.png", f.out);
}

void nearer_solid_hides_chevron() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    const uint8_t core[4] = {200, 200, 200, 255}, mark[4] = {10, 10, 10, 255};
    Packet p;
    p.solid_rect(56, 40, 100, 90, 5.f, kBlue);  // nearer than the path at 10
    p.seg(p.at(16, 64, 10), 0.f, p.at(112, 64, 10), 10.f, 6.f, core, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
    p.seg(p.at(52, 52, 10), 4.f, p.at(64, 64, 10), 5.f, 2.f, mark, D3_STROKE_OPAQUE | D3_STROKE_OVERLAY);
    p.seg(p.at(64, 64, 10), 5.f, p.at(52, 76, 10), 4.f, 2.f, mark, D3_STROKE_OPAQUE | D3_STROKE_OVERLAY);
    const uint8_t tmark[4] = {5, 5, 5, 128};
    p.seg(p.at(80, 56, 10), 6.f, p.at(88, 64, 10), 7.f, 2.f, tmark, D3_STROKE_OVERLAY | D3_STROKE_NEW_LAYER);
    REQUIRE_VOID(f.render(p));
    const float b[3] = {20 / 255.f, 40 / 255.f, 220 / 255.f};
    EXPECT_RGB(f.out, 60, 60, b[0], b[1], b[2], 2, "solid hides the chevron arm");
    EXPECT_RGB(f.out, 63, 64, b[0], b[1], b[2], 2, "solid hides the chevron tip");
    EXPECT_RGB(f.out, 84, 60, b[0], b[1], b[2], 2, "solid hides a translucent chevron");
    EXPECT_RGB(f.out, 52, 54, 10 / 255.f, 10 / 255.f, 10 / 255.f, 2, "chevron visible outside the solid");
}

void caps_and_dashes() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    const uint8_t c[4] = {255, 255, 255, 255};
    Packet p;
    // Arrow end cap: tip on the path end at x=104, base 3 × width at 104 - 2.6 × width.
    p.seg(p.at(16, 32, 10), 0.f, p.at(104, 32, 10), 10.f, 3.f, c, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER,
          uint16_t(D3_CAP_ARROW << 2));
    // Dot start cap: diameter 2 × width = 12 px around (24, 96).
    p.seg(p.at(24, 96, 10), 0.f, p.at(104, 96, 10), 10.f, 3.f, c, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER, D3_CAP_DOT);
    // Dashed core: 1 m on, 1 m off along s, phase 0.
    p.dashes.push_back({1.f, 1.f, 0.f, D3_DASH_KIND_DASH, {0, 0, 0}});
    p.seg(p.at(16, 64, 10), 0.f, p.at(112, 64, 10), 8.f, 3.f, c, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER, 0, 0);
    REQUIRE_VOID(f.render(p));
    EXPECT_RGB(f.out, 98, 32, 1.f, 1.f, 1.f, 1, "arrow head inside the tip");
    EXPECT_RGB(f.out, 90, 38, 1.f, 1.f, 1.f, 1, "arrow head wider than the core");
    EXPECT_RGB(f.out, 60, 38, 0.f, 0.f, 0.f, 1, "core is only 6 px wide");
    EXPECT_RGB(f.out, 108, 32, 0.f, 0.f, 0.f, 1, "nothing past the tip");
    EXPECT_RGB(f.out, 19, 96, 1.f, 1.f, 1.f, 1, "dot cap behind the start");
    EXPECT_RGB(f.out, 24, 101, 1.f, 1.f, 1.f, 1, "dot cap wider than the core");
    // s runs 0..8 over 96 px: on in [0,1), off in [1,2): pixel 16 + 12k.
    EXPECT_RGB(f.out, 22, 64, 1.f, 1.f, 1.f, 1, "dash on");
    EXPECT_RGB(f.out, 34, 64, 0.f, 0.f, 0.f, 1, "dash off");
    EXPECT_RGB(f.out, 46, 64, 1.f, 1.f, 1.f, 1, "dash on again");
    // A segment crossing the near plane is clipped, never mirrored.
    Frame clip(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet q;
    // x = 1 from z = 4 (pixel 80) to behind the camera: the visible part runs
    // right, off screen; a mirrored projection would land on the left half.
    q.seg({1.f, 0.f, 4.f}, 0.f, {1.f, 0.f, -4.f}, 8.f, 3.f, c, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER,
          uint16_t(D3_CAP_ROUND | (D3_CAP_ARROW << 2)));
    REQUIRE_VOID(clip.render(q));
    unsigned left = 0;
    for (unsigned y = 0; y < kSize; ++y)
        for (unsigned x = 0; x < 72; ++x) left += clip.out.value(x, y, 0) > 0.01f;
    CHECKF(left == 0, "nothing mirrored through the camera: %u px left of the start", left);
    EXPECT_RGB(clip.out, 100, 64, 1.f, 1.f, 1.f, 1, "visible part toward the near-plane cut");
    EXPECT_RGB(clip.out, 126, 64, 1.f, 1.f, 1.f, 1, "visible part reaches the screen edge");
    EXPECT_RGB(clip.out, 77, 64, 1.f, 1.f, 1.f, 1, "round start cap behind the start");
}

void composite_each_format() {
    struct Case { DXGI_FORMAT format; const char *name; bool encodes; };
    const Case cases[] = {{DXGI_FORMAT_R8G8B8A8_UNORM, "R8G8B8A8_UNORM", true},
                          {DXGI_FORMAT_B8G8R8A8_UNORM, "B8G8R8A8_UNORM", true},
                          {DXGI_FORMAT_R10G10B10A2_UNORM, "R10G10B10A2_UNORM", true},
                          {DXGI_FORMAT_R8G8B8A8_UNORM_SRGB, "R8G8B8A8_UNORM_SRGB", false},
                          {DXGI_FORMAT_B8G8R8A8_UNORM_SRGB, "B8G8R8A8_UNORM_SRGB", false},
                          {DXGI_FORMAT_R16G16B16A16_FLOAT, "R16G16B16A16_FLOAT", false}};
    const uint8_t lin[3] = {51, 128, 230};
    for (const Case &c : cases) {
        Frame f(c.format, 0.3f);
        Packet p;
        p.solid_rect(32, 16, 96, 64, 10.f, lin);  // a = 1
        const uint8_t clear[4] = {0, 0, 0, 0};
        p.trans_rect(32, 80, 96, 112, 10.f, clear, 0);  // a = 0 drawn, still nothing
        REQUIRE_VOID(f.render(p));
        char what[96];
        std::snprintf(what, sizeof(what), "%s at alpha 1", c.name);
        // The view value: SDR UNORM encodes in the shader; an _SRGB view's
        // stored code is the hardware encode; scRGB stores linear.
        const bool stored_encoded = c.encodes || c.format != DXGI_FORMAT_R16G16B16A16_FLOAT;
        for (int ch = 0; ch < 3; ++ch) {
            const float v = lin[ch] / 255.f;
            expect_channel(f.out, 64, 40, ch, stored_encoded ? srgb_encode(v) : v, 1, __LINE__, what);
        }
        std::snprintf(what, sizeof(what), "%s at alpha 0", c.name);
        for (int ch = 0; ch < 4; ++ch) {
            const int got = int(f.out.code(64, 96, ch)), want = int(f.before.code(64, 96, ch));
            CHECKF(got == want, "%s: channel %d = %d, unchanged %d", what, ch, got, want);
        }
        const int alpha = int(f.out.code(64, 40, 3)), alpha0 = int(f.before.code(64, 40, 3));
        CHECKF(alpha == alpha0, "%s: backbuffer alpha untouched (%d vs %d)", c.name, alpha, alpha0);
    }
}
}  // namespace

void run_draw_tests() {
    test::run("solid_box_readback", solid_box_readback);
    test::run("translucent_premul_over", translucent_premul_over);
    test::run("stencil_no_double_alpha_at_joint", stencil_no_double_alpha_at_joint);
    test::run("chevron_visible_over_opaque_core", chevron_visible_over_opaque_core);
    test::run("nearer_solid_hides_chevron", nearer_solid_hides_chevron);
    test::run("caps_and_dashes", caps_and_dashes);
    test::run("composite_each_format", composite_each_format);
}
}  // namespace rt
