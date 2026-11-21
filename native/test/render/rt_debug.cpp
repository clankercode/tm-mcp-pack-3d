// T18 (spec 09): the DEV texture-debug export, offscreen. D3_DebugTexture's ops and the preview the pass
// draws: the fullscreen depth visualisation (R84's headline mode), the occlude variants, the insets and
// the async sample readback. The whole file compiles only with DRAW3D_DEBUG_TEXTURES; the release render
// suite never sees it.
#ifdef DRAW3D_DEBUG_TEXTURES
#include "render_harness.h"
#include "debug_textures.h"
#include <cmath>
using draw3d::D3DebugDesc;
using draw3d::D3DebugPreview;
using draw3d::D3DebugSamples;
#include <cstring>
#include <vector>

namespace rt {
namespace {
// rt_draw's Frame and depth shapers are TU-local; these are the debug suite's own.
struct DFrame {
    Target out, before;
    explicit DFrame(DXGI_FORMAT f = DXGI_FORMAT_R16G16B16A16_FLOAT, float bg = 0.f) {
        CHECKF(out.create(kSize, kSize, f), "create target");
        out.clear(bg, bg, bg, 0.4f);
        CHECKF(before.create(kSize, kSize, f) && read_texture(out.tex, before), "snapshot target");
    }
    bool render(const Packet &p) {
        const int32_t s = submit(p), d = draw(out);
        CHECKF(s == D3_OK && d == D3_OK, "submit %d draw %d (%s)", s, d, D3_LastError());
        return out.read();
    }
};
struct QuadDepth { float x0, y0, x1, y1, d; };
float quad_depth_at(unsigned x, unsigned y, unsigned, void *user) {
    const QuadDepth &q = *static_cast<const QuadDepth *>(user);
    return x >= unsigned(q.x0) && x < unsigned(q.x1) && y >= unsigned(q.y0) && y < unsigned(q.y1) ? q.d : 0.f;
}
struct ConstDepth { float d; };
float const_depth_at(unsigned, unsigned, unsigned, void *user) {
    return static_cast<const ConstDepth *>(user)->d;
}
// One call and the packed results; `buf` is ordinary stack memory the DLL range-checks itself.
struct DebugIo {
    unsigned char buf[256]{};
    D3DebugDesc desc() const {
        D3DebugDesc d{};
        std::memcpy(&d, buf, sizeof(d));
        return d;
    }
};
int32_t dbg(uint32_t op, uint64_t arg, void *io, uint32_t bytes) { return D3_DebugTexture(op, arg, io, bytes); }
int32_t hide() {
    DebugIo io;
    return dbg(2, 0, io.buf, sizeof(io.buf));
}
D3DebugDesc describe(uint64_t tex) {
    DebugIo io;
    CHECKF(dbg(1, tex, io.buf, sizeof(io.buf)) == D3_OK, "describe: %s", D3_LastError());
    return io.desc();
}
D3DebugDesc hold(uint64_t tex) {
    DebugIo io;
    CHECKF(dbg(2, tex, io.buf, sizeof(io.buf)) == D3_OK, "hold: %s", D3_LastError());
    return io.desc();
}
void preview(const D3DebugPreview &p) {
    DebugIo io;
    std::memcpy(io.buf, &p, sizeof(p));
    CHECKF(dbg(3, 0, io.buf, sizeof(io.buf)) == D3_OK, "preview: %s", D3_LastError());
}
D3DebugPreview fullscreen(bool occlude, float contourM = 0.f, float maxRangeM = 100.f) {
    D3DebugPreview p{};
    p.size = sizeof(p);
    p.mode = 1;
    p.occlude = occlude ? 1u : 0u;
    p.contourM = contourM;
    p.maxRangeM = maxRangeM;
    p.range[0] = kNear, p.range[1] = maxRangeM;
    return p;
}
D3DebugPreview inset(uint32_t mode, float x0, float y0, float x1, float y1, float lo, float hi) {
    D3DebugPreview p{};
    p.size = sizeof(p);
    p.mode = mode;
    p.rect[0] = x0, p.rect[1] = y0, p.rect[2] = x1, p.rect[3] = y1;
    p.range[0] = lo, p.range[1] = hi;
    p.maxRangeM = 100.f;
    return p;
}
// The visualiser's grey for view depth z (spec 09 § show, depth-fullscreen).
float ramp_g(float z, float maxRangeM) {
    const float l = std::log2(maxRangeM);
    return 1.f - std::min(std::max(std::log2(z > 0.5f ? z : 0.5f) / l, 0.f), 1.f);
}
bool ms_ladder(SceneDepth &depth, unsigned &n) {
    for (const auto &[c, fmt] : {std::pair<unsigned, unsigned>{4, 0}, {8, 0}, {2, DXGI_FORMAT_R32G8X24_TYPELESS},
                                 {2, 0}}) {
        if (depth.create(kSize, kSize, c, nullptr, nullptr, fmt)) {
            n = c;
            return true;
        }
    }
    return false;
}

// ---- describe / hold / views -------------------------------------------------------------------

void describe_holds_nothing() {
    Target t;
    REQUIRE_VOID(t.create(32, 32, DXGI_FORMAT_R8G8B8A8_UNORM));
    t.tex->AddRef();
    const ULONG before = t.tex->Release();
    const D3DebugDesc d = describe(reinterpret_cast<uint64_t>(t.tex));
    CHECKF(d.width == 32 && d.height == 32 && d.format == DXGI_FORMAT_R8G8B8A8_UNORM && d.size == sizeof(d),
           "describe reports the desc: %ux%u fmt %u", d.width, d.height, d.format);
    CHECKF(d.srvFormat == DXGI_FORMAT_R8G8B8A8_UNORM && d.srvResult == 0, "viewable colour format");
    t.tex->AddRef();
    CHECKF(t.tex->Release() == before, "describe holds nothing");
    CHECKF(hide() == D3_OK, "hide after describe");
}

void hold_creates_view_per_format_table() {
    struct Row { DXGI_FORMAT res, srv; bool depth; };
    const Row rows[] = {
        {DXGI_FORMAT_R32G8X24_TYPELESS, DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS, true},
        {DXGI_FORMAT_R24G8_TYPELESS, DXGI_FORMAT_R24_UNORM_X8_TYPELESS, true},
        {DXGI_FORMAT_R32_TYPELESS, DXGI_FORMAT_R32_FLOAT, true},
        {DXGI_FORMAT_R16_TYPELESS, DXGI_FORMAT_R16_UNORM, true},
        {DXGI_FORMAT_R11G11B10_FLOAT, DXGI_FORMAT_R11G11B10_FLOAT, false},
        {DXGI_FORMAT_R16G16B16A16_FLOAT, DXGI_FORMAT_R16G16B16A16_FLOAT, false},
        {DXGI_FORMAT_R8G8B8A8_UNORM, DXGI_FORMAT_R8G8B8A8_UNORM, false},
        {DXGI_FORMAT_R8G8B8A8_UNORM_SRGB, DXGI_FORMAT_R8G8B8A8_UNORM_SRGB, false},
        {DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_FORMAT_B8G8R8A8_UNORM, false},
        {DXGI_FORMAT_B8G8R8A8_UNORM_SRGB, DXGI_FORMAT_B8G8R8A8_UNORM_SRGB, false},
        {DXGI_FORMAT_R10G10B10A2_UNORM, DXGI_FORMAT_R10G10B10A2_UNORM, false},
        {DXGI_FORMAT_R16_FLOAT, DXGI_FORMAT_R16_FLOAT, false},
        {DXGI_FORMAT_R32_FLOAT, DXGI_FORMAT_R32_FLOAT, false},
        {DXGI_FORMAT_R8_UNORM, DXGI_FORMAT_R8_UNORM, false},
        {DXGI_FORMAT_R16G16_FLOAT, DXGI_FORMAT_R16G16_FLOAT, false},
        {DXGI_FORMAT_R8G8B8A8_TYPELESS, DXGI_FORMAT_R8G8B8A8_UNORM, false},
        {DXGI_FORMAT_B8G8R8A8_TYPELESS, DXGI_FORMAT_B8G8R8A8_UNORM, false},
        {DXGI_FORMAT_R10G10B10A2_TYPELESS, DXGI_FORMAT_R10G10B10A2_UNORM, false},
        {DXGI_FORMAT_R16G16B16A16_TYPELESS, DXGI_FORMAT_R16G16B16A16_UNORM, false},
    };
    for (const Row &r : rows) {
        D3D11_TEXTURE2D_DESC d{};
        d.Width = d.Height = 16;
        d.MipLevels = d.ArraySize = 1;
        d.Format = r.res;
        d.SampleDesc.Count = 1;
        d.Usage = D3D11_USAGE_DEFAULT;
        d.BindFlags = D3D11_BIND_SHADER_RESOURCE | (r.depth ? D3D11_BIND_DEPTH_STENCIL : 0);
        ID3D11Texture2D *tex = nullptr;
        if (FAILED(dev->CreateTexture2D(&d, nullptr, &tex))) {
            SKIPF("format %u not creatable on this device", unsigned(r.res));
            continue;
        }
        const D3DebugDesc got = describe(reinterpret_cast<uint64_t>(tex));
        CHECKF(got.srvFormat == r.srv && got.srvResult == 0, "format %u: srv %u (want %u), hr 0x%08x", unsigned(r.res),
               got.srvFormat, unsigned(r.srv), got.srvResult);
        const D3DebugDesc held = hold(reinterpret_cast<uint64_t>(tex));
        CHECKF(held.srvFormat == r.srv && held.srvResult == 0, "hold format %u: hr 0x%08x", unsigned(r.srv),
               held.srvResult);
        CHECKF(hide() == D3_OK, "hide");
        tex->Release();
    }
    // Unlisted formats, and a texture without SHADER_RESOURCE, are not viewable.
    const DXGI_FORMAT bad[] = {DXGI_FORMAT_R32G32B32A32_UINT, DXGI_FORMAT_R16G16_UNORM, DXGI_FORMAT_R32_UINT};
    for (DXGI_FORMAT f : bad) {
        D3D11_TEXTURE2D_DESC d{};
        d.Width = d.Height = 16;
        d.MipLevels = d.ArraySize = 1;
        d.Format = f;
        d.SampleDesc.Count = 1;
        d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        ID3D11Texture2D *tex = nullptr;
        if (FAILED(dev->CreateTexture2D(&d, nullptr, &tex))) continue;
        const D3DebugDesc got = describe(reinterpret_cast<uint64_t>(tex));
        CHECKF(got.srvFormat == 0u && got.srvResult == uint32_t(E_INVALIDARG), "unlisted format %u rejected (0x%08x)",
               unsigned(f), got.srvResult);
        tex->Release();
    }
    {
        D3D11_TEXTURE2D_DESC d{};
        d.Width = d.Height = 16;
        d.MipLevels = d.ArraySize = 1;
        d.Format = DXGI_FORMAT_R32G8X24_TYPELESS;
        d.SampleDesc.Count = 1;
        d.BindFlags = D3D11_BIND_DEPTH_STENCIL;  // no SHADER_RESOURCE: no view attempted
        ID3D11Texture2D *tex = nullptr;
        if (SUCCEEDED(dev->CreateTexture2D(&d, nullptr, &tex))) {
            const D3DebugDesc got = describe(reinterpret_cast<uint64_t>(tex));
            CHECKF(got.srvResult == uint32_t(E_INVALIDARG), "no SHADER_RESOURCE bind: srvResult 0x%08x", got.srvResult);
            tex->Release();
        }
    }
}

void hold_rejects_foreign_device_and_non_texture() {
    DebugIo io;
    // The immediate context: a real COM object in the device's runtime, but not a texture.
    CHECKF(dbg(1, reinterpret_cast<uint64_t>(ctx), io.buf, sizeof(io.buf)) == D3_ERR_BIND,
           "describe the context: rejected (%s)", D3_LastError());
    CHECKF(dbg(2, reinterpret_cast<uint64_t>(ctx), io.buf, sizeof(io.buf)) == D3_ERR_BIND, "hold the context: rejected");
    CHECKF(std::strstr(D3_LastError(), "debug:") != nullptr, "the detail is debug-tagged: %s", D3_LastError());
    // A second device's texture fails the GetDevice identity check.
    ID3D11Device *other = nullptr;
    ID3D11DeviceContext *otherCtx = nullptr;
    bool foreign = false;
    if (SUCCEEDED(D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, 0, nullptr, 0, D3D11_SDK_VERSION, &other,
                                    nullptr, &otherCtx))) {
        D3D11_TEXTURE2D_DESC d{};
        d.Width = d.Height = 16;
        d.MipLevels = d.ArraySize = 1;
        d.Format = DXGI_FORMAT_R32G8X24_TYPELESS;
        d.SampleDesc.Count = 1;
        d.BindFlags = D3D11_BIND_DEPTH_STENCIL | D3D11_BIND_SHADER_RESOURCE;
        ID3D11Texture2D *tex = nullptr;
        if (SUCCEEDED(other->CreateTexture2D(&d, nullptr, &tex))) {
            foreign = true;
            CHECKF(dbg(1, reinterpret_cast<uint64_t>(tex), io.buf, sizeof(io.buf)) == D3_ERR_BIND,
                   "foreign device rejected");
            CHECKF(std::strstr(D3_LastError(), "debug:") != nullptr, "the detail is debug-tagged: %s", D3_LastError());
            tex->Release();
        }
        otherCtx->Release();
        other->Release();
    }
    if (!foreign) SKIP("could not build a second device for the foreign-device case");
    CHECKF(hide() == D3_OK, "hide");
}

// ---- depth-fullscreen ---------------------------------------------------------------------------

void fullscreen_depth_visualise() {
    struct Fields { float z0, z1; } fields{10.f, 40.f};
    auto at = [](unsigned x, unsigned y, unsigned, void *user) -> float {
        if (x < 8 && y < 8) return 0.f;  // a sky corner
        const Fields &f = *static_cast<const Fields *>(user);
        return x < 64 ? scene_d(f.z0) : scene_d(f.z1);
    };
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, at, &fields));
    const D3DebugDesc d = hold(reinterpret_cast<uint64_t>(depth.tex));
    CHECKF(d.width == kSize && d.samples == 1 && d.srvResult == 0, "held %ux%u", d.width, d.height);
    preview(fullscreen(false));
    Packet p;  // one overlay mark, so the composite really runs with marks
    const uint8_t magenta[3] = {255, 0, 255};
    p.solid_rect(96, 96, 120, 120, 30.f, magenta);
    DFrame f;
    REQUIRE_VOID(f.render(p));
    const float g10 = ramp_g(10.f, 100.f), g40 = ramp_g(40.f, 100.f);
    EXPECT_RGB(f.out, 16, 16, g10, g10, g10, 2, "near plane grey, brighter");
    EXPECT_RGB(f.out, 80, 16, g40, g40, g40, 2, "far plane grey, darker");
    CHECKF(g10 > g40 + 0.2f, "the ramp orders the planes: %.3f > %.3f", double(g10), double(g40));
    EXPECT_RGB(f.out, 4, 4, 0.05f, 0.10f, 0.45f, 2, "sky corner: the encoded dark blue");
    EXPECT_RGB(f.out, 108, 108, 1.f, 0.f, 1.f, 2, "the mark keeps its exact colour");
    CHECKF(std::fabs(f.out.value(16, 16, 3) - 0.4f) < 0.02f, "backbuffer alpha untouched (RGB-only mask)");
    // N1/R100: an UNSET range (0) maps to the 500 m default, not the old 2 m floor - a 45 m ground
    // is mid-grey, not black (with the floor, every texel >= 2 m saturates g to 0).
    {
        struct F45 { float z; } f45{45.f};
        auto at45 = [](unsigned, unsigned, unsigned, void *user) -> float {
            return scene_d(static_cast<const F45 *>(user)->z);
        };
        SceneDepth d45;
        REQUIRE_VOID(d45.create(kSize, kSize, 1, at45, &f45));
        REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(d45.tex)).width == kSize);
        preview(fullscreen(false, 0.f, 0.f));
        DFrame fu;
        REQUIRE_VOID(fu.render(Packet()));
        const float g45 = ramp_g(45.f, 500.f);
        EXPECT_RGB(fu.out, 16, 16, g45, g45, g45, 2, "unset maxRangeM: the 500 m default, not black");
        CHECKF(g45 > 0.3f, "45 m is comfortably inside the default range: %.3f", double(g45));
    }
    CHECKF(hide() == D3_OK, "hide");
    write_png("debug_fullscreen_depth.png", f.out);
}

void fullscreen_draws_without_packet() {
    struct Fields { float z0, z1; } fields{10.f, 40.f};
    auto at = [](unsigned x, unsigned, unsigned, void *user) -> float {
        const Fields &f = *static_cast<const Fields *>(user);
        return x < 64 ? scene_d(f.z0) : scene_d(f.z1);
    };
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, at, &fields));
    REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(depth.tex)).width == kSize);
    preview(fullscreen(false));
    DFrame f;
    REQUIRE_VOID(f.render(Packet()));  // consume anything pending
    const D3Stats before = stats();
    CHECKF(draw(f.out) == D3_OK, "draw with no pending packet: %s", D3_LastError());
    CHECKF(f.out.read(), "readback");
    const float g10 = ramp_g(10.f, 100.f);
    EXPECT_RGB(f.out, 16, 16, g10, g10, g10, 2, "the visualisation draws with no packet");
    const D3Stats after = stats();
    CHECKF(after.drawOpportunities == before.drawOpportunities + 1 && after.framesDrawn == before.framesDrawn + 1,
           "one draw opportunity, one composited frame (%u/%u -> %u/%u)", before.drawOpportunities,
           before.framesDrawn, after.drawOpportunities, after.framesDrawn);
    CHECKF(hide() == D3_OK, "hide");
}

void fullscreen_occlude_cuts_marks_both_layers() {
    QuadDepth quad{32, 0, 96, kSize, scene_d(10.f)};  // a nearer plane over the left three-eighths
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, quad_depth_at, &quad));
    REQUIRE_VOID(depth.set() == D3_OK);  // the world mark needs the scene depth to draw at all
    Packet p;
    const uint8_t red[3] = {200, 30, 10}, blue[3] = {20, 40, 220};
    p.solid_rect(8, 48, 120, 80, 40.f, red);    // overlay layer, behind the plane
    p.solid_rect(8, 88, 120, 112, 40.f, blue);  // world layer, behind the plane
    for (auto &v : p.solid) v.layer = v.rgba[2] == 220 ? 1u : 0u;
    bool wrote = false;
    for (int occlude = 0; occlude < 2; ++occlude) {
        REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(depth.tex)).width == kSize);
        preview(fullscreen(occlude != 0));
        DFrame f;
        REQUIRE_VOID(f.render(p));
        const float g10 = ramp_g(10.f, 100.f);
        if (!occlude) {
            EXPECT_RGB(f.out, 64, 64, 200 / 255.f, 30 / 255.f, 10 / 255.f, 2, "no occlude: the overlay mark x-rays");
        } else {
            // Cut marks reveal the plane's own depth view (z = 10): the visualisation underneath.
            EXPECT_RGB(f.out, 64, 64, g10, g10, g10, 2, "occlude: the overlay mark is cut behind the plane");
            EXPECT_RGB(f.out, 64, 100, g10, g10, g10, 2, "occlude: the world mark is cut too");
        }
        EXPECT_RGB(f.out, 112, 64, 200 / 255.f, 30 / 255.f, 10 / 255.f, 2, "outside the plane the overlay mark draws");
        if (occlude) write_png("debug_occlude_fullscreen.png", f.out), wrote = true;
        CHECKF(hide() == D3_OK, "hide between variants");
    }
    CHECKF(wrote, "png written");
}

// M2: occlude replaces the depth test, never the never-x-ray gate. With occlude on and no valid scene
// depth (D3_SetSceneDepth(0) here), world records of every family are skipped — even in the sky half,
// where the held texture's own test would let them draw — while overlay records draw occlude-tested.
// With the scene depth back in band, the world records return: the skip was the gate, not the test.
void occlude_world_records_skip_without_scene_depth() {
    QuadDepth quad{32, 0, 96, kSize, scene_d(10.f)};  // a nearer plane over the left three-eighths; sky elsewhere
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, quad_depth_at, &quad));
    REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(depth.tex)).width == kSize);
    REQUIRE_VOID(D3_SetSceneDepth(nullptr, token) == D3_OK);  // worldOn false, exactly as World layer Off
    preview(fullscreen(true));
    Packet p;
    const uint8_t red[3] = {200, 30, 10}, blue[3] = {20, 40, 220};
    const uint8_t green[4] = {0, 220, 0, 255}, yellow[4] = {220, 220, 0, 255};
    p.solid_rect(96, 8, 120, 20, 40.f, red);    // overlay, sky half: the occlude test passes (the sky never occludes)
    p.solid_rect(96, 24, 120, 36, 40.f, blue);  // world solid, sky half: the occlude test ALONE would draw it
    p.trans_rect(96, 40, 120, 52, 40.f, green, D3_RANGE_WORLD);
    p.seg(p.at(100, 62, 40.f), 0.f, p.at(116, 62, 40.f), 16.f, 5.f, yellow, uint8_t(D3_STROKE_WORLD));
    for (auto &v : p.solid) v.layer = v.rgba[2] == 220 ? 1u : 0u;
    const unsigned skip0 = stats().worldSkipped;
    DFrame f;
    REQUIRE_VOID(f.render(p));
    CHECKF(stats().worldSkipped == skip0 + 1, "no valid scene depth: the frame counts as worldSkipped");
    EXPECT_RGB(f.out, 108, 14, 200 / 255.f, 30 / 255.f, 10 / 255.f, 2, "overlay draws occlude-tested over the sky");
    EXPECT_RGB(f.out, 108, 30, 0.05f, 0.10f, 0.45f, 2, "world solid skipped, not occlude-drawn (sky blue)");
    EXPECT_RGB(f.out, 108, 46, 0.05f, 0.10f, 0.45f, 2, "world translucent skipped too");
    EXPECT_RGB(f.out, 108, 62, 0.05f, 0.10f, 0.45f, 2, "world stroke skipped too");
    write_png("debug_occlude_world_skip.png", f.out);
    // The scene depth back (in band): the layer is eligible and the sky half still never occludes, so
    // every world record draws — the skip above was the never-x-ray gate, not the occlude test.
    REQUIRE_VOID(depth.set() == D3_OK);
    const unsigned skip1 = stats().worldSkipped;
    DFrame g;
    REQUIRE_VOID(g.render(p));
    CHECKF(stats().worldSkipped == skip1, "eligible again: nothing skipped");
    EXPECT_RGB(g.out, 108, 14, 200 / 255.f, 30 / 255.f, 10 / 255.f, 2, "overlay unchanged");
    EXPECT_RGB(g.out, 108, 30, 20 / 255.f, 40 / 255.f, 220 / 255.f, 2, "world solid draws again");
    EXPECT_RGB(g.out, 108, 46, 0.f, 220 / 255.f, 0.f, 2, "world translucent draws again");
    EXPECT_RGB(g.out, 108, 62, 220 / 255.f, 220 / 255.f, 0.f, 3, "world stroke draws again");
    CHECKF(hide() == D3_OK, "hide");
    D3_SetSceneDepth(nullptr, token);
}

void release_pipelines_unchanged_when_off() {
    Packet p;
    const uint8_t red[3] = {200, 30, 10};
    p.solid_rect(24, 24, 96, 96, 10.f, red);
    DFrame f;
    REQUIRE_VOID(f.render(p));
    Target clean;
    REQUIRE_VOID(read_texture(f.out.tex, clean));
    // A full debug cycle: hold, fullscreen preview, a sample readback, then hide.
    ConstDepth road{scene_d(10.f)};
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, const_depth_at, &road));
    REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(depth.tex)).width == kSize);
    preview(fullscreen(false));
    DebugIo io;
    uint32_t req[18] = {};
    req[0] = 1, req[2] = 64, req[3] = 64;
    std::memcpy(io.buf, req, sizeof(req));
    CHECKF(dbg(4, 0, io.buf, 16) == D3_OK, "request");
    REQUIRE_VOID(f.render(p));
    REQUIRE_VOID(f.render(p));
    D3DebugSamples s{};
    CHECKF(dbg(5, 0, &s, sizeof(s)) == D3_OK && s.ready == 1, "samples");
    CHECKF(hide() == D3_OK, "hide");
    // The pass never clears the backbuffer (the composite draws over the game's image), so wipe the
    // previous render's visualisation first: the comparison is about what THIS draw draws.
    f.out.clear(0.f, 0.f, 0.f, 0.4f);
    const D3Stats preHide = stats();
    REQUIRE_VOID(f.render(p));
    const D3Stats postHide = stats();
    std::printf("  after hide: ops %u->%u frames %u->%u missed %u->%u; px(16,16)=(%.3f,%.3f,%.3f) "
                "px(4,4)=(%.3f,%.3f,%.3f) px(60,60)=(%.3f,%.3f,%.3f)\n",
                preHide.drawOpportunities, postHide.drawOpportunities, preHide.framesDrawn, postHide.framesDrawn,
                preHide.missedOpportunities, postHide.missedOpportunities, double(f.out.value(16, 16, 0)),
                double(f.out.value(16, 16, 1)), double(f.out.value(16, 16, 2)), double(f.out.value(4, 4, 0)),
                double(f.out.value(4, 4, 1)), double(f.out.value(4, 4, 2)), double(f.out.value(60, 60, 0)),
                double(f.out.value(60, 60, 1)), double(f.out.value(60, 60, 2)));
    unsigned differ = 0;
    for (unsigned y = 0; y < kSize; ++y)
        for (unsigned x = 0; x < kSize; ++x)
            for (int ch = 0; ch < 3; ++ch)
                if (f.out.code(x, y, ch) != clean.code(x, y, ch)) {
                    ++differ;
                    break;
                }
    CHECKF(differ == 0, "after hide the frame equals a never-debugged one: %u px differ", differ);
}

// ---- insets --------------------------------------------------------------------------------------

void inset_depth_false_colour() {
    struct Fields { float z0, z1; } fields{10.f, 40.f};
    auto at = [](unsigned x, unsigned, unsigned, void *user) -> float {
        const Fields &f = *static_cast<const Fields *>(user);
        return x < 64 ? scene_d(f.z0) : scene_d(f.z1);
    };
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, at, &fields));
    REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(depth.tex)).width == kSize);
    preview(inset(2, 0.5f, 0.5f, 0.98f, 0.98f, 2.f, 100.f));
    Packet p;
    const uint8_t red[3] = {200, 30, 10};
    p.solid_rect(8, 8, 40, 40, 10.f, red);
    DFrame f(DXGI_FORMAT_R8G8B8A8_UNORM, 0.1f);
    REQUIRE_VOID(f.render(p));
    // Inside the rect: the two halves have distinct luminances (the log ramp over the range metres).
    const float gA = srgb_encode(ramp_g(10.f, 100.f)), gB = srgb_encode(ramp_g(40.f, 100.f));
    EXPECT_RGB(f.out, 74, 74, gA, gA, gA, 3, "inset: near half");
    EXPECT_RGB(f.out, 110, 74, gB, gB, gB, 3, "inset: far half");
    CHECKF(std::fabs(gA - gB) > 0.05f, "the two luminances are distinct: %.3f vs %.3f", double(gA), double(gB));
    EXPECT_RGB(f.out, 24, 24, srgb_encode(200 / 255.f), srgb_encode(30 / 255.f), srgb_encode(10 / 255.f), 2,
               "outside the inset the mark draws normally");
    EXPECT_SAME(f.out, f.before, 8, 100, 0, "outside the inset nothing changed");
    CHECKF(hide() == D3_OK, "hide");
    write_png("debug_inset_depth.png", f.out);
}

void inset_color_range() {
    Target t;
    REQUIRE_VOID(t.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    const float clear[4] = {0.25f, 0.5f, 0.75f, 1.f};
    ctx->ClearRenderTargetView(t.rtv, clear);
    REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(t.tex)).width == kSize);
    preview(inset(3, 0.5f, 0.5f, 0.98f, 0.98f, 0.f, 0.5f));  // [0, 0.5] mapped to black..white
    DFrame f(DXGI_FORMAT_R8G8B8A8_UNORM, 0.1f);
    REQUIRE_VOID(f.render(Packet()));
    // R = 0.25 maps to 0.5, G = 0.5 to 1.0, B = 0.75 saturates; encoded like the composite.
    EXPECT_RGB(f.out, 74, 74, srgb_encode(0.5f), srgb_encode(1.f), srgb_encode(1.f), 2,
               "colour inset scales range to black..white");
    EXPECT_SAME(f.out, f.before, 8, 100, 0, "outside the inset nothing changed");
    CHECKF(hide() == D3_OK, "hide");
    write_png("debug_inset_colour.png", f.out);
}

// ---- samples -------------------------------------------------------------------------------------

bool texture_bytes(ID3D11Texture2D *tex, std::vector<unsigned char> &out) {
    D3D11_TEXTURE2D_DESC d{};
    tex->GetDesc(&d);
    d.Usage = D3D11_USAGE_STAGING;
    d.BindFlags = 0;
    d.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    d.MiscFlags = 0;
    ID3D11Texture2D *staging = nullptr;
    if (FAILED(dev->CreateTexture2D(&d, nullptr, &staging)) || !staging) return false;
    ctx->CopyResource(staging, tex);
    D3D11_MAPPED_SUBRESOURCE map{};
    bool ok = false;
    if (SUCCEEDED(ctx->Map(staging, 0, D3D11_MAP_READ, 0, &map))) {
        out.assign(static_cast<unsigned char *>(map.pData),
                   static_cast<unsigned char *>(map.pData) + size_t(map.RowPitch) * d.Height);
        ctx->Unmap(staging, 0);
        ok = true;
    }
    staging->Release();
    return ok;
}

D3DebugSamples request_and_read(const uint32_t *points, uint32_t count, uint32_t sampleIndex, int draws = 3) {
    DebugIo io;
    uint32_t req[18] = {};
    req[0] = count, req[1] = sampleIndex;
    for (uint32_t i = 0; i < count && i < 8; ++i) req[2 + 2 * i] = points[2 * i], req[3 + 2 * i] = points[2 * i + 1];
    std::memcpy(io.buf, req, sizeof(req));
    CHECKF(dbg(4, 0, io.buf, 8 + count * 8) == D3_OK, "request: %s", D3_LastError());
    DFrame f;
    for (int i = 0; i < draws; ++i)
        if (!f.render(Packet())) CHECKF(false, "draw %d for the readback", i);
    D3DebugSamples s{};
    CHECKF(dbg(5, 0, &s, sizeof(s)) == D3_OK, "samples");
    CHECKF(s.size == sizeof(s), "size-prefixed");
    return s;
}

void sample_exact_bytes_single() {
    // The game's packed family, created with a stencil byte planted at (64, 64).
    const float dz = scene_d(10.f);
    D3D11_TEXTURE2D_DESC d{};
    d.Width = d.Height = kSize;
    d.MipLevels = d.ArraySize = 1;
    d.Format = DXGI_FORMAT_R32G8X24_TYPELESS;
    d.SampleDesc.Count = 1;
    d.Usage = D3D11_USAGE_DEFAULT;
    d.BindFlags = D3D11_BIND_DEPTH_STENCIL | D3D11_BIND_SHADER_RESOURCE;
    std::vector<uint32_t> packed(size_t(kSize) * kSize * 2, 0);
    for (size_t i = 0; i < size_t(kSize) * kSize; ++i) std::memcpy(&packed[i * 2], &dz, 4);
    packed[(64 * kSize + 64) * 2 + 1] = 0x0000005Au;  // the stencil byte
    D3D11_SUBRESOURCE_DATA init{packed.data(), UINT(kSize * 8), 0};
    ID3D11Texture2D *tex = nullptr;
    REQUIRE_VOID(SUCCEEDED(dev->CreateTexture2D(&d, &init, &tex)));
    struct Hold {
        ID3D11Texture2D *tex;
        ~Hold() {
            hide();
            tex->Release();
        }
    } own{tex};
    REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(tex)).samples == 1);
    const uint32_t point[2] = {64, 64};
    const D3DebugSamples s = request_and_read(point, 1, 0);
    CHECKF(s.ready == 1 && s.count == 1, "one sample ready (ready %u count %u)", s.ready, s.count);
    uint32_t wantLo = 0;
    std::memcpy(&wantLo, &dz, 4);
    CHECKF(s.at[0].rawLo == wantLo, "rawLo is the depth float's exact bytes: 0x%08x want 0x%08x", s.at[0].rawLo,
           wantLo);
    CHECKF(s.at[0].rawHi == 0x0000005Au, "rawHi carries the stencil byte: 0x%08x", s.at[0].rawHi);
    CHECKF(std::fabs(s.at[0].value - dz) < 1e-6, "value decodes channel 0: %.7f vs %.7f", double(s.at[0].value),
           double(dz));
}

void sample_msaa_load() {
    SceneDepth depth;
    unsigned n = 0;
    if (!ms_ladder(depth, n)) {
        if (GetEnvironmentVariableA("DRAW3D_ALLOW_MS_SKIP", nullptr, 0)) {
            SKIP("no MSAA depth texture on this rasterizer (DRAW3D_ALLOW_MS_SKIP)");
            return;
        }
        CHECKF(n > 0, "no MSAA depth texture on this rasterizer; the per-sample load went unexercised");
        return;
    }
    if (!depth.fill_geometry(scene_d(20.f), true, scene_d(8.f)) || n < 4) {
        SKIPF("%ux fill insufficient (rasterizer)", n);
        return;
    }
    unsigned char s0, s1, s2, s3;
    if (!depth.sample_check(s0, s1, s2, s3) || s0 == s3) {
        SKIPF("%ux centre texel not straddling (rasterizer)", n);
        return;
    }
    std::printf("  ms sample load %ux: bytes %u/%u/%u/%u\n", n, s0, s1, s2, s3);
    REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(depth.tex)).samples == n);
    const uint32_t point[2] = {kSize / 2, kSize / 2};
    const D3DebugSamples a = request_and_read(point, 1, 0);
    const D3DebugSamples b = request_and_read(point, 1, 3);
    CHECKF(a.ready == 1 && b.ready == 1, "both indices read back");
    const auto depthOf = [](unsigned char byte) { return float(byte) / 255.f; };
    CHECKF(std::fabs(a.at[0].value - depthOf(s0)) < 0.01f, "sample 0 reads its own depth: %.4f vs %.4f",
           double(a.at[0].value), double(depthOf(s0)));
    CHECKF(std::fabs(b.at[0].value - depthOf(s3)) < 0.01f, "sample 3 reads its own depth: %.4f vs %.4f",
           double(b.at[0].value), double(depthOf(s3)));
    CHECKF(a.at[0].rawLo != b.at[0].rawLo, "sample 0 and 3 differ on the straddling texel");
    CHECKF(hide() == D3_OK, "hide");
}

void sample_async_no_stall() {
    ConstDepth road{scene_d(10.f)};
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, const_depth_at, &road));
    REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(depth.tex)).width == kSize);
    DebugIo io;
    uint32_t req[18] = {};
    req[0] = 2, req[2] = 10, req[3] = 10, req[4] = 100, req[5] = 100;
    std::memcpy(io.buf, req, sizeof(req));
    CHECKF(dbg(4, 0, io.buf, 8 + 2 * 8) == D3_OK, "request");
    D3DebugSamples s{};
    DFrame f;
    for (int i = 1; i <= 3; ++i) {
        REQUIRE_VOID(f.render(Packet()));
        CHECKF(dbg(5, 0, &s, sizeof(s)) == D3_OK, "samples poll");
        if (s.ready) {
            CHECKF(i >= 2, "ready at draw %d (copy then map)", i);
            break;
        }
    }
    CHECKF(s.ready == 1 && s.count == 2, "ready within 3 draws without a blocking map (ready %u count %u)", s.ready,
           s.count);
    CHECKF(s.at[0].x == 10 && s.at[1].x == 100, "points answered in order");
    CHECKF(s.frame > 0, "the copy frame is reported: %u", s.frame);
    CHECKF(hide() == D3_OK, "hide");
}

void never_writes_game_texture() {
    struct Fields { float z0, z1; } fields{10.f, 40.f};
    auto at = [](unsigned x, unsigned, unsigned, void *user) -> float {
        const Fields &f = *static_cast<const Fields *>(user);
        return x < 64 ? scene_d(f.z0) : scene_d(f.z1);
    };
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, at, &fields, DXGI_FORMAT_R32G8X24_TYPELESS));
    std::vector<unsigned char> before;
    REQUIRE_VOID(texture_bytes(depth.tex, before));
    REQUIRE_VOID(hold(reinterpret_cast<uint64_t>(depth.tex)).width == kSize);
    DFrame f;
    DebugIo io;
    for (int i = 0; i < 100; ++i) {
        preview(i % 2 ? fullscreen(false, 8.f, 200.f) : inset(i % 4 ? 2u : 3u, 0.5f, 0.5f, 0.98f, 0.98f, 2.f, 100.f));
        uint32_t req[18] = {};
        req[0] = 1, req[2] = uint32_t(i % kSize), req[3] = uint32_t(i % kSize);
        std::memcpy(io.buf, req, sizeof(req));
        if (i % 3 == 0) CHECKF(dbg(4, 0, io.buf, 16) == D3_OK, "request %d", i);
        REQUIRE_VOID(f.render(Packet()));
        if (i % 3 == 1) {
            D3DebugSamples s{};
            CHECKF(dbg(5, 0, &s, sizeof(s)) == D3_OK, "samples %d", i);
        }
    }
    std::vector<unsigned char> after;
    REQUIRE_VOID(texture_bytes(depth.tex, after));
    CHECKF(before.size() == after.size() && std::memcmp(before.data(), after.data(), before.size()) == 0,
           "the held texture's bytes are identical after 100 previews and samples (%u bytes)",
           unsigned(before.size()));
    CHECKF(hide() == D3_OK, "hide");
}

void preview_msaa_sample0() {
    SceneDepth depth;
    unsigned n = 0;
    if (!ms_ladder(depth, n)) {
        if (GetEnvironmentVariableA("DRAW3D_ALLOW_MS_SKIP", nullptr, 0)) {
            SKIP("no MSAA depth texture on this rasterizer (DRAW3D_ALLOW_MS_SKIP)");
            return;
        }
        CHECKF(n > 0, "no MSAA depth texture on this rasterizer; the MS preview went unexercised");
        return;
    }
    if (!depth.fill_geometry(scene_d(20.f), true, scene_d(8.f))) {
        SKIPF("%ux fill failed (rasterizer)", n);
        return;
    }
    unsigned char s0, s1, s2, s3;
    if (!depth.sample_check(s0, s1, s2, s3)) {
        SKIPF("%ux check failed (rasterizer)", n);
        return;
    }
    std::printf("  ms preview %ux: check bytes %u/%u/%u/%u\n", n, s0, s1, s2, s3);
    if (!(s0 | s1 | s2 | s3)) {
        // The harness's own fill/check draws read back empty. Discriminate: clear the MS colour target
        // and read a corner through the same resolve+staging path - red means the readback path works
        // and the draws were dropped; still zero means the resolve itself came back empty.
        const float red[4] = {1.f, 0.f, 0.f, 1.f};
        ctx->ClearRenderTargetView(depth.msRtv, red);
        D3D11_TEXTURE2D_DESC rd{};
        depth.msColour->GetDesc(&rd);
        rd.SampleDesc = {1, 0}, rd.BindFlags = D3D11_BIND_RENDER_TARGET;
        ID3D11Texture2D *resolved = nullptr, *staged = nullptr;
        unsigned corner = 0xDEADu;
        if (SUCCEEDED(dev->CreateTexture2D(&rd, nullptr, &resolved))) {
            ctx->ResolveSubresource(resolved, 0, depth.msColour, 0, DXGI_FORMAT_R8G8B8A8_UNORM);
            rd.Usage = D3D11_USAGE_STAGING, rd.BindFlags = 0, rd.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            if (SUCCEEDED(dev->CreateTexture2D(&rd, nullptr, &staged))) {
                ctx->CopyResource(staged, resolved);
                D3D11_MAPPED_SUBRESOURCE m{};
                if (SUCCEEDED(ctx->Map(staged, 0, D3D11_MAP_READ, 0, &m))) {
                    corner = static_cast<const unsigned *>(m.pData)[0] & 0xffffffu;
                    ctx->Unmap(staged, 0);
                }
                staged->Release();
            }
            resolved->Release();
        }
        std::printf("  ms preview %ux: empty check readback; clear-probe corner %06x (%s)\n", n, corner,
                    corner == 0x0000ffu ? "readback ok, draws dropped" : "resolve empty too");
        SKIPF("%ux harness MS content empty this late in the suite (see probe above)", n);
        return;
    }
    const D3DebugDesc d = hold(reinterpret_cast<uint64_t>(depth.tex));
    CHECKF(d.samples == n && d.srvResult == 0, "MS texture held with a TEXTURE2DMS view (%ux, hr 0x%08x)", d.samples,
           d.srvResult);
    preview(fullscreen(false));
    DFrame f;
    REQUIRE_VOID(f.render(Packet()));
    // The centre pixel shows sample 0's depth: the ramp of z(sample 0), from the check's own byte.
    // The byte is that sample quantised to 8 bits; the view shows the raw float, so the expectation is
    // the g of the byte's half-step bounds, not one exact value.
    const auto gOfByte = [](float byte) {
        return ramp_g(kNear * kFar / (byte / 255.f * (kFar - kNear) + kNear), 100.f);
    };
    const float z0 = kNear * kFar / (float(s0) / 255.f * (kFar - kNear) + kNear);
    const float g0 = gOfByte(float(s0));
    const float gLo = gOfByte(float(s0) - 0.5f), gHi = gOfByte(float(s0) + 0.5f);  // a larger d is nearer: brighter
    std::printf("  ms preview %ux: sample0 byte %u -> z %.2f, g %.3f (bounds %.3f..%.3f)\n", n, s0, double(z0),
                double(g0), double(gLo), double(gHi));
    const float got = f.out.value(kSize / 2, kSize / 2, 0);
    CHECKF(got >= gLo - 0.002f && got <= gHi + 0.002f,
           "the view shows sample 0: %.4f in the quantised bounds %.4f..%.4f", double(got), double(gLo),
           double(gHi));
    CHECKF(hide() == D3_OK, "hide");
}
}  // namespace

void run_debug_tests() {
    rt::run("describe_holds_nothing", describe_holds_nothing);
    rt::run("hold_creates_view_per_format_table", hold_creates_view_per_format_table);
    rt::run("hold_rejects_foreign_device_and_non_texture", hold_rejects_foreign_device_and_non_texture);
    rt::run("fullscreen_depth_visualise", fullscreen_depth_visualise);
    rt::run("fullscreen_draws_without_packet", fullscreen_draws_without_packet);
    rt::run("fullscreen_occlude_cuts_marks_both_layers", fullscreen_occlude_cuts_marks_both_layers);
    rt::run("occlude_world_records_skip_without_scene_depth", occlude_world_records_skip_without_scene_depth);
    rt::run("release_pipelines_unchanged_when_off", release_pipelines_unchanged_when_off);
    rt::run("inset_depth_false_colour", inset_depth_false_colour);
    rt::run("inset_color_range", inset_color_range);
    rt::run("preview_msaa_sample0", preview_msaa_sample0);
    rt::run("sample_exact_bytes_single", sample_exact_bytes_single);
    rt::run("sample_msaa_load", sample_msaa_load);
    rt::run("sample_async_no_stall", sample_async_no_stall);
    rt::run("never_writes_game_texture", never_writes_game_texture);
}
}  // namespace rt
#else
namespace rt {
void run_debug_tests() {}
}  // namespace rt
#endif
