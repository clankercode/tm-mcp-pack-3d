// Translucent: unlit triangles in linear, premultiplied colour, blended
// ONE, INV_SRC_ALPHA in back-to-front range order.
struct TransIn {
    float3 pos : POSITION;
    float4 colour : COLOR;
};
struct TransOut {
    float4 pos : SV_POSITION;
    float4 colour : COLOR;
    float viewZ : VIEWZ;  // clip w: view-space depth, for the generated world twin
};
TransOut vs_main(TransIn v) {
    TransOut o;
    float4 c = project(v.pos);
    o.pos = c;
    o.viewZ = c.w;
    o.colour = v.colour;
    return o;
}
float4 ps_main(TransOut i) : SV_TARGET {
    return i.colour;
}
