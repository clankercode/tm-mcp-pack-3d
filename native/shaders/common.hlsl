// Shared by every Draw3D pipeline; prepended to each pipeline's source when
// the DLL is built (CMakeLists.txt embeds them as strings).
cbuffer Frame : register(b0) {
    row_major float4x4 viewProj;  // the packet's 16 floats, verbatim (spec 03 § Matrix convention)
    float4 viewport;              // x, y, w, h in backbuffer pixels
    float4 depthMap;              // near, far / (far - near), pxScale, far
    float4 lightDir;              // toward the light, world space, unit length
    float4 params;                // x: composite encodes sRGB (1) or writes linear (0)
    float4 worldMap;              // scene depth w, h; z: the world test is on; w: slack per metre
    float4 worldLin;              // reversed-Z linearisation A, B, C and the slack base, metres
};

// clip = (pos, 1) · viewProj, y flipped, and a standard [0,1] depth row:
// ndc.z is 0 at the near plane and 1 at the far plane. w > 0 in front.
float4 project(float3 p) {
    float4 c = mul(float4(p, 1.0), viewProj);
    c.y = -c.y;
    c.z = (c.w - depthMap.x) * depthMap.y;
    return c;
}

// Spec 02 § Colour: wrap lighting from one camera-relative direction. A zero
// normal marks an unlit vertex.
float wrap_light(float3 n) {
    float len2 = dot(n, n);
    if (len2 < 1e-6) return 1.0;
    return 0.55 + 0.45 * max(0.0, dot(n * rsqrt(len2), lightDir.xyz));
}
