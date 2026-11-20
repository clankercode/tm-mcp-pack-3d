#pragma once
// DEV-only HyperZ feasibility probe (built only with -DDRAW3D_DEV_PROBE=ON; the shipped DLL has none of it).
// D3_DevDepthProbe(op, arg, io, bytes):
//   1 set:      arg = the game's ID3D11Texture2D (0 clears); io <- D3DevDepthDesc. Holds a reference and an SRV.
//   2 params:   io -> 8 floats: mode (0 off, 1 occlude, 2 visualise), A, B, C (scene view depth = A / (d*B + C)),
//               far (visualiser), clear value (visualiser), bias metres, bias fraction.
//   3 readback: io -> up to 8 (x, y) uint32 pairs in depth texels; the next draw copies and reads them.
//   4 samples:  io <- D3DevDepthSamples.
#ifdef DRAW3D_DEV_PROBE
#include "internal.h"

namespace draw3d {
struct D3DevDepthDesc {
    uint32_t size, width, height, mips, arraySize, format, samples, quality, usage, bindFlags, cpuFlags, miscFlags;
    uint32_t srvFormat, srvResult, staged;
};
struct D3DevDepthSamples {
    uint32_t size, ready, count, draws;
    struct { uint32_t x, y, rawLo, rawHi; float value; } at[8];
};
int32_t probe_validate_texture(ID3D11Device *device, void *texture, ID3D11Texture2D *&out);  // bind.cpp
int32_t probe_call(ID3D11Device *device, uint32_t op, uint64_t arg, void *io, uint32_t bytes);
const char *probe_source(int program, const char *source);  // the pipeline's source with the probe wrapper
// In the pass: before the first bind (save t2), after our targets are bound (bind b1/t2), before the saver's
// restore (unbind t2) and after it (put the game's t2 back).
void probe_begin(ID3D11DeviceContext *ctx);
void probe_bind(ID3D11DeviceContext *ctx, uint32_t backW, uint32_t backH);
void probe_unbind(ID3D11DeviceContext *ctx);
void probe_end(ID3D11DeviceContext *ctx);
void probe_readback(ID3D11Device *device, ID3D11DeviceContext *ctx);
void probe_release();
}  // namespace draw3d
#endif
