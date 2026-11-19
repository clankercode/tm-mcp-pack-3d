#include "internal.h"
#include <cstdio>
#include <cstring>

namespace draw3d {
namespace {
constexpr unsigned imageCapacity = 64;
Registry *view;
HANDLE mapping;
bool initializeMapping;

LONG read_interlocked(volatile LONG *word) { return InterlockedCompareExchange(word, 0, 0); }

// The lock protects table copies and registration; never hold it across COM
// or a release callback. Even a stalled owner cannot stall a caller forever.
class TableLock {
    volatile LONG &word_;
    bool held_ = false;
public:
    explicit TableLock(volatile LONG &word) : word_(word) {
        const ULONGLONG start = GetTickCount64();
        do {
            if (InterlockedCompareExchange(&word_, 1, 0) == 0) {
                held_ = true;
                return;
            }
            for (unsigned i = 0; i < 64 && read_interlocked(&word_); ++i) YieldProcessor();
            SwitchToThread();
        } while (GetTickCount64() - start < 250);
    }
    ~TableLock() { if (held_) InterlockedExchange(&word_, 0); }
    explicit operator bool() const { return held_; }
    TableLock(const TableLock &) = delete;
    TableLock &operator=(const TableLock &) = delete;
};

int32_t lock_timeout() { return fail(D3_ERR_REGISTRY, "image registry lock timed out"); }

// The state word is published atomically even while another image owns the
// table lock. Keep atomic access to that word when taking a snapshot.
D3Image snapshot_entry(const D3Image &entry) {
    return {entry.moduleBase, entry.abiVersion, __atomic_load_n(&entry.state, __ATOMIC_ACQUIRE),
            entry.bindCount, entry.reserved, entry.releaseFn};
}

HMODULE retain_release_module(const D3Image &entry) {
    if (!entry.releaseFn || !entry.moduleBase) return nullptr;
    const auto address = reinterpret_cast<LPCWSTR>(entry.releaseFn);
    const auto expected = reinterpret_cast<HMODULE>(entry.moduleBase);
    constexpr DWORD fromAddress = GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS;
    HMODULE module = nullptr;
    if (!GetModuleHandleExW(fromAddress | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT, address, &module) ||
        module != expected) return nullptr;
    // Recheck under a loader reference; the first lookup alone does not keep
    // a stale, unpinned module alive between validation and the call.
    if (!GetModuleHandleExW(fromAddress, address, &module)) return nullptr;
    MEMORY_BASIC_INFORMATION page{};
    if (module == expected && VirtualQuery(address, &page, sizeof(page)) &&
        page.State == MEM_COMMIT && page.Type == MEM_IMAGE && page.AllocationBase == module &&
        !(page.Protect & PAGE_GUARD)) {
        switch (page.Protect & 0xff) {
        case PAGE_EXECUTE: case PAGE_EXECUTE_READ:
        case PAGE_EXECUTE_READWRITE: case PAGE_EXECUTE_WRITECOPY:
            return module;
        }
    }
    FreeLibrary(module);
    return nullptr;
}

void mapping_name(wchar_t (&name)[64]) {
    constexpr wchar_t prefix[] = L"Local\\Draw3D-Images-";
    std::memcpy(name, prefix, sizeof(prefix));
    DWORD pid = GetCurrentProcessId();
    wchar_t reversed[10];
    unsigned count = 0, index = (sizeof(prefix) / sizeof(*prefix)) - 1;
    do {
        reversed[count++] = static_cast<wchar_t>(L'0' + pid % 10);
    } while (pid /= 10);
    while (count) name[index++] = reversed[--count];
    name[index] = 0;
}
bool pin_self(HMODULE &pin) {
    return pin || GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                                    reinterpret_cast<LPCWSTR>(&pin_self), &pin);
}
}  // namespace

// Fixed version-1 mapping layout; entries are packed at the front and never
// removed, even after detach. An idle entry belongs to a pinned image.
struct Registry {
    volatile LONG version;
    volatile LONG lock;
    volatile LONG operation;
    uint32_t count;
    uint64_t lastToken;
    D3Image entries[imageCapacity];
};
static_assert(offsetof(Registry, entries) == 24);

Registry *registry_open() {
    if (!view) {
        if (!mapping) {
            wchar_t name[64];
            mapping_name(name);
            // Intentionally keep the handle open until process exit, even
            // when this image never binds and unloads.
            mapping = CreateFileMappingW(INVALID_HANDLE_VALUE, nullptr, PAGE_READWRITE,
                                         0, sizeof(Registry), name);
            if (!mapping) return nullptr;
            initializeMapping = GetLastError() != ERROR_ALREADY_EXISTS;
        }
        view = static_cast<Registry *>(MapViewOfFile(mapping, FILE_MAP_WRITE, 0, 0, sizeof(Registry)));
        if (!view) return nullptr;
        // Pagefile mappings are initially zero. Publish version last; zero
        // means a creator hasn't published yet, not a compatible header.
        if (initializeMapping) InterlockedExchange(&view->version, D3_REGISTRY_VERSION);
    }
    LONG version = read_interlocked(&view->version);
    for (unsigned i = 0; !version && i < 64; ++i) {
        SwitchToThread();
        version = read_interlocked(&view->version);
    }
    return version == D3_REGISTRY_VERSION ? view : nullptr;
}

void registry_unmap() {
    if (view) UnmapViewOfFile(view);
}

RegistryOperation::RegistryOperation(Registry *registry) : registry_(registry) {
    if (registry_ && InterlockedCompareExchange(&registry_->operation, 1, 0)) registry_ = nullptr;
}
RegistryOperation::~RegistryOperation() {
    if (registry_) InterlockedExchange(&registry_->operation, 0);
}

int32_t registry_release_all(Registry &registry) {
    D3Image snapshot[imageCapacity];
    uint32_t count;
    {
        TableLock lock(registry.lock);
        if (!lock) return lock_timeout();
        count = registry.count;
        if (count > imageCapacity) return fail(D3_ERR_REGISTRY, "invalid image count");
        for (uint32_t i = 0; i < count; ++i) snapshot[i] = snapshot_entry(registry.entries[i]);
    }
    unsigned skipped = 0, refused = 0;
    for (uint32_t i = 0; i < count; ++i) {
        const HMODULE module = retain_release_module(snapshot[i]);
        if (!module) { ++skipped; continue; }
        if (snapshot[i].releaseFn(D3_REGISTRY_VERSION) != D3_OK) ++refused;
        FreeLibrary(module);
    }
    if (!skipped && !refused) return D3_OK;
    char detail[96];
    std::snprintf(detail, sizeof(detail), "registered image release: skipped %u, refused %u", skipped, refused);
    return fail(D3_ERR_REGISTRY, detail);
}

int32_t registry_images(Registry &registry, void *out, uint32_t capacity) {
    D3Image snapshot[imageCapacity];
    uint32_t count = capacity / sizeof(D3Image);
    {
        TableLock lock(registry.lock);
        if (!lock) return lock_timeout();
        if (registry.count > imageCapacity) return fail(D3_ERR_REGISTRY, "invalid image count");
        if (count > registry.count) count = registry.count;
        for (uint32_t i = 0; i < count; ++i) snapshot[i] = snapshot_entry(registry.entries[i]);
    }
    const uint32_t bytes = count * sizeof(D3Image);
    if (!bytes) return 0;
    if (!writable(out, bytes)) return fail(D3_ERR_ARGS, "image output is not writable");
    std::memcpy(out, snapshot, bytes);
    return bytes;
}

int32_t registry_register_bound(Registry &registry, HMODULE &pin, D3Image *&entry,
                                D3ReleaseFn releaseFn, uint64_t &token) {
    // Acquire the table before pinning; a timeout must leave a fresh image
    // unloadable. Nothing can fail between a successful pin and publication.
    TableLock lock(registry.lock);
    if (!lock) return lock_timeout();
    if (registry.count > imageCapacity || (!entry && registry.count == imageCapacity))
        return fail(D3_ERR_REGISTRY, "image registry full");
    if (registry.lastToken == UINT64_MAX) return fail(D3_ERR_REGISTRY, "bind tokens exhausted");
    if (!pin_self(pin))
        return fail(D3_ERR_RESOURCE, "could not pin Draw3D image");
    if (!entry) {
        entry = &registry.entries[registry.count++];
        *entry = {reinterpret_cast<uint64_t>(pin), D3_ABI_VERSION, D3_IDLE, 0, 0, releaseFn};
    }
    token = ++registry.lastToken;
    ++entry->bindCount;
    __atomic_store_n(&entry->state, D3_BOUND, __ATOMIC_RELEASE);
    return D3_OK;
}

void registry_mark_idle(D3Image *entry) {
    // An entry is never moved or reused. Publish the state independently of
    // the table lock so COM teardown is safe even with a wedged registry.
    if (entry) __atomic_store_n(&entry->state, D3_IDLE, __ATOMIC_RELEASE);
}
}  // namespace draw3d
