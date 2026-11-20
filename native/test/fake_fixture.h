#pragma once
// fake_device.h must pick the C spelling of the SDK before harness.h.
#include "fake_device.h"
#include "harness.h"
#include <cstdlib>

namespace test {
struct Fixture {
    using Vtable = void *(*)(unsigned);
    HMODULE d3d, dxgi;
    Vtable d3dTable, dxgiTable;
    Fixture(const char *d3dPath, const char *dxgiPath)
        : d3d(load(d3dPath)), dxgi(load(dxgiPath)),
          d3dTable(resolve(d3d)), dxgiTable(resolve(dxgi)) {
        if (!d3dTable || !dxgiTable || d3d == dxgi) std::exit(2);
    }
    ~Fixture() { FreeLibrary(dxgi); FreeLibrary(d3d); }
    static Vtable resolve(HMODULE mod) {
        return mod ? reinterpret_cast<Vtable>(GetProcAddress(mod, "fake_vtable")) : nullptr;
    }
    Fake make() const {
        return Fake(static_cast<ID3D11DeviceVtbl *>(d3dTable(0)),
                    static_cast<ID3D11DeviceContextVtbl *>(d3dTable(1)),
                    static_cast<IDXGISwapChainVtbl *>(dxgiTable(2)),
                    static_cast<ID3D11Texture2DVtbl *>(d3dTable(3)),
                    static_cast<ID3D11RenderTargetViewVtbl *>(d3dTable(4)),
                    static_cast<ID3D11DepthStencilViewVtbl *>(d3dTable(5)),
                    static_cast<IUnknownVtbl *>(d3dTable(6)));
    }
};
inline int bind(const Api &a, Fake &f, uint64_t &token) {
    const int rc = a.Bind(&f.device.iface, &f.ctx.iface, &f.swap.iface, 0, &token);
    if (rc != D3_OK) std::fprintf(stderr, "Bind returned %d: %s\n", rc, a.LastError());
    return rc;
}
}  // namespace test
