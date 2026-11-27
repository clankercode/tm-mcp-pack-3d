#include "internal.h"
#include "pipelines.h"
#include "test_seams.h"
#ifdef DRAW3D_DEBUG_TEXTURES
#include "debug_textures.h"
#endif
#include <cstdio>
#include <cstring>

namespace draw3d {
// kSolidHlsl, kTranslucentHlsl, kStrokeHlsl, kCompositeHlsl (and kCommonHlsl in a DEV build): each
// pipeline's shaders/*.hlsl after shaders/common.hlsl, embedded by CMakeLists.txt. At draw3d scope so
// the DEV debug sources (debug_textures.cpp) can compose from them too.
#include "shaders.inc"
namespace {

template <typename T> void drop(T *&p) {
    if (p) p->Release();
    p = nullptr;
}

struct Compiled {
    Com<ID3DBlob> vs, ps;
};
// One entry point of one source; the shared failure path of the pair below.
int32_t compile_entry(decltype(&D3DCompile) fn, const char *source, const char *name, const char *entry,
                      const char *profile, Com<ID3DBlob> &out) {
    Com<ID3DBlob> errors;
    HRESULT hr = fn(source, std::strlen(source), name, nullptr, nullptr, entry, profile,
                    D3DCOMPILE_ENABLE_STRICTNESS | D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, out.put(), errors.put());
#ifdef DRAW3D_TEST_SEAMS
    if (++test_seams.compiles == test_seams.failCompileAt) hr = E_FAIL, out.reset(), errors.reset();
#endif
    if (FAILED(hr) || !out) {
        char detail[160];
        const char *message = errors ? static_cast<const char *>(errors->GetBufferPointer()) : "no diagnostic";
        std::snprintf(detail, sizeof(detail), "compile %s %s (0x%08lx): %.96s", name, entry,
                      static_cast<unsigned long>(hr), message);
        return fail(D3_ERR_RESOURCE, detail);
    }
    return D3_OK;
}
// One pixel shader from `source` (ps_main, or ps_world for the translucent twin).
int32_t compile_pixel(decltype(&D3DCompile) fn, const char *source, const char *name, ID3D11Device *device,
                      ID3D11PixelShader **out, const char *entry = "ps_main") {
    Com<ID3DBlob> blob;
    int32_t rc = compile_entry(fn, source, name, entry, "ps_5_0", blob);
    if (rc != D3_OK) return rc;
    const HRESULT hr = device->CreatePixelShader(blob->GetBufferPointer(), blob->GetBufferSize(), nullptr, out);
    return SUCCEEDED(hr) && *out ? D3_OK : resource_failure("CreatePixelShader", hr);
}

// ---- The world layer's pixel-shader suffixes (spec 02 § The depth test) -------------------------
// Each mark pipeline's ps_main calls d3_world_test(i) before colour output (the
// prototype lives in the shader); translucent instead gets a second entry point
// (ps_world) appended, chosen per range. The scene depth rides register t0; a
// 1x texel is Loaded, a multisampled one read at every sample, hidden only when
// all of them are nearer (the smallest d is the farthest). The bodies below
// touch only common.hlsl names, so one pair serves every program; the
// d3_world_test definitions are per program because each source declares only
// its own output struct.
const char kWorldBody1x[] = R"hlsl(
Texture2D<float> sceneDepth : register(t0);
float2 d3_scene_texel(float2 pos) {
    float2 t = floor((pos - viewport.xy) * worldMap.xy / viewport.zw);
    return clamp(t, float2(0.0, 0.0), max(worldMap.xy - 1.0, float2(0.0, 0.0)));
}
float d3_scene_d(float2 pos) {
    return sceneDepth.Load(int3(int2(d3_scene_texel(pos)), 0));
}
bool d3_world_hidden(float2 pos, float viewZ) {
    if (worldMap.z < 0.5) return true;  // no valid view: world records are skipped, never x-ray
    const float d = d3_scene_d(pos);
    if (d <= 0.0) return false;         // cleared: the sky never occludes
    const float zScene = worldLin.x / (d * worldLin.y + worldLin.z);
    const float slack = worldLin.w + worldMap.w * viewZ;
    return zScene < viewZ - slack;      // the game's surface is nearer
}
)hlsl";
// One multisampled body per supported sample count (2, 4, 8): D3D11 binds an MS
// SRV only when the shader's Texture2DMS count matches the resource exactly, so
// the count is baked in and the smallest-d loop unrolls to it. One buffer is
// enough because every compile consumes it before the next compose.
char *ms_body(unsigned n) {
    static char body[2048];
    std::snprintf(body, sizeof(body),
        "\nTexture2DMS<float, %u> sceneDepth : register(t0);\n"
        "float2 d3_scene_texel(float2 pos) {\n"
        "    float2 t = floor((pos - viewport.xy) * worldMap.xy / viewport.zw);\n"
        "    return clamp(t, float2(0.0, 0.0), max(worldMap.xy - 1.0, float2(0.0, 0.0)));\n"
        "}\n"
        "float d3_scene_d(float2 pos) {\n"
        "    const int2 t = int2(d3_scene_texel(pos));\n"
        "    float d = sceneDepth.Load(t, 0);\n"
        "    [unroll] for (int s = 1; s < %u; ++s) d = min(d, sceneDepth.Load(t, s));\n"
        "    return d;\n"
        "}\n"
        "bool d3_world_hidden(float2 pos, float viewZ) {\n"
        "    if (worldMap.z < 0.5) return true;  // no valid view: world records are skipped, never x-ray\n"
        "    const float d = d3_scene_d(pos);\n"
        "    if (d <= 0.0) return false;         // one sky sample is enough: the smallest d is the farthest\n"
        "    const float zScene = worldLin.x / (d * worldLin.y + worldLin.z);\n"
        "    const float slack = worldLin.w + worldMap.w * viewZ;\n"
        "    return zScene < viewZ - slack;      // every sample nearer: hidden\n"
        "}\n",
        n, n);
    return body;
}
// The record's own layer bit gates the test in the base shaders.
const char kSolidDef[] = "\nvoid d3_world_test(SolidOut i) { if (i.world != 0u && d3_world_hidden(i.pos.xy, i.viewZ)) discard; }\n";
// A stroke fragment is tested at its own pixel and view depth (1/w interpolated noperspective: exact).
const char kStrokeDef[] =
    "\nvoid d3_world_test(SegOut i) { if (i.world != 0u && d3_world_hidden(i.pos.xy, 1.0 / i.invW)) discard; }\n";
// A translucent range already chose its layer, so the world twin tests
// unconditionally; a second entry point keeps the probe's ps_main wrapper
// working underneath it.
const char kWorldTransTail[] = R"hlsl(
void d3_world_test(TransOut i) { if (d3_world_hidden(i.pos.xy, i.viewZ)) discard; }
float4 ps_world(TransOut i) : SV_TARGET { d3_world_test(i); return ps_main(i); }
)hlsl";
// Compose a source from up to four parts; one reusable buffer is enough because
// every compile consumes it before the next compose.
char *compose(const char *a, const char *b = "", const char *c = "", const char *d = "") {
    static char source[131072];
    const int n = std::snprintf(source, sizeof(source), "%s%s%s%s", a, b, c, d);
    return n > 0 && size_t(n) < sizeof(source) ? source : nullptr;
}
D3D11_DEPTH_STENCIL_DESC depth_desc(bool test, D3D11_COMPARISON_FUNC func, bool write, bool singleCoverage) {
    D3D11_DEPTH_STENCIL_DESC d{};
    d.DepthEnable = test;
    d.DepthWriteMask = write ? D3D11_DEPTH_WRITE_MASK_ALL : D3D11_DEPTH_WRITE_MASK_ZERO;
    d.DepthFunc = func;
    // Spec 02 § Single coverage: stencil != ref → replace with ref, only for
    // samples that pass the depth test (and are not discarded).
    d.StencilEnable = singleCoverage;
    d.StencilReadMask = d.StencilWriteMask = 0xff;
    d.FrontFace.StencilFailOp = D3D11_STENCIL_OP_KEEP;
    d.FrontFace.StencilDepthFailOp = D3D11_STENCIL_OP_KEEP;
    d.FrontFace.StencilPassOp = D3D11_STENCIL_OP_REPLACE;
    d.FrontFace.StencilFunc = D3D11_COMPARISON_NOT_EQUAL;
    d.BackFace = d.FrontFace;
    return d;
}
// Spec 02 "Path layer depth": a halo's core replayed into the stencil only. Where the replay reproduces the
// core's own written depth (LESS_EQUAL; same records, shaders and rasterizer, so the same D24 codes), the
// stencil takes the halo's ref whatever it held; no depth write.
D3D11_DEPTH_STENCIL_DESC core_mask_desc() {
    D3D11_DEPTH_STENCIL_DESC d = depth_desc(true, D3D11_COMPARISON_LESS_EQUAL, false, true);
    d.FrontFace.StencilFunc = D3D11_COMPARISON_ALWAYS;
    d.BackFace = d.FrontFace;
    return d;
}
D3D11_BLEND_DESC blend_desc(bool premultiplied, UINT8 mask) {
    D3D11_BLEND_DESC d{};
    auto &t = d.RenderTarget[0];
    t.BlendEnable = premultiplied;
    t.SrcBlend = t.SrcBlendAlpha = D3D11_BLEND_ONE;
    t.DestBlend = t.DestBlendAlpha = premultiplied ? D3D11_BLEND_INV_SRC_ALPHA : D3D11_BLEND_ZERO;
    t.BlendOp = t.BlendOpAlpha = D3D11_BLEND_OP_ADD;
    t.RenderTargetWriteMask = mask;
    return d;
}
int32_t rasterizer(ID3D11Device *device, D3D11_CULL_MODE cull, bool ccw, ID3D11RasterizerState *&out) {
    D3D11_RASTERIZER_DESC d{};
    d.FillMode = D3D11_FILL_SOLID;
    d.CullMode = cull;
    d.FrontCounterClockwise = ccw;
    d.DepthClipEnable = TRUE;  // clips w < near through z < 0
    d.MultisampleEnable = TRUE;
    const HRESULT hr = device->CreateRasterizerState(&d, &out);
    return SUCCEEDED(hr) && out ? D3_OK : resource_failure("CreateRasterizerState", hr);
}

int32_t create_all(ID3D11Device *device, decltype(&D3DCompile) fn, Pipelines &p) {
    struct Program {
        const char *source, *name;
        ID3D11VertexShader **vs;
        ID3D11PixelShader **ps;
        // The world-layer twins, compiled right after the layout in this order
        // (kBindCreations asserts the creation sequence): the 1x world shader
        // and then the per-count MS variants. solid and stroke carry the test
        // inside ps_main, gated by the record's layer bit, so their first
        // shader already reads a 1x scene depth; translucent keeps a plain
        // first shader and gets all world variants separately (spec 02 §
        // World layer).
        ID3D11PixelShader **world1x;
        ID3D11PixelShader **ms;  // the 3-entry MS array, or null
        const char *worldDef;    // the d3_world_test definition for a base shader that carries the test
        ID3D11InputLayout **layout;
        const D3D11_INPUT_ELEMENT_DESC *elements;
        UINT count;
    };
    static const D3D11_INPUT_ELEMENT_DESC solid[] = {
        {"POSITION", 0, DXGI_FORMAT_R32G32B32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0},
        {"NORMAL", 0, DXGI_FORMAT_R8G8B8A8_SNORM, 0, 12, D3D11_INPUT_PER_VERTEX_DATA, 0},
        // UNORM, not UNORM_SRGB: the packet's colours are already linear.
        {"COLOR", 0, DXGI_FORMAT_R8G8B8A8_UNORM, 0, 16, D3D11_INPUT_PER_VERTEX_DATA, 0}};
    static const D3D11_INPUT_ELEMENT_DESC translucent[] = {
        {"POSITION", 0, DXGI_FORMAT_R32G32B32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0},
        {"COLOR", 0, DXGI_FORMAT_R8G8B8A8_UNORM, 0, 12, D3D11_INPUT_PER_VERTEX_DATA, 0}};
    // One StrokeSeg per instance; the quad comes from SV_VertexID.
    static const D3D11_INPUT_ELEMENT_DESC stroke[] = {
        {"SEGA", 0, DXGI_FORMAT_R32G32B32A32_FLOAT, 0, 0, D3D11_INPUT_PER_INSTANCE_DATA, 1},
        {"SEGB", 0, DXGI_FORMAT_R32G32B32A32_FLOAT, 0, 16, D3D11_INPUT_PER_INSTANCE_DATA, 1},
        {"HALFWIDTH", 0, DXGI_FORMAT_R32_FLOAT, 0, 32, D3D11_INPUT_PER_INSTANCE_DATA, 1},
        {"COLOR", 0, DXGI_FORMAT_R8G8B8A8_UNORM, 0, 36, D3D11_INPUT_PER_INSTANCE_DATA, 1},
        {"DASH", 0, DXGI_FORMAT_R16_UINT, 0, 40, D3D11_INPUT_PER_INSTANCE_DATA, 1},
        {"LAYERFLAGS", 0, DXGI_FORMAT_R8G8_UINT, 0, 42, D3D11_INPUT_PER_INSTANCE_DATA, 1},
        {"CAPS", 0, DXGI_FORMAT_R16_UINT, 0, 44, D3D11_INPUT_PER_INSTANCE_DATA, 1}};
    const Program programs[] = {
        {kSolidHlsl, "draw3d_solid.hlsl", &p.solidVs, &p.solidPs, &p.solidMs[0], p.solidMs, kSolidDef, &p.solidLayout,
         solid, 3},
        {kTranslucentHlsl, "draw3d_translucent.hlsl", &p.translucentVs, &p.translucentPs, &p.translucentPsWorld,
         p.translucentWorldMs, nullptr, &p.translucentLayout, translucent, 2},
        {kStrokeHlsl, "draw3d_stroke.hlsl", &p.strokeVs, &p.strokePs, &p.strokeMs[0], p.strokeMs, kStrokeDef,
         &p.strokeLayout, stroke, 7},
        {kCompositeHlsl, "draw3d_composite.hlsl", &p.compositeVs, &p.compositePs, nullptr, nullptr, nullptr, nullptr,
         nullptr, 0}};
    for (const Program &g : programs) {
        Compiled blobs;
        int32_t rc = compile_entry(fn, g.source, g.name, "vs_main", "vs_5_0", blobs.vs);
        if (rc) return rc;
        HRESULT hr = device->CreateVertexShader(blobs.vs->GetBufferPointer(), blobs.vs->GetBufferSize(), nullptr, g.vs);
        if (FAILED(hr) || !*g.vs) return resource_failure("CreateVertexShader", hr);
#ifdef DRAW3D_TEST_SEAMS
        if (test_seams.failPipelines) return resource_failure("CreatePixelShader", E_FAIL);
#endif
        const bool testInBase = g.worldDef != nullptr;  // solid and stroke
        rc = compile_pixel(fn, testInBase ? compose(g.source, kWorldBody1x, g.worldDef) : g.source, g.name,
                           device, g.ps);
        if (rc) return rc;
        if (g.layout) {
            hr = device->CreateInputLayout(g.elements, g.count, blobs.vs->GetBufferPointer(),
                                           blobs.vs->GetBufferSize(), g.layout);
            if (FAILED(hr) || !*g.layout) return resource_failure("CreateInputLayout", hr);
        }
        if (testInBase) {
            for (unsigned i = 0; i < 3; ++i) {
                rc = compile_pixel(fn, compose(g.source, ms_body(kMsCounts[i]), g.worldDef), g.name, device,
                                   g.ms + i);
                if (rc) return rc;
            }
        } else if (g.world1x && g.ms) {
            rc = compile_pixel(fn, compose(g.source, kWorldBody1x, kWorldTransTail), g.name, device, g.world1x,
                               "ps_world");
            if (rc) return rc;
            for (unsigned i = 0; i < 3; ++i) {
                rc = compile_pixel(fn, compose(g.source, ms_body(kMsCounts[i]), kWorldTransTail), g.name, device,
                                   g.ms + i, "ps_world");
                if (rc) return rc;
            }
        }
    }
    for (int ccw = 0; ccw < 2; ++ccw) {
        int32_t rc = rasterizer(device, D3D11_CULL_BACK, ccw, p.cullBack[ccw]);
        if (!rc) rc = rasterizer(device, D3D11_CULL_FRONT, ccw, p.cullFront[ccw]);
        if (rc) return rc;
    }
    if (int32_t rc = rasterizer(device, D3D11_CULL_NONE, false, p.noCull)) return rc;

    const struct { D3D11_DEPTH_STENCIL_DESC desc; ID3D11DepthStencilState **out; } depths[] = {
        {depth_desc(true, D3D11_COMPARISON_LESS, true, false), &p.solid},
        // Opaque stroke cores: no single coverage. An opaque write cannot double, and a stencil let the
        // first of overlapping core primitives (a far span's join disc or arrow) block a nearer one, so the
        // core's depth there was too deep and its halo showed over it (spec 02 § Single coverage).
        {depth_desc(true, D3D11_COMPARISON_LESS, true, false), &p.core},
        {depth_desc(true, D3D11_COMPARISON_LESS, false, false), &p.blended},
        {depth_desc(true, D3D11_COMPARISON_LESS, false, true), &p.single},
        {depth_desc(true, D3D11_COMPARISON_LESS_EQUAL, false, true), &p.overlay},
        {depth_desc(false, D3D11_COMPARISON_ALWAYS, false, false), &p.off},
        {core_mask_desc(), &p.coreMask}};
    for (const auto &d : depths) {
        const HRESULT hr = device->CreateDepthStencilState(&d.desc, d.out);
        if (FAILED(hr) || !*d.out) return resource_failure("CreateDepthStencilState", hr);
    }
    constexpr UINT8 rgb = D3D11_COLOR_WRITE_ENABLE_RED | D3D11_COLOR_WRITE_ENABLE_GREEN | D3D11_COLOR_WRITE_ENABLE_BLUE;
    const struct { D3D11_BLEND_DESC desc; ID3D11BlendState **out; } blends[] = {
        {blend_desc(false, D3D11_COLOR_WRITE_ENABLE_ALL), &p.opaque},
        {blend_desc(true, D3D11_COLOR_WRITE_ENABLE_ALL), &p.premultiplied},
        // The backbuffer's alpha is never written.
        {blend_desc(true, rgb), &p.composite},
        {blend_desc(false, 0), &p.noColour}};
    for (const auto &b : blends) {
        const HRESULT hr = device->CreateBlendState(&b.desc, b.out);
        if (FAILED(hr) || !*b.out) return resource_failure("CreateBlendState", hr);
    }
    D3D11_BUFFER_DESC cb{};
    cb.ByteWidth = sizeof(FrameConstants);
    cb.Usage = D3D11_USAGE_DYNAMIC;
    cb.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    cb.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    HRESULT hr = device->CreateBuffer(&cb, nullptr, &p.frame);
    if (FAILED(hr) || !p.frame) return resource_failure("CreateBuffer frame constants", hr);
#ifdef DRAW3D_DEBUG_TEXTURES
    // The debug pipelines (spec 09 § Its own slots), compiled with the others: the composite's fullscreen
    // depth variant, the two insets, the occlude wrappers of the three mark pipelines, and the per-count
    // sample-load shaders — one entry per sample count {1,2,4,8} (sampleLoad's 1x entry is unused).
    int32_t rc = D3_OK;
    for (unsigned i = 0; i < 4; ++i) {
        const unsigned count = kDebugSampleCounts[i];
        // Each source composes as the argument of its own compile call: the composers share one static
        // buffer per variant, so composing several up front would leave every entry pointing at the
        // last one's text (D3DCompile consumes the source fully inside its call).
        rc = compile_pixel(fn, debug_composite_source(count), "draw3d_debug.hlsl", device, &p.compositeDbg[i]);
        if (!rc) rc = compile_pixel(fn, debug_inset_source(true, count), "draw3d_debug.hlsl", device, &p.insetDepth[i]);
        if (!rc) rc = compile_pixel(fn, debug_inset_source(false, count), "draw3d_debug.hlsl", device, &p.insetColour[i]);
        if (!rc) rc = compile_pixel(fn, debug_occlude_source(0, count), "draw3d_debug.hlsl", device, &p.occSolid[i]);
        if (!rc) rc = compile_pixel(fn, debug_occlude_source(1, count), "draw3d_debug.hlsl", device, &p.occTrans[i]);
        if (!rc) rc = compile_pixel(fn, debug_occlude_source(2, count), "draw3d_debug.hlsl", device, &p.occStroke[i]);
        if (rc) return rc;
        if (i > 0) {
            rc = compile_pixel(fn, debug_sample_source(count), "draw3d_debug.hlsl", device, &p.sampleLoad[i]);
            if (rc) return rc;
        }
    }
    {
        D3D11_RASTERIZER_DESC d{};
        d.FillMode = D3D11_FILL_SOLID;
        d.CullMode = D3D11_CULL_NONE;
        d.DepthClipEnable = TRUE;
        d.ScissorEnable = TRUE;  // the insets write only their rect (spec 09 § show)
        hr = device->CreateRasterizerState(&d, &p.debugScissor);
        if (FAILED(hr) || !p.debugScissor) return resource_failure("CreateRasterizerState", hr);
    }
#endif
    return D3_OK;
}
}  // namespace

int32_t pipelines_create(ID3D11Device *device, Pipelines &out) {
    pipelines_release(out);
    HMODULE compiler = nullptr;
    const auto fn = load_compiler(compiler);
    if (!fn) return fail(D3_ERR_RESOURCE, "d3dcompiler_47.dll / d3dcompiler_43.dll not found");
    const int32_t rc = create_all(device, fn, out);  // every blob is released inside
    FreeLibrary(compiler);
    if (rc) pipelines_release(out);
    return rc;
}

void pipelines_release(Pipelines &p) {
    drop(p.solidVs), drop(p.translucentVs), drop(p.strokeVs), drop(p.compositeVs);
    drop(p.solidPs);
    for (ID3D11PixelShader *&ps : p.solidMs) drop(ps);
    drop(p.translucentPs), drop(p.translucentPsWorld);
    for (ID3D11PixelShader *&ps : p.translucentWorldMs) drop(ps);
    drop(p.strokePs);
    for (ID3D11PixelShader *&ps : p.strokeMs) drop(ps);
    drop(p.compositePs);
    drop(p.solidLayout), drop(p.translucentLayout), drop(p.strokeLayout);
    for (int i = 0; i < 2; ++i) drop(p.cullBack[i]), drop(p.cullFront[i]);
    drop(p.noCull);
    drop(p.solid), drop(p.core), drop(p.blended), drop(p.single), drop(p.overlay), drop(p.off), drop(p.coreMask);
    drop(p.opaque), drop(p.premultiplied), drop(p.composite), drop(p.noColour);
    drop(p.frame);
#ifdef DRAW3D_DEBUG_TEXTURES
    for (int i = 0; i < 4; ++i) {
        drop(p.compositeDbg[i]), drop(p.insetDepth[i]), drop(p.insetColour[i]);
        drop(p.occSolid[i]), drop(p.occTrans[i]), drop(p.occStroke[i]), drop(p.sampleLoad[i]);
    }
    drop(p.debugScissor);
#endif
}
}  // namespace draw3d
