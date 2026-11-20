#pragma once
#include <windows.h>
#include <d3d11.h>
#include <d3dcompiler.h>
#include <stddef.h>
#include "draw3d.h"
#include "com.h"
#include "packet.h"
#include "pipelines.h"

namespace draw3d {
// The private overlay: MSAA colour and depth-stencil, sized to the backbuffer.
struct OverlayTargets {
    Com<ID3D11Texture2D> colour, depth;
    Com<ID3D11RenderTargetView> rtv;
    Com<ID3D11DepthStencilView> dsv;
    uint32_t msaa{}, width{}, height{};
};
// Borrowed game pointers become COM-owned only in prepare_binding. All owners
// are scoped until the final, infallible transfer into the image's binding.
struct PreparedBinding {
    Com<ID3D11Device> device;
    Com<ID3D11DeviceContext> ctx;
    Com<IDXGISwapChain> swapchain;
    OverlayTargets overlay;
    PipelinesOwner pipelines;
    uint32_t format{};
};
int32_t prepare_binding(void *device, void *ctx, void *swapchain, uint32_t requestedMsaa,
                        PreparedBinding &out);
// 4× MSAA when the device supports both formats at 4×, otherwise 1×.
int32_t create_overlay(ID3D11Device *device, uint32_t width, uint32_t height, uint32_t requestedMsaa,
                       OverlayTargets &out);
bool writable(void *ptr, size_t bytes);
// Gate G0 diagnostic (spec 03 § D3Stats): D3_NESTED_YES when this call stack runs inside the code that the
// swapchain's Present slot (vtable slot 8) points at, i.e. inside Openplanet's Present hook on the presenting
// thread; D3_NESTED_NO when it does not; D3_NESTED_UNKNOWN when the slot cannot be read, the caller is not
// `drawThreadId`, or the stack cannot be scanned.
uint32_t present_nesting(IDXGISwapChain *swapchain, uint32_t drawThreadId);
bool readable(const void *ptr, size_t bytes);
int32_t fail(int32_t code, const char *detail);
// A borrowed game ID3D11Texture2D, validated structurally before any COM call (T17, shared with the probe).
int32_t validate_scene_texture(ID3D11Device *device, void *texture, ID3D11Texture2D *&out);
int32_t resource_failure(const char *step, HRESULT hr);
decltype(&D3DCompile) load_compiler(HMODULE &compiler);

struct Registry;
Registry *registry_open();
void registry_unmap();
// The operation gate covers release+bind across images, without holding the
// table lock while calling foreign release functions or COM.
class RegistryOperation {
    Registry *registry_;
public:
    explicit RegistryOperation(Registry *registry);
    ~RegistryOperation();
    explicit operator bool() const { return registry_ != nullptr; }
    RegistryOperation(const RegistryOperation &) = delete;
    RegistryOperation &operator=(const RegistryOperation &) = delete;
};
int32_t registry_release_all(Registry &registry);
int32_t registry_images(Registry &registry, void *out, uint32_t capacity);
int32_t registry_register_bound(Registry &registry, HMODULE &pin, D3Image *&entry,
                                D3ReleaseFn releaseFn, uint64_t &token);
void registry_mark_idle(D3Image *entry);
}  // namespace draw3d
