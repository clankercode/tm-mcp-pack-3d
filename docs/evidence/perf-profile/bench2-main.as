// Scratch (T14b, round 2): string assembly costs for a per-object encoded-bytes cache. DEV-only, throwaway, l5 only.
Import::Library@ g_lib;
Import::Function@ g_copyin, g_sum;
string g_out;

string Folder() {
    string p = Meta::ExecutingPlugin().SourcePath.Replace("\\", "/");
    if (!p.EndsWith("/")) p += "/";
    return p;
}
void Line(const string &in s) { g_out += s + "\n"; print("t14bbench2: " + s); }

string Piece(uint bytes, uint seed) {
    MemoryBuffer mb;
    mb.Resize(bytes);
    mb.Seek(0);
    for (uint i = 0; i < bytes / 4; i++) mb.Write(seed * 2654435761 + i);
    mb.Seek(0);
    return mb.ReadString(bytes);
}

void Main() {
    @g_lib = Import::GetLibrary(Folder() + "bin/t14bbench.dll");
    @g_copyin = g_lib.GetFunction("copyin");
    @g_sum = g_lib.GetFunction("sum");
    sleep(1500);
    uint64 dst = Dev::Allocate(4 * 1024 * 1024);

    // 2048 pieces of 1216 bytes (~2.5 MB, the mixed512 packet).
    array<string> pieces;
    int64 t = Time::MicroStamp;
    for (uint i = 0; i < 2048; i++) pieces.InsertLast(Piece(1216, i));
    Line("build 2048 pieces (MemoryBuffer + ReadString, per piece 304 writes): " + (Time::MicroStamp - t) + " us");
    yield();

    for (uint rep = 0; rep < 3; rep++) {
        t = Time::MicroStamp;
        string all;
        for (uint i = 0; i < pieces.Length; i++) all += pieces[i];
        int64 tCat = Time::MicroStamp - t;
        t = Time::MicroStamp;
        int rc = g_copyin.CallInt32(all, dst, all.Length);
        int64 tCopy = Time::MicroStamp - t;
        Line("rep " + rep + ": += 2048 pieces -> " + all.Length + " B in " + tCat + " us; native copy " + tCopy + " us rc " + rc);
        yield();
    }
    // Pre-sized: reserve by building once, then reuse the same string variable each tick.
    string keep;
    for (uint rep = 0; rep < 3; rep++) {
        t = Time::MicroStamp;
        keep = "";
        for (uint i = 0; i < pieces.Length; i++) keep += pieces[i];
        Line("reused var rep " + rep + ": " + (Time::MicroStamp - t) + " us");
        yield();
    }
    // Smaller: canonical-like, 8 pieces of ~3 KiB.
    t = Time::MicroStamp;
    string c;
    for (uint k = 0; k < 100; k++) { c = ""; for (uint i = 0; i < 8; i++) c += pieces[i] + pieces[i + 8]; }
    Line("canonical-like 8x2.4 KiB x100: " + (Time::MicroStamp - t) / 100 + " us each");
    // Verify the bytes arrive intact at the native side.
    string chk = pieces[0] + pieces[1];
    uint s1 = g_sum.CallUInt32(chk, chk.Length);
    uint s2 = 0;
    g_copyin.CallInt32(chk, dst, chk.Length);
    for (uint i = 0; i < chk.Length; i++) s2 += uint(Dev::ReadUInt8(dst + i));
    Line("intact: native sum " + s1 + " vs Dev readback " + s2 + " (length " + chk.Length + ")");
    // A header patch: writing 160 bytes into a string at offset 0 — build a header via MemoryBuffer.
    t = Time::MicroStamp;
    for (uint k = 0; k < 100; k++) {
        MemoryBuffer h;
        h.Resize(160);
        h.Seek(0);
        for (uint i = 0; i < 40; i++) h.Write(uint(i));
        h.Seek(0);
        string hs = h.ReadString(160);
    }
    Line("160 B header via MemoryBuffer x100: " + (Time::MicroStamp - t) / 100 + " us each");

    Dev::Free(dst);
    Line("done");
}
