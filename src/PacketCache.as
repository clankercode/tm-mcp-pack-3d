namespace Draw3D {
    // T14b (R76): a per-object cache of ENCODED packet bytes. AngelScript costs ~0.1-0.5 µs per operation
    // (docs/evidence/perf-profile), so re-tessellating and re-encoding unchanged objects every tick is the
    // producer's dominant cost. Each admitted object keeps its wire records as strings, one per section, and is
    // rebuilt only when any input its tessellation reads changes: the object itself (objects are immutable;
    // edits replace them), its evaluated fields, the camera (compared whole: boxes and spheres read the eye,
    // translucent colours the light, paths their caps and chevrons), and the stroke layer and dash index it
    // continues from. The packet body is assembled from the fragments and moved into the packet block with one
    // D3_CopyBytes; when every fragment and the order are as last tick, only the header is rewritten.
    // The admission rule (whole objects in draw order, budgetSkipped) is Tessellator.Build's, on cached counts.
    // The bytes equal a fresh encode: Cache_MatchesFreshEncode and Cache_GoldenBytes check it.

    class FragEntry {
        Obj@ o;
        uint64 sceneSeq;
        vec3 center;
        vec4 color;
        float alpha, reveal, dashPhase, pulse, pulseAlpha, depth;
        uint8 layerBase;
        uint dashBase;
        uint8 world;       // the scene's layer bit (R77): SetLayer changes it, so the fragment rebuilds
        TessCount counts;
        uint rangeFlags;
        uint order;        // index in this tick's snapshot (the range sort's last tie-break), set at admission
        uint8 layerAfter;
        string solidB, transB, strokeB, dashB;
        uint degenerate;
        bool built;        // fragments encoded (an over-budget entry holds counts only)

        // Perf step 1: a sliceable screen path (Tessellator.SliceablePath). Its key leaves out reveal, dash phase,
        // depth and the camera; `base` holds every span's record once per stroke layer (full route, interior
        // flags), and each tick Slice() re-encodes only the ends of the revealed route and the dash record.
        bool slice;
        array<string> base;          // per layer: spans' records over [0, length] (span 0's is never used)
        array<float> sliceWidths;
        array<uint> sliceRgbas, sliceFlags;
        bool sliceDash;              // the path has a dash record (kind 1 for chevrons)
        float sliceOnM, sliceOffM;
        // The last slice's inputs: with the key above they determine strokeB/dashB exactly.
        bool sliceValid, sliceEmpty, sliceLoop;
        bool sliceChevron;              // perf step 2: chevron marks are generated per camera and appended
        double sliceLo, sliceHi;
        uint sliceStart, sliceEnd;
        float slicePhase;
        uint sliceEpoch, sliceMarks;    // a chevron path's: the camera epoch its marks were made at, their count

        // Every evaluated input the tessellator reads (its drawable state only admits; it does not shape bytes).
        bool Matches(EvalObj@ e, uint8 layer, uint dash) const {
            if (slice)
                return o is e.o && alpha == e.alpha && color == e.color && layerBase == layer && dashBase == dash
                    && sceneSeq == e.sceneSeq && world == (e.scene !is null && e.scene.layer == "world" ? uint8(1) : uint8(0));
            return o is e.o && alpha == e.alpha && center == e.center && dashPhase == e.dashPhase && reveal == e.reveal
                && pulse == e.pulse && pulseAlpha == e.pulseAlpha && depth == e.depth && color == e.color
                && layerBase == layer && dashBase == dash && sceneSeq == e.sceneSeq
                && world == (e.scene !is null && e.scene.layer == "world" ? 1 : 0);
        }

        void Key(EvalObj@ e, uint8 layer, uint dash) {
            @o = e.o;
            sceneSeq = e.sceneSeq;
            center = e.center;
            color = e.color;
            alpha = e.alpha;
            reveal = e.reveal;
            dashPhase = e.dashPhase;
            pulse = e.pulse;
            pulseAlpha = e.pulseAlpha;
            depth = e.depth;
            layerBase = layer;
            dashBase = dash;
            world = e.scene !is null && e.scene.layer == "world" ? uint8(1) : uint8(0);
        }
    }

    // The camera fields the tessellator reads, compared whole.
    bool SameCamera(CamSnap@ a, CamSnap@ b) {
        if (a is null || b is null) return false;
        return a.ok == b.ok && a.camVp == b.camVp && a.nativeVp == b.nativeVp && a.pos == b.pos && a.dir == b.dir
            && a.nearZ == b.nearZ && a.farZ == b.farZ && a.viewport == b.viewport && a.pxScale == b.pxScale
            && a.focalPx == b.focalPx && a.focalPxX == b.focalPxX && a.right == b.right && a.up == b.up;
    }

    void CopyCam(CamSnap@ to, CamSnap@ from) {
        to.ok = from.ok; to.camVp = from.camVp; to.nativeVp = from.nativeVp; to.pos = from.pos; to.dir = from.dir;
        to.fovDeg = from.fovDeg; to.nearZ = from.nearZ; to.farZ = from.farZ; to.viewport = from.viewport;
        to.pxScale = from.pxScale; to.focalPx = from.focalPx; to.focalPxX = from.focalPxX; to.right = from.right;
        to.up = from.up; to.tanX = from.tanX; to.tanY = from.tanY; to.frame = from.frame;
    }

    class CacheRange {
        uint frag, count, flags, order;
        float distanceSq;
        uint64 sceneSeq;
        int opCmp(const CacheRange@ other) const {
            if (distanceSq != other.distanceSq) return distanceSq > other.distanceSq ? -1 : 1;
            if (sceneSeq != other.sceneSeq) return sceneSeq < other.sceneSeq ? -1 : 1;
            return order < other.order ? -1 : order > other.order ? 1 : 0;
        }
    }

    string Zeros(uint n) {
        MemoryBuffer mb;
        mb.Resize(n);
        mb.Seek(0);
        for (uint i = 0; i < n; i++) mb.Write(uint8(0));
        mb.Seek(0);
        return mb.ReadString(n);
    }
    const string kZeros16 = Zeros(16);

    string PadTo16(uint64 used) {
        uint pad = uint((16 - used % 16) % 16);
        return pad == 0 ? "" : kZeros16.SubStr(0, pad);
    }

    class PacketCache {
        Tessellator scratch;           // builds one missed object at a time
        array<FragEntry@> frags;        // this tick's admitted objects, in admission order
        array<FragEntry@> last;         // last tick's
        dictionary byKey;               // sceneSeq:id -> last tick's entry
        array<uint> lastOrders;         // last tick's admission indices, parallel to `last`
        FragEntry@ overflow;            // the first object the budget refused this tick (built, not drawn)
        FragEntry@ lastOverflow;
        array<CacheRange@> ranges, rangePool;
        CamSnap lastCam;
        bool haveLastCam;
        string body;                    // last assembled body (bytes after the header)
        bool bodyValid;                 // the packet block still holds `body` after the header
        uint lastBytes;
        uint hits, misses;              // this tick's, for tests and Status
        uint slicesChanged;             // this tick's sliceable hits whose bytes moved (reveal, dash phase, caps)
        // Bumped on every tick whose camera differs from the last committed one (and after Invalidate): two
        // ticks share an epoch only if every tick between them had the same camera. Keys chevron marks.
        private uint camEpoch;
        uint reusedBodies;
        Import::Function@ copyBytes;    // D3_CopyBytes; null: Write falls back to the fresh path

        void Invalidate() {
            bodyValid = false;
            haveLastCam = false;
            last.Resize(0);
            byKey.DeleteAll();
            @lastOverflow = null;
        }

        private FragEntry@ Lookup(EvalObj@ e, uint i) {
            if (i < last.Length && last[i].o is e.o && last[i].sceneSeq == e.sceneSeq) return last[i];
            FragEntry@ f;
            if (byKey.Get(e.sceneSeq + ":" + e.o.id, @f) && f.o is e.o) return f;
            return null;
        }

        // Tessellates and encodes one object's wire records into strings (the same field order as PacketWriter).
        private void Build(FragEntry@ f, EvalObj@ e, CamSnap@ cam) {
            scratch.SetCamera(cam);
            f.rangeFlags = scratch.EmitAlone(e, f.layerBase, f.dashBase);
            f.layerAfter = scratch.Layer();
            f.degenerate = scratch.degenerate;
            auto t = scratch;
            f.counts.solid = t.solid.Length;
            f.counts.trans = t.trans.Length;
            f.counts.strokes = t.strokes.Length;
            f.counts.dashes = t.dashes.Length;
            f.counts.fits = true;
            f.built = true;
            MemoryBuffer mb;
            mb.Resize(t.solid.Length * kSolidRecord);
            mb.Seek(0);
            for (uint i = 0; i < t.solid.Length; i++) {
                vec3 p = t.solid[i];
                mb.Write(p.x); mb.Write(p.y); mb.Write(p.z);
                mb.Write(t.normals[i]);
                mb.Write(t.solidColors[i]);
            }
            mb.Seek(0);
            f.solidB = mb.ReadString(t.solid.Length * kSolidRecord);
            MemoryBuffer tb;
            tb.Resize(t.trans.Length * kTranslucentRecord);
            tb.Seek(0);
            for (uint i = 0; i < t.trans.Length; i++) {
                vec3 p = t.trans[i];
                tb.Write(p.x); tb.Write(p.y); tb.Write(p.z);
                tb.Write(t.transColors[i]);
            }
            tb.Seek(0);
            f.transB = tb.ReadString(t.trans.Length * kTranslucentRecord);
            MemoryBuffer sb;
            sb.Resize(t.strokes.Length * kStrokeRecord);
            sb.Seek(0);
            for (uint i = 0; i < t.strokes.Length; i++) {
                auto s = t.strokes[i];
                sb.Write(s.p0s0.x); sb.Write(s.p0s0.y); sb.Write(s.p0s0.z); sb.Write(s.p0s0.w);
                sb.Write(s.p1s1.x); sb.Write(s.p1s1.y); sb.Write(s.p1s1.z); sb.Write(s.p1s1.w);
                sb.Write(s.halfWidth);
                sb.Write(s.rgba);
                sb.Write(s.dash);
                sb.Write(s.layer);
                sb.Write(s.flags);
                sb.Write(s.caps);
                sb.Write(uint16(0));
            }
            sb.Seek(0);
            f.strokeB = sb.ReadString(t.strokes.Length * kStrokeRecord);
            MemoryBuffer db;
            db.Resize(t.dashes.Length * kDashRecord);
            db.Seek(0);
            for (uint i = 0; i < t.dashes.Length; i++) {
                auto d = t.dashes[i];
                db.Write(d.onM); db.Write(d.offM); db.Write(d.phaseM);
                db.Write(d.kind); // u32: the kind byte and three zero bytes
            }
            db.Seek(0);
            f.dashB = db.ReadString(t.dashes.Length * kDashRecord);
            scratch.SetCamera(null);
        }

        // ---- Perf step 1: sliceable screen paths ------------------------------------------------------------
        private TessRoute sliceRoute;
        private FragEntry@ routedFor;  // the fragment whose route sliceRoute holds (SliceCounts -> Slice, same object)
        private bool routedOk;
        private array<float> sliceW;
        private array<uint> sliceC, sliceF;

        // This tick's counts for a sliceable hit: CountScreen (spans × layers, one dash, plus a chevron path's marks).
        // A chevron path's marks are generated here, once per tick, into marksB for Slice to append.
        private void SliceCounts(FragEntry@ f, EvalObj@ e, CamSnap@ cam) {
            scratch.SetCamera(cam);
            bool routed = scratch.PathRoute(e, sliceRoute);
            @routedFor = f;
            routedOk = routed;
            auto path = cast<PathObj>(e.o);
            uint spans = routed ? scratch.PathSpanCount(path.geom, sliceRoute.lo, sliceRoute.hi) : 0;
            uint nLayers = path.halo && path.haloOpacity > 0 ? 2 : 1;
            uint marks = 0;
            if (routed && f.sliceChevron) marks = SliceSame(f, e) ? f.sliceMarks : Marks(f, e, uint8(f.layerBase + nLayers));
            scratch.SetCamera(null);
            f.counts.solid = 0;
            f.counts.trans = 0;
            f.counts.strokes = routed ? spans * nLayers + marks : 0;
            f.counts.dashes = routed && path.dash !is null ? 1 : 0;
            f.counts.fits = f.counts.strokes <= kMaxStrokeSegments;
        }

        // A chevron path's overlay marks for this tick's route and camera (SetCamera done by the caller), encoded
        // into marksB; returns the stroke count. marksFor ties them to the fragment and tick that made them.
        private string marksB;
        private FragEntry@ marksFor;
        private uint marksN;
        private uint Marks(FragEntry@ f, EvalObj@ e, uint8 afterCore) {
            marksN = scratch.ChevronMarks(e, sliceRoute, afterCore);
            MemoryBuffer mb;
            mb.Resize(marksN * kStrokeRecord);
            mb.Seek(0);
            scratch.EncodeStrokes(mb);
            mb.Seek(0);
            marksB = mb.ReadString(marksN * kStrokeRecord);
            @marksFor = f;
            return marksN;
        }

        // The last slice's inputs equal this tick's (sliceRoute, the dash phase and, for a chevron path, the camera
        // epoch), so its strokeB, dashB, layerAfter and mark count still hold. Compared as values: AS string !=
        // stops at the first NUL, and records start with one. An empty slice keeps its inputs but not their bytes.
        private bool SliceSame(FragEntry@ f, EvalObj@ e) {
            return f.sliceValid && !f.sliceEmpty && f.sliceLo == sliceRoute.lo && f.sliceHi == sliceRoute.hi
                && f.sliceLoop == sliceRoute.loop && f.sliceStart == sliceRoute.start && f.sliceEnd == sliceRoute.end
                && f.slicePhase == e.dashPhase && (!f.sliceChevron || f.sliceEpoch == camEpoch);
        }

        // Every span's record for each stroke layer over the whole route, with interior flags (Join, no caps,
        // no NewLayer); the layer byte is layerBase + k + 1 and the dash index dashBase (both in the key).
        // Memory: the base covers the whole route however little is revealed, 48 B × spans × layers (a 2000-point
        // car path with a halo is ~190 KB; the 16383-span flattening ceiling is ~1.5 MB). Admission caps the
        // strokes emitted, not base size, so a scene of many long, barely revealed paths holds them all.
        private void BuildSliceBase(FragEntry@ f, EvalObj@ e) {
            auto path = cast<PathObj>(e.o);
            auto g = path.geom;
            scratch.SetCamera(null);
            uint n = scratch.PathLayers(e, f.sliceWidths, f.sliceRgbas, f.sliceFlags);
            f.sliceDash = path.dash !is null;
            if (f.sliceDash) { f.sliceOnM = path.dash.onM; f.sliceOffM = path.dash.offM; }
            uint16 dash = f.sliceDash ? uint16(f.dashBase) : kDashNone;
            uint spans = g.cum.Length - 1;
            f.base.Resize(n);
            for (uint k = 0; k < n; k++) {
                MemoryBuffer mb;
                mb.Resize(spans * kStrokeRecord);
                mb.Seek(0);
                uint16 d = k + 1 == n ? dash : kDashNone;  // the halo has no dash (ScreenLayer's kDashNone)
                for (uint i = 0; i < spans; i++)
                    scratch.EncodePathRecord(mb, g, i, g.cum[i], g.cum[i + 1], f.sliceWidths[k], f.sliceRgbas[k], d,
                        uint8(f.layerBase + k + 1), f.sliceFlags[k] | kStrokeJoin, 0);
                mb.Seek(0);
                f.base[k] = mb.ReadString(spans * kStrokeRecord);
            }
            f.solidB = "";
            f.transB = "";
            f.rangeFlags = 0;
            f.degenerate = 0;
            f.built = true;
        }

        // This tick's strokes and dash for a sliceable path: per layer, the first and last span re-encoded with
        // ScreenLayer's flags and caps, the interior a byte slice of the base. Equals Tessellator.Path's output.
        private void Slice(FragEntry@ f, EvalObj@ e, CamSnap@ cam) {
            auto path = cast<PathObj>(e.o);
            auto g = path.geom;
            // A hit's route (and a chevron path's marks) were taken by SliceCounts this tick (same camera and
            // reveal); a new fragment routes and marks here.
            uint nLayers = f.base.Length;
            bool routed = routedOk;
            bool haveMarks = routedFor is f && marksFor is f;
            if (routedFor !is f) {
                scratch.SetCamera(cam);
                routed = scratch.PathRoute(e, sliceRoute);
                scratch.SetCamera(null);
            }
            @routedFor = null;
            if (!routed) {
                @marksFor = null;
                SliceEmpty(f);
                return;
            }
            // The slice's bytes are a function of the fragment's key plus these inputs (a chevron path's marks
            // also of the camera, hence the epoch: a fragment the budget refused at a new camera skipped Slice,
            // so "this camera equals the last tick's" does not mean its marks were made at it).
            if (SliceSame(f, e)) {
                @marksFor = null;
                return;
            }
            if (f.sliceChevron && !haveMarks) {
                scratch.SetCamera(cam);
                Marks(f, e, uint8(f.layerBase + nLayers));
                scratch.SetCamera(null);
            }
            @marksFor = null;
            double lo = sliceRoute.lo, hi = sliceRoute.hi;
            bool loop = sliceRoute.loop;
            f.sliceValid = true;
            f.sliceEmpty = false;
            f.sliceLo = lo; f.sliceHi = hi; f.sliceLoop = loop;
            f.sliceStart = sliceRoute.start; f.sliceEnd = sliceRoute.end; f.slicePhase = e.dashPhase;
            f.sliceEpoch = camEpoch;
            f.sliceMarks = f.sliceChevron ? marksN : 0;
            slicesChanged++;
            scratch.PathLayers(e, sliceW, sliceC, sliceF);  // the world bit for EncodePathRecord
            uint i0 = scratch.SpanIndexAt(g, lo);
            uint spans = scratch.PathSpanCount(g, lo, hi);
            uint i1 = i0 + spans - 1;
            uint16 dash = f.sliceDash ? uint16(f.dashBase) : kDashNone;
            string acc;
            for (uint k = 0; k < nLayers; k++) {
                uint16 d = k + 1 == nLayers ? dash : kDashNone;
                uint8 lyr = uint8(f.layerBase + k + 1);
                uint flags = f.sliceFlags[k];
                MemoryBuffer mb;
                mb.Resize(2 * kStrokeRecord);
                mb.Seek(0);
                // First span: a = lo, NewLayer, Join only when looping; caps start (and end when it is also last).
                double a = lo, b = hi < g.cum[i0 + 1] ? hi : g.cum[i0 + 1];
                uint caps = (loop ? 0 : sliceRoute.start) | (b == hi && !loop ? sliceRoute.end << 2 : 0);
                scratch.EncodePathRecord(mb, g, i0, a, b, f.sliceWidths[k], f.sliceRgbas[k], d, lyr,
                    flags | kStrokeNewLayer | (loop ? kStrokeJoin : 0), caps);
                mb.Seek(0);
                acc += mb.ReadString(kStrokeRecord);
                if (spans > 2) acc += f.base[k].SubStr((i0 + 1) * kStrokeRecord, (spans - 2) * kStrokeRecord);
                if (spans > 1) {
                    MemoryBuffer eb;
                    eb.Resize(kStrokeRecord);
                    eb.Seek(0);
                    double a1 = g.cum[i1];
                    scratch.EncodePathRecord(eb, g, i1, a1, hi, f.sliceWidths[k], f.sliceRgbas[k], d, lyr,
                        flags | kStrokeJoin, loop ? 0 : sliceRoute.end << 2);
                    eb.Seek(0);
                    acc += eb.ReadString(kStrokeRecord);
                }
            }
            scratch.SetCamera(null);
            string dashBytes = "";
            if (f.sliceDash) {
                MemoryBuffer db;
                db.Resize(kDashRecord);
                db.Seek(0);
                db.Write(f.sliceOnM); db.Write(f.sliceOffM); db.Write(e.dashPhase);
                db.Write(uint(path.dash.kind == "chevron" ? 1 : 0));
                db.Seek(0);
                dashBytes = db.ReadString(kDashRecord);
            }
            // A chevron path's marks follow its core layer, as Tessellator.Path emits them; the first mark's
            // NewLayer opens one more stroke layer.
            if (f.sliceChevron && marksN > 0) acc += marksB;
            f.strokeB = acc;
            f.dashB = dashBytes;
            f.layerAfter = uint8(f.layerBase + nLayers + (f.sliceChevron && marksN > 0 ? 1 : 0));
        }

        private void SliceEmpty(FragEntry@ f) {
            if (!f.sliceValid || !f.sliceEmpty) slicesChanged++;
            f.sliceValid = true;
            f.sliceEmpty = true;
            f.strokeB = "";
            f.dashB = "";
            f.layerAfter = f.layerBase;
        }

        // Admits and builds this tick's fragments; sets budgetSkipped and the section counts as Tessellator.Build does.
        void Gather(FrameSnapshot@ s, uint &out budgetSkipped, uint &out ns, uint &out nt, uint &out nl, uint &out nd,
                    uint &out degenerate) {
            budgetSkipped = 0;
            ns = 0; nt = 0; nl = 0; nd = 0;
            degenerate = 0;
            hits = 0; misses = 0; slicesChanged = 0;
            @routedFor = null;
            @marksFor = null;
            bool camSame = haveLastCam && SameCamera(lastCam, s.cam);
            if (!camSame) {
                camEpoch++;
                // Every other fragment may read the camera; sliceable paths re-check theirs (caps) in Slice().
                array<FragEntry@> keep;
                for (uint i = 0; i < last.Length; i++) if (last[i].slice) keep.InsertLast(last[i]);
                last = keep;
                lastOrders.Resize(0);  // the order no longer matches `last`: SameAsLast fails, the body rebuilds
                byKey.DeleteAll();
                for (uint i = 0; i < last.Length; i++) byKey.Set(last[i].sceneSeq + ":" + last[i].o.id, @last[i]);
                @lastOverflow = null;
                bodyValid = false;
            }
            array<FragEntry@> next;
            @overflow = null;
            uint8 layer = 0;
            uint nr = 0;
            for (uint i = 0; i < s.objs.Length; i++) {
                auto e = s.objs[i];
                if (!scratch.IsDrawable(e)) continue;
                FragEntry@ f = Lookup(e, next.Length);
                bool hit = f !is null && f.Matches(e, layer, nd);
                if (!hit) {
                    // Count first, as Build does: an object the budget refuses is never tessellated.
                    @f = FragEntry();
                    f.Key(e, layer, nd);
                    f.slice = scratch.SliceablePath(e);
                    f.sliceChevron = f.slice && scratch.ChevronPath(e);
                    scratch.SetCamera(s.cam);
                    scratch.CountAlone(e, f.counts);
                    scratch.SetCamera(null);
                    f.built = false;
                    misses++;
                } else {
                    hits++;
                    // A sliceable hit's counts follow this tick's reveal (its key leaves the reveal out).
                    if (f.slice) SliceCounts(f, e, s.cam);
                }
                // Whole objects in draw order (Tessellator.Fits on the running totals).
                uint xs = ns + f.counts.solid, xt = nt + f.counts.trans, xl = nl + f.counts.strokes, xd = nd + f.counts.dashes;
                uint xr = nr + (f.counts.trans > 0 ? 1 : 0);
                if (!f.counts.fits || !(xs <= kMaxSolidVertices && xt <= kMaxTranslucentVertices && xl <= kMaxStrokeSegments
                      && xd <= kDashNone && PacketLength(xs, xt, xr, xl, xd) <= kPacketMaxBytes)) {
                    for (uint j = i; j < s.objs.Length; j++) if (scratch.IsDrawable(s.objs[j])) budgetSkipped++;
                    // Kept for lookup (not drawn): an unchanged over-budget frame then hits and reuses its body.
                    f.order = i;
                    @overflow = f;
                    break;
                }
                if (!f.built) {
                    if (f.slice) BuildSliceBase(f, e);
                    else Build(f, e, s.cam);
                }
                if (f.slice) Slice(f, e, s.cam);
                ns = xs; nt = xt; nl = xl; nd = xd; nr = xr;
                f.order = i;
                layer = f.layerAfter;
                degenerate += f.degenerate;
                next.InsertLast(f);
            }
            frags = next;
        }

        void Commit(CamSnap@ cam) {
            // Unchanged sequence (the steady state): the lookup and orders already describe it.
            bool unchanged = misses == 0 && overflow is lastOverflow && last.Length == frags.Length
                && lastOrders.Length == frags.Length;
            for (uint i = 0; unchanged && i < frags.Length; i++)
                unchanged = frags[i] is last[i] && lastOrders[i] == frags[i].order;
            if (!unchanged) {
                last = frags;
                lastOrders.Resize(last.Length);
                for (uint i = 0; i < last.Length; i++) lastOrders[i] = last[i].order;
                byKey.DeleteAll();
                for (uint i = 0; i < last.Length; i++) byKey.Set(last[i].sceneSeq + ":" + last[i].o.id, @last[i]);
                if (overflow !is null) byKey.Set(overflow.sceneSeq + ":" + overflow.o.id, @overflow);
                @lastOverflow = overflow;
            }
            if (!haveLastCam || !SameCamera(lastCam, cam)) CopyCam(lastCam, cam);
            haveLastCam = true;
        }

        // The body after the 160-byte header, in PacketWriter.Encode's section order; ranges are sorted back to
        // front exactly as Tessellator.Build sorts them.
        string Assemble(CamSnap@ cam, uint ns, uint nt, uint nl, uint nd, uint &out nr) {
            ranges.Resize(0);
            for (uint i = 0; i < frags.Length; i++) {
                auto f = frags[i];
                if (f.counts.trans == 0) continue;
                uint r = ranges.Length;
                if (r == rangePool.Length) rangePool.InsertLast(CacheRange());
                auto range = rangePool[r];
                range.frag = i;
                range.count = f.counts.trans;
                range.flags = f.rangeFlags;
                range.order = OrderOf(f);
                range.distanceSq = (f.center - cam.pos).LengthSquared();
                range.sceneSeq = f.sceneSeq;
                ranges.InsertLast(range);
            }
            ranges.SortAsc();
            nr = ranges.Length;
            string acc;
            for (uint i = 0; i < frags.Length; i++) acc += frags[i].solidB;
            acc += PadTo16(uint64(ns) * kSolidRecord);
            for (uint i = 0; i < ranges.Length; i++) acc += frags[ranges[i].frag].transB;
            acc += PadTo16(uint64(nt) * kTranslucentRecord);
            MemoryBuffer rb;
            rb.Resize(ranges.Length * kRangeRecord);
            rb.Seek(0);
            uint first = 0;
            for (uint i = 0; i < ranges.Length; i++) {
                rb.Write(first);
                rb.Write(ranges[i].count);
                rb.Write(ranges[i].flags);
                rb.Write(uint(0));
                first += ranges[i].count;
            }
            rb.Seek(0);
            acc += rb.ReadString(ranges.Length * kRangeRecord);
            for (uint i = 0; i < frags.Length; i++) acc += frags[i].strokeB;
            acc += PadTo16(uint64(nl) * kStrokeRecord);
            for (uint i = 0; i < frags.Length; i++) acc += frags[i].dashB;
            acc += PadTo16(uint64(nd) * kDashRecord);
            return acc;
        }

        // Tessellator.Build's range order is the object's index in the snapshot (the sort's last tie-break).
        private uint OrderOf(FragEntry@ f) { return f.order; }

        // Call after Gather and before Commit: true when this tick's fragment sequence is exactly last tick's (the
        // same entries at the same snapshot indices, all hits, same camera), so the packet body is byte-identical.
        bool SameAsLast() const {
            if (misses > 0 || slicesChanged > 0 || last.Length != frags.Length || lastOrders.Length != frags.Length)
                return false;
            if (overflow !is lastOverflow) return false;
            for (uint i = 0; i < frags.Length; i++) if (frags[i] !is last[i] || lastOrders[i] != frags[i].order) return false;
            return true;
        }
    }
}
