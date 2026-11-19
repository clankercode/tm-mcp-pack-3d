namespace Draw3D {
    string RenderMode() { return "vector"; }

    // Stub until Task 9 adds the renderer state machine.
    Json::Value@ RenderState() {
        auto r = Json::Object();
        r["mode"] = "vector";
        r["reason"] = "not_started";
        return r;
    }
}
