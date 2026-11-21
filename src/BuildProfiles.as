namespace Draw3D {
    // Verified build profiles (spec 02 § Binding step 1), keyed by the exact `GetApp().SystemPlatform.ExeVersion`.
    // Each lists the private offsets of the device, immediate context and swapchain: viewport + 0x6E0 → render
    // state; render state + 0xF0 device, + 0xF8 immediate context, + 0x110 swapchain. The offsets and the
    // technique are from tm-epp-lines/src/Helpers.as `SampleDx`. An unknown build makes no private read.
    // sceneDepth (R77/T17): the private hops from the same viewport nod to the game's scene-depth
    // ID3D11Texture2D — viewport + 0x1640 → CPlugBitmap (HyperZ); bitmap + 0xA8 → render info;
    // render info + 0x258 → the texture (the HyperZ probe, docs/evidence/world-layer-probes.md;
    // E++ records the same resource at viewport + 0x1620, an alternative chain). The first hop is a
    // field of the live viewport nod; the rest go through fault-safe Dev reads. Empty means the world
    // layer is unsupported_build on this profile (spec 02 § Binding).
    class BuildProfile {
        string exe;
        uint viewportOff, deviceOff, ctxOff, swapOff;
        array<uint> sceneDepth;
        // T18 (spec 09 § Tool): the texture-debug aliases. HyperZ is sceneDepth[0] itself (the chain's
        // bitmap); DepthBuffer is the viewport's main depth bitmap, +0x16C0 on the probed build
        // (97c807d, docs/evidence/gallery-hyperz/probe).
        uint depthBufferOff = 0x16C0;

        BuildProfile(const string &in exe, uint viewportOff, uint deviceOff, uint ctxOff, uint swapOff) {
            this.exe = exe;
            this.viewportOff = viewportOff;
            this.deviceOff = deviceOff;
            this.ctxOff = ctxOff;
            this.swapOff = swapOff;
        }

        BuildProfile(const string &in exe, uint viewportOff, uint deviceOff, uint ctxOff, uint swapOff,
                     const array<uint> &in sceneDepthHops) {
            this.exe = exe;
            this.viewportOff = viewportOff;
            this.deviceOff = deviceOff;
            this.ctxOff = ctxOff;
            this.swapOff = swapOff;
            this.sceneDepth = sceneDepthHops;
        }
    }

    // Oldest first; the last entry is the newest. Evidence for each entry is in docs/progress.md (Task 13);
    // the scene-depth chain is from the HyperZ probe (T17 step 1) and gate G8 (spec 08).
    array<BuildProfile@> g_buildProfiles = {
        // Trackmania 2026-02-02_17_51 (git 128149-c7d05ad2551, game 3.3.0), Openplanet 1.29.14.
        BuildProfile("2026-02-02_17_51", 0x6E0, 0xF0, 0xF8, 0x110, {0x1640, 0xA8, 0x258})
    };

    // The profile for exe, or null. With trustUnverified an unknown build gets the newest profile (unsafe; for
    // the owner's testing, spec 02 § Binding step 1). `unverified` says the profile was not matched exactly.
    BuildProfile@ FindProfile(const string &in exe, bool trustUnverified, bool &out unverified) {
        unverified = false;
        for (uint i = 0; i < g_buildProfiles.Length; i++) {
            if (g_buildProfiles[i].exe == exe) return g_buildProfiles[i];
        }
        if (!trustUnverified || g_buildProfiles.Length == 0 || exe.Length == 0) return null;
        unverified = true;
        return g_buildProfiles[g_buildProfiles.Length - 1];
    }

    // Gate results (spec 02 § Draw path, spec 08): the gates observed PASS on the owner's machine, compiled in as
    // data (evidence: docs/evidence/gates.md, Task 14, 2026-11-20, Openplanet 1.29.14; G0 with its nesting
    // diagnostic on DLL draw3d_0100_902d42f5). G5 and G7 also passed but gate nothing here; G6 was not tested.
    // The world gates are their own check (R77): G8 (the depth is this frame's, in every context) and G9
    // (frame-aligned occlusion under motion) passed 2026-11-21 on draw3d_0101_63f4aa58.dll (replay, render-scale
    // and AA variants recorded not-tested on the lease). A failed world gate never blocks the native/overlay path.
    const array<string> kGatesPassed = {"G0", "G1", "G2", "G3", "G4", "G8", "G9", "G10"};
    const array<string> kNativeGates = {"G0", "G1", "G2", "G3"};
    const array<string> kWorldGates = {"G8", "G9", "G10"};  // spec 02: the world layer's eligibility is G8-G10

    // "" when the native path is eligible, else the first failing gate.
    string FirstFailedGate(bool dev) {
        return FirstFailedGate(dev, kGatesPassed);
    }

    // As above, against a given gate table (tests pass one).
    string FirstFailedGate(bool dev, const array<string> &in passed) {
        if (dev) return "";
        for (uint i = 0; i < kNativeGates.Length; i++) {
            if (passed.Find(kNativeGates[i]) < 0) return kNativeGates[i];
        }
        return "";
    }

    // "" when the world layer is eligible, else the first failing world gate (G8, then G9).
    string FirstFailedWorldGate(bool dev) {
        return FirstFailedWorldGate(dev, kGatesPassed);
    }

    // As above, against a given gate table (tests pass one).
    string FirstFailedWorldGate(bool dev, const array<string> &in passed) {
        if (dev) return "";
        for (uint i = 0; i < kWorldGates.Length; i++) {
            if (passed.Find(kWorldGates[i]) < 0) return kWorldGates[i];
        }
        return "";
    }
}
