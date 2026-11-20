#include "packet.h"
#include <windows.h>
#include <cstdarg>
#include <cstdio>
#include <cstring>

namespace draw3d {
namespace {
constexpr uint64_t kNoOffset = ~uint64_t{0};
constexpr uint32_t kHeader = sizeof(D3PacketHeader);
constexpr uint64_t kRecord[5] = {sizeof(D3SolidVertex), sizeof(D3TranslucentVertex),
                                 sizeof(D3TranslucentRange), sizeof(D3StrokeSeg), sizeof(D3DashStyle)};

// Two image-owned buffers: a submit is copied into `staging` and validated
// there, so a rejection never touches `pending`; acceptance swaps them. A
// claimed frame therefore survives at least the next submit. One callback
// thread (spec 03 § Threading) makes the swap and the claim atomic.
struct Buffer { unsigned char *data; uint32_t capacity; };
struct Slot {
    Buffer pending, staging;
    PendingFrame frame, claimed;
    bool hasPending, hasSeq;
    uint64_t lastSeq;
};
Slot slot{};  // zero-initialised data: nothing runs at image load or unload
}  // namespace
#ifdef DRAW3D_PACKET_SEAMS
PacketSeams packet_seams{};
#endif
namespace {

bool reserve(Buffer &b, uint32_t bytes) {
    if (b.capacity >= bytes) return true;
#ifdef DRAW3D_PACKET_SEAMS
    if (packet_seams.failGrowth) return false;  // leaves the buffer as it was
#endif
    if (b.data) VirtualFree(b.data, 0, MEM_RELEASE);
    b = {};
    // Grow in allocation-granularity steps; bytes <= 8 MiB, so this cannot wrap.
    const uint32_t capacity = (bytes + 0xFFFFu) & ~0xFFFFu;
    auto *data = static_cast<unsigned char *>(VirtualAlloc(nullptr, capacity, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE));
    if (!data) return false;
    b = {data, capacity};
    return true;
}
void release(Buffer &b) {
    if (b.data) VirtualFree(b.data, 0, MEM_RELEASE);
    b = {};
}

struct Report {
    char *out;
    size_t capacity;
    D3Stats &stats;
};
// "packet: <field>: <rule> (offset N)", counted as one rejected packet.
__attribute__((format(gnu_printf, 4, 5)))
int32_t reject(Report &r, int32_t code, uint64_t offset, const char *format, ...) {
    ++r.stats.packetsRejected;
    if (!r.out || !r.capacity) return code;
    size_t used = 0;
    int n = std::snprintf(r.out, r.capacity, "packet: ");
    if (n > 0) used = static_cast<size_t>(n);
    if (used < r.capacity) {
        va_list args;
        va_start(args, format);
        n = std::vsnprintf(r.out + used, r.capacity - used, format, args);
        va_end(args);
        if (n > 0) used += static_cast<size_t>(n);
    }
    if (offset != kNoOffset && used < r.capacity)
        std::snprintf(r.out + used, r.capacity - used, " (offset %llu)", static_cast<unsigned long long>(offset));
    return code;
}

// Index of the first nonfinite float among `n` at `p`, or -1. Bit test, so it
// holds under any floating-point compiler flags.
int nonfinite(const unsigned char *p, int n) {
    for (int i = 0; i < n; ++i) {
        uint32_t bits;
        std::memcpy(&bits, p + 4 * i, sizeof(bits));
        if ((bits & 0x7F800000u) == 0x7F800000u) return i;
    }
    return -1;
}
// The packet was written for ABI 0x00MMmmpp: same MM, and no newer mm than
// this image implements (spec 03 § Versioning). The patch level is not layout.
bool abi_compatible(uint32_t v) {
    return (v >> 16) == (D3_ABI_VERSION >> 16) && ((v >> 8) & 0xFFu) <= ((D3_ABI_VERSION >> 8) & 0xFFu);
}

int32_t validate_header(const D3PacketHeader &h, uint32_t bytes, Report &r, uint64_t (&at)[6]) {
    if (h.magic != D3_PACKET_MAGIC)
        return reject(r, D3_ERR_PACKET, 0, "magic: 0x%08x is not 'D3PK'", h.magic);
    if (!abi_compatible(h.abiVersion))
        return reject(r, D3_ERR_PACKET, 4, "abiVersion: 0x%08x is incompatible with 0x%08x", h.abiVersion,
                      D3_ABI_VERSION);
    if (slot.hasSeq && h.seq <= slot.lastSeq)
        return reject(r, D3_ERR_PACKET, 8, "seq: stale, %llu <= last accepted %llu",
                      static_cast<unsigned long long>(h.seq), static_cast<unsigned long long>(slot.lastSeq));
    // The layer carriers and the slack floats are defined in 1.1; a 1.0 packet
    // must leave them exactly as 1.0 reserved them (spec 03 § Layer).
    const bool layersDefined = ((h.abiVersion >> 8) & 0xFFu) >= 1u;
    // Each term is below 2^32 × 48, so the 64-bit sum cannot overflow.
    const uint32_t counts[5] = {h.solidVerts, h.translucentVerts, h.translucentRanges, h.strokeSegs, h.dashStyles};
    at[0] = kHeader;
    for (int s = 0; s < 5; ++s) at[s + 1] = at[s] + ((uint64_t(counts[s]) * kRecord[s] + 15) & ~uint64_t{15});
    if (at[5] != bytes)
        return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, solidVerts), "length: %u bytes, counts give %llu",
                      bytes, static_cast<unsigned long long>(at[5]));
    if (h.solidVerts % 3)
        return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, solidVerts),
                      "solidVerts: %u is not a multiple of 3", h.solidVerts);
    if (h.translucentVerts % 3)
        return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, translucentVerts),
                      "translucentVerts: %u is not a multiple of 3", h.translucentVerts);
    if (h.cameraPad)
        return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, cameraPad), "cameraPad: reserved field nonzero");
    if (!layersDefined) {
        if (h.worldSlackM != 0.f)
            return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, worldSlackM),
                          "worldSlackM: reserved in a 1.0 packet");
        if (h.worldSlackPerM != 0.f)
            return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, worldSlackPerM),
                          "worldSlackPerM: reserved in a 1.0 packet");
    }
    for (int i = 0; i < 2; ++i)
        if (h.reserved[i])
            return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, reserved) + 4 * i,
                          "reserved[%d]: reserved field nonzero", i);
    // Floats 16..124 and the two slack floats: viewProj[16], cameraPos[3],
    // (cameraPad), viewport[4], nearZ, farZ, pxScale, worldSlackM, worldSlackPerM.
    const auto *base = reinterpret_cast<const unsigned char *>(&h);
    struct Group { uint32_t offset; int count; const char *name; };
    static const Group floats[] = {{16, 16, "viewProj"}, {80, 3, "cameraPos"}, {96, 4, "viewport"},
                                   {112, 1, "nearZ"}, {116, 1, "farZ"}, {120, 1, "pxScale"},
                                   {124, 1, "worldSlackM"}, {148, 1, "worldSlackPerM"}};
    for (const Group &g : floats) {
        const int k = nonfinite(base + g.offset, g.count);
        if (k < 0) continue;
        if (g.count == 1) return reject(r, D3_ERR_PACKET, g.offset, "%s: nonfinite float", g.name);
        return reject(r, D3_ERR_PACKET, g.offset + 4u * k, "%s[%d]: nonfinite float", g.name, k);
    }
    if (!(h.nearZ > 0.f))
        return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, nearZ), "nearZ: must be > 0, got %g", h.nearZ);
    if (!(h.farZ > h.nearZ))
        return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, farZ), "farZ: must be > nearZ %g, got %g",
                      h.nearZ, h.farZ);
    if (layersDefined) {
        if (!(h.worldSlackM >= 0.f))
            return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, worldSlackM), "worldSlackM: must be >= 0");
        if (!(h.worldSlackPerM >= 0.f && h.worldSlackPerM < 0.1f))
            return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, worldSlackPerM),
                          "worldSlackPerM: must be >= 0 and < 0.1");
    }
    return D3_OK;
}

// The bytes between the end of each section's records and the next 16-byte
// boundary are reserved and must be zero (spec 03 § Frame packet).
int32_t validate_padding(const unsigned char *base, const D3PacketHeader &h, const uint64_t (&at)[6], Report &r) {
    static const char *const names[5] = {"solidVerts", "translucentVerts", "translucentRanges", "strokeSegs",
                                         "dashStyles"};
    const uint32_t counts[5] = {h.solidVerts, h.translucentVerts, h.translucentRanges, h.strokeSegs, h.dashStyles};
    for (int s = 0; s < 5; ++s) {
        for (uint64_t o = at[s] + uint64_t(counts[s]) * kRecord[s]; o < at[s + 1]; ++o)
            if (base[o]) return reject(r, D3_ERR_PACKET, o, "%s: padding byte nonzero", names[s]);
    }
    return D3_OK;
}

int32_t validate_sections(const unsigned char *base, const D3PacketHeader &h, const uint64_t (&at)[6], Report &r) {
    const bool layersDefined = ((h.abiVersion >> 8) & 0xFFu) >= 1u;
    for (uint32_t i = 0; i < h.solidVerts; ++i) {
        const uint64_t o = at[0] + uint64_t(i) * sizeof(D3SolidVertex);
        const auto &v = *reinterpret_cast<const D3SolidVertex *>(base + o);
        const int k = nonfinite(base + o, 3);
        if (k >= 0) return reject(r, D3_ERR_PACKET, o + 4 * k, "solidVerts[%u].pos[%d]: nonfinite float", i, k);
        if (!layersDefined) {
            if (v.layer)
                return reject(r, D3_ERR_PACKET, o + 15, "solidVerts[%u].layer: reserved in a 1.0 packet", i);
        } else if (v.layer > 1) {
            return reject(r, D3_ERR_PACKET, o + 15, "solidVerts[%u].layer: must be 0 or 1, got %u", i,
                          unsigned{v.layer});
        } else {
            // The three vertices of one triangle must agree (spec 03 § Layer):
            // the offset names the vertex that differs, the message the triangle.
            const auto *first = reinterpret_cast<const D3SolidVertex *>(base + o - (i % 3) * sizeof(D3SolidVertex));
            if (v.layer != first->layer)
                return reject(r, D3_ERR_PACKET, o + 15, "solidVerts[%u].layer: triangle mixes layers", i / 3);
        }
    }
    for (uint32_t i = 0; i < h.translucentVerts; ++i) {
        const uint64_t o = at[1] + uint64_t(i) * sizeof(D3TranslucentVertex);
        const int k = nonfinite(base + o, 3);
        if (k >= 0) return reject(r, D3_ERR_PACKET, o + 4 * k, "translucentVerts[%u].pos[%d]: nonfinite float", i, k);
    }
    // Back-to-front ranges tile [0, translucentVerts) exactly once, in order.
    const uint32_t rangeKnown = D3_RANGE_SINGLE_COVERAGE | D3_RANGE_CULL_FRONT | (layersDefined ? D3_RANGE_WORLD : 0);
    uint64_t covered = 0;
    for (uint32_t i = 0; i < h.translucentRanges; ++i) {
        const uint64_t o = at[2] + uint64_t(i) * sizeof(D3TranslucentRange);
        const auto &g = *reinterpret_cast<const D3TranslucentRange *>(base + o);
        if (g.reserved)
            return reject(r, D3_ERR_PACKET, o + 12, "translucentRanges[%u].reserved: reserved field nonzero", i);
        const uint32_t unknown = g.flags & ~rangeKnown;
        if (unknown)
            return reject(r, D3_ERR_PACKET, o + 8, "translucentRanges[%u].flags: unknown bits 0x%x", i, unknown);
        if (g.vertexCount % 3)
            return reject(r, D3_ERR_PACKET, o + 4, "translucentRanges[%u].vertexCount: %u is not a multiple of 3", i,
                          g.vertexCount);
        if (g.firstVertex < covered)
            return reject(r, D3_ERR_PACKET, o, "translucentRanges[%u].firstVertex: ranges overlap at %u, expected %llu",
                          i, g.firstVertex, static_cast<unsigned long long>(covered));
        if (g.firstVertex > covered)
            return reject(r, D3_ERR_PACKET, o, "translucentRanges[%u].firstVertex: ranges leave a gap at %llu, next is %u",
                          i, static_cast<unsigned long long>(covered), g.firstVertex);
        covered += g.vertexCount;
        if (covered > h.translucentVerts)
            return reject(r, D3_ERR_PACKET, o + 4,
                          "translucentRanges[%u].vertexCount: range ends at %llu, past translucentVerts %u", i,
                          static_cast<unsigned long long>(covered), h.translucentVerts);
    }
    if (covered != h.translucentVerts)
        return reject(r, D3_ERR_PACKET, offsetof(D3PacketHeader, translucentRanges),
                      "translucentRanges: cover %llu of %u translucent vertices",
                      static_cast<unsigned long long>(covered), h.translucentVerts);
    static const char *const strokeFloats[9] = {"p0[0]", "p0[1]", "p0[2]", "s0", "p1[0]", "p1[1]", "p1[2]", "s1",
                                                "halfWidthPx"};
    for (uint32_t i = 0; i < h.strokeSegs; ++i) {
        const uint64_t o = at[3] + uint64_t(i) * sizeof(D3StrokeSeg);
        const auto &s = *reinterpret_cast<const D3StrokeSeg *>(base + o);
        const int k = nonfinite(base + o, 9);
        if (k >= 0) return reject(r, D3_ERR_PACKET, o + 4 * k, "strokeSegs[%u].%s: nonfinite float", i, strokeFloats[k]);
        if (s.dashIndex != D3_DASH_NONE && s.dashIndex >= h.dashStyles)
            return reject(r, D3_ERR_PACKET, o + 40, "strokeSegs[%u].dashIndex: %u >= dashStyles %u", i,
                          unsigned{s.dashIndex}, h.dashStyles);
        const uint8_t strokeKnown = 0x0Fu | (layersDefined ? D3_STROKE_WORLD : 0);
        if (s.flags & ~strokeKnown)
            return reject(r, D3_ERR_PACKET, o + 43, "strokeSegs[%u].flags: unknown bits 0x%x", i,
                          s.flags & ~strokeKnown);
        if (s.capFlags & ~0x0Fu)
            return reject(r, D3_ERR_PACKET, o + 44, "strokeSegs[%u].capFlags: unknown bits 0x%x", i,
                          s.capFlags & ~0x0Fu);
        if (s.reserved)
            return reject(r, D3_ERR_PACKET, o + 46, "strokeSegs[%u].reserved: reserved field nonzero", i);
    }
    static const char *const dashFloats[3] = {"onM", "offM", "phaseM"};
    for (uint32_t i = 0; i < h.dashStyles; ++i) {
        const uint64_t o = at[4] + uint64_t(i) * sizeof(D3DashStyle);
        const auto &d = *reinterpret_cast<const D3DashStyle *>(base + o);
        const int k = nonfinite(base + o, 3);
        if (k >= 0) return reject(r, D3_ERR_PACKET, o + 4 * k, "dashStyles[%u].%s: nonfinite float", i, dashFloats[k]);
        if (d.kind > D3_DASH_KIND_CHEVRON)
            return reject(r, D3_ERR_PACKET, o + 12, "dashStyles[%u].kind: unknown kind %u", i, unsigned{d.kind});
        for (uint32_t j = 0; j < 3; ++j)
            if (d.reserved[j])
                return reject(r, D3_ERR_PACKET, o + 13 + j, "dashStyles[%u].reserved: reserved field nonzero", i);
    }
    return D3_OK;
}

template <typename T> const T *section(const unsigned char *base, uint64_t offset, uint32_t count) {
    return count ? reinterpret_cast<const T *>(base + offset) : nullptr;
}
}  // namespace

int32_t packet_submit(const void *packet, uint32_t bytes, Readable readable, D3Stats &stats,
                      char *error, size_t errorCapacity) {
    Report r{error, errorCapacity, stats};
    // Nothing is read before both size checks.
    if (bytes > D3_PACKET_MAX_BYTES)
        return reject(r, D3_ERR_PACKET, kNoOffset, "size: %u bytes exceeds the 8 MiB limit of %u", bytes,
                      D3_PACKET_MAX_BYTES);
    if (bytes < kHeader)
        return reject(r, D3_ERR_PACKET, kNoOffset, "size: %u bytes is shorter than the %u-byte header", bytes, kHeader);
    if (!readable || !readable(packet, bytes))
        return reject(r, D3_ERR_ARGS, kNoOffset, "pointer: not readable for %u bytes", bytes);
    if (!reserve(slot.staging, bytes))
        return reject(r, D3_ERR_RESOURCE, kNoOffset, "copy: cannot allocate %u bytes", bytes);
    // Validate the image's own copy, so the bytes checked are the bytes drawn.
    unsigned char *base = slot.staging.data;
    std::memcpy(base, packet, bytes);
    const auto &h = *reinterpret_cast<const D3PacketHeader *>(base);
    uint64_t at[6];
    int32_t rc = validate_header(h, bytes, r, at);
    if (rc == D3_OK) rc = validate_sections(base, h, at, r);
    if (rc == D3_OK) rc = validate_padding(base, h, at, r);
    if (rc != D3_OK) return rc;

    const Buffer previous = slot.pending;
    slot.pending = slot.staging;
    slot.staging = previous;
    slot.frame = {&h,
                  section<D3SolidVertex>(base, at[0], h.solidVerts),
                  section<D3TranslucentVertex>(base, at[1], h.translucentVerts),
                  section<D3TranslucentRange>(base, at[2], h.translucentRanges),
                  section<D3StrokeSeg>(base, at[3], h.strokeSegs),
                  section<D3DashStyle>(base, at[4], h.dashStyles),
                  bytes};
    slot.hasPending = true;
    slot.hasSeq = true;
    slot.lastSeq = h.seq;
    ++stats.packetsAccepted;
    stats.lastPacketBytes = bytes;
    stats.solidVerts = h.solidVerts;
    stats.translucentVerts = h.translucentVerts;
    stats.strokeSegs = h.strokeSegs;
    return D3_OK;
}

bool packet_claim(const PendingFrame **out) {
    if (!out) return false;
    *out = nullptr;
    if (!slot.hasPending) return false;
    slot.hasPending = false;
    slot.claimed = slot.frame;
    *out = &slot.claimed;
    return true;
}

void packet_reset() {
    release(slot.pending);
    release(slot.staging);
    slot = {};
}
}  // namespace draw3d
