#pragma once
// DEV-only texture debugging (spec 09, ruling R84), built only with -DDRAW3D_DEBUG_TEXTURES=ON (the DEV
// staging build; the release DLL has none of it and its oracle does not list the export).
// D3_DebugTexture(op, arg, io, bytes):
//   1 describe: arg = ID3D11Texture2D*  io <- D3DebugDesc. Validate, GetDesc, release; holds nothing.
//   2 hold:     arg = ID3D11Texture2D*  io <- D3DebugDesc. Validate, AddRef, create the debug SRV and the
//               per-hold objects (constants, sample points, staging). arg 0 releases everything held.
//   3 preview:  io -> D3DebugPreview; the pass draws it from the next draw on.
//   4 request:  io -> {count, sampleIndex, x/y[8]} uint32; the next draw copies the texels, a later one maps.
//   5 samples:  io <- D3DebugSamples.
// The held texture is only ever an SRV source and a CopySubresourceRegion source: never an RTV, DSV or
// UAV, never cleared, mapped or updated (spec 09 § Native, never-write rule).
#ifdef DRAW3D_DEBUG_TEXTURES
#include "internal.h"

// core.cpp's export, declared at global scope for the hosts that link the image sources directly (the
// DLL's own definition carries the dllexport).
extern "C" int32_t __cdecl D3_DebugTexture(uint32_t op, uint64_t arg, void *io, uint32_t bytes);

namespace draw3d {
// Size-prefixed like D3Stats (the probe's D3DevDepthDesc; `staged` dropped).
struct D3DebugDesc {
    uint32_t size, width, height, mips, arraySize, format, samples, quality, usage, bindFlags, cpuFlags,
        miscFlags, srvFormat, srvResult;
};
struct D3DebugPreview {
    uint32_t size, mode, occlude, flags;  // mode: 0 off, 1 depth-fullscreen, 2 depth-inset, 3 color-inset
    float rect[4];                        // x0, y0, x1, y1 normalised backbuffer coordinates
    float range[2];                       // depth-inset metres / color-inset linear values
    float planes[2];                      // near, far linearisation override; (0, 0) = the packet's
    float contourM, maxRangeM;
};
struct D3DebugSamples {
    uint32_t size, ready, count, frame;
    struct {
        uint32_t x, y, rawLo, rawHi;
        float value;
    } at[8];
};
// The sample-count ladder the DEV shaders are compiled for (index 0 is 1x; kMsCounts serves 2, 4, 8).
constexpr unsigned kDebugSampleCounts[4] = {1, 2, 4, 8};
inline int debug_sample_variant(unsigned count) {
    for (int i = 0; i < 4; ++i)
        if (kDebugSampleCounts[i] == count) return i;
    return -1;
}

// The export body (core.cpp): owner thread and bound state are checked there. The context uploads the
// MS sample draw's point constants at op 4 (a CPU copy; no allocation).
int32_t debug_call(ID3D11Device *device, ID3D11DeviceContext *ctx, uint32_t op, uint64_t arg, void *io, uint32_t bytes);

// Shader sources for pipelines.cpp: the occlude wrapper around a mark program's ps_main (program 0 solid,
// 1 translucent, 2 stroke), and the self-contained composite/inset/sample shaders (common.hlsl included).
const char *debug_occlude_source(int program, unsigned count);
const char *debug_composite_source(unsigned count);
const char *debug_inset_source(bool depth, unsigned count);
const char *debug_sample_source(unsigned count);

// Pass hooks (spec 09 § Native, its own slots; the pass calls these under DRAW3D_DEBUG_TEXTURES).
bool debug_fullscreen_on();    // mode 1 with a live view
bool debug_inset_on();         // mode 2 or 3 with a live view
bool debug_inset_depth();      // mode 2 (false: mode 3, colour)
bool debug_occlude_on();       // the occlude flag with a live view
int debug_variant();           // the held texture's sample-count variant, 0 when nothing held
// The pass-owned states the multisampled sample readback reuses (its own draw, spec 09 § sample).
struct DebugPassObjects {
    ID3D11VertexShader *quadVs;    // the composite's fullscreen triangle
    ID3D11PixelShader *samplePs;   // sampleLoad[variant]
    ID3D11RasterizerState *noCull;
    ID3D11BlendState *opaque;
    ID3D11DepthStencilState *off;
};
void debug_begin(ID3D11DeviceContext *ctx);  // the game's PS t2, before the pass's first bind
void debug_readback(ID3D11Device *device, ID3D11DeviceContext *ctx, const DebugPassObjects &pass);  // copy, map
void debug_bind(ID3D11DeviceContext *ctx, uint32_t backW, uint32_t backH, float nearZ, float farZ,
                float slackM, float slackPerM);  // constants b1 + debug SRV t2, after the pass's own targets
void debug_after_composite(ID3D11DeviceContext *ctx, ID3D11VertexShader *vs, ID3D11PixelShader *inset,
                           ID3D11RasterizerState *scissor);  // the inset draws, before the state restore
void debug_unbind(ID3D11DeviceContext *ctx);
void debug_end(ID3D11DeviceContext *ctx);  // the game's PS t2 back, after the saver's restore
void debug_release();                      // every held reference and debug object
}
#endif
