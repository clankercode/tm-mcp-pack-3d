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

        // Every evaluated input the tessellator reads (its drawable state only admits; it does not shape bytes).
        bool Matches(EvalObj@ e, uint8 layer, uint dash) const {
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

        // Admits and builds this tick's fragments; sets budgetSkipped and the section counts as Tessellator.Build does.
        void Gather(FrameSnapshot@ s, uint &out budgetSkipped, uint &out ns, uint &out nt, uint &out nl, uint &out nd,
                    uint &out degenerate) {
            budgetSkipped = 0;
            ns = 0; nt = 0; nl = 0; nd = 0;
            degenerate = 0;
            hits = 0; misses = 0;
            bool camSame = haveLastCam && SameCamera(lastCam, s.cam);
            if (!camSame) {
                // Every fragment may read the camera.
                last.Resize(0);
                byKey.DeleteAll();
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
                    scratch.SetCamera(s.cam);
                    scratch.CountAlone(e, f.counts);
                    scratch.SetCamera(null);
                    f.built = false;
                    misses++;
                } else {
                    hits++;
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
                if (!f.built) Build(f, e, s.cam);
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
            if (misses > 0 || last.Length != frags.Length || lastOrders.Length != frags.Length) return false;
            if (overflow !is lastOverflow) return false;
            for (uint i = 0; i < frags.Length; i++) if (frags[i] !is last[i] || lastOrders[i] != frags[i].order) return false;
            return true;
        }
    }
}
