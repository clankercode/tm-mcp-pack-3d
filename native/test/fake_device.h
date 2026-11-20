#pragma once
// These fixture DLLs supply real SDK C-interface vtables in mapped PE modules.
// Only test hosts load them, by absolute path. The production DLL does not
// link them, use a test build mode, or relax its runtime-module checks.
#ifndef CINTERFACE
#define CINTERFACE
#endif
#include <d3d11.h>
#include <dxgi.h>
#include <initializer_list>

struct Counts {
    ULONG refs = 1, adds = 0, releases = 0;
    unsigned *calls = nullptr;
};
template <typename T> struct FakeObject { T iface{}; Counts count; };
struct Fake;
struct FakeDevice : FakeObject<ID3D11Device> { Fake *owner; };
struct FakeContext : FakeObject<ID3D11DeviceContext> { Fake *owner; };
struct FakeSwap : FakeObject<IDXGISwapChain> { Fake *owner; };
struct FakeTexture : FakeObject<ID3D11Texture2D> { D3D11_TEXTURE2D_DESC desc{}; Fake *owner = nullptr; };
struct FakeRTV : FakeObject<ID3D11RenderTargetView> {};
struct FakeDSV : FakeObject<ID3D11DepthStencilView> {};
// One counted dummy per pipeline object kind. Bind may create several of a
// kind; each creation is one AddRef on the same dummy, so balance still means
// refs back to 1 with adds == releases. Only IUnknown is ever called on them.
struct FakeUnknown : FakeObject<IUnknown> {};
enum FakeKind { kFakeVS, kFakePS, kFakeLayout, kFakeRaster, kFakeDepthState, kFakeBlend, kFakeBuffer, kFakeSRV,
                kFakeKinds };

struct Fake {
    unsigned calls = 0, getBufferCalls = 0, getDescCalls = 0;
    unsigned created[kFakeKinds] = {};
    DXGI_SWAP_CHAIN_DESC swapDesc{};
    FakeDevice device, otherDevice;
    FakeContext ctx, otherCtx;
    FakeSwap swap;
    FakeTexture back, colour, depth;
    // T17: two game scene-depth textures, owned by this device (GetDevice answers).
    FakeTexture sceneDepthA, sceneDepthB;
    FakeRTV rtv;
    FakeDSV dsv;
    FakeUnknown pipeline[kFakeKinds];
    bool immediateMismatch = false, swapDeviceMismatch = false, rejectContextQI = false;
    bool msaaColour = true, msaaDepth = true, sceneDepthOtherDevice = false;
    HRESULT removed = S_OK, depthViewResult = S_OK, colourResult = S_OK, pixelShaderResult = S_OK, srvResult = S_OK;
    // Every device creation call (textures, views, shaders, layouts, states,
    // buffers) counts in `creates`; the one numbered `failCreateAt` (from 1)
    // fails with E_OUTOFMEMORY and hands out nothing. 0 never fails.
    unsigned creates = 0, failCreateAt = 0;
    bool creation_fails() { return ++creates == failCreateAt; }

    Fake(ID3D11DeviceVtbl *dv, ID3D11DeviceContextVtbl *cv,
         IDXGISwapChainVtbl *sv, ID3D11Texture2DVtbl *tv,
         ID3D11RenderTargetViewVtbl *rv, ID3D11DepthStencilViewVtbl *zv, IUnknownVtbl *uv)
        : device{{{dv}, {1, 0, 0, &calls}}, this}, otherDevice(device),
          ctx{{{cv}, {1, 0, 0, &calls}}, this}, otherCtx(ctx),
          swap{{{sv}, {1, 0, 0, &calls}}, this},
          back{{{tv}, {1, 0, 0, &calls}}}, colour(back), depth(back),
          sceneDepthA{{{tv}, {1, 0, 0, &calls}}, {}, this}, sceneDepthB(sceneDepthA),
          rtv{{{rv}, {1, 0, 0, &calls}}}, dsv{{{zv}, {1, 0, 0, &calls}}} {
        for (auto &p : pipeline) p = FakeUnknown{{{uv}, {1, 0, 0, &calls}}};
        back.desc.Width = 320;
        back.desc.Height = 200;
        back.desc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
        back.desc.SampleDesc = {1, 0};
        for (FakeTexture *t : {&sceneDepthA, &sceneDepthB}) {
            t->desc.Width = 320;
            t->desc.Height = 200;
            t->desc.MipLevels = 1;
            t->desc.ArraySize = 1;
            t->desc.Format = DXGI_FORMAT_R32G8X24_TYPELESS;
            t->desc.SampleDesc = {1, 0};
            t->desc.BindFlags = D3D11_BIND_DEPTH_STENCIL | D3D11_BIND_SHADER_RESOURCE;
        }
        swapDesc.BufferDesc.Width = 320;
        swapDesc.BufferDesc.Height = 200;
        swapDesc.BufferDesc.Format = DXGI_FORMAT_B8G8R8A8_UNORM;
    }
    Fake(const Fake &) = delete;
    static constexpr unsigned kCounted = 10 + kFakeKinds;
    Counts *counting(unsigned i) {
        if (i >= 10) return &pipeline[i - 10].count;
        Counts *all[] = {&device.count, &ctx.count, &swap.count, &back.count,
                         &colour.count, &depth.count, &rtv.count, &dsv.count,
                         &otherDevice.count, &otherCtx.count};
        return all[i];
    }
    bool balanced() {
        for (unsigned i = 0; i < kCounted; ++i) {
            const auto &c = *counting(i);
            if (c.refs != 1 || c.adds != c.releases) return false;
        }
        return true;
    }
    // Pipeline objects alive now (references above the baseline of one each).
    unsigned pipelineRefs() const {
        unsigned n = 0;
        for (const auto &p : pipeline) n += p.count.refs - 1;
        return n;
    }
};
