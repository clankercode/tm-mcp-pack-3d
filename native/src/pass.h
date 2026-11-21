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
// `composited` is true when the composite ran. `frame` is null only in a
// DRAW3D_DEBUG_TEXTURES build, for the pass order's DEV exception: a preview on
// draws (without marks) from a synthetic empty frame (spec 09 § show).
int32_t pass_draw(const PassInput &in, const PendingFrame *frame, D3Stats &stats, bool &composited);

// T17 (spec 02 § World layer, spec 03 § D3_SetSceneDepth): cache a view of the
// game's scene depth. A pointer equal to the cached one returns at once; a new
// one runs the structural and identity checks, GetDesc and view creation, and
// releases the old view. `texture` null clears. Fails D3_ERR_BIND ("scene_depth:
// <detail>") on any check, D3_ERR_RESOURCE on view creation; either clears the
// cache so world records are skipped until a good pointer arrives.
int32_t pass_set_scene_depth(ID3D11Device *device, void *texture, D3Stats &stats);
}  // namespace draw3d
