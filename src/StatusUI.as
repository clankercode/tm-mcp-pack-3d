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
            RenderPickerControls();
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

    // The DEV debug picker's controls (PickDev.as): a toggle plus its live readout, shown only when
    // the pack is registered and the renderer is bound — a picker without a native world scene has
    // nothing to pick against. Reads live fields; no per-frame JSON.
#if DEV
    void RenderPickerControls() {
        if (!g_pack.registered || RenderMode() != "native") return;
        g_picker.SetEnabled(UI::Checkbox("Debug mouse-pick marker (world)", g_picker.enabled));
        UI::SameLine();
        UI::TextDisabled(g_picker.StateLabel());
        if (g_picker.sceneError.Length > 0) UI::TextWrapped("\\$f80scene: " + g_picker.sceneError);
        if (g_picker.lastOffReason.Length > 0 && !g_picker.enabled)
            UI::TextWrapped("\\$aaa last off: " + g_picker.lastOffReason);
        auto hit = g_picker.hit;
        if (g_picker.enabled && hit !is null && hit.ok) {
            UI::Text("hit: " + int(hit.world.x * 100) / 100.0 + ", " + int(hit.world.y * 100) / 100.0 + ", "
                + int(hit.world.z * 100) / 100.0 + " m  (" + int(hit.ws * 10) / 10.0 + " m view depth, texel "
                + g_picker.lastTexelX + "," + g_picker.lastTexelY + ", dz " + (int(g_picker.lastDz * 10000) / 10000.0) + ")");
        } else if (g_picker.enabled) {
            UI::TextDisabled("no hit" + (g_picker.lastTexelX >= 0 ? " (dz " + (int(g_picker.lastDz * 10000) / 10000.0) + ")" : ""));
        }
    }
#else
    void RenderPickerControls() {}
#endif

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
