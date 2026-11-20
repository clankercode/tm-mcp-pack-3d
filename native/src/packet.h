#pragma once
#include <stddef.h>
#include <stdint.h>
#include "draw3d.h"

// Frame packet validation and the single pending slot (spec 03 § Frame packet,
// spec 02 § Frame freshness). Depends on nothing else in the image, so the
// packet test host links it directly to observe the one-shot claim.
namespace draw3d {
// A validated packet in image-owned memory. Section pointers are null when
// their count is zero; the counts are the header's.
struct PendingFrame {
    const D3PacketHeader *header;
    const D3SolidVertex *solid;
    const D3TranslucentVertex *translucent;
    const D3TranslucentRange *ranges;
    const D3StrokeSeg *strokes;
    const D3DashStyle *dashes;
    uint32_t bytes;
};
using Readable = bool (*)(const void *ptr, size_t bytes);
// Validates the caller's bytes and copies them into the pending slot,
// replacing any unclaimed packet; the caller's pointer is never kept. A
// rejection returns D3_ERR_PACKET (D3_ERR_ARGS for unreadable memory,
// D3_ERR_RESOURCE when the copy cannot be allocated), writes
// "packet: <field>: <rule> (offset N)" to `error`, counts packetsRejected and
// leaves the slot and the sequence state unchanged. Acceptance updates
// packetsAccepted, lastPacketBytes and the geometry counts in `stats`.
int32_t packet_submit(const void *packet, uint32_t bytes, Readable readable, D3Stats &stats,
                      char *error, size_t errorCapacity);
// One-shot: moves the newest pending packet out of the slot. Returns false and
// null when nothing is pending. The frame stays valid until the next
// packet_submit or packet_reset.
bool packet_claim(const PendingFrame **out);
// Clears the slot, forgets the last accepted seq and frees the copy buffers.
void packet_reset();
#ifdef DRAW3D_PACKET_SEAMS
// Test host only (the packet test links its own copy of packet.cpp); the DLL
// is built without it.
struct PacketSeams {
    bool failGrowth;  // growing a copy buffer fails, as if VirtualAlloc had
};
extern PacketSeams packet_seams;
#endif
}  // namespace draw3d
