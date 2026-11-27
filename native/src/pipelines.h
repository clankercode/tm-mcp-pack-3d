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
    // solid/stroke: layer-aware at 1x (the world test reads the record's layer
    // bit) plus a multisampled-scene twin per supported sample count (2, 4, 8:
    // D3D11 binds an MS SRV only when the shader's Texture2DMS count matches
    // exactly). translucent: a plain overlay shader, a 1x world variant and the
    // same trio of MS world variants, selected per range (spec 02 § World
    // layer: the test runs in every pipeline, before colour output).
    ID3D11PixelShader *solidPs, *solidMs[3];
    ID3D11PixelShader *translucentPs, *translucentPsWorld, *translucentWorldMs[3];
    ID3D11PixelShader *strokePs, *strokeMs[3];
    ID3D11PixelShader *compositePs;
    ID3D11InputLayout *solidLayout, *translucentLayout, *strokeLayout;
    // [frontCounterClockwise]: the front face follows the camera's handedness.
    ID3D11RasterizerState *cullBack[2], *cullFront[2], *noCull;
    ID3D11DepthStencilState *solid;    // LESS, write; stencil off
    ID3D11DepthStencilState *core;     // LESS, write; stencil off (opaque)
    ID3D11DepthStencilState *blended;  // LESS, no write; stencil off
    ID3D11DepthStencilState *single;   // LESS, no write; single coverage
    ID3D11DepthStencilState *overlay;  // LESS_EQUAL, no write; single coverage
    ID3D11DepthStencilState *off;      // the composite, which binds no DSV
    ID3D11DepthStencilState *coreMask; // LESS_EQUAL, no write; stencil ALWAYS → replace (a halo's core replay)
    ID3D11BlendState *opaque, *premultiplied, *composite;
    ID3D11BlendState *noColour;        // write mask 0 (the core replay)
    ID3D11Buffer *frame;               // FrameConstants, dynamic
#ifdef DRAW3D_DEBUG_TEXTURES
    // T18 (spec 09 § Native, its own slots), DEV only: the fullscreen-visualisation composite variant, the
    // two inset shaders and the occlude wrappers of the mark pipelines, one entry per sample count
    // {1, 2, 4, 8} (kDebugSampleCounts); the per-count sample-load shaders (1x reads by copy, index 0
    // unused); and the inset scissor rasterizer. Compiled with the others at bind; never in a release DLL.
    ID3D11PixelShader *compositeDbg[4], *insetDepth[4], *insetColour[4];
    ID3D11PixelShader *occSolid[4], *occTrans[4], *occStroke[4];
    ID3D11PixelShader *sampleLoad[4];
    ID3D11RasterizerState *debugScissor;
#endif
};
struct FrameConstants {
    float viewProj[16];
    float viewport[4];
    float depthMap[4];  // near, far / (far - near), pxScale, far
    float lightDir[4];  // toward the light, world space
    float params[4];    // x: composite encodes sRGB
    float worldMap[4];  // scene-depth w, h; z: the world test is on; w: slack per metre
    float worldLin[4];  // A, B, C, slack base: view depth = A / (d·B + C)
};
static_assert(sizeof(FrameConstants) == 160, "cbuffer Frame");
// Vertices per stroke instance: body quad, start disc, end disc.
constexpr uint32_t kStrokeVertices = 6 + 48 + 48;
// The supported multisampled scene-depth counts, in creation order: D3D11 binds
// an MS SRV only when the shader's Texture2DMS count matches exactly, so one
// variant is compiled per count. 1 uses the 1x shaders; any other count has no
// variant and leaves the world records skipped.
constexpr unsigned kMsCounts[3] = {2, 4, 8};
inline int ms_index(unsigned count) { return count == 2 ? 0 : count == 4 ? 1 : count == 8 ? 2 : -1; }
inline bool scene_count_supported(unsigned count) { return count == 1 || ms_index(count) >= 0; }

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
