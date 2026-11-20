// SCRATCH probe (l5 only): drive the pack DLL's DEV-only D3_DevDepthProbe against the viewport's bitmaps.
// Commands (S_Cmd, run when S_Seq changes):
//   scan                      every CPlugBitmap on the viewport: offset, texture, D3D11 desc (sets each in turn)
//   set <hexoff>              hold that viewport bitmap's texture (and its SRV)
//   params m A B C far clear biasM biasF
//   read x y [x y ...]        read depth texels at the next draws; logged by `samples`
//   samples
//   clear
[Setting name="seq"] int S_Seq = 0;
[Setting name="cmd"] string S_Cmd = "";

Import::Library@ g_lib;
Import::Function@ g_probe;
uint64 g_buf = 0;
int g_lastSeq = 0;

string Hex(uint64 v) { return Text::Format("0x%llx", v); }
bool Plausible(uint64 p) { return p > 0x10000 && p < 0x7fffffffffff && (p & 7) == 0; }

bool Load() {
    if (g_probe !is null) return true;
    string bin = IO::FromDataFolder("Plugins/tm-mcp-pack-3d/bin/");
    string name = IO::File(bin + "current.txt", IO::FileMode::Read).ReadToEnd().Trim();
    @g_lib = Import::GetLibrary(bin + name);
    if (g_lib is null) { print("HZ load failed " + bin + name); return false; }
    @g_probe = g_lib.GetFunction("D3_DevDepthProbe");
    print("HZ loaded " + name + " probe " + (g_probe !is null));
    return g_probe !is null;
}

uint64 TextureAt(uint off) {
    auto vp = GetApp().Viewport;
    uint64 bmp = Dev::GetOffsetUint64(vp, off);
    if (!Plausible(bmp)) return 0;
    try {
        if (Dev::SafeReadUInt64(bmp) != Dev::GetOffsetUint64(CPlugBitmap(), 0)) return 0;
        uint64 ri = Dev::SafeReadUInt64(bmp + 0xA8);
        if (!Plausible(ri)) return 0;
        uint64 tex = Dev::SafeReadUInt64(ri + 0x258);
        return Plausible(tex) ? tex : 0;
    } catch { return 0; }
}

string LastError() {
    auto f = g_lib.GetFunction("D3_LastError");
    uint64 p = f.CallPointer();
    return p == 0 ? "" : Dev::ReadCString(p);
}

string Set(uint off, uint64 tex) {
    int rc = g_probe.CallInt32(uint(1), tex, g_buf, uint(256));
    if (rc != 0) return "rc " + rc + " " + LastError();
    string s = "";
    array<string> names = {"size", "w", "h", "mips", "array", "fmt", "samples", "quality", "usage", "bind", "cpu", "misc", "srvFmt", "srvHr"};
    for (uint i = 1; i < names.Length; i++) {
        uint v = Dev::ReadUInt32(g_buf + 4 * i);
        s += " " + names[i] + "=" + (i >= 9 ? Text::Format("0x%x", v) : "" + v);
    }
    return s;
}

void Run(const string &in cmd) {
    auto t = cmd.Split(" ");
    print("HZ cmd: " + cmd);
    if (!Load()) return;
    if (t[0] == "scan") {
        for (uint off = 0; off < 0x7200; off += 8) {
            uint64 tex = TextureAt(off);
            if (tex == 0) continue;
            print("HZ +" + Hex(off) + " tex " + Hex(tex) + Set(off, tex));
        }
        Set(0, 0);
    } else if (t[0] == "set") {
        uint off = Text::ParseUInt(t[1], 16);
        uint64 tex = TextureAt(off);
        print("HZ set +" + Hex(off) + " tex " + Hex(tex) + Set(off, tex));
    } else if (t[0] == "clear") {
        print("HZ clear" + Set(0, 0));
    } else if (t[0] == "params") {
        for (uint i = 0; i < 8; i++) Dev::Write(g_buf + 4 * i, i + 1 < t.Length ? Text::ParseFloat(t[i + 1]) : 0.0f);
        int rc = g_probe.CallInt32(uint(2), uint64(0), g_buf, uint(32));
        print("HZ params rc " + rc + (rc != 0 ? " " + LastError() : ""));
    } else if (t[0] == "read") {
        uint n = 0;
        for (uint i = 1; i + 1 < t.Length && n < 8; i += 2, n++) {
            Dev::Write(g_buf + 8 * n, uint(Text::ParseUInt(t[i])));
            Dev::Write(g_buf + 8 * n + 4, uint(Text::ParseUInt(t[i + 1])));
        }
        int rc = g_probe.CallInt32(uint(3), uint64(0), g_buf, uint(8 * n));
        print("HZ read rc " + rc + (rc != 0 ? " " + LastError() : ""));
    } else if (t[0] == "samples") {
        int rc = g_probe.CallInt32(uint(4), uint64(0), g_buf, uint(256));
        if (rc != 0) { print("HZ samples rc " + rc + " " + LastError()); return; }
        uint ready = Dev::ReadUInt32(g_buf + 4), count = Dev::ReadUInt32(g_buf + 8), draws = Dev::ReadUInt32(g_buf + 12);
        string s = "HZ samples ready=" + ready + " count=" + count + " draws=" + draws;
        for (uint i = 0; i < count; i++) {
            uint64 a = g_buf + 16 + 20 * i;
            s += " | (" + Dev::ReadUInt32(a) + "," + Dev::ReadUInt32(a + 4) + ") raw=" + Text::Format("0x%08x", Dev::ReadUInt32(a + 8))
                + "/" + Text::Format("0x%08x", Dev::ReadUInt32(a + 12)) + " v=" + Text::Format("%.7f", Dev::ReadFloat(a + 16));
        }
        print(s);
    } else if (t[0] == "cam") {
        auto cams = GetApp().Viewport.Cameras;
        for (uint i = 0; i < cams.Length; i++) {
            auto c = cams[i];
            print("HZ cam " + i + " overlay=" + c.m_IsOverlay3d + " near=" + c.NearZ + " far=" + c.FarZ + " fov=" + c.Fov
                + " loc=" + c.Location.tx + "," + c.Location.ty + "," + c.Location.tz);
        }
    }
}

void Main() {
    g_buf = Dev::Allocate(256);
    g_lastSeq = S_Seq;
    print("HZ ready seq " + S_Seq);
}

void Render() {
    if (S_Seq == g_lastSeq) return;
    g_lastSeq = S_Seq;
    try { Run(S_Cmd); } catch { print("HZ error: " + getExceptionInfo()); }
}

void OnDestroyed() {
    if (g_probe !is null && g_buf != 0) {
        try { Set(0, 0); } catch { /* swallow */ }
    }
    if (g_buf != 0) Dev::Free(g_buf);
    g_buf = 0;
}
