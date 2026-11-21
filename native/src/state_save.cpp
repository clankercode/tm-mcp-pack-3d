#include "state_save.h"

namespace draw3d {

void mesh_capture_state(ID3D11DeviceContext *ctx, MeshSavedState *s) {
    if (!ctx || !s) {
        return;
    }
    ID3D11Buffer *vbs[2] = {nullptr, nullptr};
    UINT strides[2] = {0, 0};
    UINT offsets[2] = {0, 0};

    ctx->IAGetInputLayout(s->layout.put());
    ctx->IAGetPrimitiveTopology(&s->topo);
    ctx->IAGetVertexBuffers(0, 2, vbs, strides, offsets);
    for (int i = 0; i < 2; ++i) {
        s->vb[i].reset(vbs[i]);   // takes the AddRef IAGetVertexBuffers gave us
        s->vb_stride[i] = strides[i];
        s->vb_offset[i] = offsets[i];
    }
    ctx->IAGetIndexBuffer(s->ib.put(), &s->ib_format, &s->ib_offset);

    // Each Get* wants the array capacity on input; ComArray::put() sets it.
    s->vs_ci.count = s->vs_ci.capacity();
    ctx->VSGetShader(s->vs.put(), s->vs_ci.put(), &s->vs_ci.count);
    s->ps_ci.count = s->ps_ci.capacity();
    ctx->PSGetShader(s->ps.put(), s->ps_ci.put(), &s->ps_ci.count);
    s->gs_ci.count = s->gs_ci.capacity();
    ctx->GSGetShader(s->gs.put(), s->gs_ci.put(), &s->gs_ci.count);
    s->hs_ci.count = s->hs_ci.capacity();
    ctx->HSGetShader(s->hs.put(), s->hs_ci.put(), &s->hs_ci.count);
    s->ds_ci.count = s->ds_ci.capacity();
    ctx->DSGetShader(s->ds.put(), s->ds_ci.put(), &s->ds_ci.count);

    ctx->VSGetConstantBuffers(0, 1, s->vs_cb0.put());
    ID3D11Buffer *ps_cbs[2] = {nullptr, nullptr};
    ctx->PSGetConstantBuffers(0, 2, ps_cbs);
    s->ps_cb0.reset(ps_cbs[0]);
    s->ps_cb1.reset(ps_cbs[1]);
    ID3D11ShaderResourceView *srvs[2] = {nullptr, nullptr};
    ctx->PSGetShaderResources(0, 2, srvs);
    s->ps_srv0.reset(srvs[0]);
    s->ps_srv1.reset(srvs[1]);
    ctx->PSGetSamplers(0, 1, s->ps_samp0.put());

    ctx->RSGetState(s->rs.put());
    s->nvp = D3D11_VIEWPORT_AND_SCISSORRECT_OBJECT_COUNT_PER_PIPELINE;
    ctx->RSGetViewports(&s->nvp, s->vp);
    s->nsc = D3D11_VIEWPORT_AND_SCISSORRECT_OBJECT_COUNT_PER_PIPELINE;
    ctx->RSGetScissorRects(&s->nsc, s->sc);

    ctx->OMGetBlendState(s->bs.put(), s->blend_factor, &s->sample_mask);
    ctx->OMGetDepthStencilState(s->dss.put(), &s->stencil_ref);
    s->rtv.count = s->rtv.capacity();
    ctx->OMGetRenderTargets(s->rtv.capacity(), s->rtv.put(), s->dsv.put());

    s->captured = true;
}

namespace {

void get_resources(ID3D11DeviceContext *ctx, UINT stage,
                   ID3D11ShaderResourceView **views) {
    const UINT n = D3D11_COMMONSHADER_INPUT_RESOURCE_SLOT_COUNT;
    switch (stage) {
    case 0: ctx->VSGetShaderResources(0, n, views); break;
    case 1: ctx->PSGetShaderResources(0, n, views); break;
    case 2: ctx->GSGetShaderResources(0, n, views); break;
    case 3: ctx->HSGetShaderResources(0, n, views); break;
    case 4: ctx->DSGetShaderResources(0, n, views); break;
    case 5: ctx->CSGetShaderResources(0, n, views); break;
    }
}

void set_resource(ID3D11DeviceContext *ctx, UINT stage, UINT slot,
                  ID3D11ShaderResourceView *view) {
    switch (stage) {
    case 0: ctx->VSSetShaderResources(slot, 1, &view); break;
    case 1: ctx->PSSetShaderResources(slot, 1, &view); break;
    case 2: ctx->GSSetShaderResources(slot, 1, &view); break;
    case 3: ctx->HSSetShaderResources(slot, 1, &view); break;
    case 4: ctx->DSSetShaderResources(slot, 1, &view); break;
    case 5: ctx->CSSetShaderResources(slot, 1, &view); break;
    }
}

bool is_saved_output(const MeshSavedState &s, ID3D11Resource *resource) {
    for (UINT i = 0; i < s.rtv.capacity(); ++i) {
        if (s.rtv[i]) {
            Com<ID3D11Resource> r;
            s.rtv[i]->GetResource(r.put());
            if (r.get() == resource) return true;
        }
    }
    if (s.dsv) {
        Com<ID3D11Resource> r;
        s.dsv->GetResource(r.put());
        if (r.get() == resource) return true;
    }
    return false;
}

}  // namespace

void mesh_capture_output_aliases(ID3D11DeviceContext *ctx, MeshSavedState *s,
                                 ID3D11RenderTargetView *rtv,
                                 ID3D11DepthStencilView *dsv) {
    if (!ctx || !s || !s->captured) return;
    Com<ID3D11Resource> colour, depth;
    if (rtv) rtv->GetResource(colour.put());
    if (dsv) dsv->GetResource(depth.put());
    // The normal scene path rebinds the game's current outputs. No valid SRV
    // can alias those resources, so avoid all six 128-slot Get calls there.
    if (colour && is_saved_output(*s, colour.get())) colour.reset();
    if (depth && is_saved_output(*s, depth.get())) depth.reset();
    if (!colour && !depth) return;
    ++s->alias_scans;
    for (UINT stage = 0; stage < 6; ++stage) {
        ComArray<ID3D11ShaderResourceView, D3D11_COMMONSHADER_INPUT_RESOURCE_SLOT_COUNT> views;
        views.count = views.capacity();
        get_resources(ctx, stage, views.put());
        for (UINT slot = 0; slot < views.capacity(); ++slot) {
            if (!views[slot]) continue;
            Com<ID3D11Resource> r;
            views[slot]->GetResource(r.put());
            if (r.get() != colour.get() && r.get() != depth.get()) continue;
            if (s->alias_count == s->kAliasCapacity) {
                ++s->alias_overflow;
            } else {
                auto &a = s->aliases[s->alias_count++];
                a.stage = stage;
                a.slot = slot;
                views[slot]->AddRef();
                a.view.reset(views[slot]);
            }
        }
    }
}

void mesh_restore_state(ID3D11DeviceContext *ctx, MeshSavedState *s) {
    if (!ctx || !s || !s->captured) {
        return;
    }
    // Drop our depth/colour SRVs before restoring the game's DSV. Then restore
    // OM BEFORE its SRVs: a saved SRV may alias OUR output, and D3D would refuse
    // it while our RTV/DSV was still bound.
    ID3D11ShaderResourceView *null_srv[2] = {nullptr, nullptr};
    ctx->PSSetShaderResources(0, 2, null_srv);
    ctx->OMSetRenderTargets(s->rtv.capacity(), s->rtv.items, s->dsv.get());

    ID3D11Buffer *vbs[2] = {s->vb[0].get(), s->vb[1].get()};
    ctx->IASetInputLayout(s->layout.get());
    ctx->IASetPrimitiveTopology(s->topo);
    ctx->IASetVertexBuffers(0, 2, vbs, s->vb_stride, s->vb_offset);
    ctx->IASetIndexBuffer(s->ib.get(), s->ib_format, s->ib_offset);

    // Restore each shader with the captured class-instance array and count.
    ctx->VSSetShader(s->vs.get(), s->vs_ci.items, s->vs_ci.count);
    ctx->PSSetShader(s->ps.get(), s->ps_ci.items, s->ps_ci.count);
    ctx->GSSetShader(s->gs.get(), s->gs_ci.items, s->gs_ci.count);
    ctx->HSSetShader(s->hs.get(), s->hs_ci.items, s->hs_ci.count);
    ctx->DSSetShader(s->ds.get(), s->ds_ci.items, s->ds_ci.count);

    ID3D11Buffer *vs_cb = s->vs_cb0.get();
    ctx->VSSetConstantBuffers(0, 1, &vs_cb);
    ID3D11Buffer *ps_cbs[2] = {s->ps_cb0.get(), s->ps_cb1.get()};
    ctx->PSSetConstantBuffers(0, 2, ps_cbs);
    ID3D11ShaderResourceView *srvs[2] = {s->ps_srv0.get(), s->ps_srv1.get()};
    ctx->PSSetShaderResources(0, 2, srvs);
    ID3D11SamplerState *samp = s->ps_samp0.get();
    ctx->PSSetSamplers(0, 1, &samp);

    ctx->RSSetState(s->rs.get());
    // Unconditional. A saved count of zero means the caller had no viewport
    // bound, and RSSetViewports(0, nullptr) is exactly how that is expressed --
    // skipping the call instead leaves OUR viewport bound, which is the one
    // state the pass must never hand back. Harmless in the game, where a frame
    // mid-render always has one, but the render suite's ClearState() teardown
    // produces a zero-viewport context and used to inherit the mesh viewport
    // from it.
    ctx->RSSetViewports(s->nvp, s->nvp > 0 ? s->vp : nullptr);
    // Unconditional for the same reason as the viewports: a saved count of zero is expressed as
    // RSSetScissorRects(0, nullptr), and skipping the call would hand back OUR single rect -- the
    // inset preview's -- to every later scissored draw (I1).
    ctx->RSSetScissorRects(s->nsc, s->nsc > 0 ? s->sc : nullptr);

    ctx->OMSetBlendState(s->bs.get(), s->blend_factor, s->sample_mask);
    ctx->OMSetDepthStencilState(s->dss.get(), s->stencil_ref);
    for (UINT i = 0; i < s->alias_count; ++i) {
        const auto &a = s->aliases[i];
        set_resource(ctx, a.stage, a.slot, a.view.get());
    }

    // Every reference acquired by capture is released by the destructors of the
    // Com<> and ComArray<> members. Nothing to do by hand, which is the point.
    s->captured = false;
}

}  // namespace draw3d
