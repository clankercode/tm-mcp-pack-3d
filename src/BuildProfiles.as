namespace Draw3D {
    // Verified build profiles (spec 02 § Binding step 1), keyed by the exact `GetApp().SystemPlatform.ExeVersion`.
    // Each lists the private offsets of the device, immediate context and swapchain: viewport + 0x6E0 → render
    // state; render state + 0xF0 device, + 0xF8 immediate context, + 0x110 swapchain. The offsets and the
    // technique are from tm-epp-lines/src/Helpers.as `SampleDx`. An unknown build makes no private read.
    class BuildProfile {
        string exe;
        uint viewportOff, deviceOff, ctxOff, swapOff;

        BuildProfile(const string &in exe, uint viewportOff, uint deviceOff, uint ctxOff, uint swapOff) {
            this.exe = exe;
            this.viewportOff = viewportOff;
            this.deviceOff = deviceOff;
            this.ctxOff = ctxOff;
            this.swapOff = swapOff;
        }
    }

    // Oldest first; the last entry is the newest. Evidence for each entry is in docs/progress.md (Task 13).
    array<BuildProfile@> g_buildProfiles = {
        // Trackmania 2026-02-02_17_51 (git 128149-c7d05ad2551, game 3.3.0), Openplanet 1.29.14.
        BuildProfile("2026-02-02_17_51", 0x6E0, 0xF0, 0xF8, 0x110)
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
    // diagnostic on DLL draw3d_0100_9d15d387). G5 and G7 also passed but gate nothing here; G6 was not tested.
    const array<string> kGatesPassed = {"G0", "G1", "G2", "G3", "G4"};
    const array<string> kNativeGates = {"G0", "G1", "G2", "G3"};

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
}
