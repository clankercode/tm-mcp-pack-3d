#pragma once
#include <d3d11.h>
#include <stdint.h>

// The four pipelines of spec 02 § Pipelines, created together by D3_Bind
// (spec 03: a bind that cannot build them holds nothing) and released with
// the binding. Raw pointers in a zero-initialised struct, so nothing runs at
// image load or unload.
namespace draw3d {
struct Pipelines {
    ID3D11VertexShader *solidVs, *translucentVs, *strokeVs, *compositeVs;
    ID3D11PixelShader *solidPs, *translucentPs, *strokePs, *compositePs;
    ID3D11InputLayout *solidLayout, *translucentLayout, *strokeLayout;
    // [frontCounterClockwise]: the front face follows the camera's handedness.
    ID3D11RasterizerState *cullBack[2], *cullFront[2], *noCull;
    ID3D11DepthStencilState *solid;    // LESS, write; stencil off
    ID3D11DepthStencilState *core;     // LESS, write; single coverage
    ID3D11DepthStencilState *blended;  // LESS, no write; stencil off
    ID3D11DepthStencilState *single;   // LESS, no write; single coverage
    ID3D11DepthStencilState *overlay;  // LESS_EQUAL, no write; single coverage
    ID3D11DepthStencilState *off;      // the composite, which binds no DSV
    ID3D11BlendState *opaque, *premultiplied, *composite;
    ID3D11Buffer *frame;               // FrameConstants, dynamic
};
struct FrameConstants {
    float viewProj[16];
    float viewport[4];
    float depthMap[4];  // near, far / (far - near), pxScale, far
    float lightDir[4];  // toward the light, world space
    float params[4];    // x: composite encodes sRGB
};
static_assert(sizeof(FrameConstants) == 128, "cbuffer Frame");
// Vertices per stroke instance: body quad, start disc, end disc.
constexpr uint32_t kStrokeVertices = 6 + 48 + 48;

// All or nothing: on failure, LastError names the step and `out` is empty.
int32_t pipelines_create(ID3D11Device *device, Pipelines &out);
void pipelines_release(Pipelines &p);
// Scoped owner for a binding that is still being prepared.
struct PipelinesOwner {
    Pipelines p{};
    ~PipelinesOwner() { pipelines_release(p); }
    Pipelines take() { const Pipelines out = p; p = Pipelines{}; return out; }
};
}  // namespace draw3d
