#pragma once
#include <windows.h>
#include <cstdio>
#include <cstring>
#include "draw3d.h"

namespace test {
inline int checks, failures;
inline const char *scenario = "setup";
inline void check(bool ok, const char *expr, int line) {
    ++checks;
    if (!ok) {
        ++failures;
        std::fprintf(stderr, "FAIL %s line %d: %s\n", scenario, line, expr);
    }
}
#define CHECK(expr) ::test::check(bool(expr), #expr, __LINE__)
#define REQUIRE(expr) do { if (!(expr)) { CHECK(false && (#expr)); return 1; } CHECK(true); } while (0)
inline void run(const char *name, void (*fn)()) {
    scenario = name;
    const int before = failures;
    fn();
    std::printf("%s %s\n", name, failures == before ? "PASS" : "FAIL");
}
inline int report() {
    std::printf("%s: %d checks, %d failed\n", failures ? "FAILED" : "PASSED", checks, failures);
    return failures ? 1 : 0;
}
inline HMODULE load(const char *path) {
    char absolute[MAX_PATH];
    const DWORD len = GetFullPathNameA(path, MAX_PATH, absolute, nullptr);
    const HMODULE mod = len && len < MAX_PATH ? LoadLibraryA(absolute) : nullptr;
    if (!mod) std::fprintf(stderr, "LoadLibrary(%s): %lu\n", path, GetLastError());
    return mod;
}
struct Api {
    HMODULE module{};
#define D3_API_FIELDS(X) X(AbiVersion) X(ReleaseAll) X(Bind) X(BindingInfo) X(Detach) \
    X(SubmitFrame) X(DrawNow) X(SetOptions) X(Stats) X(Images) X(LastError) X(CopyBytes) X(SetSceneDepth)
#define MEMBER(n) decltype(&D3_##n) n{};
    D3_API_FIELDS(MEMBER)
#undef MEMBER
    bool open(const char *path) {
        module = load(path);
        if (!module) return false;
#define RESOLVE(n) n = reinterpret_cast<decltype(n)>(GetProcAddress(module, "D3_" #n)); \
        if (!n) { std::fprintf(stderr, "Missing export D3_%s\n", #n); return false; }
        D3_API_FIELDS(RESOLVE)
#undef RESOLVE
        return true;
    }
    ~Api() { if (module) FreeLibrary(module); }
    Api() = default;
    Api(const Api &) = delete;
    Api &operator=(const Api &) = delete;
    D3BindingInfo binding() const {
        D3BindingInfo out{};
        CHECK(BindingInfo(&out, sizeof(out)) == sizeof(out));
        return out;
    }
    D3Stats stats() const {
        D3Stats out{};
        CHECK(Stats(&out, sizeof(out)) == sizeof(out));
        return out;
    }
};
#undef D3_API_FIELDS
}  // namespace test
