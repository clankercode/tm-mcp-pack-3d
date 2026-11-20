namespace Draw3D {
    const uint kPacketMagic = 0x4B503344;
    const uint kPacketAbi = 0x00010100; // native/include/draw3d.h (1.1 since R77/T17)
    const uint kPacketMaxBytes = 8388608;
    const uint kPacketHeader = 160;
    const uint kSolidRecord = 20, kTranslucentRecord = 16, kRangeRecord = 16, kStrokeRecord = 48, kDashRecord = 16;
    const uint16 kDashNone = 0xFFFF;
    const uint8 kRangeSingle = 1, kRangeCullFront = 2, kRangeWorld = 4;
    const uint8 kStrokeOpaque = 1, kStrokeNewLayer = 2, kStrokeJoin = 4, kStrokeOverlay = 8, kStrokeWorld = 16;
    // The header's slack floats (ABI 1.1, spec 03): the world-layer depth test loosens by
    // slackM + slackPerM · viewZ metres. The defaults here match the DLL's.
    const float kWorldSlackM = 0.10f, kWorldSlackPerM = 0.002f;

    uint64 PacketSection(uint count, uint stride) {
        // Both operands are u32; all actual strides are <= 48. Widen before multiplying or aligning.
        return (uint64(count) * stride + 15) & ~uint64(15);
    }

    uint64 PacketLength(uint solid, uint trans, uint ranges, uint strokes, uint dashes) {
        return kPacketHeader + PacketSection(solid, kSolidRecord) + PacketSection(trans, kTranslucentRecord)
            + PacketSection(ranges, kRangeRecord) + PacketSection(strokes, kStrokeRecord) + PacketSection(dashes, kDashRecord);
    }

    uint PacketUnorm(float channel) {
        return uint(Math::Clamp(channel, 0.0f, 1.0f) * 255 + 0.5f);
    }

    uint PacketRGBA(const vec4 &in linear, float shade = 1.0f) {
        float factor = linear.w * shade;
        return PacketUnorm(linear.x * factor) | (PacketUnorm(linear.y * factor) << 8)
            | (PacketUnorm(linear.z * factor) << 16) | (PacketUnorm(linear.w) << 24);
    }

    int PacketSnorm(float channel) {
        return int(Math::Clamp(channel, -1.0f, 1.0f) * 127 + (channel < 0 ? -0.5f : 0.5f));
    }

    class PacketWriter {
        uint64 buf;
        uint cap;
        Tessellator tess; // the last build; tests may alter it and call Encode

        // Call from the owning plugin context (not a GC destructor: Dev allocations have plugin ownership).
        void Release() {
            cache.Invalidate();
            if (buf != 0) g_devMem.Free(buf); // newest-first discipline: DevMem.as
            buf = 0;
            cap = 0;
        }

        PacketCache cache;  // T14b: encoded bytes per object (PacketCache.as); used when cache.copyBytes is set
        bool useCache = true;

        uint Write(FrameSnapshot@ s, uint64 seq, uint &out budgetSkipped) {
            budgetSkipped = 0;
            if (s is null || s.cam is null || !s.cam.ok) return 0;
            if (useCache && cache.copyBytes !is null) return WriteCached(s, seq, budgetSkipped);
            cache.Invalidate();
            tess.Build(s, budgetSkipped);
            return Encode(s.cam, seq);
        }

        // The cached path: the same admission and the same bytes as Build + Encode (Cache_MatchesFreshEncode).
        private uint WriteCached(FrameSnapshot@ s, uint64 seq, uint &out budgetSkipped) {
            uint ns, nt, nl, nd, degenerate;
            cache.Gather(s, budgetSkipped, ns, nt, nl, nd, degenerate);
            tess.degenerate = degenerate;
            uint nr = 0;
            for (uint i = 0; i < cache.frags.Length; i++) if (cache.frags[i].counts.trans > 0) nr++;
            uint64 size = PacketLength(ns, nt, nr, nl, nd);
            if (size > kPacketMaxBytes || !Reserve(uint(size))) {
                cache.Invalidate();
                return 0;
            }
            uint bytes = uint(size);
            // Unchanged fragments in the same order: the block already holds this body (only the header moves).
            if (cache.bodyValid && cache.lastBytes == bytes && cache.SameAsLast()) {
                cache.reusedBodies++;
            } else {
                uint built = 0;
                cache.body = cache.Assemble(s.cam, ns, nt, nl, nd, built);
                if (built != nr || uint64(kPacketHeader) + cache.body.Length != size
                    || (cache.body.Length > 0 && cache.copyBytes.CallInt32(buf + kPacketHeader, cache.body, uint(cache.body.Length)) != 0)) {
                    cache.Invalidate();
                    return 0;
                }
                cache.reusedBodies = 0;
            }
            WriteHeader(s.cam, seq, ns, nt, nr, nl, nd);
            cache.bodyValid = true;
            cache.lastBytes = bytes;
            cache.Commit(s.cam);
            return bytes;
        }

        private void WriteHeader(CamSnap@ cam, uint64 seq, uint ns, uint nt, uint nr, uint nl, uint nd) {
            Dev::Write(buf, kPacketMagic);
            Dev::Write(buf + 4, kPacketAbi);
            Dev::Write(buf + 8, seq);
            mat4 m = cam.nativeVp;
            Dev::Write(buf + 16, vec4(m.xx, m.xy, m.xz, m.xw));
            Dev::Write(buf + 32, vec4(m.yx, m.yy, m.yz, m.yw));
            Dev::Write(buf + 48, vec4(m.zx, m.zy, m.zz, m.zw));
            Dev::Write(buf + 64, vec4(m.tx, m.ty, m.tz, m.tw));
            Dev::Write(buf + 80, cam.pos);
            Dev::Write(buf + 92, uint(0));
            Dev::Write(buf + 96, cam.viewport);
            Dev::Write(buf + 112, vec4(cam.nearZ, cam.farZ, cam.pxScale, kWorldSlackM));
            Dev::Write(buf + 128, ns);
            Dev::Write(buf + 132, nt);
            Dev::Write(buf + 136, nr);
            Dev::Write(buf + 140, nl);
            Dev::Write(buf + 144, nd);
            Dev::Write(buf + 148, kWorldSlackPerM);
            Dev::Write(buf + 152, uint64(0));
        }

        // The translucent ranges must cover [0, nt) exactly: each in bounds, a multiple of 3, summing to nt.
        // The vertex copy below is driven by the range counts, so this bounds every write by the section.
        private bool RangesCover(uint nt) {
            uint64 total = 0;
            for (uint i = 0; i < tess.ranges.Length; i++) {
                auto range = tess.ranges[i];
                if (range.first > nt || range.count > nt - range.first || range.count % 3 != 0) return false;
                total += range.count;
            }
            return total == nt;
        }

        // The one empty packet submitted when visible content becomes empty (spec 02 § Frame freshness). It draws
        // nothing, so its camera is a fixed valid one: an identity matrix, near 0.1, far 1000 (the DLL validates
        // finiteness and near/far order). Returns the 160 bytes written, or 0 when the block cannot be allocated.
        uint EncodeEmpty(uint64 seq) {
            cache.bodyValid = false;
            if (!Reserve(kPacketHeader)) return 0;
            Dev::Write(buf, kPacketMagic);
            Dev::Write(buf + 4, kPacketAbi);
            Dev::Write(buf + 8, seq);
            Dev::Write(buf + 16, vec4(1, 0, 0, 0));
            Dev::Write(buf + 32, vec4(0, 1, 0, 0));
            Dev::Write(buf + 48, vec4(0, 0, 1, 0));
            Dev::Write(buf + 64, vec4(0, 0, 0, 1));
            Dev::Write(buf + 80, vec4(0, 0, 0, 0)); // cameraPos and its zero pad
            Dev::Write(buf + 96, vec4(0, 0, 1, 1));
            Dev::Write(buf + 112, vec4(0.1f, 1000, 1, 0));
            for (uint i = 128; i < kPacketHeader; i += 4) Dev::Write(buf + i, uint(0)); // counts and reserved
            return kPacketHeader;
        }

        // One block per writer lifetime, sized at the packet limit, freed only by Release. Growing (Allocate the new
        // block, Free the old) left the new block unmapped in game: both live crashes (T11a 02:18, T13 12:46) wrote
        // the header into it right after the first growth, in TessCount_MatchesEncodedObjects.
        // Returns true only when the block exists and kPacketHeader <= bytes <= cap; every write path checks it first.
        private bool Reserve(uint bytes) {
            if (buf == 0) {
#if DEV
                if (!testFailAllocate)
#endif
                buf = g_devMem.Allocate(kPacketMaxBytes);
                cap = buf == 0 ? 0 : kPacketMaxBytes;
                if (buf == 0) {
                    warn("Draw3D: Dev::Allocate(" + kPacketMaxBytes + ") failed; packet not written");
                    return false;
                }
            }
            return bytes >= kPacketHeader && bytes <= cap;
        }
#if DEV
        bool testFailAllocate; // test seam: Reserve behaves as if Dev::Allocate returned 0
#endif

        // Encodes the current tessellation; returns 0 (nothing written) when it is inconsistent or too large.
        uint Encode(CamSnap@ cam, uint64 seq) {
            uint ns = tess.solid.Length, nt = tess.trans.Length, nr = tess.ranges.Length;
            uint nl = tess.strokes.Length, nd = tess.dashes.Length;
            if (cam is null || !cam.ok || !RangesCover(nt)) return 0;
            uint64 size = PacketLength(ns, nt, nr, nl, nd);
            if (size > kPacketMaxBytes) return 0;
            uint bytes = uint(size);
            if (!Reserve(bytes)) return 0;

            WriteHeader(cam, seq, ns, nt, nr, nl, nd);

            uint64 p = buf + kPacketHeader;
            for (uint i = 0; i < ns; i++, p += kSolidRecord) {
                Dev::Write(p, tess.solid[i]);
                Dev::Write(p + 12, tess.normals[i]);
                Dev::Write(p + 16, tess.solidColors[i]);
            }
            p = Pad(p, ns, kSolidRecord);
            // Pull triangles in sorted range order. The source ranges are in admission order.
            uint64 r = p + PacketSection(nt, kTranslucentRecord);
            uint first = 0;
            for (uint i = 0; i < nr; i++, r += kRangeRecord) {
                auto range = tess.ranges[i];
                Dev::Write(r, first);
                Dev::Write(r + 4, range.count);
                Dev::Write(r + 8, range.flags);
                Dev::Write(r + 12, uint(0));
                first += range.count;
                for (uint j = range.first; j < range.first + range.count; j++, p += kTranslucentRecord) {
                    Dev::Write(p, tess.trans[j]);
                    Dev::Write(p + 12, tess.transColors[j]);
                }
            }
            Pad(p, nt, kTranslucentRecord);
            p = r;
            for (uint i = 0; i < nl; i++, p += kStrokeRecord) {
                auto stroke = tess.strokes[i];
                Dev::Write(p, stroke.p0s0);
                Dev::Write(p + 16, stroke.p1s1);
                Dev::Write(p + 32, stroke.halfWidth);
                Dev::Write(p + 36, stroke.rgba);
                Dev::Write(p + 40, stroke.dash);
                Dev::Write(p + 42, stroke.layer);
                Dev::Write(p + 43, stroke.flags);
                Dev::Write(p + 44, stroke.caps);
                Dev::Write(p + 46, uint16(0));
            }
            p = Pad(p, nl, kStrokeRecord);
            for (uint i = 0; i < nd; i++, p += kDashRecord) {
                auto dash = tess.dashes[i];
                Dev::Write(p, dash.onM);
                Dev::Write(p + 4, dash.offM);
                Dev::Write(p + 8, dash.phaseM);
                Dev::Write(p + 12, dash.kind); // u32 write also zeros the trailing three bytes
            }
            Pad(p, nd, kDashRecord);
            return bytes;
        }

        private uint64 Pad(uint64 p, uint count, uint stride) {
            uint padding = uint(PacketSection(count, stride) - uint64(count) * stride);
            // All wire strides are multiples of 4.
            for (uint i = 0; i < padding; i += 4) Dev::Write(p + i, uint(0));
            return p + padding;
        }
    }
}
