// G2 (spec 02 § State restore check, spec 08 G2): distinctive sentinel state
// in every slot, then a byte-for-byte snapshot compare after a successful pass
// and after each forced failure (shader creation, a too-small buffer, device
// loss). The snapshot records object identities (sentinels stay alive) and
// every value; padding is zeroed, so memcmp is the comparison.
#include <d3dcompiler.h>
#include "render_harness.h"
#ifdef DRAW3D_DEBUG_TEXTURES
#include "debug_textures.h"
using draw3d::D3DebugPreview;
using draw3d::D3DebugSamples;
#endif

namespace draw3d {
decltype(&D3DCompile) load_compiler(HMODULE &compiler);
uint32_t present_nesting(IDXGISwapChain *swapchain, uint32_t drawThreadId);
}

namespace rt {
namespace {
constexpr UINT kSlotsCb = D3D11_COMMONSHADER_CONSTANT_BUFFER_API_SLOT_COUNT;
constexpr UINT kSlotsSrv = D3D11_COMMONSHADER_INPUT_RESOURCE_SLOT_COUNT;
constexpr UINT kSlotsSampler = D3D11_COMMONSHADER_SAMPLER_SLOT_COUNT;
constexpr UINT kSlotsVb = D3D11_IA_VERTEX_INPUT_RESOURCE_SLOT_COUNT;
constexpr UINT kSlotsUav = D3D11_PS_CS_UAV_REGISTER_COUNT;
constexpr UINT kViewports = D3D11_VIEWPORT_AND_SCISSORRECT_OBJECT_COUNT_PER_PIPELINE;
enum Stage { kVS, kHS, kDS, kGS, kPS, kCS, kStages };
const char *const kStageNames[kStages] = {"VS", "HS", "DS", "GS", "PS", "CS"};

template <typename T> uintptr_t id(T *p) {
    if (p) p->Release();  // sentinels are owned elsewhere; identity is enough
    return reinterpret_cast<uintptr_t>(p);
}
template <typename T, UINT N> void ids(T *(&items)[N], uintptr_t (&out)[N]) {
    for (UINT i = 0; i < N; ++i) out[i] = id(items[i]);
}

struct Snapshot {
    uintptr_t layout;
    UINT topology;
    uintptr_t vb[kSlotsVb];
    UINT stride[kSlotsVb], offset[kSlotsVb];
    uintptr_t ib;
    UINT ibFormat, ibOffset;
    struct {
        uintptr_t shader;
        UINT classInstances;
        uintptr_t cb[kSlotsCb], srv[kSlotsSrv], sampler[kSlotsSampler];
    } stage[kStages];
    uintptr_t csUav[kSlotsUav];
    uintptr_t so[D3D11_SO_BUFFER_SLOT_COUNT];
    uintptr_t rs;
    UINT viewports, scissors;
    D3D11_VIEWPORT vp[kViewports];
    D3D11_RECT sc[kViewports];
    uintptr_t blend;
    FLOAT blendFactor[4];
    UINT sampleMask;
    uintptr_t dss;
    UINT stencilRef;
    uintptr_t rtv[D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT], dsv, omUav[kSlotsUav];
    uintptr_t predicate;
    BOOL predicateValue;
};

void take(Snapshot &s) {
    std::memset(&s, 0, sizeof(s));
    ID3D11InputLayout *layout = nullptr;
    ctx->IAGetInputLayout(&layout);
    s.layout = id(layout);
    D3D11_PRIMITIVE_TOPOLOGY topo{};
    ctx->IAGetPrimitiveTopology(&topo);
    s.topology = topo;
    ID3D11Buffer *vb[kSlotsVb] = {};
    ctx->IAGetVertexBuffers(0, kSlotsVb, vb, s.stride, s.offset);
    ids(vb, s.vb);
    ID3D11Buffer *ib = nullptr;
    DXGI_FORMAT ibf{};
    ctx->IAGetIndexBuffer(&ib, &ibf, &s.ibOffset);
    s.ib = id(ib), s.ibFormat = ibf;

    for (int st = 0; st < kStages; ++st) {
        auto &o = s.stage[st];
        ID3D11ClassInstance *ci[256] = {};
        UINT n = 256;
        ID3D11Buffer *cb[kSlotsCb] = {};
        ID3D11ShaderResourceView *srv[kSlotsSrv] = {};
        ID3D11SamplerState *sm[kSlotsSampler] = {};
        switch (st) {
#define STAGE(S, P, T)                                                   \
    case S: {                                                            \
        T *sh = nullptr;                                                 \
        ctx->P##GetShader(&sh, ci, &n);                                  \
        o.shader = id(sh);                                               \
        ctx->P##GetConstantBuffers(0, kSlotsCb, cb);                     \
        ctx->P##GetShaderResources(0, kSlotsSrv, srv);                   \
        ctx->P##GetSamplers(0, kSlotsSampler, sm);                       \
        break;                                                           \
    }
            STAGE(kVS, VS, ID3D11VertexShader)
            STAGE(kHS, HS, ID3D11HullShader)
            STAGE(kDS, DS, ID3D11DomainShader)
            STAGE(kGS, GS, ID3D11GeometryShader)
            STAGE(kPS, PS, ID3D11PixelShader)
            STAGE(kCS, CS, ID3D11ComputeShader)
#undef STAGE
        }
        o.classInstances = n;
        for (UINT i = 0; i < n && i < 256; ++i) id(ci[i]);
        ids(cb, o.cb), ids(srv, o.srv), ids(sm, o.sampler);
    }
    ID3D11UnorderedAccessView *cu[kSlotsUav] = {};
    ctx->CSGetUnorderedAccessViews(0, kSlotsUav, cu);
    ids(cu, s.csUav);
    ID3D11Buffer *so[D3D11_SO_BUFFER_SLOT_COUNT] = {};
    ctx->SOGetTargets(D3D11_SO_BUFFER_SLOT_COUNT, so);
    ids(so, s.so);

    ID3D11RasterizerState *rs = nullptr;
    ctx->RSGetState(&rs);
    s.rs = id(rs);
    s.viewports = kViewports;
    ctx->RSGetViewports(&s.viewports, s.vp);
    s.scissors = kViewports;
    ctx->RSGetScissorRects(&s.scissors, s.sc);

    ID3D11BlendState *bs = nullptr;
    ctx->OMGetBlendState(&bs, s.blendFactor, &s.sampleMask);
    s.blend = id(bs);
    ID3D11DepthStencilState *dss = nullptr;
    ctx->OMGetDepthStencilState(&dss, &s.stencilRef);
    s.dss = id(dss);
    ID3D11RenderTargetView *rtv[D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT] = {};
    ID3D11DepthStencilView *dsv = nullptr;
    ID3D11UnorderedAccessView *ou[kSlotsUav] = {};
    ctx->OMGetRenderTargetsAndUnorderedAccessViews(D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT, rtv, &dsv, 0, kSlotsUav, ou);
    ids(rtv, s.rtv), ids(ou, s.omUav);
    s.dsv = id(dsv);
    ID3D11Predicate *pred = nullptr;
    ctx->GetPredication(&pred, &s.predicateValue);
    s.predicate = id(pred);
}

// Byte compare, with the first differing field named.
bool same(const Snapshot &a, const Snapshot &b, const char *when, int line) {
    if (!std::memcmp(&a, &b, sizeof(a))) {
        checkf(true, line, "%s", when);
        return true;
    }
#define FIELD(f) if (std::memcmp(&a.f, &b.f, sizeof(a.f))) { checkf(false, line, "%s: %s differs", when, #f); return false; }
    FIELD(layout) FIELD(topology) FIELD(vb) FIELD(stride) FIELD(offset) FIELD(ib) FIELD(ibFormat) FIELD(ibOffset)
    for (int st = 0; st < kStages; ++st) {
        const char *n = kStageNames[st];
        if (a.stage[st].shader != b.stage[st].shader) { checkf(false, line, "%s: %s shader differs", when, n); return false; }
        if (a.stage[st].classInstances != b.stage[st].classInstances) { checkf(false, line, "%s: %s class instances", when, n); return false; }
        for (UINT i = 0; i < kSlotsCb; ++i)
            if (a.stage[st].cb[i] != b.stage[st].cb[i]) { checkf(false, line, "%s: %s cb%u differs", when, n, i); return false; }
        for (UINT i = 0; i < kSlotsSrv; ++i)
            if (a.stage[st].srv[i] != b.stage[st].srv[i]) { checkf(false, line, "%s: %s srv%u differs", when, n, i); return false; }
        for (UINT i = 0; i < kSlotsSampler; ++i)
            if (a.stage[st].sampler[i] != b.stage[st].sampler[i]) { checkf(false, line, "%s: %s sampler%u differs", when, n, i); return false; }
    }
    FIELD(csUav) FIELD(so) FIELD(rs) FIELD(viewports) FIELD(scissors) FIELD(vp) FIELD(sc) FIELD(blend) FIELD(blendFactor)
    FIELD(sampleMask) FIELD(dss) FIELD(stencilRef) FIELD(rtv) FIELD(dsv) FIELD(omUav) FIELD(predicate)
    FIELD(predicateValue)
#undef FIELD
    checkf(false, line, "%s: padding differs", when);
    return false;
}
#define SAME(a, b, when) same(a, b, when, __LINE__)

// One source per stage: Wine's HLSL compiler rejects some stage syntax (GS
// stream types, for one), and a failure must cost only that stage.
#define SENTINEL_IO "struct SVIn { float4 pos : POSITION; float2 uv : TEXCOORD0; };\n" \
                    "struct SVOut { float4 pos : SV_POSITION; };\n"                      \
                    "struct CP { float4 pos : POSITION; };\n"                            \
                    "struct HSC { float e[3] : SV_TessFactor; float ins : SV_InsideTessFactor; };\n"
const char *sentinel_source(const char *entry) {
    if (!std::strcmp(entry, "s_vs"))
        return SENTINEL_IO "SVOut s_vs(SVIn v) { SVOut o; o.pos = v.pos + float4(v.uv, 0.0, 0.0); return o; }\n";
    if (!std::strcmp(entry, "s_ps"))
        return SENTINEL_IO "float4 s_ps(SVOut i) : SV_TARGET { return float4(0.1, 0.2, 0.3, 1.0); }\n";
    if (!std::strcmp(entry, "s_gs"))
        return SENTINEL_IO "[maxvertexcount(3)]\n"
               "void s_gs(triangle SVOut v[3], inout TriangleStream<SVOut> s) { for (int i = 0; i < 3; ++i) s.Append(v[i]); }\n";
    if (!std::strcmp(entry, "s_hs"))
        return SENTINEL_IO
               "HSC s_hsc(InputPatch<CP, 3> p) { HSC o; o.e[0] = 1; o.e[1] = 1; o.e[2] = 1; o.ins = 1; return o; }\n"
               "[domain(\"tri\")][partitioning(\"integer\")][outputtopology(\"triangle_cw\")]\n"
               "[outputcontrolpoints(3)][patchconstantfunc(\"s_hsc\")]\n"
               "CP s_hs(InputPatch<CP, 3> p, uint i : SV_OutputControlPointID) { return p[i]; }\n";
    if (!std::strcmp(entry, "s_ds"))
        return SENTINEL_IO "[domain(\"tri\")]\n"
               "SVOut s_ds(HSC c, float3 uvw : SV_DomainLocation, const OutputPatch<CP, 3> p) {\n"
               "    SVOut o; o.pos = p[0].pos * uvw.x + p[1].pos * uvw.y + p[2].pos * uvw.z; return o; }\n";
    return "RWBuffer<uint> outBuf : register(u0);\n"
           "[numthreads(1, 1, 1)] void s_cs(uint3 id : SV_DispatchThreadID) { outBuf[id.x] = id.x; }\n";
}

// Every object a sentinel binding uses, owned here.
struct Sentinels {
    std::vector<IUnknown *> owned;
    ID3D11InputLayout *layout{};
    ID3D11Buffer *vb[3]{}, *ib{}, *cb[6]{}, *so{};
    ID3D11VertexShader *vs{};
    ID3D11PixelShader *ps{};
    ID3D11GeometryShader *gs{};
    ID3D11HullShader *hs{};
    ID3D11DomainShader *ds{};
    ID3D11ComputeShader *cs{};
    ID3D11ShaderResourceView *srv[3]{}, *alias{};
    ID3D11SamplerState *sampler[2]{};
    ID3D11RasterizerState *rs{};
    ID3D11BlendState *bs{};
    ID3D11DepthStencilState *dss{};
    ID3D11RenderTargetView *rtv[3]{};
    ID3D11DepthStencilView *dsv{};
    ID3D11UnorderedAccessView *uav[4]{};
    ID3D11Predicate *predicate{};
    std::vector<const char *> missing;

    template <typename T> T *keep(T *p) {
        if (p) owned.push_back(p);
        return p;
    }
    // Every sentinel's reference count (context bindings included), so a
    // capture/restore that leaks or drops a reference shows as a change.
    std::vector<ULONG> refs() const {
        std::vector<ULONG> out;
        for (IUnknown *p : owned) {
            p->AddRef();
            out.push_back(p->Release());
        }
        return out;
    }
    ~Sentinels() {
        for (auto it = owned.rbegin(); it != owned.rend(); ++it) (*it)->Release();
    }
    bool compile(const char *entry, const char *profile, ID3DBlob **out) {
        static HMODULE compiler;
        auto fn = draw3d::load_compiler(compiler);
        ID3DBlob *err = nullptr;
        const char *source = sentinel_source(entry);
        const HRESULT hr = fn ? fn(source, std::strlen(source), "sentinel.hlsl", nullptr, nullptr, entry, profile, 0,
                                   0, out, &err) : E_FAIL;
        if (FAILED(hr))
            std::printf("  sentinel %s/%s compile 0x%08lx: %.120s\n", entry, profile, static_cast<unsigned long>(hr),
                        err ? static_cast<const char *>(err->GetBufferPointer()) : "no compiler");
        if (err) err->Release();
        return SUCCEEDED(hr) && *out;
    }
    ID3D11Buffer *buffer(UINT bytes, UINT bind, UINT misc = 0) {
        D3D11_BUFFER_DESC d{};
        d.ByteWidth = bytes, d.Usage = D3D11_USAGE_DEFAULT, d.BindFlags = bind, d.MiscFlags = misc;
        ID3D11Buffer *b = nullptr;
        dev->CreateBuffer(&d, nullptr, &b);
        return keep(b);
    }
    ID3D11Texture2D *texture(UINT size, DXGI_FORMAT f, UINT bind) {
        D3D11_TEXTURE2D_DESC d{};
        d.Width = d.Height = size, d.MipLevels = d.ArraySize = 1, d.Format = f, d.SampleDesc.Count = 1;
        d.Usage = D3D11_USAGE_DEFAULT, d.BindFlags = bind;
        ID3D11Texture2D *t = nullptr;
        dev->CreateTexture2D(&d, nullptr, &t);
        return keep(t);
    }
    bool create(ID3D11Texture2D *backbuffer) {
        ID3DBlob *blob = nullptr;
        if (!compile("s_vs", "vs_5_0", &blob)) return false;
        dev->CreateVertexShader(blob->GetBufferPointer(), blob->GetBufferSize(), nullptr, &vs);
        const D3D11_INPUT_ELEMENT_DESC el[2] = {
            {"POSITION", 0, DXGI_FORMAT_R32G32B32A32_FLOAT, 0, 0, D3D11_INPUT_PER_VERTEX_DATA, 0},
            {"TEXCOORD", 0, DXGI_FORMAT_R32G32_FLOAT, 1, 0, D3D11_INPUT_PER_VERTEX_DATA, 0}};
        dev->CreateInputLayout(el, 2, blob->GetBufferPointer(), blob->GetBufferSize(), &layout);
        // A stream-output "geometry shader" from vertex bytecode: a real GS
        // object even where the compiler cannot build gs_5_0 (Wine's vkd3d).
        const D3D11_SO_DECLARATION_ENTRY soDecl[1] = {{0, "SV_POSITION", 0, 0, 4, 0}};
        const UINT soStride = 16;
        dev->CreateGeometryShaderWithStreamOutput(blob->GetBufferPointer(), blob->GetBufferSize(), soDecl, 1,
                                                  &soStride, 1, D3D11_SO_NO_RASTERIZED_STREAM, nullptr, &gs);
        keep(gs);
        blob->Release();
        keep(vs), keep(layout);
        struct { const char *entry, *profile; void **out; int kind; } more[] = {
            {"s_ps", "ps_5_0", reinterpret_cast<void **>(&ps), 0}, {"s_gs", "gs_5_0", reinterpret_cast<void **>(&gs), 1},
            {"s_hs", "hs_5_0", reinterpret_cast<void **>(&hs), 2}, {"s_ds", "ds_5_0", reinterpret_cast<void **>(&ds), 3},
            {"s_cs", "cs_5_0", reinterpret_cast<void **>(&cs), 4}};
        for (auto &m : more) {
            blob = nullptr;
            if (!compile(m.entry, m.profile, &blob)) { missing.push_back(m.entry); continue; }
            const void *code = blob->GetBufferPointer();
            const SIZE_T n = blob->GetBufferSize();
            switch (m.kind) {
            case 0: dev->CreatePixelShader(code, n, nullptr, &ps); keep(ps); break;
            case 1: if (!gs) { dev->CreateGeometryShader(code, n, nullptr, &gs); keep(gs); } break;
            case 2: dev->CreateHullShader(code, n, nullptr, &hs); keep(hs); break;
            case 3: dev->CreateDomainShader(code, n, nullptr, &ds); keep(ds); break;
            case 4: dev->CreateComputeShader(code, n, nullptr, &cs); keep(cs); break;
            }
            blob->Release();
        }
        for (auto &b : vb) b = buffer(4096, D3D11_BIND_VERTEX_BUFFER);
        ib = buffer(4096, D3D11_BIND_INDEX_BUFFER);
        for (auto &b : cb) b = buffer(256, D3D11_BIND_CONSTANT_BUFFER);
        so = buffer(4096, D3D11_BIND_STREAM_OUTPUT | D3D11_BIND_VERTEX_BUFFER);
        for (auto &v : srv) {
            ID3D11Texture2D *t = texture(4, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_SHADER_RESOURCE);
            if (t) dev->CreateShaderResourceView(t, nullptr, &v);
            keep(v);
        }
        // An SRV of the backbuffer itself: binding its RTV must not lose this.
        dev->CreateShaderResourceView(backbuffer, nullptr, &alias);
        keep(alias);
        D3D11_SAMPLER_DESC sd{};
        sd.Filter = D3D11_FILTER_MIN_MAG_MIP_POINT;
        sd.AddressU = sd.AddressV = sd.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
        sd.MaxLOD = D3D11_FLOAT32_MAX;
        dev->CreateSamplerState(&sd, &sampler[0]);
        sd.AddressU = sd.AddressV = sd.AddressW = D3D11_TEXTURE_ADDRESS_MIRROR;
        dev->CreateSamplerState(&sd, &sampler[1]);
        keep(sampler[0]), keep(sampler[1]);
        D3D11_RASTERIZER_DESC rd{};
        rd.FillMode = D3D11_FILL_WIREFRAME, rd.CullMode = D3D11_CULL_FRONT, rd.DepthBias = 7;
        rd.DepthClipEnable = TRUE, rd.ScissorEnable = TRUE;
        dev->CreateRasterizerState(&rd, &rs);
        keep(rs);
        D3D11_BLEND_DESC bd{};
        bd.RenderTarget[0].BlendEnable = TRUE;
        bd.RenderTarget[0].SrcBlend = D3D11_BLEND_SRC_ALPHA, bd.RenderTarget[0].DestBlend = D3D11_BLEND_INV_SRC_ALPHA;
        bd.RenderTarget[0].BlendOp = bd.RenderTarget[0].BlendOpAlpha = D3D11_BLEND_OP_ADD;
        bd.RenderTarget[0].SrcBlendAlpha = D3D11_BLEND_ONE, bd.RenderTarget[0].DestBlendAlpha = D3D11_BLEND_ZERO;
        bd.RenderTarget[0].RenderTargetWriteMask = D3D11_COLOR_WRITE_ENABLE_ALL;
        dev->CreateBlendState(&bd, &bs);
        keep(bs);
        D3D11_DEPTH_STENCIL_DESC dd{};
        dd.DepthEnable = TRUE, dd.DepthFunc = D3D11_COMPARISON_NOT_EQUAL;
        dd.StencilEnable = TRUE, dd.StencilReadMask = 0x0f, dd.StencilWriteMask = 0xf0;
        dd.FrontFace = {D3D11_STENCIL_OP_INCR, D3D11_STENCIL_OP_DECR, D3D11_STENCIL_OP_INVERT, D3D11_COMPARISON_GREATER};
        dd.BackFace = dd.FrontFace;
        dev->CreateDepthStencilState(&dd, &dss);
        keep(dss);
        for (auto &v : rtv) {
            ID3D11Texture2D *t = texture(32, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_RENDER_TARGET);
            if (t) dev->CreateRenderTargetView(t, nullptr, &v);
            keep(v);
        }
        ID3D11Texture2D *z = texture(32, DXGI_FORMAT_D24_UNORM_S8_UINT, D3D11_BIND_DEPTH_STENCIL);
        if (z) dev->CreateDepthStencilView(z, nullptr, &dsv);
        keep(dsv);
        for (auto &u : uav) {
            ID3D11Buffer *b = buffer(256, D3D11_BIND_UNORDERED_ACCESS);
            D3D11_UNORDERED_ACCESS_VIEW_DESC ud{};
            ud.Format = DXGI_FORMAT_R32_UINT, ud.ViewDimension = D3D11_UAV_DIMENSION_BUFFER, ud.Buffer.NumElements = 64;
            if (b) dev->CreateUnorderedAccessView(b, &ud, &u);
            keep(u);
        }
        D3D11_QUERY_DESC qd{D3D11_QUERY_OCCLUSION_PREDICATE, 0};
        if (SUCCEEDED(dev->CreatePredicate(&qd, &predicate)) && predicate) {
            keep(predicate);
            ctx->Begin(predicate);
            ctx->End(predicate);
        } else {
            missing.push_back("predicate");
        }
        const struct { const void *p; const char *name; } need[] = {
            {vs, "vs"}, {layout, "layout"}, {ps, "ps"}, {ib, "ib"}, {so, "so"}, {srv[2], "srv"}, {alias, "alias"},
            {rs, "rs"}, {bs, "bs"}, {dss, "dss"}, {rtv[2], "rtv"}, {dsv, "dsv"}, {uav[3], "uav"}};
        bool ok = true;
        for (const auto &n : need)
            if (!n.p) std::printf("  sentinel %s could not be created\n", n.name), ok = false;
        return ok;
    }
    void bind() const {
        ctx->IASetInputLayout(layout);
        ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_LINESTRIP_ADJ);
        const UINT strides[3] = {24, 48, 12}, offsets[3] = {16, 32, 8};
        ctx->IASetVertexBuffers(0, 2, vb, strides, offsets);
        ctx->IASetVertexBuffers(5, 1, &vb[2], &strides[2], &offsets[2]);
        ctx->IASetIndexBuffer(ib, DXGI_FORMAT_R32_UINT, 4);
        ctx->VSSetShader(vs, nullptr, 0);
        ctx->PSSetShader(ps, nullptr, 0);
        ctx->GSSetShader(gs, nullptr, 0);
        ctx->HSSetShader(hs, nullptr, 0);
        ctx->DSSetShader(ds, nullptr, 0);
        ctx->CSSetShader(cs, nullptr, 0);
        ctx->VSSetConstantBuffers(0, 1, &cb[0]);
        ctx->VSSetConstantBuffers(3, 1, &cb[1]);
        ctx->PSSetConstantBuffers(0, 3, &cb[2]);
        ctx->GSSetConstantBuffers(1, 1, &cb[5]);
        ctx->HSSetConstantBuffers(0, 1, &cb[0]);
        ctx->DSSetConstantBuffers(2, 1, &cb[1]);
        ctx->CSSetConstantBuffers(0, 1, &cb[4]);
        ctx->VSSetShaderResources(0, 1, &srv[0]);
        ctx->PSSetShaderResources(0, 3, srv);
        ctx->PSSetShaderResources(5, 1, &alias);
        ctx->GSSetShaderResources(7, 1, &srv[1]);
        ctx->CSSetShaderResources(3, 1, &alias);
        ctx->VSSetSamplers(0, 1, &sampler[1]);
        ctx->PSSetSamplers(0, 2, sampler);
        ctx->DSSetSamplers(4, 1, &sampler[0]);
        ID3D11Buffer *targets[1] = {so};
        const UINT soOffsets[1] = {0};
        ctx->SOSetTargets(1, targets, soOffsets);
        ctx->RSSetState(rs);
        const D3D11_VIEWPORT vps[3] = {{1, 2, 30, 29, 0.125f, 0.875f}, {3, 4, 20, 21, 0.25f, 0.5f}, {0, 0, 32, 32, 0, 1}};
        ctx->RSSetViewports(3, vps);
        const D3D11_RECT rects[2] = {{1, 2, 30, 31}, {4, 5, 20, 22}};
        ctx->RSSetScissorRects(2, rects);
        const FLOAT factor[4] = {0.125f, 0.25f, 0.375f, 0.5f};
        ctx->OMSetBlendState(bs, factor, 0x0f0f0f0fu);
        ctx->OMSetDepthStencilState(dss, 0x2au);
        const UINT counts[2] = {~0u, ~0u};
        ctx->OMSetRenderTargetsAndUnorderedAccessViews(3, rtv, dsv, 4, 2, uav, counts);
        ctx->CSSetUnorderedAccessViews(0, 1, &uav[2], counts);
        ctx->CSSetUnorderedAccessViews(2, 1, &uav[3], counts);
        if (predicate) ctx->SetPredication(predicate, TRUE);
    }
};

// Every pipeline: solid, translucent single-coverage and culled-front ranges,
// opaque and translucent strokes with a dash and a chevron.
Packet everything() {
    Packet p;
    const uint8_t red[3] = {200, 30, 10}, fill[4] = {0, 0, 100, 128}, core[4] = {0, 200, 0, 255},
                  halo[4] = {40, 40, 40, 100}, mark[4] = {5, 5, 5, 255};
    p.solid_rect(10, 10, 60, 60, 10.f, red, true);
    p.trans_rect(40, 40, 110, 110, 20.f, fill, D3_RANGE_SINGLE_COVERAGE);
    p.trans_rect(70, 20, 120, 50, 25.f, fill, D3_RANGE_CULL_FRONT);
    p.dashes.push_back({1.f, 0.5f, 0.25f, D3_DASH_KIND_DASH, {0, 0, 0}});
    p.seg(p.at(10, 100, 8), 0.f, p.at(118, 100, 8), 10.f, 3.f, core, D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER,
          uint16_t(D3_CAP_ROUND | (D3_CAP_ARROW << 2)), 0);
    p.seg(p.at(60, 94, 8), 5.f, p.at(66, 100, 8), 5.5f, 1.5f, mark, D3_STROKE_OPAQUE | D3_STROKE_OVERLAY);
    p.seg(p.at(10, 80, 8), 0.f, p.at(118, 80, 8), 10.f, 6.f, halo, D3_STROKE_NEW_LAYER, D3_CAP_DOT);
    return p;
}

void state_restore_sentinels() {
    Target out, before;
    REQUIRE_VOID(out.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    out.clear(0.25f, 0.25f, 0.25f, 1.f);
    REQUIRE_VOID(read_texture(out.tex, before));
    Sentinels s;
    REQUIRE_VOID(s.create(out.tex));
    for (const char *m : s.missing) std::printf("  sentinel not available under this runtime: %s\n", m);
    std::printf("  sentinel shaders bound: VS %d PS %d GS %d HS %d DS %d CS %d, predicate %d\n", s.vs != nullptr,
                s.ps != nullptr, s.gs != nullptr, s.hs != nullptr, s.ds != nullptr, s.cs != nullptr,
                s.predicate != nullptr);
    Snapshot base, after;
    std::vector<ULONG> baseRefs;
    // Each baseline also records every sentinel's reference count; every
    // comparison checks the snapshot bytes and that no reference was gained or lost.
#define BASE() (take(base), baseRefs = s.refs())
#define SAME_REFS(when) do { \
        SAME(base, after, when); \
        const std::vector<ULONG> now = s.refs(); \
        unsigned changed = 0; \
        for (size_t i = 0; i < now.size(); ++i) changed += now[i] != baseRefs[i]; \
        CHECKF(changed == 0 && now.size() == baseRefs.size(), "%s: %u of %u sentinel refcounts changed", when, \
               changed, unsigned(now.size())); \
    } while (0)

    // 1. A pass that really draws.
    s.bind();
    BASE();
    CHECKF(base.stage[kGS].shader && base.stage[kCS].shader && base.predicate && base.so[0] && base.scissors == 2,
           "GS, CS, predicate, stream-out and scissor sentinels bound");
    CHECKF(base.rtv[0] && base.omUav[4] && base.stage[kPS].srv[5] && base.stage[kCS].srv[3] && base.viewports == 3,
           "sentinels bound (rtv %d, om uav %d, ps alias %d, cs alias %d, %u viewports)", base.rtv[0] != 0,
           base.omUav[4] != 0, base.stage[kPS].srv[5] != 0, base.stage[kCS].srv[3] != 0, base.viewports);
    CHECKF(submit(everything()) == D3_OK, "submit");
    CHECKF(draw(out) == D3_OK, "draw with sentinels: %s", D3_LastError());
    take(after);
    SAME_REFS("after a successful pass");
    unsigned drawn = 0;
    if (out.read())
        for (unsigned y = 0; y < kSize; ++y)
            for (unsigned x = 0; x < kSize; ++x) drawn += out.covered(x, y, before);
    CHECKF(drawn > 4000, "the pass drew: %u px", drawn);

    // 2. Shader creation fails. Pipelines are built by D3_Bind (spec 03), so
    // the failure is a failed bind that holds nothing and touches no context
    // state; then the composite source fails on the first draw of the next
    // binding (the resolve texture is released and rebuilt next frame).
    s.bind();
    BASE();
    draw3d::test_seams.failPipelines = true;
    int32_t rc = rebind();
    const char *err = D3_LastError();
    CHECKF(rc == D3_ERR_RESOURCE && err && std::strstr(err, "CreatePixelShader"), "shader failure at bind: %d %s",
           rc, err ? err : "");
    draw3d::test_seams.failPipelines = false;
    CHECKF(stats().state == D3_IDLE, "a failed bind holds nothing: state %u", stats().state);
    take(after);
    SAME_REFS("after a shader creation failure in D3_Bind");
    CHECKF(rebind() == D3_OK, "rebind");
    out.clear(0.25f, 0.25f, 0.25f, 1.f);
    s.bind();
    BASE();
    draw3d::test_seams.failCompositeView = true;
    CHECKF(submit(everything()) == D3_OK, "submit");
    rc = draw(out);
    err = D3_LastError();
    CHECKF(rc == D3_ERR_RESOURCE && err && std::strstr(err, "CreateShaderResourceView overlay"),
           "composite source failure: %d %s", rc, err ? err : "");
    take(after);
    SAME_REFS("after a composite-source failure");
    CHECKF(out.read() && !out.covered(64, 64, before) && !out.covered(30, 30, before), "nothing composited");

    // 3. A buffer too small for the packet (after solid and stroke draws).
    draw3d::test_seams.tooSmallBuffer = draw3d::kUploadTranslucent;
    CHECKF(submit(everything()) == D3_OK, "submit");
    const uint32_t drawnBefore = stats().framesDrawn;
    rc = draw(out);
    err = D3_LastError();
    CHECKF(rc == D3_ERR_RESOURCE && err && std::strstr(err, "too small"), "too-small buffer: %d %s", rc, err ? err : "");
    // Spec 02 (8078b16): a failed draw step is recorded in LastError and not counted in framesDrawn.
    CHECKF(stats().framesDrawn == drawnBefore, "a failed frame is not counted: framesDrawn %u -> %u", drawnBefore,
           stats().framesDrawn);
    draw3d::test_seams.tooSmallBuffer = draw3d::kUploadNone;
    take(after);
    SAME_REFS("after a too-small packet buffer");
    CHECKF(out.read() && !out.covered(30, 30, before), "nothing composited after a mid-pass failure");
    CHECKF(stats().state == D3_BOUND, "a resource failure keeps the binding");

    // 4. Device loss reported by a draw step.
    const uint32_t lost = stats().deviceLost;
    draw3d::test_seams.loseDevice = draw3d::kUploadStrokes;
    CHECKF(submit(everything()) == D3_OK, "submit");
    rc = draw(out);
    draw3d::test_seams.loseDevice = draw3d::kUploadNone;
    take(after);
    SAME_REFS("after a device-loss injection");
    CHECKF(rc == D3_ERR_DEVICE_LOST && stats().deviceLost == lost + 1 && stats().state == D3_IDLE,
           "device loss: rc %d, deviceLost %u, state %u", rc, stats().deviceLost, stats().state);
    CHECKF(rebind() == D3_OK, "rebind after device loss");

    // 5. An empty packet captures nothing and changes nothing.
    s.bind();
    BASE();
    CHECKF(submit(Packet()) == D3_OK && draw(out) == D3_OK, "empty packet");
    take(after);
    SAME_REFS("after an empty packet");

    // 6. Fifty passes against sentinels bound once: no drift.
    for (int i = 0; i < 50; ++i) {
        submit(everything());
        draw(out);
    }
    take(after);
    SAME_REFS("after 50 passes");

    // 7. A null prior state stays null (our objects are never left bound).
    ctx->ClearState();
    BASE();
    CHECKF(submit(everything()) == D3_OK && draw(out) == D3_OK, "draw over a cleared context");
    take(after);
    SAME_REFS("after a pass over ClearState");
#undef SAME_REFS
#undef BASE
}
}  // namespace

// T17 (spec 02 § World layer, G2): the same sentinel contract with a scene-depth
// view bound through the pass, after a successful pass and after each forced
// failure — including PS SRV slot t0, where the scene depth sits.
void state_restore_with_scene_depth() {
    Target out, before;
    REQUIRE_VOID(out.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    out.clear(0.25f, 0.25f, 0.25f, 1.f);
    REQUIRE_VOID(read_texture(out.tex, before));
    Sentinels s;
    REQUIRE_VOID(s.create(out.tex));
    // A quad occluder in the scene depth, so the world test really runs.
    struct Quad { float x0, y0, x1, y1, d; } quad{40, 40, 88, 88, scene_d(8.f)};
    auto quadAt = [](unsigned x, unsigned y, unsigned, void *user) -> float {
        const Quad &q = *static_cast<const Quad *>(user);
        return x >= unsigned(q.x0) && x < unsigned(q.x1) && y >= unsigned(q.y0) && y < unsigned(q.y1) ? q.d : 0.f;
    };
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, quadAt, &quad));
    Packet world = everything();
    all_world(world);
    Snapshot base, after;
    std::vector<ULONG> baseRefs;
#define BASE() (take(base), baseRefs = s.refs())
#define SAME_REFS(when) do { \
        SAME(base, after, when); \
        const std::vector<ULONG> now = s.refs(); \
        unsigned changed = 0; \
        for (size_t i = 0; i < now.size(); ++i) changed += now[i] != baseRefs[i]; \
        CHECKF(changed == 0 && now.size() == baseRefs.size(), "%s: %u of %u sentinel refcounts changed", when, \
               changed, unsigned(now.size())); \
    } while (0)
    s.bind();
    BASE();
    CHECKF(base.stage[kPS].srv[0] && base.stage[kPS].srv[2], "PS SRV sentinels bound, t0 included");
    CHECKF(depth.set() == D3_OK, "set the scene depth: %s", D3_LastError());
    CHECKF(stats().sceneDepthState == 1 && stats().sceneDepthSamples == 1, "scene depth stats after set");
    const unsigned skip0 = stats().worldSkipped, records0 = stats().worldRecordsDrawn;  // lifetime counters
    CHECKF(submit(world) == D3_OK, "submit");
    CHECKF(draw(out) == D3_OK, "draw with the scene depth: %s", D3_LastError());
    CHECKF(stats().worldSkipped == skip0 && stats().worldRecordsDrawn > records0,
           "world records drawn over the scene depth");
    take(after);
    SAME_REFS("after a pass with the scene depth bound");
    unsigned drawn = 0;
    if (out.read())
        for (unsigned y = 0; y < kSize; ++y)
            for (unsigned x = 0; x < kSize; ++x) drawn += out.covered(x, y, before);
    CHECKF(drawn > 4000, "the pass drew: %u px", drawn);

    // A failure mid-pass, with the view still held: state restored, view kept.
    s.bind();
    BASE();
    draw3d::test_seams.tooSmallBuffer = draw3d::kUploadTranslucent;
    CHECKF(submit(world) == D3_OK, "submit for the too-small pass");  // packet_claim is one shot
    int32_t rc = draw(out);
    draw3d::test_seams.tooSmallBuffer = draw3d::kUploadNone;
    CHECKF(rc == D3_ERR_RESOURCE, "too-small buffer with the scene depth: %d", rc);
    take(after);
    SAME_REFS("after a too-small buffer with the scene depth");
    CHECKF(stats().sceneDepthState == 1, "the held view survives a failed pass");

    // Device loss releases the view with everything else.
    s.bind();
    BASE();
    draw3d::test_seams.loseDevice = draw3d::kUploadStrokes;
    CHECKF(submit(world) == D3_OK, "submit for the loss pass");
    rc = draw(out);
    draw3d::test_seams.loseDevice = draw3d::kUploadNone;
    take(after);
    SAME_REFS("after device loss with the scene depth");
    CHECKF(rc == D3_ERR_DEVICE_LOST && stats().sceneDepthState == 0 && stats().sceneDepthW == 0,
           "device loss clears the scene depth: rc %d, state %u, w %u", rc, stats().sceneDepthState,
           stats().sceneDepthW);
    CHECKF(rebind() == D3_OK, "rebind");
    CHECKF(depth.set() == D3_OK && submit(world) == D3_OK && draw(out) == D3_OK, "set and draw again");
    s.bind();
    BASE();
    CHECKF(submit(world) == D3_OK, "submit after the re-set");
    CHECKF(draw(out) == D3_OK, "draw after re-set");
    take(after);
    SAME_REFS("after a pass following a re-set");
    // Leave the context clean, as state_restore_sentinels does: the sentinel bindings (predicate
    // included) are released with s at the end of this test, and a later suite's own draws (the MS
    // content draws) do not rebind every slot, so a dangling binding drops them.
    ctx->ClearState();
#undef SAME_REFS
#undef BASE
}

#ifdef DRAW3D_DEBUG_TEXTURES
// T18 (spec 09 § Native, its own slots): the same sentinel contract with a debug preview on (fullscreen,
// occluding, so the DEV mark shaders and the composite variant run) and a sample readback cycling through
// the pass — including PS t2, where the debug SRV sits, and PS b1, its constant buffer.
void state_restore_with_debug_preview_and_sample() {
    Target out, before;
    REQUIRE_VOID(out.create(kSize, kSize, DXGI_FORMAT_R8G8B8A8_UNORM));
    out.clear(0.25f, 0.25f, 0.25f, 1.f);
    REQUIRE_VOID(read_texture(out.tex, before));
    Sentinels s;
    REQUIRE_VOID(s.create(out.tex));
    struct Quad { float x0, y0, x1, y1, d; } quad{40, 40, 88, 88, scene_d(8.f)};
    auto quadAt = [](unsigned x, unsigned y, unsigned, void *user) -> float {
        const Quad &q = *static_cast<const Quad *>(user);
        return x >= unsigned(q.x0) && x < unsigned(q.x1) && y >= unsigned(q.y0) && y < unsigned(q.y1) ? q.d : 0.f;
    };
    SceneDepth depth;
    REQUIRE_VOID(depth.create(kSize, kSize, 1, quadAt, &quad));
    Snapshot base, after;
    std::vector<ULONG> baseRefs;
#define BASE() (take(base), baseRefs = s.refs())
#define SAME_REFS(when) do { \
        SAME(base, after, when); \
        const std::vector<ULONG> now = s.refs(); \
        unsigned changed = 0; \
        for (size_t i = 0; i < now.size(); ++i) changed += now[i] != baseRefs[i]; \
        CHECKF(changed == 0 && now.size() == baseRefs.size(), "%s: %u of %u sentinel refcounts changed", when, \
               changed, unsigned(now.size())); \
    } while (0)
    Packet world = everything();
    all_world(world);
    s.bind();
    BASE();
    // The full DEV stack: hold with a view, a fullscreen occluding preview, and a sample request.
    unsigned char io[256];
    memset(io, 0, sizeof(io));
    CHECKF(D3_DebugTexture(2, reinterpret_cast<uint64_t>(depth.tex), io, sizeof(io)) == D3_OK,
           "hold: %s", D3_LastError());
    D3DebugPreview p{};
    p.size = sizeof(p);
    p.mode = 1;
    p.occlude = 1;
    p.maxRangeM = 100.f;
    memcpy(io, &p, sizeof(p));
    CHECKF(D3_DebugTexture(3, 0, io, sizeof(io)) == D3_OK, "preview: %s", D3_LastError());
    uint32_t req[18] = {};
    req[0] = 2, req[2] = 64, req[3] = 64, req[4] = 10, req[5] = 10;
    memcpy(io, req, sizeof(req));
    CHECKF(D3_DebugTexture(4, 0, io, 8 + 2 * 8) == D3_OK, "request: %s", D3_LastError());
    CHECKF(depth.set() == D3_OK, "set the scene depth: %s", D3_LastError());
    CHECKF(submit(world) == D3_OK, "submit");
    CHECKF(draw(out) == D3_OK, "draw with the preview: %s", D3_LastError());
    take(after);
    SAME_REFS("after a pass with the debug preview and a pending sample");
    // The sample completes on a later draw (copy then map); the pass runs again with the preview on.
    s.bind();
    BASE();
    CHECKF(submit(world) == D3_OK, "submit");
    CHECKF(draw(out) == D3_OK, "draw again: %s", D3_LastError());
    D3DebugSamples samples{};
    CHECKF(D3_DebugTexture(5, 0, &samples, sizeof(samples)) == D3_OK && samples.ready == 1,
           "samples after two draws: %s", D3_LastError());
    take(after);
    SAME_REFS("after a pass with the sample readback complete");
    // The inset modes (I1): the inset draw rebinds ONE scissor rect of its own -- the sentinels
    // plant two, so a pass that leaks its rect must show in the snapshot compare.
    for (int mode = 2; mode <= 3; ++mode) {
        s.bind();
        BASE();
        D3DebugPreview ip{};
        ip.size = sizeof(ip);
        ip.mode = unsigned(mode);
        ip.occlude = 0;
        ip.rect[0] = 0.25f, ip.rect[1] = 0.25f, ip.rect[2] = 0.75f, ip.rect[3] = 0.75f;
        ip.maxRangeM = 100.f;
        std::memcpy(io, &ip, sizeof(ip));
        CHECKF(D3_DebugTexture(3, 0, io, sizeof(io)) == D3_OK, "inset preview mode %d: %s", mode,
               D3_LastError());
        CHECKF(submit(world) == D3_OK, "submit");
        CHECKF(draw(out) == D3_OK, "draw with inset mode %d: %s", mode, D3_LastError());
        take(after);
        SAME_REFS("after a pass with an inset preview");
    }
    // hide: the release path itself.
    s.bind();
    BASE();
    CHECKF(D3_DebugTexture(2, 0, io, sizeof(io)) == D3_OK, "hide: %s", D3_LastError());
    CHECKF(submit(world) == D3_OK, "submit");
    CHECKF(draw(out) == D3_OK, "draw after hide: %s", D3_LastError());
    take(after);
    SAME_REFS("after hide");
    ctx->ClearState();  // the sentinel bindings are released with s below; leave nothing dangling
    unsigned drawn = 0;
    if (out.read())
        for (unsigned y = 0; y < kSize; ++y)
            for (unsigned x = 0; x < kSize; ++x) drawn += out.covered(x, y, before);
    CHECKF(drawn > 4000, "the pass still draws: %u px", drawn);
#undef SAME_REFS
#undef BASE
}
#endif

// Gate G0 diagnostic guards (spec 03): the scan answers NO only when it ran on the draw thread over a
// readable stack; any other caller, or an unreadable Present slot, reads UNKNOWN.
void present_nesting_guards() {
    const auto tid = GetCurrentThreadId();
    CHECKF(draw3d::present_nesting(swap, tid) == D3_NESTED_NO, "a direct call on the draw thread is not nested");
    CHECKF(draw3d::present_nesting(swap, tid + 1) == D3_NESTED_UNKNOWN, "off the draw thread: unknown");
    CHECKF(draw3d::present_nesting(nullptr, tid) == D3_NESTED_UNKNOWN, "no swapchain: unknown");
}

void run_state_tests() {
    rt::run("state_restore_sentinels", state_restore_sentinels);
    rt::run("state_restore_with_scene_depth", state_restore_with_scene_depth);
#ifdef DRAW3D_DEBUG_TEXTURES
    rt::run("state_restore_with_debug_preview_and_sample", state_restore_with_debug_preview_and_sample);
#endif
    rt::run("present_nesting_guards", present_nesting_guards);
}
}  // namespace rt
