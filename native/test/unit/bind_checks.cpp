#include "fake_fixture.h"

using namespace test;
namespace {
Api api;
const Fixture *fixture;

void reject(Fake &f, void *dev, void *ctx, void *sc, const char *detail) {
    uint64_t token = 0;
    CHECK(api.Bind(dev, ctx, sc, 0, &token) == D3_ERR_BIND);
    CHECK(std::strstr(api.LastError(), detail) != nullptr);
    CHECK(f.calls == 0);
    CHECK(f.balanced());
    CHECK(api.binding().state == D3_FRESH);
}
void noncommitted() {
    auto f = fixture->make();
    void *p = VirtualAlloc(nullptr, 4096, MEM_RESERVE, PAGE_NOACCESS);
    CHECK(p);
    if (p) {
        reject(f, p, &f.ctx.iface, &f.swap.iface, "device pointer");
        VirtualFree(p, 0, MEM_RELEASE);
    }
}
void anonymous_vtable() {
    auto f = fixture->make();
    void *page = VirtualAlloc(nullptr, 4096, MEM_COMMIT | MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    CHECK(page);
    if (page) {
        void *slots[] = {page, page, page};
        void *object = slots;
        reject(f, &object, &f.ctx.iface, &f.swap.iface, "device vtable");
        VirtualFree(page, 0, MEM_RELEASE);
    }
}
void different_modules() {
    auto f = fixture->make();
    auto *original = f.ctx.iface.lpVtbl;
    f.ctx.iface.lpVtbl = static_cast<ID3D11DeviceContextVtbl *>(fixture->dxgiTable(2));
    reject(f, &f.device.iface, &f.ctx.iface, &f.swap.iface, "device/context runtime mismatch");
    f.ctx.iface.lpVtbl = original;
}
void nonexecutable_entry() {
    auto f = fixture->make();
    void *slots[] = {&f, &f, &f};
    void *object = slots;
    reject(f, &f.device.iface, &f.ctx.iface, &object, "swapchain vtable");
}
void split_vtable() {
    auto f = fixture->make();
    SYSTEM_INFO sys{};
    GetSystemInfo(&sys);
    auto *p = static_cast<unsigned char *>(VirtualAlloc(nullptr, sys.dwPageSize * 2,
        MEM_RESERVE, PAGE_NOACCESS));
    CHECK(p && VirtualAlloc(p, sys.dwPageSize, MEM_COMMIT, PAGE_READWRITE));
    if (!p) return;
    auto *object = p + sys.dwPageSize - sizeof(void *);
    std::memcpy(object, &f.device.iface, sizeof(void *));
    // Point the object at a vtable that straddles a reserved page.
    void *vtable = object;
    reject(f, &vtable, &f.ctx.iface, &f.swap.iface, "device vtable");
    VirtualFree(p, 0, MEM_RELEASE);
}
}  // namespace
int main(int argc, char **argv) {
    REQUIRE(argc == 4);
    REQUIRE(api.open(argv[1]));
    const Fixture runtimes(argv[2], argv[3]);
    fixture = &runtimes;
    run("noncommitted_pointer", noncommitted);
    run("anonymous_vtable_entry", anonymous_vtable);
    run("different_runtime_modules", different_modules);
    run("nonexecutable_vtable_entry", nonexecutable_entry);
    run("vtable_crosses_uncommitted_page", split_vtable);
    return report();
}
