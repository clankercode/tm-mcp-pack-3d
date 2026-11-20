// Solid: lit opaque triangles. Lighting is per vertex, the same value the
// tessellator bakes into translucent vertices, so a shape fading to alpha 1
// keeps its shade.
struct SolidIn {
    float3 pos : POSITION;
    float4 normal : NORMAL;   // snorm8, w = the layer bit (0 overlay, 1 world)
    float4 colour : COLOR;    // linear, a = 1
};
struct SolidOut {
    float4 pos : SV_POSITION;
    float4 colour : COLOR;
    nointerpolation uint world : WORLD;  // the layer bit, from normal.w
    float viewZ : VIEWZ;                 // clip w: view-space depth, perspective-correct
};
SolidOut vs_main(SolidIn v) {
    SolidOut o;
    float4 c = project(v.pos);
    o.pos = c;
    o.viewZ = c.w;
    o.world = uint(round(v.normal.w * 127.0));
    o.colour = float4(v.colour.rgb * wrap_light(v.normal.xyz), 1.0);
    return o;
}
// The world layer's scene-depth test (spec 02 § The depth test): the base build
// appends its definition after this source, so it runs before colour output.
void d3_world_test(SolidOut i);
float4 ps_main(SolidOut i) : SV_TARGET {
    d3_world_test(i);
    return i.colour;
}
