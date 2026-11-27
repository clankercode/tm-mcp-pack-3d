// DEV-only texture debugging (debug_textures.h, spec 09). Compiled only with DRAW3D_DEBUG_TEXTURES.
// The held game texture is never written: it is a shader-resource source and a CopySubresourceRegion
// source, nothing else. Every reference and object it owns is released on hide (op 2 arg 0), a new hold,
// D3_Detach, D3_ReleaseAll, device loss and pass_release. Nothing allocates on the draw path; the
// per-hold objects (constants, points, staging, the MS sample target) are created once inside op 2.
#include "debug_textures.h"
#include <cmath>
#include <cstdio>
#include <cstring>

namespace draw3d {
// The embedded base sources live in pipelines.cpp at draw3d scope (shaders.inc).
extern const char *const kSolidHlsl;
extern const char *const kTranslucentHlsl;
extern const char *const kStrokeHlsl;
extern const char *const kCompositeHlsl;
#ifdef DRAW3D_DEBUG_TEXTURES
extern const char *const kCommonHlsl;  // DEV builds only (tools/embed-shaders.cmake)
#endif

namespace {
template <typename T> void drop(T *&p) {
    if (p) p->Release();
    p = nullptr;
}

// The PS b1 layout every debug shader reads (the preview's mapping, refreshed per frame at bind).
struct DebugConstants {
    float mode[4];   // x: mode (1,2,3), y: occlude on, z: contourM, w: maxRangeM
    float lin[4];    // A, B, C, slackM: view depth = A / (d·B + C)
    float size[4];   // depth w, h; backbuffer w, h
    float range[4];  // lo, hi, slackPerM, channels (1: single-channel grey)
    float rect[4];   // the inset rect in pixels: x0, y0, w, h
};

struct DebugState {
    ID3D11Texture2D *texture{};          // our reference (the view holds one too)
    ID3D11ShaderResourceView *srv{};     // the debug view (TEXTURE2D or TEXTURE2DMS)
    ID3D11Buffer *constants{};           // DebugConstants
    ID3D11Buffer *points{};              // the MS sample draw's 4 float4 pairs + cfg
    ID3D11Texture2D *staging{};          // the 1x readback, the held format (exact bytes)
    ID3D11Texture2D *msTarget{};         // the MS readback's 8x1 RGBA32F target
    ID3D11RenderTargetView *msRtv{};
    ID3D11Texture2D *msStaging{};
    ID3D11ShaderResourceView *savedT2{}; // the game's PS t2 across the pass
    D3D11_TEXTURE2D_DESC desc{};
    D3DebugPreview preview{};
    D3DebugSamples samples{};
    uint32_t point[16]{}, pointCount{}, sampleIndex{};
    uint32_t readbackState{};            // 0 idle, 1 requested (copy at the next draw), 2 copied (map)
    uint32_t draws{}, copyFrame{}, lastBackW{}, lastBackH{};
    int variant{};                       // debug_sample_variant(count); -1: no shader for that count
};
DebugState d{};

int32_t dfail(const char *detail) { return fail(D3_ERR_ARGS, detail); }

// Spec 09 § Views: the resource -> SRV format table. DXGI_FORMAT_UNKNOWN means not viewable.
DXGI_FORMAT debug_srv_format(DXGI_FORMAT f) {
    switch (f) {
    case DXGI_FORMAT_R32G8X24_TYPELESS: return DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS;
    case DXGI_FORMAT_R24G8_TYPELESS: return DXGI_FORMAT_R24_UNORM_X8_TYPELESS;
    case DXGI_FORMAT_R32_TYPELESS: return DXGI_FORMAT_R32_FLOAT;
    case DXGI_FORMAT_R16_TYPELESS: return DXGI_FORMAT_R16_UNORM;
    case DXGI_FORMAT_R11G11B10_FLOAT: case DXGI_FORMAT_R16G16B16A16_FLOAT: case DXGI_FORMAT_R8G8B8A8_UNORM:
    case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB: case DXGI_FORMAT_B8G8R8A8_UNORM: case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB:
    case DXGI_FORMAT_R10G10B10A2_UNORM: case DXGI_FORMAT_R16_FLOAT: case DXGI_FORMAT_R32_FLOAT:
    case DXGI_FORMAT_R8_UNORM: case DXGI_FORMAT_R16G16_FLOAT:
        return f;
    case DXGI_FORMAT_R8G8B8A8_TYPELESS: return DXGI_FORMAT_R8G8B8A8_UNORM;
    case DXGI_FORMAT_B8G8R8A8_TYPELESS: return DXGI_FORMAT_B8G8R8A8_UNORM;
    case DXGI_FORMAT_R10G10B10A2_TYPELESS: return DXGI_FORMAT_R10G10B10A2_UNORM;
    case DXGI_FORMAT_R16G16B16A16_TYPELESS: return DXGI_FORMAT_R16G16B16A16_UNORM;
    default: return DXGI_FORMAT_UNKNOWN;
    }
}
uint32_t debug_channels(DXGI_FORMAT f) {
    switch (f) {
    case DXGI_FORMAT_R32G8X24_TYPELESS: case DXGI_FORMAT_R24G8_TYPELESS: case DXGI_FORMAT_R32_TYPELESS:
    case DXGI_FORMAT_R16_TYPELESS: case DXGI_FORMAT_R16_FLOAT: case DXGI_FORMAT_R32_FLOAT:
    case DXGI_FORMAT_R8_UNORM:
        return 1;
    case DXGI_FORMAT_R16G16_FLOAT:
        return 2;
    default:
        return 4;
    }
}
uint32_t texel_bytes(DXGI_FORMAT f) {
    switch (f) {
    case DXGI_FORMAT_R32G8X24_TYPELESS: return 8;
    case DXGI_FORMAT_R16_TYPELESS: case DXGI_FORMAT_R16_UNORM: return 2;
    default: return 4;
    }
}
float decode(DXGI_FORMAT f, uint32_t lo) {
    switch (f) {
    case DXGI_FORMAT_R24G8_TYPELESS: return float(lo & 0xffffffu) / 16777215.f;
    case DXGI_FORMAT_R16_TYPELESS: case DXGI_FORMAT_R16_UNORM: return float(lo & 0xffffu) / 65535.f;
    default: { float v; std::memcpy(&v, &lo, sizeof(v)); return v; }
    }
}

void fill_desc(D3DebugDesc &out, const D3D11_TEXTURE2D_DESC &t) {
    out.width = t.Width, out.height = t.Height, out.mips = t.MipLevels, out.arraySize = t.ArraySize;
    out.format = t.Format, out.samples = t.SampleDesc.Count, out.quality = t.SampleDesc.Quality;
    out.usage = t.Usage, out.bindFlags = t.BindFlags, out.cpuFlags = t.CPUAccessFlags, out.miscFlags = t.MiscFlags;
    const DXGI_FORMAT srv = (t.BindFlags & D3D11_BIND_SHADER_RESOURCE) ? debug_srv_format(t.Format)
                                                                       : DXGI_FORMAT_UNKNOWN;
    out.srvFormat = srv;
    out.srvResult = srv != DXGI_FORMAT_UNKNOWN ? 0u : uint32_t(E_INVALIDARG);
}

// Everything a hold owns (spec 09 § Lifetime). The preview request itself stays (mode 0 until changed).
void release_hold() {
    drop(d.msStaging), drop(d.msRtv), drop(d.msTarget), drop(d.staging);
    drop(d.points), drop(d.constants), drop(d.srv), drop(d.texture);
    d.desc = D3D11_TEXTURE2D_DESC{};
    d.samples = D3DebugSamples{};
    d.readbackState = 0;
    d.variant = 0;
}

int32_t create_per_hold(ID3D11Device *device) {
    if (!d.texture) return D3_OK;
    D3D11_BUFFER_DESC cb{};
    cb.Usage = D3D11_USAGE_DEFAULT;
    cb.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    cb.ByteWidth = sizeof(DebugConstants);
    HRESULT hr = device->CreateBuffer(&cb, nullptr, &d.constants);
    if (FAILED(hr) || !d.constants) {
        drop(d.constants);
        return resource_failure("debug: CreateBuffer constants", FAILED(hr) ? hr : E_POINTER);
    }
    cb.ByteWidth = 80;  // 4 float4 point pairs + cfg (sampleIndex)
    hr = device->CreateBuffer(&cb, nullptr, &d.points);
    if (FAILED(hr) || !d.points) {
        drop(d.points);
        return resource_failure("debug: CreateBuffer points", FAILED(hr) ? hr : E_POINTER);
    }
    // The 1x readback: 8x1 of the held format, so `raw` is the texel's exact bytes (stencil included).
    D3D11_TEXTURE2D_DESC t = d.desc;
    t.Width = 8, t.Height = 1, t.MipLevels = t.ArraySize = 1;
    t.SampleDesc = {1, 0};
    t.Usage = D3D11_USAGE_STAGING;
    t.BindFlags = 0;
    t.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
    t.MiscFlags = 0;
    hr = device->CreateTexture2D(&t, nullptr, &d.staging);
    if (FAILED(hr) || !d.staging) {
        drop(d.staging);
        return resource_failure("debug: CreateTexture2D staging", FAILED(hr) ? hr : E_POINTER);
    }
    if (d.desc.SampleDesc.Count > 1 && d.variant > 0) {
        // MSAA depth cannot be copied to staging: a sample-load draw into our own 8x1 RGBA32F target
        // (spec 09 § sample), which is then copied to staging.
        D3D11_TEXTURE2D_DESC m{};
        m.Width = 8, m.Height = 1, m.MipLevels = m.ArraySize = 1;
        m.Format = DXGI_FORMAT_R32G32B32A32_FLOAT;
        m.SampleDesc = {1, 0};
        m.Usage = D3D11_USAGE_DEFAULT;
        m.BindFlags = D3D11_BIND_RENDER_TARGET;
        hr = device->CreateTexture2D(&m, nullptr, &d.msTarget);
        if (SUCCEEDED(hr) && d.msTarget) hr = device->CreateRenderTargetView(d.msTarget, nullptr, &d.msRtv);
        if (SUCCEEDED(hr)) {
            m.Usage = D3D11_USAGE_STAGING;
            m.BindFlags = 0;
            m.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            hr = device->CreateTexture2D(&m, nullptr, &d.msStaging);
        }
        if (FAILED(hr) || !d.msTarget || !d.msRtv || !d.msStaging) {
            drop(d.msStaging), drop(d.msRtv), drop(d.msTarget);
            return resource_failure("debug: CreateTexture2D sample target", FAILED(hr) ? hr : E_POINTER);
        }
    }
    return D3_OK;
}

// ---- The shader sources (composed by pipelines.cpp, which owns the base programs) ----------------
// One reusable buffer per composer is enough: every compile consumes it before the next compose.

// Each composer owns its buffer: no two composes may share one (the sources are consumed by D3DCompile
// before the next compose, but a nested compose would overlap its own destination).
char *compose4(char *dst, size_t cap, const char *a, const char *b, const char *c, const char *e) {
    const int n = std::snprintf(dst, cap, "%s%s%s%s", a, b, c, e);
    return n > 0 && size_t(n) < cap ? dst : nullptr;
}
char *format_body(char *body, size_t cap, const char *tmpl, unsigned count) {
    std::snprintf(body, cap, tmpl, count);
    return body;
}

const char kDebugHead[] = "#define ps_main ps_inner\n";
const char kDebugCbuffer[] =
    "cbuffer Debug : register(b1) {\n"
    "    float4 dbgMode;   // x: mode (1,2,3), y: occlude on, z: contourM, w: maxRangeM\n"
    "    float4 dbgLin;    // A, B, C, slackM: view depth = A / (d * B + C)\n"
    "    float4 dbgSize;   // depth w, h; backbuffer w, h\n"
    "    float4 dbgRange;  // lo, hi, slackPerM, channels (1: single-channel grey)\n"
    "    float4 dbgRect;   // the inset rect in pixels: x0, y0, w, h\n"
    "};\n";

// The occlude test: the world layer's test (spec 02 § The depth test) against the HELD texture, with the
// same slack, on every record whatever its layer. The fragment's view depth comes from its depth value.
const char kOccTest1x[] =
    "Texture2D<float> debugDepth : register(t2);\n"
    "float2 dbg_texel(float2 pos) {\n"
    "    float2 t = floor((pos - viewport.xy) * dbgSize.xy / viewport.zw);\n"
    "    return clamp(t, float2(0.0, 0.0), max(dbgSize.xy - 1.0, float2(0.0, 0.0)));\n"
    "}\n"
    "float dbg_view_z(float4 pos) { return depthMap.x / max(1.0 - pos.z / depthMap.y, 1e-6); }\n"
    "void dbg_occlude_at(float2 xy, float viewZ) {\n"
    "    if (dbgMode.y < 0.5) return;\n"
    "    const float dz = debugDepth.Load(int3(int2(dbg_texel(xy)), 0));\n"
    "    if (dz <= 0.0) return;  // cleared: the sky never occludes\n"
    "    const float zScene = dbgLin.x / (dz * dbgLin.y + dbgLin.z);\n"
    "    if (zScene + dbgLin.w + dbgRange.z * viewZ < viewZ) discard;\n"
    "}\n"
    "void dbg_occlude(float4 pos) { dbg_occlude_at(pos.xy, dbg_view_z(pos)); }\n";
const char kOccTestMs[] =
    "Texture2DMS<float, %u> debugDepth : register(t2);\n"
    "float2 dbg_texel(float2 pos) {\n"
    "    float2 t = floor((pos - viewport.xy) * dbgSize.xy / viewport.zw);\n"
    "    return clamp(t, float2(0.0, 0.0), max(dbgSize.xy - 1.0, float2(0.0, 0.0)));\n"
    "}\n"
    "float dbg_view_z(float4 pos) { return depthMap.x / max(1.0 - pos.z / depthMap.y, 1e-6); }\n"
    "void dbg_occlude_at(float2 xy, float viewZ) {\n"
    "    if (dbgMode.y < 0.5) return;\n"
    "    const float dz = debugDepth.Load(int2(dbg_texel(xy)), 0);  // the view shows sample 0\n"
    "    if (dz <= 0.0) return;\n"
    "    const float zScene = dbgLin.x / (dz * dbgLin.y + dbgLin.z);\n"
    "    if (zScene + dbgLin.w + dbgRange.z * viewZ < viewZ) discard;\n"
    "}\n"
    "void dbg_occlude(float4 pos) { dbg_occlude_at(pos.xy, dbg_view_z(pos)); }\n";
// Solid and stroke declare and call d3_world_test in their own ps_main: the occlude variant defines it
// as the debug test (the scene depth at t0 never enters these shaders). M2: the world records' own gate
// stays ahead of dbg_occlude — with occlude on and no valid scene depth (worldOn false) world records
// are still skipped, never drawn tested only against the held texture. Translucent has no such call and
// no layer bit in its vertex output, so its wrapper renames the entry point and tests before it; a world
// translucent range is skipped by the pass under the same condition (pass.cpp).
const char *const kOccWorldDef[3] = {
    "void d3_world_test(SolidOut i) { if (i.world != 0u && worldMap.z < 0.5) discard; dbg_occlude(i.pos); }\n",
    "float4 ps_main(TransOut i) : SV_TARGET { dbg_occlude(i.pos); return ps_inner(i); }\n",
    // A stroke is tested at its centreline point (a chevron mark at its tip), as the world test does.
    "void d3_world_test(SegOut i) { if (i.world != 0u && worldMap.z < 0.5) discard; "
    "dbg_occlude_at(i.testPt.xy, 1.0 / i.testPt.z); }\n"};

// The composite's fullscreen variant (spec 09 § show): the whole image becomes the held depth and the
// marks composite on top. The mapping is over the full backbuffer (no viewport offset).
const char kCompositeBody1x[] =
    "Texture2D<float> debugDepth : register(t2);\n"
    "float4 ps_main(float4 pos : SV_POSITION) : SV_TARGET {\n"
    "    float4 c = ps_inner(pos);\n"
    "    if (dbgMode.x < 0.5) return c;\n"
    "    float2 t = clamp(floor(pos.xy * dbgSize.xy / dbgSize.zw), float2(0.0, 0.0),\n"
    "                     max(dbgSize.xy - 1.0, float2(0.0, 0.0)));\n"
    "    const float dz = debugDepth.Load(int3(int2(t), 0));\n"
    "    const float ws = dbgLin.x / (dz * dbgLin.y + dbgLin.z);\n"
    "    const float g = 1.0 - saturate(log2(max(ws, 0.5)) / log2(max(dbgMode.w, 2.0)));\n"
    "    const float band = dbgMode.z > 0.5 && frac(ws / dbgMode.z) < 0.06 ? 0.25 : 0.0;\n"
    "    const float3 v = dz <= 0.0 ? float3(0.05, 0.1, 0.45) : float3(g, g, g) - band;\n"
    "    return float4(c.rgb + (1.0 - c.a) * v, 1.0);\n"
    "}\n";
const char kCompositeBodyMs[] =
    "Texture2DMS<float, %u> debugDepth : register(t2);\n"
    "float4 ps_main(float4 pos : SV_POSITION) : SV_TARGET {\n"
    "    float4 c = ps_inner(pos);\n"
    "    if (dbgMode.x < 0.5) return c;\n"
    "    float2 t = clamp(floor(pos.xy * dbgSize.xy / dbgSize.zw), float2(0.0, 0.0),\n"
    "                     max(dbgSize.xy - 1.0, float2(0.0, 0.0)));\n"
    "    const float dz = debugDepth.Load(int2(t), 0);  // the view shows sample 0\n"
    "    const float ws = dbgLin.x / (dz * dbgLin.y + dbgLin.z);\n"
    "    const float g = 1.0 - saturate(log2(max(ws, 0.5)) / log2(max(dbgMode.w, 2.0)));\n"
    "    const float band = dbgMode.z > 0.5 && frac(ws / dbgMode.z) < 0.06 ? 0.25 : 0.0;\n"
    "    const float3 v = dz <= 0.0 ? float3(0.05, 0.1, 0.45) : float3(g, g, g) - band;\n"
    "    return float4(c.rgb + (1.0 - c.a) * v, 1.0);\n"
    "}\n";

// The insets: the same visualisation (depth) or the linear range (colour) inside the rect only. They
// compose from common.hlsl alone and encode for the backbuffer like the composite (params.x).
const char kInsetCommon[] =
    "float3 dbg_srgb(float3 x) {\n"
    "    x = saturate(x);\n"
    "    return (x <= 0.0031308) ? 12.92 * x : 1.055 * pow(x, 1.0 / 2.4) - 0.055;\n"
    "}\n"
    "float2 dbg_uv(float4 pos) {\n"
    "    return float2(pos.x + 0.5 - dbgRect.x, pos.y + 0.5 - dbgRect.y) / max(dbgRect.zw, float2(1.0, 1.0));\n"
    "}\n"
    "float2 dbg_texel_uv(float2 uv) {\n"
    "    return clamp(floor(uv * dbgSize.xy), float2(0.0, 0.0), max(dbgSize.xy - 1.0, float2(0.0, 0.0)));\n"
    "}\n";
const char kInsetDepth1x[] =
    "Texture2D<float> debugDepth : register(t2);\n"
    "float4 ps_main(float4 pos : SV_POSITION) : SV_TARGET {\n"
    "    const float dz = debugDepth.Load(int3(int2(dbg_texel_uv(dbg_uv(pos))), 0));\n"
    "    const float ws = dbgLin.x / (dz * dbgLin.y + dbgLin.z);\n"
    "    const float lo = max(dbgRange.x, 0.5), hi = max(dbgRange.y, lo + 0.5);\n"
    "    const float g = 1.0 - saturate(log2(max(ws, lo)) / log2(hi));\n"
    "    const float band = dbgMode.z > 0.5 && frac(ws / dbgMode.z) < 0.06 ? 0.25 : 0.0;\n"
    "    float3 v = dz <= 0.0 ? float3(0.05, 0.1, 0.45) : float3(g, g, g) - band;\n"
    "    if (params.x > 0.5) v = dbg_srgb(v);\n"
    "    return float4(v, 1.0);\n"
    "}\n";
const char kInsetDepthMs[] =
    "Texture2DMS<float, %u> debugDepth : register(t2);\n"
    "float4 ps_main(float4 pos : SV_POSITION) : SV_TARGET {\n"
    "    const float dz = debugDepth.Load(int2(dbg_texel_uv(dbg_uv(pos))), 0);\n"
    "    const float ws = dbgLin.x / (dz * dbgLin.y + dbgLin.z);\n"
    "    const float lo = max(dbgRange.x, 0.5), hi = max(dbgRange.y, lo + 0.5);\n"
    "    const float g = 1.0 - saturate(log2(max(ws, lo)) / log2(hi));\n"
    "    const float band = dbgMode.z > 0.5 && frac(ws / dbgMode.z) < 0.06 ? 0.25 : 0.0;\n"
    "    float3 v = dz <= 0.0 ? float3(0.05, 0.1, 0.45) : float3(g, g, g) - band;\n"
    "    if (params.x > 0.5) v = dbg_srgb(v);\n"
    "    return float4(v, 1.0);\n"
    "}\n";
const char kInsetColour1x[] =
    "Texture2D<float4> debugColour : register(t2);\n"
    "float4 ps_main(float4 pos : SV_POSITION) : SV_TARGET {\n"
    "    const float4 c = debugColour.Load(int3(int2(dbg_texel_uv(dbg_uv(pos))), 0));\n"
    "    const float lo = dbgRange.x, hi = max(dbgRange.y, lo + 1e-4);\n"
    "    float3 v = saturate((c.rgb - lo) / (hi - lo));\n"
    "    if (dbgRange.w < 1.5) v = v.xxx;  // single-channel formats are shown grey\n"
    "    if (params.x > 0.5) v = dbg_srgb(v);\n"
    "    return float4(v, 1.0);\n"
    "}\n";
const char kInsetColourMs[] =
    "Texture2DMS<float4, %u> debugColour : register(t2);\n"
    "float4 ps_main(float4 pos : SV_POSITION) : SV_TARGET {\n"
    "    const float4 c = debugColour.Load(int2(dbg_texel_uv(dbg_uv(pos))), 0);\n"
    "    const float lo = dbgRange.x, hi = max(dbgRange.y, lo + 1e-4);\n"
    "    float3 v = saturate((c.rgb - lo) / (hi - lo));\n"
    "    if (dbgRange.w < 1.5) v = v.xxx;\n"
    "    if (params.x > 0.5) v = dbg_srgb(v);\n"
    "    return float4(v, 1.0);\n"
    "}\n";

// The MS sample load: one fullscreen triangle over an 8x1 target, each pixel Loading its point's sample.
const char kSampleBody[] =
    "cbuffer Points : register(b1) { float4 pts[4]; float4 cfg; }  // point pairs; cfg.x: sampleIndex\n"
    "Texture2DMS<float, %u> debugDepth : register(t0);\n"
    "float4 ps_main(float4 pos : SV_POSITION) : SV_TARGET {\n"
    "    const uint i = uint(pos.x);\n"
    "    if (i > 7) return 0;\n"
    "    const float2 p = (i & 1) ? pts[i >> 1].zw : pts[i >> 1].xy;\n"
    "    const float v = debugDepth.Load(int2(p), int(cfg.x + 0.5));\n"
    "    return float4(v, asuint(v), 0.0, 0.0);\n"
    "}\n";
}  // namespace

const char *debug_occlude_source(int program, unsigned count) {
    if (program < 0 || program > 2) return "";
    static char body[4096], test[8192], source[131072];
    const char *base = program == 0 ? kSolidHlsl : program == 1 ? kTranslucentHlsl : kStrokeHlsl;
    const char *tex = count > 1 ? format_body(body, sizeof(body), kOccTestMs, count) : kOccTest1x;
    if (!compose4(test, sizeof(test), kDebugCbuffer, tex, kOccWorldDef[program], "")) return nullptr;
    if (program == 1)  // translucent: rename the base entry underneath the wrapper's own ps_main
        return compose4(source, sizeof(source), kDebugHead, base, "#undef ps_main\n", test);
    return compose4(source, sizeof(source), base, test, "", "");
}
const char *debug_composite_source(unsigned count) {
    static char body[4096], tail[8192], source[131072];
    const char *tex = count > 1 ? format_body(body, sizeof(body), kCompositeBodyMs, count) : kCompositeBody1x;
    if (!compose4(tail, sizeof(tail), "#undef ps_main\n", tex, "", "")) return nullptr;
    return compose4(source, sizeof(source), kDebugHead, kCompositeHlsl, kDebugCbuffer, tail);
}
const char *debug_inset_source(bool depth, unsigned count) {
    static char body[4096], source[131072];
    const char *tail = depth
        ? (count > 1 ? format_body(body, sizeof(body), kInsetDepthMs, count) : kInsetDepth1x)
        : (count > 1 ? format_body(body, sizeof(body), kInsetColourMs, count) : kInsetColour1x);
    return compose4(source, sizeof(source), kCommonHlsl, kDebugCbuffer, kInsetCommon, tail);
}
const char *debug_sample_source(unsigned count) {
    static char body[2048], source[65536];
    return compose4(source, sizeof(source), kCommonHlsl, format_body(body, sizeof(body), kSampleBody, count), "",
                    "");
}

// ---- The export ----------------------------------------------------------------------------------

int32_t debug_call(ID3D11Device *device, ID3D11DeviceContext *ctx, uint32_t op, uint64_t arg, void *io,
                   uint32_t bytes) {
    switch (op) {
    case 1: {  // describe: validate, GetDesc, release; holds nothing.
        if (!arg) return dfail("debug: describe texture");
        if (!writable(io, sizeof(D3DebugDesc)) || bytes < sizeof(D3DebugDesc)) return dfail("debug: desc out");
        ID3D11Texture2D *tex = nullptr;
        int32_t rc = validate_scene_texture(device, reinterpret_cast<void *>(arg), tex);
        if (rc) return fail(rc, "debug: texture rejected");
        D3DebugDesc out{};
        out.size = sizeof(out);
        D3D11_TEXTURE2D_DESC t{};
        tex->GetDesc(&t);
        fill_desc(out, t);
        tex->Release();
        std::memcpy(io, &out, sizeof(out));
        return D3_OK;
    }
    case 2: {  // hold (arg 0: release everything held).
        if (!writable(io, sizeof(D3DebugDesc)) || bytes < sizeof(D3DebugDesc)) return dfail("debug: desc out");
        release_hold();
        D3DebugDesc out{};
        out.size = sizeof(out);
        if (arg) {
            ID3D11Texture2D *tex = nullptr;
            int32_t rc = validate_scene_texture(device, reinterpret_cast<void *>(arg), tex);
            if (rc) return fail(rc, "debug: texture rejected");
            d.texture = tex;  // validate_scene_texture handed us its own reference
            tex->GetDesc(&d.desc);
            fill_desc(out, d.desc);
            d.variant = debug_sample_variant(d.desc.SampleDesc.Count);
            if (d.variant < 0) {
                // M1: the views and the sample shaders are compiled for 1/2/4/8 samples only. No SRV
                // is created (a view would promise a preview that cannot exist, and op 4's staging
                // copy from a higher-count texture is invalid D3D11), so the hold reports no usable
                // view and the AS-side show fails not-viewable with the count in the desc.
                out.srvResult = DXGI_ERROR_UNSUPPORTED;
            } else if (out.srvFormat != DXGI_FORMAT_UNKNOWN) {
                D3D11_SHADER_RESOURCE_VIEW_DESC v{};
                v.Format = DXGI_FORMAT(out.srvFormat);
                if (d.desc.SampleDesc.Count > 1) {
                    v.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DMS;
                } else {
                    v.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
                    v.Texture2D.MostDetailedMip = 0;
                    v.Texture2D.MipLevels = 1;
                }
                const HRESULT hr = device->CreateShaderResourceView(tex, &v, &d.srv);
                out.srvResult = static_cast<uint32_t>(hr);
                if (!d.srv && !out.srvResult) out.srvResult = static_cast<uint32_t>(E_POINTER);
            }
            rc = create_per_hold(device);
            if (rc) {
                release_hold();
                return rc;
            }
        }
        std::memcpy(io, &out, sizeof(out));
        return D3_OK;
    }
    case 3: {  // preview.
        if (!readable(io, sizeof(D3DebugPreview)) || bytes < sizeof(D3DebugPreview))
            return dfail("debug: preview in");
        D3DebugPreview p{};
        std::memcpy(&p, io, sizeof(p));
        if (p.mode > 3) return dfail("debug: preview mode");
        if (p.mode && !d.texture) return fail(D3_ERR_STATE, "debug: nothing held");
        d.preview = p;
        return D3_OK;
    }
    case 4: {  // sample request: the next draw copies, a later one maps (never a blocking map).
        if (!d.texture) return fail(D3_ERR_STATE, "debug: nothing held");
        if (d.variant < 0)
            return fail(D3_ERR_ARGS, "debug: unsupported sample count");  // M1: staging copy would be invalid
        if (bytes < 8 || !readable(io, 8)) return dfail("debug: request in");
        uint32_t head[2];
        std::memcpy(head, io, 8);
        const uint32_t count = head[0];
        if (!count || count > 8 || bytes < 8 + count * 8 || !readable(io, 8 + count * 8))
            return dfail("debug: request points");
        if (d.desc.SampleDesc.Count == 1 ? head[1] != 0 : head[1] >= d.desc.SampleDesc.Count)
            return dfail("debug: sampleIndex");
        std::memcpy(d.point, static_cast<const unsigned char *>(io) + 8, count * 8);
        for (uint32_t i = 0; i < count; ++i)
            if (d.point[2 * i] >= d.desc.Width || d.point[2 * i + 1] >= d.desc.Height)
                return dfail("debug: point outside the texture");
        d.pointCount = count;
        d.sampleIndex = head[1];
        d.samples.ready = 0;
        d.readbackState = 1;
        if (d.points) {  // the MS sample draw's constants; the 1x path reads by copy and never binds them
            float data[20]{};
            for (uint32_t i = 0; i < count && i < 8; ++i) std::memcpy(&data[2 * i], &d.point[2 * i], 8);
            data[16] = float(d.sampleIndex);
            ctx->UpdateSubresource(d.points, 0, nullptr, data, 0, 0);
        }
        return D3_OK;
    }
    case 5: {  // samples out (size-prefixed).
        if (!writable(io, sizeof(D3DebugSamples)) || bytes < sizeof(D3DebugSamples))
            return dfail("debug: samples out");
        D3DebugSamples out = d.samples;
        out.size = sizeof(out);
        std::memcpy(io, &out, sizeof(out));
        return D3_OK;
    }
    default:
        return dfail("debug: op");
    }
}

// ---- The pass hooks ------------------------------------------------------------------------------

bool debug_fullscreen_on() { return d.preview.mode == 1 && d.texture && d.srv && d.variant >= 0; }
bool debug_inset_on() { return (d.preview.mode == 2 || d.preview.mode == 3) && d.texture && d.srv && d.variant >= 0; }
bool debug_inset_depth() { return d.preview.mode == 2; }
bool debug_occlude_on() { return debug_fullscreen_on() && d.preview.occlude != 0; }
int debug_variant() { return d.texture ? d.variant : 0; }

void debug_begin(ID3D11DeviceContext *ctx) {
    drop(d.savedT2);
    ctx->PSGetShaderResources(2, 1, &d.savedT2);
}

void debug_readback(ID3D11Device *device, ID3D11DeviceContext *ctx, const DebugPassObjects &pass) {
    ++d.draws;
    if (!d.texture) return;
    if (d.readbackState == 1) {
        if (d.desc.SampleDesc.Count > 1 && d.variant > 0 && d.msRtv && d.msStaging && pass.samplePs) {
            // The MS sample load (spec 09 § sample): our own 8x1 target, then a staging copy. The
            // game's output bindings are restored before the pass's own draws.
            ID3D11RenderTargetView *prevRtv[D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT] = {};
            ID3D11DepthStencilView *prevDsv = nullptr;
            ctx->OMGetRenderTargets(1, prevRtv, &prevDsv);
            D3D11_VIEWPORT vp{0.f, 0.f, 8.f, 1.f, 0.f, 1.f};
            ctx->RSSetViewports(1, &vp);
            ctx->RSSetState(pass.noCull);
            ctx->OMSetRenderTargets(1, &d.msRtv, nullptr);
            ctx->OMSetBlendState(pass.opaque, nullptr, 0xffffffffu);
            ctx->OMSetDepthStencilState(pass.off, 0);
            ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
            ctx->IASetInputLayout(nullptr);
            ctx->VSSetShader(pass.quadVs, nullptr, 0);
            ctx->PSSetShader(pass.samplePs, nullptr, 0);
            ctx->PSSetConstantBuffers(1, 1, &d.points);
            ctx->PSSetShaderResources(0, 1, &d.srv);
            ctx->Draw(3, 0);
            ID3D11ShaderResourceView *none = nullptr;
            ctx->PSSetShaderResources(0, 1, &none);
            ctx->CopyResource(d.msStaging, d.msTarget);
            ctx->OMSetRenderTargets(1, prevRtv, prevDsv);
            for (auto &v : prevRtv)
                if (v) v->Release();
            if (prevDsv) prevDsv->Release();
        } else if (d.staging) {
            // 1x: one 1x1 CopySubresourceRegion per point into our staging texture of the same format.
            for (uint32_t i = 0; i < d.pointCount && i < 8; ++i) {
                const D3D11_BOX box{d.point[2 * i], d.point[2 * i + 1], 0, d.point[2 * i] + 1,
                                    d.point[2 * i + 1] + 1, 1};
                ctx->CopySubresourceRegion(d.staging, 0, i, 0, 0, d.texture, 0, &box);
            }
        } else {
            return;
        }
        d.readbackState = 2;
        d.copyFrame = d.draws;
        return;
    }
    if (d.readbackState != 2) return;
    ID3D11Texture2D *staging = d.desc.SampleDesc.Count > 1 ? d.msStaging : d.staging;
    if (!staging) return;
    D3D11_MAPPED_SUBRESOURCE map{};
    const HRESULT hr = ctx->Map(staging, 0, D3D11_MAP_READ, D3D11_MAP_FLAG_DO_NOT_WAIT, &map);
    if (hr == DXGI_ERROR_WAS_STILL_DRAWING) return;  // nothing stalls; try again at a later draw
    d.readbackState = 0;
    if (FAILED(hr) || !map.pData) return;
    d.samples = D3DebugSamples{};
    d.samples.size = sizeof(d.samples);
    d.samples.count = 0;
    d.samples.frame = d.copyFrame;
    const bool ms = d.desc.SampleDesc.Count > 1;
    for (uint32_t i = 0; i < d.pointCount && i < 8; ++i) {
        const uint32_t x = d.point[2 * i], y = d.point[2 * i + 1];
        auto &s = d.samples.at[d.samples.count++];
        s.x = x, s.y = y, s.rawLo = 0, s.rawHi = 0;
        if (ms) {
            const float *texel = static_cast<const float *>(map.pData) + size_t(i) * 4;
            s.value = texel[0];
            uint32_t bits = 0;
            std::memcpy(&bits, &texel[1], 4);
            s.rawLo = bits;  // asuint of channel 0 (spec 09 § sample); no stencil through this path
        } else {
            // The 1x copy placed point i at staging (i, 0); read it there (spec 09 § sample).
            const uint32_t texel = texel_bytes(d.desc.Format);
            const auto *at = static_cast<const unsigned char *>(map.pData) + size_t(i) * texel;
            std::memcpy(&s.rawLo, at, texel < 4 ? texel : 4);
            if (texel == 8) std::memcpy(&s.rawHi, at + 4, 4);
            s.value = decode(d.desc.Format, s.rawLo);
        }
    }
    ctx->Unmap(staging, 0);
    d.samples.ready = 1;
    (void)device;
}

void debug_bind(ID3D11DeviceContext *ctx, uint32_t backW, uint32_t backH, float nearZ, float farZ,
                float slackM, float slackPerM) {
    d.lastBackW = backW, d.lastBackH = backH;
    if (!d.texture || !d.srv || !d.constants || d.variant < 0) return;
    float n = d.preview.planes[0] > 0.f ? d.preview.planes[0] : nearZ;
    float f = d.preview.planes[1] > n ? d.preview.planes[1] : farZ;
    if (!(n > 0.f && f > n)) n = nearZ, f = farZ;
    DebugConstants c{};
    c.mode[0] = float(d.preview.mode), c.mode[1] = float(d.preview.occlude ? 1 : 0);
    c.mode[2] = d.preview.contourM > 0.f ? d.preview.contourM : 0.f;
    // R100: <= 0 means the default (min(far, 500) m); the AS side always sends a real value, this is
    // defence in depth so a bare caller never gets the old 2 m floor (everything beyond it black).
    c.mode[3] = d.preview.maxRangeM > 0.f ? std::max(d.preview.maxRangeM, 2.f) : 500.f;
    c.lin[0] = n * f, c.lin[1] = f - n, c.lin[2] = n, c.lin[3] = slackM;
    c.size[0] = float(d.desc.Width), c.size[1] = float(d.desc.Height);
    c.size[2] = float(backW), c.size[3] = float(backH);
    c.range[0] = d.preview.range[0], c.range[1] = d.preview.range[1];
    c.range[2] = slackPerM, c.range[3] = float(debug_channels(d.desc.Format));
    // The inset rect in pixels (used by the inset shaders only).
    c.rect[0] = std::floor(d.preview.rect[0] * float(backW));
    c.rect[1] = std::floor(d.preview.rect[1] * float(backH));
    c.rect[2] = std::max(1.f, std::ceil((d.preview.rect[2] - d.preview.rect[0]) * float(backW)));
    c.rect[3] = std::max(1.f, std::ceil((d.preview.rect[3] - d.preview.rect[1]) * float(backH)));
    ctx->UpdateSubresource(d.constants, 0, nullptr, &c, 0, 0);
    ctx->PSSetConstantBuffers(1, 1, &d.constants);
    ctx->PSSetShaderResources(2, 1, &d.srv);
}

void debug_after_composite(ID3D11DeviceContext *ctx, ID3D11VertexShader *vs, ID3D11PixelShader *inset,
                           ID3D11RasterizerState *scissor) {
    if (!debug_inset_on() || !inset || !scissor) return;
    const D3D11_VIEWPORT vp{std::floor(d.preview.rect[0] * float(d.lastBackW)),
                            std::floor(d.preview.rect[1] * float(d.lastBackH)),
                            std::max(1.f, std::ceil((d.preview.rect[2] - d.preview.rect[0]) * float(d.lastBackW))),
                            std::max(1.f, std::ceil((d.preview.rect[3] - d.preview.rect[1]) * float(d.lastBackH))),
                            0.f, 1.f};
    if (vp.Width <= 0.f || vp.Height <= 0.f || vp.TopLeftX + vp.Width > float(d.lastBackW) + 0.5f ||
        vp.TopLeftY + vp.Height > float(d.lastBackH) + 0.5f)
        return;
    const LONG x0 = LONG(vp.TopLeftX), y0 = LONG(vp.TopLeftY);
    const D3D11_RECT rect{x0, y0, x0 + LONG(vp.Width), y0 + LONG(vp.Height)};
    ctx->RSSetScissorRects(1, &rect);
    ctx->RSSetViewports(1, &vp);
    ctx->RSSetState(scissor);
    ctx->VSSetShader(vs, nullptr, 0);
    ctx->PSSetShader(inset, nullptr, 0);
    ctx->Draw(3, 0);  // the composite's blend with alpha 1 is opaque; topology and targets are set
}

void debug_unbind(ID3D11DeviceContext *ctx) {
    ID3D11ShaderResourceView *none = nullptr;
    ctx->PSSetShaderResources(2, 1, &none);
}

void debug_end(ID3D11DeviceContext *ctx) {
    ctx->PSSetShaderResources(2, 1, &d.savedT2);
    drop(d.savedT2);
}

void debug_release() {
    release_hold();
    drop(d.savedT2);
    d.preview = D3DebugPreview{};
    d.draws = 0;
}
}  // namespace draw3d
