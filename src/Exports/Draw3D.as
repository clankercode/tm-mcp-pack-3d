// Compiled into each dependent plugin (info.toml exports), not into this one (spec 06).
namespace Draw3D {
    // Same input/output as the MCP tool of the same name. A null input is {}; inputs are never retained, and
    // results are fresh objects the caller owns. These never yield and never throw.
    import Json::Value@ Status(Json::Value@ input) from "Draw3D";
    import Json::Value@ CreateScene(Json::Value@ input) from "Draw3D";
    import Json::Value@ ApplyScene(Json::Value@ input) from "Draw3D";
    import Json::Value@ SetLayer(Json::Value@ input) from "Draw3D";      // ApiVersion 2 (R77)
    import Json::Value@ SetPlayback(Json::Value@ input) from "Draw3D";
    import Json::Value@ GetScene(Json::Value@ input) from "Draw3D";
    import Json::Value@ ListScenes(Json::Value@ input) from "Draw3D";
    import Json::Value@ CloseScene(Json::Value@ input) from "Draw3D";
    import Json::Value@ Inspect(Json::Value@ input) from "Draw3D";
    import Json::Value@ SamplePath(Json::Value@ input) from "Draw3D";
    import Json::Value@ Project(Json::Value@ input) from "Draw3D";
    // Demo is MCP-only; it has no export.

    // Generic entry point: tool is the MCP tool name without the "Draw3D." prefix.
    import Json::Value@ Call(const string &in tool, Json::Value@ input) from "Draw3D";

    // Contract versions, for feature checks.
    import int ApiVersion() from "Draw3D";        // export contract version: 2 since R77 (1 before)
    import int SchemaVersion() from "Draw3D";     // request format version (the "schema" field): 2 since R77
}
