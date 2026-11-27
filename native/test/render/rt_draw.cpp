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
    EXPECT_RGB(lit.out, 64, 64, k, k, k, 1, "front face lit 0.55 + 0.45 n.l");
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
    EXPECT_RGB(f.out, 30, 30, 0.f, 0.f, a, 1, "back only: premultiplied over black");
    EXPECT_RGB(f.out, 100, 100, a, 0.f, 0.f, 1, "front only");
    EXPECT_RGB(f.out, 64, 64, a, 0.f, a * (1.f - a), 1, "front over back, ONE/INV_SRC_ALPHA");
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
    EXPECT_RGB(hidden.out, 64, 64, grey, grey, grey, 1, "nearer solid hides the translucent fill");
    EXPECT_RGB(hidden.out, 24, 24, a, 0.f, 0.f, 1, "fill around the solid");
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
    EXPECT_RGB(f.out, 30, 64, 0.f, a, 0.f, 1, "first segment");
    EXPECT_RGB(f.out, 64, 30, 0.f, a, 0.f, 1, "second segment");
    EXPECT_RGB(f.out, 64, 64, 0.f, a, 0.f, 1, "joint: single coverage, no doubled alpha");
    EXPECT_RGB(f.out, 68, 68, 0.f, a, 0.f, 1, "round join disc");
    // Two layers (halo, then core) do overlap: the core composites over the halo.
    Frame two(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet q;
    const uint8_t halo[4] = {0, 0, 51, 51}, core[4] = {102, 0, 0, 102};
    q.seg(q.at(16, 64, 10), 0.f, q.at(112, 64, 10), 9.6f, 12.f, halo, D3_STROKE_NEW_LAYER);
    q.seg(q.at(16, 64, 10), 0.f, q.at(112, 64, 10), 9.6f, 4.f, core, D3_STROKE_NEW_LAYER);
    REQUIRE_VOID(two.render(q));
    const float ha = 51 / 255.f;
    EXPECT_RGB(two.out, 64, 54, 0.f, 0.f, ha, 1, "halo outside the core");
    EXPECT_RGB(two.out, 64, 64, a, 0.f, ha * (1.f - a), 1, "core over halo (separate layers)");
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
    EXPECT_RGB(tube.out, 85, 40, 0.f, 0.f, acc, 1, "single-coverage range once, plain range twice");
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
    EXPECT_RGB(f.out, 30, 64, c, c, c, 1, "core");
    EXPECT_RGB(f.out, 60, 60, m, m, m, 1, "chevron arm on the core (LESS_EQUAL)");
    EXPECT_RGB(f.out, 63, 64, m, m, m, 1, "chevron tip on the core");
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
    EXPECT_RGB(t.out, 60, 60, m5, m5 + (1.f - a) * a, m5, 1, "translucent chevron over translucent core");
    write_png("chevron_visible_over_opaque_core.png", f.out);
}

// Spec 02 "Chevron depth": on a core receding from the camera (z 6 → 20 over
// the screen), the mark's wings sit at different points along the line than
// the core pixels under them; the depth pull keeps the whole mark visible.
// Arm endpoints take the core's depth at their arc-length position (the
// tessellator's rule), placed at the mark's screen position.
float core_depth_at(float px) {
    // Core: world (-4.5, 0, 6) → (15, 0, 20), i.e. pixels (16, 64) → (112, 64).
    const float k = px / 64.f - 1.f, u = (6.f * k + 4.5f) / (19.5f - 14.f * k);
    return 6.f + 14.f * u;
}
const uint8_t kCoreGrey[4] = {200, 200, 200, 255}, kMarkDark[4] = {10, 10, 10, 255};
// A receding core and chevrons with tips at `tips` (arms 12 px back, ±12 px
// across; core half-width 6, arm half-width 2). Arm endpoints take the core's
// depth at their arc-length position, placed at the mark's screen position.
Packet receding_core_with_chevrons(const float *tips, int count) {
    Packet p;
    p.seg(p.at(16, 64, 6), 0.f, p.at(112, 64, 20), 24.f, 6.f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
    for (int i = 0; i < count; ++i) {
        const float tip = tips[i], tail = tip - 12.f, zt = core_depth_at(tip), zb = core_depth_at(tail);
        p.seg(p.at(tail, 52, zb), 0.f, p.at(tip, 64, zt), 1.f, 2.f, kMarkDark,
              uint8_t(D3_STROKE_OPAQUE | D3_STROKE_OVERLAY | (i ? 0 : D3_STROKE_NEW_LAYER)));
        p.seg(p.at(tip, 64, zt), 1.f, p.at(tail, 76, zb), 0.f, 2.f, kMarkDark, D3_STROKE_OPAQUE | D3_STROKE_OVERLAY);
    }
    return p;
}
// Presence, not a colour value: a mark pixel reads the mark (10/255) and a
// pixel where the mark is absent reads the core (200/255) or whatever hides
// it. The threshold is halfway between mark and core, so it decides "mark
// present" and is excluded from the ±1 LSB colour claim (PROGRESS.md).
constexpr float kMarkPresentBelow = (10.f + 200.f) / 2.f / 255.f;
bool mark_present(const Target &t, int px, int py) {
    return t.value(unsigned(px), unsigned(py), 0) < kMarkPresentBelow &&
           t.value(unsigned(px), unsigned(py), 2) < kMarkPresentBelow;
}
// Pixels along both arms of each mark, across each arm's width (centre ± 1),
// inside the core band; counts how many show the mark.
struct ArmSamples { unsigned sampled = 0, present = 0; };
ArmSamples sample_arms(const Target &t, const float *tips, int count, float minX = 0.f, float maxX = 1e9f) {
    ArmSamples s;
    for (int i = 0; i < count; ++i)
        for (int arm = 0; arm < 2; ++arm)
            for (float u = 0.55f; u <= 1.0f; u += 0.05f) {      // along the arm, toward the tip
                const float x = tips[i] - 12.f * (1.f - u), yc = (arm ? 76.f : 52.f) + (64.f - (arm ? 76.f : 52.f)) * u;
                for (float across = -1.f; across <= 1.f; across += 1.f) {
                    const float ox = across * 0.7071f * (arm ? 1.f : -1.f), oy = across * 0.7071f;
                    const int px = int(x + ox), py = int(yc + oy);
                    if (py < 60 || py > 68 || px < 0 || float(px) < minX || float(px) > maxX) continue;
                    ++s.sampled;
                    s.present += mark_present(t, px, py);
                }
            }
    return s;
}

void chevron_on_receding_core() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    const float tips[2] = {48.f, 96.f};
    REQUIRE_VOID(f.render(receding_core_with_chevrons(tips, 2)));
    const float c = 200 / 255.f;
    EXPECT_RGB(f.out, 24, 64, c, c, c, 1, "receding core (near end)");
    EXPECT_RGB(f.out, 108, 64, c, c, c, 1, "receding core (far end)");
    EXPECT_RGB(f.out, 47, 64, 10 / 255.f, 10 / 255.f, 10 / 255.f, 1, "mark tip colour");
    const ArmSamples s = sample_arms(f.out, tips, 2);
    CHECKF(s.sampled > 40, "sampled %u mark pixels over the core", s.sampled);
    CHECKF(s.present == s.sampled, "chevron covers its full width over a receding core: %u of %u sampled pixels hidden",
           s.sampled - s.present, s.sampled);
    write_png("chevron_on_receding_core.png", f.out);
}

// Spec 02 (3689523): far clipping of a mark matches its core. A steep core
// (z 2 → 200 over pixels 8 → 120, far plane 12) crosses the far plane where
// NDC depth changes fastest, and one long mark straddles that crossing: its
// tip lies beyond the far plane (still on the core). Any pull of the
// beyond-far vertex would move the mark's z = 1 crossing past the core's,
// drawing mark pixels where the core is clipped (the cleared depth there is 1,
// so LESS_EQUAL passes).
void chevron_far_clip_matches_core() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    const float x0 = 8.f, x1 = 120.f, z0 = 2.f, z1 = 200.f, farZ = 12.f;
    Packet p;
    p.h.farZ = farZ;
    const V3 a = p.at(x0, 64, z0), b = p.at(x1, 64, z1);
    // The core point under screen x, by intersecting the view ray with a→b.
    auto core_at = [&](float px) {
        const float k = px / 64.f - 1.f, u = (k * a.z - a.x) / ((b.x - a.x) - k * (b.z - a.z));
        return V3{a.x + (b.x - a.x) * u, 0.f, a.z + (b.z - a.z) * u};
    };
    auto depth_at = [&](float px) { return core_at(px).z; };
    float crossing = x0;
    while (crossing < x1 && depth_at(crossing) < farZ) crossing += 0.125f;
    p.seg(a, 0.f, b, 100.f, 6.f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
    // One long, shallow mark (tails 4 px off the centre line, inside the core
    // band) whose tip is 12 px beyond the crossing (still on the core, x < 120)
    // and whose tails are 30 px before it; arm endpoints at the core's depth.
    const float tip = crossing + 12.f, tail = crossing - 30.f;
    CHECKF(depth_at(tip) > farZ && depth_at(tip) < z1 && depth_at(tail) < farZ,
           "mark straddles the far plane: tail z %.2f, tip z %.2f", double(depth_at(tail)), double(depth_at(tip)));
    p.seg(p.at(tail, 60, depth_at(tail)), 0.f, p.at(tip, 64, depth_at(tip)), 1.f, 1.f, kMarkDark,
          D3_STROKE_OPAQUE | D3_STROKE_OVERLAY | D3_STROKE_NEW_LAYER);
    p.seg(p.at(tip, 64, depth_at(tip)), 1.f, p.at(tail, 68, depth_at(tail)), 0.f, 1.f, kMarkDark,
          D3_STROKE_OPAQUE | D3_STROKE_OVERLAY);
    REQUIRE_VOID(f.render(p));
    // The first column with no coverage at all (core or mark) on the core's
    // rows: the core's far clip (its last column is a partially covered MSAA
    // edge), unless the mark draws past it.
    unsigned clipX = unsigned(crossing);
    for (;; ++clipX) {
        bool any = false;
        for (unsigned y = 56; y <= 72 && clipX < kSize; ++y) any |= f.out.covered(clipX, y, f.before);
        if (!any || clipX >= kSize) break;
    }
    unsigned markBeyond = 0;
    for (unsigned y = 0; y < kSize; ++y)
        for (unsigned x = clipX; x < kSize; ++x) markBeyond += f.out.covered(x, y, f.before);
    std::printf("  far crossing at x %.2f; nothing drawn from column %u; pixels drawn beyond it: %u\n",
                double(crossing), clipX, markBeyond);
    CHECKF(clipX <= unsigned(crossing) + 1, "nothing (core or mark) drawn past the crossing: first empty column %u vs %.2f",
           clipX, double(crossing));
    CHECKF(markBeyond == 0, "no mark pixel where the core is clipped: %u", markBeyond);
    // Before the crossing the mark draws over its core: each arm's centre
    // pixel for the 24 columns before the core's last full column.
    unsigned present = 0, sampled = 0;
    for (unsigned x = clipX - 26; x + 2 < clipX; ++x)
        for (int arm = 0; arm < 2; ++arm) {
            const float off = 4.f * (tip - (float(x) + 0.5f)) / (tip - tail);
            const int y = int(64.f + (arm ? off : -off));
            ++sampled, present += mark_present(f.out, int(x), y);
        }
    CHECKF(sampled == 48 && present == sampled, "the straddling mark draws up to the crossing: %u of %u", present,
           sampled);
    write_png("chevron_far_clip_matches_core.png", f.out);
}

// Spec 02 known bound: an opaque solid parallel to a receding core, nearer
// than the core by a margin measured in "core-slope half-widths" (the core's
// depth change over one half-width along the line; the half-width is the
// mark's, 2 px, the unit of its pull). (a) at 3 half-widths the mark is fully
// hidden (asserted); (b) at 1 half-width the visible count is logged as the
// measured bound (spec: may show).
void chevron_behind_sloped_solid() {
    const float tips[2] = {48.f, 84.f};
    const float hw = 2.f;  // the mark's half-width in pixels (pxScale 1)
    const float margins[2] = {3.f, 1.f};
    for (float margin : margins) {
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        Packet p = receding_core_with_chevrons(tips, 2);
        // The solid quad covers the marks' region (x 30..100, y 48..80). Its
        // depth at each screen x is the core's depth at x − margin·hw, i.e. the
        // core pulled forward by `margin` half-widths of its own slope. Built
        // from columns so it follows the core's perspective depth exactly.
        const uint8_t blue[3] = {20, 40, 220};
        for (float x = 30.f; x < 100.f; x += 2.f) {
            const float z0 = core_depth_at(x - margin * hw), z1 = core_depth_at(x + 2.f - margin * hw);
            p.solid_quad(p.at(x, 48, z0), p.at(x + 2.f, 48, z1), p.at(x + 2.f, 80, z1), p.at(x, 80, z0), blue,
                         {0, 0, 0});
        }
        REQUIRE_VOID(f.render(p));
        const ArmSamples s = sample_arms(f.out, tips, 2, 32.f, 98.f);
        std::printf("  solid %.0f core-slope half-widths nearer: %u of %u mark pixels visible\n", double(margin),
                    s.present, s.sampled);
        if (margin == 3.f) {
            CHECKF(s.sampled > 30 && s.present == 0, "a solid 3 half-widths nearer hides the mark: %u of %u visible",
                   s.present, s.sampled);
            EXPECT_RGB(f.out, 60, 64, 20 / 255.f, 40 / 255.f, 220 / 255.f, 1, "the solid covers the core");
            write_png("chevron_behind_sloped_solid.png", f.out);
        }
    }
}

// Spec 03: the producer sets newLayer on each path's first overlay segment, so
// two consecutive paths' chevrons never share a stencil layer. Path A and path
// B cross at (64, 64); their marks overlap there. B's mark must draw over A's
// (packet order) rather than be suppressed by single coverage.
void chevrons_of_two_paths_both_draw() {
    for (int translucent = 0; translucent < 2; ++translucent) {
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        const uint8_t core[4] = {200, 200, 200, 255};
        const uint8_t markA[4] = {200, 0, 0, 255}, markB[4] = {0, 0, 200, 255};
        const uint8_t tA[4] = {100, 0, 0, 128}, tB[4] = {0, 0, 100, 128};
        const uint8_t opaque = translucent ? 0 : D3_STROKE_OPAQUE;
        Packet p;
        // Path A: horizontal core, a mark with its tip at (64, 64).
        p.seg(p.at(16, 64, 10), 0.f, p.at(112, 64, 10), 10.f, 6.f, core, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
        p.seg(p.at(52, 52, 10), 4.f, p.at(64, 64, 10), 5.f, 3.f, translucent ? tA : markA,
              uint8_t(opaque | D3_STROKE_OVERLAY | D3_STROKE_NEW_LAYER));
        p.seg(p.at(64, 64, 10), 5.f, p.at(52, 76, 10), 4.f, 3.f, translucent ? tA : markA,
              uint8_t(opaque | D3_STROKE_OVERLAY));
        // Path B: vertical core, a mark with its tip at (64, 64) pointing down.
        p.seg(p.at(64, 16, 10), 0.f, p.at(64, 112, 10), 10.f, 6.f, core, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
        p.seg(p.at(52, 52, 10), 4.f, p.at(64, 64, 10), 5.f, 3.f, translucent ? tB : markB,
              uint8_t(opaque | D3_STROKE_OVERLAY | D3_STROKE_NEW_LAYER));
        p.seg(p.at(64, 64, 10), 5.f, p.at(76, 52, 10), 4.f, 3.f, translucent ? tB : markB,
              uint8_t(opaque | D3_STROKE_OVERLAY));
        REQUIRE_VOID(f.render(p));
        // (57, 57) lies on the shared arm (52,52)→(64,64) of both marks.
        if (!translucent) {
            EXPECT_RGB(f.out, 57, 57, 0.f, 0.f, 200 / 255.f, 1, "path B's opaque mark draws over path A's");
            EXPECT_RGB(f.out, 57, 71, 200 / 255.f, 0.f, 0.f, 1, "path A's own arm");
            EXPECT_RGB(f.out, 71, 57, 0.f, 0.f, 200 / 255.f, 1, "path B's own arm");
        } else {
            // (57, 57) is 7 px from both cores' centre lines (half-width 6), so
            // the background there is black. Premultiplied B over A: both blend.
            const float a = 128 / 255.f, k = 1.f - a, v = 100 / 255.f;
            float rgb[3] = {0.f, 0.f, 0.f};
            rgb[0] = v + k * rgb[0], rgb[1] = k * rgb[1], rgb[2] = k * rgb[2];  // A
            rgb[0] = k * rgb[0], rgb[1] = k * rgb[1], rgb[2] = v + k * rgb[2];  // B
            EXPECT_RGB(f.out, 57, 57, rgb[0], rgb[1], rgb[2], 1, "path B's translucent mark blends over path A's");
        }
    }
}

// Spec 02 § Single coverage: past 255 the stencil alone is cleared and the
// sequence restarts at 1. Layer 1 (ref 1) covers R1 only; layers 2..255 cover
// R2; layer 256 (ref 1 again, after the clear) covers R1 with two overlapping
// triangles. A missing clear suppresses layer 256 in R1 (stale 1 == ref 1);
// broken single coverage would blend it twice.
void stencil_sequence_wraps() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    const uint8_t half[4] = {0, 128, 0, 128}, faint[4] = {0, 0, 4, 4};
    Packet p;
    p.trans_rect(8, 8, 40, 40, 10.f, half, D3_RANGE_SINGLE_COVERAGE);  // layer 1: R1
    for (int i = 2; i <= 255; ++i) p.trans_rect(80, 80, 120, 120, 10.f, faint, D3_RANGE_SINGLE_COVERAGE);  // R2
    // Layer 256: two triangles each covering all of R1 (a 32 px square) with
    // margin, so every R1 pixel is covered by both.
    p.trans_tri(p.at(8, 8, 10), p.at(72, 8, 10), p.at(8, 72, 10), half);
    p.trans_tri(p.at(40, 40, 10), p.at(-24, 40, 10), p.at(40, -24, 10), half);
    p.close_range(D3_RANGE_SINGLE_COVERAGE);
    REQUIRE_VOID(f.render(p));
    const float a = 128 / 255.f, once = a + (1.f - a) * a;
    EXPECT_RGB(f.out, 24, 24, 0.f, once, 0.f, 1, "after the wrap: layer 256 blends once over layer 1");
    EXPECT_RGB(f.out, 12, 36, 0.f, once, 0.f, 1, "after the wrap, elsewhere in R1");
    // R2 only shows that layers 2..255 drew (254 faint blends accumulate). The
    // exact value depends on the rasterizer's fp16 blend rounding over 254
    // steps (WARP gives 0.969; round-to-nearest models give 0.983), so it is a
    // bound, not a value; single coverage itself is decided by R1 above.
    const float r2 = f.out.value(100, 100, 2);
    CHECKF(r2 > 0.9f && r2 < 1.f, "layers 2..255 all drew in R2: B = %.4f", double(r2));
}

// Spec 02 § Colour / tessellation conventions: winding is defined in world
// space ((b−a)×(c−a) outward), so a mirrored camera (det < 0) still draws a
// cube's outward faces and culls its back faces.
void mirrored_camera_culls_by_world_winding() {
    const uint8_t faces[6][3] = {{255, 255, 255}, {255, 0, 0}, {0, 255, 0}, {0, 255, 0}, {0, 0, 255}, {0, 0, 255}};
    for (int mirror = 0; mirror < 2; ++mirror) {
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        Packet c;
        if (mirror) c.h.viewProj[0] = -1.f;  // screen x = -world x: det < 0
        cube(c, {0, 0, 10}, 2.f, faces);
        REQUIRE_VOID(f.render(c));
        const float k = shade({0, 0, -1});
        // The front face (-z, white) is drawn; were the back face (+z, red)
        // drawn instead (culling inverted), the centre would read red.
        char what[64];
        std::snprintf(what, sizeof(what), "%s camera: front face", mirror ? "mirrored" : "normal");
        EXPECT_RGB(f.out, 64, 64, k, k, k, 1, what);
        // Light follows the camera basis; with the camera mirrored, "right" is
        // world -x, so the shade stays the same for the camera-facing face.
    }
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
    EXPECT_RGB(f.out, 60, 60, b[0], b[1], b[2], 1, "solid hides the chevron arm");
    EXPECT_RGB(f.out, 63, 64, b[0], b[1], b[2], 1, "solid hides the chevron tip");
    EXPECT_RGB(f.out, 84, 60, b[0], b[1], b[2], 1, "solid hides a translucent chevron");
    EXPECT_RGB(f.out, 52, 54, 10 / 255.f, 10 / 255.f, 10 / 255.f, 1, "chevron visible outside the solid");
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

// ---- T17: the world layer (spec 02 § World layer) ---------------------------------------------
//
// A synthetic scene depth at 1x (or 4x) samples: sky (d = 0) everywhere except a
// rectangle, which holds a surface at view depth zQuad. Marks are world solid
// rects unless a case says otherwise. Interior pixels only, as above.

struct QuadDepth { float x0, y0, x1, y1, d; };
float quad_depth_at(unsigned x, unsigned y, unsigned, void *user) {
    const QuadDepth &q = *static_cast<const QuadDepth *>(user);
    return x >= unsigned(q.x0) && x < unsigned(q.x1) && y >= unsigned(q.y0) && y < unsigned(q.y1) ? q.d : 0.f;
}
struct ConstDepth { float d; };
float const_depth_at(unsigned, unsigned, unsigned, void *user) {
    return static_cast<const ConstDepth *>(user)->d;
}

// A world mark straddling the occluder: hidden inside the quad's silhouette,
// drawn in the strips either side of it.
void world_occluded_case() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    QuadDepth quad{40, 40, 88, 88, scene_d(8.f)};
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, quad_depth_at, &quad));
    REQUIRE_VOID(depth.set() == D3_OK);
    Packet p;
    p.solid_rect(24, 48, 104, 80, 10.f, kRed);  // the mark, behind the quad
    all_world(p);
    REQUIRE_VOID(f.render(p));
    const float r = kRed[0] / 255.f;
    EXPECT_RGB(f.out, 64, 64, 0.f, 0.f, 0.f, 1, "behind the occluder: fully hidden");
    EXPECT_RGB(f.out, 30, 64, r, kRed[1] / 255.f, kRed[2] / 255.f, 1, "the strip left of the occluder");
    EXPECT_RGB(f.out, 96, 64, r, kRed[1] / 255.f, kRed[2] / 255.f, 1, "the strip right of the occluder");
    for (unsigned xy : {10u, 118u}) EXPECT_SAME(f.out, f.before, xy, xy, 0, "outside the mark");
    const D3Stats s = stats();
    CHECKF(s.sceneDepthState == 1 && s.sceneDepthW == kSize && s.sceneDepthH == kSize &&
           s.sceneDepthSamples == 1 && s.worldSkipped == 0,
           "scene depth valid and used: state %u, %ux%u, samples %u, skipped %u", s.sceneDepthState,
           s.sceneDepthW, s.sceneDepthH, s.sceneDepthSamples, s.worldSkipped);
    CHECKF(s.worldRecordsDrawn >= 6, "world records counted: %u", s.worldRecordsDrawn);
}

void world_hidden_behind_scene_depth() {
    // Quantified: no mask pixel inside the occluder's silhouette; every mask
    // pixel outside it drawn (the strips, as A18 measures them live).
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    QuadDepth quad{40, 40, 88, 88, scene_d(8.f)};
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, quad_depth_at, &quad));
    REQUIRE_VOID(depth.set() == D3_OK);
    Packet p;
    p.solid_rect(24, 48, 104, 80, 10.f, kRed);
    all_world(p);
    REQUIRE_VOID(f.render(p));
    const float r = kRed[0] / 255.f;
    unsigned inside = 0, outside = 0, outsideMask = 0;
    for (unsigned y = 50; y < 78; ++y)
        for (unsigned x = 26; x < 102; ++x) {
            const bool mask = f.out.value(x, y, 0) > 0.5f * r;
            // The wall's texels [40,88) map one-to-one onto pixels 40..87 (the
            // fragment's SV_Position is the pixel centre), so the classification
            // follows the texel bounds exactly.
            const bool inQuad = x >= 40 && x < 88;
            if (inQuad) inside += mask;
            else outside += 1, outsideMask += mask;
        }
    CHECKF(inside == 0, "no mask pixel inside the occluder: %u", inside);
    CHECKF(outsideMask == outside, "every mask pixel outside the occluder drawn: %u of %u", outsideMask, outside);
    write_png("world_hidden_behind_scene_depth.png", f.out);
}

void world_visible_in_front() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    QuadDepth quad{40, 40, 88, 88, scene_d(8.f)};
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, quad_depth_at, &quad));
    REQUIRE_VOID(depth.set() == D3_OK);
    Packet p;
    p.solid_rect(32, 48, 96, 80, 5.f, kRed);  // in front of the quad
    all_world(p);
    REQUIRE_VOID(f.render(p));
    const float r = kRed[0] / 255.f;
    EXPECT_RGB(f.out, 64, 64, r, kRed[1] / 255.f, kRed[2] / 255.f, 1, "in front: drawn over the occluder");
    EXPECT_RGB(f.out, 36, 64, r, kRed[1] / 255.f, kRed[2] / 255.f, 1, "in front, off the quad");
}

void overlay_ignores_scene_depth() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    ConstDepth all{scene_d(4.f)};  // a wall covering everything, nearer than both marks
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, const_depth_at, &all));
    REQUIRE_VOID(depth.set() == D3_OK);
    Packet p;
    p.solid_rect(32, 32, 96, 96, 10.f, kRed);  // overlay (x-ray), no layer bits
    REQUIRE_VOID(f.render(p));
    const float r = kRed[0] / 255.f;
    EXPECT_RGB(f.out, 64, 64, r, kRed[1] / 255.f, kRed[2] / 255.f, 1, "overlay ignores the scene depth");
    CHECKF(stats().worldSkipped == 0, "no world records, nothing skipped");
}

void world_slack_no_zfight() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    ConstDepth road{scene_d(10.f)};  // a surface at 10 m, everywhere
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, const_depth_at, &road));
    REQUIRE_VOID(depth.set() == D3_OK);
    Packet p;
    p.solid_rect(32, 40, 96, 60, 10.05f, kRed);   // 5 cm above the surface
    p.solid_rect(32, 68, 96, 88, 10.50f, kBlue);  // 50 cm above the surface
    all_world(p);
    REQUIRE_VOID(f.render(p));
    const float r = kRed[0] / 255.f;
    EXPECT_RGB(f.out, 64, 50, r, kRed[1] / 255.f, kRed[2] / 255.f, 1, "5 cm above the road: not cut (slack 0.10 m)");
    EXPECT_RGB(f.out, 64, 78, 0.f, 0.f, 0.f, 1, "50 cm above the road: cut");
}

// A surface `offset` metres behind (> 0) or in front of (< 0) a straight core a→b on the screen's
// centre row, per texel column: the view ray through the texel centre meets the core at view depth z.
struct CoreSurface { V3 a, b; float offset; };
float core_surface_at(unsigned x, unsigned, unsigned, void *user) {
    const CoreSurface &c = *static_cast<const CoreSurface *>(user);
    const float k = (float(x) + 0.5f) / 64.f - 1.f;
    const float u = (k * c.a.z - c.a.x) / ((c.b.x - c.a.x) - k * (c.b.z - c.a.z));
    if (!(u >= 0.f && u <= 1.f)) return 0.f;
    return scene_d(c.a.z + (c.b.z - c.a.z) * u + c.offset);
}

// Spec 02 § Strokes and caps: the core ends at the arrow's base, so the trimmed end and the arrow's base
// corners carry the depth of the segment at the base, not the tip's. On one long receding segment the
// tip is far behind the base. With the tip's depth there, a world core read metres too far away and the
// game's surface just behind the route hid it (tm-map-pack-presentations, 2026-11-27: the far half of a
// two-point route vanished while its arrow tip stayed). The core runs 5 m → 60 m over pixels 16 → 112;
// the arrow is 15.6 px long, so its base is at x 96.4, where the segment is about 21.5 m away.
void world_arrow_core_depth_on_receding_segment() {
    const float c = kCoreGrey[0] / 255.f;
    for (int variant = 0; variant < 2; ++variant) {
        const bool behind = variant == 0;
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        Packet p;
        CoreSurface surf{p.at(16, 64, 5.f), p.at(112, 64, 60.f), behind ? 1.f : -1.f};
        SceneDepth depth;
        REQUIRE_VOID(depth.create(kSize, kSize, 1, core_surface_at, &surf));
        REQUIRE_VOID(depth.set() == D3_OK);
        p.seg(surf.a, 0.f, surf.b, 73.5f, 3.f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER,
              uint16_t(D3_CAP_ARROW << 2));
        all_world(p);
        REQUIRE_VOID(f.render(p));
        unsigned core = 0, coreDrawn = 0;
        for (unsigned y : {63u, 64u})
            for (unsigned x = 20; x < 94; ++x) ++core, coreDrawn += f.out.value(x, y, 0) > 0.5f * c;
        // Inside the arrow: near its base (6.6 px half-width at x 100.5) and near its tip.
        const bool base = f.out.value(100, 61, 0) > 0.5f * c, tip = f.out.value(108, 64, 0) > 0.5f * c;
        if (behind) {
            CHECKF(coreDrawn == core, "surface 1 m behind the route: core drawn at %u of %u px", coreDrawn, core);
            CHECKF(base && tip, "surface 1 m behind the route: arrow drawn at its base (%d) and tip (%d)", base, tip);
            write_png("world_arrow_core_depth_on_receding_segment.png", f.out);
        } else {
            CHECKF(coreDrawn == 0, "surface 1 m in front of the route: core hidden, %u of %u px drawn", coreDrawn, core);
            CHECKF(!base && !tip, "surface 1 m in front of the route: arrow hidden at its base (%d) and tip (%d)", base, tip);
        }
    }
}

// Spec 02 § The depth test: a world-layer stroke is tested per fragment, at its own pixel and view depth, and
// so is each chevron wing. A surface nearer than the route over its lower rows cuts exactly those rows (and
// the chevron wing over them); the rows above, and the other wing, still draw. Testing at the centreline
// instead (f10a2f0) kept full width above a low road but cut occluders in blocks across the width (the
// School #01 start-block arch, user report, 2026-11-27), and no width-based tolerance is right at every
// camera angle (design review, 2026-11-27). Texel rows >= `row` hold the nearer surface.
struct BandDepth { unsigned row; float below, above; };
float band_depth_at(unsigned, unsigned y, unsigned, void *user) {
    const BandDepth &b = *static_cast<const BandDepth *>(user);
    return y >= b.row ? b.below : b.above;
}
void world_stroke_tested_per_fragment() {
    const float zLine = 10.f, ahead = 0.5f;  // 0.5 m nearer: beyond the 0.12 m slack at 10 m
    const float c = kCoreGrey[0] / 255.f;
    struct Case { const char *what; unsigned row; };
    // Row 66: the core's lower edge (rows 58..69 at half-width 6). Row 0: the whole width.
    const Case cases[2] = {{"surface in front of the lower edge only", 66}, {"surface in front of the whole width", 0}};
    for (const Case &k : cases) {
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        BandDepth band{k.row, scene_d(zLine - ahead), 0.f};
        SceneDepth depth;
        REQUIRE_VOID(depth.create(kSize, kSize, 1, band_depth_at, &band));
        REQUIRE_VOID(depth.set() == D3_OK);
        Packet p;
        p.seg(p.at(16, 64, zLine), 0.f, p.at(112, 64, zLine), 10.f, 6.f, kCoreGrey,
              D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
        // One chevron mark over it, tip at x 64 on the centreline, wings 12 px back and +-12 px across.
        p.seg(p.at(52, 52, zLine), 3.75f, p.at(64, 64, zLine), 5.f, 2.f, kMarkDark,
              uint8_t(D3_STROKE_OPAQUE | D3_STROKE_OVERLAY | D3_STROKE_NEW_LAYER));
        p.seg(p.at(64, 64, zLine), 5.f, p.at(52, 76, zLine), 3.75f, 2.f, kMarkDark,
              uint8_t(D3_STROKE_OPAQUE | D3_STROKE_OVERLAY | D3_STROKE_JOIN_AT_START));
        all_world(p);
        REQUIRE_VOID(f.render(p));
        unsigned edge = 0, edgeDrawn = 0, upper = 0, upperDrawn = 0;
        for (unsigned x = 80; x < 108; ++x) {
            for (unsigned y = 67; y < 69; ++y) ++edge, edgeDrawn += f.out.value(x, y, 0) > 0.5f * c;
            for (unsigned y = 60; y < 64; ++y) ++upper, upperDrawn += f.out.value(x, y, 0) > 0.5f * c;
        }
        // The mark's own colour (10/255), not merely dark: a hidden mark over a hidden core reads the
        // cleared black background.
        auto mark_at = [&](unsigned x, unsigned y) {
            const float v = f.out.value(x, y, 0);
            return v > 4.f / 255.f && v < kMarkPresentBelow;
        };
        const bool upperWing = mark_at(55, 55), lowerWing = mark_at(55, 73);
        CHECKF(edgeDrawn == 0, "%s: the rows behind it are cut (%u of %u px drawn)", k.what, edgeDrawn, edge);
        CHECKF(!lowerWing, "%s: the chevron wing behind it is cut", k.what);
        if (k.row) {
            CHECKF(upperDrawn == upper, "%s: the rows above still draw (%u of %u px)", k.what, upperDrawn, upper);
            CHECKF(upperWing, "%s: the other chevron wing still draws", k.what);
            write_png("world_stroke_tested_per_fragment.png", f.out);
        } else {
            CHECKF(upperDrawn == 0 && !upperWing, "%s: everything hidden (%u px, wing %d)", k.what, upperDrawn, upperWing);
        }
    }
}

// An occluder in front of a world stroke cuts it along the occluder's own silhouette, not in blocks across the
// stroke's width (user report, 2026-11-27: under the School #01 start-block arch the centreline test cut
// rectangles where the arch's post crosses the route, and a chevron there vanished whole). A diagonal band at
// 45 degrees, 2 m nearer than the route, crosses a 12 px core: the core's pixels outside the band are drawn
// and those inside it hidden, row by row.
struct DiagonalBand { float x0, width, d; };
float diagonal_band_at(unsigned x, unsigned y, unsigned, void *user) {
    const DiagonalBand &b = *static_cast<const DiagonalBand *>(user);
    const float u = float(x) + 0.5f - (float(y) + 0.5f);  // constant along 45-degree diagonals
    return u >= b.x0 && u < b.x0 + b.width ? b.d : 0.f;
}
void world_occluder_cuts_along_its_silhouette() {
    const float zLine = 10.f, c = kCoreGrey[0] / 255.f;
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    DiagonalBand band{0.f, 8.f, scene_d(zLine - 2.f)};  // x - y in [0, 8): through (64, 64) .. (72, 64)
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, diagonal_band_at, &band));
    REQUIRE_VOID(depth.set() == D3_OK);
    Packet p;
    p.seg(p.at(16, 64, zLine), 0.f, p.at(112, 64, zLine), 10.f, 6.f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
    all_world(p);
    REQUIRE_VOID(f.render(p));
    unsigned inBand = 0, inDrawn = 0, outBand = 0, outDrawn = 0;
    for (unsigned y = 60; y <= 67; ++y)        // inside the core's 12 px band (rows 58..69), off its edges
        for (unsigned x = 48; x < 88; ++x) {
            const float u = float(x) - float(y);
            if (u >= -1.f && u < 9.f && !(u >= 1.f && u < 7.f)) continue;  // the band's antialiasing margin
            const bool drawn = f.out.value(x, y, 0) > 0.5f * c, inside = u >= 1.f && u < 7.f;
            if (inside) ++inBand, inDrawn += drawn;
            else ++outBand, outDrawn += drawn;
        }
    CHECKF(inBand > 30 && inDrawn == 0, "behind the diagonal occluder: hidden (%u of %u px drawn)", inDrawn, inBand);
    CHECKF(outBand > 200 && outDrawn == outBand, "beside the diagonal occluder: drawn (%u of %u px)", outDrawn, outBand);
    write_png("world_occluder_cuts_along_its_silhouette.png", f.out);
}

// A path's own layers are ordered by depth ties: its halo (drawn after the opaque core, LESS) must stay
// behind the core, and its chevrons (LESS_EQUAL, pulled) in front. With the game's planes (near 0.05 m,
// far 50 km) a D24 step at 200 m is ~5 cm of view depth and float32 rounding of a long, thin segment's
// depth is a few steps, so exact ties broke both ways and striped a long single-segment route: halo through
// the core, core through the chevron (live, 2026-11-27, after the arrow-cap depth fix removed a bias that
// had hidden it). The core here runs 200 m → 215 m over pixels 4 → 124, with a halo, an arrow, and marks.
void path_layers_hold_order_at_distance() {
  struct Span { float z0, z1; };
  const Span spans[6] = {{200.f, 215.f}, {215.f, 200.f}, {600.f, 680.f}, {680.f, 600.f}, {2000.f, 2300.f}, {2300.f, 2000.f}};
  for (const Span &sp : spans) {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet p;
    p.h.nearZ = 0.05f, p.h.farZ = 50000.f;
    const V3 a = p.at(4, 64, sp.z0), b = p.at(124, 64, sp.z1);
    std::printf("  span %.0f m -> %.0f m\n", double(sp.z0), double(sp.z1));
    const uint8_t halo[4] = {4, 4, 5, 77};  // the dark halo ink at 0.3, premultiplied
    p.seg(a, 0.f, b, 260.f, 5.f, halo, D3_STROKE_NEW_LAYER, uint16_t(D3_CAP_ARROW << 2));
    p.seg(a, 0.f, b, 260.f, 3.5f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER, uint16_t(D3_CAP_ARROW << 2));
    // Marks every 24 px (tips on the centre line, wings 6 px back and ±6 px across), at the core's depth.
    auto zAt = [&](float px) {
        const float k = px / 64.f - 1.f, u = (k * a.z - a.x) / ((b.x - a.x) - k * (b.z - a.z));
        return a.z + (b.z - a.z) * u;
    };
    const float tips[4] = {28.f, 52.f, 76.f, 100.f};
    for (int i = 0; i < 4; ++i) {
        const float tip = tips[i], tail = tip - 6.f;
        p.seg(p.at(tail, 58, zAt(tail)), 0.f, p.at(tip, 64, zAt(tip)), 1.f, 1.5f, kMarkDark,
              uint8_t(D3_STROKE_OPAQUE | D3_STROKE_OVERLAY | (i ? 0 : D3_STROKE_NEW_LAYER)));
        p.seg(p.at(tip, 64, zAt(tip)), 1.f, p.at(tail, 70, zAt(tail)), 0.f, 1.5f, kMarkDark,
              uint8_t(D3_STROKE_OPAQUE | D3_STROKE_OVERLAY | D3_STROKE_JOIN_AT_START));
    }
    REQUIRE_VOID(f.render(p));
    const float core = kCoreGrey[0] / 255.f;
    unsigned band = 0, darkened = 0;
    for (unsigned y = 62; y <= 66; ++y)
        for (unsigned x = 8; x < 104; ++x) {
            bool nearMark = false;
            for (float t : tips) nearMark |= float(x) > t - 9.f && float(x) < t + 3.f;
            if (nearMark) continue;
            ++band;
            darkened += f.out.value(x, y, 0) < core - 4.f / 255.f;
        }
    CHECKF(band > 200 && darkened == 0, "the halo stays behind its core: %u of %u core px darkened", darkened, band);
    unsigned marks = 0, markShown = 0;
    for (float t : tips)
        for (int k = 1; k <= 4; ++k)
            for (int arm = 0; arm < 2; ++arm) {
                const int x = int(t) - k, y = 64 + (arm ? k : -k);
                ++marks, markShown += mark_present(f.out, x, y);
            }
    CHECKF(markShown == marks, "the chevrons stay in front of their core: %u of %u arm px shown", markShown, marks);
    if (sp.z0 == 200.f) write_png("path_layers_hold_order_at_distance.png", f.out);
  }
}

// Spec 02 § Strokes and caps: a round join's disc follows its segment's depth along the line. A disc flat at the
// joint's depth stands in front of the line on one side; the halo's disc is wider than the core's, so on a steep
// route (seen nearly end-on, each segment a few pixels long) its rim stood metres in front of the next segment's
// core and tinted it (live, School #01, a 17-point route end-on, 2026-11-27). The route here: 15 collinear
// segments of 4 m from 260 m to 200 m over pixels 30 -> 90, halo and core as the producer emits them, without
// and with an end arrow. The arrow (18 px; the halo's 26 px) is longer than the last span (4 px), so its overhang
// lies over earlier, farther spans, whose bodies own the core's pixels there (single coverage): an overhang flat
// at the span's start stood metres in front of them and the halo's darkened the core (live, the same route).
void path_joins_hold_order_end_on() {
  for (int arrow = 0; arrow < 2; ++arrow) {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet p;
    p.h.nearZ = 0.05f, p.h.farZ = 50000.f;
    const int n = 15;
    const V3 a = p.at(30, 64, 260.f), b = p.at(90, 64, 200.f);
    auto pt = [&](int i) {
        const float u = float(i) / float(n);
        return V3{a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u, a.z + (b.z - a.z) * u};
    };
    const uint8_t halo[4] = {4, 4, 5, 77};  // the dark halo ink at 0.3, premultiplied
    for (int layer = 0; layer < 2; ++layer)
        for (int i = 0; i < n; ++i)
            p.seg(pt(i), 4.f * float(i), pt(i + 1), 4.f * float(i + 1), layer ? 3.5f : 5.f, layer ? kCoreGrey : halo,
                  uint8_t((layer ? D3_STROKE_OPAQUE : 0) | (i ? D3_STROKE_JOIN_AT_START : D3_STROKE_NEW_LAYER)),
                  arrow && i == n - 1 ? uint16_t(D3_CAP_ARROW << 2) : uint16_t(0));
    REQUIRE_VOID(f.render(p));
    const float core = kCoreGrey[0] / 255.f;
    unsigned band = 0, darkened = 0;
    for (unsigned y = 62; y <= 66; ++y)
        for (unsigned x = 34; x < 87; ++x) {
            const bool dark = f.out.value(x, y, 0) < core - 4.f / 255.f;
            ++band, darkened += dark;
            if (dark && darkened <= 8) std::printf("  darkened (%u, %u): %.3f\n", x, y, double(f.out.value(x, y, 0)));
        }
    CHECKF(band > 200 && darkened == 0, "%s: the halo stays behind the core: %u of %u core px darkened",
           arrow ? "with an end arrow" : "join discs", darkened, band);
    if (arrow) write_png("path_joins_hold_order_end_on.png", f.out);
  }
  // Steeply foreshortened single spans (re-review round 2, 2026-11-27): 4 px from 10 m to 5 m, so the depth line
  // past the end runs off the far plane within the arrow and the caps. The halo's arrow and caps, wider than the
  // core's, must still stay behind the core over every core pixel: end arrows, start arrows, and round caps.
  struct Cap { const char *what; uint16_t caps; bool reverse; };
  const Cap caps[3] = {{"end arrow", uint16_t(D3_CAP_ARROW << 2), false},
                       {"start arrow", uint16_t(D3_CAP_ARROW), true},
                       {"round caps", uint16_t(D3_CAP_ROUND | (D3_CAP_ROUND << 2)), false}};
  for (const Cap &k : caps) {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet p;
    p.h.nearZ = 0.05f, p.h.farZ = 50000.f;
    V3 a = p.at(60, 64, 10.f), b = p.at(64, 64, 5.f);
    if (k.reverse) std::swap(a, b);
    const uint8_t halo[4] = {4, 4, 5, 77};
    p.seg(a, 0.f, b, 5.f, 5.f, halo, D3_STROKE_NEW_LAYER, k.caps);
    p.seg(a, 0.f, b, 5.f, 3.f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER, k.caps);
    REQUIRE_VOID(f.render(p));
    // Before (no halo): the core's own coverage; then every covered pixel must read the core's colour.
    Frame bare(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet q = p;
    q.strokes.erase(q.strokes.begin());
    REQUIRE_VOID(bare.render(q));
    const float core = kCoreGrey[0] / 255.f;
    unsigned covered = 0, darkened = 0;
    for (unsigned y = 50; y < 80; ++y)
      for (unsigned x = 30; x < 100; ++x) {
        if (bare.out.value(x, y, 0) < core - 1.f / 255.f) continue;  // not fully core (outside, or an edge)
        ++covered, darkened += f.out.value(x, y, 0) < core - 4.f / 255.f;
      }
    CHECKF(covered > 20 && darkened == 0, "%s on a foreshortened span: the halo stays behind the core at %u of %u px",
           k.what, covered - darkened, covered);
  }
}

// The private overlay's MSAA depth stays per sample for strokes (review round 3, 2026-11-27): a stroke that is
// in front of a sloped solid at every sample keeps every interior pixel. The core runs 10 m -> 5 m over 4 px;
// the solid under it is the same plane, nudged 1e-4 farther in NDC depth (about 940 D24 steps). A pixel-rate
// SV_Depth broadcast the pixel centre's depth to all samples and lost half of each interior pixel.
void stroke_msaa_depth_per_sample() {
    // The defect only exists with several samples per pixel: at 1x the pixel centre is the only sample.
    CHECKF(stats().msaa == 4, "the overlay is bound at 4x MSAA (got %u): this regression needs it", stats().msaa);
    if (stats().msaa != 4) return;
    const uint8_t blue[3] = {20, 40, 220};
    for (int translucent = 0; translucent < 2; ++translucent) {
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        Packet p;
        p.h.nearZ = 0.05f, p.h.farZ = 50000.f;
        const float n = 0.05f, fz = 50000.f, k = fz / (fz - n);
        // A view depth whose NDC depth is 1e-4 farther than the stroke's at view depth z.
        auto farther = [&](float z) { const float d = (z - n) * k / z + 1e-4f; return n * k / (k - d); };
        const V3 a = p.at(60, 64, 10.f), b = p.at(64, 64, 5.f);
        // The solid: a quad following the same line, 20 px tall, its depth per column from the stroke's own line.
        for (float x = 60.f; x < 64.f; x += 1.f) {  // within the stroke's span: the line is defined there
            auto zAt = [&](float px) {
                const float kk = px / 64.f - 1.f, u = (kk * a.z - a.x) / ((b.x - a.x) - kk * (b.z - a.z));
                return a.z + (b.z - a.z) * u;
            };
            const float z0 = farther(zAt(x)), z1 = farther(zAt(x + 1.f));
            p.solid_quad(p.at(x, 54, z0), p.at(x + 1.f, 54, z1), p.at(x + 1.f, 74, z1), p.at(x, 74, z0), blue, {0, 0, 0});
        }
        const uint8_t tcore[4] = {100, 100, 100, 128};
        p.seg(a, 0.f, b, 5.f, 3.f, translucent ? tcore : kCoreGrey,
              uint8_t(translucent ? D3_STROKE_NEW_LAYER : D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER));
        REQUIRE_VOID(f.render(p));
        const float want = translucent ? 100.f / 255.f + 0.5f * blue[0] / 255.f : kCoreGrey[0] / 255.f;
        unsigned interior = 0, full = 0;
        for (unsigned y = 63; y <= 64; ++y)
            for (unsigned x = 61; x <= 62; ++x) ++interior, full += std::fabs(f.out.value(x, y, 0) - want) < 6.f / 255.f;
        CHECKF(full == interior, "%s stroke in front of a sloped solid keeps every interior pixel whole: %u of %u",
               translucent ? "a translucent" : "an opaque", full, interior);
    }
}

// Spec 02 "Path layer depth": only a halo of an opaque core is pushed behind it. A translucent core (a path below
// alpha 1, with no opaque core under it), a translucent ring and blended chevrons write no depth and tie with
// nothing, so they keep their own depth. 15 m in front of a solid at 2 km (about 3 D24 steps with the game's
// planes) they stay visible; a 4-step push hid them (Codex review, 2026-11-27). And a halo near the far plane is
// never pushed onto it: at 45 km its rim still passes the cleared depth.
void blended_strokes_keep_their_depth() {
    {
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        Packet p;
        p.h.nearZ = 0.05f, p.h.farZ = 50000.f;
        const float z = 2000.f;
        p.solid_rect(4, 4, 124, 124, z + 15.f, kBlue);  // about 3 D24 steps behind the strokes
        const uint8_t tcore[4] = {100, 100, 100, 128}, tmark[4] = {5, 5, 5, 128};  // alpha 0.5, premultiplied
        p.seg(p.at(16, 40, z), 0.f, p.at(112, 40, z), 100.f, 4.f, tcore, D3_STROKE_NEW_LAYER);
        p.seg(p.at(56, 32, z), 40.f, p.at(64, 40, z), 50.f, 1.5f, tmark, D3_STROKE_OVERLAY | D3_STROKE_NEW_LAYER);
        p.seg(p.at(64, 40, z), 50.f, p.at(56, 48, z), 40.f, 1.5f, tmark, D3_STROKE_OVERLAY | D3_STROKE_JOIN_AT_START);
        // A ring as Circle() emits it below alpha 1: a closed loop of joined, blended segments.
        const float ring[5][2] = {{40, 72}, {88, 72}, {88, 112}, {40, 112}, {40, 72}};
        for (int i = 0; i < 4; ++i)
            p.seg(p.at(ring[i][0], ring[i][1], z), float(i), p.at(ring[i + 1][0], ring[i + 1][1], z), float(i + 1),
                  3.f, tcore, uint8_t(D3_STROKE_JOIN_AT_START | (i ? 0 : D3_STROKE_NEW_LAYER)));
        REQUIRE_VOID(f.render(p));
        const float solidR = kBlue[0] / 255.f, coreR = f.out.value(30, 40, 0), markR = f.out.value(61, 38, 0);
        CHECKF(coreR > solidR + 0.2f, "a translucent core 15 m in front of a solid at 2 km is drawn: red %.3f over %.3f",
               double(coreR), double(solidR));
        CHECKF(f.out.value(64, 72, 0) > solidR + 0.2f && f.out.value(88, 92, 0) > solidR + 0.2f,
               "a translucent ring there is drawn: red %.3f, %.3f", double(f.out.value(64, 72, 0)),
               double(f.out.value(88, 92, 0)));
        CHECKF(markR < coreR - 0.1f && markR > solidR + 0.05f, "its blended chevron draws over it: red %.3f (core %.3f)",
               double(markR), double(coreR));
        write_png("blended_strokes_keep_their_depth.png", f.out);
    }
    {
        // A translucent path and an opaque path (no halos) that share their first span and then branch. The
        // translucent one is not the opaque one's halo, so its branch keeps its depth too (re-review, 2026-11-27).
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        Packet p;
        p.h.nearZ = 0.05f, p.h.farZ = 50000.f;
        const float z = 2000.f;
        p.solid_rect(4, 4, 124, 124, z + 15.f, kBlue);
        const uint8_t tcore[4] = {100, 100, 100, 128};
        const V3 s0 = p.at(16, 40, z), s1 = p.at(48, 40, z);
        p.seg(s0, 0.f, s1, 10.f, 4.f, tcore, D3_STROKE_NEW_LAYER);
        p.seg(s1, 10.f, p.at(112, 104, z), 40.f, 4.f, tcore, D3_STROKE_JOIN_AT_START);
        p.seg(s0, 0.f, s1, 10.f, 4.f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
        p.seg(s1, 10.f, p.at(112, 40, z), 40.f, 4.f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_JOIN_AT_START);
        REQUIRE_VOID(f.render(p));
        const float solidR = kBlue[0] / 255.f, branchR = f.out.value(80, 72, 0);
        CHECKF(branchR > solidR + 0.2f, "a translucent path sharing only its first span with an opaque one keeps its "
               "branch in front of the solid: red %.3f over %.3f", double(branchR), double(solidR));
    }
    {
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        Packet p;
        p.h.nearZ = 0.05f, p.h.farZ = 50000.f;
        const uint8_t halo[4] = {77, 77, 77, 77};  // white at 0.3, premultiplied: its rim shows on black
        const V3 a = p.at(16, 64, 45000.f), b = p.at(112, 64, 45000.f);
        p.seg(a, 0.f, b, 100.f, 8.f, halo, D3_STROKE_NEW_LAYER);
        p.seg(a, 0.f, b, 100.f, 3.f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
        REQUIRE_VOID(f.render(p));
        const float upper = f.out.value(64, 58, 0), lower = f.out.value(64, 69, 0);
        CHECKF(upper > 0.2f && lower > 0.2f, "a halo at 45 km keeps its rim over the cleared depth: %.3f, %.3f",
               double(upper), double(lower));
        EXPECT_RGB(f.out, 64, 64, kCoreGrey[0] / 255.f, kCoreGrey[1] / 255.f, kCoreGrey[2] / 255.f, 1,
                   "its core in front of it");
    }
}

// Spec 02 § Strokes and caps: an arrow longer than its segment's screen length (a short last span, a small reveal,
// foreshortening) follows the segment's depth over the segment and takes the other end's depth past it. Before,
// its base corners took the other end's depth at the base, a full arrow length back, so depth and test point slid
// along the segment (Codex review, 2026-11-27). The segment runs x 60 -> 70 at 5 m -> 10 m with a 15.6 px arrow,
// over a game surface (world) or a Draw3D solid (private depth) at 7 m: the line is in front of it for pixels
// x <= 65 and behind it from x 66.
void short_arrow_follows_its_segment() {
    struct Case { const char *what; uint16_t caps; };
    const Case cases[3] = {{"end arrow", uint16_t(D3_CAP_ARROW << 2)},
                           {"start arrow", uint16_t(D3_CAP_ARROW)},
                           {"both arrows", uint16_t(D3_CAP_ARROW | (D3_CAP_ARROW << 2))}};
    const float c = kCoreGrey[0] / 255.f;
    for (const Case &k : cases)
        for (int world = 0; world < 2; ++world) {
            Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
            Packet p;
            ConstDepth wall{scene_d(7.f)};
            SceneDepth depth;
            if (world) {
                REQUIRE_VOID(depth.create(kSize, kSize, 1, const_depth_at, &wall));
                REQUIRE_VOID(depth.set() == D3_OK);
            } else {
                p.solid_rect(40, 40, 100, 90, 7.f, kBlue);
            }
            p.seg(p.at(60, 64, 5.f), 0.f, p.at(70, 64, 10.f), 5.f, 3.f, kCoreGrey,
                  D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER, k.caps);
            if (world) all_world(p);
            REQUIRE_VOID(f.render(p));
            unsigned nearDrawn = 0, farDrawn = 0;
            for (unsigned y : {63u, 64u}) {
                for (unsigned x = 62; x <= 64; ++x) nearDrawn += f.out.value(x, y, 0) > 0.5f * c;
                for (unsigned x = 67; x <= 68; ++x) farDrawn += f.out.value(x, y, 0) > 0.5f * c;
            }
            CHECKF(nearDrawn == 6 && farDrawn == 0,
                   "%s over a %s at 7 m: drawn where the line is in front (%u of 6 px), hidden where behind (%u of 4)",
                   k.what, world ? "game surface" : "Draw3D solid", nearDrawn, farDrawn);
            if (world && k.caps == uint16_t(D3_CAP_ARROW << 2)) write_png("short_arrow_follows_its_segment.png", f.out);
        }
    // A segment along a view ray projects to one point: its whole arrow is overhang, at the other end's depth
    // (re-review, 2026-11-27). Both ends at pixel (70, 64), 5 m and 10 m, so the fallback tangent is +x. An end
    // arrow (tip on the second end) lies over x 54.4 .. 70 at 5 m, in front of the 7 m surface. A start arrow
    // (tip on the first end) points the other way, over x 70 .. 85.6, at 10 m, behind it.
    for (int world = 0; world < 2; ++world)
        for (int end = 0; end < 2; ++end) {
            Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
            Packet p;
            ConstDepth wall{scene_d(7.f)};
            SceneDepth depth;
            if (world) {
                REQUIRE_VOID(depth.create(kSize, kSize, 1, const_depth_at, &wall));
                REQUIRE_VOID(depth.set() == D3_OK);
            } else {
                p.solid_rect(40, 40, 100, 90, 7.f, kBlue);
            }
            p.seg(p.at(70, 64, 5.f), 0.f, p.at(70, 64, 10.f), 5.f, 3.f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER,
                  end ? uint16_t(D3_CAP_ARROW << 2) : uint16_t(D3_CAP_ARROW));
            if (world) all_world(p);
            REQUIRE_VOID(f.render(p));
            unsigned drawn = 0;
            for (unsigned y : {63u, 64u})
                for (unsigned k = 0; k < 5; ++k) drawn += f.out.value(end ? 58 + 2 * k : 74 + 2 * k, y, 0) > 0.5f * c;
            const bool want = end;
            CHECKF(want ? drawn == 10 : drawn == 0, "%s arrow on a point-projected segment over a %s at 7 m: %s (%u of 10 px)",
                   end ? "an end" : "a start", world ? "game surface" : "Draw3D solid", want ? "drawn" : "hidden", drawn);
        }
    // The control for the start arrow's samples: with the depths swapped (first end at 5 m) it is drawn there.
    {
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        Packet p;
        p.solid_rect(40, 40, 100, 90, 7.f, kBlue);
        p.seg(p.at(70, 64, 10.f), 0.f, p.at(70, 64, 5.f), 5.f, 3.f, kCoreGrey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER,
              uint16_t(D3_CAP_ARROW));
        REQUIRE_VOID(f.render(p));
        unsigned drawn = 0;
        for (unsigned y : {63u, 64u})
            for (unsigned k = 0; k < 5; ++k) drawn += f.out.value(74 + 2 * k, y, 0) > 0.5f * c;
        CHECKF(drawn == 10, "control: a start arrow on a point-projected segment at 5 m covers the samples (%u of 10)",
               drawn);
    }
}

// Multisampled scene depth (spec 02 § The depth test, MSAA). Content is
// geometry (fix round 1): a full-screen triangle at the wall's z covers every
// sample; the mixed case puts a full-screen floor at 20 m under a diagonal
// half-plane triangle at 8 m, whose edge cuts the straddling texels per
// sample (some samples 8 m, some 20 m — rasterisation itself is per sample,
// so no sub-pixel geometry or SV_SampleIndex is needed). The third case is a
// regression guard against a narrow d-band shortcut in the shader (fix round
// 1 removed exactly such a leftover probe, which hid only for d in
// (0.05, 0.07)): a wall at 20 m cuts a mark at 40 m at d ~ 0.020, far outside
// that band.
void world_msaa_all_samples_rule() {
    int casesRan = 0;
    for (int variant = 0; variant < 3; ++variant) {
        const bool mixed = variant == 0;
        const float markZ = variant == 2 ? 40.f : 10.f;
        const float wallZ = variant == 2 ? scene_d(20.f) : scene_d(8.f);
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        SceneDepth depth;
        unsigned n = 0;
        for (const auto &[c, fmt] : {std::pair<unsigned, unsigned>{4, 0}, {8, 0}, {2, DXGI_FORMAT_R32G8X24_TYPELESS},
                                     {2, 0}}) {
            if (!depth.create(kSize, kSize, c, nullptr, nullptr, fmt)) {
                SKIPF("%ux MSAA depth create failed (rasterizer)", c);
                continue;
            }
            n = c;
            break;
        }
        if (!n) {
            if (GetEnvironmentVariableA("DRAW3D_ALLOW_MS_SKIP", nullptr, 0)) {
                SKIP("no MSAA depth texture on this rasterizer (DRAW3D_ALLOW_MS_SKIP)");
                return;
            }
            CHECKF(n > 0,
                   "no MSAA depth texture rendered on this rasterizer; the all-samples rule went unexercised "
                   "(set DRAW3D_ALLOW_MS_SKIP to opt out)");
            return;
        }
        // Mixed: a 20 m floor everywhere and the 8 m wall on the lower-left
        // half-plane, so texels along the diagonal hold both depths.
        if (!depth.fill_geometry(mixed ? scene_d(20.f) : wallZ, mixed, scene_d(8.f))) {
            SKIPF("%ux MSAA depth fill failed (rasterizer)", n);
            continue;
        }
        unsigned char s0, s1, s2, s3;
        if (!depth.sample_check(s0, s1, s2, s3)) {
            SKIPF("%ux MSAA depth check failed (rasterizer)", n);
            continue;
        }
        const unsigned char floorByte = (unsigned char)(scene_d(20.f) * 255.f + 0.5f);  // the far depth
        const unsigned char wallByte = (unsigned char)(scene_d(8.f) * 255.f + 0.5f);    // the near depth
        std::printf("  ms samples %ux variant %d: bytes %u/%u/%u/%u (floor %u wall %u)\n", n, variant, s0, s1, s2,
                    s3, floorByte, wallByte);
        if (mixed) {
            const bool someNear = s0 >= wallByte - 2 || s1 >= wallByte - 2 || s2 >= wallByte - 2
                || s3 >= wallByte - 2;
            const bool someFar = s0 <= floorByte + 2 || s1 <= floorByte + 2 || s2 <= floorByte + 2
                || s3 <= floorByte + 2;
            if (!someNear || !someFar) {  // the centre texel is not straddling after all
                SKIPF("%ux diagonal edge did not straddle the centre texel (rasterizer)", n);
                continue;
            }
        }
        REQUIRE_VOID(depth.set() == D3_OK);
        CHECKF(stats().sceneDepthState == 1 && stats().sceneDepthSamples == n && stats().sceneDepthW == kSize,
               "the DLL sees the scene depth: state %u samples %u w %u", stats().sceneDepthState,
               stats().sceneDepthSamples, stats().sceneDepthW);
        Packet p;
        p.solid_rect(24, 48, 104, 80, markZ, kRed);
        all_world(p);
        REQUIRE_VOID(f.render(p));
        const float r = kRed[0] / 255.f;
        if (mixed) {
            // Left of the diagonal every sample is the 8 m wall (nearer than the
            // 10 m mark): cut. Right of it every texel keeps a 20 m (farther)
            // sample: visible, however near the others are.
            EXPECT_RGB(f.out, 40, 64, 0.f, 0.f, 0.f, 1, "all samples nearer: cut");
            EXPECT_RGB(f.out, 48, 64, 0.f, 0.f, 0.f, 1, "cut on the wall side");
            EXPECT_RGB(f.out, 80, 64, r, kRed[1] / 255.f, kRed[2] / 255.f, 1,
                       "a texel with a farther sample does not cut (every sample must be nearer)");
            EXPECT_RGB(f.out, 88, 64, r, kRed[1] / 255.f, kRed[2] / 255.f, 1, "visible on the floor side");
            EXPECT_RGB(f.out, 64, 64, r, kRed[1] / 255.f, kRed[2] / 255.f, 1,
                       "the mixed centre texel stays visible: one farther sample rescues it "
                       "(hides only when EVERY sample is nearer — an inverted max rule renders it black)");
            CHECKF(stats().sceneDepthSamples == n, "scene depth samples reported: %u", stats().sceneDepthSamples);
            ++casesRan;
        } else if (variant == 1) {
            EXPECT_RGB(f.out, 64, 64, 0.f, 0.f, 0.f, 1, "all four samples nearer: cut");
        } else {
            EXPECT_RGB(f.out, 64, 64, 0.f, 0.f, 0.f, 1, "wall at 20 m cuts a mark at 40 m (d outside any band)");
            EXPECT_RGB(f.out, 30, 55, 0.f, 0.f, 0.f, 1, "the 20 m wall cuts everywhere it covers");
        }
        ++casesRan;
    }
    // N2 (re-review): a rasterizer may create MSAA depth yet fail the fill, the
    // per-sample readback or the straddle for every variant; that skips the rule
    // entirely, so it is gated exactly like the create ladder.
    if (!casesRan) {
        if (GetEnvironmentVariableA("DRAW3D_ALLOW_MS_SKIP", nullptr, 0)) {
            SKIP("every MSAA variant skipped (fill/check/straddle; DRAW3D_ALLOW_MS_SKIP)");
            return;
        }
        CHECKF(casesRan > 0,
               "no MSAA variant completed (fill/check/straddle all skipped); the all-samples rule went "
               "unexercised (set DRAW3D_ALLOW_MS_SKIP to opt out)");
    }
}

// I2 (fix round 1): the game's real 1x family, R32G8X24_TYPELESS, through the
// DLL's R32_FLOAT_X8X24_TYPELESS SRV — occlusion and slack on it, not just the
// plain R32 family.
void world_r32g8x24_one_x() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    ConstDepth road{scene_d(10.f)};
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, const_depth_at, &road, DXGI_FORMAT_R32G8X24_TYPELESS));
    REQUIRE_VOID(depth.set() == D3_OK);
    Packet p;
    p.solid_rect(32, 40, 96, 60, 10.05f, kRed);   // 5 cm above the surface
    p.solid_rect(32, 68, 96, 88, 10.50f, kBlue);  // 50 cm above the surface
    all_world(p);
    REQUIRE_VOID(f.render(p));
    const float r = kRed[0] / 255.f;
    EXPECT_RGB(f.out, 64, 50, r, kRed[1] / 255.f, kRed[2] / 255.f, 1, "packed 1x: 5 cm above the road stays (slack)");
    EXPECT_RGB(f.out, 64, 78, 0.f, 0.f, 0.f, 1, "packed 1x: 50 cm above the road is cut");
    CHECKF(stats().sceneDepthFormat == DXGI_FORMAT_R32G8X24_TYPELESS, "reported format %u", stats().sceneDepthFormat);
}

void world_skipped_without_view() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    Packet p;
    p.solid_rect(32, 32, 96, 96, 10.f, kRed);  // world: skipped, no view
    const uint8_t grey[4] = {kGrey[0], kGrey[1], kGrey[2], 255};
    p.seg(p.at(16, 110, 10), 0.f, p.at(112, 110, 10), 10.f, 4.f, grey, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER);
    for (auto &v : p.solid) v.layer = 1;  // only the rect is world; the stroke stays overlay
    REQUIRE_VOID(f.render(p));
    const unsigned skipped0 = stats().worldSkipped;  // a lifetime counter: count deltas
    REQUIRE_VOID(f.render(p));                       // the same packet again: one more skip
    CHECKF(stats().worldSkipped == skipped0 + 1 && stats().sceneDepthState == 0,
           "no view: worldSkipped %u, state %u", stats().worldSkipped, stats().sceneDepthState);
    EXPECT_RGB(f.out, 64, 64, 0.f, 0.f, 0.f, 1, "the world rect is skipped, not drawn x-ray");
    const float g = kGrey[0] / 255.f;
    EXPECT_RGB(f.out, 64, 110, g, g, g, 1, "the overlay stroke still draws");
    // A valid view arrives: the same packet draws, and the skip count stops.
    ConstDepth sky{0.f};
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, const_depth_at, &sky));
    REQUIRE_VOID(depth.set() == D3_OK);
    REQUIRE_VOID(f.render(p));
    CHECKF(stats().worldSkipped == skipped0 + 1 && stats().sceneDepthState == 1, "view set: drawn, no new skip");
    EXPECT_RGB(f.out, 64, 64, kRed[0] / 255.f, kRed[1] / 255.f, kRed[2] / 255.f, 1, "the world rect draws");
}

// The scene band (spec 02 § Checks in the DLL): the aspect ratio within 1% of
// the packet viewport, a linear scale in [0.5, 2.0]. Out of band, every world
// record is skipped for that frame; a half-size depth is in band and still cuts.
// A wall over the middle third of the scene, in scene texels, so any band size
// hides the rect's centre while its left strip stays over sky.
struct FracWall { unsigned w, h; float d; };
float frac_wall_at(unsigned x, unsigned y, unsigned, void *user) {
    const FracWall &fw = *static_cast<const FracWall *>(user);
    return x >= fw.w / 3 && x < fw.w * 2 / 3 && y >= fw.h / 3 && y < fw.h * 2 / 3 ? fw.d : 0.f;
}
void world_out_of_band_skipped() {
    struct Case { unsigned w, h; const char *what; bool inBand; };
    const Case cases[] = {{51, 51, "scale 0.40", false},
                          {269, 269, "scale 2.10", false},
                          {128, 131, "aspect +2.3%", false},
                          {64, 64, "scale 0.50 (the band edge)", true}};
    for (const Case &c : cases) {
        Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
        FracWall wall{c.w, c.h, scene_d(8.f)};
        SceneDepth depth;
        REQUIRE_VOID(depth.create(c.w, c.h, 1, frac_wall_at, &wall));
        REQUIRE_VOID(depth.set() == D3_OK);
        Packet p;
        p.solid_rect(24, 48, 104, 80, 10.f, kRed);
        all_world(p);
        const unsigned skipped0 = stats().worldSkipped;  // a lifetime counter: count deltas
        REQUIRE_VOID(f.render(p));
        const float r = kRed[0] / 255.f;
        char what[80];
        std::snprintf(what, sizeof(what), "%s: state %u", c.what, stats().sceneDepthState);
        if (c.inBand) {
            // The wall covers the scene's middle third: the rect's centre hides,
            // its left strip is over sky and draws.
            EXPECT_RGB(f.out, 64, 64, 0.f, 0.f, 0.f, 1, what);
            EXPECT_RGB(f.out, 30, 64, r, kRed[1] / 255.f, kRed[2] / 255.f, 1, "in band: the strip still draws");
            CHECKF(stats().sceneDepthState == 1 && stats().worldSkipped == skipped0, "%s: state 1, no skip", c.what);
        } else {
            // Out of band the records are skipped, never drawn x-ray (spec 02).
            EXPECT_RGB(f.out, 64, 64, 0.f, 0.f, 0.f, 1, what);
            EXPECT_RGB(f.out, 30, 64, 0.f, 0.f, 0.f, 1, "out of band: the strip does not draw either");
            CHECKF(stats().sceneDepthState == 3 && stats().worldSkipped == skipped0 + 1,
                   "%s: out of band, skipped", c.what);
        }
    }
}

// Both layers share the private overlay depth (spec 02 § The depth test, Writing
// depth): an overlay solid in front of a world solid hides it, with an all-sky
// scene depth so the world record itself draws.
void world_and_overlay_share_private_depth() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    ConstDepth sky{0.f};
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, const_depth_at, &sky));
    REQUIRE_VOID(depth.set() == D3_OK);
    Packet p;
    p.solid_rect(24, 48, 104, 80, 10.f, kRed);  // world, behind
    all_world(p);
    p.solid_rect(40, 56, 88, 72, 5.f, kBlue);   // overlay, in front
    REQUIRE_VOID(f.render(p));
    EXPECT_RGB(f.out, 30, 64, kRed[0] / 255.f, kRed[1] / 255.f, kRed[2] / 255.f, 1, "the world strip, cut by the sky only");
    EXPECT_RGB(f.out, 64, 64, kBlue[0] / 255.f, kBlue[1] / 255.f, kBlue[2] / 255.f, 1,
               "the overlay quad in front hides the world quad (shared private depth)");
}

// d = 0 is the cleared sky and never occludes (spec 02 § The depth test).
void scene_depth_d0_is_sky() {
    Frame f(DXGI_FORMAT_R16G16B16A16_FLOAT, 0.f);
    ConstDepth sky{0.f};
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, const_depth_at, &sky));
    REQUIRE_VOID(depth.set() == D3_OK);
    Packet p;
    p.solid_rect(32, 32, 96, 96, 90.f, kRed);  // near the far plane, still unoccluded
    all_world(p);
    REQUIRE_VOID(f.render(p));
    const unsigned skipped0 = stats().worldSkipped;  // a lifetime counter: count deltas
    REQUIRE_VOID(f.render(p));
    unsigned mask = 0, total = 0;
    for (unsigned y = 34; y < 94; ++y)
        for (unsigned x = 34; x < 94; ++x) {
            ++total;
            mask += f.out.value(x, y, 0) > 0.4f;  // kRed's red channel; the sky hides nothing
        }
    CHECKF(total > 3000 && mask == total, "an all-sky depth hides nothing: %u of %u px", mask, total);
    CHECKF(stats().sceneDepthState == 1 && stats().worldSkipped == skipped0, "sky is a valid view, not a skip");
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
    rt::run("solid_box_readback", solid_box_readback);
    rt::run("translucent_premul_over", translucent_premul_over);
    rt::run("stencil_no_double_alpha_at_joint", stencil_no_double_alpha_at_joint);
    rt::run("chevron_visible_over_opaque_core", chevron_visible_over_opaque_core);
    rt::run("chevron_on_receding_core", chevron_on_receding_core);
    rt::run("chevron_far_clip_matches_core", chevron_far_clip_matches_core);
    rt::run("chevron_behind_sloped_solid", chevron_behind_sloped_solid);
    rt::run("chevrons_of_two_paths_both_draw", chevrons_of_two_paths_both_draw);
    rt::run("stencil_sequence_wraps", stencil_sequence_wraps);
    rt::run("mirrored_camera_culls_by_world_winding", mirrored_camera_culls_by_world_winding);
    rt::run("nearer_solid_hides_chevron", nearer_solid_hides_chevron);
    rt::run("caps_and_dashes", caps_and_dashes);
    rt::run("world_occluded_case", world_occluded_case);
    rt::run("world_hidden_behind_scene_depth", world_hidden_behind_scene_depth);
    rt::run("world_visible_in_front", world_visible_in_front);
    rt::run("overlay_ignores_scene_depth", overlay_ignores_scene_depth);
    rt::run("world_slack_no_zfight", world_slack_no_zfight);
    rt::run("world_arrow_core_depth_on_receding_segment", world_arrow_core_depth_on_receding_segment);
    rt::run("world_stroke_tested_per_fragment", world_stroke_tested_per_fragment);
    rt::run("world_occluder_cuts_along_its_silhouette", world_occluder_cuts_along_its_silhouette);
    rt::run("path_layers_hold_order_at_distance", path_layers_hold_order_at_distance);
    rt::run("path_joins_hold_order_end_on", path_joins_hold_order_end_on);
    rt::run("stroke_msaa_depth_per_sample", stroke_msaa_depth_per_sample);
    rt::run("blended_strokes_keep_their_depth", blended_strokes_keep_their_depth);
    rt::run("short_arrow_follows_its_segment", short_arrow_follows_its_segment);
    rt::run("world_msaa_all_samples_rule", world_msaa_all_samples_rule);
    rt::run("world_r32g8x24_one_x", world_r32g8x24_one_x);
    rt::run("world_skipped_without_view", world_skipped_without_view);
    rt::run("world_out_of_band_skipped", world_out_of_band_skipped);
    rt::run("world_and_overlay_share_private_depth", world_and_overlay_share_private_depth);
    rt::run("scene_depth_d0_is_sky", scene_depth_d0_is_sky);
    rt::run("composite_each_format", composite_each_format);
}
}  // namespace rt
