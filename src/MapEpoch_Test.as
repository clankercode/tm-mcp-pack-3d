#if DEV
namespace Tests {
    // Recorded identity sequences (spec 04 § Lifetimes, Gate G5). Addresses are stand-ins for nod pointers.
    const uint64 kEp_Editor1 = 0x2A40F100;
    const uint64 kEp_Editor2 = 0x2A7C3300;
    const uint64 kEp_Map1 = 0x3B105A00;
    const uint64 kEp_Map2 = 0x3B9E0800;
    const uint64 kEp_Map3 = 0x3C2D4E00;
    const uint64 kEp_Pg = 0x4D00A000; // the playground copy a test-drive may expose

    Draw3D::EpochIdentity@ EpId(const string &in family, uint64 a = 0, uint64 b = 0, const string &in uid = "", bool subMode = false) {
        auto id = Draw3D::EpochIdentity();
        id.family = family;
        id.a = a;
        id.b = b;
        id.uid = uid;
        id.subMode = subMode;
        return id;
    }

    // An editor frame with no edited challenge, outside a playground: the editor is loading a challenge.
    Draw3D::EpochIdentity@ EpReload(uint64 editor) {
        auto id = EpId("Editor", editor, 0, "", true);
        id.reload = true;
        return id;
    }

    void EpFeed(Draw3D::EpochTracker@ t, Draw3D::EpochIdentity@ id, bool changed, uint epoch, const string &in what) {
        bool got = t.Feed(id);
        if (got != changed) throw(what + ": expected Feed to return " + changed + ", got " + got);
        if (t.epoch != epoch) throw(what + ": expected epoch " + epoch + ", got " + t.epoch);
    }

    [Test]
    void EditorToTestToEditor_Keeps(Tests::Context@ ctx) {
        auto t = Draw3D::EpochTracker();
        auto store = Draw3D::SceneStore();
        if (Draw3D::ReconcileWith(t, store, EpId("Menu")) != 1) throw("Expected the first epoch to be 1");
        if (Draw3D::ReconcileWith(t, store, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA")) != 2) throw("Expected opening the editor to start epoch 2");
        OkOut(store.Create("mcp", CreateReq("m")), "map scene in the editor");
        // Press test and drive; the test-drive frames expose the playground copy, then return to editing.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA", true), false, 2, "test-drive starts");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Pg, "uidA", true), false, 2, "test-drive on the playground copy");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), false, 2, "back in the editor");
        Draw3D::ReconcileWith(t, store, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"));
        GetQ(store, "mcp", "m");
        // A second round trip, as G5 repeats it.
        EpFeed(t, EpId("Editor", kEp_Editor1, 0, "", true), false, 2, "second test-drive with no challenge visible");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), false, 2, "back again");
        Draw3D::ReconcileWith(t, store, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"));
        GetQ(store, "mcp", "m");
    }

    [Test]
    void MenuSameMapReopen_Clears(Tests::Context@ ctx) {
        auto t = Draw3D::EpochTracker();
        auto store = Draw3D::SceneStore();
        Draw3D::ReconcileWith(t, store, EpId("Play", kEp_Map1, 0, "uidA"));
        OkOut(store.Create("mcp", CreateReq("m")), "map scene while playing");
        OkOut(store.Create("mcp", CreateReq("s", "'scope':'session'")), "session scene while playing");
        if (Draw3D::ReconcileWith(t, store, EpId("Menu")) != 2) throw("Expected leaving to the menu to start epoch 2");
        ExpectNoScene(store, "mcp", "m", "map scene after the menu");
        GetQ(store, "mcp", "s");
        // The same map reopened, even at a reused address, is a new epoch.
        EpFeed(t, EpId("Play", kEp_Map1, 0, "uidA"), true, 3, "same map reopened from the menu");
        // The editor flavour: same editor and challenge addresses, same UID, but a menu visit in between.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), true, 4, "editor opened");
        EpFeed(t, EpId("Menu"), true, 5, "editor closed to the menu");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), true, 6, "same map reopened in the editor");
        // An editor opened from the menu may show loading frames first: one new epoch, not two.
        EpFeed(t, EpId("Menu"), true, 7, "menu again");
        EpFeed(t, EpReload(kEp_Editor1), true, 8, "editor opened, still loading");
        EpFeed(t, EpReload(kEp_Editor1), false, 8, "still loading");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), false, 8, "the opened map arrives");
        // Later loading frames in that editor are a reload again.
        EpFeed(t, EpReload(kEp_Editor1), false, 8, "reload in the opened editor");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), true, 9, "reopened");
    }

    [Test]
    void SameUidReloadNoMenu_Clears(Tests::Context@ ctx) {
        auto t = Draw3D::EpochTracker();
        EpFeed(t, EpId("Play", kEp_Map1, 0, "uidA"), false, 1, "first map");
        EpFeed(t, EpId("Play", kEp_Map1, 0, "uidA"), false, 1, "same map, next frame");
        EpFeed(t, EpId("Play", kEp_Map2, 0, "uidA"), true, 2, "same UID reloaded without a menu visit");
        EpFeed(t, EpId("Play", kEp_Map2, 0, "uidA"), false, 2, "reloaded map, next frame");
    }

    [Test]
    void ReplacementUnsaved_Clears(Tests::Context@ ctx) {
        auto t = Draw3D::EpochTracker();
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, ""), false, 1, "unsaved map in the editor");
        EpFeed(t, EpId("Editor", kEp_Editor2, kEp_Map2, ""), true, 2, "replacement unsaved map in a new editor");
        EpFeed(t, EpId("Play", kEp_Map2, 0, ""), true, 3, "unsaved map played");
        EpFeed(t, EpId("Play", kEp_Map3, 0, ""), true, 4, "replacement unsaved map played");
    }

    [Test]
    void SameEditorNewChallenge_Clears(Tests::Context@ ctx) {
        auto t = Draw3D::EpochTracker();
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), false, 1, "first challenge");
        // Opening another challenge passes through a loading frame with no challenge.
        EpFeed(t, EpReload(kEp_Editor1), false, 1, "loading frame");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map2, "uidA"), true, 2, "another challenge with the same UID");
        EpFeed(t, EpReload(kEp_Editor1), false, 2, "loading frame");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map3, ""), true, 3, "a new challenge with an empty UID");
        // R32: its first save adopts the UID; the marks stay.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map3, "uidB"), false, 3, "the new challenge saved under a UID");
        // Without a loading frame, a different challenge object is still a new epoch.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidB"), true, 4, "challenge swapped with no loading frame");
    }

    [Test]
    void FirstSave_Keeps(Tests::Context@ ctx) {
        auto t = Draw3D::EpochTracker();
        auto store = Draw3D::SceneStore();
        Draw3D::ReconcileWith(t, store, EpId("Editor", kEp_Editor1, kEp_Map1, ""));
        OkOut(store.Create("mcp", CreateReq("m")), "map scene on an unsaved map");
        if (Draw3D::ReconcileWith(t, store, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA")) != 1) throw("Expected the first save to keep epoch 1");
        GetQ(store, "mcp", "m");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), false, 1, "after the save");
        // Only empty -> non-empty is a first save; a later UID change is a new epoch.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidB"), true, 2, "UID changed again");
        // The first save needs the same editor and challenge addresses.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map2, ""), true, 3, "new unsaved challenge");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map3, "uidC"), true, 4, "a different challenge with a UID");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map3, ""), true, 5, "UID cleared");
        EpFeed(t, EpId("Editor", kEp_Editor2, kEp_Map3, "uidC"), true, 6, "a different editor with a UID");
        // A first save across a test-drive keeps the marks too.
        EpFeed(t, EpId("Editor", kEp_Editor2, kEp_Map2, ""), true, 7, "unsaved again");
        EpFeed(t, EpId("Editor", kEp_Editor2, kEp_Pg, "", true), false, 7, "test-drive");
        EpFeed(t, EpId("Editor", kEp_Editor2, kEp_Map2, "uidD"), false, 7, "saved after the test-drive");
        // Not in Play: the same RootMap gaining a UID is still a different identity.
        EpFeed(t, EpId("Play", kEp_Map1, 0, ""), true, 8, "play an unsaved map");
        EpFeed(t, EpId("Play", kEp_Map1, 0, "uidA"), true, 9, "play: UID appears");
    }

    [Test]
    void ReopenSameMapSameEditor_Clears(Tests::Context@ ctx) {
        auto t = Draw3D::EpochTracker();
        auto store = Draw3D::SceneStore();
        Draw3D::ReconcileWith(t, store, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"));
        OkOut(store.Create("mcp", CreateReq("m")), "map scene");
        // R33: the same map reopened in the same editor, with the freed challenge's address reused.
        EpFeed(t, EpReload(kEp_Editor1), false, 1, "reload frame");
        EpFeed(t, EpReload(kEp_Editor1), false, 1, "second reload frame");
        if (Draw3D::ReconcileWith(t, store, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA")) != 2) throw("Expected the reopened map to start epoch 2");
        ExpectNoScene(store, "mcp", "m", "map scene after the reopen");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), false, 2, "the flag is cleared");
        // A reload also disables the first-save adoption.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map2, ""), true, 3, "new unsaved challenge");
        EpFeed(t, EpReload(kEp_Editor1), false, 3, "reload frame");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map2, "uidA"), true, 4, "reloaded at the same address with a UID");
        // A reload seen during a test-drive still counts: the reopened map arrives afterwards.
        EpFeed(t, EpReload(kEp_Editor1), false, 4, "reload frame");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Pg, "", true), false, 4, "playground frame");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map2, "uidA"), true, 5, "editing after the reload");
        // Test-drive and nested-editor frames never set the flag.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Pg, "", true), false, 5, "test-drive");
        EpFeed(t, EpId("Editor", kEp_Editor1, 0, "", true), false, 5, "nested non-map editor");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map2, "uidA"), false, 5, "back to editing, kept");
        // A reload frame in another editor is not a same-editor reload; its editing frame is compared as usual.
        EpFeed(t, EpReload(kEp_Editor2), false, 5, "another editor's loading frame");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map2, "uidA"), false, 5, "original editor, unchanged");
    }

    [Test]
    void TestDriveKeepsLastEditorIdentity(Tests::Context@ ctx) {
        auto t = Draw3D::EpochTracker();
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), false, 1, "editing");
        // Whatever a test-drive frame shows, the last editing identity is kept.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Pg, "", true), false, 1, "test-drive, playground copy");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map2, "uidZ", true), false, 1, "test-drive, other challenge");
        EpFeed(t, EpId("Editor", kEp_Editor2, kEp_Map2, "uidZ", true), false, 1, "test-drive, other fields");
        // It is checked again when editing resumes: a different challenge then is a new epoch.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map2, "uidA"), true, 2, "editor returned on another challenge");
        if (t.Feed(null)) throw("Expected Feed(null) to change nothing");
        if (t.epoch != 2) throw("Expected Feed(null) to keep the epoch");
        // Reloaded mid test-drive: with no editing identity yet, the test-drive one is provisional, and the
        // first editing frame in the same editor adopts its challenge without a new epoch.
        auto r = Draw3D::EpochTracker();
        EpFeed(r, EpId("Editor", kEp_Editor1, kEp_Pg, "", true), false, 1, "first observation is a test-drive");
        EpFeed(r, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), false, 1, "first editing frame adopts the challenge");
        EpFeed(r, EpId("Editor", kEp_Editor1, kEp_Pg, "", true), false, 1, "next test-drive");
        EpFeed(r, EpId("Editor", kEp_Editor1, kEp_Map2, "uidA"), true, 2, "challenge change after the adoption");
        // A test-drive reached from outside the editor is a new epoch; adoption needs the same editor.
        EpFeed(r, EpId("Menu"), true, 3, "menu");
        EpFeed(r, EpId("Editor", kEp_Editor2, kEp_Pg, "", true), true, 4, "editor first seen in a test-drive");
        EpFeed(r, EpId("Editor", kEp_Editor1, kEp_Map3, "uidC"), true, 5, "editing in a different editor");
        EpFeed(r, EpId("Editor", kEp_Editor1, kEp_Map3, "uidC", true), false, 5, "its test-drive");
        EpFeed(r, EpId("Editor", kEp_Editor1, kEp_Map3, "uidC"), false, 5, "its return");
    }

    [Test]
    void NodAddress_MatchesObjectAndKeepsRefCount(Tests::Context@ ctx) {
        if (Draw3D::NodAddress(null) != 0) throw("Expected the address of null to be 0");
        auto target = CMwNod();
        auto other = CMwNod();
        int rc0 = Reflection::GetRefCount(target);
        uint64 addr = Draw3D::NodAddress(target);
        if (addr == 0) throw("Expected a non-zero address");
        for (int i = 0; i < 16; i++) {
            if (Draw3D::NodAddress(target) != addr) throw("Expected a stable address");
        }
        int rc1 = Reflection::GetRefCount(target);
        if (rc1 != rc0) throw("Expected the refcount to stay " + rc0 + ", got " + rc1);
        // The first word at the address is the nod's vtable, as read through the nod itself.
        if (Dev::ReadUInt64(addr) != Dev::GetOffsetUint64(target, 0)) throw("Expected the address to point at the nod");
        if (Draw3D::NodAddress(other) == addr) throw("Expected two nods to have different addresses");
        auto app = GetApp();
        int rcApp0 = Reflection::GetRefCount(app);
        uint64 appAddr = Draw3D::NodAddress(app);
        for (int i = 0; i < 16; i++) Draw3D::NodAddress(app);
        int rcApp1 = Reflection::GetRefCount(app);
        if (appAddr == 0 || rcApp1 != rcApp0) throw("Expected the app's address with its refcount kept, got rc " + rcApp0 + " -> " + rcApp1);
    }

    [Test]
    void ObserveIdentity_MatchesLiveState(Tests::Context@ ctx) {
        // Live: the expected identity is derived from GetApp(), so this holds in the menu, in play or in an editor.
        auto app = GetApp();
        auto id = Draw3D::ObserveIdentity();
        if (id is null) throw("Expected an identity, got null");
        string family = "Menu";
        uint64 a = 0;
        uint64 b = 0;
        if (app.Editor !is null) {
            family = "Editor";
            a = Draw3D::NodAddress(app.Editor);
            auto common = cast<CGameCtnEditorCommon>(app.Editor);
            if (common !is null) b = Draw3D::NodAddress(common.Challenge);
        } else if (app.CurrentPlayground !is null || app.RootMap !is null) {
            family = "Play";
            a = Draw3D::NodAddress(app.RootMap);
        }
        if (id.family != family || id.a != a || id.b != b) {
            throw("Expected " + family + " a=" + Text::FormatPointer(a) + " b=" + Text::FormatPointer(b) + ", got " + id.ToString());
        }
        if (family == "Menu" && (id.uid != "" || id.subMode || id.reload)) throw("Expected no UID or sub-mode in the menu, got " + id.ToString());
    }

    [Test]
    void Update_TicksStore(Tests::Context@ ctx) {
        // Live: calls the real Update(dt), so every playing g_store scene (none at DEV load) advances 1 s and the
        // epoch is reconciled. It must only run in the DEV self-check at load, never later or outside DEV.
        // The suite runs without yielding, so no frame interleaves.
        const string name = "selfcheck-update-ticks";
        Draw3D::g_store.Close("mcp", SceneReq(name));
        OkOut(Draw3D::g_store.Create("mcp", CreateReq(name, "'scope':'session','ttlSec':60")), "create in g_store");
        string err = "";
        try {
            double t0 = double(GetQ(Draw3D::g_store, "mcp", name)["playback"]["timeSec"]);
            for (int i = 0; i < 4; i++) Update(250);
            double t1 = double(GetQ(Draw3D::g_store, "mcp", name)["playback"]["timeSec"]);
            if (t1 - t0 != 1.0) err = "Expected 4 x Update(250) to advance exactly 1 s, got " + Text::Format("%.17g", t1 - t0);
        } catch {
            err = getExceptionInfo();
        }
        Draw3D::g_store.Close("mcp", SceneReq(name));
        if (err != "") throw(err);
    }
}
#endif
