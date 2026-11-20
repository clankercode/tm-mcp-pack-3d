#pragma once

// Platform includes and the COM smart pointer, split out so that both
// internal.h and mesh_types.h can have it without one including the other.
//
// Com<T> lives in a NAMED namespace on purpose. In an anonymous namespace each
// translation unit would get its own Com<T>, therefore its own State, which is
// an ODR violation -- and `g` could not be shared across units at all.

#include <d3d11.h>

namespace draw3d {

template <typename T>
struct Com {
    T *p = nullptr;

    Com() = default;
    explicit Com(T *q) : p(q) {}
    ~Com() { reset(); }

    Com(const Com &) = delete;
    Com &operator=(const Com &) = delete;

    Com(Com &&o) noexcept : p(o.p) { o.p = nullptr; }
    Com &operator=(Com &&o) noexcept {
        if (this != &o) {
            reset();
            p = o.p;
            o.p = nullptr;
        }
        return *this;
    }

    void reset(T *q = nullptr) {
        if (p) {
            p->Release();
        }
        p = q;
    }

    T *take() { T *owned = p; p = nullptr; return owned; }
    T *get() const { return p; }
    T **put() {
        reset();
        return &p;
    }
    T *operator->() const { return p; }
    explicit operator bool() const { return p != nullptr; }
};

// A bounded owning array of COM references.
//
// Every D3D11 Get* output is an AddRef the caller owns, and the arrays --
// shader class instances and the eight render-target slots -- are where that
// gets missed: a partial failure path returns early and leaks N references
// instead of one. This owns the whole array, releases exactly once per non-null
// entry, and is move-only so an owning pointer cannot escape by copy.
//
// Duplicate pointers are fine and expected: D3D returns each slot with its own
// AddRef, so releasing each entry once is correct even when two entries name
// the same object.
template <typename T, unsigned N>
struct ComArray {
    T *items[N] = {};
    unsigned count = 0;

    ComArray() = default;
    ~ComArray() { reset(); }

    ComArray(const ComArray &) = delete;
    ComArray &operator=(const ComArray &) = delete;

    ComArray(ComArray &&o) noexcept : count(o.count) {
        for (unsigned i = 0; i < N; ++i) {
            items[i] = o.items[i];
            o.items[i] = nullptr;
        }
        o.count = 0;
    }
    ComArray &operator=(ComArray &&o) noexcept {
        if (this != &o) {
            reset();
            count = o.count;
            for (unsigned i = 0; i < N; ++i) {
                items[i] = o.items[i];
                o.items[i] = nullptr;
            }
            o.count = 0;
        }
        return *this;
    }

    void reset() {
        for (unsigned i = 0; i < N; ++i) {
            if (items[i]) {
                items[i]->Release();
                items[i] = nullptr;
            }
        }
        count = 0;
    }

    // Writable storage for a Get* call. Clears any previous contents first, and
    // pre-sets count to the full capacity, which is what the class-instance
    // APIs require on input.
    T **put() {
        reset();
        count = N;
        return items;
    }

    static constexpr unsigned capacity() { return N; }
    T *operator[](unsigned i) const { return i < N ? items[i] : nullptr; }
};

}  // namespace draw3d
