#include <d3d11.h>
#include "harness.h"

int main(int argc, char **argv) {
    using namespace test;
    const bool invalidSwapchain = argc == 3 && std::strcmp(argv[2], "--invalid-swapchain") == 0;
    REQUIRE(argc == 2 || invalidSwapchain);
    Api api;
    REQUIRE(api.open(argv[1]));
    WNDCLASSA wc{};
    wc.lpfnWndProc = DefWindowProcA;
    wc.hInstance = GetModuleHandleA(nullptr);
    wc.lpszClassName = "Draw3DRealDevice";
    REQUIRE(RegisterClassA(&wc));
    const HWND window = CreateWindowA(wc.lpszClassName, "hidden Draw3D test", WS_OVERLAPPEDWINDOW,
                                      0, 0, 64, 64, nullptr, nullptr, wc.hInstance, nullptr);
    REQUIRE(window);
    DXGI_SWAP_CHAIN_DESC sd{};
    sd.BufferDesc.Width = 64;
    sd.BufferDesc.Height = 64;
    sd.BufferDesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    sd.SampleDesc.Count = 1;
    sd.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    sd.BufferCount = 1;
    sd.OutputWindow = window;
    sd.Windowed = TRUE;
    sd.SwapEffect = DXGI_SWAP_EFFECT_DISCARD;
    // Exercise the no-swapchain result while still probing a real Wine device.
    if (invalidSwapchain) sd.OutputWindow = nullptr;
    const struct { D3D_DRIVER_TYPE type; const char *name; } drivers[] = {
        {D3D_DRIVER_TYPE_WARP, "WARP"}, {D3D_DRIVER_TYPE_HARDWARE, "HARDWARE"}};
    ID3D11Device *dev = nullptr;
    ID3D11DeviceContext *ctx = nullptr;
    IDXGISwapChain *sc = nullptr;
    for (const auto &d : drivers) {
        const HRESULT hr = D3D11CreateDeviceAndSwapChain(nullptr, d.type, nullptr, 0, nullptr, 0,
            D3D11_SDK_VERSION, &sd, &sc, &dev, nullptr, &ctx);
        std::printf("D3D11CreateDeviceAndSwapChain %s: 0x%08lx\n", d.name, static_cast<unsigned long>(hr));
        if (SUCCEEDED(hr)) break;
    }
    if (!sc) {
        bool hasDevice = false;
        for (const auto &d : drivers) {
            ID3D11Device *probe = nullptr;
            const HRESULT hr = D3D11CreateDevice(nullptr, d.type, nullptr, 0, nullptr, 0,
                D3D11_SDK_VERSION, &probe, nullptr, nullptr);
            std::printf("D3D11CreateDevice %s: 0x%08lx\n", d.name, static_cast<unsigned long>(hr));
            if (probe) probe->Release();
            hasDevice |= SUCCEEDED(hr);
        }
        DestroyWindow(window);
        std::puts(hasDevice ? "SKIP: no D3D11 swapchain under Wine" : "BLOCKED: no D3D11 device under Wine");
        return hasDevice ? 77 : 1;
    }
    dev->AddRef();
    const ULONG before = dev->Release();
    uint64_t token = 0;
    const int rc = api.Bind(dev, ctx, sc, 0, &token);
    if (rc) std::fprintf(stderr, "D3_Bind real device: %d (%s)\n", rc, api.LastError());
    CHECK(rc == D3_OK && token);
    auto binding = api.binding();
    CHECK(binding.state == D3_BOUND && binding.token == token);
    CHECK(binding.device == reinterpret_cast<uint64_t>(dev));
    CHECK(binding.ctx == reinterpret_cast<uint64_t>(ctx));
    CHECK(binding.swapchain == reinterpret_cast<uint64_t>(sc));
    const auto stats = api.stats();
    CHECK(stats.overlayW == 64 && stats.overlayH == 64);
    CHECK(api.Detach(token) == D3_OK);
    CHECK(api.binding().state == D3_IDLE);
    dev->AddRef();
    const ULONG after = dev->Release();
    std::printf("Device refcount before bind=%lu after detach=%lu\n", before, after);
    CHECK(before == after);
    sc->Release();
    ctx->Release();
    dev->Release();
    DestroyWindow(window);
    return report();
}
