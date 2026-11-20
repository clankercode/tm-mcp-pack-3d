#include "internal.h"
#include "pipelines.h"
#include "test_seams.h"
#include "dev_probe.h"
#include <cstdio>
#include <cstring>

namespace draw3d {
namespace {
// kSolidHlsl, kTranslucentHlsl, kStrokeHlsl, kCompositeHlsl: each pipeline's
// shaders/*.hlsl after shaders/common.hlsl, embedded by CMakeLists.txt.
#include "shaders.inc"

template <typename T> void drop(T *&p) {
    if (p) p->Release();
    p = nullptr;
}

struct Compiled {
    Com<ID3DBlob> vs, ps;
};
int32_t compile(decltype(&D3DCompile) fn, const char *source, const char *name, Compiled &out) {
    const char *const entries[2] = {"vs_main", "ps_main"};
    const char *const profiles[2] = {"vs_5_0", "ps_5_0"};
    Com<ID3DBlob> *const blobs[2] = {&out.vs, &out.ps};
    for (int i = 0; i < 2; ++i) {
        Com<ID3DBlob> errors;
        HRESULT hr = fn(source, std::strlen(source), name, nullptr, nullptr, entries[i], profiles[i],
                        D3DCOMPILE_ENABLE_STRICTNESS | D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, blobs[i]->put(),
                        errors.put());
#ifdef DRAW3D_TEST_SEAMS
        if (++test_seams.compiles == test_seams.failCompileAt) hr = E_FAIL, blobs[i]->reset(), errors.reset();
#endif
        if (FAILED(hr) || !*blobs[i]) {
            char detail[160];
            const char *message = errors ? static_cast<const char *>(errors->GetBufferPointer()) : "no diagnostic";
            std::snprintf(detail, sizeof(detail), "compile %s %s (0x%08lx): %.96s", name, entries[i],
                          static_cast<unsigned long>(hr), message);
            return fail(D3_ERR_RESOURCE, detail);
        }
    }
    return D3_OK;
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
        {kSolidHlsl, "draw3d_solid.hlsl", &p.solidVs, &p.solidPs, &p.solidLayout, solid, 3},
        {kTranslucentHlsl, "draw3d_translucent.hlsl", &p.translucentVs, &p.translucentPs, &p.translucentLayout,
         translucent, 2},
        {kStrokeHlsl, "draw3d_stroke.hlsl", &p.strokeVs, &p.strokePs, &p.strokeLayout, stroke, 7},
        {kCompositeHlsl, "draw3d_composite.hlsl", &p.compositeVs, &p.compositePs, nullptr, nullptr, 0}};
    for (const Program &g : programs) {
        Compiled blobs;
#ifdef DRAW3D_DEV_PROBE
        int32_t rc = compile(fn, probe_source(int(&g - programs), g.source), g.name, blobs);
#else
        int32_t rc = compile(fn, g.source, g.name, blobs);
#endif
        if (rc) return rc;
        HRESULT hr = device->CreateVertexShader(blobs.vs->GetBufferPointer(), blobs.vs->GetBufferSize(), nullptr, g.vs);
        if (FAILED(hr) || !*g.vs) return resource_failure("CreateVertexShader", hr);
#ifdef DRAW3D_TEST_SEAMS
        if (test_seams.failPipelines) return resource_failure("CreatePixelShader", E_FAIL);
#endif
        hr = device->CreatePixelShader(blobs.ps->GetBufferPointer(), blobs.ps->GetBufferSize(), nullptr, g.ps);
        if (FAILED(hr) || !*g.ps) return resource_failure("CreatePixelShader", hr);
        if (g.layout) {
            hr = device->CreateInputLayout(g.elements, g.count, blobs.vs->GetBufferPointer(),
                                           blobs.vs->GetBufferSize(), g.layout);
            if (FAILED(hr) || !*g.layout) return resource_failure("CreateInputLayout", hr);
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
        {depth_desc(true, D3D11_COMPARISON_LESS, true, true), &p.core},
        {depth_desc(true, D3D11_COMPARISON_LESS, false, false), &p.blended},
        {depth_desc(true, D3D11_COMPARISON_LESS, false, true), &p.single},
        {depth_desc(true, D3D11_COMPARISON_LESS_EQUAL, false, true), &p.overlay},
        {depth_desc(false, D3D11_COMPARISON_ALWAYS, false, false), &p.off}};
    for (const auto &d : depths) {
        const HRESULT hr = device->CreateDepthStencilState(&d.desc, d.out);
        if (FAILED(hr) || !*d.out) return resource_failure("CreateDepthStencilState", hr);
    }
    constexpr UINT8 rgb = D3D11_COLOR_WRITE_ENABLE_RED | D3D11_COLOR_WRITE_ENABLE_GREEN | D3D11_COLOR_WRITE_ENABLE_BLUE;
    const struct { D3D11_BLEND_DESC desc; ID3D11BlendState **out; } blends[] = {
        {blend_desc(false, D3D11_COLOR_WRITE_ENABLE_ALL), &p.opaque},
        {blend_desc(true, D3D11_COLOR_WRITE_ENABLE_ALL), &p.premultiplied},
        // The backbuffer's alpha is never written.
        {blend_desc(true, rgb), &p.composite}};
    for (const auto &b : blends) {
        const HRESULT hr = device->CreateBlendState(&b.desc, b.out);
        if (FAILED(hr) || !*b.out) return resource_failure("CreateBlendState", hr);
    }
    D3D11_BUFFER_DESC cb{};
    cb.ByteWidth = sizeof(FrameConstants);
    cb.Usage = D3D11_USAGE_DYNAMIC;
    cb.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
    cb.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
    const HRESULT hr = device->CreateBuffer(&cb, nullptr, &p.frame);
    return SUCCEEDED(hr) && p.frame ? D3_OK : resource_failure("CreateBuffer frame constants", hr);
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
    drop(p.solidPs), drop(p.translucentPs), drop(p.strokePs), drop(p.compositePs);
    drop(p.solidLayout), drop(p.translucentLayout), drop(p.strokeLayout);
    for (int i = 0; i < 2; ++i) drop(p.cullBack[i]), drop(p.cullFront[i]);
    drop(p.noCull);
    drop(p.solid), drop(p.core), drop(p.blended), drop(p.single), drop(p.overlay), drop(p.off);
    drop(p.opaque), drop(p.premultiplied), drop(p.composite);
    drop(p.frame);
}
}  // namespace draw3d
