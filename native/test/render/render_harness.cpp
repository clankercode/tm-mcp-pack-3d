#include "render_harness.h"
#include <d3dcompiler.h>
#include <cmath>
#include <cstdarg>
#include <cstdio>

namespace draw3d {
decltype(&D3DCompile) load_compiler(HMODULE &compiler);
}

namespace rt {
ID3D11Device *dev;
ID3D11DeviceContext *ctx;
IDXGISwapChain *swap;
uint64_t token;
const char *outDir = "build\\render-out";

void checkf(bool ok, int line, const char *fmt, ...) {
    char what[384];
    va_list ap;
    va_start(ap, fmt);
    std::vsnprintf(what, sizeof(what), fmt, ap);
    va_end(ap);
    test::check(ok, what, line);
}

// fp16 decode, adapted from epp-3d test/render/render_harness.cpp.
float half_value(uint16_t h) {
    const uint32_t sign = uint32_t(h & 0x8000u) << 16, exp = (h >> 10) & 0x1fu, man = h & 0x3ffu;
    uint32_t bits;
    if (!exp) {
        if (!man) bits = sign;
        else {
            uint32_t e = 127 - 15 + 1, m = man;
            while (!(m & 0x400u)) { m <<= 1; --e; }
            bits = sign | (e << 23) | ((m & 0x3ffu) << 13);
        }
    } else if (exp == 31) bits = sign | 0x7f800000u | (man << 13);
    else bits = sign | ((exp - 15 + 127) << 23) | (man << 13);
    float out;
    std::memcpy(&out, &bits, sizeof(out));
    return out;
}
float srgb_encode(float x) {
    x = x < 0.f ? 0.f : x > 1.f ? 1.f : x;
    return x <= 0.0031308f ? 12.92f * x : 1.055f * std::pow(x, 1.f / 2.4f) - 0.055f;
}
float srgb_decode(float x) {
    x = x < 0.f ? 0.f : x > 1.f ? 1.f : x;
    return x <= 0.04045f ? x / 12.92f : std::pow((x + 0.055f) / 1.055f, 2.4f);
}
uint8_t unorm8(float v) {
    const float x = v * 255.f + 0.5f;
    return uint8_t(x < 0.f ? 0.f : x > 255.f ? 255.f : x);
}

bool Target::create(unsigned width, unsigned height, DXGI_FORMAT fmt) {
    destroy();
    w = width, h = height, format = fmt;
    D3D11_TEXTURE2D_DESC td{};
    td.Width = width, td.Height = height, td.MipLevels = td.ArraySize = 1, td.Format = fmt;
    td.SampleDesc.Count = 1, td.Usage = D3D11_USAGE_DEFAULT;
    td.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    if (FAILED(dev->CreateTexture2D(&td, nullptr, &tex)) || FAILED(dev->CreateRenderTargetView(tex, nullptr, &rtv)))
        return false;
    td.Usage = D3D11_USAGE_STAGING, td.BindFlags = 0, td.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    return SUCCEEDED(dev->CreateTexture2D(&td, nullptr, &staging));
}
void Target::destroy() {
    if (rtv) rtv->Release();
    if (staging) staging->Release();
    if (tex) tex->Release();
    rtv = nullptr, staging = nullptr, tex = nullptr;
}
void Target::clear(float r, float g, float b, float a) {
    const float c[4] = {r, g, b, a};
    ctx->ClearRenderTargetView(rtv, c);
}
uint32_t Target::max_code(int ch) const {
    switch (format) {
    case DXGI_FORMAT_R10G10B10A2_UNORM: return ch == 3 ? 3 : 1023;
    case DXGI_FORMAT_R16G16B16A16_UNORM: return 65535;
    case DXGI_FORMAT_R16G16B16A16_FLOAT: return 0;
    default: return 255;
    }
}
float Target::value(unsigned x, unsigned y, int ch) const {
    const uint32_t c = code(x, y, ch);
    return is_float() ? half_value(uint16_t(c)) : float(c) / float(max_code(ch));
}
bool Target::covered(unsigned x, unsigned y, const Target &before) const {
    for (int ch = 0; ch < 3; ++ch)
        if (code(x, y, ch) != before.code(x, y, ch)) return true;
    return false;
}
bool Target::read() {
    ctx->CopyResource(staging, tex);
    D3D11_MAPPED_SUBRESOURCE map{};
    if (FAILED(ctx->Map(staging, 0, D3D11_MAP_READ, 0, &map))) return false;
    codes.assign(size_t(w) * h * 4, 0);
    for (unsigned y = 0; y < h; ++y) {
        const auto *row = static_cast<const unsigned char *>(map.pData) + size_t(y) * map.RowPitch;
        for (unsigned x = 0; x < w; ++x) {
            uint32_t *out = &codes[(size_t(y) * w + x) * 4];
            if (format == DXGI_FORMAT_R16G16B16A16_FLOAT || format == DXGI_FORMAT_R16G16B16A16_UNORM) {
                uint16_t v[4];
                std::memcpy(v, row + x * 8, 8);
                for (int c = 0; c < 4; ++c) out[c] = v[c];
            } else if (format == DXGI_FORMAT_R10G10B10A2_UNORM) {
                uint32_t v;
                std::memcpy(&v, row + x * 4, 4);
                out[0] = v & 1023, out[1] = (v >> 10) & 1023, out[2] = (v >> 20) & 1023, out[3] = v >> 30;
            } else {
                const unsigned char *p = row + x * 4;
                const bool bgra = format == DXGI_FORMAT_B8G8R8A8_UNORM || format == DXGI_FORMAT_B8G8R8A8_UNORM_SRGB;
                out[0] = p[bgra ? 2 : 0], out[1] = p[1], out[2] = p[bgra ? 0 : 2], out[3] = p[3];
            }
        }
    }
    ctx->Unmap(staging, 0);
    return true;
}
bool read_texture(ID3D11Texture2D *tex, Target &out) {
    D3D11_TEXTURE2D_DESC d{};
    tex->GetDesc(&d);
    if (!out.create(d.Width, d.Height, d.Format)) return false;
    ctx->CopyResource(out.tex, tex);
    return out.read();
}

// The worst deviation, in LSB, seen per scenario (minor 8 of fix round 1).
// DRAW3D_TOL_REPORT=1 prints it as each scenario ends.
float worstLsb = 0.f;
int worstTol = 0, worstLine = 0;
void tolerance_report(const char *scenario) {
    if (GetEnvironmentVariableA("DRAW3D_TOL_REPORT", nullptr, 0))
        std::printf("  tolerance %-42s worst %.2f LSB (allowed %d, line %d)\n", scenario, double(worstLsb), worstTol,
                    worstLine);
    worstLsb = 0.f, worstTol = 0, worstLine = 0;
}
namespace {
void note(float lsb, int tol, int line) {
    if (lsb > worstLsb) worstLsb = lsb, worstTol = tol, worstLine = line;
}
}
void expect_channel(const Target &t, unsigned x, unsigned y, int ch, float v, int tol, int line, const char *what) {
    static const char names[] = "RGBA";
    if (t.is_float()) {
        // One fp16 LSB: the spacing at |v| (10-bit mantissa), floored at 2^-14.
        const float got = t.value(x, y, ch), mag = std::fabs(v);
        const float lsb = mag * (1.f / 1024.f) > 1.f / 16384.f ? mag * (1.f / 1024.f) : 1.f / 16384.f;
        note(std::fabs(got - v) / lsb, tol, line);
        checkf(std::fabs(got - v) <= tol * lsb, line, "%s: (%u,%u).%c = %.6f, expected %.6f +- %d fp16 LSB", what,
               x, y, names[ch], double(got), double(v), tol);
        return;
    }
    const float clamped = v < 0.f ? 0.f : v > 1.f ? 1.f : v;
    const int want = int(clamped * float(t.max_code(ch)) + 0.5f), got = int(t.code(x, y, ch));
    note(float(got > want ? got - want : want - got), tol, line);
    checkf(got - want <= tol && want - got <= tol, line, "%s: (%u,%u).%c = %d, expected %d +- %d", what, x, y,
           names[ch], got, want, tol);
}
void expect_same(const Target &t, const Target &before, unsigned x, unsigned y, int tol, int line, const char *what) {
    for (int ch = 0; ch < 4; ++ch) {
        const int got = int(t.code(x, y, ch)), want = int(before.code(x, y, ch));
        checkf(got - want <= tol && want - got <= tol, line, "%s: (%u,%u) channel %d = %d, unchanged value %d", what,
               x, y, ch, got, want);
    }
}

V3 world_at(float px, float py, float z, unsigned w, unsigned h) {
    return {(px / float(w) * 2.f - 1.f) * z, (1.f - py / float(h) * 2.f) * z, z};
}
float shade(V3 n) {
    const float len = std::sqrt(n.x * n.x + n.y * n.y + n.z * n.z), k = 1.f / std::sqrt(3.f);
    const float d = (-n.x + n.y - n.z) * k / len;
    return 0.55f + 0.45f * (d > 0.f ? d : 0.f);
}

Packet::Packet(unsigned w, unsigned hgt) : vw(w), vh(hgt) {
    h.magic = D3_PACKET_MAGIC;
    h.abiVersion = D3_ABI_VERSION;
    // clip.x = x, wire clip.y = -y (Openplanet NDC y is down), clip.w = z.
    const float m[16] = {1, 0, 0, 0, 0, -1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0};
    std::memcpy(h.viewProj, m, sizeof(m));
    h.viewport[2] = float(w), h.viewport[3] = float(hgt);
    h.nearZ = kNear, h.farZ = kFar, h.pxScale = 1.f;  // sizes in tests are plain pixels unless set
    h.worldSlackM = 0.10f, h.worldSlackPerM = 0.002f;  // the producer defaults (spec 03, 1.1)
}
std::vector<unsigned char> Packet::bytes(uint64_t seq) const {
    D3PacketHeader head = h;
    head.seq = seq;
    head.solidVerts = uint32_t(solid.size()), head.translucentVerts = uint32_t(trans.size());
    head.translucentRanges = uint32_t(ranges.size()), head.strokeSegs = uint32_t(strokes.size());
    head.dashStyles = uint32_t(dashes.size());
    const size_t sizes[5] = {solid.size() * 20, trans.size() * 16, ranges.size() * 16, strokes.size() * 48,
                             dashes.size() * 16};
    const void *data[5] = {solid.data(), trans.data(), ranges.data(), strokes.data(), dashes.data()};
    size_t total = 160;
    for (size_t s : sizes) total += (s + 15) & ~size_t{15};
    std::vector<unsigned char> out(total, 0);
    std::memcpy(out.data(), &head, sizeof(head));
    size_t at = 160;
    for (int i = 0; i < 5; ++i) {
        if (sizes[i]) std::memcpy(out.data() + at, data[i], sizes[i]);
        at += (sizes[i] + 15) & ~size_t{15};
    }
    return out;
}
namespace {
int8_t snorm(float v) { return int8_t(v >= 0.f ? int(v * 127.f + 0.5f) : -int(-v * 127.f + 0.5f)); }
}
void Packet::solid_tri(V3 a, V3 b, V3 c, const uint8_t rgb[3], V3 n, uint8_t layer) {
    for (const V3 &p : {a, b, c}) {
        D3SolidVertex v{};
        v.pos[0] = p.x, v.pos[1] = p.y, v.pos[2] = p.z;
        v.normal[0] = snorm(n.x), v.normal[1] = snorm(n.y), v.normal[2] = snorm(n.z);
        v.layer = layer;
        v.rgba[0] = rgb[0], v.rgba[1] = rgb[1], v.rgba[2] = rgb[2], v.rgba[3] = 255;
        solid.push_back(v);
    }
}
void Packet::solid_quad(V3 a, V3 b, V3 c, V3 d, const uint8_t rgb[3], V3 n) {
    solid_tri(a, b, c, rgb, n);
    solid_tri(a, c, d, rgb, n);
}
void Packet::solid_rect(float x0, float y0, float x1, float y1, float z, const uint8_t rgb[3], bool lit) {
    solid_quad(at(x0, y0, z), at(x1, y0, z), at(x1, y1, z), at(x0, y1, z), rgb, lit ? V3{0, 0, -1} : V3{0, 0, 0});
}
void cube(Packet &p, V3 c, float k, const uint8_t (*rgb)[3]) {
    // Outward normal N with tangents U, V where U × V = N.
    const struct { V3 n, u, v; } faces[6] = {
        {{0, 0, -1}, {0, 1, 0}, {1, 0, 0}}, {{0, 0, 1}, {1, 0, 0}, {0, 1, 0}},
        {{-1, 0, 0}, {0, 0, 1}, {0, 1, 0}}, {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}},
        {{0, -1, 0}, {1, 0, 0}, {0, 0, 1}}, {{0, 1, 0}, {0, 0, 1}, {1, 0, 0}}};
    for (int f = 0; f < 6; ++f) {
        const auto &F = faces[f];
        auto corner = [&](float su, float sv) {
            return V3{c.x + k * (F.n.x + su * F.u.x + sv * F.v.x), c.y + k * (F.n.y + su * F.u.y + sv * F.v.y),
                      c.z + k * (F.n.z + su * F.u.z + sv * F.v.z)};
        };
        p.solid_quad(corner(-1, -1), corner(1, -1), corner(1, 1), corner(-1, 1), rgb[f], F.n);
    }
}
void Packet::trans_tri(V3 a, V3 b, V3 c, const uint8_t rgba[4]) {
    for (const V3 &p : {a, b, c}) trans.push_back({{p.x, p.y, p.z}, {rgba[0], rgba[1], rgba[2], rgba[3]}});
}
void Packet::close_range(uint32_t flags) {
    const uint32_t end = uint32_t(trans.size());
    ranges.push_back({rangeStart_, end - rangeStart_, flags, 0});
    rangeStart_ = end;
}
void Packet::trans_rect(float x0, float y0, float x1, float y1, float z, const uint8_t rgba[4], uint32_t flags) {
    const V3 a = at(x0, y0, z), b = at(x1, y0, z), c = at(x1, y1, z), d = at(x0, y1, z);
    trans_tri(a, b, c, rgba);
    trans_tri(a, c, d, rgba);
    close_range(flags);
}
D3StrokeSeg &Packet::seg(V3 p0, float s0, V3 p1, float s1, float halfWidthPx, const uint8_t rgba[4], uint8_t flags,
                         uint16_t caps, uint16_t dash) {
    D3StrokeSeg s{};
    s.p0[0] = p0.x, s.p0[1] = p0.y, s.p0[2] = p0.z, s.s0 = s0;
    s.p1[0] = p1.x, s.p1[1] = p1.y, s.p1[2] = p1.z, s.s1 = s1;
    s.halfWidthPx = halfWidthPx;
    std::memcpy(s.rgba, rgba, 4);
    s.dashIndex = dash, s.flags = flags, s.capFlags = caps;
    strokes.push_back(s);
    return strokes.back();
}

uint64_t next_seq() {
    static uint64_t seq = 1000;
    return ++seq;
}
void all_world(Packet &p) {
    for (auto &v : p.solid) v.layer = 1;
    for (auto &r : p.ranges) r.flags |= D3_RANGE_WORLD;
    for (auto &s : p.strokes) s.flags |= uint8_t(D3_STROKE_WORLD);
}
float scene_d(float z) { return kNear * (kFar - z) / (z * (kFar - kNear)); }
bool SceneDepth::create(unsigned width, unsigned height, unsigned sampleCount, DepthAt at, void *user,
                        unsigned format) {
    destroy();
    D3D11_TEXTURE2D_DESC d{};
    d.Width = width, d.Height = height, d.MipLevels = d.ArraySize = 1;
    // The plain R32 family: the D32_FLOAT view the MS init draw renders
    // through and the R32_FLOAT view the DLL reads are native formats here.
    // The plain R32 family: the D32_FLOAT view the MS init draw renders
    // through and the R32_FLOAT view the DLL reads are native formats here.
    // The packed R32G8X24 family is the fallback: llvmpipe renders its 2x MSAA
    // depth where the plain family's is refused.
    d.Format = format ? DXGI_FORMAT(format) : DXGI_FORMAT_R32_TYPELESS;
    d.SampleDesc = {sampleCount, 0};
    d.Usage = D3D11_USAGE_DEFAULT, d.BindFlags = D3D11_BIND_DEPTH_STENCIL | D3D11_BIND_SHADER_RESOURCE;
    // R32G8X24 packs one depth float and the stencil byte into 8 bytes per sample.
    // The per-sample floats, sample-major rows (the MS draw's table layout).
    std::vector<float> floats(size_t(width) * height * sampleCount, 0.f);
    for (unsigned y = 0; y < height; ++y)
        for (unsigned x = 0; x < width; ++x)
            for (unsigned s = 0; s < sampleCount; ++s)
                floats[(size_t(y) * sampleCount + s) * width + x] = at(x, y, s, user);
    if (sampleCount == 1) {
        D3D11_SUBRESOURCE_DATA init{floats.data(), UINT(width * 4), 0};
        if (FAILED(dev->CreateTexture2D(&d, &init, &tex))) return false;
    } else {
        // MSAA textures take no initial data: the per-sample depths are drawn
        // (SV_Depth, one sample invocation at a time) from an uploaded table.
        // llvmpipe/WARP intermittently refuses MSAA depth textures; retry a few
        // times before giving up.
        UINT msLevels = 0;
        dev->CheckMultisampleQualityLevels(d.Format, d.SampleDesc.Count, &msLevels);
        HRESULT hrTex = E_FAIL;
        for (int attempt = 0; attempt < 8 && FAILED(hrTex); ++attempt) {
            hrTex = dev->CreateTexture2D(&d, nullptr, &tex);
            if (FAILED(hrTex)) Sleep(20);
        }
        if (FAILED(hrTex)) {
            return false;
        }
        D3D11_TEXTURE2D_DESC td{};
        td.Width = width, td.Height = height * sampleCount, td.MipLevels = 1, td.ArraySize = 1;
        td.Format = DXGI_FORMAT_R32_FLOAT, td.Usage = D3D11_USAGE_IMMUTABLE;
        td.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        D3D11_SUBRESOURCE_DATA tinit{floats.data(), UINT(width * 4), 0};
        ID3D11Texture2D *table = nullptr;
        const HRESULT hr_table = dev->CreateTexture2D(&td, &tinit, &table);

        // The pixel shader runs per sample (SV_SampleIndex) and reads that
        // sample's row of the table.
        static const char *const src = R"hlsl(
Texture2D<float> table : register(t0);
cbuffer Cfg : register(b0) { uint4 cfg; }  // x: sample count
float4 vs_main(uint id : SV_VertexID) : SV_POSITION {
    return float4(float(id & 1u) * 2.f - 1.f, 1.f - float(id >> 1u) * 2.f, 0.5f, 1.f);
}
struct PsIn { float4 pos : SV_POSITION; uint sample : SV_SampleIndex; };
struct PsOut { float4 c : SV_TARGET; float d : SV_DEPTH; };
PsOut ps_main(PsIn i) {
    PsOut o;
    o.c = float4(1, 1, 1, 1);
    o.d = table.Load(int3(int2(i.pos.xy), int(i.pos.y) * cfg.x + i.sample));
    return o;
}
)hlsl";
        HMODULE compiler = nullptr;
        const auto compile = draw3d::load_compiler(compiler);
        if (!compile) { std::printf("DBG ms: compiler\n"); return false; }
        ID3D11VertexShader *vs = nullptr;
        ID3D11PixelShader *ps = nullptr;
        ID3D10Blob *vsb = nullptr, *psb = nullptr, *err = nullptr;
        const bool compiled = SUCCEEDED(compile(src, std::strlen(src), "rt_ms_depth", nullptr, nullptr, "vs_main",
                                                "vs_5_0", D3DCOMPILE_ENABLE_STRICTNESS, 0, &vsb, &err)) &&
            SUCCEEDED(compile(src, std::strlen(src), "rt_ms_depth", nullptr, nullptr, "ps_main", "ps_5_0",
                              D3DCOMPILE_ENABLE_STRICTNESS, 0, &psb, &err)) &&
            SUCCEEDED(dev->CreateVertexShader(vsb->GetBufferPointer(), vsb->GetBufferSize(), nullptr, &vs)) &&
            SUCCEEDED(dev->CreatePixelShader(psb->GetBufferPointer(), psb->GetBufferSize(), nullptr, &ps));
        if (vsb) vsb->Release();
        if (psb) psb->Release();
        if (err) err->Release();
        // FreeLibrary skipped: unloading d3dcompiler under Wine crashes here.

        ID3D11ShaderResourceView *tsrv = nullptr;
        ID3D11DepthStencilView *dsv = nullptr;
        ID3D11RasterizerState *raster = nullptr;
        ID3D11Buffer *cfgBuf = nullptr;
        D3D11_SHADER_RESOURCE_VIEW_DESC sv{};
        sv.Format = DXGI_FORMAT_R32_FLOAT;
        sv.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
        sv.Texture2D.MipLevels = 1;
        D3D11_DEPTH_STENCIL_VIEW_DESC dv{};
        dv.Format = DXGI_FORMAT_D32_FLOAT;  // the R32 family's DSV view
        dv.ViewDimension = D3D11_DSV_DIMENSION_TEXTURE2DMS;
        D3D11_RASTERIZER_DESC rd{};
        rd.FillMode = D3D11_FILL_SOLID, rd.CullMode = D3D11_CULL_NONE, rd.DepthClipEnable = TRUE;
        D3D11_BUFFER_DESC cb{};
        cb.ByteWidth = 16, cb.Usage = D3D11_USAGE_IMMUTABLE, cb.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
        const unsigned cfgData[4] = {sampleCount, 0, 0, 0};
        D3D11_SUBRESOURCE_DATA cinit{cfgData, 0, 0};
        const bool ready = SUCCEEDED(dev->CreateShaderResourceView(table, &sv, &tsrv)) &&
            SUCCEEDED(dev->CreateDepthStencilView(tex, &dv, &dsv)) &&
            SUCCEEDED(dev->CreateRasterizerState(&rd, &raster)) && SUCCEEDED(dev->CreateBuffer(&cb, &cinit, &cfgBuf));
        if (!ready) { std::printf("DBG ms: ready srv=%d dsv=%d ras=%d buf=%d\n", tsrv != nullptr, dsv != nullptr, raster != nullptr, cfgBuf != nullptr);
            if (tsrv) tsrv->Release();
            if (dsv) dsv->Release();
            if (raster) raster->Release();
            if (cfgBuf) cfgBuf->Release();
            table->Release();
            return false;
        }
        // Save only what the caller might inspect next; every scenario rebinds
        // its own state before it draws.
        ID3D11RenderTargetView *oldRtv[D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT] = {};
        ID3D11DepthStencilView *oldDsv = nullptr;
        ctx->OMGetRenderTargets(D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT, oldRtv, &oldDsv);
        D3D11_VIEWPORT vp{0.f, 0.f, float(width), float(height), 0.f, 1.f};
        ctx->RSSetViewports(1, &vp);
        ctx->RSSetState(raster);
        ID3D11Texture2D *dbgTex = nullptr;
        ID3D11RenderTargetView *dbgRtv = nullptr;
        D3D11_TEXTURE2D_DESC dd2{width, height, 1, 1, DXGI_FORMAT_R8G8B8A8_UNORM, {1, 0}, D3D11_USAGE_DEFAULT,
                                 D3D11_BIND_RENDER_TARGET, 0, 0};
        dev->CreateTexture2D(&dd2, nullptr, &dbgTex);
        if (dbgTex) dev->CreateRenderTargetView(dbgTex, nullptr, &dbgRtv);
        ctx->OMSetRenderTargets(dbgRtv ? 1 : 0, &dbgRtv, dsv);
        ctx->OMSetBlendState(nullptr, nullptr, 0xffffffffu);
        ID3D11DepthStencilState *alwaysWrite = nullptr;
        {
            D3D11_DEPTH_STENCIL_DESC ds{};
            ds.DepthEnable = TRUE, ds.DepthWriteMask = D3D11_DEPTH_WRITE_MASK_ALL,
            ds.DepthFunc = D3D11_COMPARISON_ALWAYS;
            dev->CreateDepthStencilState(&ds, &alwaysWrite);
        }
        ctx->OMSetDepthStencilState(alwaysWrite, 0);
        ctx->ClearDepthStencilView(dsv, D3D11_CLEAR_DEPTH, 1.f, 0);
        ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        ctx->VSSetShader(vs, nullptr, 0);
        ctx->PSSetShader(ps, nullptr, 0);
        ctx->PSSetShaderResources(0, 1, &tsrv);
        ctx->PSSetConstantBuffers(0, 1, &cfgBuf);
        ctx->Draw(3, 0);
        // Self-check: read the depth back through a TEXTURE2DMS SRV, exactly the
        // DLL's read path. If the rasterizer could not render MSAA depth, the
        // scenarios that depend on content skip (contentOk stays false).
        {
            static char csrc[512];
            std::snprintf(csrc, sizeof(csrc),
                "Texture2DMS<float, %u> scene : register(t1);\n"
                "float4 ps_check(float4 pos : SV_POSITION) : SV_TARGET { return scene.Load(int2(pos.xy), 0).xxxx; }\n",
                sampleCount);
            ID3D10Blob *csb = nullptr, *cerr = nullptr;
            ID3D11PixelShader *psCheck = nullptr;
            if (SUCCEEDED(compile(csrc, std::strlen(csrc), "rt_ms_check", nullptr, nullptr, "ps_check", "ps_5_0",
                                  D3DCOMPILE_ENABLE_STRICTNESS, 0, &csb, &cerr)) &&
                SUCCEEDED(dev->CreatePixelShader(csb->GetBufferPointer(), csb->GetBufferSize(), nullptr, &psCheck))) {
                D3D11_SHADER_RESOURCE_VIEW_DESC ssv{};
                ssv.Format = DXGI_FORMAT_R32_FLOAT;
                ssv.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DMS;
                ID3D11ShaderResourceView *ssrv = nullptr;
                if (SUCCEEDED(dev->CreateShaderResourceView(tex, &ssv, &ssrv))) {
                    ctx->OMSetRenderTargets(1, &dbgRtv, nullptr);
                    ctx->PSSetShader(psCheck, nullptr, 0);
                    ctx->PSSetShaderResources(1, 1, &ssrv);
                    ctx->Draw(3, 0);
                    ssrv->Release();
                }
                psCheck->Release();
            }
            if (csb) csb->Release();
            if (cerr) cerr->Release();
        }
        // DBG readback of the marker
        {
            D3D11_TEXTURE2D_DESC sd2 = dd2;
            sd2.Usage = D3D11_USAGE_STAGING, sd2.BindFlags = 0, sd2.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            ID3D11Texture2D *staging = nullptr;
            if (dbgTex && SUCCEEDED(dev->CreateTexture2D(&sd2, nullptr, &staging))) {
                ctx->CopyResource(staging, dbgTex);
                D3D11_MAPPED_SUBRESOURCE m{};
                if (SUCCEEDED(ctx->Map(staging, 0, D3D11_MAP_READ, 0, &m))) {
                    const unsigned *px = static_cast<const unsigned *>(m.pData);
                    const unsigned v = px[(height / 2) * (m.RowPitch / 4) + width / 2] & 0xffu;
                    contentOk = v >= 10 && v <= 20;  // scene_d(8) = 0.058 -> ~15/255
                    ctx->Unmap(staging, 0);
                } else std::printf("DBG ms marker: map failed\n");
                staging->Release();
            }
        }
        ctx->OMSetRenderTargets(D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT, oldRtv, oldDsv);
        for (UINT i = 0; i < D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT; ++i)
            if (oldRtv[i]) oldRtv[i]->Release();
        if (oldDsv) oldDsv->Release();
        if (dbgRtv) dbgRtv->Release();
        if (dbgTex) dbgTex->Release();
        if (alwaysWrite) alwaysWrite->Release();
        vs->Release();
        ps->Release();
        tsrv->Release();
        dsv->Release();
        raster->Release();
        cfgBuf->Release();
        table->Release();
    }
    w = width, h = height, samples = sampleCount;
    return true;
}
void SceneDepth::destroy() {
    // Clear the DLL's cached view first: the harness binds once for the whole
    // suite, so a view left behind would bleed into the next test.
    if (tex) D3_SetSceneDepth(nullptr, token);
    if (tex) tex->Release();
    tex = nullptr, w = h = 0, samples = 1;
}
int32_t SceneDepth::set() const { return tex ? D3_SetSceneDepth(tex, token) : D3_SetSceneDepth(nullptr, token); }
int32_t submit(const Packet &p) {
    const auto bytes = p.bytes(next_seq());
    const int32_t rc = D3_SubmitFrame(bytes.data(), uint32_t(bytes.size()), token);
    if (rc) std::fprintf(stderr, "  SubmitFrame: %d (%s)\n", rc, D3_LastError());
    return rc;
}
int32_t draw(Target &t) { return draw3d::test_draw_to(token, t.tex); }
int32_t rebind() {
    const int32_t rc = D3_Bind(dev, ctx, swap, 0, &token);
    if (rc) std::fprintf(stderr, "  Bind: %d (%s)\n", rc, D3_LastError());
    return rc;
}
D3Stats stats() {
    D3Stats s{};
    D3_Stats(&s, sizeof(s));
    return s;
}

// Minimal PNG: 8-bit RGBA, stored (uncompressed) deflate blocks.
namespace {
uint32_t crc_table[256];
uint32_t crc(const unsigned char *p, size_t n, uint32_t c = 0xffffffffu) {
    if (!crc_table[1])
        for (uint32_t i = 0; i < 256; ++i) {
            uint32_t v = i;
            for (int k = 0; k < 8; ++k) v = v & 1 ? 0xedb88320u ^ (v >> 1) : v >> 1;
            crc_table[i] = v;
        }
    for (size_t i = 0; i < n; ++i) c = crc_table[(c ^ p[i]) & 0xff] ^ (c >> 8);
    return c;
}
void be32(std::vector<unsigned char> &o, uint32_t v) {
    for (int s = 24; s >= 0; s -= 8) o.push_back(uint8_t(v >> s));
}
void chunk(std::vector<unsigned char> &file, const char *type, const std::vector<unsigned char> &data) {
    be32(file, uint32_t(data.size()));
    const size_t start = file.size();
    file.insert(file.end(), type, type + 4);
    file.insert(file.end(), data.begin(), data.end());
    be32(file, crc(file.data() + start, file.size() - start) ^ 0xffffffffu);
}
}  // namespace
bool write_png(const char *name, const Target &t) {
    std::vector<unsigned char> raw;
    for (unsigned y = 0; y < t.h; ++y) {
        raw.push_back(0);
        for (unsigned x = 0; x < t.w; ++x) {
            for (int ch = 0; ch < 3; ++ch) {
                const float v = t.is_float() ? srgb_encode(t.value(x, y, ch)) : t.value(x, y, ch);
                raw.push_back(unorm8(v));
            }
            raw.push_back(255);
        }
    }
    std::vector<unsigned char> z = {0x78, 0x01};
    for (size_t at = 0; at < raw.size();) {
        const size_t n = raw.size() - at < 65535 ? raw.size() - at : 65535;
        z.push_back(at + n == raw.size() ? 1 : 0);
        z.push_back(uint8_t(n)), z.push_back(uint8_t(n >> 8)), z.push_back(uint8_t(~n)), z.push_back(uint8_t(~n >> 8));
        z.insert(z.end(), raw.begin() + at, raw.begin() + at + n);
        at += n;
    }
    uint32_t a = 1, b = 0;
    for (unsigned char c : raw) a = (a + c) % 65521, b = (b + a) % 65521;
    be32(z, (b << 16) | a);
    std::vector<unsigned char> file = {0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'};
    std::vector<unsigned char> ihdr;
    be32(ihdr, t.w), be32(ihdr, t.h);
    ihdr.insert(ihdr.end(), {8, 6, 0, 0, 0});
    chunk(file, "IHDR", ihdr);
    chunk(file, "IDAT", z);
    chunk(file, "IEND", {});
    char path[MAX_PATH];
    std::snprintf(path, sizeof(path), "%s\\%s", outDir, name);
    FILE *f = std::fopen(path, "wb");
    if (!f) return false;
    const bool ok = std::fwrite(file.data(), 1, file.size(), f) == file.size();
    return std::fclose(f) == 0 && ok;
}
}  // namespace rt

int main(int argc, char **argv) {
    using namespace rt;
    if (argc != 3) {
        std::fprintf(stderr, "usage: draw3d_render <draw3d.dll> <png output dir>\n");
        return 2;
    }
    outDir = argv[2];
    // A crash ends the run with a code instead of waiting in winedbg.
    SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX);
    WNDCLASSA wc{};
    wc.lpfnWndProc = DefWindowProcA;
    wc.hInstance = GetModuleHandleA(nullptr);
    wc.lpszClassName = "Draw3DRender";
    REQUIRE(RegisterClassA(&wc));
    const HWND window = CreateWindowA(wc.lpszClassName, "hidden Draw3D render test", WS_OVERLAPPEDWINDOW, 0, 0,
                                      kSize, kSize, nullptr, nullptr, wc.hInstance, nullptr);
    REQUIRE(window);
    DXGI_SWAP_CHAIN_DESC sd{};
    sd.BufferDesc.Width = kSize, sd.BufferDesc.Height = kSize;
    sd.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    sd.SampleDesc.Count = 1, sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT, sd.BufferCount = 1;
    sd.OutputWindow = window, sd.Windowed = TRUE, sd.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
    const struct { D3D_DRIVER_TYPE type; const char *name; } drivers[] = {
        {D3D_DRIVER_TYPE_WARP, "WARP"}, {D3D_DRIVER_TYPE_HARDWARE, "HARDWARE"}};
    for (const auto &d : drivers) {
        const HRESULT hr = D3D11CreateDeviceAndSwapChain(nullptr, d.type, nullptr, 0, nullptr, 0, D3D11_SDK_VERSION,
                                                         &sd, &swap, &dev, nullptr, &ctx);
        std::printf("D3D11CreateDeviceAndSwapChain %s: 0x%08lx\n", d.name, static_cast<unsigned long>(hr));
        if (SUCCEEDED(hr)) break;
    }
    REQUIRE(swap && dev && ctx);
    run_fresh_image_tests();
    REQUIRE(rebind() == D3_OK);
    std::printf("bound: overlay %ux%u msaa %u\n", stats().overlayW, stats().overlayH, stats().msaa);
    run_draw_tests();
    run_frame_tests();
    run_state_tests();
    D3_Detach(token);
    run_dll_tests(argv[1]);
    swap->Release();
    ctx->Release();
    dev->Release();
    DestroyWindow(window);
    return test::report();
}
