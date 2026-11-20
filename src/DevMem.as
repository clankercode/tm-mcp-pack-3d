namespace Draw3D {
    // Every Dev::Allocate / Dev::Free of this plugin goes through g_devMem. Never allocate from an export path:
    // Dev::Allocate records the block on the EXECUTING plugin's list, which inside an export is the caller.
    //
    // Openplanet's Dev::Free (Openplanet.dll 1.29.14, RemoveAllocation at RVA 0x16db70) finds the pointer in the
    // executing plugin's allocation list, shifts the later entries down one slot, and only then deletes the
    // tracker at the found slot, which by then holds the NEXT allocation's tracker. Freeing anything but the
    // newest live allocation therefore VirtualFrees a different, still-live block and leaves a dangling tracker
    // in the list (crashes #1-#4: the grow pair, then Sphere_TranslucentBakesLighting's two probes). Freeing
    // the newest entry skips the shift and is correct.
    //
    // So a real Dev::Free here always targets the newest live block: Free() of an older block only marks it, and
    // marked blocks are released top-down once everything newer is gone. Dev::Allocate returns 0 on failure
    // (VirtualAlloc NULL, logged as "Unable to allocate memory with size"); 0 is never recorded.
    interface DevMemBackend {
        uint64 Allocate(uint size);
        void Free(uint64 ptr);
    }

    class LiveDevMem : DevMemBackend {
        uint64 Allocate(uint size) { return Dev::Allocate(size); }
        void Free(uint64 ptr) { Dev::Free(ptr); }
    }

    class DevMem {
        DevMemBackend@ backend;
        array<uint64> live;  // allocation order, oldest first; mirrors the tail of Openplanet's list for us
        array<bool> dead;    // Free() was called; released when it reaches the top

        DevMem() { @backend = LiveDevMem(); }
        DevMem(DevMemBackend@ b) { @backend = b; }

        // 0 on failure; never a sentinel other than 0.
        uint64 Allocate(uint size) {
            if (size == 0) return 0;
            uint64 p = backend.Allocate(size);
            if (p == 0) return 0;
            live.InsertLast(p);
            dead.InsertLast(false);
            return p;
        }

        // Frees only pointers this allocator handed out and has not released; anything else is ignored (logged).
        void Free(uint64 ptr) {
            if (ptr == 0) return;
            int i = live.Find(ptr);
            if (i < 0 || dead[i]) {
                warn("Draw3D: ignored free of " + Text::FormatPointer(ptr) + " (not a live Draw3D allocation)");
                return;
            }
            dead[i] = true;
            while (live.Length > 0 && dead[live.Length - 1]) {
                backend.Free(live[live.Length - 1]); // always the newest live entry
                live.RemoveLast();
                dead.RemoveLast();
            }
        }

        // Blocks Free()d but held back by a newer live block.
        uint Deferred() {
            uint n = 0;
            for (uint i = 0; i < dead.Length; i++) if (dead[i]) n++;
            return n;
        }
    }

    DevMem g_devMem;
}
