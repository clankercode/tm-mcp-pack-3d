#include "internal.h"
#include <cstring>
#include <cwchar>

namespace draw3d {
namespace {
bool readable_protection(DWORD protect) {
    if (protect & PAGE_GUARD) return false;
    switch (protect & 0xff) {
    case PAGE_READONLY: case PAGE_READWRITE: case PAGE_WRITECOPY:
    case PAGE_EXECUTE_READ: case PAGE_EXECUTE_READWRITE: case PAGE_EXECUTE_WRITECOPY:
        return true;
    default: return false;
    }
}
bool writable_protection(DWORD protect) {
    if (protect & PAGE_GUARD) return false;
    switch (protect & 0xff) {
    case PAGE_READWRITE: case PAGE_WRITECOPY:
    case PAGE_EXECUTE_READWRITE: case PAGE_EXECUTE_WRITECOPY: return true;
    default: return false;
    }
}
bool executable_protection(DWORD protect) {
    if (protect & PAGE_GUARD) return false;
    switch (protect & 0xff) {
    case PAGE_EXECUTE: case PAGE_EXECUTE_READ:
    case PAGE_EXECUTE_READWRITE: case PAGE_EXECUTE_WRITECOPY: return true;
    default: return false;
    }
}
bool checked_range(const void *ptr, size_t bytes, bool (*allow)(DWORD)) {
    auto address = reinterpret_cast<uintptr_t>(ptr);
    if (!address || !bytes || bytes > UINTPTR_MAX - address) return false;
    while (bytes) {
        MEMORY_BASIC_INFORMATION page{};
        if (!VirtualQuery(reinterpret_cast<const void *>(address), &page, sizeof(page)) ||
            page.State != MEM_COMMIT || !allow(page.Protect)) return false;
        const auto offset = address - reinterpret_cast<uintptr_t>(page.BaseAddress);
        const auto available = page.RegionSize - offset;
        if (available >= bytes) return true;
        address += available;
        bytes -= available;
    }
    return true;
}
HMODULE address_module(const void *p) {
    HMODULE module = nullptr;
    if (checked_range(p, 1, executable_protection)) {
        GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                           GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                           reinterpret_cast<LPCWSTR>(p), &module);
    }
    return module;
}
HMODULE runtime_module(const void *vtable) {
    void *slots[3];
    if (!checked_range(vtable, sizeof(slots), readable_protection)) return nullptr;
    std::memcpy(slots, vtable, sizeof(slots));
    // Require the three IUnknown slots to agree, not just one believable address.
    const HMODULE module = address_module(slots[0]);
    for (unsigned i = 1; module && i < 3; ++i)
        if (address_module(slots[i]) != module) return nullptr;
    return module;
}
bool module_named(HMODULE mod, const wchar_t *expected) {
    wchar_t path[MAX_PATH];
    const DWORD len = GetModuleFileNameW(mod, path, MAX_PATH);
    if (!len || len >= MAX_PATH) return false;
    const wchar_t *name = std::wcsrchr(path, L'\\');
    return _wcsicmp(name ? name + 1 : path, expected) == 0;
}
int32_t structural_check(const void *object, HMODULE &module, const char *badPointer, const char *badVtable) {
    const void *vtable;
    if ((reinterpret_cast<uintptr_t>(object) % alignof(void *)) ||
        !checked_range(object, sizeof(vtable), readable_protection))
        return fail(D3_ERR_BIND, badPointer);
    std::memcpy(&vtable, object, sizeof(vtable));
    if ((reinterpret_cast<uintptr_t>(vtable) % alignof(void *)) || !(module = runtime_module(vtable)))
        return fail(D3_ERR_BIND, badVtable);
    return D3_OK;
}

template <typename T>
bool query(IUnknown *p, Com<T> &out) {
    void *q = nullptr;
    const HRESULT hr = p->QueryInterface(__uuidof(T), &q);
    out.reset(static_cast<T *>(q));
    return SUCCEEDED(hr) && out;
}
bool same_identity(IUnknown *a, IUnknown *b) {
    if (!a || !b) return false;
    Com<IUnknown> left, right;
    return query(a, left) && query(b, right) && left.get() == right.get();
}

int32_t create_targets(PreparedBinding &p, uint32_t requestedMsaa) {
    DXGI_SWAP_CHAIN_DESC swapDesc{};
    const HRESULT descResult = p.swapchain->GetDesc(&swapDesc);
    if (FAILED(descResult)) return resource_failure("IDXGISwapChain::GetDesc", descResult);
    const auto &backDesc = swapDesc.BufferDesc;
    const int32_t rc = create_overlay(p.device.get(), backDesc.Width, backDesc.Height, requestedMsaa, p.overlay);
    p.format = backDesc.Format;
    return rc;
}
}  // namespace

int32_t create_overlay(ID3D11Device *device, uint32_t width, uint32_t height, uint32_t requestedMsaa,
                       OverlayTargets &p) {
    if (!width || !height) return fail(D3_ERR_RESOURCE, "empty backbuffer dimensions");
    constexpr DXGI_FORMAT colourFormat = DXGI_FORMAT_R16G16B16A16_FLOAT;
    constexpr DXGI_FORMAT depthFormat = DXGI_FORMAT_D24_UNORM_S8_UINT;
    UINT colourLevels = 0, depthLevels = 0;
    p.msaa = requestedMsaa == 4 &&
        SUCCEEDED(device->CheckMultisampleQualityLevels(colourFormat, 4, &colourLevels)) && colourLevels &&
        SUCCEEDED(device->CheckMultisampleQualityLevels(depthFormat, 4, &depthLevels)) && depthLevels ? 4 : 1;

    D3D11_TEXTURE2D_DESC d{};
    d.Width = width;
    d.Height = height;
    d.MipLevels = d.ArraySize = 1;
    d.SampleDesc.Count = p.msaa;
    d.Usage = D3D11_USAGE_DEFAULT;
    d.Format = colourFormat;
    d.BindFlags = D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE;
    HRESULT hr = device->CreateTexture2D(&d, nullptr, p.colour.put());
    if (FAILED(hr) || !p.colour) return resource_failure("CreateTexture2D colour", hr);
    hr = device->CreateRenderTargetView(p.colour.get(), nullptr, p.rtv.put());
    if (FAILED(hr) || !p.rtv) return resource_failure("CreateRenderTargetView", hr);
    d.Format = depthFormat;
    d.BindFlags = D3D11_BIND_DEPTH_STENCIL;
    hr = device->CreateTexture2D(&d, nullptr, p.depth.put());
    if (FAILED(hr) || !p.depth) return resource_failure("CreateTexture2D depth", hr);
    hr = device->CreateDepthStencilView(p.depth.get(), nullptr, p.dsv.put());
    if (FAILED(hr) || !p.dsv) return resource_failure("CreateDepthStencilView", hr);
    p.width = width;
    p.height = height;
    return D3_OK;
}

bool writable(void *ptr, size_t bytes) { return checked_range(ptr, bytes, writable_protection); }

uint32_t present_nesting(IDXGISwapChain *swapchain) {
    constexpr unsigned kPresentSlot = 8;  // IUnknown (3) + IDXGIObject (4) + IDXGIDeviceSubObject (1)
    const void *vtable = nullptr;
    void *slots[kPresentSlot + 1];
    if (!swapchain || !checked_range(swapchain, sizeof(vtable), readable_protection)) return D3_NESTED_UNKNOWN;
    std::memcpy(&vtable, swapchain, sizeof(vtable));
    if (!checked_range(vtable, sizeof(slots), readable_protection)) return D3_NESTED_UNKNOWN;
    std::memcpy(slots, vtable, sizeof(slots));
    const auto present = reinterpret_cast<uintptr_t>(slots[kPresentSlot]);
    if (!present || !checked_range(slots[kPresentSlot], 1, executable_protection)) return D3_NESTED_UNKNOWN;
    // Nested means a return address inside the Present routine itself (the hook Openplanet installed in slot 8,
    // which calls plugin Render() and then the original Present). Module identity is not enough: AngelScript
    // calls from Update() also have Openplanet.dll frames. The routine's body is assumed to lie within 4 KiB of
    // its entry; a larger body would read as NO (a false negative, never a false positive).
    void *frames[62];
    const USHORT n = RtlCaptureStackBackTrace(0, 62, frames, nullptr);
    for (USHORT i = 0; i < n; ++i) {
        const auto pc = reinterpret_cast<uintptr_t>(frames[i]);
        if (pc > present && pc - present < 0x1000) return D3_NESTED_YES;
    }
    return D3_NESTED_NO;
}
bool readable(const void *ptr, size_t bytes) { return checked_range(ptr, bytes, readable_protection); }

int32_t prepare_binding(void *device, void *ctx, void *swapchain, uint32_t requestedMsaa,
                        PreparedBinding &out) {
    HMODULE devModule{}, ctxModule{}, swapModule{};
    int32_t rc = structural_check(device, devModule, "device pointer", "device vtable");
    if (rc) return rc;
    rc = structural_check(ctx, ctxModule, "context pointer", "context vtable");
    if (rc) return rc;
    rc = structural_check(swapchain, swapModule, "swapchain pointer", "swapchain vtable");
    if (rc) return rc;
    if (devModule != ctxModule) return fail(D3_ERR_BIND, "device/context runtime mismatch");
    if (!module_named(devModule, L"d3d11.dll")) return fail(D3_ERR_BIND, "device/context not in D3D11");
    if (!module_named(swapModule, L"dxgi.dll")) return fail(D3_ERR_BIND, "swapchain not in DXGI");

    auto *rawDevice = static_cast<IUnknown *>(device);
    auto *rawCtx = static_cast<IUnknown *>(ctx);
    auto *rawSwap = static_cast<IUnknown *>(swapchain);
    if (!query(rawDevice, out.device) || !same_identity(rawDevice, out.device.get()))
        return fail(D3_ERR_BIND, "device identity");
    if (!query(rawCtx, out.ctx) || !same_identity(rawCtx, out.ctx.get()))
        return fail(D3_ERR_BIND, "context identity");
    if (!query(rawSwap, out.swapchain) || !same_identity(rawSwap, out.swapchain.get()))
        return fail(D3_ERR_BIND, "swapchain identity");
    {
        Com<ID3D11DeviceContext> immediate;
        out.device->GetImmediateContext(immediate.put());
        if (immediate.get() != out.ctx.get() || !same_identity(immediate.get(), out.ctx.get()))
            return fail(D3_ERR_BIND, "GetImmediateContext mismatch");
        Com<ID3D11Device> swapDevice;
        void *owner = nullptr;
        const HRESULT hr = out.swapchain->GetDevice(__uuidof(ID3D11Device), &owner);
        swapDevice.reset(static_cast<ID3D11Device *>(owner));
        if (FAILED(hr) || !same_identity(out.device.get(), swapDevice.get()))
            return fail(D3_ERR_BIND, "IDXGISwapChain::GetDevice mismatch");
    }
    const HRESULT removed = out.device->GetDeviceRemovedReason();
    if (removed != S_OK) return resource_failure("device_lost", removed);
    rc = create_targets(out, requestedMsaa);
    // Spec 03 § D3_Bind: the pipelines too, so a bind that cannot build its
    // shaders holds nothing and no draw ever compiles inside Present.
    return rc ? rc : pipelines_create(out.device.get(), out.pipelines.p);
}
}  // namespace draw3d
