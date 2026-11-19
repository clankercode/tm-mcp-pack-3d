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
        OkOut(store.Create("mcp", SceneReq("m")), "map scene in the editor");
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
        OkOut(store.Create("mcp", SceneReq("m")), "map scene while playing");
        OkOut(store.Create("mcp", SceneReq("s", "'scope':'session'")), "session scene while playing");
        if (Draw3D::ReconcileWith(t, store, EpId("Menu")) != 2) throw("Expected leaving to the menu to start epoch 2");
        ExpectNoScene(store, "mcp", "m", "map scene after the menu");
        GetQ(store, "mcp", "s");
        // The same map reopened, even at a reused address, is a new epoch.
        EpFeed(t, EpId("Play", kEp_Map1, 0, "uidA"), true, 3, "same map reopened from the menu");
        // The editor flavour: same editor and challenge addresses, same UID, but a menu visit in between.
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), true, 4, "editor opened");
        EpFeed(t, EpId("Menu"), true, 5, "editor closed to the menu");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map1, "uidA"), true, 6, "same map reopened in the editor");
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
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map2, "uidA"), true, 2, "another challenge with the same UID");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map3, ""), true, 3, "a new challenge with an empty UID");
        EpFeed(t, EpId("Editor", kEp_Editor1, kEp_Map3, "uidB"), true, 4, "the new challenge saved under a UID");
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
    void ObserveIdentity_MenuIsSafe(Tests::Context@ ctx) {
        // Live smoke test; the DEV suite runs with the game in the menu.
        auto id = Draw3D::ObserveIdentity();
        if (id is null) throw("Expected an identity, got null");
        if (id.family != "Menu") throw("Expected family Menu in the menu, got '" + id.family + "' (a " + Text::FormatPointer(id.a) + ", b " + Text::FormatPointer(id.b) + ")");
        if (id.a != 0 || id.b != 0 || id.uid != "" || id.subMode) throw("Expected zero addresses and no UID in the menu");
        if (Draw3D::ReconcileEpoch() == 0) throw("Expected ReconcileEpoch to return the current epoch");
    }

    [Test]
    void Update_TicksStore(Tests::Context@ ctx) {
        // Live: drives the real Update(dt) on g_store. The suite runs without yielding, so no frame interleaves.
        const string name = "selfcheck-update-ticks";
        Draw3D::g_store.Close("mcp", SceneReq(name));
        OkOut(Draw3D::g_store.Create("mcp", SceneReq(name, "'scope':'session','ttlSec':60")), "create in g_store");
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
