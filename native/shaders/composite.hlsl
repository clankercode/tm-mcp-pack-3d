// Composite: one fullscreen triangle, no vertex buffer. The resolved overlay
// holds linear premultiplied (P, a); the blend is ONE, INV_SRC_ALPHA with an
// RGB write mask (spec 02 § Colour and the composite).
Texture2D<float4> overlay : register(t0);

float4 vs_main(uint id : SV_VertexID) : SV_POSITION {
    float2 uv = float2((id << 1) & 2, id & 2);
    return float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
}

float3 srgb_encode(float3 x) {
    x = saturate(x);
    return (x <= 0.0031308) ? 12.92 * x : 1.055 * pow(x, 1.0 / 2.4) - 0.055;
}

float4 ps_main(float4 pos : SV_POSITION) : SV_TARGET {
    float4 c = overlay.Load(int3(int2(pos.xy), 0));
    if (params.x > 0.5) {
        // SDR UNORM: (a × sRGBEncode(P / a), a), or (0, 0) where a is 0.
        if (c.a <= 0.0) return float4(0.0, 0.0, 0.0, 0.0);
        return float4(c.a * srgb_encode(c.rgb / c.a), c.a);
    }
    return c;  // an _SRGB view encodes after blending; scRGB is linear
}
