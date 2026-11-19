#pragma once
#include <d3d11.h>
#include <stdint.h>

namespace draw3d {
// The per-frame uploads, in pass order (named so a seam can target one).
enum Upload : uint32_t { kUploadNone = 0, kUploadSolid, kUploadStrokes, kUploadDashes, kUploadTranslucent };

// Test-only forcing seams for the render suite (spec 08 G2). They exist only
// when the image sources are linked into the render test host with
// DRAW3D_TEST_SEAMS; the shipped DLL is built without them.
#ifdef DRAW3D_TEST_SEAMS
struct TestSeams {
    bool failPipelines;       // pipeline creation fails, as if CreatePixelShader had
    uint32_t tooSmallBuffer;  // this upload finds its buffer too small and cannot grow it
    uint32_t loseDevice;      // this upload's Map reports DXGI_ERROR_DEVICE_REMOVED
    bool failCompositeView;   // the next composite-source SRV creation fails (once)
    uint32_t compiles;        // D3DCompile calls made by the image (counted from 1)
    uint32_t failCompileAt;   // the compile whose `compiles` count equals this fails (0: never)
};
extern TestSeams test_seams;
// D3_DrawNow, drawing into `target` instead of the swapchain's buffer 0.
int32_t test_draw_to(uint64_t token, ID3D11Texture2D *target);
#endif
}  // namespace draw3d
