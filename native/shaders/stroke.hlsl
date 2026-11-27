// Stroke: one instance per StrokeSeg, expanded from SV_VertexID into a
// screen-aligned body quad plus a start disc (round join or cap) and an end
// cap (spec 02 § Strokes and caps). The segment is clipped to w >= near
// BEFORE dividing; a cut end is flat. Caps are built after projection, at the
// endpoint's depth, from the projected tangent and the reference-pixel scale.
Buffer<uint4> dashStyles : register(t1);  // DashStyle records: onM, offM, phaseM bits, kind

struct SegIn {
    float4 a : SEGA;              // p0, s0
    float4 b : SEGB;              // p1, s1
    float halfWidth : HALFWIDTH;  // reference pixels
    float4 colour : COLOR;        // linear, premultiplied
    uint dash : DASH;
    uint2 layerFlags : LAYERFLAGS;
    uint caps : CAPS;
    uint id : SV_VertexID;
};
struct SegOut {
    float4 pos : SV_POSITION;
    float4 colour : COLOR;
    float s : ARCLENGTH;          // perspective-correct, metres along the path
    nointerpolation uint dash : DASH;
    nointerpolation uint world : WORLD;  // the record's layer bit (flags & 16) >> 4
    // The world test's point (spec 02 § The depth test): the pixel and 1/w of the centreline point this
    // fragment is drawn for, or of a chevron mark's tip. Both are affine in screen space, so the
    // noperspective interpolation is exact.
    noperspective float3 testPt : TESTPT;
};

// Body (6) + start disc (16 triangles) + end disc (16 triangles).
#define BODY_VERTS 6
#define DISC_TRIS 16
#define DISC_VERTS 48

float2 to_pixel(float4 c) {
    float2 ndc = c.xy / c.w;
    return viewport.xy + float2(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5) * viewport.zw;
}
float4 from_pixel(float2 px, float ndcZ, float w) {
    float2 ndc = float2((px.x - viewport.x) / viewport.z * 2.0 - 1.0, 1.0 - (px.y - viewport.y) / viewport.w * 2.0);
    return float4(ndc * w, ndcZ * w, w);
}
// The segment's depth and arc length at screen fraction f of the way from its first end to its second
// (ends: NDC depth za/zb, clip w w0/w1, arc length s0/s1). Along a projected line 1/w, NDC depth and s/w
// are all affine in screen position. The ends themselves are returned exactly.
void at_fraction(float f, float za, float zb, float w0, float w1, float s0, float s1,
                 out float z, out float w, out float s) {
    if (f <= 0.0) { z = za; w = w0; s = s0; return; }
    if (f >= 1.0) { z = zb; w = w1; s = s1; return; }
    float i0 = (1.0 - f) / w0, i1 = f / w1;
    w = 1.0 / (i0 + i1);
    z = lerp(za, zb, f);
    s = (i0 * s0 + i1 * s1) * w;
}

SegOut vs_main(SegIn v) {
    SegOut o;
    o.colour = v.colour;
    o.dash = v.dash;
    o.world = (v.layerFlags.y & 16u) >> 4;  // D3_STROKE_WORLD
    o.s = 0.0;
    o.testPt = float3(0.0, 0.0, 1.0);
    o.pos = float4(0.0, 0.0, -1.0, 1.0);  // degenerate: outside the depth range

    float n = depthMap.x;
    float4 c0 = project(v.a.xyz), c1 = project(v.b.xyz);
    float s0 = v.a.w, s1 = v.b.w;
    uint flags = v.layerFlags.y;
    uint startCap = v.caps & 3u, endCap = (v.caps >> 2) & 3u;
    bool startJoin = (flags & 4u) != 0u;
    if (c0.w < n && c1.w < n) return o;
    if (c0.w < n) {
        float t = (n - c0.w) / (c1.w - c0.w);
        c0 = lerp(c0, c1, t);
        s0 = lerp(s0, s1, t);
        startCap = 0u;
        startJoin = false;
    } else if (c1.w < n) {
        float t = (n - c1.w) / (c0.w - c1.w);
        c1 = lerp(c1, c0, t);
        s1 = lerp(s1, s0, t);
        endCap = 0u;
    }
    c0.w = max(c0.w, n);
    c1.w = max(c1.w, n);
    if ((flags & 8u) != 0u) {
        // An overlay mark is clipped at the far plane here, before its depth
        // pull, so it ends exactly where the rasterizer far-clips its core.
        float f = depthMap.w;
        if (c0.w > f && c1.w > f) return o;
        if (c0.w > f) {
            float t = (c0.w - f) / (c0.w - c1.w);
            c0 = lerp(c0, c1, t);
            s0 = lerp(s0, s1, t);
            c0.w = f;
        } else if (c1.w > f) {
            float t = (c1.w - f) / (c1.w - c0.w);
            c1 = lerp(c1, c0, t);
            s1 = lerp(s1, s0, t);
            c1.w = f;
        }
    }
    c0.z = (c0.w - n) * depthMap.y;
    c1.z = (c1.w - n) * depthMap.y;

    float2 a = to_pixel(c0), b = to_pixel(c1);
    float za = c0.z / c0.w, zb = c1.z / c1.w;
    float2 d = b - a;
    float len = length(d);
    float2 t = len > 1e-4 ? d / len : float2(1.0, 0.0);
    float2 side = float2(-t.y, t.x);
    float hw = v.halfWidth * depthMap.z;
    // A path's own layers are ordered by depth ties against its opaque core: the halo (LESS, after the
    // core) must lose them and the chevrons (LESS_EQUAL) must win them. Rounding of a long, thin
    // segment's depth near 1 (the game's near plane is 0.05 m) spans a few D24 steps, so exact ties broke
    // both ways and striped long routes. Each side therefore keeps kLayerSteps steps of margin
    // (spec 02 "Path layer depth").
    const float kLayerSteps = 4.0 / 16777216.0;
    if ((flags & 8u) != 0u) {
        // Spec 02 "Chevron depth": an overlay mark is pulled toward the camera
        // by its own depth slope across the half-width, plus the layer margin, so
        // the LESS_EQUAL test against a receding core passes across its width.
        // A vertex on the far plane (after the far clip above) is not pulled,
        // so the mark ends where its core is far-clipped (spec 02).
        float pull = abs(zb - za) / max(len, 1e-4) * hw + kLayerSteps;
        if (c0.w < depthMap.w) za = max(za - pull, 0.0);
        if (c1.w < depthMap.w) zb = max(zb - pull, 0.0);
    } else if ((flags & 1u) == 0u) {
        // A blended stroke (a halo, or a translucent core over its own halo) is pushed away by the
        // margin, so it never shows through the opaque core it was emitted around.
        if (c0.w < depthMap.w) za = min(za + kLayerSteps, 1.0);
        if (c1.w < depthMap.w) zb = min(zb + kLayerSteps, 1.0);
    }
    float width = 2.0 * hw;
    float arrowH = 2.6 * width;
    // The core ends at an arrow's base, and the arrow's base corners sit there too. Both take the
    // segment's own depth and arc length at that screen point (at_fraction), not the tip's: on one long
    // receding segment the tip can be tens of metres behind the base, and a world-layer core built at
    // the tip's depth was hidden by the game's surface just under it. The fraction stays on the segment.
    float arrowF = saturate(arrowH / max(len, 1e-4));

    uint id = v.id;
    float2 px;
    float f;  // the vertex's screen fraction along the segment, for its depth and arc length
    if (id < BODY_VERTS) {
        float fa = startCap == 2u ? arrowF : 0.0;
        float fb = endCap == 2u ? 1.0 - arrowF : 1.0;
        if (fb < fa) fb = fa;
        uint tri = id / 3u, corner = id % 3u;
        // Triangles (a-, b-, b+) and (a-, b+, a+).
        bool atEnd = tri == 0u ? corner != 0u : corner == 1u;
        float k = tri == 0u ? (corner == 2u ? 1.0 : -1.0) : (corner == 0u ? -1.0 : 1.0);
        f = atEnd ? fb : fa;
        px = (f <= 0.0 ? a : f >= 1.0 ? b : lerp(a, b, f)) + side * (hw * k);  // capless ends exactly as before
    } else {
        bool atStart = id < BODY_VERTS + DISC_VERTS;
        uint local = id - (atStart ? BODY_VERTS : BODY_VERTS + DISC_VERTS);
        uint cap = atStart ? startCap : endCap;
        float2 centre = atStart ? a : b;
        uint corner = local % 3u;
        f = atStart ? 0.0 : 1.0;
        if (cap == 2u) {
            if (local >= 3u) return o;
            float2 out_ = atStart ? -t : t;
            float2 base = centre - out_ * arrowH;
            if (corner != 0u) f = atStart ? arrowF : 1.0 - arrowF;
            px = corner == 0u ? centre : base + side * (1.5 * width * (corner == 1u ? 1.0 : -1.0));
        } else if (cap == 1u || cap == 3u || (atStart && startJoin)) {
            float r = cap == 3u ? width : hw;  // dot: diameter 2 x widthPx
            float angle = float(local / 3u + corner - 1u) * (6.2831853 / DISC_TRIS);
            px = corner == 0u ? centre : centre + r * float2(cos(angle), sin(angle));
        } else {
            return o;
        }
    }
    float z, w, s;
    at_fraction(f, za, zb, c0.w, c1.w, s0, s1, z, w, s);
    o.pos = from_pixel(px, z, w);
    o.s = s;
    // A screen-width stroke is a line drawn wide: the world test reads the scene depth at the centreline
    // point under the fragment (f's point; a disc and its centre share the endpoint), so a route just
    // above a surface keeps its whole width wherever its line is visible. A chevron mark is tested at
    // its tip: the producer emits each mark as wing → tip, then tip → wing with joinAtStart (spec 03).
    float2 tp = f <= 0.0 ? a : f >= 1.0 ? b : lerp(a, b, f);
    float tw = w;
    if ((flags & 8u) != 0u) {
        bool tipAtStart = (flags & 4u) != 0u;
        tp = tipAtStart ? a : b;
        tw = tipAtStart ? c0.w : c1.w;
    }
    o.testPt = float3(tp, 1.0 / tw);
    return o;
}

// The world layer's scene-depth test (spec 02 § The depth test): the base build
// appends its definition after this source; it runs after the dash discard.
void d3_world_test(SegOut i);
float4 ps_main(SegOut i) : SV_TARGET {
    if (i.dash != 0xFFFFu) {
        uint4 d = dashStyles.Load(int(i.dash));
        float on = asfloat(d.x), period = on + asfloat(d.y);
        // kind 0 (dash) cuts the core; chevrons are separate overlay segments.
        if (d.w == 0u && period > 0.0) {
            float u = i.s - asfloat(d.z);
            if (u - period * floor(u / period) >= on) discard;
        }
    }
    d3_world_test(i);
    return i.colour;
}
