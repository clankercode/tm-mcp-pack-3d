#if DEV
namespace Tests {
    // Owns a packet buffer: every test releases it on both exit paths (R53 amended),
    // `try { ... } catch { p.Fail(getExceptionInfo()); } p.writer.Release();`.
    class PacketProbe {
        Draw3D::PacketWriter writer;
        uint bytes, skipped;
        array<uint> counts(5), at(5);

        void Fail(const string &in error) {
            writer.Release();
            throw(error);
        }

        void Write(Draw3D::FrameSnapshot@ s, uint64 seq = 1) {
            bytes = writer.Write(s, seq, skipped);
            if (bytes < 160 || writer.buf == 0) throw("Expected an encoded frame packet, got " + bytes + " bytes");
            const array<uint> sizes = {20, 16, 16, 48, 16};
            uint offset = 160;
            for (uint i = 0; i < 5; i++) {
                at[i] = offset;
                counts[i] = U32(128 + 4 * i);
                offset += (counts[i] * sizes[i] + 15) / 16 * 16;
            }
            if (bytes != offset) throw("Packet length: expected " + offset + ", got " + bytes);
        }
        uint U32(uint at) { return Dev::ReadUInt32(writer.buf + at); }
        uint U16(uint at) { return Dev::ReadUInt16(writer.buf + at); }
        uint U8(uint at) { return Dev::ReadUInt8(writer.buf + at); }
        float F(uint at) { return Dev::ReadFloat(writer.buf + at); }
        vec3 P(uint at) { return Dev::ReadVec3(writer.buf + at); }
    }

    // Spec 02 § Frame freshness: the one empty packet is a valid 160-byte header with zero counts, a newer seq,
    // finite floats and near < far, written into the same reused block.
    [Test]
    void EmptyPacket_HeaderOnly(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            for (uint i = 0; i < 160; i += 4) {
                if (p.writer.EncodeEmpty(7) != 160) throw("EncodeEmpty must write 160 bytes");
                Dev::Write(p.writer.buf + i, uint(0xFFFFFFFF)); // poison one word, then rewrite
            }
            if (p.writer.EncodeEmpty(9) != 160) throw("EncodeEmpty must write 160 bytes");
            if (p.U32(0) != 0x4B503344 || p.U32(4) != 0x00010100 || Dev::ReadUInt64(p.writer.buf + 8) != 9)
                throw("Wrong identity or seq");
            for (uint at = 128; at < 160; at += 4) if (p.U32(at) != 0) throw("Count or reserved word at " + at + " not zero");
            if (p.U32(92) != 0 || p.U32(124) != 0) throw("Reserved header words must be zero");
            for (uint at = 16; at < 124; at += 4) {
                if (at == 92) continue;
                float f = p.F(at);
                if (Math::IsNaN(f) || Math::IsInf(f)) throw("Non-finite float at " + at);
            }
            if (!(p.F(112) > 0) || !(p.F(116) > p.F(112))) throw("Expected 0 < near < far");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    [Test]
    void Layout_MatchesSpec(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            auto s = PacketScene("{'id':'box','kind':'box','min':[-1,-1,18],'max':[1,1,20]},"
                "{'id':'path','kind':'path','color':'bad','points':[[0,0,20],[5,0,20]]},"
                "{'id':'ball','kind':'sphere','center':[1,0,20],'outlinePx':0}");
            p.Write(s, 0x1122334455667788);
            if (p.U32(0) != 0x4B503344 || p.U32(4) != 0x00010100
                || Dev::ReadUInt64(p.writer.buf + 8) != 0x1122334455667788) throw("Wrong packet identity or sequence");
            auto matrix = Draw3D::WireMatrix(s.cam);
            for (uint i = 0; i < 16; i++) if (p.F(16 + 4 * i) != matrix[i]) throw("Wrong wire matrix float " + i);
            ExpectPathVec(p.P(80), s.cam.pos, "camera position");
            if (Dev::ReadVec4(p.writer.buf + 96) != s.cam.viewport || p.F(112) != s.cam.nearZ
                || p.F(116) != s.cam.farZ || p.F(120) != s.cam.pxScale) throw("Wrong camera scalars");
            const array<uint> sizes = {20, 16, 16, 48, 16};
            for (uint i = 0; i < 5; i++) {
                if (p.counts[i] == 0 || p.at[i] % 16 != 0) throw("Section absent or unaligned: " + i);
            }
            if (p.U8(179) != 255 || p.U8(175) != 0) throw("Solid RGBA / normal.w convention");
            uint cap = p.writer.cap;
            // Poison the reused block, including inter-section padding and all reserved fields.
            for (uint i = 0; i < p.bytes; i += 4) Dev::Write(p.writer.buf + i, uint(0xFFFFFFFF));
            p.Write(s);
            // T17 (ABI 1.1): 124 is worldSlackM and 148 worldSlackPerM; 152..160 stay reserved.
            if (p.U32(92) != 0 || Math::Abs(p.F(124) - 0.10f) > 1e-6f || Math::Abs(p.F(148) - 0.002f) > 1e-9f
                || p.U32(152) != 0 || p.U32(156) != 0
                || p.U32(p.at[2] + 12) != 0 || p.U16(p.at[3] + 46) != 0 || p.U32(p.at[4] + 12) != 0)
                throw("Reserved fields must be zero (and the slack floats at their defaults) on reuse");
            for (uint i = 0; i < 5; i++) {
                uint end = i == 4 ? p.bytes : p.at[i + 1];
                for (uint j = p.at[i] + p.counts[i] * sizes[i]; j < end; j++)
                    if (p.U8(j) != 0) throw("Nonzero section padding at " + j);
            }
            s.objs.Resize(0);
            p.Write(s);
            if (p.bytes != 160 || p.writer.cap != cap) throw("Expected empty header and unchanged high-water capacity");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    // The translucent copy is driven by the range counts, so the writer must refuse (and write nothing)
    // unless the ranges cover the emitted vertices exactly, whatever the tessellator produced.
    [Test]
    void Packet_RangeMismatchWritesNothing(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            auto s = PacketScene("{'id':'a','kind':'box','center':[0,0,20],'size':[2,2,2],'outline':false},"
                "{'id':'b','kind':'box','center':[0,0,30],'size':[2,2,2],'outline':false}");
            p.Write(s);
            uint nt = p.counts[1];
            if (p.writer.tess.ranges.Length != 2 || nt != 72 || p.writer.Encode(s.cam, 2) != p.bytes)
                throw("setup: two translucent boxes must re-encode unchanged");
            auto r0 = p.writer.tess.ranges[0], r1 = p.writer.tess.ranges[1];
            uint first0 = r0.first, count0 = r0.count, first1 = r1.first, count1 = r1.count;
            const array<string> cases = {"a count past the end", "a range starting at the end",
                                         "a count not a multiple of 3", "a missing range", "a repeated range"};
            for (uint k = 0; k < cases.Length; k++) {
                p.writer.tess.ranges.Resize(2);
                @p.writer.tess.ranges[0] = r0;
                @p.writer.tess.ranges[1] = r1;
                r0.first = first0;
                r0.count = count0;
                r1.first = first1;
                r1.count = count1;
                if (k == 0) r0.count = nt - r0.first + 3;
                else if (k == 1) r1.first = nt;
                else if (k == 2) r0.count -= 1;
                else if (k == 3) p.writer.tess.ranges.RemoveLast();
                else p.writer.tess.ranges.InsertLast(r1);
                Dev::Write(p.writer.buf, uint(0)); // the header is the first write; it must not happen
                if (p.writer.Encode(s.cam, 3 + k) != 0 || p.U32(0) != 0)
                    throw("Encode (Write's encoding step) must return 0 without writing for " + cases[k]);
            }
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    // Crash #3 seam (R61): range counts off by ±14/±16 and the fault's register values (0xFFFFFFF2, 0xFFFFFFF0)
    // as first/count; a failed allocation. Each must return 0 with the poisoned block untouched.
    [Test]
    void Packet_NegativeMismatchWritesNothing(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            auto s = PacketScene("{'id':'a','kind':'box','center':[0,0,20],'size':[2,2,2],'outline':false},"
                "{'id':'b','kind':'box','center':[0,0,30],'size':[2,2,2],'outline':false}");
            p.Write(s);
            auto r0 = p.writer.tess.ranges[0];
            uint first0 = r0.first, count0 = r0.count;
            const array<int> deltas = {-16, -14, 14, 16};
            const array<uint> wild = {0xFFFFFFF2, 0xFFFFFFF0};
            for (uint k = 0; k < deltas.Length + 2 * wild.Length; k++) {
                r0.first = first0;
                r0.count = count0;
                if (k < deltas.Length) r0.count = uint(int(count0) + deltas[k]);
                else if (k < deltas.Length + wild.Length) r0.count = wild[k - deltas.Length];
                else r0.first = wild[k - deltas.Length - wild.Length];
                for (uint i = 0; i < 160; i += 4) Dev::Write(p.writer.buf + i, uint(0xA5A5A5A5));
                if (p.writer.Encode(s.cam, 10 + k) != 0) throw("Encode must refuse mismatch case " + k);
                for (uint i = 0; i < 160; i += 4)
                    if (p.U32(i) != 0xA5A5A5A5) throw("Mismatch case " + k + " wrote header byte " + i);
            }
            r0.first = first0;
            r0.count = count0;
            p.writer.Release();
            p.writer.testFailAllocate = true;
            if (p.writer.Encode(s.cam, 20) != 0 || p.writer.EncodeEmpty(21) != 0 || p.writer.buf != 0 || p.writer.cap != 0)
                throw("A failed allocation must write nothing and leave no block");
            p.writer.testFailAllocate = false;
            if (p.writer.Encode(s.cam, 22) != p.bytes) throw("Encode must recover after the allocation fault clears");
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }

    [Test]
    void Packet_GoldenBytes(Tests::Context@ ctx) {
        PacketProbe p;
        try {
            mat4 rot = mat4::Rotate(0.17f, vec3(0, 1, 0)) * mat4::Rotate(0.21f, vec3(1, 0, 0)) * mat4::Rotate(-0.06f, vec3(0, 0, 1));
            auto cam = Draw3D::CamFromValues(iso4(mat4::Translate(vec3(475, 60, 350)) * rot),
                78, 1.71f, 0.15f, 4100, vec4(13, 27, 1910, 1007));
            // docs/brief/README.md, at scene time 0, with the fade settled.
            auto s = PacketScene("{'id':'zone','kind':'box','min':[480,9,520],'max':[544,25,584],'color':'info'},"
                "{'id':'route','kind':'path','points':[[400,10,500],[470,12,540],[520,18,560],[600,10,620]],"
                "'smooth':'catmull','stroke':{'style':'screen','widthPx':5},'endCap':'arrow'},"
                "{'id':'ball','kind':'sphere','radiusM':0.8,'follow':{'path':'route','durationSec':4,'loop':'loop'}},"
                "{'id':'note','kind':'callout','anchor':{'object':'ball'},'text':'Shortcut: 1.2 s faster','target':{'screen':[0.72,0.18]}}", cam);
            p.Write(s, 42);
            if (p.counts[0] == 0 || p.counts[1] != 36 || p.counts[2] != 1 || p.counts[3] <= 12 || p.skipped != 0)
                throw("Expected the canonical box, path, and sphere (callout excluded)");
            // Dev::Read is a display-format hex dump, not a binary string.
            MemoryBuffer data;
            for (uint i = 0; i < p.bytes; i++) data.Write(uint8(p.U8(i)));
            data.Seek(0);
            string raw = data.ReadString(data.GetSize());
            IO::File file(IO::FromStorageFolder("canonical.packet"), IO::FileMode::Write);
            file.Write(raw);
            file.Close();
            const string expected = "T17-STEP5-REGENERATED-1.1-GOLDEN-00000000000000000000000000000000000000000000000000";
            string hash = Crypto::Sha256(raw);
            if (hash != expected) throw("Canonical packet SHA-256 mismatch: " + hash + "; expected " + expected);
            print("canonical.packet sha256: " + hash);
        } catch {
            p.Fail(getExceptionInfo());
        }
        p.writer.Release();
    }
}
#endif
