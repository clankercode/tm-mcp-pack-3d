namespace Draw3D {
    // The small status/debug window for humans (spec 01): toggled from the Plugins menu, its visibility is
    // the one "Show status window" setting.

    void RenderStatusMenu() {
        if (UI::MenuItem("\\$9cf" + Icons::Cube + "\\$z Draw3D status", "", ShowStatusWindow)) ShowStatusWindow = !ShowStatusWindow;
    }

    void RenderStatusWindow() {
        if (!ShowStatusWindow) return;
        UI::SetNextWindowSize(420, 300, UI::Cond::FirstUseEver);
        bool open = ShowStatusWindow;
        if (UI::Begin("Draw3D status", open, UI::WindowFlags::NoCollapse)) {
            // Read from the live state and the once-per-second cache, not a Status JSON per frame.
            UI::Text("Renderer: " + g_renderer.mode + (g_renderer.reason.Length > 0 ? " (" + g_renderer.reason + ")" : ""));
            auto rq = g_renderer.request;
            if (rq !is null)
                UI::Text("Request: " + string(rq["kind"]) + " " + string(rq["state"]) + (rq.HasKey("reason") ? " (" + string(rq["reason"]) + ")" : ""));
            if (UI::Button("Rebind renderer")) g_renderer.QueueRebind(double(Time::Now));
            UI::Separator();
            UI::Text("MCP pack: " + (g_pack.registered ? "registered, generation " + g_pack.generation : "not registered")
                + (g_pack.lastError.Length > 0 ? " (" + g_pack.lastError + ")" : ""));
            if (g_pack.collision.Length > 0) UI::Text("\\$f80Pack id owned by " + g_pack.collision);
            UI::Text("Build: " + g_statusExe + ", Openplanet " + Meta::OpenplanetVersion());
            UI::Text("Camera: " + (CurrentCamera() !is null ? "yes" : "no") + ", " + CameraContext());
            UI::Text("Map epoch: " + g_epoch.epoch + ", expired scenes: " + g_store.expired);
            UI::Separator();
            RenderSceneCounts();
            auto sceneWarnings = g_store.StatusWarnings();
            for (uint i = 0; i < sceneWarnings.Length; i++) UI::TextWrapped("\\$fd0" + sceneWarnings[i]);
            for (uint i = 0; i < g_statusEpp.Length; i++)
                UI::TextWrapped("\\$fd0" + g_statusEpp[i] + " is loaded; both draw onto the same frame and their draw order is not guaranteed.");
            UI::Separator();
            UI::TextWrapped("\\$aaa" + kFactLayer + " " + kFactCapture);
        }
        UI::End();
        if (!open) ShowStatusWindow = false;
    }

    // Scene counts per owner, in first-seen order (Status's "scenes" without building JSON).
    void RenderSceneCounts() {
        array<string> owners;
        array<uint> counts;
        for (uint i = 0; i < g_store.scenes.Length; i++) {
            string owner = g_store.scenes[i].owner;
            int at = owners.Find(owner);
            if (at < 0) {
                owners.InsertLast(owner);
                counts.InsertLast(1);
            } else {
                counts[at]++;
            }
        }
        if (owners.Length == 0) UI::TextDisabled("No scenes.");
        for (uint i = 0; i < owners.Length; i++) UI::Text(owners[i] + ": " + counts[i] + " scene(s)");
    }
}
