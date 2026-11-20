// Scratch (T14b): per-call costs of the packet-encode primitives. DEV-only, throwaway, lease l5 only.
// One Dev::Allocate block, freed once at the end (Openplanet's Dev::Free frees only the newest block correctly).
Import::Library@ g_lib;
Import::Function@ g_copyin, g_sum, g_addr;
string g_out;

string Folder() {
    string p = Meta::ExecutingPlugin().SourcePath.Replace("\\", "/");
    if (!p.EndsWith("/")) p += "/";
    return p;
}

void Line(const string &in s) { g_out += s + "\n"; print("t14bbench: " + s); }

void Report(const string &in what, int64 us, uint n) {
    Line(what + ": " + us + " us / " + n + " = " + Text::Format("%.4f", double(us) / double(n)) + " us each");
}

void Main() {
    @g_lib = Import::GetLibrary(Folder() + "bin/t14bbench.dll");
    if (g_lib is null) { error("t14bbench: no dll"); return; }
    @g_copyin = g_lib.GetFunction("copyin");
    @g_sum = g_lib.GetFunction("sum");
    @g_addr = g_lib.GetFunction("addr");
    sleep(2000);
    const uint N = 20000;
    const uint BYTES = 4 * 1024 * 1024;
    uint64 buf = Dev::Allocate(BYTES);
    if (buf == 0) { error("t14bbench: alloc"); return; }

    int64 t = Time::MicroStamp;
    for (uint i = 0; i < N; i++) Dev::Write(buf + (i % 1000000) * 4, i);
    Report("Dev::Write(uint)", Time::MicroStamp - t, N); yield();

    t = Time::MicroStamp;
    vec3 v3(1, 2, 3);
    for (uint i = 0; i < N; i++) Dev::Write(buf + (i % 200000) * 12, v3);
    Report("Dev::Write(vec3)", Time::MicroStamp - t, N);

    t = Time::MicroStamp;
    vec4 v4(1, 2, 3, 4);
    for (uint i = 0; i < N; i++) Dev::Write(buf + (i % 200000) * 16, v4);
    Report("Dev::Write(vec4)", Time::MicroStamp - t, N);

    // Empty loop baseline.
    t = Time::MicroStamp;
    uint acc = 0;
    for (uint i = 0; i < N; i++) acc += i;
    Report("empty loop (acc " + acc + ")", Time::MicroStamp - t, N);
    t = Time::MicroStamp;
    acc = 0;
    for (uint i = 0; i < N; i++) { acc += i; acc ^= i << 1; acc += i * 3; acc -= i >> 2; acc |= 1; acc += 7; acc ^= 5; acc += i; }
    Report("8-statement loop body (acc " + acc + ")", Time::MicroStamp - t, N);
    t = Time::MicroStamp;
    acc = 0;
    for (uint i = 0; i < N; i += 8) { acc += i; acc += i+1; acc += i+2; acc += i+3; acc += i+4; acc += i+5; acc += i+6; acc += i+7; }
    Report("unrolled x8 (per element)", Time::MicroStamp - t, N);
    yield();

    // MemoryBuffer writes.
    MemoryBuffer mb;
    mb.Resize(N * 4);
    mb.Seek(0);
    t = Time::MicroStamp;
    for (uint i = 0; i < N; i++) mb.Write(i);
    Report("MemoryBuffer.Write(uint)", Time::MicroStamp - t, N);
    mb.Seek(0);
    t = Time::MicroStamp;
    for (uint i = 0; i < N; i++) mb.Write(float(i));
    Report("MemoryBuffer.Write(float)", Time::MicroStamp - t, N);

    // array<float> indexed writes vs InsertLast.
    array<float> af;
    af.Resize(N);
    t = Time::MicroStamp;
    for (uint i = 0; i < N; i++) af[i] = float(i);
    Report("array<float>[i] =", Time::MicroStamp - t, N);
    array<float> ag;
    ag.Reserve(N);
    t = Time::MicroStamp;
    for (uint i = 0; i < N; i++) ag.InsertLast(float(i));
    Report("array<float>.InsertLast", Time::MicroStamp - t, N);
    yield();
    array<vec3> av;
    av.Reserve(N);
    t = Time::MicroStamp;
    for (uint i = 0; i < N; i++) av.InsertLast(vec3(float(i), 1, 2));
    Report("array<vec3>.InsertLast (reserved)", Time::MicroStamp - t, N);
    array<float> ah;
    t = Time::MicroStamp;
    for (uint i = 0; i < 2000; i++) ah.InsertLast(float(i));
    Report("array<float>.InsertLast unreserved n=2000", Time::MicroStamp - t, 2000);
    array<float> ai;
    ai.Resize(0);
    t = Time::MicroStamp;
    for (uint i = 0; i < 2000; i++) ai.InsertLast(float(i));
    ai.Resize(0);
    for (uint i = 0; i < 2000; i++) ai.InsertLast(float(i));
    Report("array<float>.InsertLast after Resize(0) reuse x2 n=2000", Time::MicroStamp - t, 4000);
    yield();

    // Trig.
    t = Time::MicroStamp;
    float s = 0;
    for (uint i = 0; i < N; i++) s += Math::Sin(float(i) * 0.001f);
    Report("Math::Sin (s " + s + ")", Time::MicroStamp - t, N); yield();

    // Bulk: MemoryBuffer → string (ReadString) → native memcpy into the Dev block.
    const uint B = 1024 * 1024;
    MemoryBuffer big;
    big.Resize(B);
    big.Seek(0);
    for (uint i = 0; i < B / 4; i++) big.Write(i); // includes zero bytes
    big.Seek(0);
    t = Time::MicroStamp;
    string bs = big.ReadString(B);
    int64 tRead = Time::MicroStamp - t;
    Line("ReadString(1 MiB): " + tRead + " us, length " + bs.Length);
    t = Time::MicroStamp;
    int rc = g_copyin.CallInt32(bs, buf, B);
    int64 tCopy = Time::MicroStamp - t;
    Line("copyin(string, 1 MiB): " + tCopy + " us, rc " + rc);
    uint expect = 0;
    for (uint i = 0; i < 64; i++) expect += uint(Dev::ReadUInt8(buf + i));
    uint got = g_sum.CallUInt32(bs, uint(64));
    Line("NUL check: first 64 bytes via Dev " + expect + ", via native string " + got);
    Line("Dev::ReadUInt32 at 4: " + Dev::ReadUInt32(buf + 4) + " (expect 1); at 4*1000: " + Dev::ReadUInt32(buf + 4000) + " (expect 1000)");
    // Does the string arrive by pointer (no copy)? Two calls: same address?
    uint64 a1 = g_addr.CallUInt64(bs), a2 = g_addr.CallUInt64(bs);
    Line("string address: " + Text::FormatPointer(a1) + " / " + Text::FormatPointer(a2));
    // Repeat for timing stability.
    t = Time::MicroStamp;
    for (uint k = 0; k < 10; k++) g_copyin.CallInt32(bs, buf, B);
    Report("copyin(1 MiB) x10", Time::MicroStamp - t, 10);
    big.Seek(0);
    t = Time::MicroStamp;
    for (uint k = 0; k < 10; k++) { big.Seek(0); string x = big.ReadString(B); }
    Report("ReadString(1 MiB) x10", Time::MicroStamp - t, 10);

    // Hex pattern route, small: 64 KiB.
    MemoryBuffer hx;
    hx.Resize(65536);
    hx.Seek(0);
    t = Time::MicroStamp;
    string hexs = hx.ReadToHex(65536);
    int64 tHex = Time::MicroStamp - t;
    t = Time::MicroStamp;
    Dev::Write(buf, hexs);
    Line("hex route 64 KiB: ReadToHex " + tHex + " us, Dev::Write(pattern) " + (Time::MicroStamp - t) + " us");

    Dev::Free(buf);
    IO::File f(IO::FromStorageFolder("bench.txt"), IO::FileMode::Write);
    f.Write(g_out);
    f.Close();
    Line("done");
}
