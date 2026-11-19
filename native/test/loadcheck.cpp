#include "harness.h"

int main(int argc, char **argv) {
    using namespace test;
    REQUIRE(argc == 3);
    for (int cycle = 1; cycle <= 2; ++cycle) {
        const HMODULE m = load(argv[1]);
        REQUIRE(m);
        auto *oracle = std::fopen(argv[2], "r");
        REQUIRE(oracle);
        unsigned names = 0;
        char name[128];
        while (std::fscanf(oracle, "%127s", name) == 1) {
            if (!GetProcAddress(m, name)) std::fprintf(stderr, "Unresolved: %s\n", name);
            CHECK(GetProcAddress(m, name) != nullptr);
            ++names;
        }
        CHECK(!std::ferror(oracle));
        std::fclose(oracle);
        CHECK(names != 0);
        CHECK(FreeLibrary(m));
        // FreeLibrary's success alone would also be true for a pinned image.
        CHECK(GetModuleHandleA("current.dll") == nullptr);
        std::printf("cycle %d: verified %u exports and unloaded\n", cycle, names);
    }
    return report();
}
