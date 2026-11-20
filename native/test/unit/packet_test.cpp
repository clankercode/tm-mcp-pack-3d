// Frame packet validation (spec 03 § Frame packet) through the built DLL. The
// DLL exports no claim, so the slot's one-shot claim is checked on this host's
// own copy of packet.cpp (same source, separate state from the DLL's).
#include "fake_fixture.h"
#include "packet.h"

using namespace test;
namespace {
Api api;
const Fixture *fixture;
const char *goldenPath;
constexpr uint64_t kNoOffset = ~uint64_t{0};
constexpr uint32_t kRecord[5] = {20, 16, 16, 48, 16};  // the spec's record sizes, in section order
uint64_t align16(uint64_t n) { return (n + 15) & ~uint64_t{15}; }
bool always_readable(const void *, size_t) { return true; }

struct Bytes {
    alignas(16) unsigned char data[2048]{};
    uint32_t size = 0;
    template <typename T> void put(uint64_t at, T value) { std::memcpy(data + at, &value, sizeof(value)); }
};

// Writes spec-conformant packets for the decoder under test: the header, then
// each section at the next 16-byte boundary. The default packet uses every
// section, both range flags, a dashed and an undashed stroke, and caps.
struct PacketBuilder {
    static constexpr uint32_t kMax = 16;
    D3PacketHeader h{};
    D3SolidVertex solid[kMax]{};
    D3TranslucentVertex translucent[kMax]{};
    D3TranslucentRange ranges[kMax]{};
    D3StrokeSeg strokes[kMax]{};
    D3DashStyle dashes[kMax]{};

    explicit PacketBuilder(uint64_t seq) {
        h.magic = D3_PACKET_MAGIC;
        h.abiVersion = D3_ABI_VERSION;
        h.seq = seq;
        for (unsigned i = 0; i < 16; ++i) h.viewProj[i] = 0.25f * i - 1.f;
        h.cameraPos[0] = 1.f, h.cameraPos[1] = 2.f, h.cameraPos[2] = 3.f;
        h.viewport[2] = 320.f, h.viewport[3] = 200.f;
        h.nearZ = 0.1f, h.farZ = 1000.f, h.pxScale = 200.f / 1080.f;
        h.worldSlackM = 0.10f, h.worldSlackPerM = 0.002f;  // the producer defaults
        h.solidVerts = 6, h.translucentVerts = 6, h.translucentRanges = 2, h.strokeSegs = 2, h.dashStyles = 1;
        for (unsigned i = 0; i < kMax; ++i) {
            solid[i].pos[0] = float(i), solid[i].pos[1] = i + 0.5f, solid[i].pos[2] = -float(i);
            solid[i].normal[0] = 0, solid[i].normal[1] = 127, solid[i].normal[2] = 0;
            solid[i].layer = 0;  // overlay; the layer tests poke this
            solid[i].rgba[0] = 255, solid[i].rgba[1] = 0, solid[i].rgba[2] = 0, solid[i].rgba[3] = 255;
            translucent[i] = {{float(i), 1.f, 2.f}, {64, 64, 0, 128}};
        }
        ranges[0] = {0, 3, D3_RANGE_SINGLE_COVERAGE, 0};
        ranges[1] = {3, 3, D3_RANGE_CULL_FRONT, 0};
        strokes[0] = {{0, 0, 0}, 0, {10, 0, 0}, 10, 3, {0, 0, 0, 255}, 0, 0,
                      D3_STROKE_OPAQUE | D3_STROKE_NEW_LAYER, D3_CAP_ROUND | (D3_CAP_ARROW << 2), 0};
        strokes[1] = {{0, 1, 0}, 0, {0, 1, 5}, 5, 2, {20, 20, 20, 128}, D3_DASH_NONE, 1,
                      D3_STROKE_OVERLAY | D3_STROKE_JOIN_AT_START, D3_CAP_DOT, 0};
        dashes[0] = {2.f, 1.f, 0.5f, D3_DASH_KIND_DASH, {0, 0, 0}};
    }
    uint32_t count(int s) const {
        const uint32_t counts[] = {h.solidVerts, h.translucentVerts, h.translucentRanges, h.strokeSegs, h.dashStyles};
        return counts[s];
    }
    uint64_t offset(int s) const {
        uint64_t at = sizeof(h);
        for (int i = 0; i < s; ++i) at += align16(uint64_t(count(i)) * kRecord[i]);
        return at;
    }
    Bytes build() const {
        Bytes out;
        out.size = uint32_t(offset(5));
        std::memcpy(out.data, &h, sizeof(h));
        const void *records[] = {solid, translucent, ranges, strokes, dashes};
        for (int s = 0; s < 5; ++s) std::memcpy(out.data + offset(s), records[s], count(s) * kRecord[s]);
        return out;
    }
};
// Byte offsets in the default packet, from the spec layout.
enum : uint32_t { kSolid = 160, kTranslucent = 288, kRanges = 384, kStrokes = 416, kDashes = 512, kDefaultBytes = 528 };

struct Session {
    Fake f;
    uint64_t token = 0;
    Session() : f(fixture->make()) {
        std::printf("DBG session: fixture made\n");
        const int32_t rc = bind(api, f, token);
        std::printf("DBG session: bind rc=%d err='%s'\n", rc, api.LastError() ? api.LastError() : "");
        CHECK(rc == D3_OK);
    }
    ~Session() {
        CHECK(api.Detach(token) == D3_OK);
        CHECK(f.balanced());
    }
};

void expect_reject(uint64_t token, const void *packet, uint32_t bytes, const char *rule, uint64_t offset,
                   int32_t code, int line) {
    const D3Stats before = api.stats();
    const int rc = api.SubmitFrame(packet, bytes, token);
    // LastError is valid only until the next call, so copy it before Stats.
    char error[160] = "";
    const char *last = api.LastError();
    std::snprintf(error, sizeof(error), "%s", last ? last : "(null)");
    const D3Stats after = api.stats();
    char at[40] = "";
    if (offset != kNoOffset) std::snprintf(at, sizeof(at), " (offset %llu)", static_cast<unsigned long long>(offset));
    const bool ok = rc == code && std::strncmp(error, "packet: ", 8) == 0 && std::strstr(error, rule) &&
        std::strstr(error, at) && (offset != kNoOffset || !std::strstr(error, "(offset")) &&
        after.packetsRejected == before.packetsRejected + 1 && after.packetsAccepted == before.packetsAccepted &&
        after.lastPacketBytes == before.lastPacketBytes;
    check(ok, rule, line);
    if (!ok) std::fprintf(stderr, "  rc=%d LastError=\"%s\"; want %d \"%s\"%s\n", rc, error, code, rule, at);
}
void expect_accept(uint64_t token, const void *packet, uint32_t bytes, int line) {
    const D3Stats before = api.stats();
    const int rc = api.SubmitFrame(packet, bytes, token);
    char error[160] = "";
    const char *last = api.LastError();
    std::snprintf(error, sizeof(error), "%s", last ? last : "(null)");
    const D3Stats after = api.stats();
    D3PacketHeader h{};
    std::memcpy(&h, packet, sizeof(h));
    const bool ok = rc == D3_OK && after.packetsAccepted == before.packetsAccepted + 1 &&
        after.packetsRejected == before.packetsRejected && after.lastPacketBytes == bytes &&
        after.solidVerts == h.solidVerts && after.translucentVerts == h.translucentVerts &&
        after.strokeSegs == h.strokeSegs;
    check(ok, "packet accepted and counted", line);
    if (!ok) std::fprintf(stderr, "  rc=%d LastError=\"%s\"\n", rc, error);
}
void reject_packet(uint64_t token, const Bytes &p, const char *rule, uint64_t offset, int line) {
    expect_reject(token, p.data, p.size, rule, offset, D3_ERR_PACKET, line);
}
void accept_packet(uint64_t token, const Bytes &p, int line) { expect_accept(token, p.data, p.size, line); }
#define REJECT(token, p, rule, offset) reject_packet(token, p, rule, offset, __LINE__)
#define REJECT_N(token, ptr, n, rule, offset, code) expect_reject(token, ptr, n, rule, offset, code, __LINE__)
#define ACCEPT(token, p) accept_packet(token, p, __LINE__)
#define ACCEPT_N(token, ptr, n) expect_accept(token, ptr, n, __LINE__)

void exact_length_required() {
    std::printf("DBG el enter\n");
    Session s;
    const Bytes p = PacketBuilder(1).build();
    CHECK(p.size == kDefaultBytes);
    REJECT_N(s.token, p.data, p.size - 16, "length: 512 bytes, counts give 528", 128, D3_ERR_PACKET);
    REJECT_N(s.token, p.data, p.size + 16, "length: 544 bytes, counts give 528", 128, D3_ERR_PACKET);
    REJECT_N(s.token, p.data, p.size - 1, "length: 527 bytes", 128, D3_ERR_PACKET);
    REJECT_N(s.token, p.data, p.size + 1, "length: 529 bytes", 128, D3_ERR_PACKET);
    Bytes q = p;
    q.put<uint32_t>(140, 3);  // one stroke segment more than was written
    REJECT(s.token, q, "length: 528 bytes, counts give 576", 128);
    // 20 × 3221225478 wraps to 120 in 32 bits, which is the length of 6 vertices.
    q = p;
    q.put<uint32_t>(128, 3221225478u);
    REJECT(s.token, q, "counts give 64424509968", 128);
    q = p;
    q.put<uint32_t>(144, 0xFFFFFFFFu);
    REJECT(s.token, q, "counts give 68719477232", 128);
    ACCEPT(s.token, p);
    PacketBuilder empty(2);
    empty.h.solidVerts = empty.h.translucentVerts = empty.h.translucentRanges = 0;
    empty.h.strokeSegs = empty.h.dashStyles = 0;
    const Bytes e = empty.build();
    CHECK(e.size == 160);
    REJECT_N(s.token, e.data, 176, "length: 176 bytes, counts give 160", 128, D3_ERR_PACKET);
    ACCEPT(s.token, e);
}

void vertex_counts_div3() {
    std::printf("DBG vc enter\n");
    Session s;
    std::printf("DBG vc bound\n");
    PacketBuilder b(1);
    b.h.solidVerts = 4;
    std::printf("DBG vc built\n");
    REJECT(s.token, b.build(), "solidVerts: 4 is not a multiple of 3", 128);
    std::printf("DBG vc rej1\n");
    b = PacketBuilder(1);
    b.h.translucentVerts = 7;
    b.ranges[1].vertexCount = 4;
    REJECT(s.token, b.build(), "translucentVerts: 7 is not a multiple of 3", 132);
    b = PacketBuilder(1);
    b.ranges[1].vertexCount = 4;
    REJECT(s.token, b.build(), "translucentRanges[1].vertexCount: 4 is not a multiple of 3", kRanges + 16 + 4);
    ACCEPT(s.token, PacketBuilder(1).build());
}

void ranges_cover_exactly_once() {
    Session s;
    PacketBuilder b(1);
    b.ranges[1].firstVertex = 0;
    REJECT(s.token, b.build(), "translucentRanges[1].firstVertex: ranges overlap", kRanges + 16);
    b = PacketBuilder(1);
    b.ranges[0] = {3, 3, 0, 0};
    b.ranges[1] = {0, 3, 0, 0};
    REJECT(s.token, b.build(), "translucentRanges[0].firstVertex: ranges leave a gap", kRanges);
    b = PacketBuilder(1);
    b.h.translucentVerts = 9;  // 144 bytes, so the ranges start at 432
    b.ranges[1] = {6, 3, 0, 0};
    REJECT(s.token, b.build(), "translucentRanges[1].firstVertex: ranges leave a gap", 432 + 16);
    b = PacketBuilder(1);
    b.h.translucentRanges = 1;
    REJECT(s.token, b.build(), "translucentRanges: cover 3 of 6 translucent vertices", 136);
    b.h.translucentRanges = 0;
    REJECT(s.token, b.build(), "translucentRanges: cover 0 of 6 translucent vertices", 136);
    b = PacketBuilder(1);
    b.ranges[1].vertexCount = 6;
    REJECT(s.token, b.build(), "translucentRanges[1].vertexCount: range ends at 9, past translucentVerts 6",
           kRanges + 16 + 4);
    // 3 + 0xFFFFFFFF wraps to 2 in 32 bits.
    b.ranges[1].vertexCount = 0xFFFFFFFFu;
    REJECT(s.token, b.build(), "range ends at 4294967298, past translucentVerts 6", kRanges + 16 + 4);
    ACCEPT(s.token, PacketBuilder(1).build());
}

void dash_index_bounds() {
    Session s;
    PacketBuilder b(1);
    b.strokes[1].dashIndex = 1;
    REJECT(s.token, b.build(), "strokeSegs[1].dashIndex: 1 >= dashStyles 1", kStrokes + 48 + 40);
    b.strokes[1].dashIndex = 0xFFFE;
    REJECT(s.token, b.build(), "strokeSegs[1].dashIndex: 65534 >= dashStyles 1", kStrokes + 48 + 40);
    b = PacketBuilder(1);
    b.h.dashStyles = 0;  // strokes[0] still names style 0
    REJECT(s.token, b.build(), "strokeSegs[0].dashIndex: 0 >= dashStyles 0", kStrokes + 40);
    b.strokes[0].dashIndex = D3_DASH_NONE;
    ACCEPT(s.token, b.build());
    b = PacketBuilder(2);
    b.strokes[1].dashIndex = 0;
    ACCEPT(s.token, b.build());
}

void reserved_nonzero_rejected() {
    Session s;
    const Bytes p = PacketBuilder(1).build();
    struct Case { uint32_t poke; uint8_t bits; uint32_t field; const char *rule; };
    const Case cases[] = {
        {92, 0x01, 92, "cameraPad: reserved field nonzero"},
        {95, 0x80, 92, "cameraPad: reserved field nonzero"},
        {153, 0x01, 152, "reserved[0]: reserved field nonzero"},
        {159, 0x80, 156, "reserved[1]: reserved field nonzero"},
        {kRanges + 16 + 8, 0x08, kRanges + 16 + 8, "translucentRanges[1].flags: unknown bits 0x8"},
        {kRanges + 16 + 11, 0x80, kRanges + 16 + 8, "translucentRanges[1].flags: unknown bits 0x80000000"},
        {kRanges + 16 + 12, 0x01, kRanges + 16 + 12, "translucentRanges[1].reserved: reserved field nonzero"},
        {kStrokes + 48 + 43, 0x20, kStrokes + 48 + 43, "strokeSegs[1].flags: unknown bits 0x20"},
        {kStrokes + 48 + 45, 0x01, kStrokes + 48 + 44, "strokeSegs[1].capFlags: unknown bits 0x100"},
        {kStrokes + 48 + 46, 0x01, kStrokes + 48 + 46, "strokeSegs[1].reserved: reserved field nonzero"},
        {kStrokes + 48 + 47, 0x80, kStrokes + 48 + 46, "strokeSegs[1].reserved: reserved field nonzero"},
        {kDashes + 12, 0x02, kDashes + 12, "dashStyles[0].kind: unknown kind 2"},
        {kDashes + 13, 0x01, kDashes + 13, "dashStyles[0].reserved: reserved field nonzero"},
        {kDashes + 14, 0x01, kDashes + 14, "dashStyles[0].reserved: reserved field nonzero"},
        {kDashes + 15, 0x01, kDashes + 15, "dashStyles[0].reserved: reserved field nonzero"},
    };
    for (const Case &c : cases) {
        Bytes q = p;
        q.data[c.poke] |= c.bits;
        REJECT(s.token, q, c.rule, c.field);
    }
    ACCEPT(s.token, p);
}

void nonfinite_rejected() {
    Session s;
    const Bytes p = PacketBuilder(1).build();
    // Every float field, using the last record of each section.
    uint32_t offsets[64];
    unsigned n = 0;
    for (uint32_t at = 16; at < 124; at += 4)
        if (at != 92) offsets[n++] = at;  // viewProj, cameraPos, viewport, nearZ, farZ, pxScale
    for (uint32_t k = 0; k < 3; ++k) {
        offsets[n++] = kSolid + 5 * 20 + 4 * k;
        offsets[n++] = kTranslucent + 5 * 16 + 4 * k;
        offsets[n++] = kDashes + 4 * k;
    }
    for (uint32_t k = 0; k < 9; ++k) offsets[n++] = kStrokes + 48 + 4 * k;
    CHECK(n == 44);
    const uint32_t bad[] = {0x7FC00000u, 0xFFC00000u, 0x7F800001u, 0x7F800000u, 0xFF800000u};
    for (unsigned i = 0; i < n; ++i)
        for (uint32_t bits : bad) {
            Bytes q = p;
            q.put(offsets[i], bits);
            REJECT(s.token, q, "nonfinite float", offsets[i]);
        }
    ACCEPT(s.token, p);
    // The extremes of the finite range are accepted.
    Bytes q = PacketBuilder(2).build();
    q.put<uint32_t>(16, 0x7F7FFFFFu);   // FLT_MAX
    q.put<uint32_t>(80, 0x00000001u);   // smallest subnormal
    q.put<uint32_t>(kStrokes + 12, 0xFF7FFFFFu);
    ACCEPT(s.token, q);
}

void near_far_ordering() {
    Session s;
    PacketBuilder b(1);
    const float badNear[] = {0.f, -0.f, -1.f};
    for (float z : badNear) {
        b.h.nearZ = z;
        REJECT(s.token, b.build(), "nearZ: must be > 0", 112);
    }
    b.h.nearZ = 5.f, b.h.farZ = 5.f;
    REJECT(s.token, b.build(), "farZ: must be > nearZ", 116);
    b.h.farZ = 4.f;
    REJECT(s.token, b.build(), "farZ: must be > nearZ", 116);
    b.h.nearZ = 1e-6f, b.h.farZ = 2e-6f;
    ACCEPT(s.token, b.build());
}

void magic_and_abi_rejected() {
    Session s;
    const Bytes p = PacketBuilder(1).build();
    Bytes q = p;
    q.put<uint32_t>(0, 0x4C503344u);
    REJECT(s.token, q, "magic: 0x4c503344 is not 'D3PK'", 0);
    q.put<uint32_t>(0, 0);
    REJECT(s.token, q, "magic: 0x00000000 is not 'D3PK'", 0);
    // Spec 03 § Versioning: same MM, and no newer mm than this image.
    const uint32_t newerMinor = (D3_ABI_VERSION & 0xFFFF0000u) | ((((D3_ABI_VERSION >> 8) & 0xFFu) + 1) << 8);
    const uint32_t versions[] = {0x00020000u, newerMinor, 0x00000000u, 0x01010000u, 0x00000001u};
    for (uint32_t v : versions) {
        q = p;
        q.put(4, v);
        REJECT(s.token, q, "abiVersion: ", 4);
    }
    ACCEPT(s.token, p);
    q = PacketBuilder(2).build();
    q.put<uint32_t>(4, 0x00010001u);  // a patch level does not change the layout
    q.put<float>(124, 0.f), q.put<float>(148, 0.f);  // the 1.1 slack defaults are reserved in a 1.0 packet
    ACCEPT(s.token, q);
}

void stale_seq_rejected_pending_untouched() {
    {
        Session s;
        ACCEPT(s.token, PacketBuilder(10).build());
        REJECT(s.token, PacketBuilder(10).build(), "seq: stale, 10 <= last accepted 10", 8);
        REJECT(s.token, PacketBuilder(9).build(), "seq: stale, 9 <= last accepted 10", 8);
        REJECT(s.token, PacketBuilder(0).build(), "seq: stale, 0 <= last accepted 10", 8);
        ACCEPT(s.token, PacketBuilder(11).build());
    }
    // The slot itself, on this host's copy of packet.cpp.
    using namespace draw3d;
    packet_reset();
    D3Stats stats{};
    char error[160];
    PacketBuilder a(5);
    a.strokes[0].halfWidthPx = 7.f;
    const Bytes first = a.build();
    PacketBuilder b(5);
    b.strokes[0].halfWidthPx = 9.f;
    PacketBuilder c(6);
    c.h.reserved[0] = 1;
    CHECK(packet_submit(first.data, first.size, always_readable, stats, error, sizeof(error)) == D3_OK);
    Bytes same = b.build(), older = PacketBuilder(4).build(), malformed = c.build();
    CHECK(packet_submit(same.data, same.size, always_readable, stats, error, sizeof(error)) == D3_ERR_PACKET);
    CHECK(std::strstr(error, "seq: stale") != nullptr);
    CHECK(packet_submit(older.data, older.size, always_readable, stats, error, sizeof(error)) == D3_ERR_PACKET);
    CHECK(packet_submit(malformed.data, malformed.size, always_readable, stats, error, sizeof(error)) == D3_ERR_PACKET);
    CHECK(packet_submit(first.data, 100, always_readable, stats, error, sizeof(error)) == D3_ERR_PACKET);
    CHECK(stats.packetsAccepted == 1 && stats.packetsRejected == 4);
    const PendingFrame *frame = nullptr;
    CHECK(packet_claim(&frame) && frame);
    if (frame) {
        CHECK(frame->bytes == first.size && std::memcmp(frame->header, first.data, first.size) == 0);
        CHECK(frame->header->seq == 5 && frame->strokes && frame->strokes[0].halfWidthPx == 7.f);
    }
    CHECK(!packet_claim(&frame) && !frame);
    // A rejected seq was not consumed.
    c.h.reserved[0] = 0;
    malformed = c.build();
    CHECK(packet_submit(malformed.data, malformed.size, always_readable, stats, error, sizeof(error)) == D3_OK);
    packet_reset();
}

void over_8mib_rejected() {
    Session s;
    SYSTEM_INFO sys{};
    GetSystemInfo(&sys);
    auto *pages = static_cast<unsigned char *>(VirtualAlloc(nullptr, 2 * sys.dwPageSize, MEM_RESERVE, PAGE_NOACCESS));
    CHECK(pages && VirtualAlloc(pages, sys.dwPageSize, MEM_COMMIT, PAGE_READWRITE));
    if (!pages) return;
    // Only the header is mapped: any read past it faults the test host.
    unsigned char *header = pages + sys.dwPageSize - sizeof(D3PacketHeader);
    PacketBuilder b(1);
    b.h.solidVerts = b.h.translucentVerts = b.h.translucentRanges = b.h.strokeSegs = b.h.dashStyles = 0;
    std::memcpy(header, &b.h, sizeof(b.h));
    REJECT_N(s.token, header, D3_PACKET_MAX_BYTES + 16, "size: 8388624 bytes exceeds the 8 MiB limit", kNoOffset,
             D3_ERR_PACKET);
    REJECT_N(s.token, header, D3_PACKET_MAX_BYTES + 1, "exceeds the 8 MiB limit", kNoOffset, D3_ERR_PACKET);
    REJECT_N(s.token, header, 0xFFFFFFFFu, "exceeds the 8 MiB limit", kNoOffset, D3_ERR_PACKET);
    VirtualFree(pages, 0, MEM_RELEASE);

    // Exactly 8 MiB: zeroed dash styles fill everything after the header.
    const uint32_t limit = D3_PACKET_MAX_BYTES;
    auto *big = static_cast<unsigned char *>(VirtualAlloc(nullptr, limit + 16, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE));
    CHECK(big);
    if (!big) return;
    b.h.dashStyles = (limit - 160) / 16;
    std::memcpy(big, &b.h, sizeof(b.h));
    ACCEPT_N(s.token, big, limit);
    b.h.seq = 2, b.h.dashStyles += 1;
    std::memcpy(big, &b.h, sizeof(b.h));
    REJECT_N(s.token, big, limit + 16, "size: 8388624 bytes exceeds the 8 MiB limit", kNoOffset, D3_ERR_PACKET);

    // The image owns a copy at the limit, and smaller packets after it.
    using namespace draw3d;
    packet_reset();
    D3Stats stats{};
    char error[160];
    b.h.dashStyles -= 1;
    std::memcpy(big, &b.h, sizeof(b.h));
    CHECK(packet_submit(big, limit, always_readable, stats, error, sizeof(error)) == D3_OK);
    const PendingFrame *frame = nullptr;
    CHECK(packet_claim(&frame) && frame && frame->bytes == limit && frame->dashes &&
          reinterpret_cast<const unsigned char *>(frame->dashes) == reinterpret_cast<const unsigned char *>(frame->header) + 160 &&
          static_cast<const void *>(frame->header) != big);
    const Bytes small = PacketBuilder(3).build();
    CHECK(packet_submit(small.data, small.size, always_readable, stats, error, sizeof(error)) == D3_OK);
    CHECK(packet_claim(&frame) && frame && frame->bytes == small.size &&
          std::memcmp(frame->header, small.data, small.size) == 0);
    packet_reset();
    VirtualFree(big, 0, MEM_RELEASE);
}

void short_or_unreadable_rejected() {
    Session s;
    const Bytes p = PacketBuilder(1).build();
    REJECT_N(s.token, p.data, 0, "size: 0 bytes is shorter than the 160-byte header", kNoOffset, D3_ERR_PACKET);
    REJECT_N(s.token, p.data, 159, "size: 159 bytes is shorter than the 160-byte header", kNoOffset, D3_ERR_PACKET);
    REJECT_N(s.token, nullptr, 0, "shorter than the 160-byte header", kNoOffset, D3_ERR_PACKET);
    REJECT_N(s.token, nullptr, p.size, "pointer: not readable for 528 bytes", kNoOffset, D3_ERR_ARGS);
    SYSTEM_INFO sys{};
    GetSystemInfo(&sys);
    auto *pages = static_cast<unsigned char *>(VirtualAlloc(nullptr, 2 * sys.dwPageSize, MEM_RESERVE, PAGE_NOACCESS));
    CHECK(pages && VirtualAlloc(pages, sys.dwPageSize, MEM_COMMIT, PAGE_READWRITE));
    if (pages) {
        REJECT_N(s.token, pages + sys.dwPageSize, p.size, "pointer: not readable", kNoOffset, D3_ERR_ARGS);
        // A valid header whose sections run into an unmapped page.
        unsigned char *straddle = pages + sys.dwPageSize - 160;
        std::memcpy(straddle, p.data, 160);
        REJECT_N(s.token, straddle, p.size, "pointer: not readable for 528 bytes", kNoOffset, D3_ERR_ARGS);
        VirtualFree(pages, 0, MEM_RELEASE);
    }
    ACCEPT(s.token, p);
}

void claim_is_one_shot() {
    using namespace draw3d;
    packet_reset();
    D3Stats stats{};
    char error[160];
    const PendingFrame dummy{};
    const PendingFrame *frame = &dummy;
    CHECK(!packet_claim(&frame) && !frame);
    const PacketBuilder b(1);
    Bytes p = b.build();
    CHECK(packet_submit(p.data, p.size, always_readable, stats, error, sizeof(error)) == D3_OK);
    CHECK(stats.packetsAccepted == 1 && stats.lastPacketBytes == p.size && stats.solidVerts == 6 &&
          stats.translucentVerts == 6 && stats.strokeSegs == 2);
    const Bytes original = p;
    std::memset(p.data, 0xCC, sizeof(p.data));  // the slot holds a copy, not the caller's pointer
    CHECK(packet_claim(&frame) && frame);
    if (frame) {
        const auto *base = reinterpret_cast<const unsigned char *>(frame->header);
        CHECK(frame->bytes == original.size && std::memcmp(base, original.data, original.size) == 0);
        CHECK(reinterpret_cast<const unsigned char *>(frame->solid) == base + kSolid);
        CHECK(reinterpret_cast<const unsigned char *>(frame->translucent) == base + kTranslucent);
        CHECK(reinterpret_cast<const unsigned char *>(frame->ranges) == base + kRanges);
        CHECK(reinterpret_cast<const unsigned char *>(frame->strokes) == base + kStrokes);
        CHECK(reinterpret_cast<const unsigned char *>(frame->dashes) == base + kDashes);
        CHECK(frame->solid[5].pos[1] == 5.5f && frame->ranges[1].flags == D3_RANGE_CULL_FRONT);
        CHECK(frame->strokes[1].dashIndex == D3_DASH_NONE && frame->dashes[0].phaseM == 0.5f);
    }
    CHECK(!packet_claim(&frame) && !frame);
    // Only the newest of two submits is claimable.
    const Bytes two = PacketBuilder(2).build(), three = PacketBuilder(3).build();
    CHECK(packet_submit(two.data, two.size, always_readable, stats, error, sizeof(error)) == D3_OK);
    CHECK(packet_submit(three.data, three.size, always_readable, stats, error, sizeof(error)) == D3_OK);
    CHECK(packet_claim(&frame) && frame && frame->header->seq == 3);
    CHECK(!packet_claim(&frame));
    // An empty packet is claimable once and has no sections.
    PacketBuilder e(4);
    e.h.solidVerts = e.h.translucentVerts = e.h.translucentRanges = e.h.strokeSegs = e.h.dashStyles = 0;
    const Bytes empty = e.build();
    CHECK(packet_submit(empty.data, empty.size, always_readable, stats, error, sizeof(error)) == D3_OK);
    CHECK(packet_claim(&frame) && frame && frame->bytes == 160 && !frame->solid && !frame->translucent &&
          !frame->ranges && !frame->strokes && !frame->dashes);
    // Reset clears the slot and the sequence state.
    const Bytes five = PacketBuilder(5).build();
    CHECK(packet_submit(five.data, five.size, always_readable, stats, error, sizeof(error)) == D3_OK);
    packet_reset();
    CHECK(!packet_claim(&frame) && !frame);
    const Bytes one = PacketBuilder(1).build();
    CHECK(packet_submit(one.data, one.size, always_readable, stats, error, sizeof(error)) == D3_OK);
    packet_reset();
}

void bind_detach_and_device_loss_reset_sequence() {
    auto f = fixture->make();
    uint64_t first = 0, second = 0, third = 0;
    const Bytes p1 = PacketBuilder(1).build(), p100 = PacketBuilder(100).build();
    CHECK(bind(api, f, first) == D3_OK);
    ACCEPT(first, p100);
    REJECT(first, p1, "seq: stale, 1 <= last accepted 100", 8);
    // A new binding resets the sequence; token and state errors are not packet rejections.
    CHECK(bind(api, f, second) == D3_OK);
    const D3Stats before = api.stats();
    CHECK(api.SubmitFrame(p1.data, p1.size, first) == D3_ERR_ARGS);
    ACCEPT(second, p1);
    CHECK(api.Detach(second) == D3_OK);
    CHECK(api.SubmitFrame(p1.data, p1.size, second) == D3_ERR_STATE);
    CHECK(api.stats().packetsRejected == before.packetsRejected);
    CHECK(bind(api, f, third) == D3_OK);
    ACCEPT(third, p100);
    f.removed = DXGI_ERROR_DEVICE_REMOVED;
    CHECK(api.DrawNow(third) == D3_ERR_DEVICE_LOST);  // lost before the pending p100 was claimed
    CHECK(api.stats().state == D3_IDLE);
    f.removed = S_OK;
    CHECK(bind(api, f, third) == D3_OK);
    // T13 batch item 9: device loss reset the pending slot, so the rebound
    // image has nothing to claim (the unclaimed p100 is gone, not drawn late).
    const uint32_t missed = api.stats().missedOpportunities;
    CHECK(api.DrawNow(third) == D3_OK && api.stats().missedOpportunities == missed + 1 && f.getBufferCalls == 0);
    ACCEPT(third, p1);
    CHECK(api.Detach(third) == D3_OK && f.balanced());
}

// T13 batch item 7 (R25): the bytes between a section's last record and the
// next 16-byte boundary are reserved. Only SolidVertex (20 bytes) leaves
// padding: 6 solid vertices end at 280, padded to 288.
void section_padding_must_be_zero() {
    Session s;
    const Bytes p = PacketBuilder(1).build();
    for (uint32_t at = kSolid + 6 * 20; at < kTranslucent; ++at) {
        Bytes q = p;
        q.data[at] = 0x01;
        REJECT(s.token, q, "solidVerts: padding byte nonzero", at);
    }
    // 1 solid vertex short of a triangle is rejected earlier; 3 vertices end at
    // 220 and pad to 224, with the next section at 224.
    PacketBuilder b(1);
    b.h.solidVerts = 3;
    Bytes q = b.build();
    CHECK(q.size == kDefaultBytes - 64);
    q.data[160 + 60 + 3] = 0x80;
    REJECT(s.token, q, "solidVerts: padding byte nonzero", 160 + 60 + 3);
    ACCEPT(s.token, p);
}

// T13 batch item 9: every undefined bit is reserved, not just the lowest.
void reserved_bits_each_rejected() {
    Session s;
    const Bytes p = PacketBuilder(1).build();
    for (uint32_t bit = 4; bit < 16; ++bit) {  // capFlags bits 4-15 (4-7 in the low byte)
        Bytes q = p;
        const uint16_t caps = uint16_t(D3_CAP_DOT | (1u << bit));
        std::memcpy(q.data + kStrokes + 48 + 44, &caps, sizeof(caps));
        char rule[64];
        std::snprintf(rule, sizeof(rule), "strokeSegs[1].capFlags: unknown bits 0x%x", 1u << bit);
        REJECT(s.token, q, rule, kStrokes + 48 + 44);
    }
    // StrokeSeg.flags bits 0-4 are defined in 1.1 (bit 4 is world); 5-7 are reserved.
    for (uint32_t bit = 5; bit < 8; ++bit) {
        Bytes q = p;
        q.data[kStrokes + 48 + 43] |= uint8_t(1u << bit);
        char rule[64];
        std::snprintf(rule, sizeof(rule), "strokeSegs[1].flags: unknown bits 0x%x", 1u << bit);
        REJECT(s.token, q, rule, kStrokes + 48 + 43);
    }
    ACCEPT(s.token, p);
}

// T13 batch item 9: a zero-length translucent range is legal anywhere in the
// tiling (it covers nothing) and the pass skips it.
void zero_length_translucent_ranges() {
    Session s;
    PacketBuilder b(1);
    b.h.translucentRanges = 4;
    b.ranges[0] = {0, 0, D3_RANGE_SINGLE_COVERAGE, 0};
    b.ranges[1] = {0, 3, 0, 0};
    b.ranges[2] = {3, 0, D3_RANGE_CULL_FRONT, 0};
    b.ranges[3] = {3, 3, 0, 0};
    ACCEPT(s.token, b.build());
    // ...but it still must start where the previous range ended.
    PacketBuilder c(2);
    c.h.translucentRanges = 3;
    c.ranges[0] = {0, 3, 0, 0};
    c.ranges[1] = {4, 0, 0, 0};
    c.ranges[2] = {3, 3, 0, 0};
    REJECT(s.token, c.build(), "translucentRanges[1].firstVertex: ranges leave a gap at 3, next is 4", kRanges + 16);
    // Every range empty with no translucent vertices.
    PacketBuilder e(3);
    e.h.translucentVerts = 0;
    e.h.translucentRanges = 2;
    e.ranges[0] = {0, 0, 0, 0};
    e.ranges[1] = {0, 0, 0, 0};
    ACCEPT(s.token, e.build());
}

// T13 batch item 9: failing to grow the image's copy buffer is
// D3_ERR_RESOURCE, counted as a rejection, and leaves the pending slot and
// the sequence untouched (host copy of packet.cpp, DRAW3D_PACKET_SEAMS).
void copy_growth_failure_is_resource() {
    using namespace draw3d;
    packet_reset();
    D3Stats stats{};
    char error[160] = "";
    const Bytes first = PacketBuilder(1).build();
    CHECK(packet_submit(first.data, first.size, always_readable, stats, error, sizeof(error)) == D3_OK);
    // Above the 64 KiB granule the buffers already hold, so the copy must grow.
    const uint32_t big = 0x20000;
    auto *data = static_cast<unsigned char *>(VirtualAlloc(nullptr, big, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE));
    CHECK(data);
    if (!data) return;
    PacketBuilder b(2);
    b.h.solidVerts = b.h.translucentVerts = b.h.translucentRanges = b.h.strokeSegs = 0;
    b.h.dashStyles = (big - 160) / 16;
    std::memcpy(data, &b.h, sizeof(b.h));
    packet_seams.failGrowth = true;
    const int32_t rc = packet_submit(data, big, always_readable, stats, error, sizeof(error));
    packet_seams.failGrowth = false;
    CHECK(rc == D3_ERR_RESOURCE && std::strstr(error, "packet: copy: cannot allocate 131072 bytes"));
    CHECK(stats.packetsAccepted == 1 && stats.packetsRejected == 1 && stats.lastPacketBytes == first.size);
    // The pending packet is still the first one, and seq 2 was not consumed.
    const PendingFrame *frame = nullptr;
    CHECK(packet_claim(&frame) && frame && frame->header->seq == 1 && frame->bytes == first.size);
    CHECK(packet_submit(data, big, always_readable, stats, error, sizeof(error)) == D3_OK);
    CHECK(packet_claim(&frame) && frame && frame->header->seq == 2 && frame->bytes == big);
    packet_reset();
    VirtualFree(data, 0, MEM_RELEASE);
}

// T17 (spec 03 § Layer, 1.1): the layer carriers are reserved in a 1.0 packet and
// defined in a 1.1 one; a 1.0 DLL would reject the bits, so the minor bump is not
// additive (spec 03 § Versioning).
void abi_1_1_accepted_1_0_reserved_rules() {
    Session s;
    constexpr uint32_t kV10 = 0x00010000u;
    struct Poke { uint32_t at; uint8_t bits; uint32_t field; const char *rule; };
    const Poke pokes[] = {
        {kSolid + 15, 0x01, kSolid + 15, "solidVerts[0].layer: reserved in a 1.0 packet"},
        {kSolid + 5 * 20 + 15, 0x01, kSolid + 5 * 20 + 15, "solidVerts[5].layer: reserved in a 1.0 packet"},
        {kRanges + 8, 0x04, kRanges + 8, "translucentRanges[0].flags: unknown bits 0x4"},
        {kStrokes + 43, 0x10, kStrokes + 43, "strokeSegs[0].flags: unknown bits 0x10"},
    };
    for (const Poke &p : pokes) {
        Bytes q = PacketBuilder(1).build();
        q.put<uint32_t>(4, kV10);
        q.put<float>(124, 0.f), q.put<float>(148, 0.f);  // the builder's 1.1 slack defaults are reserved in 1.0
        q.data[p.at] |= p.bits;
        REJECT(s.token, q, p.rule, p.field);
    }
    // The two 1.1 header floats are reserved zero in a 1.0 packet.
    Bytes q = PacketBuilder(1).build();
    q.put<uint32_t>(4, kV10);
    q.put<float>(148, 0.f), q.put<float>(124, 0.10f);
    REJECT(s.token, q, "worldSlackM: reserved in a 1.0 packet", 124);
    q = PacketBuilder(1).build();
    q.put<uint32_t>(4, kV10);
    q.put<float>(124, 0.f), q.put<float>(148, 0.002f);
    REJECT(s.token, q, "worldSlackPerM: reserved in a 1.0 packet", 148);
    // A clean 1.0 packet (reserved fields zero) is still accepted by this 1.1 image.
    q = PacketBuilder(1).build();
    q.put<uint32_t>(4, kV10);
    q.put<float>(124, 0.f);
    q.put<float>(148, 0.f);
    ACCEPT(s.token, q);
    // The same bits under the 1.1 stamp are accepted (layer 1 on every solid vertex,
    // world range flags, a world stroke segment, nonzero slack).
    PacketBuilder b(2);
    for (unsigned i = 0; i < PacketBuilder::kMax; ++i) b.solid[i].layer = 1;
    b.ranges[0].flags |= D3_RANGE_WORLD;
    b.ranges[1].flags |= D3_RANGE_WORLD;
    b.strokes[0].flags |= uint8_t(D3_STROKE_WORLD);
    b.strokes[1].flags |= uint8_t(D3_STROKE_WORLD);
    ACCEPT(s.token, b.build());
}

// T17: SolidVertex byte 15 is the scene layer, 0 or 1 (1.1).
void layer_values_0_or_1() {
    Session s;
    PacketBuilder b(1);
    b.solid[5].layer = 2;
    REJECT(s.token, b.build(), "solidVerts[5].layer: must be 0 or 1, got 2", kSolid + 5 * 20 + 15);
    b.solid[5].layer = 255;
    REJECT(s.token, b.build(), "solidVerts[5].layer: must be 0 or 1, got 255", kSolid + 5 * 20 + 15);
    b.solid[3].layer = b.solid[4].layer = b.solid[5].layer = 1;  // a whole world triangle
    ACCEPT(s.token, b.build());
    b.h.seq = 2;
    b.solid[3].layer = b.solid[4].layer = b.solid[5].layer = 0;
    ACCEPT(s.token, b.build());
    // One world vertex in an overlay triangle is a mixed triangle (below).
}

// T17: the three vertices of one solid triangle must agree on the layer (spec 03
// § Layer). The offset names the disagreeing vertex; the message the triangle.
void solid_triangle_mixed_layer_rejected() {
    Session s;
    PacketBuilder b(1);
    b.solid[2].layer = 1;  // triangle 0: vertices 0, 1 overlay; vertex 2 world
    REJECT(s.token, b.build(), "solidVerts[0].layer: triangle mixes layers", kSolid + 2 * 20 + 15);
    b.solid[0].layer = b.solid[1].layer = 1;
    ACCEPT(s.token, b.build());  // triangle 0 now all world
    b.h.seq = 2;
    b.solid[4].layer = 1;  // triangle 1: vertices 3, 5 overlay (default), vertex 4 world
    REJECT(s.token, b.build(), "solidVerts[1].layer: triangle mixes layers", kSolid + 4 * 20 + 15);
    b.solid[3].layer = 1;
    b.solid[5].layer = 1;
    ACCEPT(s.token, b.build());  // both triangles world
}

// T17: the two 1.1 slack header floats (spec 03 § Frame packet).
void slack_range() {
    Session s;
    PacketBuilder b(1);
    b.h.worldSlackM = -0.1f;
    REJECT(s.token, b.build(), "worldSlackM: must be >= 0", 124);
    b.h.worldSlackM = 1000.f;  // no upper bound: metres of slack are the producer's choice
    ACCEPT(s.token, b.build());
    b.h.seq = 2;
    b.h.worldSlackPerM = 0.1f;
    REJECT(s.token, b.build(), "worldSlackPerM: must be >= 0 and < 0.1", 148);
    b.h.worldSlackPerM = -1.f;
    REJECT(s.token, b.build(), "worldSlackPerM: must be >= 0 and < 0.1", 148);
    b.h.worldSlackPerM = 0.0999f;
    ACCEPT(s.token, b.build());
    b.h.seq = 3;
    // NaN slack is a nonfinite float (both fields), like every other float.
    for (uint32_t at : {124u, 148u}) {
        Bytes q = PacketBuilder(3).build();
        q.put<uint32_t>(at, 0x7FC00000u);
        REJECT(s.token, q, "nonfinite float", at);
    }
    b.h.worldSlackM = 0.f, b.h.worldSlackPerM = 0.f;
    ACCEPT(s.token, b.build());
}

// T17: TranslucentRange flags bit 2 (world) in 1.1.
void translucent_range_world_bit() {
    Session s;
    PacketBuilder b(1);
    b.ranges[1].flags = D3_RANGE_WORLD;
    ACCEPT(s.token, b.build());
    b.h.seq = 2;
    b.ranges[1].flags = D3_RANGE_WORLD | D3_RANGE_SINGLE_COVERAGE | D3_RANGE_CULL_FRONT;
    ACCEPT(s.token, b.build());
    b.h.seq = 3;
    b.ranges[1].flags = D3_RANGE_WORLD | 0x08u;
    REJECT(s.token, b.build(), "translucentRanges[1].flags: unknown bits 0x8", kRanges + 16 + 8);
    // A world range with no translucent vertices at all is legal (a callout-only scene).
    PacketBuilder e(4);
    e.h.translucentVerts = 0;
    e.h.translucentRanges = 0;
    ACCEPT(s.token, e.build());
}

// T17: StrokeSeg flags bit 4 (world) in 1.1.
void stroke_world_bit() {
    Session s;
    PacketBuilder b(1);
    b.strokes[1].flags |= uint8_t(D3_STROKE_WORLD);
    ACCEPT(s.token, b.build());
    b.h.seq = 2;
    b.strokes[1].flags |= 0x20u;
    REJECT(s.token, b.build(), "strokeSegs[1].flags: unknown bits 0x20", kStrokes + 48 + 43);
    // A chevron overlay mark (bit 3) on a world path carries both bits.
    b.h.seq = 3;
    b.strokes[1].flags = uint8_t(D3_STROKE_OVERLAY | D3_STROKE_JOIN_AT_START | D3_STROKE_WORLD);
    ACCEPT(s.token, b.build());
}

void decode_golden_if_present() {
    const HANDLE file = goldenPath ? CreateFileA(goldenPath, GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING,
                                                 FILE_ATTRIBUTE_NORMAL, nullptr) : INVALID_HANDLE_VALUE;
    if (file == INVALID_HANDLE_VALUE) {
        // T13 batch item 8 (R26): a committed digest means the golden must exist.
        char digest[MAX_PATH + 8] = "";
        if (goldenPath) std::snprintf(digest, sizeof(digest), "%s.sha256", goldenPath);
        const bool expected = goldenPath && GetFileAttributesA(digest) != INVALID_FILE_ATTRIBUTES;
        if (expected) std::fprintf(stderr, "  %s exists but %s does not\n", digest, goldenPath);
        CHECK(!expected);
        if (!expected)
            std::printf("decode_golden_if_present SKIP (%s not present)\n", goldenPath ? goldenPath : "no golden path");
        return;
    }
    LARGE_INTEGER size{};
    CHECK(GetFileSizeEx(file, &size) && size.QuadPart >= 160 && size.QuadPart <= D3_PACKET_MAX_BYTES);
    const auto bytes = static_cast<uint32_t>(size.QuadPart);
    auto *data = static_cast<unsigned char *>(VirtualAlloc(nullptr, bytes ? bytes : 1, MEM_COMMIT | MEM_RESERVE,
                                                           PAGE_READWRITE));
    DWORD read = 0;
    const bool loaded = data && size.QuadPart <= D3_PACKET_MAX_BYTES && ReadFile(file, data, bytes, &read, nullptr) &&
        read == bytes && bytes >= 160;
    CloseHandle(file);
    CHECK(loaded);
    if (loaded) {
        {
            Session s;
            ACCEPT_N(s.token, data, bytes);
        }
        using namespace draw3d;
        packet_reset();
        D3Stats stats{};
        char error[160] = "";
        CHECK(packet_submit(data, bytes, always_readable, stats, error, sizeof(error)) == D3_OK);
        const PendingFrame *frame = nullptr;
        if (packet_claim(&frame) && frame) {
            const D3PacketHeader &h = *frame->header;
            std::printf("golden %s: %u bytes, seq %llu, solid %u, translucent %u in %u ranges, strokes %u, dashes %u\n",
                        goldenPath, bytes, static_cast<unsigned long long>(h.seq), h.solidVerts, h.translucentVerts,
                        h.translucentRanges, h.strokeSegs, h.dashStyles);
        } else {
            std::fprintf(stderr, "  golden rejected: %s\n", error);
        }
        packet_reset();
    }
    if (data) VirtualFree(data, 0, MEM_RELEASE);
}
}  // namespace

int main(int argc, char **argv) {
    REQUIRE(argc == 4 || argc == 5);
    REQUIRE(api.open(argv[1]));
    const Fixture runtimes(argv[2], argv[3]);
    fixture = &runtimes;
    goldenPath = argc == 5 ? argv[4] : nullptr;
    run("exact_length_required", exact_length_required);
    run("vertex_counts_div3", vertex_counts_div3);
    run("ranges_cover_exactly_once", ranges_cover_exactly_once);
    run("dash_index_bounds", dash_index_bounds);
    run("reserved_nonzero_rejected", reserved_nonzero_rejected);
    run("nonfinite_rejected", nonfinite_rejected);
    run("stale_seq_rejected_pending_untouched", stale_seq_rejected_pending_untouched);
    run("over_8mib_rejected", over_8mib_rejected);
    run("near_far_ordering", near_far_ordering);
    run("magic_and_abi_rejected", magic_and_abi_rejected);
    run("short_or_unreadable_rejected", short_or_unreadable_rejected);
    run("claim_is_one_shot", claim_is_one_shot);
    run("bind_detach_and_device_loss_reset_sequence", bind_detach_and_device_loss_reset_sequence);
    run("section_padding_must_be_zero", section_padding_must_be_zero);
    run("reserved_bits_each_rejected", reserved_bits_each_rejected);
    run("zero_length_translucent_ranges", zero_length_translucent_ranges);
    run("abi_1_1_accepted_1_0_reserved_rules", abi_1_1_accepted_1_0_reserved_rules);
    run("layer_values_0_or_1", layer_values_0_or_1);
    run("solid_triangle_mixed_layer_rejected", solid_triangle_mixed_layer_rejected);
    run("slack_range", slack_range);
    run("translucent_range_world_bit", translucent_range_world_bit);
    run("stroke_world_bit", stroke_world_bit);
    run("copy_growth_failure_is_resource", copy_growth_failure_is_resource);
    run("decode_golden_if_present", decode_golden_if_present);
    CHECK(api.ReleaseAll() == D3_OK);
    return report();
}
