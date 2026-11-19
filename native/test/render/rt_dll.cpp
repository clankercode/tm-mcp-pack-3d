// The shipped DLL (no test seams), drawing into the swapchain's real buffer 0
// through D3_DrawNow, with the backbuffer reference released by the end of
// the call.
#include "render_harness.h"

namespace rt {
namespace {
const char *dllPath;

void dll_draws_into_swapchain_buffer() {
    test::Api api;
    REQUIRE_VOID(api.open(dllPath));
    uint64_t t = 0;
    CHECKF(api.Bind(dev, ctx, swap, 0, &t) == D3_OK, "shipped DLL binds: %s", api.LastError());
    ID3D11Texture2D *back = nullptr;
    REQUIRE_VOID(SUCCEEDED(swap->GetBuffer(0, __uuidof(ID3D11Texture2D), reinterpret_cast<void **>(&back))));
    ID3D11RenderTargetView *rtv = nullptr;
    dev->CreateRenderTargetView(back, nullptr, &rtv);
    const float grey[4] = {0.25f, 0.25f, 0.25f, 1.f};
    ctx->ClearRenderTargetView(rtv, grey);
    rtv->Release();
    back->AddRef();
    const ULONG refsBefore = back->Release();

    Packet p;
    const uint8_t green[3] = {10, 200, 30};
    p.solid_rect(32, 32, 96, 96, 10.f, green);
    const auto bytes = p.bytes(1);
    CHECKF(api.SubmitFrame(bytes.data(), uint32_t(bytes.size()), t) == D3_OK, "submit: %s", api.LastError());
    CHECKF(api.DrawNow(t) == D3_OK, "DrawNow: %s", api.LastError());
    back->AddRef();
    const ULONG refsAfter = back->Release();
    CHECKF(refsAfter == refsBefore, "backbuffer references released by the end of DrawNow: %lu -> %lu",
           refsBefore, refsAfter);
    Target out;
    REQUIRE_VOID(read_texture(back, out));
    EXPECT_RGB(out, 64, 64, srgb_encode(10 / 255.f), srgb_encode(200 / 255.f), srgb_encode(30 / 255.f), 1,
               "shipped DLL composite into buffer 0");
    expect_channel(out, 8, 8, 0, 0.25f, 1, __LINE__, "outside the box unchanged");
    const D3Stats s = api.stats();
    CHECKF(s.framesDrawn == 1 && s.drawOpportunities == 1 && s.backbufferFormat == DXGI_FORMAT_R8G8B8A8_UNORM,
           "stats: drawn %u opportunities %u format %u", s.framesDrawn, s.drawOpportunities, s.backbufferFormat);
    CHECKF(api.DrawNow(t) == D3_OK && api.stats().missedOpportunities == 1, "second DrawNow is a miss");
    back->Release();
    dev->AddRef();
    const ULONG devBefore = dev->Release();
    CHECKF(api.Detach(t) == D3_OK, "detach");
    dev->AddRef();
    const ULONG devAfter = dev->Release();
    CHECKF(devAfter + 1 == devBefore || devAfter < devBefore, "detach releases the device reference: %lu -> %lu",
           devBefore, devAfter);
}
}  // namespace

void run_dll_tests(const char *path) {
    dllPath = path;
    test::run("dll_draws_into_swapchain_buffer", dll_draws_into_swapchain_buffer);
}
}  // namespace rt
