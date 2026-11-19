// Solid: lit opaque triangles. Lighting is per vertex, the same value the
// tessellator bakes into translucent vertices, so a shape fading to alpha 1
// keeps its shade.
struct SolidIn {
    float3 pos : POSITION;
    float4 normal : NORMAL;   // snorm8, w = 0
    float4 colour : COLOR;    // linear, a = 1
};
struct SolidOut {
    float4 pos : SV_POSITION;
    float4 colour : COLOR;
};
SolidOut vs_main(SolidIn v) {
    SolidOut o;
    o.pos = project(v.pos);
    o.colour = float4(v.colour.rgb * wrap_light(v.normal.xyz), 1.0);
    return o;
}
float4 ps_main(SolidOut i) : SV_TARGET {
    return i.colour;
}
