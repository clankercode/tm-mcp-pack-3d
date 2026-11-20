namespace Draw3D {
    // The functions behind Exports/Draw3D.as (spec 06). Each reaches the same Api::Call as the MCP tool of the
    // same name; only the owner differs: plugin:<caller id>. Exports never yield and never throw.

    const int kApiVersion = 2;    // export contract version (2 since R77: layer required, SetLayer, no visibility)
    const int kSchemaVersion = 2; // request "schema" this pack accepts

    // Operations that resolve a scene in the caller's namespace (spec 04 § Scenes, the authoritative G4 list).
    // SamplePath counts only in its scene form; Status, Project and inline SamplePath need no owner.
    bool ResolvesScene(const string &in tool, Json::Value@ input) {
        if (tool == "CreateScene" || tool == "ApplyScene" || tool == "SetLayer" || tool == "SetPlayback"
            || tool == "GetScene" || tool == "ListScenes" || tool == "CloseScene" || tool == "Inspect") return true;
        if (tool == "SamplePath")
            return input !is null && input.GetType() == Json::Type::Object && (input.HasKey("scene") || input.HasKey("id"));
        return false;
    }

    // Gate G4 (spec 06 § Owner): release builds attribute plugin scenes only once G4 has passed; DEV builds
    // always attribute, and log every attribution.
    bool OwnerGatePassed(bool dev, const array<string> &in gates) {
        return dev || gates.Find("G4") >= 0;
    }

    // The owner for a call from callerId, or "" with code owner_unavailable. Pure, for tests.
    string ExportOwner(const string &in callerId, const string &in selfId, const string &in tool, Json::Value@ input,
                       bool dev, string &out code) {
        return ExportOwner(callerId, selfId, tool, input, dev, kGatesPassed, code);
    }

    // As above, against a given gate table (tests pass one; the pack uses the compiled kGatesPassed).
    string ExportOwner(const string &in callerId, const string &in selfId, const string &in tool, Json::Value@ input,
                       bool dev, const array<string> &in gates, string &out code) {
        code = "";
        bool resolves = ResolvesScene(tool, input);
        if (callerId.Length == 0 || callerId == selfId) {
            if (resolves) code = "owner_unavailable";
            return resolves ? "" : "plugin:";
        }
        if (resolves && !OwnerGatePassed(dev, gates)) {
            code = "owner_unavailable";
            return "";
        }
        return "plugin:" + callerId;
    }

    Json::Value@ OwnerUnavailable(const string &in tool, const string &in callerId) {
        return Err("owner_unavailable", callerId.Length == 0
                ? "The calling plugin could not be identified."
                : "Plugin-owned scenes are not available yet (Gate G4).",
            "", "Status, Project and inline SamplePath work without an owner. Scene operations from plugins need a build where G4 has passed.");
    }

    // Inside an export, Meta::ExecutingPlugin() is the calling plugin; this pack's id is the cached SelfId().
    Json::Value@ ExportCall(const string &in tool, Json::Value@ input) {
        auto caller = Meta::ExecutingPlugin();
        return ExportCallAs(caller is null ? "" : caller.ID, tool, input);
    }

    Json::Value@ ExportCallAs(const string &in callerId, const string &in tool, Json::Value@ input) {
        try {
            string code;
            string owner = ExportOwner(callerId, g_selfId, tool, input, IsDevBuild(), code);
            if (code.Length > 0) return OwnerUnavailable(tool, callerId);
#if DEV
            if (ResolvesScene(tool, input)) trace("Draw3D: export " + tool + " attributed to " + owner);
#endif
            return Api::Call(owner, tool, input);
        } catch {
            return Api::Internal(tool, getExceptionInfo(), true);
        }
    }

    Json::Value@ Status(Json::Value@ input) { return ExportCall("Status", input); }
    Json::Value@ CreateScene(Json::Value@ input) { return ExportCall("CreateScene", input); }
    Json::Value@ ApplyScene(Json::Value@ input) { return ExportCall("ApplyScene", input); }
    Json::Value@ SetLayer(Json::Value@ input) { return ExportCall("SetLayer", input); }
    Json::Value@ SetPlayback(Json::Value@ input) { return ExportCall("SetPlayback", input); }
    Json::Value@ GetScene(Json::Value@ input) { return ExportCall("GetScene", input); }
    Json::Value@ ListScenes(Json::Value@ input) { return ExportCall("ListScenes", input); }
    Json::Value@ CloseScene(Json::Value@ input) { return ExportCall("CloseScene", input); }
    Json::Value@ Inspect(Json::Value@ input) { return ExportCall("Inspect", input); }
    Json::Value@ SamplePath(Json::Value@ input) { return ExportCall("SamplePath", input); }
    Json::Value@ Project(Json::Value@ input) { return ExportCall("Project", input); }

    // The generic entry point: tool is the MCP tool name without the "Draw3D." prefix.
    Json::Value@ Call(const string &in tool, Json::Value@ input) { return ExportCall(tool, input); }

    int ApiVersion() { return kApiVersion; }
    int SchemaVersion() { return kSchemaVersion; }
}
