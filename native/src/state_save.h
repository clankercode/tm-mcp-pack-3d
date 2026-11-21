#pragma once

// The exact save/restore contract for a mesh pass.
//
// Core captures every slot the combined pass touches before either adapter
// binds anything, and restores the exact objects, offsets, formats, blend
// factors, masks and references afterwards. No other slot may be touched in
// v1: this DLL is drawing into a live game's context, and a slot we clobber
// without restoring is a corrupted frame somewhere else in the renderer.
//
// Ownership: every D3D11 Get* output is an AddRef we own. Every field here is
// a move-only Com<> or a bounded ComArray<>, so no raw owning pointer leaves
// this struct and the destructor is the single release path. Restore therefore
// has one exit, used on success and on every failure, and cannot leak.

#include "com.h"

namespace draw3d {

// About 10.8 KB, dominated by five class-instance arrays at the API's stated
// maximum of 256 entries each. That is a lot for a stack object inside a
// Present hook, and it is still the right trade: passing a shorter array to
// *GetShader truncates the count *silently*, and restoring a truncated
// class-instance list would corrupt the game's own shader state with no
// diagnostic. A render thread has megabytes of stack; a corrupted frame has no
// recovery. It is not a member of MeshState because that would give the global
// State a COM-owning member whose lifetime is not tied to a pass.
struct MeshSavedState {
    // Input assembler.
    Com<ID3D11InputLayout> layout;
    D3D11_PRIMITIVE_TOPOLOGY topo = D3D11_PRIMITIVE_TOPOLOGY_UNDEFINED;
    Com<ID3D11Buffer> vb[2];
    UINT vb_stride[2] = {0, 0};
    UINT vb_offset[2] = {0, 0};
    Com<ID3D11Buffer> ib;
    DXGI_FORMAT ib_format = DXGI_FORMAT_UNKNOWN;
    UINT ib_offset = 0;

    // Shaders, each with its full class-instance array. The count is an in/out
    // parameter to Get*, so the arrays are sized at the API's stated maximum.
    Com<ID3D11VertexShader> vs;
    ComArray<ID3D11ClassInstance, D3D11_SHADER_MAX_INTERFACES> vs_ci;
    Com<ID3D11PixelShader> ps;
    ComArray<ID3D11ClassInstance, D3D11_SHADER_MAX_INTERFACES> ps_ci;
    Com<ID3D11GeometryShader> gs;
    ComArray<ID3D11ClassInstance, D3D11_SHADER_MAX_INTERFACES> gs_ci;
    Com<ID3D11HullShader> hs;
    ComArray<ID3D11ClassInstance, D3D11_SHADER_MAX_INTERFACES> hs_ci;
    Com<ID3D11DomainShader> ds;
    ComArray<ID3D11ClassInstance, D3D11_SHADER_MAX_INTERFACES> ds_ci;

    // Resource bindings the mesh pass uses, and only those.
    Com<ID3D11Buffer> vs_cb0;
    Com<ID3D11Buffer> ps_cb0;
    Com<ID3D11Buffer> ps_cb1;
    Com<ID3D11ShaderResourceView> ps_srv0;
    Com<ID3D11ShaderResourceView> ps_srv1;
    Com<ID3D11SamplerState> ps_samp0;

    // Rasterizer and output merger.
    Com<ID3D11RasterizerState> rs;
    D3D11_VIEWPORT vp[D3D11_VIEWPORT_AND_SCISSORRECT_OBJECT_COUNT_PER_PIPELINE]{};
    UINT nvp = 0;
    // Scissor rects are live context state independent of the rasterizer object: the DEV inset
    // preview (T18) rebinds them, so the array is saved like the viewports (I1).
    RECT sc[D3D11_VIEWPORT_AND_SCISSORRECT_OBJECT_COUNT_PER_PIPELINE]{};
    UINT nsc = 0;

    Com<ID3D11BlendState> bs;
    FLOAT blend_factor[4] = {0, 0, 0, 0};
    UINT sample_mask = 0xffffffffu;
    Com<ID3D11DepthStencilState> dss;
    UINT stencil_ref = 0;
    ComArray<ID3D11RenderTargetView, D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT> rtv;
    Com<ID3D11DepthStencilView> dsv;

    // Output binding can implicitly clear SRVs in ANY stage/slot, including
    // compute. Bounded exceptional-path save; UAV aliases are out of scope.
    static constexpr UINT kAliasCapacity = 32;
    struct Alias {
        Com<ID3D11ShaderResourceView> view;
        UINT stage = 0;
        UINT slot = 0;
    };
    Alias aliases[kAliasCapacity];
    UINT alias_count = 0;
    UINT alias_overflow = 0;
    UINT alias_scans = 0;  // resource-slot scans; zero for already-bound outputs

    bool captured = false;

    MeshSavedState() = default;
    MeshSavedState(const MeshSavedState &) = delete;
    MeshSavedState &operator=(const MeshSavedState &) = delete;
};

// Captures every slot listed above. After this returns, restore must be called
// exactly once -- which is why the caller should let MeshPassScope do it.
void mesh_capture_state(ID3D11DeviceContext *ctx, MeshSavedState *out);

// Before the first output bind, save SRVs the runtime would implicitly clear.
// Pass the potential DSV even if some layers do not use it; scan only once.
void mesh_capture_output_aliases(ID3D11DeviceContext *ctx, MeshSavedState *s,
                                 ID3D11RenderTargetView *rtv,
                                 ID3D11DepthStencilView *dsv);

// Restores the snapshot and unbinds the mesh SRV hazards first, so a texture
// this pass bound as an SRV cannot still be bound when it is next a DSV.
// Safe to call on a state that was never captured.
void mesh_restore_state(ID3D11DeviceContext *ctx, MeshSavedState *s);

// The single cleanup path. Capture on construction, restore on destruction, on
// every exit including an early failure return.
struct MeshPassScope {
    ID3D11DeviceContext *ctx;
    MeshSavedState saved;

    explicit MeshPassScope(ID3D11DeviceContext *c) : ctx(c) {
        mesh_capture_state(ctx, &saved);
    }
    ~MeshPassScope() { mesh_restore_state(ctx, &saved); }

    MeshPassScope(const MeshPassScope &) = delete;
    MeshPassScope &operator=(const MeshPassScope &) = delete;
};

}  // namespace draw3d
