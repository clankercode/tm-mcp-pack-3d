// DEV-only HyperZ feasibility probe (dev_probe.h). Compiled only with DRAW3D_DEV_PROBE.
#ifdef DRAW3D_DEV_PROBE
#include "dev_probe.h"
#include <cstdio>
#include <cstring>

namespace draw3d {
namespace {
template <typename T> void drop(T *&p) {
    if (p) p->Release();
    p = nullptr;
}
struct ProbeConstants {
    float mode[4];  // x: mode bits (1 occlude, 2 visualise), y: bias metres, z: bias fraction, w: clear value
    float lin[4];   // A, B, C, far: scene view depth = A / (d * B + C)
    float size[4];  // scene depth width, height; backbuffer width, height
};
struct ProbeState {
    ID3D11Texture2D *texture;
    ID3D11ShaderResourceView *srv;
    ID3D11Buffer *constants;
    ID3D11Texture2D *staging;
    ID3D11ShaderResourceView *savedT2;
    D3D11_TEXTURE2D_DESC desc;
    float params[8];
    uint32_t points[16], pointCount, readbackState;  // 0 idle, 1 requested, 2 copied
    D3DevDepthSamples samples;
};
ProbeState p{};
char source[65536];

DXGI_FORMAT srv_format(DXGI_FORMAT f) {
    switch (f) {
    case DXGI_FORMAT_R32G8X24_TYPELESS: return DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS;
    case DXGI_FORMAT_R24G8_TYPELESS: return DXGI_FORMAT_R24_UNORM_X8_TYPELESS;
    case DXGI_FORMAT_R32_TYPELESS: return DXGI_FORMAT_R32_FLOAT;
    case DXGI_FORMAT_R16_TYPELESS: return DXGI_FORMAT_R16_UNORM;
    case DXGI_FORMAT_R32_FLOAT: case DXGI_FORMAT_R16_UNORM: return f;
    default: return DXGI_FORMAT_UNKNOWN;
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
void clear_texture() {
    drop(p.staging), drop(p.srv), drop(p.texture);
    p.desc = D3D11_TEXTURE2D_DESC{};
    p.readbackState = 0;
}

const char kWrapperHead[] = "#define ps_main ps_inner\n";
const char kWrapperCommon[] = R"hlsl(
#undef ps_main
cbuffer Probe : register(b1) {
    float4 probeMode;  // x: bits (1 occlude, 2 visualise), y: bias m, z: bias fraction, w: clear value
    float4 probeLin;   // A, B, C, far: scene view depth = A / (d * B + C)
    float4 probeSize;  // scene w, h; backbuffer w, h
};
Texture2D<float> sceneDepth : register(t2);
float probe_scene_w(float2 px, out float d) {
    int2 t = int2(floor(px * probeSize.xy / probeSize.zw));
    d = sceneDepth.Load(int3(t, 0));
    return probeLin.x / (d * probeLin.y + probeLin.z);
}
// Our depth row (common.hlsl project): z = far/(far-near) * (1 - near/w).
float probe_our_w(float z) { return depthMap.x / max(1.0 - z / depthMap.y, 1e-6); }
void probe_test(float4 pos) {
    if ((uint(probeMode.x) & 1u) == 0u) return;
    float d;
    float ws = probe_scene_w(pos.xy, d);
    if (d == probeMode.w) return;  // cleared texel: sky
    if (ws * (1.0 + probeMode.z) + probeMode.y < probe_our_w(pos.z)) discard;
}
)hlsl";
const char *const kWrapperMain[4] = {
    "float4 ps_main(SolidOut i) : SV_TARGET { probe_test(i.pos); return ps_inner(i); }\n",
    "float4 ps_main(TransOut i) : SV_TARGET { probe_test(i.pos); return ps_inner(i); }\n",
    "float4 ps_main(SegOut i) : SV_TARGET { probe_test(i.pos); return ps_inner(i); }\n",
    R"hlsl(float4 ps_main(float4 pos : SV_POSITION) : SV_TARGET {
    float4 c = ps_inner(pos);
    if ((uint(probeMode.x) & 2u) == 0u) return c;
    float d;
    float ws = probe_scene_w(pos.xy, d);
    float g = 1.0 - saturate(log2(max(ws, 0.5)) / log2(max(probeLin.w, 2.0)));
    float band = frac(ws / 8.0) < 0.06 ? 0.25 : 0.0;  // an 8 m contour
    float3 v = d == probeMode.w ? float3(0.05, 0.1, 0.45) : float3(g, g, g) - band;
    return float4(c.rgb + (1.0 - c.a) * v, 1.0);
}
)hlsl"};
}  // namespace

const char *probe_source(int program, const char *body) {
    if (program < 0 || program > 3) return body;
    const int n = std::snprintf(source, sizeof(source), "%s%s%s%s", kWrapperHead, body, kWrapperCommon,
                                kWrapperMain[program]);
    return n > 0 && size_t(n) < sizeof(source) ? source : body;
}

int32_t probe_call(ID3D11Device *device, uint32_t op, uint64_t arg, void *io, uint32_t bytes) {
    switch (op) {
    case 1: {
        if (!writable(io, sizeof(D3DevDepthDesc)) || bytes < sizeof(D3DevDepthDesc)) return fail(D3_ERR_ARGS, "desc out");
        clear_texture();
        D3DevDepthDesc out{};
        out.size = sizeof(out);
        if (arg) {
            ID3D11Texture2D *tex = nullptr;
            const int32_t rc = probe_validate_texture(device, reinterpret_cast<void *>(arg), tex);
            if (rc) return rc;
            p.texture = tex;
            tex->GetDesc(&p.desc);
            const D3D11_TEXTURE2D_DESC &d = p.desc;
            out.width = d.Width, out.height = d.Height, out.mips = d.MipLevels, out.arraySize = d.ArraySize;
            out.format = d.Format, out.samples = d.SampleDesc.Count, out.quality = d.SampleDesc.Quality;
            out.usage = d.Usage, out.bindFlags = d.BindFlags, out.cpuFlags = d.CPUAccessFlags, out.miscFlags = d.MiscFlags;
            const DXGI_FORMAT f = srv_format(d.Format);
            out.srvFormat = f;
            if (f != DXGI_FORMAT_UNKNOWN && (d.BindFlags & D3D11_BIND_SHADER_RESOURCE) && d.SampleDesc.Count == 1) {
                D3D11_SHADER_RESOURCE_VIEW_DESC v{};
                v.Format = f;
                v.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
                v.Texture2D.MipLevels = 1;
                out.srvResult = static_cast<uint32_t>(device->CreateShaderResourceView(tex, &v, &p.srv));
                if (!p.srv && !out.srvResult) out.srvResult = static_cast<uint32_t>(E_POINTER);
            } else {
                out.srvResult = static_cast<uint32_t>(E_INVALIDARG);
            }
        }
        if (!p.constants) {
            D3D11_BUFFER_DESC cb{};
            cb.ByteWidth = sizeof(ProbeConstants);
            cb.Usage = D3D11_USAGE_DEFAULT;
            cb.BindFlags = D3D11_BIND_CONSTANT_BUFFER;
            const HRESULT hr = device->CreateBuffer(&cb, nullptr, &p.constants);
            if (FAILED(hr)) return resource_failure("CreateBuffer probe constants", hr);
        }
        std::memcpy(io, &out, sizeof(out));
        return D3_OK;
    }
    case 2:
        if (bytes < sizeof(p.params) || !readable(io, sizeof(p.params))) return fail(D3_ERR_ARGS, "params in");
        std::memcpy(p.params, io, sizeof(p.params));
        return D3_OK;
    case 3: {
        if (!p.texture) return fail(D3_ERR_STATE, "no texture");
        if (p.desc.SampleDesc.Count != 1) return fail(D3_ERR_STATE, "multisampled: no readback");
        if (bytes > sizeof(p.points)) bytes = sizeof(p.points);
        if (!readable(io, bytes ? bytes : 1)) return fail(D3_ERR_ARGS, "points in");
        p.pointCount = bytes / 8;
        std::memcpy(p.points, io, p.pointCount * 8);
        if (!p.staging) {
            D3D11_TEXTURE2D_DESC d = p.desc;
            d.MipLevels = 1, d.ArraySize = 1;  // CopySubresourceRegion of subresource 0 only
            d.Usage = D3D11_USAGE_STAGING;
            d.BindFlags = 0;
            d.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            d.MiscFlags = 0;
            const HRESULT hr = device->CreateTexture2D(&d, nullptr, &p.staging);
            if (FAILED(hr) || !p.staging) { drop(p.staging); return resource_failure("CreateTexture2D staging", hr); }
        }
        p.samples.ready = 0;
        p.readbackState = 1;
        return D3_OK;
    }
    case 4:
        if (!writable(io, sizeof(p.samples)) || bytes < sizeof(p.samples)) return fail(D3_ERR_ARGS, "samples out");
        p.samples.size = sizeof(p.samples);
        std::memcpy(io, &p.samples, sizeof(p.samples));
        return D3_OK;
    }
    return fail(D3_ERR_ARGS, "probe op");
}

void probe_begin(ID3D11DeviceContext *ctx) {
    drop(p.savedT2);
    ctx->PSGetShaderResources(2, 1, &p.savedT2);
}
void probe_bind(ID3D11DeviceContext *ctx, uint32_t backW, uint32_t backH) {
    ++p.samples.draws;
    if (!p.constants) return;
    ProbeConstants c{};
    const bool live = p.srv != nullptr;
    c.mode[0] = live ? p.params[0] : 0.f;
    c.mode[1] = p.params[6], c.mode[2] = p.params[7], c.mode[3] = p.params[5];
    c.lin[0] = p.params[1], c.lin[1] = p.params[2], c.lin[2] = p.params[3], c.lin[3] = p.params[4];
    c.size[0] = float(p.desc.Width), c.size[1] = float(p.desc.Height), c.size[2] = float(backW), c.size[3] = float(backH);
    ctx->UpdateSubresource(p.constants, 0, nullptr, &c, 0, 0);
    ctx->PSSetConstantBuffers(1, 1, &p.constants);
    ctx->PSSetShaderResources(2, 1, &p.srv);
}
void probe_unbind(ID3D11DeviceContext *ctx) {
    ID3D11ShaderResourceView *none = nullptr;
    ctx->PSSetShaderResources(2, 1, &none);
}
void probe_end(ID3D11DeviceContext *ctx) {
    ctx->PSSetShaderResources(2, 1, &p.savedT2);
    drop(p.savedT2);
}

// Copy at one draw (this frame's depth as the pass sees it), map at a later one without stalling.
void probe_readback(ID3D11Device *, ID3D11DeviceContext *ctx) {
    if (!p.staging || !p.texture) return;
    if (p.readbackState == 1) {
        ctx->CopySubresourceRegion(p.staging, 0, 0, 0, 0, p.texture, 0, nullptr);
        p.readbackState = 2;
        return;
    }
    if (p.readbackState != 2) return;
    D3D11_MAPPED_SUBRESOURCE map{};
    const HRESULT hr = ctx->Map(p.staging, 0, D3D11_MAP_READ, D3D11_MAP_FLAG_DO_NOT_WAIT, &map);
    if (hr == DXGI_ERROR_WAS_STILL_DRAWING) return;
    p.readbackState = 0;
    if (FAILED(hr) || !map.pData) return;
    const DXGI_FORMAT f = p.desc.Format;
    const uint32_t texel = texel_bytes(f);
    p.samples.count = 0;
    for (uint32_t i = 0; i < p.pointCount && i < 8; ++i) {
        const uint32_t x = p.points[2 * i], y = p.points[2 * i + 1];
        if (x >= p.desc.Width || y >= p.desc.Height) continue;
        const auto *row = static_cast<const unsigned char *>(map.pData) + size_t(y) * map.RowPitch + size_t(x) * texel;
        auto &s = p.samples.at[p.samples.count++];
        s.x = x, s.y = y, s.rawLo = 0, s.rawHi = 0;
        std::memcpy(&s.rawLo, row, texel < 4 ? texel : 4);
        if (texel == 8) std::memcpy(&s.rawHi, row + 4, 4);
        s.value = decode(f, s.rawLo);
    }
    ctx->Unmap(p.staging, 0);
    p.samples.ready = 1;
}

void probe_release() {
    clear_texture();
    drop(p.constants), drop(p.savedT2);
    p.samples = D3DevDepthSamples{};
}
}  // namespace draw3d
#endif
