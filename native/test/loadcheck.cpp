#include "harness.h"
#include <cstring>

int main(int argc, char **argv) {
    using namespace test;
    REQUIRE(argc == 3);
    for (int cycle = 1; cycle <= 2; ++cycle) {
        const HMODULE m = load(argv[1]);
        REQUIRE(m);
        // The DLL's file stamp carries the ABI major.minor (draw3d_0101_...), and
        // the image agrees with the header it was built from (T17: ABI 1.1).
        const char *slash = std::strrchr(argv[1], '\\');
        const char *slash2 = std::strrchr(argv[1], '/');
        if (!slash || (slash2 && slash2 > slash)) slash = slash2;
        const char *base = slash ? slash + 1 : argv[1];
        char stamp[16];
        std::snprintf(stamp, sizeof(stamp), "draw3d_%02x%02x_", (D3_ABI_VERSION >> 16) & 0xff,
                      (D3_ABI_VERSION >> 8) & 0xff);
        CHECK(std::strncmp(base, stamp, 12) == 0);
        auto *abi = reinterpret_cast<uint32_t (__cdecl *)(void)>(GetProcAddress(m, "D3_AbiVersion"));
        CHECK(abi && abi() == D3_ABI_VERSION);
        auto *oracle = std::fopen(argv[2], "r");
        REQUIRE(oracle);
        unsigned names = 0;
        bool oracleListsDebug = false;
        char name[128];
        while (std::fscanf(oracle, "%127s", name) == 1) {
            if (!std::strcmp(name, "D3_DebugTexture")) oracleListsDebug = true;
            if (!GetProcAddress(m, name)) std::fprintf(stderr, "Unresolved: %s\n", name);
            CHECK(GetProcAddress(m, name) != nullptr);
            ++names;
        }
        CHECK(!std::ferror(oracle));
        std::fclose(oracle);
        CHECK(names != 0);
        // T18 (spec 09 § Gating): D3_DebugTexture exists exactly when the oracle lists it — the release
        // oracle must not name it, the DEV oracle must, and the ABI stays 1.1 either way.
        CHECK((GetProcAddress(m, "D3_DebugTexture") != nullptr) == oracleListsDebug);
        CHECK(abi && abi() == 0x00010100u);
        CHECK(FreeLibrary(m));
        // FreeLibrary's success alone would also be true for a pinned image.
        CHECK(GetModuleHandleA("current.dll") == nullptr);
        std::printf("cycle %d: verified %u exports and unloaded\n", cycle, names);
    }
    return report();
}
