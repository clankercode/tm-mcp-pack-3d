#include "internal.h"

namespace draw3d {
// The caller owns the library handle and must release all compiler blobs before
// freeing it. Not needed by Task 10 binds; the pipeline builder will call this.
decltype(&D3DCompile) load_compiler(HMODULE &compiler) {
    if (compiler) return reinterpret_cast<decltype(&D3DCompile)>(GetProcAddress(compiler, "D3DCompile"));
    const wchar_t *const names[] = {L"d3dcompiler_47.dll", L"d3dcompiler_43.dll"};
    for (const auto *name : names) {
        HMODULE candidate = LoadLibraryW(name);
        if (!candidate) continue;
        auto compile = reinterpret_cast<decltype(&D3DCompile)>(GetProcAddress(candidate, "D3DCompile"));
        if (compile) {
            compiler = candidate;
            return compile;
        }
        FreeLibrary(candidate);
    }
    return nullptr;
}
}  // namespace draw3d
