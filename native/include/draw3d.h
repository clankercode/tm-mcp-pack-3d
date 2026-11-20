#ifndef DRAW3D_H
#define DRAW3D_H

#include <stdint.h>

#define D3_ABI_VERSION 0x00010100u
#define D3_REGISTRY_VERSION 1u

#ifdef DRAW3D_EXPORTS
#  define D3_API __declspec(dllexport)
#else
#  define D3_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

enum D3Result {
    D3_OK = 0,
    D3_ERR_ARGS = 1,
    D3_ERR_BIND = 2,
    D3_ERR_STATE = 3,
    D3_ERR_DEVICE_LOST = 4,
    D3_ERR_PACKET = 5,
    D3_ERR_RESOURCE = 6,
    D3_ERR_REGISTRY = 7
};

enum D3State { D3_FRESH = 0, D3_BOUND = 1, D3_IDLE = 2 };
enum D3Option { D3_MSAA = 1, D3_STATS_ENABLED = 2, D3_DIAG_PRESENT = 3 };
/* D3Stats.presentNested (Gate G0 diagnostic, D3_DIAG_PRESENT): */
enum D3PresentNested { D3_NESTED_UNKNOWN = 0, D3_NESTED_YES = 1, D3_NESTED_NO = 2 };
/* D3Stats.sceneDepthState (1.1, the world layer): */
enum D3SceneDepthState { D3_SCENE_DEPTH_NONE = 0, D3_SCENE_DEPTH_VALID = 1, D3_SCENE_DEPTH_REJECTED = 2,
                         D3_SCENE_DEPTH_OUT_OF_BAND = 3 };

typedef struct D3BindingInfo {
    uint64_t state, device, ctx, swapchain, token;
} D3BindingInfo;

typedef int32_t (__cdecl *D3ReleaseFn)(uint32_t registryVersion);
typedef struct D3Image {
    uint64_t moduleBase;
    uint32_t abiVersion, state, bindCount;
    uint32_t reserved;  /* zero; aligns releaseFn at byte 24 */
    D3ReleaseFn releaseFn;
} D3Image;

typedef struct D3Stats {
    uint32_t size, abiVersion, state;
    uint32_t msaa, overlayW, overlayH, backbufferFormat;
    uint32_t drawOpportunities, framesDrawn, missedOpportunities, packetsAccepted, packetsRejected;
    uint32_t lastPacketBytes, solidVerts, translucentVerts, strokeSegs;
    float gpuMsLast, cpuUsLast;
    uint32_t resizes, deviceLost, binds, wrongThreadCalls, pinned;
    /* Trailing, size-prefixed (Gate G0 diagnostic): a reader passing 92 bytes gets the original fields and size 92. */
    uint32_t presentNested, drawThreadId;
    /* Trailing, size-prefixed (1.1, the world layer): a reader passing 100 bytes gets size 100; 132 or more
     * gets these too. sceneDepthState is a D3SceneDepthState; worldSkipped counts frames whose packet had
     * world records but no valid, in-band scene-depth view; sceneDepthChanges counts pointer changes. */
    uint32_t sceneDepthState, sceneDepthW, sceneDepthH, sceneDepthFormat, sceneDepthSamples;
    uint32_t worldRecordsDrawn, worldSkipped, sceneDepthChanges;
} D3Stats;
#define D3_STATS_SIZE_V1_0 92u
#define D3_STATS_SIZE_G0 100u
#define D3_STATS_SIZE_V1_1 132u

/* Frame packet (spec 03 § Frame packet): little-endian; after the header, each
 * section starts at the next 16-byte boundary, in the order of the counts. */
#define D3_PACKET_MAGIC 0x4B503344u /* 'D3PK' */
#define D3_PACKET_MAX_BYTES 8388608u
#define D3_DASH_NONE 0xFFFFu

enum D3RangeFlags { D3_RANGE_SINGLE_COVERAGE = 1, D3_RANGE_CULL_FRONT = 2, D3_RANGE_WORLD = 4 };
enum D3StrokeFlags { D3_STROKE_OPAQUE = 1, D3_STROKE_NEW_LAYER = 2, D3_STROKE_JOIN_AT_START = 4,
                     D3_STROKE_OVERLAY = 8, D3_STROKE_WORLD = 16 };
/* capFlags: start cap in bits 0-1, end cap in bits 2-3. */
enum D3Cap { D3_CAP_NONE = 0, D3_CAP_ROUND = 1, D3_CAP_ARROW = 2, D3_CAP_DOT = 3 };
enum D3DashKind { D3_DASH_KIND_DASH = 0, D3_DASH_KIND_CHEVRON = 1 };

typedef struct D3PacketHeader {
    uint32_t magic, abiVersion;
    uint64_t seq;
    float viewProj[16];
    float cameraPos[3];
    uint32_t cameraPad;   /* zero */
    float viewport[4];    /* x, y, w, h in backbuffer pixels */
    float nearZ, farZ, pxScale;
    float worldSlackM;    /* >= 0; world-layer depth slack in metres (1.0: reserved 0) */
    uint32_t solidVerts, translucentVerts, translucentRanges, strokeSegs, dashStyles;
    float worldSlackPerM; /* >= 0, < 0.1; slack per metre of view depth (1.0: reserved 0) */
    uint32_t reserved[2]; /* zero */
} D3PacketHeader;
typedef struct D3SolidVertex {
    float pos[3];
    int8_t normal[3];     /* snorm8; all zero marks an unlit vertex */
    uint8_t layer;        /* 0 overlay, 1 world (1.0: reserved 0) */
    uint8_t rgba[4];      /* linear, a = 255 */
} D3SolidVertex;
typedef struct D3TranslucentVertex { float pos[3]; uint8_t rgba[4]; } D3TranslucentVertex;
typedef struct D3TranslucentRange { uint32_t firstVertex, vertexCount, flags, reserved; } D3TranslucentRange;
typedef struct D3StrokeSeg {
    float p0[3], s0, p1[3], s1, halfWidthPx;
    uint8_t rgba[4];
    uint16_t dashIndex;  /* D3_DASH_NONE or < dashStyles */
    uint8_t stencilLayer, flags;
    uint16_t capFlags, reserved;
} D3StrokeSeg;
typedef struct D3DashStyle { float onM, offM, phaseM; uint8_t kind, reserved[3]; } D3DashStyle;

/* The ABI is Windows x64. Outputs use byte capacities; Images copies whole
 * entries up to capacity. While unbound, token 0 or the latest issued token detaches as a no-op.
 * On the wrong thread numeric exports return D3_ERR_STATE, and LastError
 * returns null (its signature cannot return an integer error code). */
D3_API uint32_t __cdecl D3_AbiVersion(void);
D3_API int32_t __cdecl D3_ReleaseAll(void);
D3_API int32_t __cdecl D3_Bind(void *device, void *ctx, void *swapchain, uint32_t flags, void *outToken);
D3_API int32_t __cdecl D3_BindingInfo(void *out, uint32_t capacity);
D3_API int32_t __cdecl D3_Detach(uint64_t token);
D3_API int32_t __cdecl D3_SubmitFrame(const void *packet, uint32_t bytes, uint64_t token);
D3_API int32_t __cdecl D3_DrawNow(uint64_t token);
D3_API int32_t __cdecl D3_SetOptions(uint32_t key, float value);
D3_API int32_t __cdecl D3_Stats(void *out, uint32_t capacity);
D3_API int32_t __cdecl D3_Images(void *out, uint32_t capacity);
D3_API const char *__cdecl D3_LastError(void);
/* 1.1 (R77/R78): hand the game's scene-depth ID3D11Texture2D to the world layer, or 0 to clear the view.
 * Only when bound, with the current token, on the owner thread, immediately before D3_DrawNow. */
D3_API int32_t __cdecl D3_SetSceneDepth(void *texture, uint64_t token);
/* Additive in 1.0 (T14b, R76): copy `bytes` from src to dst after checking both ranges (src readable, dst
 * writable); the producer moves cached packet bytes into its packet block with one call. */
D3_API int32_t __cdecl D3_CopyBytes(void *dst, const void *src, uint32_t bytes);

#ifdef __cplusplus
}  // extern "C"
#include <stddef.h>
static_assert(sizeof(void *) == 8);
static_assert(sizeof(D3BindingInfo) == 40 && offsetof(D3BindingInfo, token) == 32);
static_assert(sizeof(D3Image) == 32 && offsetof(D3Image, releaseFn) == 24);
static_assert(sizeof(D3Stats) == 132 && offsetof(D3Stats, gpuMsLast) == 64 &&
              offsetof(D3Stats, pinned) == 88 && offsetof(D3Stats, presentNested) == 92 &&
              offsetof(D3Stats, drawThreadId) == 96 && offsetof(D3Stats, sceneDepthState) == 100 &&
              offsetof(D3Stats, sceneDepthSamples) == 116 && offsetof(D3Stats, worldRecordsDrawn) == 120 &&
              offsetof(D3Stats, worldSkipped) == 124 && offsetof(D3Stats, sceneDepthChanges) == 128);
static_assert(sizeof(D3PacketHeader) == 160 && offsetof(D3PacketHeader, seq) == 8 &&
              offsetof(D3PacketHeader, viewProj) == 16 && offsetof(D3PacketHeader, cameraPos) == 80 &&
              offsetof(D3PacketHeader, viewport) == 96 && offsetof(D3PacketHeader, nearZ) == 112 &&
              offsetof(D3PacketHeader, worldSlackM) == 124 && offsetof(D3PacketHeader, solidVerts) == 128 &&
              offsetof(D3PacketHeader, dashStyles) == 144 && offsetof(D3PacketHeader, worldSlackPerM) == 148 &&
              offsetof(D3PacketHeader, reserved) == 152);
static_assert(sizeof(D3SolidVertex) == 20 && sizeof(D3TranslucentVertex) == 16 &&
              sizeof(D3TranslucentRange) == 16 && sizeof(D3StrokeSeg) == 48 && sizeof(D3DashStyle) == 16);
static_assert(offsetof(D3SolidVertex, normal) == 12 && offsetof(D3SolidVertex, layer) == 15 &&
              offsetof(D3SolidVertex, rgba) == 16);
static_assert(offsetof(D3StrokeSeg, halfWidthPx) == 32 && offsetof(D3StrokeSeg, dashIndex) == 40 &&
              offsetof(D3StrokeSeg, stencilLayer) == 42 && offsetof(D3StrokeSeg, capFlags) == 44 &&
              offsetof(D3DashStyle, kind) == 12);
#endif
#endif
