namespace Draw3D {
    // tm-control-mcp registration (spec 07 § Pack registration). The flow is a pure state machine over the
    // bridge's replies, so tests drive it with recorded replies; PackBridge is the live seam.

    interface PackBridge {
        Json::Value@ Register(Json::Value@ options);
        Json::Value@ List();
        void Unregister(const string &in pluginId);
        bool BridgeEnabled();
    }

    class LivePackBridge : PackBridge {
        Json::Value@ Register(Json::Value@ options) {
            auto b = TmMcp::ToolPackBuilder(kPackId);
            for (uint i = 0; i < kToolNames.Length; i++)
                b.AddTool(kToolNames[i], ToolDescription(kToolNames[i]), Json::Write(ToolInputSchema(kToolNames[i])));
#if DEV
            // T18 (spec 09 § Gating): DebugTextures is registered only in DEV builds.
            for (uint i = 0; i < kDevToolNames.Length; i++)
                b.AddTool(kDevToolNames[i], ToolDescription(kDevToolNames[i]),
                    Json::Write(ToolInputSchema(kDevToolNames[i])));
#endif
            b.SetDispatch(PackDispatch);
            // Per-tool annotations and output schemas ride with every registration, replacements included.
            options["tools"] = ToolMetadata();
            return TmMcp::RegisterToolPackEx(b, options);
        }

        Json::Value@ List() {
            auto query = Json::Object();
            return TmMcp::ListToolPacks(query);
        }

        void Unregister(const string &in pluginId) {
            try {
                TmMcp::UnregisterToolPack(pluginId);
            } catch {
                warn("Draw3D: UnregisterToolPack failed: " + getExceptionInfo()); // unload continues regardless
            }
        }

        bool BridgeEnabled() {
            auto p = Meta::GetPluginFromID("tm-control-mcp");
            return p !is null && p.Enabled;
        }
    }

    class PackState {
        bool registered = false;
        string generation;    // ours, from the last successful registration
        string collision;     // the plugin that owns Draw3D instead of us, or ""
        string lastError;     // the last registration code, or ""
        uint attempts = 0;

        // Our entry in ListToolPacks: "" when absent, else the owning plugin; generation is that entry's.
        string FindEntry(Json::Value@ list, string &out entryGeneration) {
            entryGeneration = "";
            if (list is null || !list.HasKey("output") || !list["output"].HasKey("packs")) return "";
            auto packs = list["output"]["packs"];
            for (uint i = 0; i < packs.Length; i++) {
                auto p = packs[int(i)];
                if (!p.HasKey("id") || string(p["id"]) != kPackId) continue;
                if (p.HasKey("generation")) entryGeneration = string(p["generation"]);
                return p.HasKey("plugin") ? string(p["plugin"]) : "?";
            }
            return "";
        }

        bool Success(Json::Value@ r) {
            return r !is null && r.HasKey("success") && bool(r["success"]);
        }

        string Code(Json::Value@ r) {
            return r !is null && r.HasKey("code") ? string(r["code"]) : r is null ? "no_reply" : "unknown";
        }

        void Adopt(Json::Value@ r) {
            registered = true;
            collision = "";
            lastError = "";
            generation = r.HasKey("output") && r["output"].HasKey("generation") ? string(r["output"]["generation"]) : "";
        }

        // One registration attempt: register; on pack_already_registered, read ListToolPacks and replace
        // our own entry with its generation unchanged as a JSON string; on stale_generation read again
        // and decide again; on pack_busy wait for the next tick. Another owner is a collision. Returns
        // true when registered.
        bool Register(PackBridge@ bridge, const string &in selfId) {
            attempts++;
            auto empty = Json::Object();
            auto r = bridge.Register(empty);
            if (Success(r)) { Adopt(r); return true; }
            for (uint round = 0; round < 3; round++) {
                string code = Code(r);
                lastError = code;
                if (code == "pack_busy") return false;
                if (code != "pack_already_registered" && code != "stale_generation") {
                    warn("Draw3D: pack registration failed: " + code + (r !is null && r.HasKey("error") ? " (" + string(r["error"]) + ")" : ""));
                    return false;
                }
                string entryGeneration;
                string owner = FindEntry(bridge.List(), entryGeneration);
                auto options = Json::Object();
                if (owner.Length > 0 && owner != selfId) {
                    if (collision != owner) warn("Draw3D: pack id Draw3D is registered by '" + owner + "'; leaving it alone.");
                    collision = owner;
                    lastError = "collision";
                    return false;
                }
                if (owner == selfId) {
                    options["replace"] = true;
                    options["expectedGeneration"] = entryGeneration;
                }
                collision = "";
                @r = bridge.Register(options);
                if (Success(r)) { Adopt(r); return true; }
            }
            lastError = Code(r);
            return false;
        }

        // Once per second from Update: repairs a missing registration while this plugin stays loaded.
        void Reconcile(PackBridge@ bridge, const string &in selfId) {
            if (!bridge.BridgeEnabled()) {
                registered = false;
                return;
            }
            string entryGeneration;
            string owner = FindEntry(bridge.List(), entryGeneration);
            // Only our own generation counts: an entry under our id with another generation may belong to
            // an earlier script generation, so it is replaced.
            if (registered && owner == selfId && entryGeneration == generation) return;
            registered = false;
            // Another plugin owns the id: report it and look again next tick, without rebuilding the pack.
            if (owner.Length > 0 && owner != selfId) {
                if (collision != owner) warn("Draw3D: pack id Draw3D is registered by '" + owner + "'; leaving it alone.");
                collision = owner;
                lastError = "collision";
                return;
            }
            Register(bridge, selfId);
        }

        Json::Value@ StatusJson() {
            auto o = Json::Object();
            o["id"] = kPackId;
            o["registered"] = registered;
            if (generation.Length > 0) o["generation"] = generation;
            if (collision.Length > 0) o["collision"] = collision;
            if (lastError.Length > 0) o["lastError"] = lastError;
            return o;
        }
    }

    PackState g_pack;
    LivePackBridge g_packBridge;
    bool g_packStarted = false;
    uint64 g_lastReconcileMs = 0;

    // This pack's own plugin id, cached once from our own context (Main). Inside an export call
    // Meta::ExecutingPlugin() is the CALLER (tm-control-mcp PluginManager.as g_SelfPlugin), so never re-read it there.
    string g_selfId;

    void CacheSelfId() {
        auto self = Meta::ExecutingPlugin();
        g_selfId = self is null ? "" : self.ID;
    }

    // For this plugin's own callbacks only (Start/Stop/reconcile); exports read g_selfId and never fill it.
    string SelfId() {
        if (g_selfId.Length == 0) CacheSelfId();
        return g_selfId;
    }

    // MCP dispatch: owner mcp, through the single Api entry.
    Json::Value@ PackDispatch(const string &in name, Json::Value &in input) {
        // The same handle conversion as tm-control-mcp AsyncDispatchLocal.as (`@g_AsyncInputs[reqId] = @input`).
        Json::Value@ handle = @input;
        return Api::Call(kMcpOwner, name, handle);
    }

    // A failure here never stops the plugin: registration is left marked failed and the once-per-second
    // reconciliation retries it.
    void StartPack() {
        if (g_packStarted) return;
        g_packStarted = true;
        try {
            RefreshStatusCache();
            if (g_pack.Register(g_packBridge, SelfId())) print("Draw3D: registered pack Draw3D (generation " + g_pack.generation + ")");
        } catch {
            g_pack.registered = false;
            g_pack.lastError = "exception";
            warn("Draw3D: pack registration threw: " + getExceptionInfo() + "; retrying from reconciliation");
        }
    }

    // From Update: once per second, the pack registration and Status's cached fields.
    void ReconcilePack(uint64 nowMs) {
        if (!g_packStarted || nowMs - g_lastReconcileMs < 1000) return;
        g_lastReconcileMs = nowMs;
        try {
            RefreshStatusCache();
            g_pack.Reconcile(g_packBridge, SelfId());
        } catch {
            g_pack.lastError = "exception";
            warn("Draw3D: pack reconciliation failed: " + getExceptionInfo()); // retried in a second
        }
    }

    void StopPack() {
        if (!g_packStarted) return;
        g_packStarted = false;
        g_pack.registered = false;
        g_packBridge.Unregister(SelfId());
    }
}
