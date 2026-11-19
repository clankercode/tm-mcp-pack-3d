#if DEV
namespace Tests {
    class PacketProbe {
        Draw3D::PacketWriter writer;
        uint bytes, skipped;
        array<uint> counts(5), at(5);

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

    [Test]
    void Layout_MatchesSpec(Tests::Context@ ctx) {
        auto s = PacketScene("{'id':'box','kind':'box','min':[-1,-1,18],'max':[1,1,20]},"
            "{'id':'path','kind':'path','color':'bad','points':[[0,0,20],[5,0,20]]},"
            "{'id':'ball','kind':'sphere','center':[1,0,20],'outlinePx':0}");
        PacketProbe p;
        p.Write(s, 0x1122334455667788);
        if (p.U32(0) != 0x4B503344 || p.U32(4) != 0x00010000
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
        if (p.U32(92) != 0 || p.U32(124) != 0 || p.U32(148) != 0 || p.U32(152) != 0 || p.U32(156) != 0
            || p.U32(p.at[2] + 12) != 0 || p.U16(p.at[3] + 46) != 0 || p.U32(p.at[4] + 12) != 0)
            throw("Reserved fields must be zero on reuse");
        for (uint i = 0; i < 5; i++) {
            uint end = i == 4 ? p.bytes : p.at[i + 1];
            for (uint j = p.at[i] + p.counts[i] * sizes[i]; j < end; j++)
                if (p.U8(j) != 0) throw("Nonzero section padding at " + j);
        }
        s.objs.Resize(0);
        p.Write(s);
        if (p.bytes != 160 || p.writer.cap != cap) throw("Expected empty header and unchanged high-water capacity");
        p.writer.Release();
    }

    [Test]
    void Packet_GoldenBytes(Tests::Context@ ctx) {
        mat4 rot = mat4::Rotate(0.17f, vec3(0, 1, 0)) * mat4::Rotate(0.21f, vec3(1, 0, 0)) * mat4::Rotate(-0.06f, vec3(0, 0, 1));
        auto cam = Draw3D::CamFromValues(iso4(mat4::Translate(vec3(475, 60, 350)) * rot),
            78, 1.71f, 0.15f, 4100, vec4(13, 27, 1910, 1007));
        // docs/brief/README.md, at scene time 0, with the fade settled.
        auto s = PacketScene("{'id':'zone','kind':'box','min':[480,9,520],'max':[544,25,584],'color':'info'},"
            "{'id':'route','kind':'path','points':[[400,10,500],[470,12,540],[520,18,560],[600,10,620]],"
            "'smooth':'catmull','stroke':{'style':'screen','widthPx':5},'endCap':'arrow'},"
            "{'id':'ball','kind':'sphere','radiusM':0.8,'follow':{'path':'route','durationSec':4,'loop':'loop'}},"
            "{'id':'note','kind':'callout','anchor':{'object':'ball'},'text':'Shortcut: 1.2 s faster','target':{'screen':[0.72,0.18]}}", cam);
        PacketProbe p;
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
        const string expected = "4821e40a0bf7d8f3dd0f23a5591ff51bad8c7ad6e478b670b175b84651e27f90";
        string hash = Crypto::Sha256(raw);
        if (hash != expected) throw("Canonical packet SHA-256 mismatch: " + hash + "; expected " + expected);
        print("canonical.packet sha256: " + hash);
        p.writer.Release();
    }
}
#endif
