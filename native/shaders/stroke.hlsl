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
    float viewZ : VIEWZ;                 // clip w: view-space depth, perspective-correct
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

SegOut vs_main(SegIn v) {
    SegOut o;
    o.colour = v.colour;
    o.dash = v.dash;
    o.world = (v.layerFlags.y & 16u) >> 4;  // D3_STROKE_WORLD
    o.s = 0.0;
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
    if ((flags & 8u) != 0u) {
        // Spec 02 "Chevron depth": an overlay mark is pulled toward the camera
        // by its own depth slope across the half-width, plus one D24 LSB, so
        // the LESS_EQUAL test against a receding core passes across its width.
        // A vertex on the far plane (after the far clip above) is not pulled,
        // so the mark ends where its core is far-clipped (spec 02).
        float pull = abs(zb - za) / max(len, 1e-4) * hw + 1.0 / 16777216.0;
        if (c0.w < depthMap.w) za = max(za - pull, 0.0);
        if (c1.w < depthMap.w) zb = max(zb - pull, 0.0);
    }
    float width = 2.0 * hw;
    float arrowH = 2.6 * width;

    uint id = v.id;
    float2 px;
    bool atEnd;
    if (id < BODY_VERTS) {
        // The core ends at an arrow's base.
        float2 a2 = a, b2 = b;
        if (startCap == 2u) a2 = a + t * min(arrowH, len);
        if (endCap == 2u) b2 = b - t * min(arrowH, len);
        if (dot(b2 - a2, t) < 0.0) b2 = a2;
        uint tri = id / 3u, corner = id % 3u;
        // Triangles (a-, b-, b+) and (a-, b+, a+).
        atEnd = tri == 0u ? corner != 0u : corner == 1u;
        float k = tri == 0u ? (corner == 2u ? 1.0 : -1.0) : (corner == 0u ? -1.0 : 1.0);
        px = (atEnd ? b2 : a2) + side * (hw * k);
    } else {
        bool atStart = id < BODY_VERTS + DISC_VERTS;
        atEnd = !atStart;
        uint local = id - (atStart ? BODY_VERTS : BODY_VERTS + DISC_VERTS);
        uint cap = atStart ? startCap : endCap;
        float2 centre = atStart ? a : b;
        uint corner = local % 3u;
        if (cap == 2u) {
            if (local >= 3u) return o;
            float2 out_ = atStart ? -t : t;
            float2 base = centre - out_ * arrowH;
            px = corner == 0u ? centre : base + side * (1.5 * width * (corner == 1u ? 1.0 : -1.0));
        } else if (cap == 1u || cap == 3u || (atStart && startJoin)) {
            float r = cap == 3u ? width : hw;  // dot: diameter 2 x widthPx
            float angle = float(local / 3u + corner - 1u) * (6.2831853 / DISC_TRIS);
            px = corner == 0u ? centre : centre + r * float2(cos(angle), sin(angle));
        } else {
            return o;
        }
    }
    o.pos = from_pixel(px, atEnd ? zb : za, atEnd ? c1.w : c0.w);
    o.viewZ = atEnd ? c1.w : c0.w;  // the clamped w this vertex was built at
    o.s = atEnd ? s1 : s0;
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
