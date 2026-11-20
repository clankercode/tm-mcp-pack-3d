#include <cstdint>
#include <cstring>
extern "C" __declspec(dllexport) int32_t copyin(const char *src, uint64_t dst, uint32_t n) {
    if (!src || !dst) return -1;
    std::memcpy(reinterpret_cast<void *>(dst), src, n);
    return 0;
}
// Returns the byte sum so we can check NULs survived.
extern "C" __declspec(dllexport) uint32_t sum(const char *src, uint32_t n) {
    uint32_t s = 0; for (uint32_t i = 0; i < n; i++) s += (unsigned char)src[i]; return s;
}
extern "C" __declspec(dllexport) uint64_t addr(const char *src) { return reinterpret_cast<uint64_t>(src); }
