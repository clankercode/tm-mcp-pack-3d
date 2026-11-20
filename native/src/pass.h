#pragma once
#include "internal.h"

// The draw pass (spec 02 § Pass order). It owns every device object a draw
// needs: the overlay targets and pipelines (adopted from D3_Bind) and the
// dynamic buffers (grown on demand), all released with the binding.
// Backbuffer references live only inside one pass_draw.
namespace draw3d {
// Takes the bind-time targets and pipelines; infallible.
void pass_adopt(OverlayTargets &overlay, PipelinesOwner &pipelines);
void pass_release();                       // releases every device object the pass holds

struct PassInput {
    ID3D11Device *device;
    ID3D11DeviceContext *ctx;
    IDXGISwapChain *swapchain;
    ID3D11Texture2D *target;  // test seam: draw here instead of the swapchain's buffer 0
    uint32_t requestedMsaa;
    bool timing;
};
// Draws one claimed frame and composites it. D3_OK also covers the frames that
// draw nothing (empty packet, empty viewport, unlisted backbuffer format, the
// last of which sets LastError to "bad_format:<fmt>"). D3_ERR_RESOURCE for any
// other failed step and D3_ERR_DEVICE_LOST for a removed device; the context
// state is restored and the backbuffer released on every path.
// `composited` is true when the composite ran.
int32_t pass_draw(const PassInput &in, const PendingFrame &frame, D3Stats &stats, bool &composited);
}  // namespace draw3d
