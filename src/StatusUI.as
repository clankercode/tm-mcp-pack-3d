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
            auto s = StatusOutput();
            auto renderer = s["renderer"];
            string reason = renderer.HasKey("reason") ? " (" + string(renderer["reason"]) + ")" : "";
            UI::Text("Renderer: " + string(renderer["mode"]) + reason);
            if (renderer.HasKey("request")) {
                auto rq = renderer["request"];
                UI::Text("Request: " + string(rq["kind"]) + " " + string(rq["state"]) + (rq.HasKey("reason") ? " (" + string(rq["reason"]) + ")" : ""));
            }
            if (UI::Button("Rebind renderer")) g_renderer.QueueRebind(double(Time::Now));
            UI::Separator();
            auto pack = s["pack"];
            UI::Text("MCP pack: " + (bool(pack["registered"]) ? "registered, generation " + string(pack["generation"]) : "not registered"));
            if (pack.HasKey("collision")) UI::Text("\\$f80Pack id owned by " + string(pack["collision"]));
            UI::Text("Build: " + string(s["build"]["exe"]) + ", Openplanet " + string(s["build"]["openplanet"]));
            UI::Text("Camera: " + (bool(s["camera"]["available"]) ? "yes" : "no") + ", " + string(s["camera"]["context"]));
            UI::Text("Map epoch: " + int(s["mapEpoch"]) + ", expired scenes: " + int(s["expired"]));
            UI::Separator();
            auto counts = s["scenes"];
            auto owners = counts.GetKeys();
            if (owners.Length == 0) UI::TextDisabled("No scenes.");
            for (uint i = 0; i < owners.Length; i++) UI::Text(owners[i] + ": " + int(counts[owners[i]]) + " scene(s)");
            auto warnings = s["warnings"];
            for (uint i = 0; i < warnings.Length; i++) UI::TextWrapped("\\$fd0" + string(warnings[int(i)]));
            UI::Separator();
            UI::TextWrapped("\\$aaa" + string(s["capture"]["note"]));
        }
        UI::End();
        if (!open) ShowStatusWindow = false;
    }
}
