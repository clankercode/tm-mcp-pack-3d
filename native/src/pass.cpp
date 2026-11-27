#include "pass.h"
#include "pipelines.h"
#include "state_save.h"
#include "test_seams.h"
#ifdef DRAW3D_DEBUG_TEXTURES
#include "debug_textures.h"
#endif
#include <cmath>
#include <cstdio>
#include <cstring>

namespace draw3d {
#ifdef DRAW3D_TEST_SEAMS
TestSeams test_seams{};
#endif
namespace {
template <typename T> void drop(T *&p) {
    if (p) p->Release();
    p = nullptr;
}

// Raw pointers in zero-initialised data: nothing runs at image load or unload.
struct Overlay {
    ID3D11Texture2D *colour, *depth, *resolved;
    ID3D11RenderTargetView *rtv;
    ID3D11DepthStencilView *dsv;
    ID3D11ShaderResourceView *srv;  // what the composite samples: resolved (4×) or colour (1×)
    uint32_t msaa, width, height;
};
// The cached scene-depth view (spec 02 § World layer): the texture reference the
// view holds, the view itself, its descriptor, and whether the last set failed.
// The scene band is checked per draw against the packet viewport.
struct SceneDepth {
    ID3D11Texture2D *tex;
    ID3D11ShaderResourceView *srv;
    D3D11_TEXTURE2D_DESC desc;
    bool failed;
};
struct Stream {
    ID3D11Buffer *buffer;
    ID3D11ShaderResourceView *srv;
    uint32_t capacity;  // bytes
};
struct PassState {
    Overlay overlay;
    SceneDepth scene;
    Pipelines pipes;
    Stream solid, translucent, strokes, dashes;
};
PassState s{};

void release_overlay(Overlay &o) {
    drop(o.srv), drop(o.resolved), drop(o.dsv), drop(o.rtv), drop(o.depth), drop(o.colour);
    o.msaa = o.width = o.height = 0;
}
void release_scene_depth(SceneDepth &sd) {
    drop(sd.srv), drop(sd.tex);
    sd.desc = D3D11_TEXTURE2D_DESC{};
    sd.failed = false;
}
void release_stream(Stream &b) {
    drop(b.srv), drop(b.buffer);
    b.capacity = 0;
}

bool device_removed(HRESULT hr) {
    return hr == DXGI_ERROR_DEVICE_REMOVED || hr == DXGI_ERROR_DEVICE_HUNG || hr == DXGI_ERROR_DEVICE_RESET ||
           hr == DXGI_ERROR_DRIVER_INTERNAL_ERROR;
}
int32_t step_failure(const char *step, HRESULT hr) {
    resource_failure(step, hr);
    return device_removed(hr) ? D3_ERR_DEVICE_LOST : D3_ERR_RESOURCE;
}

// The composite's view of the overlay. 4× resolves into a 1× twin first.
int32_t ensure_composite_source(ID3D11Device *device, Overlay &o) {
    if (o.srv) return D3_OK;
    ID3D11Resource *source = o.colour;
    if (o.msaa > 1) {
        D3D11_TEXTURE2D_DESC d{};
        o.colour->GetDesc(&d);
        d.SampleDesc = {1, 0};
        d.BindFlags = D3D11_BIND_SHADER_RESOURCE;
        const HRESULT hr = device->CreateTexture2D(&d, nullptr, &o.resolved);
        if (FAILED(hr) || !o.resolved) {
            drop(o.resolved);
            return step_failure("CreateTexture2D resolve", FAILED(hr) ? hr : E_POINTER);
        }
        source = o.resolved;
    }
    HRESULT hr = device->CreateShaderResourceView(source, nullptr, &o.srv);
#ifdef DRAW3D_TEST_SEAMS
    if (test_seams.failCompositeView) {
        test_seams.failCompositeView = false;
        drop(o.srv);
        hr = E_OUTOFMEMORY;
    }
#endif
    if (SUCCEEDED(hr) && o.srv) return D3_OK;
    // Nothing half-built survives: the next draw retries from scratch.
    drop(o.srv), drop(o.resolved);
    return step_failure("CreateShaderResourceView overlay", FAILED(hr) ? hr : E_POINTER);
}

// Recreates the overlay when the backbuffer size changed; a failure keeps the
// old targets and skips this frame.
int32_t ensure_overlay(ID3D11Device *device, uint32_t width, uint32_t height, uint32_t requestedMsaa, D3Stats &stats) {
    if (s.overlay.colour && s.overlay.width == width && s.overlay.height == height) return D3_OK;
    OverlayTargets next;
    const int32_t rc = create_overlay(device, width, height, requestedMsaa, next);
    if (rc) return rc;
    release_overlay(s.overlay);
    s.overlay.colour = next.colour.take();
    s.overlay.depth = next.depth.take();
    s.overlay.rtv = next.rtv.take();
    s.overlay.dsv = next.dsv.take();
    s.overlay.msaa = next.msaa;
    s.overlay.width = next.width;
    s.overlay.height = next.height;
    stats.msaa = next.msaa;
    stats.overlayW = width;
    stats.overlayH = height;
    ++stats.resizes;
    return D3_OK;
}

// Spec 02 "Path layer depth": a blended stroke layer directly followed by an opaque core layer that lies on
// exactly the same segments (same count; each record's ends and arc lengths equal; same scene layer) is that
// core's halo. Returns the layer's end and, for a halo, its core's first record (else n).
uint32_t layer_end(const D3StrokeSeg *seg, uint32_t n, uint32_t i) {
    while (++i < n && !(seg[i].flags & D3_STROKE_NEW_LAYER)) {}
    return i;
}
uint32_t halo_core(const D3StrokeSeg *seg, uint32_t n, uint32_t i, uint32_t j) {
    if ((seg[i].flags & (D3_STROKE_OPAQUE | D3_STROKE_OVERLAY | D3_STROKE_NEW_LAYER)) != D3_STROKE_NEW_LAYER || j == n ||
        layer_end(seg, n, j) - j != j - i)
        return n;
    for (uint32_t m = 0; m < j - i; ++m) {
        const D3StrokeSeg &h = seg[i + m], &c = seg[j + m];
        if ((c.flags & (D3_STROKE_OPAQUE | D3_STROKE_OVERLAY)) != D3_STROKE_OPAQUE ||
            ((c.flags ^ h.flags) & D3_STROKE_WORLD) || std::memcmp(c.p0, h.p0, sizeof(float) * 8) != 0)
            return n;
    }
    return j;
}

// Dynamic buffers grow geometrically and never shrink, so a warm pass
// allocates nothing. Every upload is one WRITE_DISCARD map.
int32_t upload(ID3D11Device *device, ID3D11DeviceContext *ctx, Stream &b, const void *data, uint32_t bytes,
               UINT bind, bool view, uint32_t which, const char *name) {
    if (!bytes) return D3_OK;
    char step[64];
    (void)which;
#ifdef DRAW3D_TEST_SEAMS
    if (test_seams.tooSmallBuffer == which) {
        std::snprintf(step, sizeof(step), "%s buffer too small for %u bytes", name, bytes);
        return fail(D3_ERR_RESOURCE, step);
    }
#endif
    if (b.capacity < bytes) {
        uint32_t capacity = b.capacity ? b.capacity : 64u * 1024u;
        while (capacity < bytes) capacity *= 2;  // bytes <= 8 MiB, so this cannot wrap
        release_stream(b);
        D3D11_BUFFER_DESC d{};
        d.ByteWidth = capacity;
        d.Usage = D3D11_USAGE_DYNAMIC;
        d.BindFlags = bind;
        d.CPUAccessFlags = D3D11_CPU_ACCESS_WRITE;
        HRESULT hr = device->CreateBuffer(&d, nullptr, &b.buffer);
        if (FAILED(hr) || !b.buffer) {
            release_stream(b);
            std::snprintf(step, sizeof(step), "CreateBuffer %s", name);
            return step_failure(step, FAILED(hr) ? hr : E_POINTER);
        }
        if (view) {
            D3D11_SHADER_RESOURCE_VIEW_DESC v{};
            v.Format = DXGI_FORMAT_R32G32B32A32_UINT;
            v.ViewDimension = D3D11_SRV_DIMENSION_BUFFER;
            v.Buffer.NumElements = capacity / 16;
            hr = device->CreateShaderResourceView(b.buffer, &v, &b.srv);
            if (FAILED(hr) || !b.srv) {
                release_stream(b);
                std::snprintf(step, sizeof(step), "CreateShaderResourceView %s", name);
                return step_failure(step, FAILED(hr) ? hr : E_POINTER);
            }
        }
        b.capacity = capacity;
    }
    D3D11_MAPPED_SUBRESOURCE map{};
    HRESULT hr = ctx->Map(b.buffer, 0, D3D11_MAP_WRITE_DISCARD, 0, &map);
#ifdef DRAW3D_TEST_SEAMS
    if (SUCCEEDED(hr) && test_seams.loseDevice == which) {
        ctx->Unmap(b.buffer, 0);
        hr = DXGI_ERROR_DEVICE_REMOVED;
    }
#endif
    if (FAILED(hr) || !map.pData) {
        std::snprintf(step, sizeof(step), "Map %s", name);  // formatted only on failure
        return step_failure(step, FAILED(hr) ? hr : E_POINTER);
    }
    std::memcpy(map.pData, data, bytes);
    ctx->Unmap(b.buffer, 0);
    return D3_OK;
}

// The composite encoding per backbuffer format (spec 02 § Colour and the
// composite): 1 encodes sRGB in the shader, 0 writes linear, -1 is unlisted.
int composite_mode(DXGI_FORMAT f) {
    switch (f) {
    case DXGI_FORMAT_R8G8B8A8_UNORM: case DXGI_FORMAT_B8G8R8A8_UNORM: case DXGI_FORMAT_R10G10B10A2_UNORM:
        return 1;
    case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB: case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB: case DXGI_FORMAT_R16G16B16A16_FLOAT:
        return 0;
    default:
        return -1;
    }
}

float length3(const float *v) { return std::sqrt(v[0] * v[0] + v[1] * v[1] + v[2] * v[2]); }

// The DEV exception's synthetic frame (spec 09 § show): no marks ever come from it, so any finite
// nonzero planes serve; the visualisation's own mapping comes from the preview (its planes override).
constexpr float kSyntheticNear = 0.5f, kSyntheticFar = 100.f;

// ---- The world layer (spec 02 § World layer) ----------------------------------------------------

// The typed view of a typeless depth format (the probe's table, spec 02 § Checks in the DLL).
DXGI_FORMAT scene_srv_format(DXGI_FORMAT f) {
    switch (f) {
    case DXGI_FORMAT_R32G8X24_TYPELESS: return DXGI_FORMAT_R32_FLOAT_X8X24_TYPELESS;
    case DXGI_FORMAT_R24G8_TYPELESS: return DXGI_FORMAT_R24_UNORM_X8_TYPELESS;
    case DXGI_FORMAT_R32_TYPELESS: return DXGI_FORMAT_R32_FLOAT;
    default: return DXGI_FORMAT_UNKNOWN;
    }
}
bool scene_depth_viewable(const D3D11_TEXTURE2D_DESC &d) {
    return scene_srv_format(d.Format) != DXGI_FORMAT_UNKNOWN && d.ArraySize == 1 &&
        (d.BindFlags & (D3D11_BIND_DEPTH_STENCIL | D3D11_BIND_SHADER_RESOURCE)) ==
        (D3D11_BIND_DEPTH_STENCIL | D3D11_BIND_SHADER_RESOURCE);
}

// epp-3d's `main_scaled` band: the aspect ratio within 1 % of the viewport's, a
// linear scale in [0.5, 2.0] on both axes.
bool scene_band_ok(const D3D11_TEXTURE2D_DESC &d, const float viewport[4]) {
    if (!(viewport[2] >= 1.f) || !(viewport[3] >= 1.f)) return false;
    const double texAspect = double(d.Width) / double(d.Height);
    const double viewAspect = double(viewport[2]) / double(viewport[3]);
    if (std::fabs(texAspect / viewAspect - 1.0) > 0.01) return false;
    const double sx = double(d.Width) / double(viewport[2]), sy = double(d.Height) / double(viewport[3]);
    return sx >= 0.5 && sx <= 2.0 && sy >= 0.5 && sy <= 2.0;
}

// Whether the packet carries any world record, and how many (solid vertices,
// translucent ranges and stroke segments) for D3Stats.worldRecordsDrawn.
void scan_world(const PendingFrame &f, bool &any, uint32_t &records) {
    any = false;
    records = 0;
    const D3PacketHeader &h = *f.header;
    for (uint32_t i = 0; i < h.solidVerts && !any; ++i) any = f.solid[i].layer != 0;
    for (uint32_t i = 0; i < h.translucentRanges && !any; ++i) any = (f.ranges[i].flags & D3_RANGE_WORLD) != 0;
    for (uint32_t i = 0; i < h.strokeSegs && !any; ++i) any = (f.strokes[i].flags & D3_STROKE_WORLD) != 0;
    if (!any) return;
    for (uint32_t i = 0; i < h.solidVerts; ++i) records += f.solid[i].layer != 0;
    for (uint32_t i = 0; i < h.translucentRanges; ++i) records += (f.ranges[i].flags & D3_RANGE_WORLD) != 0;
    for (uint32_t i = 0; i < h.strokeSegs; ++i) records += (f.strokes[i].flags & D3_STROKE_WORLD) != 0;
}

// The camera's frame from the wire matrix. A maps a world offset from the eye
// to (clip x, clip y after the shader's flip, clip w); its inverse's rows are
// the world directions of screen right, screen up and forward. The light comes
// from the camera's upper left: toward-light = normalize(-right + up - forward).
// det(A) > 0 means outward faces (numeric (b-a)×(c-a)) appear clockwise.
void camera_frame(const float vp[16], float light[4], bool &frontCounterClockwise) {
    const int cols[3] = {0, 1, 3};
    float a[3][3];
    for (int i = 0; i < 3; ++i)
        for (int k = 0; k < 3; ++k) a[i][k] = vp[i * 4 + cols[k]] * (k == 1 ? -1.f : 1.f);
    const float c00 = a[1][1] * a[2][2] - a[1][2] * a[2][1], c01 = a[1][2] * a[2][0] - a[1][0] * a[2][2],
                c02 = a[1][0] * a[2][1] - a[1][1] * a[2][0];
    const float det = a[0][0] * c00 + a[0][1] * c01 + a[0][2] * c02;
    frontCounterClockwise = det < 0.f;
    light[0] = 0.f, light[1] = 1.f, light[2] = 0.f, light[3] = 0.f;
    if (!(std::fabs(det) > 1e-20f)) return;
    // Rows of A^-1 = columns of the adjugate's transpose, divided by det.
    float inv[3][3];
    for (int r = 0; r < 3; ++r)
        for (int c = 0; c < 3; ++c) {
            const int r1 = (c + 1) % 3, r2 = (c + 2) % 3, c1 = (r + 1) % 3, c2 = (r + 2) % 3;
            inv[r][c] = (a[r1][c1] * a[r2][c2] - a[r1][c2] * a[r2][c1]) / det;
        }
    float l[3] = {0, 0, 0};
    const float sign[3] = {-1.f, 1.f, -1.f};
    for (int r = 0; r < 3; ++r) {
        const float len = length3(inv[r]);
        if (!(len > 0.f)) return;
        for (int k = 0; k < 3; ++k) l[k] += sign[r] * inv[r][k] / len;
    }
    const float len = length3(l);
    if (!(len > 0.f)) return;
    for (int k = 0; k < 3; ++k) light[k] = l[k] / len;
}

// One 8-bit single-coverage sequence across the frame (spec 02 § Single coverage).
struct StencilSequence {
    ID3D11DeviceContext *ctx;
    ID3D11DepthStencilView *dsv;
    uint32_t ref;
    uint32_t next() {
        if (ref == 255) {
            ctx->ClearDepthStencilView(dsv, D3D11_CLEAR_STENCIL, 1.f, 0);
            ref = 0;
        }
        return ++ref;
    }
};

// Pass steps 2, 2b and 4 over the stroke stream, in packet order. A run is a
// contiguous slice with one layer and one state; a new layer starts at
// newLayer, at the step's first segment, and between a core and its chevrons.
enum StrokeStep { kOpaqueCores, kOpaqueChevrons, kBlendedStrokes };
void draw_strokes(ID3D11DeviceContext *ctx, const PendingFrame &f, StrokeStep step, StencilSequence &stencil) {
    const Pipelines &p = s.pipes;
    uint32_t start = 0, count = 0, ref = 0;
    bool runOverlay = false, first = true;
    auto flush = [&] {
        if (!count) return;
        ID3D11DepthStencilState *dss = step == kOpaqueCores ? p.core : runOverlay ? p.overlay : p.single;
        ctx->OMSetDepthStencilState(dss, ref);
        ctx->OMSetBlendState(step == kOpaqueCores ? p.opaque : p.premultiplied, nullptr, 0xffffffffu);
        ctx->DrawInstanced(kStrokeVertices, count, 0, start);
        count = 0;
    };
    const uint32_t n = f.header->strokeSegs;
    for (uint32_t i = 0; i < n; ++i) {
        const uint8_t flags = f.strokes[i].flags;
        const bool opaque = flags & D3_STROKE_OPAQUE, overlay = flags & D3_STROKE_OVERLAY;
        const bool wanted = step == kOpaqueCores ? opaque && !overlay
                          : step == kOpaqueChevrons ? opaque && overlay : !opaque;
        if (!wanted) {
            flush();
            continue;
        }
        const bool advance = first || (flags & D3_STROKE_NEW_LAYER) || overlay != runOverlay;
        if (advance || !count) flush();
        if (advance) ref = stencil.next();
        if (advance && step == kBlendedStrokes && (flags & D3_STROKE_NEW_LAYER)) {
            // The halo of an opaque core never covers it: its core is replayed into the stencil only, with
            // this layer's ref, where the replay meets the core's own depth; the halo's single coverage
            // (stencil != ref) then skips those samples. One ref for both draws: no wrap clear between.
            const uint32_t end = layer_end(f.strokes, n, i), core = halo_core(f.strokes, n, i, end);
            if (core < n) {
                ctx->OMSetDepthStencilState(p.coreMask, ref);
                ctx->OMSetBlendState(p.noColour, nullptr, 0xffffffffu);
                ctx->DrawInstanced(kStrokeVertices, end - i, 0, core);
            }
        }
        if (!count) start = i;
        ++count;
        runOverlay = overlay;
        first = false;
    }
    flush();
}

// Steps 1-4, resolve and composite. Context state is saved by the caller.
// worldOn: the packet has world records and the scene-depth view is valid and in band.
int32_t draw_frame(const PassInput &in, const PendingFrame *claimed, const D3PacketHeader *header,
                   ID3D11RenderTargetView *backRtv, int mode, uint32_t width, uint32_t height, bool worldOn) {
    ID3D11Device *device = in.device;
    ID3D11DeviceContext *ctx = in.ctx;
    const PendingFrame &f = *claimed;  // the synthetic frame's sections are null; its counts are zero
    const D3PacketHeader &h = *header;
    Pipelines &p = s.pipes;
    const SceneDepth &scene = s.scene;
    // The world test's mapping constants (spec 02 § The depth test): reversed-Z
    // with the packet's finite planes, z = A / (d·B + C), plus the two slack terms.
    // The MS scene-depth variant must match the texture's sample count exactly
    // (D3D11 binds nothing on a mismatch); counts outside {2,4,8} use the 1x
    // shaders, which pass_draw pairs with worldOn = false (records skipped).
    const int ms = ms_index(scene.desc.SampleDesc.Count);
    const bool msScene = ms >= 0;

    FrameConstants frame{};
    std::memcpy(frame.viewProj, h.viewProj, sizeof(frame.viewProj));
    std::memcpy(frame.viewport, h.viewport, sizeof(frame.viewport));
    frame.depthMap[0] = h.nearZ;
    frame.depthMap[1] = h.farZ / (h.farZ - h.nearZ);
    frame.depthMap[2] = h.pxScale;
    frame.depthMap[3] = h.farZ;
    bool ccw = false;
    camera_frame(h.viewProj, frame.lightDir, ccw);
    frame.params[0] = mode == 1 ? 1.f : 0.f;
    frame.worldMap[0] = float(scene.desc.Width);
    frame.worldMap[1] = float(scene.desc.Height);
    frame.worldMap[2] = worldOn ? 1.f : 0.f;  // 0: world records are discarded (never x-ray)
    frame.worldMap[3] = h.worldSlackPerM;
    frame.worldLin[0] = h.nearZ * h.farZ;
    frame.worldLin[1] = h.farZ - h.nearZ;
    frame.worldLin[2] = h.nearZ;
    frame.worldLin[3] = h.worldSlackM;
    D3D11_MAPPED_SUBRESOURCE map{};
    HRESULT hr = ctx->Map(p.frame, 0, D3D11_MAP_WRITE_DISCARD, 0, &map);
    if (FAILED(hr) || !map.pData) return step_failure("Map frame constants", FAILED(hr) ? hr : E_POINTER);
    std::memcpy(map.pData, &frame, sizeof(frame));
    ctx->Unmap(p.frame, 0);

    // Our pipeline only: no GS/HS/DS, no class instances, one vertex stream.
    ctx->GSSetShader(nullptr, nullptr, 0);
    ctx->HSSetShader(nullptr, nullptr, 0);
    ctx->DSSetShader(nullptr, nullptr, 0);
    ctx->VSSetConstantBuffers(0, 1, &p.frame);
    ctx->PSSetConstantBuffers(0, 1, &p.frame);
    ctx->IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    ID3D11ShaderResourceView *noViews[2] = {nullptr, nullptr};
    ctx->PSSetShaderResources(0, 2, noViews);

#ifdef DRAW3D_DEBUG_TEXTURES
    // The sample copy/map (spec 09 § sample) runs before the pass's own targets, so its MS readback draw
    // never disturbs them; it leaves t0 unbound again.
    const int dbgVar = debug_variant();
    DebugPassObjects dbgPass{p.compositeVs, p.sampleLoad[dbgVar > 0 ? dbgVar : 1], p.noCull, p.opaque, p.off};
    debug_readback(device, ctx, dbgPass);
#endif
    Overlay &o = s.overlay;
    ctx->OMSetRenderTargets(1, &o.rtv, o.dsv);
    // The scene depth rides PS slot t0 (the composite rebinds t0 later); bound
    // only while world records draw, and only after the pass's own targets are
    // set, so the scene depth is never bound for output while it is read
    // (spec 02 § Pass order, § Finding the scene depth).
    if (worldOn) ctx->PSSetShaderResources(0, 1, &scene.srv);

#ifdef DRAW3D_DEBUG_TEXTURES
    // The debug view rides PS t2 with its own constants at b1 (spec 09 § Its own slots), bound only after
    // the pass's own targets, like the scene depth.
    debug_bind(ctx, width, height, h.nearZ, h.farZ, h.worldSlackM, h.worldSlackPerM);
    const bool dbgOcc = debug_occlude_on();
#else
    constexpr bool dbgOcc = false;
#endif
    const float clear[4] = {0.f, 0.f, 0.f, 0.f};
    ctx->ClearRenderTargetView(o.rtv, clear);
    ctx->ClearDepthStencilView(o.dsv, D3D11_CLEAR_DEPTH | D3D11_CLEAR_STENCIL, 1.f, 0);
    D3D11_VIEWPORT viewport{h.viewport[0], h.viewport[1], h.viewport[2], h.viewport[3], 0.f, 1.f};
    ctx->RSSetViewports(1, &viewport);
    StencilSequence stencil{ctx, o.dsv, 0};

    // 1. Solid batch: LESS + write, opaque.
    int32_t rc = upload(device, ctx, s.solid, f.solid, h.solidVerts * sizeof(D3SolidVertex), D3D11_BIND_VERTEX_BUFFER,
                        false, kUploadSolid, "solid vertices");
    if (rc) return rc;
    if (h.solidVerts) {
        const UINT stride = sizeof(D3SolidVertex), offset = 0;
        ctx->IASetInputLayout(p.solidLayout);
        ctx->IASetVertexBuffers(0, 1, &s.solid.buffer, &stride, &offset);
        ctx->VSSetShader(p.solidVs, nullptr, 0);
#ifdef DRAW3D_DEBUG_TEXTURES
        ctx->PSSetShader(dbgOcc ? p.occSolid[dbgVar] : msScene ? p.solidMs[ms] : p.solidPs, nullptr, 0);
#else
        ctx->PSSetShader(msScene ? p.solidMs[ms] : p.solidPs, nullptr, 0);
#endif
        ctx->RSSetState(p.cullBack[ccw]);
        ctx->OMSetBlendState(p.opaque, nullptr, 0xffffffffu);
        ctx->OMSetDepthStencilState(p.solid, 0);
        ctx->Draw(h.solidVerts, 0);
    }

    // 2 and 2b. Opaque stroke cores (LESS + write), then their chevrons (LESS_EQUAL).
    rc = upload(device, ctx, s.strokes, f.strokes, h.strokeSegs * sizeof(D3StrokeSeg), D3D11_BIND_VERTEX_BUFFER, false,
                kUploadStrokes, "stroke segments");
    if (!rc)
        rc = upload(device, ctx, s.dashes, f.dashes, h.dashStyles * sizeof(D3DashStyle), D3D11_BIND_SHADER_RESOURCE,
                    true, kUploadDashes, "dash styles");
    if (rc) return rc;
    auto bind_strokes = [&] {
        const UINT stride = sizeof(D3StrokeSeg), offset = 0;
        ctx->IASetInputLayout(p.strokeLayout);
        ctx->IASetVertexBuffers(0, 1, &s.strokes.buffer, &stride, &offset);
        ctx->VSSetShader(p.strokeVs, nullptr, 0);
#ifdef DRAW3D_DEBUG_TEXTURES
        ctx->PSSetShader(dbgOcc ? p.occStroke[dbgVar] : msScene ? p.strokeMs[ms] : p.strokePs, nullptr, 0);
#else
        ctx->PSSetShader(msScene ? p.strokeMs[ms] : p.strokePs, nullptr, 0);
#endif
        ID3D11ShaderResourceView *dashes = h.dashStyles ? s.dashes.srv : nullptr;
        ctx->PSSetShaderResources(1, 1, &dashes);
        ctx->RSSetState(p.noCull);
    };
    if (h.strokeSegs) {
        bind_strokes();
        draw_strokes(ctx, f, kOpaqueCores, stencil);
        draw_strokes(ctx, f, kOpaqueChevrons, stencil);
    }

    // 3. Translucent ranges, already sorted back to front.
    rc = upload(device, ctx, s.translucent, f.translucent, h.translucentVerts * sizeof(D3TranslucentVertex),
                D3D11_BIND_VERTEX_BUFFER, false, kUploadTranslucent, "translucent vertices");
    if (rc) return rc;
    if (h.translucentRanges) {
        const UINT stride = sizeof(D3TranslucentVertex), offset = 0;
        ctx->IASetInputLayout(p.translucentLayout);
        ctx->IASetVertexBuffers(0, 1, &s.translucent.buffer, &stride, &offset);
        ctx->VSSetShader(p.translucentVs, nullptr, 0);
        // A world range draws with the scene-depth-testing shader (1x or MS); an
        // overlay range with the plain one (spec 02 § World layer).
        ID3D11PixelShader *lastPs = nullptr;
        ctx->OMSetBlendState(p.premultiplied, nullptr, 0xffffffffu);
        for (uint32_t i = 0; i < h.translucentRanges; ++i) {
            const D3TranslucentRange &r = f.ranges[i];
            if (!r.vertexCount) continue;
#ifdef DRAW3D_DEBUG_TEXTURES
            ID3D11PixelShader *ps = dbgOcc
                ? ((r.flags & D3_RANGE_WORLD) && !worldOn
                       // M2: occlude replaces the depth test, never the never-x-ray gate — a world range
                       // with no valid scene depth draws with the plain world twin, whose worldMap.z check
                       // discards it, while overlay ranges keep the occlude test against the held texture.
                       ? (msScene ? p.translucentWorldMs[ms] : p.translucentPsWorld)
                       : p.occTrans[dbgVar])
                : !(r.flags & D3_RANGE_WORLD) ? p.translucentPs
                : msScene ? p.translucentWorldMs[ms] : p.translucentPsWorld;
#else
            ID3D11PixelShader *ps = !(r.flags & D3_RANGE_WORLD) ? p.translucentPs
                : msScene ? p.translucentWorldMs[ms] : p.translucentPsWorld;
#endif
            if (ps != lastPs) ctx->PSSetShader(ps, nullptr, 0), lastPs = ps;
            ctx->RSSetState(r.flags & D3_RANGE_CULL_FRONT ? p.cullFront[ccw] : p.cullBack[ccw]);
            if (r.flags & D3_RANGE_SINGLE_COVERAGE) ctx->OMSetDepthStencilState(p.single, stencil.next());
            else ctx->OMSetDepthStencilState(p.blended, 0);
            ctx->Draw(r.vertexCount, r.firstVertex);
        }
    }

    // 4. Halos, translucent cores and their chevrons, in packet order.
    if (h.strokeSegs) {
        bind_strokes();
        draw_strokes(ctx, f, kBlendedStrokes, stencil);
    }

    // Resolve, then composite onto the backbuffer with no depth-stencil view.
    ID3D11RenderTargetView *none = nullptr;
    ctx->OMSetRenderTargets(1, &none, nullptr);
    if (o.msaa > 1) ctx->ResolveSubresource(o.resolved, 0, o.colour, 0, DXGI_FORMAT_R16G16B16A16_FLOAT);
    ctx->OMSetRenderTargets(1, &backRtv, nullptr);
    D3D11_VIEWPORT full{0.f, 0.f, float(width), float(height), 0.f, 1.f};
    ctx->RSSetViewports(1, &full);
    ctx->IASetInputLayout(nullptr);
    ctx->VSSetShader(p.compositeVs, nullptr, 0);
#ifdef DRAW3D_DEBUG_TEXTURES
    // The DEV composite variant replaces the game image with the held depth and composites the marks on
    // top (spec 09 § show, depth-fullscreen).
    ctx->PSSetShader(debug_fullscreen_on() ? p.compositeDbg[dbgVar] : p.compositePs, nullptr, 0);
#else
    ctx->PSSetShader(p.compositePs, nullptr, 0);
#endif
    ctx->PSSetShaderResources(0, 1, &o.srv);
    ctx->RSSetState(p.noCull);
    ctx->OMSetBlendState(p.composite, nullptr, 0xffffffffu);
    ctx->OMSetDepthStencilState(p.off, 0);
    ctx->Draw(3, 0);
#ifdef DRAW3D_DEBUG_TEXTURES
    // The insets draw after the composite, before the state restore: their own viewport and scissor, no
    // blend, writing only the backbuffer rect (spec 09 § show, insets).
    if (debug_inset_on())
        debug_after_composite(ctx, p.compositeVs,
                              debug_inset_depth() ? p.insetDepth[dbgVar] : p.insetColour[dbgVar], p.debugScissor);
#endif
    return D3_OK;
}

// Output-merger UAVs and predication: the copied saver does not cover them,
// and binding render targets can unbind a pixel-shader UAV.
struct ExtraState {
    Com<ID3D11UnorderedAccessView> uav[D3D11_PS_CS_UAV_REGISTER_COUNT];
    Com<ID3D11Predicate> predicate;
    BOOL predicateValue = FALSE;
    void capture(ID3D11DeviceContext *ctx) {
        ID3D11UnorderedAccessView *views[D3D11_PS_CS_UAV_REGISTER_COUNT] = {};
        ctx->OMGetRenderTargetsAndUnorderedAccessViews(0, nullptr, nullptr, 0, D3D11_PS_CS_UAV_REGISTER_COUNT, views);
        for (UINT i = 0; i < D3D11_PS_CS_UAV_REGISTER_COUNT; ++i) uav[i].reset(views[i]);
        ctx->GetPredication(predicate.put(), &predicateValue);
        if (predicate) ctx->SetPredication(nullptr, FALSE);
    }
    // After the saver restored the eight render-target slots.
    void restore(ID3D11DeviceContext *ctx, MeshSavedState &saved) {
        if (predicate) ctx->SetPredication(predicate.get(), predicateValue);
        UINT first = D3D11_PS_CS_UAV_REGISTER_COUNT;
        for (UINT i = 0; i < D3D11_PS_CS_UAV_REGISTER_COUNT && first == D3D11_PS_CS_UAV_REGISTER_COUNT; ++i)
            if (uav[i]) first = i;
        if (first == D3D11_PS_CS_UAV_REGISTER_COUNT) return;
        UINT rtvs = 0;
        for (UINT i = 0; i < saved.rtv.capacity(); ++i)
            if (saved.rtv[i]) rtvs = i + 1;
        if (rtvs > first) rtvs = first;
        ID3D11UnorderedAccessView *views[D3D11_PS_CS_UAV_REGISTER_COUNT] = {};
        UINT keep[D3D11_PS_CS_UAV_REGISTER_COUNT];
        for (UINT i = 0; i < D3D11_PS_CS_UAV_REGISTER_COUNT; ++i) views[i] = uav[i].get(), keep[i] = ~0u;
        ctx->OMSetRenderTargetsAndUnorderedAccessViews(rtvs, saved.rtv.items, saved.dsv.get(), first,
                                                       D3D11_PS_CS_UAV_REGISTER_COUNT - first, views + first, keep);
    }
};
}  // namespace

void pass_adopt(OverlayTargets &overlay, PipelinesOwner &pipelines) {
    pass_release();
    s.overlay.colour = overlay.colour.take();
    s.overlay.depth = overlay.depth.take();
    s.overlay.rtv = overlay.rtv.take();
    s.overlay.dsv = overlay.dsv.take();
    s.overlay.msaa = overlay.msaa;
    s.overlay.width = overlay.width;
    s.overlay.height = overlay.height;
    s.pipes = pipelines.take();
}

void pass_release() {
#ifdef DRAW3D_DEBUG_TEXTURES
    debug_release();
#endif
    release_scene_depth(s.scene);
    release_overlay(s.overlay);
    pipelines_release(s.pipes);
    release_stream(s.solid), release_stream(s.translucent), release_stream(s.strokes), release_stream(s.dashes);
}

int32_t pass_draw(const PassInput &in, const PendingFrame *claimed, D3Stats &stats, bool &composited) {
    composited = false;
#ifdef DRAW3D_DEBUG_TEXTURES
    // The DEV exception's empty frame (spec 09 § show): a preview draws with no packet at all.
    D3PacketHeader synth{};
    PendingFrame synthFrame{};
    const bool previewOn = debug_fullscreen_on() || debug_inset_on();
    if (!claimed && previewOn) {
        synth.magic = D3_PACKET_MAGIC;
        synth.abiVersion = D3_ABI_VERSION;
        synth.viewport[2] = 1e6f;  // passes the gate; replaced by the backbuffer size once known
        synth.nearZ = kSyntheticNear, synth.farZ = kSyntheticFar;
        synth.pxScale = 1.f;
        synth.worldSlackM = 0.10f, synth.worldSlackPerM = 0.002f;
        synthFrame.header = &synth;
        claimed = &synthFrame;
    }
    if (!claimed) return D3_OK;  // nothing to draw and no DEV preview
#else
    if (!claimed) return D3_OK;
#endif
    const D3PacketHeader &h = *claimed->header;
    if (!h.solidVerts && !h.translucentVerts && !h.strokeSegs
#ifdef DRAW3D_DEBUG_TEXTURES
        && !previewOn
#endif
    ) return D3_OK;  // nothing to draw
    if (!(h.viewport[2] >= 1.f) || !(h.viewport[3] >= 1.f))
#ifdef DRAW3D_DEBUG_TEXTURES
        if (!previewOn)
#endif
        return D3_OK;

    // The world layer (spec 02 § World layer): with world records but no valid,
    // in-band view, every world record is skipped for this frame (the shader
    // discards them) and the frame is counted in worldSkipped.
    bool anyWorld = false;
    uint32_t records = 0;
    scan_world(*claimed, anyWorld, records);
    const bool inBand = s.scene.srv && scene_band_ok(s.scene.desc, h.viewport);
    // A scene sample count outside {1, 2, 4, 8} has no shader variant: skip the
    // world records (never x-ray) until a view with a supported count arrives.
    const bool supported = scene_count_supported(s.scene.desc.SampleDesc.Count);
    const bool worldOn = anyWorld && inBand && supported;
    stats.sceneDepthState = s.scene.srv ? (inBand ? D3_SCENE_DEPTH_VALID : D3_SCENE_DEPTH_OUT_OF_BAND)
        : s.scene.failed ? D3_SCENE_DEPTH_REJECTED : D3_SCENE_DEPTH_NONE;
    if (anyWorld && !worldOn) ++stats.worldSkipped;

    // The backbuffer and its view are held only inside this call.
    Com<ID3D11Texture2D> back;
    if (in.target) {
        in.target->AddRef();
        back.reset(in.target);
    } else {
        void *buffer = nullptr;
        const HRESULT hr = in.swapchain->GetBuffer(0, __uuidof(ID3D11Texture2D), &buffer);
        back.reset(static_cast<ID3D11Texture2D *>(buffer));
        if (FAILED(hr) || !back) return step_failure("IDXGISwapChain::GetBuffer", FAILED(hr) ? hr : E_POINTER);
    }
    D3D11_TEXTURE2D_DESC desc{};
    back->GetDesc(&desc);
#ifdef DRAW3D_DEBUG_TEXTURES
    if (claimed->header == &synth) synth.viewport[2] = float(desc.Width), synth.viewport[3] = float(desc.Height);
#endif
    stats.backbufferFormat = desc.Format;
    const int mode = composite_mode(desc.Format);
    if (mode < 0) {
        char reason[32];
        std::snprintf(reason, sizeof(reason), "bad_format:%u", unsigned(desc.Format));
        fail(D3_OK, reason);
        return D3_OK;
    }
    Com<ID3D11RenderTargetView> backRtv;
    HRESULT hr = in.device->CreateRenderTargetView(back.get(), nullptr, backRtv.put());
    if (FAILED(hr) || !backRtv) return step_failure("CreateRenderTargetView backbuffer", FAILED(hr) ? hr : E_POINTER);

    MeshSavedState saved;
    ExtraState extra;
#ifdef DRAW3D_DEBUG_TEXTURES
    debug_begin(in.ctx);  // the game's PS t2, saved across the whole pass (the saver covers t0/t1 only)
#endif
    mesh_capture_state(in.ctx, &saved);
    extra.capture(in.ctx);
    mesh_capture_output_aliases(in.ctx, &saved, backRtv.get(), nullptr);

    int32_t rc = ensure_overlay(in.device, desc.Width, desc.Height, in.requestedMsaa, stats);
    if (!rc) rc = ensure_composite_source(in.device, s.overlay);
    if (!rc) rc = draw_frame(in, claimed, claimed->header, backRtv.get(), mode, desc.Width, desc.Height, worldOn);
    if (rc == D3_OK && worldOn) stats.worldRecordsDrawn += records;
    composited = rc == D3_OK;

    // Unbind the scene depth before the restore (spec 02 § World layer,
    // Unbinding), so the game's own PS t0 comes back exactly as it was.
    ID3D11ShaderResourceView *noScene = nullptr;
    in.ctx->PSSetShaderResources(0, 1, &noScene);
#ifdef DRAW3D_DEBUG_TEXTURES
    debug_unbind(in.ctx);
#endif
    mesh_restore_state(in.ctx, &saved);
    extra.restore(in.ctx, saved);
#ifdef DRAW3D_DEBUG_TEXTURES
    debug_end(in.ctx);
#endif
    return rc;
}

int32_t pass_set_scene_depth(ID3D11Device *device, void *texture, D3Stats &stats) {
    if (texture && s.scene.tex == static_cast<ID3D11Texture2D *>(texture)) return D3_OK;
    release_scene_depth(s.scene);
    if (!texture) {
        s.scene.failed = false;
        stats.sceneDepthState = D3_SCENE_DEPTH_NONE;
        stats.sceneDepthW = stats.sceneDepthH = 0;
        stats.sceneDepthFormat = stats.sceneDepthSamples = 0;
        ++stats.sceneDepthChanges;
        return D3_OK;
    }
    ID3D11Texture2D *tex = nullptr;
    int32_t rc = validate_scene_texture(device, texture, tex);
    if (rc == D3_OK) {
        const D3D11_TEXTURE2D_DESC desc = [&] { D3D11_TEXTURE2D_DESC d{}; tex->GetDesc(&d); return d; }();
        if (!scene_depth_viewable(desc)) {
            tex->Release();
            rc = fail(D3_ERR_BIND, "scene_depth: bad_texture (format, bind flags or array size)");
        } else {
            const DXGI_FORMAT viewFormat = scene_srv_format(desc.Format);
            D3D11_SHADER_RESOURCE_VIEW_DESC v{};
            v.Format = viewFormat;
            ID3D11ShaderResourceView *srv = nullptr;
            HRESULT hr;
            if (desc.SampleDesc.Count > 1) {
                v.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2DMS;
                hr = device->CreateShaderResourceView(tex, &v, &srv);
            } else {
                v.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE2D;
                v.Texture2D.MostDetailedMip = 0;
                v.Texture2D.MipLevels = 1;
                hr = device->CreateShaderResourceView(tex, &v, &srv);
            }
            if (FAILED(hr) || !srv) {
                if (srv) srv->Release();
                tex->Release();
                rc = resource_failure("scene_depth: CreateShaderResourceView", hr);
            } else {
                s.scene.tex = tex;  // the view holds it; this is the cache's own reference
                s.scene.srv = srv;
                s.scene.desc = desc;
                s.scene.failed = false;
                stats.sceneDepthW = desc.Width;
                stats.sceneDepthH = desc.Height;
                stats.sceneDepthFormat = desc.Format;
                stats.sceneDepthSamples = desc.SampleDesc.Count;
                stats.sceneDepthState = D3_SCENE_DEPTH_VALID;
                ++stats.sceneDepthChanges;
                return D3_OK;
            }
        }
    }
    // Any failure clears the cache: world records skip until a good pointer arrives.
    s.scene.failed = true;
    stats.sceneDepthW = stats.sceneDepthH = stats.sceneDepthFormat = stats.sceneDepthSamples = 0;
    stats.sceneDepthState = D3_SCENE_DEPTH_REJECTED;
    ++stats.sceneDepthChanges;
    return rc;
}
}  // namespace draw3d
