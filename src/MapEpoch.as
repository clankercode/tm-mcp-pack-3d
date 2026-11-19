namespace Draw3D {
    // The map epoch (spec 04 § Lifetimes): a counter that increments whenever the observed map identity changes.
    class EpochIdentity {
        string family; // "Menu", "Editor" or "Play"
        uint64 a = 0;  // Play: the RootMap address; Editor: the editor address
        uint64 b = 0;  // Editor: the edited challenge's address; otherwise 0
        string uid;    // that map's MapUid, or "" (unsaved, or no map)
        // Editor only: not plainly editing a map (test-drive, validate, playground, a nested non-map editor, or
        // no challenge). The last plain-editing identity is kept, and checked again when editing resumes.
        bool subMode = false;
        // Editor only, a sub-mode reason: a map editor with no edited challenge, outside a playground. It is
        // loading a challenge, so the next editing frame in the same editor is a new epoch (R33).
        bool reload = false;

        void Reset() {
            family = "Menu";
            a = 0;
            b = 0;
            uid = "";
            subMode = false;
            reload = false;
        }

        EpochIdentity@ Clone() const {
            auto c = EpochIdentity();
            c.family = family;
            c.a = a;
            c.b = b;
            c.uid = uid;
            c.subMode = subMode;
            c.reload = reload;
            return c;
        }

        bool SameAs(EpochIdentity@ o) const {
            return o !is null && family == o.family && a == o.a && b == o.b && uid == o.uid;
        }

        string ToString() const {
            return family + " a=" + Text::FormatPointer(a) + " b=" + Text::FormatPointer(b) + " uid='" + uid + "'"
                + (reload ? " (editor reload)" : subMode ? " (editor sub-mode)" : "");
        }
    }

    // Pure seam: identities in, epoch out. No game access. Feed copies what it keeps, so callers may reuse ids.
    class EpochTracker {
        uint epoch = 1;
        EpochIdentity@ current;   // the identity the epoch belongs to; null until the first Feed
        bool provisional = false; // current was first seen in an editor sub-mode, so has no plain-editing identity
        bool reloading = false;   // the editor of current was seen loading a challenge since its last editing frame

        // Returns true when the epoch incremented. A null identity (an unreadable frame) changes nothing.
        bool Feed(EpochIdentity@ id) {
            if (id is null) return false;
            if (current is null) {
                Adopt(id);
                return false;
            }
            if (id.family == "Editor" && id.subMode) {
                // "Press test and drive" keeps the last identity observed in the editor.
                if (current.family != "Editor") return Advance(id);
                // A loading frame in the same editor marks a reload, unless the epoch began at this very load.
                if (id.reload && id.a == current.a && !(provisional && current.reload)) reloading = true;
                return false;
            }
            // R33: an in-editor reload always clears, even if the addresses and UID repeat (heap reuse).
            if (reloading) return Advance(id);
            bool sameEditor = id.family == "Editor" && current.family == "Editor" && id.a == current.a;
            if (provisional && sameEditor) {
                // First plain-editing frame of the editor first seen in a sub-mode: same epoch, real identity.
                Adopt(id);
                return false;
            }
            if (sameEditor && id.b == current.b && current.uid == "" && id.uid != "") {
                // R32: the first save of a new map keeps its marks.
                Adopt(id);
                return false;
            }
            if (current.SameAs(id)) return false;
            return Advance(id);
        }

        private void Adopt(EpochIdentity@ id) {
            @current = id.Clone();
            provisional = id.family == "Editor" && id.subMode;
            reloading = false;
        }

        private bool Advance(EpochIdentity@ id) {
            epoch++;
            Adopt(id);
            return true;
        }
    }

    // The nod-pointer idiom (spec 04, after tm-editor-plus-plus/src/Dev.as): store the handle in a scratch nod
    // and read the word back. The slot is +0x8 (Id and padding), as in tm-draw-tests/src/CreateMesh.as, so the
    // scratch's vtable is never overwritten. The slot is zeroed first and cleared through the nod overload, so
    // refcounts balance whether or not that overload refcounts. The saved word is always restored.
    const uint kAddrSlot = 0x8;
    CMwNod@ g_addrScratch;

    uint64 NodAddress(CMwNod@ nod) {
        if (nod is null) return 0;
        if (g_addrScratch is null) @g_addrScratch = CMwNod();
        CMwNod@ none = null;
        uint64 saved = Dev::GetOffsetUint64(g_addrScratch, kAddrSlot);
        uint64 addr = 0;
        try {
            Dev::SetOffset(g_addrScratch, kAddrSlot, uint64(0));
            Dev::SetOffset(g_addrScratch, kAddrSlot, nod);
            addr = Dev::GetOffsetUint64(g_addrScratch, kAddrSlot);
            Dev::SetOffset(g_addrScratch, kAddrSlot, none);
        } catch {
            addr = 0; // reported as no address
            // Clear through the nod overload first, so a throw after the nod write cannot leak a reference. Skip
            // it only if the slot still holds a non-zero saved word, which would mean the zeroing never happened.
            try {
                uint64 slot = Dev::GetOffsetUint64(g_addrScratch, kAddrSlot);
                if (slot != saved || saved == 0) Dev::SetOffset(g_addrScratch, kAddrSlot, none);
            } catch {
                addr = 0; // nothing more to undo; the raw restore below still runs
            }
        }
        Dev::SetOffset(g_addrScratch, kAddrSlot, saved);
        return addr;
    }

    string MapUidOf(CGameCtnChallenge@ map) {
        if (map is null || map.MapInfo is null) return "";
        return map.MapInfo.MapUid;
    }

    EpochIdentity g_observed; // reused each frame; the tracker copies only on change

    // Live and null-safe. Returns null (no change) if the game state cannot be read; never throws.
    // The result is a shared scratch, valid until the next call.
    EpochIdentity@ ObserveIdentity() {
        EpochIdentity@ id = g_observed;
        id.Reset();
        try {
            auto app = GetApp();
            if (app is null) return id;
            auto editor = app.Editor;
            if (editor !is null) {
                id.family = "Editor";
                id.a = NodAddress(editor);
                auto common = cast<CGameCtnEditorCommon>(editor);
                CGameCtnChallenge@ challenge = null;
                CGameEditorPluginMapMapType@ pmt = null;
                if (common !is null) {
                    @challenge = common.Challenge;
                    @pmt = common.PluginMapType;
                }
                id.b = NodAddress(challenge);
                id.uid = MapUidOf(challenge);
                bool playground = app.CurrentPlayground !is null || (pmt !is null && pmt.IsSwitchedToPlayground);
                // Playground or test-drive frames, and nested non-map editors, are swallowed. A map editor with
                // no challenge outside a playground is loading one (R33).
                id.reload = common !is null && challenge is null && !playground;
                id.subMode = common is null || challenge is null || playground;
            } else if (app.CurrentPlayground !is null || app.RootMap !is null) {
                id.family = "Play";
                id.a = NodAddress(app.RootMap);
                id.uid = MapUidOf(app.RootMap);
            }
        } catch {
            return null; // an unreadable frame keeps the current epoch
        }
        return id;
    }

    // Feeds one identity and syncs the store, which also covers the store's first sync.
    uint ReconcileWith(EpochTracker@ tracker, SceneStore@ store, EpochIdentity@ id) {
        bool changed = tracker.Feed(id);
        if (changed || store.epoch != tracker.epoch) store.OnEpoch(tracker.epoch);
        return tracker.epoch;
    }

    EpochTracker g_epoch;

    // Runs at the start of every tool call, every export call and every publish tick (spec 04).
    uint ReconcileEpoch() {
        uint before = g_epoch.epoch;
        auto id = ObserveIdentity();
        uint epoch = ReconcileWith(g_epoch, g_store, id);
        if (epoch != before && id !is null) trace("Draw3D map epoch " + epoch + ": " + id.ToString());
        return epoch;
    }
}
