#ifndef DRAW3D_H
#define DRAW3D_H

#include <stdint.h>

#define D3_ABI_VERSION 0x00010000u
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
enum D3Option { D3_MSAA = 1, D3_STATS_ENABLED = 2 };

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
} D3Stats;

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

#ifdef __cplusplus
}  // extern "C"
#include <stddef.h>
static_assert(sizeof(void *) == 8);
static_assert(sizeof(D3BindingInfo) == 40 && offsetof(D3BindingInfo, token) == 32);
static_assert(sizeof(D3Image) == 32 && offsetof(D3Image, releaseFn) == 24);
static_assert(sizeof(D3Stats) == 92 && offsetof(D3Stats, gpuMsLast) == 64 &&
              offsetof(D3Stats, pinned) == 88);
#endif
#endif
