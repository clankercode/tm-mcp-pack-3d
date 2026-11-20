#include "fake_device.h"
#include <type_traits>

namespace {
template <typename T> using Object = std::conditional_t<std::is_same_v<T, ID3D11Device>, FakeDevice,
    std::conditional_t<std::is_same_v<T, ID3D11DeviceContext>, FakeContext,
    std::conditional_t<std::is_same_v<T, IDXGISwapChain>, FakeSwap,
    std::conditional_t<std::is_same_v<T, ID3D11Texture2D>, FakeTexture, FakeObject<T>>>>>;
template <typename T> auto &obj(T *p) { return *reinterpret_cast<Object<T> *>(p); }
template <typename T> void called(T *p) { ++*obj(p).count.calls; }
template <typename T> ULONG STDMETHODCALLTYPE add(T *p) {
    called(p);
    ++obj(p).count.adds;
    return ++obj(p).count.refs;
}
template <typename T> ULONG STDMETHODCALLTYPE release(T *p) {
    called(p);
    ++obj(p).count.releases;
    return --obj(p).count.refs;
}
template <typename T> const GUID &iid_of() {
    if constexpr (std::is_same_v<T, IDXGISwapChain>) return IID_IDXGISwapChain;
    else if constexpr (std::is_same_v<T, ID3D11Device>) return IID_ID3D11Device;
    else if constexpr (std::is_same_v<T, ID3D11DeviceContext>) return IID_ID3D11DeviceContext;
    else if constexpr (std::is_same_v<T, ID3D11Texture2D>) return IID_ID3D11Texture2D;
    else if constexpr (std::is_same_v<T, ID3D11RenderTargetView>) return IID_ID3D11RenderTargetView;
    else if constexpr (std::is_same_v<T, IUnknown>) return IID_IUnknown;
    else return IID_ID3D11DepthStencilView;
}
template <typename T> HRESULT STDMETHODCALLTYPE query(T *p, REFIID iid, void **out) {
    called(p);
    *out = nullptr;
    if constexpr (std::is_same_v<T, ID3D11DeviceContext>) {
        if (iid != IID_IUnknown && obj(p).owner->rejectContextQI) return E_NOINTERFACE;
    }
    if (iid != IID_IUnknown && iid != iid_of<T>()) return E_NOINTERFACE;
    add(p);
    *out = p;
    return S_OK;
}
template <typename T> auto basics() {
    using V = std::remove_const_t<std::remove_pointer_t<decltype(T::lpVtbl)>>;
    V v{};
    v.QueryInterface = query<T>;
    v.AddRef = add<T>;
    v.Release = release<T>;
    return v;
}

#ifdef D3_FAKE_DXGI
HRESULT STDMETHODCALLTYPE get_device(IDXGISwapChain *p, REFIID iid, void **out) {
    called(p);
    auto &f = *obj(p).owner;
    auto *dev = &(f.swapDeviceMismatch ? f.otherDevice : f.device).iface;
    return dev->lpVtbl->QueryInterface(dev, iid, out);
}
HRESULT STDMETHODCALLTYPE get_buffer(IDXGISwapChain *p, UINT index, REFIID iid, void **out) {
    called(p);
    auto &f = *obj(p).owner;
    ++f.getBufferCalls;
    if (index) return E_INVALIDARG;
    auto *back = &f.back.iface;
    return back->lpVtbl->QueryInterface(back, iid, out);
}
HRESULT STDMETHODCALLTYPE get_desc(IDXGISwapChain *p, DXGI_SWAP_CHAIN_DESC *out) {
    called(p);
    auto &f = *obj(p).owner;
    ++f.getDescCalls;
    *out = f.swapDesc;
    return S_OK;
}
// Present runs a test callback from inside its own body, as Openplanet's Present hook runs plugin Render()
// (the G0 nesting diagnostic looks for a return address inside the slot-8 routine).
int (*present_callback)(void *) = nullptr;
void *present_arg = nullptr;
HRESULT STDMETHODCALLTYPE present(IDXGISwapChain *p, UINT, UINT) {
    called(p);
    const int rc = present_callback ? present_callback(present_arg) : 0;
    return rc == 0 ? S_OK : E_FAIL;
}
auto swap = [] {
    auto v = basics<IDXGISwapChain>();
    v.GetDevice = get_device;
    v.GetBuffer = get_buffer;
    v.GetDesc = get_desc;
    v.Present = present;
    return v;
}();
#else
HRESULT STDMETHODCALLTYPE create_texture(ID3D11Device *p, const D3D11_TEXTURE2D_DESC *desc,
                                         const D3D11_SUBRESOURCE_DATA *, ID3D11Texture2D **out) {
    called(p);
    auto &f = *obj(p).owner;
    const bool colour = desc->Format == DXGI_FORMAT_R16G16B16A16_FLOAT;
    if (f.creation_fails()) return *out = nullptr, E_OUTOFMEMORY;
    if (colour && FAILED(f.colourResult)) return f.colourResult;
    auto &tex = colour ? f.colour : f.depth;
    tex.desc = *desc;
    *out = &tex.iface;
    add(*out);
    return S_OK;
}
HRESULT STDMETHODCALLTYPE create_rtv(ID3D11Device *p, ID3D11Resource *,
                                     const D3D11_RENDER_TARGET_VIEW_DESC *, ID3D11RenderTargetView **out) {
    called(p);
    if (obj(p).owner->creation_fails()) return *out = nullptr, E_OUTOFMEMORY;
    *out = &obj(p).owner->rtv.iface;
    add(*out);
    return S_OK;
}
HRESULT STDMETHODCALLTYPE create_dsv(ID3D11Device *p, ID3D11Resource *,
                                     const D3D11_DEPTH_STENCIL_VIEW_DESC *, ID3D11DepthStencilView **out) {
    called(p);
    auto &f = *obj(p).owner;
    if (f.creation_fails()) return *out = nullptr, E_OUTOFMEMORY;
    if (FAILED(f.depthViewResult)) return f.depthViewResult;
    *out = &f.dsv.iface;
    add(*out);
    return S_OK;
}
// T17: the scene-depth SRV, a counted dummy like the pipeline objects.
HRESULT STDMETHODCALLTYPE create_srv(ID3D11Device *p, ID3D11Resource *,
                                      const D3D11_SHADER_RESOURCE_VIEW_DESC *, ID3D11ShaderResourceView **out) {
    called(p);
    auto &f = *obj(p).owner;
    if (out && f.creation_fails()) return *out = nullptr, E_OUTOFMEMORY;
    if (FAILED(f.srvResult)) {
        if (out) *out = nullptr;
        return f.srvResult;
    }
    if (!out) return S_FALSE;
    auto *dummy = &f.pipeline[kFakeSRV].iface;
    add(dummy);
    ++f.created[kFakeSRV];
    *out = reinterpret_cast<ID3D11ShaderResourceView *>(dummy);
    return S_OK;
}
HRESULT STDMETHODCALLTYPE msaa(ID3D11Device *p, DXGI_FORMAT fmt, UINT samples, UINT *levels) {
    called(p);
    const auto &f = *obj(p).owner;
    const bool supported = fmt == DXGI_FORMAT_R16G16B16A16_FLOAT ? f.msaaColour : f.msaaDepth;
    *levels = samples == 1 || (samples == 4 && supported) ? 1 : 0;
    return S_OK;
}
void STDMETHODCALLTYPE immediate(ID3D11Device *p, ID3D11DeviceContext **out) {
    called(p);
    auto &f = *obj(p).owner;
    *out = &(f.immediateMismatch ? f.otherCtx : f.ctx).iface;
    add(*out);
}
HRESULT STDMETHODCALLTYPE removed(ID3D11Device *p) { called(p); return obj(p).owner->removed; }
// Pipeline objects: one counted dummy per kind, handed out with an AddRef.
template <typename T> HRESULT hand_out(ID3D11Device *p, FakeKind kind, T **out) {
    called(p);
    auto &f = *obj(p).owner;
    if (out && f.creation_fails()) return *out = nullptr, E_OUTOFMEMORY;
    if (kind == kFakePS && FAILED(f.pixelShaderResult)) {
        if (out) *out = nullptr;
        return f.pixelShaderResult;
    }
    if (!out) return S_FALSE;
    auto *dummy = &f.pipeline[kind].iface;
    add(dummy);
    ++f.created[kind];
    *out = reinterpret_cast<T *>(dummy);
    return S_OK;
}
HRESULT STDMETHODCALLTYPE create_vs(ID3D11Device *p, const void *, SIZE_T, ID3D11ClassLinkage *,
                                    ID3D11VertexShader **out) { return hand_out(p, kFakeVS, out); }
HRESULT STDMETHODCALLTYPE create_ps(ID3D11Device *p, const void *, SIZE_T, ID3D11ClassLinkage *,
                                    ID3D11PixelShader **out) { return hand_out(p, kFakePS, out); }
HRESULT STDMETHODCALLTYPE create_layout(ID3D11Device *p, const D3D11_INPUT_ELEMENT_DESC *, UINT, const void *,
                                        SIZE_T, ID3D11InputLayout **out) { return hand_out(p, kFakeLayout, out); }
HRESULT STDMETHODCALLTYPE create_raster(ID3D11Device *p, const D3D11_RASTERIZER_DESC *,
                                        ID3D11RasterizerState **out) { return hand_out(p, kFakeRaster, out); }
HRESULT STDMETHODCALLTYPE create_depth_state(ID3D11Device *p, const D3D11_DEPTH_STENCIL_DESC *,
                                             ID3D11DepthStencilState **out) {
    return hand_out(p, kFakeDepthState, out);
}
HRESULT STDMETHODCALLTYPE create_blend(ID3D11Device *p, const D3D11_BLEND_DESC *, ID3D11BlendState **out) {
    return hand_out(p, kFakeBlend, out);
}
HRESULT STDMETHODCALLTYPE create_buffer(ID3D11Device *p, const D3D11_BUFFER_DESC *, const D3D11_SUBRESOURCE_DATA *,
                                        ID3D11Buffer **out) { return hand_out(p, kFakeBuffer, out); }
void STDMETHODCALLTYPE ctx_device(ID3D11DeviceContext *p, ID3D11Device **out) {
    called(p);
    *out = &obj(p).owner->device.iface;
    add(*out);
}
D3D11_DEVICE_CONTEXT_TYPE STDMETHODCALLTYPE ctx_type(ID3D11DeviceContext *p) {
    called(p);
    return D3D11_DEVICE_CONTEXT_IMMEDIATE;
}
void STDMETHODCALLTYPE desc(ID3D11Texture2D *p, D3D11_TEXTURE2D_DESC *out) {
    called(p);
    *out = obj(p).desc;
}
// T17: a game texture answers GetDevice with its owner (D3_SetSceneDepth checks identity).
void STDMETHODCALLTYPE tex_device(ID3D11Texture2D *p, ID3D11Device **out) {
    called(p);
    auto *owner = obj(p).owner;
    *out = owner ? &(owner->sceneDepthOtherDevice ? owner->otherDevice : owner->device).iface : nullptr;
    if (*out) add(*out);
}
auto device = [] {
    auto v = basics<ID3D11Device>();
    v.CreateTexture2D = create_texture;
    v.CreateRenderTargetView = create_rtv;
    v.CreateDepthStencilView = create_dsv;
    v.CreateShaderResourceView = create_srv;
    v.CheckMultisampleQualityLevels = msaa;
    v.GetDeviceRemovedReason = removed;
    v.GetImmediateContext = immediate;
    v.CreateVertexShader = create_vs;
    v.CreatePixelShader = create_ps;
    v.CreateInputLayout = create_layout;
    v.CreateRasterizerState = create_raster;
    v.CreateDepthStencilState = create_depth_state;
    v.CreateBlendState = create_blend;
    v.CreateBuffer = create_buffer;
    return v;
}();
auto ctx = [] {
    auto v = basics<ID3D11DeviceContext>();
    v.GetDevice = ctx_device;
    v.GetType = ctx_type;
    return v;
}();
auto texture = [] { auto v = basics<ID3D11Texture2D>(); v.GetDesc = desc; v.GetDevice = tex_device; return v; }();
auto rtv = basics<ID3D11RenderTargetView>();
auto dsv = basics<ID3D11DepthStencilView>();
auto unknown = basics<IUnknown>();
#endif
}  // namespace

#ifdef D3_FAKE_DXGI
extern "C" __declspec(dllexport) void fake_set_present_callback(int (*fn)(void *), void *arg) {
    present_callback = fn;
    present_arg = arg;
}
#endif

extern "C" __declspec(dllexport) void *fake_vtable(unsigned which) {
#ifdef D3_FAKE_DXGI
    return which == 2 ? &swap : nullptr;
#else
    void *const tables[] = {&device, &ctx, nullptr, &texture, &rtv, &dsv, &unknown};
    return which < 7 ? tables[which] : nullptr;
#endif
}
