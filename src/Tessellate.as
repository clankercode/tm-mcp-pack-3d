namespace Draw3D {
    class TessRange {
        uint first, count, flags, order;
        float distanceSq;
        uint64 sceneSeq;
        int opCmp(const TessRange@ other) const {
            if (distanceSq != other.distanceSq) return distanceSq > other.distanceSq ? -1 : 1;
            if (sceneSeq != other.sceneSeq) return sceneSeq < other.sceneSeq ? -1 : 1;
            return order < other.order ? -1 : order > other.order ? 1 : 0;
        }
    }

    class TessStroke {
        vec4 p0s0, p1s1;
        float halfWidth;
        uint rgba;
        uint16 dash, caps;
        uint8 layer, flags;
    }

    class TessDash {
        float onM, offM, phaseM;
        uint kind;
    }

    // Toward the light, from the camera's upper left (spec 02 § Colour): normalize(−screenRight + screenUp −
    // forward), as the DLL derives it from the wire matrix. cam.right is the direction in which clip x
    // grows; Camera-convention w < 0 makes that screen LEFT, so −screenRight is +cam.right. cam.up is screen
    // up. Light_UpperLeftThroughWireMatrix re-derives the DLL's light from the wire floats and checks it.
    vec3 TessLight(CamSnap@ c) {
        return (c.right + c.up - c.dir).Normalized();
    }

    vec3 TessSide(const vec3 &in n) {
        return Math::Cross(n, Math::Abs(n.y) < 0.9f ? vec3(0, 1, 0) : vec3(1, 0, 0)).Normalized();
    }

    // Tube frames for one immutable path revision, held by its PathObj (no per-frame keys or lookups).
    // Edits replace the object; the geometry identity check guards against any reused object.
    class TessCache {
        PathGeom@ geom;
        array<vec3> tangent, side;

        void TubeFrames() {
            if (!tangent.IsEmpty()) return;
            tangent.Resize(geom.cum.Length);
            side.Resize(geom.cum.Length);
            for (uint i = 0; i < geom.cum.Length; i++) {
                vec3 p, n;
                Sample(geom, geom.cum[i], p, n);
                tangent[i] = n;
                // Project the previous radial direction onto the new tangent plane to limit twist.
                vec3 u = i == 0 ? vec3() : side[i - 1] - n * Math::Dot(side[i - 1], n);
                side[i] = u.LengthSquared() > 1e-8f ? u.Normalized() : TessSide(n);
            }
            if (geom.closed) {
                uint last = geom.cum.Length - 1;
                vec3 n = tangent[0];
                float twist = Math::Atan2(Math::Dot(Math::Cross(side[last], side[0]), n), Math::Dot(side[last], side[0]));
                for (uint i = 1; i < last; i++) {
                    float a = twist * float(geom.cum[i] / geom.length);
                    side[i] = side[i] * Math::Cos(a) + Math::Cross(tangent[i], side[i]) * Math::Sin(a);
                }
                side[last] = side[0];
            }
        }
    }

    const uint kTubeSides = 8;
    const uint kSphereSlices = 16, kSphereStacks = 8;
    // Chevrons()' span skip: margin (m) on its midpoint tests, far above the double rounding of path distances.
    const double kChevronSkipSlackM = 1e-6;

    const uint kSphereVertices = kSphereSlices * (kSphereStacks - 1) * 6;

    class TessCount {
        uint solid, trans, strokes, dashes;
        bool fits = true;
    }

    class TessRoute {
        double lo, hi;
        bool loop;
        uint start, end;
    }

    class Tessellator {
        array<vec3> solid, trans;
        array<uint> normals, solidColors, transColors;
        array<TessRange@> ranges;
        array<TessStroke@> strokes;
        array<TessDash@> dashes;
        private array<TessStroke@> strokePool;
        private array<TessRange@> rangePool;
        private array<TessDash@> dashPool;
        private array<vec3> sphereMesh, corners;
        private array<vec2> tubeCircle;
        private TessCount@ scratchCount = TessCount();
        private TessRoute@ scratchRoute = TessRoute();
        private CamSnap@ cam;
        private vec3 light;
        private vec4 color, dark;
        private uint8 layer;
        private uint8 worldLayer; // 1 while the object being emitted is on a "world" scene (R77)
        // A cache fragment is built alone: its first stroke layer and dash index continue the frame's prefix.
        uint8 layerBase;
        uint dashBase;
        private uint solidCap, transCap, strokeCap;
        uint degenerate; // drawable objects skipped this build for unusable geometry (a zero ring normal)
        // Perf step 2: Chevrons() skips spans that hold no mark midpoint before projecting them. Tests turn it
        // off to compare against the unskipped loop (the skip must not change a byte).
        bool chevronSkipEmptySpans = true;
        uint chevronSpansVisited;  // spans the chevron loop entered (a work counter for tests; never reset here)

        void Build(FrameSnapshot@ s, uint &out budgetSkipped) {
            @cam = s.cam;
            light = TessLight(cam);
            dark = SrgbToLinear(VectorDark(1));
            solid.Resize(0); normals.Resize(0); solidColors.Resize(0);
            trans.Resize(0); transColors.Resize(0);
            strokes.Resize(0); ranges.Resize(0); dashes.Resize(0);
            layer = 0;
            layerBase = 0;
            dashBase = 0;
            budgetSkipped = 0;
            degenerate = 0;
            TessCount@ n = scratchCount;
            TessRoute@ route = scratchRoute;
            for (uint i = 0; i < s.objs.Length; i++) {
                auto e = s.objs[i];
                if (!Drawable(e)) continue;
                auto path = cast<PathObj>(e.o);
                bool routed = path !is null && Route(e, path, route);
                CountObject(e, path, routed ? route : null, n);
                if (!n.fits) {
                    // Only objects that would have drawn are skipped by the budget (not callouts or culled).
                    for (uint j = i; j < s.objs.Length; j++) if (Drawable(s.objs[j])) budgetSkipped++;
                    break;
                }

                Reserve(n);
                uint first = trans.Length;
                uint flags = Emit(e, path, routed ? route : null);
                // The range covers what was emitted, never the pre-count (the writer checks coverage too).
                if (trans.Length > first) AddRange(first, trans.Length - first, flags, i, e);
            }
            ranges.SortAsc();
            @cam = null;
        }

        // One object's geometry, appended to the arrays; returns its translucent range flags, with the
        // scene's layer bit (R77) applied to the range and to everything emitted below.
        private uint Emit(EvalObj@ e, PathObj@ path, TessRoute@ route) {
            worldLayer = e.scene !is null && e.scene.layer == "world" ? uint8(1) : uint8(0);
            uint flags = EmitKind(e, path, route);
            return worldLayer != 0 ? flags | kRangeWorld : flags;
        }

        private uint EmitKind(EvalObj@ e, PathObj@ path, TessRoute@ route) {
            color = SrgbToLinear(e.color);
            color.w *= e.alpha;
            if (e.o.kind == "box") return Box(e, cast<BoxObj>(e.o));
            if (e.o.kind == "sphere") return Sphere(e, cast<SphereObj>(e.o));
            if (e.o.kind == "ring") { Ring(e, cast<RingObj>(e.o)); return 0; }
            if (route !is null) return Path(e, path, route);
            return 0;
        }

        void AddRange(uint first, uint count, uint flags, uint order, EvalObj@ e) {
            uint r = ranges.Length;
            if (r == rangePool.Length) rangePool.InsertLast(TessRange());
            auto range = rangePool[r];
            range.first = first;
            range.count = count;
            range.flags = flags;
            range.order = order;
            range.distanceSq = (e.center - cam.pos).LengthSquared();
            range.sceneSeq = e.sceneSeq;
            ranges.InsertLast(range);
        }

        // The frame-cache seams (PacketCache.as): admission uses the same Drawable / Route / count rules as Build.
        bool IsDrawable(EvalObj@ e) { return Drawable(e); }
        void SetCamera(CamSnap@ c) {
            @cam = c;
            if (c !is null) light = TessLight(c);
            dark = SrgbToLinear(VectorDark(1));
        }
        // Counts one object with nothing before it; returns false when it is not routed (nothing to draw).
        void CountAlone(EvalObj@ e, TessCount@ n) {
            ResetArrays();
            auto path = cast<PathObj>(e.o);
            auto route = scratchRoute;
            bool routed = path !is null && Route(e, path, route);
            CountObject(e, path, routed ? route : null, n);
        }
        // Tessellates one object alone, continuing the given stroke layer and dash index; returns range flags.
        uint EmitAlone(EvalObj@ e, uint8 baseLayer, uint baseDash) {
            ResetArrays();
            layer = baseLayer;
            layerBase = baseLayer;
            dashBase = baseDash;
            auto path = cast<PathObj>(e.o);
            auto route = scratchRoute;
            bool routed = path !is null && Route(e, path, route);
            TessCount@ n = scratchCount;
            CountObject(e, path, routed ? route : null, n);
            Reserve(n);
            return Emit(e, path, routed ? route : null);
        }
        uint8 Layer() { return layer; }

        // ---- Perf step 1: path slices (PacketCache.as) -------------------------------------------------------
        // A screen path emits, per stroke layer (halo, core), one record per span of the revealed route [lo, hi].
        // Every record strictly between the first and last span of a layer depends only on the object (points,
        // width, colour, layer byte, dash index): not on lo/hi, the dash phase or the camera. Its flags are the
        // layer's base flags | kStrokeJoin (a > lo), and its caps are 0. So the cache encodes those records ONCE
        // for the whole route and slices them; each tick re-encodes only the first and last record of each layer
        // and the dash record (its phase). The bytes equal ScreenLayer's. A chevron path's marks (perf step 2)
        // depend on the camera and phase as well: ChevronMarks generates them alone, and the cache appends them.

        bool SliceablePath(EvalObj@ e) {
            auto path = cast<PathObj>(e.o);
            return path !is null && path.style == "screen" && path.geom !is null;
        }

        bool ChevronPath(EvalObj@ e) {
            auto path = cast<PathObj>(e.o);
            return path !is null && path.dash !is null && path.dash.kind == "chevron";
        }

        // Perf step 2: a sliceable chevron path's marks alone, as Path() emits them after the core layer:
        // into `strokes` (cleared first), the layer counter continuing from afterCore (the core layer's byte),
        // flags as the core's | Overlay. Needs SetCamera. Returns the number of overlay strokes.
        uint ChevronMarks(EvalObj@ e, TessRoute@ route, uint8 afterCore) {
            auto path = cast<PathObj>(e.o);
            strokes.Resize(0);
            color = SrgbToLinear(e.color);
            color.w *= e.alpha;
            worldLayer = e.scene !is null && e.scene.layer == "world" ? uint8(1) : uint8(0);
            layer = afterCore;
            uint flags = color.w >= 1 ? kStrokeOpaque : 0;
            Chevrons(path.geom, path, route.lo, route.hi, e.dashPhase, flags | kStrokeOverlay);
            return strokes.Length;
        }

        // The chevron strokes ChevronMarks left in `strokes`, encoded as 48-byte records (Packet.as order).
        void EncodeStrokes(MemoryBuffer@ mb) {
            for (uint i = 0; i < strokes.Length; i++) {
                auto s = strokes[i];
                mb.Write(s.p0s0.x); mb.Write(s.p0s0.y); mb.Write(s.p0s0.z); mb.Write(s.p0s0.w);
                mb.Write(s.p1s1.x); mb.Write(s.p1s1.y); mb.Write(s.p1s1.z); mb.Write(s.p1s1.w);
                mb.Write(s.halfWidth);
                mb.Write(s.rgba);
                mb.Write(s.dash);
                mb.Write(s.layer);
                mb.Write(s.flags);
                mb.Write(s.caps);
                mb.Write(uint16(0));
            }
        }

        // The layers a sliceable path emits, in order: halo first when drawn. Base flags exclude NewLayer/Join.
        uint PathLayers(EvalObj@ e, array<float> &out widths, array<uint> &out rgbas, array<uint> &out flags) {
            auto path = cast<PathObj>(e.o);
            color = SrgbToLinear(e.color);
            color.w *= e.alpha;
            worldLayer = e.scene !is null && e.scene.layer == "world" ? uint8(1) : uint8(0);
            widths.Resize(0); rgbas.Resize(0); flags.Resize(0);
            if (path.halo && path.haloOpacity > 0) {
                vec4 ink = dark;
                ink.w = color.w * path.haloOpacity;
                widths.InsertLast(path.haloWidthPx);
                rgbas.InsertLast(PacketRGBA(ink));
                flags.InsertLast(0);
            }
            widths.InsertLast(path.widthPx);
            rgbas.InsertLast(PacketRGBA(color));
            flags.InsertLast(color.w >= 1 ? kStrokeOpaque : 0);
            return widths.Length;
        }

        // One stroke record of a sliceable path (ScreenLayer's body), encoded into mb. flagsBase excludes
        // NewLayer/Join; the world bit is added as Stroke() does.
        void EncodePathRecord(MemoryBuffer@ mb, PathGeom@ g, uint i, double a, double b, float width, uint rgba,
                              uint16 dash, uint8 lyr, uint flags, uint caps) {
            vec3 p0 = SpanPoint(g, i, a), p1 = SpanPoint(g, i, b);
            mb.Write(p0.x); mb.Write(p0.y); mb.Write(p0.z); mb.Write(float(a));
            mb.Write(p1.x); mb.Write(p1.y); mb.Write(p1.z); mb.Write(float(b));
            mb.Write(width * 0.5f);
            mb.Write(rgba);
            mb.Write(dash);
            mb.Write(lyr);
            mb.Write(uint8(worldLayer != 0 ? flags | kStrokeWorld : flags));
            mb.Write(uint16(caps));
            mb.Write(uint16(0));
        }

        // The route of a sliceable path this tick (reveal, caps from the camera); false: nothing to draw.
        bool PathRoute(EvalObj@ e, TessRoute@ route) {
            auto path = cast<PathObj>(e.o);
            return path !is null && Route(e, path, route);
        }
        uint SpanIndexAt(PathGeom@ g, double s) { return SpanAt(g, s); }
        uint PathSpanCount(PathGeom@ g, double lo, double hi) { return SpanCount(g, lo, hi); }

        private void ResetArrays() {
            solid.Resize(0); normals.Resize(0); solidColors.Resize(0);
            trans.Resize(0); transColors.Resize(0);
            strokes.Resize(0); ranges.Resize(0); dashes.Resize(0);
            layer = 0;
            worldLayer = 0;
            layerBase = 0;
            dashBase = 0;
            degenerate = 0;
        }

        private bool Drawable(EvalObj@ e) {
            return (e.state == kStOnscreen || e.state == kStPartial || e.state == kStTooSmall)
                && e.alpha * e.color.w > 0 && e.o.kind != "callout";
        }

        // Standalone counting seam; Build uses the same counters against the admitted frame prefix.
        TessCount@ Count(EvalObj@ e, CamSnap@ c) {
            @cam = c;
            auto n = TessCount();
            auto path = cast<PathObj>(e.o);
            auto route = TessRoute();
            if (Drawable(e)) CountObject(e, path, path !is null && Route(e, path, route) ? route : null, n);
            @cam = null;
            return n;
        }

        private void CountObject(EvalObj@ e, PathObj@ path, TessRoute@ route, TessCount@ n) {
            n.solid = 0; n.trans = 0; n.strokes = 0; n.dashes = 0;
            n.fits = true;
            float alpha = e.color.w * e.alpha;
            if (e.o.kind == "box") CountBox(cast<BoxObj>(e.o), alpha, n);
            else if (e.o.kind == "sphere") CountSphere(e, cast<SphereObj>(e.o), alpha, n);
            else if (e.o.kind == "ring") CountRing(e, cast<RingObj>(e.o), alpha, n);
            else if (route !is null) {
                if (path.style == "tube") CountTube(path, route, e.dashPhase, alpha, n);
                else CountScreen(path, route, e.dashPhase, n);
            }
            n.fits = n.fits && Fits(n);
        }

        private void CountBox(BoxObj@ o, float alpha, TessCount@ n) {
            if (o.fill && o.fillOpacity > 0) CountVerts(n, 36, alpha * o.fillOpacity);
            if (o.outline) { n.strokes = 12; n.dashes = o.outlineDash is null ? 0 : 1; }
        }

        private void CountSphere(EvalObj@ e, SphereObj@ o, float alpha, TessCount@ n) {
            CountVerts(n, kSphereVertices, alpha);
            if (o.outlinePx > 0 && (cam.pos - e.center).Length() > SphereRadius(e, o)) n.strokes = 48;
        }

        private void CountRing(EvalObj@ e, RingObj@ o, float alpha, TessCount@ n) {
            vec3 axis;
            if (alpha * e.pulseAlpha > 0 && RingAxis(o, axis)) n.strokes = 48;
        }

        private void CountVerts(TessCount@ n, uint count, float alpha) {
            if (alpha >= 1) n.solid += count;
            else n.trans += count;
        }

        private bool Fits(TessCount@ n) {
            uint ns = solid.Length + n.solid, nt = trans.Length + n.trans;
            uint nl = strokes.Length + n.strokes, nd = dashes.Length + n.dashes;
            uint nr = ranges.Length + (n.trans > 0 ? 1 : 0);
            return ns <= kMaxSolidVertices && nt <= kMaxTranslucentVertices && nl <= kMaxStrokeSegments && nd <= kDashNone
                && PacketLength(ns, nt, nr, nl, nd) <= kPacketMaxBytes;
        }

        private void Reserve(TessCount@ n) {
            uint ns = solid.Length + n.solid, nt = trans.Length + n.trans, nl = strokes.Length + n.strokes;
            // Openplanet arrays grow to their requested size; reserve geometrically before appending.
            if (ns > solidCap) {
                solidCap = Math::Min(kMaxSolidVertices, Math::Max(ns, Math::Max(uint(256), solidCap * 2)));
                solid.Reserve(solidCap); normals.Reserve(solidCap); solidColors.Reserve(solidCap);
            }
            if (nt > transCap) {
                transCap = Math::Min(kMaxTranslucentVertices, Math::Max(nt, Math::Max(uint(256), transCap * 2)));
                trans.Reserve(transCap); transColors.Reserve(transCap);
            }
            if (nl > strokeCap) {
                strokeCap = Math::Min(kMaxStrokeSegments, Math::Max(nl, Math::Max(uint(256), strokeCap * 2)));
                strokes.Reserve(strokeCap); strokePool.Reserve(strokeCap);
            }
        }

        private TessCache@ Cache(PathObj@ p) {
            if (p.tessCache is null || p.tessCache.geom !is p.geom) {
                @p.tessCache = TessCache();
                @p.tessCache.geom = p.geom;
            }
            return p.tessCache;
        }

        private void Vertex(const vec3 &in p, const vec3 &in n) {
            int x = PacketSnorm(n.x), y = PacketSnorm(n.y), z = PacketSnorm(n.z);
            if (color.w >= 1) {
                solid.InsertLast(p);
                // The packed normal's fourth byte is the world layer (ABI 1.1: solid byte 15).
                normals.InsertLast((uint(x) & 255) | ((uint(y) & 255) << 8) | ((uint(z) & 255) << 16)
                    | (uint(worldLayer) << 24));
                solidColors.InsertLast(PacketRGBA(color));
            } else {
                trans.InsertLast(p);
                // The shader normalizes the packed SNORM. Use that same normal for baked lighting.
                float shade = x == 0 && y == 0 && z == 0 ? 1.0f
                    : 0.55f + 0.45f * Math::Max(0.0f, Math::Dot(vec3(x, y, z).Normalized(), light));
                transColors.InsertLast(PacketRGBA(color, shade));
            }
        }

        private void Tri(const vec3 &in a, const vec3 &in b, const vec3 &in c,
                         const vec3 &in na = vec3(), const vec3 &in nb = vec3(), const vec3 &in nc = vec3()) {
            Vertex(a, na); Vertex(b, nb); Vertex(c, nc);
        }

        private uint16 DashOf(Dash@ d, float phase) {
            if (d is null) return kDashNone;
            uint i = dashes.Length;
            if (i == dashPool.Length) dashPool.InsertLast(TessDash());
            auto dash = dashPool[i];
            dash.onM = d.onM;
            dash.offM = d.offM;
            dash.phaseM = phase;
            dash.kind = d.kind == "chevron" ? 1 : 0;
            dashes.InsertLast(dash);
            return uint16(dashBase + i);
        }

        private void Stroke(const vec3 &in a, const vec3 &in b, double sa, double sb, float width,
                            uint rgba, uint16 dash, uint flags, uint caps = 0) {
            if ((flags & kStrokeNewLayer) != 0) layer++;
            uint i = strokes.Length;
            if (i == strokePool.Length) strokePool.InsertLast(TessStroke());
            auto stroke = strokePool[i];
            stroke.p0s0 = vec4(a.x, a.y, a.z, float(sa));
            stroke.p1s1 = vec4(b.x, b.y, b.z, float(sb));
            stroke.halfWidth = width * 0.5f;
            stroke.rgba = rgba;
            stroke.dash = dash;
            stroke.layer = layer;
            stroke.flags = uint8(worldLayer != 0 ? flags | kStrokeWorld : flags);
            stroke.caps = uint16(caps);
            strokes.InsertLast(stroke);
        }

        private uint Box(EvalObj@ e, BoxObj@ o) {
            vec3 size = o.oriented ? o.size : o.max - o.min;
            mat4 rot;
            if (o.oriented) rot = BoxRotation(o);
            corners.Resize(8);
            for (uint i = 0; i < 8; i++) {
                vec3 p = size * vec3((i & 1) == 0 ? -0.5f : 0.5f, (i & 2) == 0 ? -0.5f : 0.5f, (i & 4) == 0 ? -0.5f : 0.5f);
                corners[i] = e.center + (o.oriented ? VectorDirection(rot, p) : p);
            }
            vec3 eye = cam.pos - e.center;
            if (o.oriented) eye = VectorDirection(mat4::Inverse(rot), eye);
            bool inside = Math::Abs(eye.x) < size.x * 0.5f && Math::Abs(eye.y) < size.y * 0.5f && Math::Abs(eye.z) < size.z * 0.5f;
            float alpha = color.w;
            if (o.fill && o.fillOpacity > 0) {
                color.w *= o.fillOpacity;
                for (uint f = 0; f < 24; f += 4) {
                    vec3 a = corners[kVectorBoxFaces[f]], b = corners[kVectorBoxFaces[f + 1]];
                    vec3 c = corners[kVectorBoxFaces[f + 2]], d = corners[kVectorBoxFaces[f + 3]];
                    // The solid pipeline always culls back faces; reverse an opaque enclosure's shell.
                    if (inside && color.w >= 1) { Tri(a, c, b); Tri(a, d, c); }
                    else { Tri(a, b, c); Tri(a, c, d); }
                }
                color.w = alpha;
            }
            if (o.outline) {
                uint16 dash = DashOf(o.outlineDash, e.dashPhase);
                color.w *= 0.95f;
                uint flags = kStrokeNewLayer, rgba = PacketRGBA(color);
                for (uint i = 0; i < 8; i++) {
                    for (uint bit = 1; bit <= 4; bit *= 2) {
                        if ((i & bit) != 0) continue;
                        vec3 a = corners[i], b = corners[i | bit];
                        Stroke(a, b, 0, PathEdgeLength(a, b), o.outlineWidthPx, rgba, dash, flags);
                        flags &= ~uint(kStrokeNewLayer);
                    }
                }
            }
            return inside ? kRangeCullFront : 0;
        }

        private vec3 SphereNormal(uint stack, uint slice) {
            if (stack == 0) return vec3(0, -1, 0);
            if (stack == kSphereStacks) return vec3(0, 1, 0);
            float lat = Math::PI * (float(stack) / kSphereStacks - 0.5f);
            float lon = 2 * Math::PI * (float(slice % kSphereSlices) / kSphereSlices);
            return vec3(Math::Cos(lat) * Math::Cos(lon), Math::Sin(lat), Math::Cos(lat) * Math::Sin(lon));
        }

        // flip reverses each triangle, so an opaque shell around the camera faces inward (back faces cull).
        private void SphereAt(const vec3 &in center, float radius, bool flip = false) {
            if (sphereMesh.IsEmpty()) {
                for (uint j = 0; j < kSphereStacks; j++) {
                    for (uint i = 0; i < kSphereSlices; i++) {
                        vec3 a = SphereNormal(j, i), b = SphereNormal(j + 1, i);
                        vec3 c = SphereNormal(j + 1, i + 1), d = SphereNormal(j, i + 1);
                        if (j + 1 < kSphereStacks) { sphereMesh.InsertLast(a); sphereMesh.InsertLast(b); sphereMesh.InsertLast(c); }
                        if (j > 0) { sphereMesh.InsertLast(a); sphereMesh.InsertLast(c); sphereMesh.InsertLast(d); }
                    }
                }
            }
            for (uint i = 0; i < sphereMesh.Length; i += 3) {
                vec3 a = sphereMesh[i], b = sphereMesh[flip ? i + 2 : i + 1], c = sphereMesh[flip ? i + 1 : i + 2];
                Vertex(center + a * radius, a);
                Vertex(center + b * radius, b);
                Vertex(center + c * radius, c);
            }
        }

        private float SphereRadius(EvalObj@ e, SphereObj@ o) {
            return Math::Max(o.radiusM, o.minRadiusPx * cam.pxScale * Math::Max(0.0f, e.depth) / cam.focalPx);
        }

        private uint Sphere(EvalObj@ e, SphereObj@ o) {
            float radius = SphereRadius(e, o);
            vec3 eye = cam.pos - e.center;
            float d = eye.Length();
            // R55: from inside, cull front faces as boxes do, so an enclosing sphere stays visible. A
            // translucent range sets cullFront; the opaque pipeline always culls back, so reverse its shell.
            bool inside = !(d > radius);
            SphereAt(e.center, radius, inside && color.w >= 1);
            if (inside) return kRangeCullFront;
            if (!(o.outlinePx > 0)) return 0;
            vec3 n = eye / d;
            float h = radius * radius / d;
            vec4 ink = dark;
            ink.w = color.w;
            Circle(e.center + n * h, n, Math::Sqrt(Math::Max(0.0f, radius * radius - h * h)), o.outlinePx, ink);
            return 0;
        }

        private void Circle(const vec3 &in center, const vec3 &in n, float radius, float width, const vec4 &in ink) {
            vec3 u = TessSide(n) * radius, v = Math::Cross(n, u);
            vec3 start = center + u, a = start;
            uint flags = (ink.w >= 1 ? kStrokeOpaque : 0) | kStrokeJoin | kStrokeNewLayer;
            uint rgba = PacketRGBA(ink);
            double s = 0;
            for (uint i = 1; i <= 48; i++) {
                float angle = 2 * Math::PI * (float(i) / 48);
                vec3 b = i == 48 ? start : center + u * Math::Cos(angle) + v * Math::Sin(angle);
                double next = s + PathEdgeLength(a, b);
                Stroke(a, b, s, next, width, rgba, kDashNone, flags);
                flags &= ~uint(kStrokeNewLayer);
                a = b;
                s = next;
            }
        }

        // The ring's unit axis (an unnormalized axis draws an ellipse; a zero one gives NaN). Scale by the
        // largest component first so tiny normals still normalize; anything left unusable is degenerate.
        private bool RingAxis(RingObj@ o, vec3 &out axis) {
            vec3 n = o.normal;
            float m = Math::Max(Math::Abs(n.x), Math::Max(Math::Abs(n.y), Math::Abs(n.z)));
            axis = m > 0 && Finite(m) ? n / m : vec3();
            float len = axis.Length();
            axis = len > 0 && Finite(len) ? axis / len : vec3();
            return Finite(axis) && axis.LengthSquared() > 0.5f;
        }

        private void Ring(EvalObj@ e, RingObj@ o) {
            vec3 axis;
            if (!RingAxis(o, axis)) { degenerate++; return; }
            color.w *= e.pulseAlpha;
            if (color.w > 0) Circle(e.center, axis, o.radiusM * e.pulse, o.widthPx, color);
        }

        private bool Route(EvalObj@ e, PathObj@ path, TessRoute@ route) {
            if (!(e.reveal > 0) || path.geom is null) return false;
            auto g = path.geom;
            bool fromEnd = path.reveal !is null && path.reveal.from == "end";
            route.lo = fromEnd ? (1.0 - e.reveal) * g.length : 0.0;
            route.hi = fromEnd ? g.length : e.reveal * g.length;
            route.loop = g.closed && e.reveal >= 1;
            route.start = 0;
            route.end = 0;
            if (!route.loop) {
                route.start = CapOf(path.startCap, g, route.lo);
                route.end = CapOf(path.endCap, g, route.hi);
            }
            return route.hi > route.lo;
        }

        private void CountScreen(PathObj@ path, TessRoute@ route, float phase, TessCount@ n) {
            uint spans = SpanCount(path.geom, route.lo, route.hi);
            n.strokes = spans * (path.halo && path.haloOpacity > 0 ? 2 : 1);
            n.dashes = path.dash is null ? 0 : 1;
            if (path.dash !is null && path.dash.kind == "chevron")
                Chevrons(path.geom, path, route.lo, route.hi, phase, 0, n);
        }

        private uint Path(EvalObj@ e, PathObj@ path, TessRoute@ route) {
            auto g = path.geom;
            double lo = route.lo, hi = route.hi;
            bool loop = route.loop;
            uint start = route.start, end = route.end;
            if (path.style == "tube") {
                Tube(Cache(path), path, lo, hi, loop, start, end, e.dashPhase);
                return kRangeSingle;
            }
            if (path.halo && path.haloOpacity > 0) {
                vec4 ink = dark;
                ink.w = color.w * path.haloOpacity;
                ScreenLayer(g, lo, hi, loop, start, end, path.haloWidthPx, PacketRGBA(ink), kDashNone, 0);
            }
            uint flags = color.w >= 1 ? kStrokeOpaque : 0;
            // Native coverage uses (s - phaseM). Chevrons keep the core continuous (kind 1 in the shader).
            uint16 dash = DashOf(path.dash, e.dashPhase);
            ScreenLayer(g, lo, hi, loop, start, end, path.widthPx, PacketRGBA(color), dash, flags);
            if (path.dash !is null && path.dash.kind == "chevron")
                Chevrons(g, path, lo, hi, e.dashPhase, flags | kStrokeOverlay);
            return 0;
        }

        private uint CapOf(const string &in kind, PathGeom@ g, double s) {
            if (kind == "none") return 0;
            vec3 p, t;
            Sample(g, s, p, t);
            vec2 px;
            float w;
            if (!ProjectCam(cam, p, px, w) || w > -cam.nearZ || w < -cam.farZ) return 0;
            vec4 v = cam.viewport;
            if (px.x < v.x || px.x > v.x + v.z || px.y < v.y || px.y > v.y + v.w) return 0;
            return kind == "round" ? 1 : kind == "arrow" ? 2 : 3;
        }

        private uint SpanAt(PathGeom@ g, double s) {
            uint lo = 0, hi = g.cum.Length - 1;
            while (hi - lo > 1) {
                uint mid = lo + (hi - lo) / 2;
                if (g.cum[mid] <= s) lo = mid;
                else hi = mid;
            }
            return lo;
        }

        private uint SpanCount(PathGeom@ g, double lo, double hi) {
            if (hi <= lo) return 0;
            uint last = SpanAt(g, hi);
            return last - SpanAt(g, lo) + (g.cum[last] == hi ? 0 : 1);
        }

        private vec3 SpanPoint(PathGeom@ g, uint i, double s) {
            vec3 a = g.pts[i], b = g.pts[(i + 1) % g.pts.Length];
            double t = (s - g.cum[i]) / (g.cum[i + 1] - g.cum[i]);
            return vec3(float(double(a.x) + (double(b.x) - double(a.x)) * t),
                        float(double(a.y) + (double(b.y) - double(a.y)) * t),
                        float(double(a.z) + (double(b.z) - double(a.z)) * t));
        }

        private void ScreenLayer(PathGeom@ g, double lo, double hi, bool loop, uint start, uint end,
                                 float width, uint rgba, uint16 dash, uint flags) {
            flags |= kStrokeNewLayer;
            for (uint i = SpanAt(g, lo); i + 1 < g.cum.Length && g.cum[i] < hi; i++) {
                double a = lo > g.cum[i] ? lo : g.cum[i], b = hi < g.cum[i + 1] ? hi : g.cum[i + 1];
                uint caps = (a == lo ? start : 0) | (b == hi ? end << 2 : 0);
                Stroke(SpanPoint(g, i, a), SpanPoint(g, i, b), a, b, width, rgba, dash,
                    flags | (loop || a > lo ? kStrokeJoin : 0), caps);
                flags &= ~uint(kStrokeNewLayer);
            }
        }

        private double OnStart(double s, double phase, double period) {
            return phase + FloorD((s - phase) / period) * period;
        }

        // Move a point in screen pixels and give it the centreline depth at that offset. Offset signs
        // follow ProjectCam (the positive clip rows are divided by negative Camera-convention w).
        private vec3 ChevronWing(const vec3 &in tip, const vec2 &in offset, float depth, float wingDepth) {
            return cam.pos + (tip - cam.pos) * (wingDepth / depth)
                - cam.right * (offset.x * wingDepth / cam.focalPxX) - cam.up * (offset.y * wingDepth / cam.focalPx);
        }

        private bool Chevron(PathGeom@ g, double lo, double hi, double on, float onM, float width,
                             float arm, uint rgba, uint flags, TessCount@ n) {
            double end = on + onM, mid = on + double(onM) * 0.5;
            // Perf step 2: the cheap midpoint checks run before PathChevronFits (a walk that projects every span
            // of the interval). All of them are pure and the mark needs all to pass, so the order changes no byte.
            vec3 p, t;
            vec2 dir, tip;
            Sample(g, mid, p, t);
            float w;
            if (!ProjectCam(cam, p, tip, w) || w > -cam.nearZ || w < -cam.farZ || !ScreenTangent(cam, p, t, dir)) return false;
            vec4 v = cam.viewport;
            float pad = 2.5f * width;
            if (tip.x < v.x - pad || tip.x > v.x + v.z + pad || tip.y < v.y - pad || tip.y > v.y + v.w + pad) return false;
            // The vector renderer's rule: projected length along the path, not the chord (spec 02 parity).
            if (!PathChevronFits(cam, g, on > lo ? on : lo, end < hi ? end : hi, width)) return false;
            // Solve the perspective projection along the tangent for one arm's longitudinal pixel
            // offset, then offset laterally at that depth. Both wings are at the same arc distance.
            vec4 cp = cam.camVp * p, dt = cam.camVp * vec4(t.x, t.y, t.z, 0);
            vec2 deriv = (vec2(dt.x, dt.y) * w - vec2(cp.x, cp.y) * dt.w) * vec2(v.z, v.w) * 0.5f;
            float den = deriv.Length() + arm * w * dt.w;
            float delta = den > 0 ? -arm * w * w / den : 0;
            double wingS = mid + delta;
            if (wingS < lo) wingS = lo;
            vec3 along;
            Sample(g, wingS, along, t);
            float wingW = VectorW(cam, along);
            if (!(wingW < 0)) return false;
            if (n !is null) {
                n.strokes += 2;
                n.fits = Fits(n);
                return true;
            }
            vec2 side(-dir.y, dir.x);
            vec3 left = ChevronWing(p, (side - dir) * arm, -w, -wingW);
            vec3 right = ChevronWing(p, (side + dir) * -arm, -w, -wingW);
            Stroke(left, p, wingS, mid, width / cam.pxScale, rgba, kDashNone, flags);
            Stroke(p, right, mid, wingS, width / cam.pxScale, rgba, kDashNone,
                (flags & ~uint(kStrokeNewLayer)) | kStrokeJoin);
            return true;
        }

        private void Chevrons(PathGeom@ g, PathObj@ p, double lo, double hi, float phase, uint flags, TessCount@ n = null) {
            float width = p.widthPx * cam.pxScale, arm = 1.5f * width / Math::Sqrt(2.0f);
            float onM = p.dash.onM;
            double period = double(onM) + double(p.dash.offM), half = double(onM) * 0.5;
            vec4 ink = dark;
            ink.w = color.w;
            uint rgba = PacketRGBA(ink);
            flags |= kStrokeNewLayer;
            for (uint i = SpanAt(g, lo); i + 1 < g.cum.Length && g.cum[i] < hi && (n is null || n.fits); i++) {
                chevronSpansVisited++;
                double sa = g.cum[i], sb = g.cum[i + 1];
                // Every mark this span can emit has its midpoint (on + half) in [first, last] ⊆ [max(sa, lo),
                // min(sb, hi)] (both loops below require on + half <= last, and on starts at the first midpoint
                // >= first). A span with no midpoint in that range emits nothing, so skip it before the clip
                // and projection: on a long path only about one span in period/spanLength holds a mark.
                // m is computed as the body computes its first midpoint, and every test leaves kChevronSkipSlackM of
                // margin (the body's own arithmetic, from a clipped `first` or another span, can land a few ulps
                // away): a span is skipped only when it surely holds no midpoint, and visiting it is always safe.
                if (chevronSkipEmptySpans) {
                    double from = sa > lo ? sa : lo, to = sb < hi ? sb : hi;
                    double m = OnStart(from - half, phase, period);
                    if (m + half < from) m += period;
                    m += half;
                    if (m > to + kChevronSkipSlackM) {
                        if (m > hi + kChevronSkipSlackM) break;
                        // Jump to the span holding a point just before midpoint m (min hi): no span before it holds
                        // one, and a midpoint on a knot is reached from the span ending there, as unskipped.
                        uint j = SpanAt(g, (m < hi ? m : hi) - kChevronSkipSlackM);
                        if (j > i) i = j - 1;  // the loop's i++ lands on j
                        continue;
                    }
                }
                vec3 a = g.pts[i], b = g.pts[(i + 1) % g.pts.Length];
                double ta, tb;
                if (!VectorDashSpan(cam, a, b, 2.5f * width, ta, tb)) continue;
                double first = sa + (sb - sa) * ta, last = sa + (sb - sa) * tb;
                if (first < lo) first = lo;
                if (last > hi) last = hi;
                if (last < first) continue;
                double on = OnStart(first - half, phase, period);
                if (on + half < first) on += period;
                // Single-span intervals have monotonically changing projected length along a straight
                // line. Bound that length using the nearest possible depth before iterating; on a very
                // long, distant span this prevents examining millions of sub-pixel marks.
                vec4 c0 = cam.camVp * a, c1 = cam.camVp * b;
                double w0 = Math::Abs(c0.w + (c1.w - c0.w) * float((first - sa) / (sb - sa)));
                double w1 = Math::Abs(c0.w + (c1.w - c0.w) * float((last - sa) / (sb - sa)));
                double nearW = w0 < w1 ? w0 : w1;
                double minW = nearW - Math::Abs(c1.w - c0.w) * (half / (sb - sa));
                vec4 vp = cam.viewport;
                vec2 dx = (vec2(c1.x, c1.y) * c0.w - vec2(c0.x, c0.y) * c1.w) * vec2(vp.z, vp.w) * 0.5f;
                bool small = minW > 0 && double(dx.Length()) * onM < double(4 * width) * (sb - sa) * minW * minW;
                if (small) {
                    // Only marks straddling the two knots can be longer than the bound; there is at
                    // most one at either knot (the on interval is shorter than the period).
                    if (on + half < last && on < sa && Chevron(g, lo, hi, on, onM, width, arm, rgba, flags, n))
                        flags &= ~uint(kStrokeNewLayer);
                    double atEnd = OnStart(last - half, phase, period);
                    if (atEnd <= on) continue;
                    on = atEnd;
                    if (on + onM <= sb) continue;
                }
                for (; on + half <= last && (n is null || n.fits); on += period) {
                    if (on + half == sb && sb < hi) break; // next span owns a midpoint at its start
                    if (Chevron(g, lo, hi, on, onM, width, arm, rgba, flags, n)) flags &= ~uint(kStrokeNewLayer);
                }
            }
        }

        private void TubeBasis(TessCache@ c, uint i, double s, vec3 &out axis, vec3 &out u) {
            auto g = c.geom;
            if (s == g.cum[i]) { axis = c.tangent[i]; u = c.side[i]; }
            else if (s == g.cum[i + 1]) { axis = c.tangent[i + 1]; u = c.side[i + 1]; }
            else {
                axis = PathDirection(g.pts[i], g.pts[(i + 1) % g.pts.Length]);
                u = c.side[i] - axis * Math::Dot(c.side[i], axis);
                u = u.LengthSquared() > 1e-8f ? u.Normalized() : TessSide(axis);
            }
        }

        private uint TubeCapCount(uint kind) {
            if (kind == 1 || kind == 3) return kSphereVertices;
            return (kind == 2 ? 6 : 3) * kTubeSides;
        }

        private uint TubePieceCount(PathGeom@ g, double lo, double hi, float height, bool loop, uint start, uint end) {
            double a = start == 2 ? lo + height : lo, b = end == 2 ? hi - height : hi;
            uint caps = loop ? 0 : TubeCapCount(start) + TubeCapCount(end);
            return caps + SpanCount(g, a, b) * (6 * kTubeSides);
        }

        private void CountTube(PathObj@ path, TessRoute@ route, float phase, float alpha, TessCount@ n) {
            auto g = path.geom;
            double lo = route.lo, hi = route.hi;
            float height = 4 * (path.diameterM * 0.5f);
            auto d = path.dash;
            if (d is null) {
                CountVerts(n, TubePieceCount(g, lo, hi, height, route.loop, route.start, route.end), alpha);
                return;
            }
            double period = double(d.onM) + double(d.offM);
            double first = OnStart(lo, phase, period);
            // Fast reject: an interior on interval needs at least one span and two flat discs.
            // Otherwise count the exact clipped intervals, without constructing any vertices.
            double interior = FloorD((hi - first) / period) - 1;
            uint limit = alpha >= 1 ? kMaxSolidVertices - solid.Length : kMaxTranslucentVertices - trans.Length;
            if (interior * (12 * kTubeSides) > double(limit)) { n.fits = false; return; }
            for (double on = first; on < hi; on += period) {
                double a = on > lo ? on : lo, b = on + d.onM < hi ? on + d.onM : hi;
                if (a >= b) continue;
                uint start = !route.loop && a == lo ? route.start : 0, end = !route.loop && b == hi ? route.end : 0;
                CountVerts(n, TubePieceCount(g, a, b, height, false, start, end), alpha);
                if (!Fits(n)) { n.fits = false; return; }
            }
        }

        private void Tube(TessCache@ cache, PathObj@ path, double lo, double hi, bool loop, uint start, uint end, float phase) {
            cache.TubeFrames();
            if (tubeCircle.IsEmpty()) {
                for (uint i = 0; i < kTubeSides; i++) {
                    float a = 2 * Math::PI * float(i) / kTubeSides;
                    tubeCircle.InsertLast(vec2(Math::Cos(a), Math::Sin(a)));
                }
            }
            float radius = path.diameterM * 0.5f;
            if (path.dash is null) {
                TubePiece(cache, lo, hi, radius, loop, start, end);
                return;
            }
            auto dash = path.dash;
            double period = double(dash.onM) + double(dash.offM);
            for (double on = OnStart(lo, phase, period); on < hi; on += period) {
                double a = on > lo ? on : lo, b = on + dash.onM < hi ? on + dash.onM : hi;
                if (a < b) TubePiece(cache, a, b, radius, false, !loop && a == lo ? start : 0, !loop && b == hi ? end : 0);
            }
        }

        private void TubePiece(TessCache@ cache, double lo, double hi, float radius, bool loop, uint start, uint end) {
            auto g = cache.geom;
            float height = 4 * radius;
            // At short runs two arrow bases must not pass one another. Keep each cone's specified
            // height; their base planes may overhang the endpoint only when the visible run is short.
            double a0 = start == 2 ? lo + height : lo, b0 = end == 2 ? hi - height : hi;
            uint ia = SpanAt(g, lo), ib = SpanAt(g, hi);
            vec3 a = SpanPoint(g, ia, lo), b = SpanPoint(g, ib, hi), ta, ua, tb, ub;
            TubeBasis(cache, ia, lo, ta, ua);
            TubeBasis(cache, ib, hi, tb, ub);
            if (!loop) {
                TubeCap(a, ta * -1.0f, ua, radius, start);
                TubeCap(b, tb, ub, radius, end);
            }
            if (a0 >= b0) return;
            uint first = SpanAt(g, a0);
            for (uint i = first; i + 1 < g.cum.Length && g.cum[i] < b0; i++) {
                double s0 = a0 > g.cum[i] ? a0 : g.cum[i], s1 = b0 < g.cum[i + 1] ? b0 : g.cum[i + 1];
                vec3 p0 = SpanPoint(g, i, s0), p1 = SpanPoint(g, i, s1), t0, u0, t1, u1;
                TubeBasis(cache, i, s0, t0, u0);
                TubeBasis(cache, i, s1, t1, u1);
                if (s0 == a0 && start == 2) { p0 = a + ta * height; t0 = ta; u0 = ua; }
                if (s1 == b0 && end == 2) { p1 = b - tb * height; t1 = tb; u1 = ub; }
                TubeSpan(p0, p1, t0, t1, u0, u1, radius);
            }
        }

        private vec3 Radial(uint i, const vec3 &in u, const vec3 &in v) {
            vec2 cs = tubeCircle[i % kTubeSides];
            return u * cs.x + v * cs.y;
        }

        private void TubeSpan(const vec3 &in a, const vec3 &in b, const vec3 &in ta, const vec3 &in tb,
                              const vec3 &in ua, const vec3 &in ub, float r) {
            vec3 va = Math::Cross(ta, ua), vb = Math::Cross(tb, ub);
            for (uint i = 0; i < kTubeSides; i++) {
                vec3 x = Radial(i, ua, va), y = Radial(i + 1, ua, va);
                vec3 z = Radial(i, ub, vb), w = Radial(i + 1, ub, vb);
                vec3 na = (x + y).Normalized(), nb = (z + w).Normalized();
                Tri(a + x*r, a + y*r, b + w*r, na, na, nb);
                Tri(a + x*r, b + w*r, b + z*r, na, nb, nb);
            }
        }

        private void TubeCap(const vec3 &in tip, const vec3 &in axis, const vec3 &in u, float r, uint kind) {
            if (kind == 1 || kind == 3) { SphereAt(tip, r); return; }
            bool arrow = kind == 2;
            float radius = arrow ? 3 * r : r;
            vec3 base = arrow ? tip - axis * (4 * r) : tip;
            vec3 v = Math::Cross(axis, u);
            for (uint i = 0; i < kTubeSides; i++) {
                vec3 a = base + Radial(i, u, v) * radius, b = base + Radial(i + 1, u, v) * radius;
                if (arrow) {
                    vec3 n = Math::Cross(b - a, tip - a).Normalized();
                    Tri(a, b, tip, n, n, n);
                    n = axis * -1.0f;
                    Tri(base, b, a, n, n, n);
                } else Tri(base, a, b, axis, axis, axis);
            }
        }
    }
}
