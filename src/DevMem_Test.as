#if DEV
namespace Tests {
    // Models Openplanet's per-plugin allocation list including its Dev::Free defect: the found slot is shifted
    // over before its tracker is deleted, so a non-newest free releases the NEXT block (DevMem.as).
    class BuggyOpenplanetList : Draw3D::DevMemBackend {
        array<uint64> list;
        array<uint64> released; // what VirtualFree actually got
        uint64 next = 0x10000;
        bool fail = false;
        uint misfreed = 0;      // a free that released a different block than asked

        uint64 Allocate(uint size) {
            if (fail) return 0; // VirtualAlloc NULL: Dev::Allocate returns 0
            uint64 p = next;
            next += 0x10000;
            list.InsertLast(p);
            return p;
        }
        void Free(uint64 ptr) {
            int i = list.Find(ptr);
            if (i < 0) return; // "Unable to free memory at ... not allocated by this plugin"
            uint n = list.Length;
            for (uint j = uint(i); j + 1 < n; j++) list[j] = list[j + 1]; // the shift
            uint64 victim = list[i];  // reads the slot AFTER the shift
            if (uint(i) == n - 1) victim = ptr; // last entry: no shift, correct
            list.RemoveLast();
            released.InsertLast(victim);
            if (victim != ptr) misfreed++;
        }
    }

    [Test]
    void DevMem_FreesOnlyNewestLive(Tests::Context@ ctx) {
        // The model reproduces the defect when used directly (the crash #4 pattern: two probes, oldest first).
        auto raw = BuggyOpenplanetList();
        uint64 a = raw.Allocate(16), b = raw.Allocate(16);
        raw.Free(a);
        if (raw.misfreed != 1 || raw.released[0] != b) throw("model: freeing the older block must release the newer one");

        // Through DevMem every real free is the newest live block, in any Free() order.
        auto fake = BuggyOpenplanetList();
        Draw3D::DevMem mem(fake);
        uint64 s = mem.Allocate(16), t = mem.Allocate(16), u = mem.Allocate(16);
        mem.Free(s); // oldest: deferred, nothing released
        if (fake.released.Length != 0 || mem.Deferred() != 1) throw("Older block must be deferred");
        mem.Free(u); // newest: released at once
        if (fake.released.Length != 1 || fake.released[0] != u) throw("Newest block must be released immediately");
        mem.Free(t); // now t, then the deferred s, both from the top
        if (fake.released.Length != 3 || fake.released[1] != t || fake.released[2] != s) throw("Expected top-down t then s");
        if (fake.misfreed != 0 || fake.list.Length != 0 || mem.live.Length != 0) throw("DevMem freed a block it did not ask for");

        // The grow pair (crashes #1-#3): allocate the new block, free the old one, keep writing the new one.
        uint64 oldBlock = mem.Allocate(16), newBlock = mem.Allocate(32);
        mem.Free(oldBlock);
        if (fake.released.Find(newBlock) >= 0 || fake.misfreed != 0) throw("The grow pair must keep the new block mapped");
        mem.Free(newBlock);
        if (fake.list.Length != 0 || mem.live.Length != 0) throw("Everything released at the end");
    }

    [Test]
    void DevMem_FailureAndForeignPointers(Tests::Context@ ctx) {
        auto fake = BuggyOpenplanetList();
        Draw3D::DevMem mem(fake);
        fake.fail = true;
        if (mem.Allocate(64) != 0 || mem.live.Length != 0) throw("A failed allocation returns 0 and records nothing");
        if (mem.Allocate(0) != 0) throw("A zero-size request is a failure, not a block");
        mem.Free(0);
        mem.Free(0x2EE320000);       // crash #4's address: not ours
        mem.Free(0xFFFFFFFFFFFFFFFF); // the -1 read: not ours
        if (fake.released.Length != 0) throw("Frees of 0 or foreign pointers must not reach Dev::Free");
        fake.fail = false;
        uint64 p = mem.Allocate(64);
        if (p == 0 || mem.live.Length != 1) throw("Allocation must recover after a failure");
        mem.Free(p);
        mem.Free(p); // double free: ignored
        if (fake.released.Length != 1 || fake.misfreed != 0) throw("A double free must not reach Dev::Free");
    }

    // Crash #4 seam end to end: two writers alive at once, released oldest first, as Sphere_TranslucentBakesLighting
    // does; then a writer whose allocation fails writes nothing, frees nothing, and recovers.
    [Test]
    void DevMem_TwoWritersReleasedOldestFirst(Tests::Context@ ctx) {
        auto fake = BuggyOpenplanetList();
        Draw3D::DevMem mem(fake);
        uint64 solid = mem.Allocate(Draw3D::kPacketMaxBytes), trans = mem.Allocate(Draw3D::kPacketMaxBytes);
        mem.Free(solid);
        mem.Free(trans);
        if (fake.misfreed != 0 || fake.released.Length != 2 || fake.released[0] != trans || fake.released[1] != solid)
            throw("Two writers released oldest first must free newest first: " + fake.released.Length);
        fake.fail = true;
        if (mem.Allocate(Draw3D::kPacketMaxBytes) != 0) throw("Failure sentinel is 0");
        if (fake.released.Length != 2) throw("A failed allocation frees nothing");
        fake.fail = false;
        uint64 again = mem.Allocate(Draw3D::kPacketMaxBytes);
        if (again == 0) throw("Recovers after the failure");
        mem.Free(again);
        if (fake.list.Length != 0 || fake.misfreed != 0) throw("Clean at the end");
    }
}
#endif
