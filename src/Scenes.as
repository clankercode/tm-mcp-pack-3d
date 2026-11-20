namespace Draw3D {
    // Process-wide draw-order counter (spec 04 § Scenes), shared by every store.
    uint64 g_sceneSeq = 0;

    class Scene {
        string name;
        string owner;
        uint revision = 1;
        string layer = ""; // "world" | "overlay"; no default (spec 04 § Scenes), set by Create/SetLayer
        array<Obj@> objects;
        dictionary byId;
        Clock clock;
        uint64 createdSeq = 0;
        float ttlSec = 600;
        double expiresAtMs = 0;
        string scope = "map";
        bool visible = true;
        string motion = "normal";
        float fade = 0.2f;
        uint epoch = 0;
        bool demo = false;

        // A detached candidate. Objects are never changed after normalisation, so their handles
        // are shared; the list, the index and every scene field are copies.
        Scene@ Copy() {
            auto s = Scene();
            s.name = name;
            s.owner = owner;
            s.revision = revision;
            s.layer = layer;
            s.objects = objects;
            s.clock = clock; // the whole clock, so a new Clock field cannot be left behind
            s.createdSeq = createdSeq;
            s.ttlSec = ttlSec;
            s.expiresAtMs = expiresAtMs;
            s.scope = scope;
            s.visible = visible;
            s.motion = motion;
            s.fade = fade;
            s.epoch = epoch;
            s.demo = demo;
            s.Reindex();
            return s;
        }

        // byId maps each id to its Obj handle: cast<Obj>(byId[id]).
        void Reindex() {
            byId.DeleteAll();
            for (uint i = 0; i < objects.Length; i++) @byId[objects[i].id] = objects[i];
        }

        int IndexOf(const string &in id) {
            if (!byId.Exists(id)) return -1;
            for (uint i = 0; i < objects.Length; i++) {
                if (objects[i].id == id) return int(i);
            }
            return -1;
        }

        Obj@ Find(const string &in id) {
            if (!byId.Exists(id)) return null;
            return cast<Obj>(byId[id]);
        }

        void Put(Obj@ o) {
            int i = IndexOf(o.id);
            if (i >= 0) @objects[i] = o;
            else objects.InsertLast(o);
            @byId[o.id] = o;
        }

        // Horizon (spec 04 § Playback), defined in Clock.as.
        double Horizon() { return SceneHorizon(this); }
    }

    class StoreErr {
        string code;
        string path;
        string msg;
        string hint;
        StoreErr(const string &in code, const string &in path, const string &in msg, const string &in hint) {
            this.code = code;
            this.path = path;
            this.msg = msg;
            this.hint = hint;
        }
    }

    // Where each object was written or removed within one request, for error paths.
    class TxPaths {
        dictionary written; // id -> request path of the object as sent ("ops[1].set", "objects[0]")
        dictionary removed; // id -> request path of the op that removed it ("ops[0].id")
        string fallback;    // request key for errors no single op caused

        TxPaths(const string &in fallback) { this.fallback = fallback; }

        string Written(const string &in id) {
            string p;
            if (!written.Get(id, p)) return "";
            return p;
        }

        void Write(const string &in id, const string &in path) {
            written.Set(id, path);
            removed.Delete(id);
        }

        void Remove(const string &in id, const string &in path) {
            written.Delete(id);
            removed.Set(id, path);
        }
    }

    // The id an object refers to (follow.path or anchor.object), with its field and anchor `at`.
    string RefTarget(Obj@ o, string &out field, string &out at) {
        field = "";
        at = "";
        auto sphere = cast<SphereObj>(o);
        if (sphere !is null && sphere.follow !is null) {
            field = "follow.path";
            return sphere.follow.path;
        }
        Anchor@ a = null;
        if (sphere !is null) @a = sphere.anchor;
        auto ring = cast<RingObj>(o);
        if (ring !is null) @a = ring.anchor;
        auto callout = cast<CalloutObj>(o);
        if (callout !is null) @a = callout.anchor;
        if (a is null || a.type != "object") return "";
        field = "anchor.object";
        at = a.at;
        return a.object;
    }

    const array<string> kScopes = {"map", "session"};
    const array<string> kMotions = {"normal", "reduced"};
    const array<string> kLayers = {"world", "overlay"};
    // spec 04 § Scenes layer_required hint, verbatim.
    const string kLayerHint = "layer is required: \"world\" (hidden behind the game's world; native only) or \"overlay\" (always on top; every mode)";
    const uint kMaxRefLinks = 4;
    const float kWarnSpanM = 5000; // write warnings: a box wider, or path points further apart, than 5 km

    class SceneStore {
        array<Scene@> scenes; // in createdSeq order
        uint expired = 0;     // scenes ended by TTL, for Status
        uint epoch = 0;
        double nowMs = 0;     // real time of the last Tick or SetNow
        bool hasNow = false;  // until real time is known, TTLs start at the first Tick

        // ---- Lookup ---------------------------------------------------------------------------

        int IndexOf(const string &in owner, const string &in name) {
            for (uint i = 0; i < scenes.Length; i++) {
                if (scenes[i].owner == owner && scenes[i].name == name) return int(i);
            }
            return -1;
        }

        uint OwnerCount(const string &in owner) {
            uint n = 0;
            for (uint i = 0; i < scenes.Length; i++) {
                if (scenes[i].owner == owner) n++;
            }
            return n;
        }

        uint TotalObjects() {
            uint n = 0;
            for (uint i = 0; i < scenes.Length; i++) n += scenes[i].objects.Length;
            return n;
        }

        // ---- Request helpers ------------------------------------------------------------------

        Json::Value@ Fail(V@ v) {
            return Err(v.err.code, v.err.msg, v.err.path, v.err.hint);
        }

        Json::Value@ Fail(StoreErr@ e) {
            return Err(e.code, e.msg, e.path, e.hint);
        }

        // Object root, known top-level keys and the request-format version.
        V@ Begin(Json::Value@ input, const array<string> &in keys) {
            auto v = V(input);
            v.NoUnknownKeys(input, keys, "");
            if (v.ok() && input.HasKey("schema")) {
                // Published as a JSON number, so a fraction reaches the pack: bad_value. Any whole
                // version but this pack's is bad_request (spec 05 § Common input fields; R77: schema 2).
                auto schema = input["schema"];
                double d = schema.GetType() == Json::Type::Number ? double(schema) : 0.5;
                if (d != double(int64(d)))
                    v.Fail("bad_value", "schema", "Expected a whole number.", "This pack supports schema 2.");
                else if (d != 2)
                    v.Fail("bad_request", "schema", "Unsupported request format version.",
                        "schema 2: CreateScene needs layer; see consumer-migration-r77.md");
            }
            return v;
        }

        string SceneName(V@ v, Json::Value@ input) {
            if (!v.ok()) return "";
            if (!input.HasKey("scene")) {
                v.Fail("bad_request", "scene", "Missing required field.", "Supply the scene name.");
                return "";
            }
            return v.Id(input, "scene", "");
        }

        // Scene names resolve only inside the caller's namespace (spec 04 § Scenes).
        Scene@ Lookup(V@ v, const string &in owner, const string &in name) {
            if (!v.ok()) return null;
            int i = IndexOf(owner, name);
            if (i >= 0) return scenes[i];
            v.Fail("no_such_scene", "scene", "No scene named '" + name + "'.",
                "Check ListScenes. Scenes end on CloseScene, TTL expiry, or a map change for scope \"map\".");
            return null;
        }

        // Returns a revision_conflict response for a stale expectRevision, or null.
        Json::Value@ CheckRevision(V@ v, Json::Value@ input, Scene@ s) {
            if (!v.ok() || !input.HasKey("expectRevision")) return null;
            auto value = input["expectRevision"];
            double d = -1.0;
            if (value.GetType() == Json::Type::Number) d = double(value);
            if (!(d >= 0 && d <= 4294967295.0) || d != double(uint(d))) {
                v.Fail("bad_value", "expectRevision", "Expected a whole number.", "Use the revision returned by the last write.");
                return null;
            }
            if (uint(d) == s.revision) return null;
            auto r = Err("revision_conflict", "The scene is at revision " + s.revision + ", not " + uint(d) + ".",
                "expectRevision", "Read the scene again with GetScene, then retry with its revision.");
            r["currentRevision"] = int(s.revision);
            return r;
        }

        // ttlSec is 0 (until closed) or 1–86400.
        float Ttl(V@ v, Json::Value@ obj, float def, const string &in path) {
            float ttl = v.Num(obj, "ttlSec", def, 0, 86400, path);
            if (v.ok() && ttl > 0 && ttl < 1)
                v.Fail("bad_value", path.Length == 0 ? "ttlSec" : path + ".ttlSec", "ttlSec is 0 (until closed) or 1–86400.",
                    "Use 0 to keep the scene until it is closed.");
            return ttl;
        }

        float DefaultTtl() {
            float t = DefaultTtlSec;
            return t == 0 || (t >= 1 && t <= 86400) ? t : 600;
        }

        // expiresAtMs is 0 for "until closed", and -1 while waiting for the first real time.
        void SetTtl(Scene@ s, float ttl) {
            s.ttlSec = ttl;
            s.expiresAtMs = ttl <= 0 ? 0.0 : hasNow ? nowMs + double(ttl) * 1000.0 : -1.0;
        }

        // ---- References and budgets -----------------------------------------------------------

        // Checks every reference in the candidate (spec 04 § References), every object, in two passes. Pass 1
        // walks the chains that start at objects written by this request, so most errors are reported where
        // the request made them. It is not enough on its own: writing an object can lengthen a chain that
        // starts at an unwritten object further up (r5 → s4 → ... → the written s0), so pass 2 walks the
        // rest, and CheckReference then reports the path of the first written object on that chain.
        StoreErr@ CheckReferences(Scene@ s, TxPaths@ tx) {
            for (uint pass = 0; pass < 2; pass++) {
                for (uint i = 0; i < s.objects.Length; i++) {
                    auto o = s.objects[i];
                    if ((tx.Written(o.id).Length > 0) != (pass == 0)) continue;
                    auto e = CheckReference(s, o, tx);
                    if (e !is null) return e;
                }
            }
            return null;
        }

        StoreErr@ CheckReference(Scene@ s, Obj@ o, TxPaths@ tx) {
            string field, at;
            string target = RefTarget(o, field, at);
            if (target.Length == 0) return null;
            string base = tx.Written(o.id);
            string refPath = base.Length > 0 ? base + "." + field : tx.fallback;

            auto t = s.Find(target);
            if (t is null) {
                string removedAt;
                if (base.Length == 0 && tx.removed.Get(target, removedAt)) refPath = removedAt;
                return StoreErr("bad_reference", refPath, "'" + o.id + "' refers to '" + target + "', which is not in the scene.",
                    "Remove or retarget '" + o.id + "' in the same request, or point it at an existing object.");
            }

            // A target of the wrong kind is reported where the mismatch was made.
            string tBase = tx.Written(target);
            string kindPath = base.Length > 0 ? base + "." + (field == "follow.path" ? field : "anchor.at")
                : tBase.Length > 0 ? tBase + ".kind" : tx.fallback;
            if (field == "follow.path" && t.kind != "path")
                return StoreErr("bad_reference", kindPath, "follow.path must name a path; '" + target + "' is a " + t.kind + ".",
                    "Point follow.path at a path object.");
            if (at == "top" && t.kind != "box")
                return StoreErr("bad_reference", kindPath, "at \"top\" needs a box target; '" + target + "' is a " + t.kind + ".",
                    "Use at \"center\", or anchor to a box.");
            if ((at == "start" || at == "end" || at == "t") && t.kind != "path")
                return StoreErr("bad_reference", kindPath, "This anchor position needs a path target; '" + target + "' is a " + t.kind + ".",
                    "Use at \"center\", or anchor to a path.");

            // Follow the chain (follow.path counts as a link): at most 4 links, never a loop.
            array<string> seen = {o.id};
            string via = refPath;
            Obj@ cur = o;
            for (uint links = 0; cur !is null; links++) {
                string f2, at2;
                string next = RefTarget(cur, f2, at2);
                if (next.Length == 0) break;
                if (base.Length == 0 && via == tx.fallback && tx.Written(cur.id).Length > 0) via = tx.Written(cur.id) + "." + f2;
                if (seen.Find(next) >= 0)
                    return StoreErr("bad_reference", via, "The references from '" + o.id + "' loop back on themselves.",
                        "Break the cycle by anchoring one object to a point or to an object without an anchor.");
                if (links + 1 > kMaxRefLinks)
                    return StoreErr("bad_reference", via, "The reference chain from '" + o.id + "' is longer than " + kMaxRefLinks + " links.",
                        "Anchor to an object nearer the start of the chain.");
                seen.InsertLast(next);
                @cur = s.Find(next);
            }
            return null;
        }

        // Budgets against the candidate (spec 04 § Transactions step 2).
        StoreErr@ CheckObjectBudget(Scene@ candidate, const string &in path) {
            if (candidate.objects.Length > kMaxObjectsPerScene)
                return StoreErr("limit_objects", path, "A scene holds at most " + kMaxObjectsPerScene + " objects; this one would hold "
                    + candidate.objects.Length + ".", "Split the objects over several scenes.");
            uint others = 0;
            for (uint i = 0; i < scenes.Length; i++) {
                if (scenes[i].owner != candidate.owner || scenes[i].name != candidate.name) others += scenes[i].objects.Length;
            }
            if (others + candidate.objects.Length > kMaxObjectsTotal)
                return StoreErr("limit_objects", path, "All scenes together hold at most " + kMaxObjectsTotal + " objects.",
                    "Close scenes you no longer need.");
            return null;
        }

        // Publishes a candidate in one assignment (spec 04 § Transactions step 4).
        void Commit(Scene@ candidate) {
            int i = IndexOf(candidate.owner, candidate.name);
            if (i >= 0) @scenes[i] = candidate;
            else scenes.InsertLast(candidate);
        }

        Json::Value@ WriteOutput(Scene@ s, bool withOwner, TxPaths@ tx) {
            auto o = Json::Object();
            o["scene"] = s.name;
            if (withOwner) o["owner"] = s.owner;
            o["revision"] = int(s.revision);
            o["layer"] = s.layer;
            o["objectCount"] = int(s.objects.Length);
            o["motion"] = s.motion;
            o["render"] = RenderState();
            auto warnings = Json::Array();
            if (s.ttlSec == 0 && s.owner == "mcp")
                warnings.Add(Json::Value("ttlSec 0: MCP scene '" + s.name + "' has no TTL and stays until CloseScene."));
            // Accepted is not rendered: a world scene that cannot draw now says so (spec 05 § CreateScene).
            if (s.layer == "world") {
                string reason = WorldReasonText();
                if (reason.Length > 0)
                    warnings.Add(Json::Value("world layer unavailable (" + reason
                        + "): this scene is skipped until it is available, or use layer \"overlay\""));
            }
            for (uint i = 0; i < s.objects.Length; i++) {
                if (tx.Written(s.objects[i].id).Length == 0) continue;
                auto b = cast<BoxObj>(s.objects[i]);
                if (b !is null && Math::Max(b.size.x, Math::Max(b.size.y, b.size.z)) > kWarnSpanM)
                    warnings.Add(Json::Value("box '" + b.id + "' is more than 5 km across."));
                auto p = cast<PathObj>(s.objects[i]);
                if (p is null) continue;
                for (uint k = 1; k < p.points.Length; k++) {
                    if ((p.points[k] - p.points[k - 1]).LengthSquared() <= kWarnSpanM * kWarnSpanM) continue;
                    warnings.Add(Json::Value("path '" + p.id + "' has points more than 5 km apart."));
                    break;
                }
            }
            o["warnings"] = warnings;
            return o;
        }

        // ---- CreateScene ----------------------------------------------------------------------

        Json::Value@ Create(const string &in owner, Json::Value@ input) {
            if (input is null) @input = Json::Object();
            if (!RequestFits(input)) return RequestTooLarge(input);
            const array<string> keys = {"scene", "layer", "objects", "replace", "ttlSec", "scope", "startPaused", "motion",
                "fade", "visible", "schema"};
            auto v = Begin(input, keys);
            auto s = Scene();
            s.name = SceneName(v, input);
            s.owner = owner;
            // The layer has no default (spec 04 § Scenes): a missing one is layer_required, before anything
            // else about the scene is decided.
            if (v.ok() && !input.HasKey("layer"))
                v.Fail("layer_required", "layer", "Missing required field.", kLayerHint);
            s.layer = v.Enum(input, "layer", kLayers, "", "");
            bool replace = v.Bool(input, "replace", false, "");
            float ttl = Ttl(v, input, DefaultTtl(), "");
            s.scope = v.Enum(input, "scope", kScopes, "map", "");
            bool paused = v.Bool(input, "startPaused", false, "");
            s.motion = v.Enum(input, "motion", kMotions, ReduceMotion ? "reduced" : "normal", "");
            s.fade = v.Num(input, "fade", 0.2f, 0, 2, "");
            s.visible = v.Bool(input, "visible", true, "");
            if (v.ok() && input.HasKey("objects") && input["objects"].GetType() != Json::Type::Array)
                v.Fail("bad_value", "objects", "Expected an array.", "Use an array of objects.");
            if (!v.ok()) return Fail(v);

            int existing = IndexOf(owner, s.name);
            if (existing >= 0 && !replace)
                return Err("scene_exists", "A scene named '" + s.name + "' already exists.", "scene",
                    "Pass replace:true to replace it, or edit it with ApplyScene.");
            if (existing < 0 && OwnerCount(owner) >= kMaxScenesPerOwner)
                return Err("limit_scenes", "An owner can have at most " + kMaxScenesPerOwner + " scenes.", "scene",
                    "Close scenes you no longer need.");
            if (existing < 0 && scenes.Length >= kMaxScenesTotal)
                return Err("limit_scenes", "At most " + kMaxScenesTotal + " scenes can exist at once.", "scene",
                    "Close scenes you no longer need.");

            auto tx = TxPaths("objects");
            if (input.HasKey("objects")) {
                auto objects = input["objects"];
                if (objects.Length > kMaxObjectsPerScene)
                    return Err("limit_objects", "A scene holds at most " + kMaxObjectsPerScene + " objects; got " + objects.Length + ".",
                        "objects", "Split the objects over several scenes.");
                for (uint i = 0; i < objects.Length; i++) {
                    string at = "objects[" + i + "]";
                    auto o = NormalizeObject(objects[int(i)], v, at);
                    if (o is null) return Fail(v);
                    if (s.IndexOf(o.id) >= 0)
                        return Err("duplicate_id", "Two objects have the id '" + o.id + "'.", at + ".id", "Give every object a unique id.");
                    s.Put(o);
                    tx.Write(o.id, at);
                }
            }
            auto e = CheckReferences(s, tx);
            if (e is null) @e = CheckObjectBudget(s, "objects");
            if (e !is null) return Fail(e);

            // A replace continues the revision sequence, so a stale expectRevision never matches.
            s.revision = existing >= 0 ? scenes[existing].revision + 1 : 1;
            s.clock.state = paused ? "paused" : "playing";
            s.epoch = epoch;
            s.createdSeq = ++g_sceneSeq;
            SetTtl(s, ttl);
            if (existing >= 0) scenes.RemoveAt(uint(existing));
            scenes.InsertLast(s);
            return Ok(WriteOutput(s, true, tx));
        }

        // ---- ApplyScene -----------------------------------------------------------------------

        Json::Value@ Apply(const string &in owner, Json::Value@ input) {
            if (input is null) @input = Json::Object();
            if (!RequestFits(input)) return RequestTooLarge(input);
            const array<string> keys = {"scene", "expectRevision", "ops", "set", "schema"};
            auto v = Begin(input, keys);
            auto current = Lookup(v, owner, SceneName(v, input));
            auto conflict = CheckRevision(v, input, current);
            if (!v.ok()) return Fail(v);
            if (conflict !is null) return conflict;

            auto c = current.Copy();
            auto tx = TxPaths("ops");
            if (input.HasKey("ops")) {
                auto ops = input["ops"];
                if (ops.GetType() != Json::Type::Array) return Err("bad_value", "Expected an array.", "ops", "Use an array of operations.");
                if (ops.Length > kMaxOpsPerRequest)
                    return Err("bad_value", "At most " + kMaxOpsPerRequest + " operations per request; got " + ops.Length + ".",
                        "ops", "Split the operations over several requests.");
                for (uint i = 0; i < ops.Length; i++) {
                    auto r = ApplyOp(c, ops[int(i)], "ops[" + i + "]", v, tx);
                    if (r !is null) return r;
                }
            }

            float ttl = c.ttlSec;
            bool ttlSet = false;
            if (input.HasKey("set")) {
                auto fields = input["set"];
                if (fields.GetType() != Json::Type::Object)
                    return Err("bad_value", "Expected an object.", "set", "Use {ttlSec, visible, motion, fade, scope}.");
                const array<string> setKeys = {"ttlSec", "visible", "motion", "fade", "scope"};
                // R77: changing a layer is always a call whose name says so (spec 05 § ApplyScene).
                if (v.ok() && fields.HasKey("layer"))
                    v.Fail("bad_request", "set.layer", "Unknown key.", "use Draw3D.SetLayer");
                v.NoUnknownKeys(fields, setKeys, "set");
                ttlSet = v.ok() && fields.HasKey("ttlSec");
                ttl = Ttl(v, fields, c.ttlSec, "set");
                c.visible = v.Bool(fields, "visible", c.visible, "set");
                c.motion = v.Enum(fields, "motion", kMotions, c.motion, "set");
                c.fade = v.Num(fields, "fade", c.fade, 0, 2, "set");
                c.scope = v.Enum(fields, "scope", kScopes, c.scope, "set");
                if (!v.ok()) return Fail(v);
            }

            auto e = CheckReferences(c, tx);
            if (e is null) @e = CheckObjectBudget(c, "ops");
            if (e !is null) return Fail(e);

            if (ttlSet) SetTtl(c, ttl);
            // A scene moved to map scope belongs to the current map epoch from now on.
            if (c.scope == "map" && current.scope != "map") c.epoch = epoch;
            c.revision = current.revision + 1;
            // Carry the interned identity across revisions, using the original scene/id even
            // when an atomic transaction removes and puts the callout again.
            for (uint i = 0; i < c.objects.Length; i++) {
                auto next = cast<CalloutObj>(c.objects[i]);
                if (next is null) continue;
                auto prev = cast<CalloutObj>(current.Find(next.id));
                if (prev !is null && prev !is next) @next.animation = prev.animation;
            }
            Commit(c);
            return Ok(WriteOutput(c, false, tx));
        }

        // Applies one op to the candidate. References are checked once, at commit, so a request may
        // remove a target and retarget or remove its dependants in later ops.
        Json::Value@ ApplyOp(Scene@ c, Json::Value@ op, const string &in at, V@ v, TxPaths@ tx) {
            if (op.GetType() != Json::Type::Object)
                return Err("bad_value", "Expected an operation object.", at, "Use {op: put|patch|remove|removeWhere, ...}.");
            const array<string> kinds = {"put", "patch", "remove", "removeWhere"};
            if (!op.HasKey("op")) return Err("bad_value", "Missing required field.", at + ".op", "Use put, patch, remove or removeWhere.");
            string kind = v.Enum(op, "op", kinds, "", at);
            if (!v.ok()) return Fail(v);

            if (kind == "put") {
                const array<string> keys = {"op", "object"};
                v.NoUnknownKeys(op, keys, at);
                if (!v.ok()) return Fail(v);
                if (!op.HasKey("object")) return Err("bad_value", "Missing required field.", at + ".object", "Supply the object to put.");
                auto o = NormalizeObject(op["object"], v, at + ".object");
                if (o is null) return Fail(v);
                c.Put(o);
                tx.Write(o.id, at + ".object");
                return null;
            }

            if (kind == "patch") {
                const array<string> keys = {"op", "id", "set"};
                v.NoUnknownKeys(op, keys, at);
                string id = v.Id(op, "id", at);
                if (!v.ok()) return Fail(v);
                auto old = c.Find(id);
                if (old is null) return NoSuchObject(id, at + ".id");
                if (!op.HasKey("set") || op["set"].GetType() != Json::Type::Object)
                    return Err("bad_value", op.HasKey("set") ? "Expected an object." : "Missing required field.", at + ".set",
                        "Use {set: {\"dotted.path\": value}}.");
                // Dotted paths are set into the sparse input, which is then normalised in full.
                auto sparse = CloneJson(old.sparse);
                auto fields = op["set"];
                auto setKeys = fields.GetKeys();
                setKeys.SortAsc();
                for (uint k = 0; k < setKeys.Length; k++) {
                    string key = setKeys[k];
                    if (key == "kind" || key == "id")
                        return Err("bad_value", "A patch cannot change '" + key + "'.", at + ".set." + key,
                            key == "kind" ? "Put a new object to change its kind." : "Remove the object and put a new one.");
                    string problem = SetDotted(sparse, key, fields[key]);
                    if (problem.Length > 0)
                        return Err("bad_value", problem, at + ".set." + key, "Use dotted paths into object fields, e.g. \"follow.durationSec\".");
                }
                auto o = NormalizeObject(sparse, v, at + ".set");
                if (o is null) return Fail(v);
                c.Put(o);
                tx.Write(o.id, at + ".set");
                return null;
            }

            if (kind == "remove") {
                const array<string> keys = {"op", "id"};
                v.NoUnknownKeys(op, keys, at);
                string id = v.Id(op, "id", at);
                if (!v.ok()) return Fail(v);
                int i = c.IndexOf(id);
                if (i < 0) return NoSuchObject(id, at + ".id");
                c.objects.RemoveAt(uint(i));
                c.Reindex();
                tx.Remove(id, at + ".id");
                return null;
            }

            const array<string> keys = {"op", "kind"};
            v.NoUnknownKeys(op, keys, at);
            if (v.ok() && !op.HasKey("kind")) return Err("bad_value", "Missing required field.", at + ".kind", "Use an object kind.");
            string objectKind = v.Enum(op, "kind", kObjectKinds, "", at);
            if (!v.ok()) return Fail(v);
            for (int i = int(c.objects.Length) - 1; i >= 0; i--) {
                if (c.objects[i].kind != objectKind) continue;
                tx.Remove(c.objects[i].id, at + ".kind");
                c.objects.RemoveAt(uint(i));
            }
            c.Reindex();
            return null;
        }

        Json::Value@ NoSuchObject(const string &in id, const string &in path) {
            return Err("no_such_object", "No object with id '" + id + "' in the scene.", path, "Check GetScene for the current ids.");
        }

        // Sets a dotted path inside `obj`. A null value removes the field, so its default applies again.
        string SetDotted(Json::Value@ obj, const string &in dotted, Json::Value@ value) {
            auto parts = dotted.Split(".");
            bool remove = value.GetType() == Json::Type::Null;
            Json::Value@ cur = obj;
            for (uint i = 0; i < parts.Length; i++) {
                if (parts[i].Length == 0) return "Empty segment in the field path.";
                if (i + 1 == parts.Length) break;
                if (cur.HasKey(parts[i]) && cur[parts[i]].GetType() == Json::Type::Object) {
                    @cur = cur[parts[i]];
                    continue;
                }
                if (remove) return ""; // nothing to remove below a missing or non-object field
                // A missing field, or a boolean such as `dash: false`, becomes an object to set into.
                if (cur.HasKey(parts[i]) && cur[parts[i]].GetType() != Json::Type::Boolean)
                    return "'" + parts[i] + "' is not an object, so it has no field '" + parts[i + 1] + "'.";
                cur[parts[i]] = Json::Object();
                @cur = cur[parts[i]];
            }
            string last = parts[parts.Length - 1];
            if (remove) {
                if (cur.HasKey(last)) cur.Remove(last);
            } else {
                cur[last] = CloneJson(value);
            }
            return "";
        }

        // ---- SetLayer (R77, spec 05) ----------------------------------------------------------

        // Moves a scene to the world or overlay layer. It takes effect on the next publish tick, with no
        // fade, and bumps the revision even when the layer is unchanged; the clock, TTL and objects are
        // untouched.
        Json::Value@ SetLayer(const string &in owner, Json::Value@ input) {
            if (input is null) @input = Json::Object();
            if (!RequestFits(input)) return RequestTooLarge(input);
            const array<string> keys = {"scene", "layer", "expectRevision", "schema"};
            auto v = Begin(input, keys);
            auto current = Lookup(v, owner, SceneName(v, input));
            auto conflict = CheckRevision(v, input, current);
            if (!v.ok()) return Fail(v);
            if (conflict !is null) return conflict;
            if (!input.HasKey("layer"))
                v.Fail("layer_required", "layer", "Missing required field.", kLayerHint);
            string layer = v.Enum(input, "layer", kLayers, "", "");
            if (!v.ok()) return Fail(v);
            auto c = current.Copy();
            c.layer = layer;
            c.revision = current.revision + 1;
            Commit(c);
            return Ok(WriteOutput(c, false, TxPaths("")));
        }

        // ---- SetPlayback ----------------------------------------------------------------------

        Json::Value@ SetPlayback(const string &in owner, Json::Value@ input) {
            if (input is null) @input = Json::Object();
            if (!RequestFits(input)) return RequestTooLarge(input);
            const array<string> keys = {"scene", "expectRevision", "action", "t", "timeSec", "rate", "schema"};
            auto v = Begin(input, keys);
            string name = SceneName(v, input);
            if (v.ok() && !input.HasKey("action"))
                v.Fail("bad_request", "action", "Missing required field.", "Use play, pause, seek, rate or manual.");
            const array<string> actions = {"play", "pause", "seek", "rate", "manual"};
            string action = v.Enum(input, "action", actions, "", "");
            auto current = Lookup(v, owner, name);
            auto conflict = CheckRevision(v, input, current);
            if (!v.ok()) return Fail(v);
            if (conflict !is null) return conflict;

            bool hasT = input.HasKey("t"), hasTime = input.HasKey("timeSec"), hasRate = input.HasKey("rate");
            if (hasT && action != "seek") return Err("bad_value", "t only applies to seek.", "t", "Remove t, or use action seek.");
            if (hasTime && action != "seek" && action != "manual")
                return Err("bad_value", "timeSec only applies to seek and manual.", "timeSec", "Remove timeSec.");
            if (hasRate && action != "rate") return Err("bad_value", "rate only applies to action rate.", "rate", "Remove rate.");

            auto c = current.Copy();
            double horizon = c.Horizon();
            if (action == "play") {
                c.clock.state = "playing";
            } else if (action == "pause") {
                c.clock.state = "paused";
            } else if (action == "rate") {
                if (!hasRate) return Err("bad_value", "Missing required field.", "rate", "Use a rate from 0 to 8.");
                c.clock.rate = v.Num(input, "rate", 1, 0, 8, "");
            } else if (action == "manual") {
                if (!hasTime) return Err("bad_value", "Missing required field.", "timeSec", "Use the absolute scene time in seconds.");
                c.clock.state = "manual";
                c.clock.timeSec = SeekTime(v, input);
            } else {
                // seek changes the clock position only, never the state or the rate.
                if (hasT == hasTime)
                    return Err("bad_value", "seek takes exactly one of t or timeSec.", hasT ? "timeSec" : "t",
                        "Use t (0..1 of the horizon) or timeSec (seconds).");
                if (hasT) {
                    float t = v.Num(input, "t", 0, 0, 1, "");
                    if (v.ok() && !(horizon > 0))
                        return Err("bad_value", "The scene has no follow or reveal, so its horizon is 0.", "t", "Seek with timeSec instead.");
                    c.clock.timeSec = double(t) * horizon;
                } else {
                    c.clock.timeSec = SeekTime(v, input);
                }
            }
            if (!v.ok()) return Fail(v);
            c.revision = current.revision + 1;
            Commit(c);

            auto o = Json::Object();
            o["scene"] = c.name;
            o["revision"] = int(c.revision);
            o["state"] = c.clock.state;
            o["timeSec"] = c.clock.timeSec;
            o["rate"] = c.clock.rate;
            o["durationSec"] = horizon;
            o["motion"] = c.motion;
            o["render"] = RenderState();
            return Ok(o);
        }

        double SeekTime(V@ v, Json::Value@ input) {
            if (!v.ok()) return 0;
            auto value = input["timeSec"];
            if (value.GetType() == Json::Type::Number) {
                double t = double(value);
                if (t >= 0 && t <= 1e9) return t;
            }
            v.Fail("bad_value", "timeSec", "Expected a finite number of seconds, 0 or more.", "Use for example 2.4.");
            return 0;
        }

        // ---- Reads ----------------------------------------------------------------------------

        Json::Value@ TtlRemaining(Scene@ s) {
            if (s.ttlSec == 0) return Json::Value();
            if (s.expiresAtMs < 0) return Json::Value(double(s.ttlSec));
            double left = (s.expiresAtMs - nowMs) / 1000.0;
            return Json::Value(left > 0 ? left : 0.0);
        }

        Json::Value@ Get(const string &in owner, Json::Value@ input) {
            if (input is null) @input = Json::Object();
            if (!RequestFits(input)) return RequestTooLarge(input);
            const array<string> keys = {"scene", "schema"};
            auto v = Begin(input, keys);
            auto s = Lookup(v, owner, SceneName(v, input));
            if (!v.ok()) return Fail(v);

            auto o = Json::Object();
            o["scene"] = s.name;
            o["owner"] = s.owner;
            o["revision"] = int(s.revision);
            o["layer"] = s.layer;
            o["scope"] = s.scope;
            o["ttlRemainingSec"] = TtlRemaining(s);
            auto playback = Json::Object();
            playback["state"] = s.clock.state;
            playback["timeSec"] = s.clock.timeSec;
            playback["rate"] = s.clock.rate;
            playback["durationSec"] = s.Horizon();
            o["playback"] = playback;
            o["visible"] = s.visible;
            o["motion"] = s.motion;
            auto objects = Json::Array();
            auto defaultedById = Json::Object();
            for (uint i = 0; i < s.objects.Length; i++) {
                array<string> defaulted;
                objects.Add(CanonicalJson(s.objects[i], defaulted));
                auto list = Json::Array();
                for (uint d = 0; d < defaulted.Length; d++) list.Add(Json::Value(defaulted[d]));
                defaultedById[s.objects[i].id] = list;
            }
            o["objects"] = objects;
            o["defaultedById"] = defaultedById;
            return Ok(o);
        }

        Json::Value@ List(const string &in owner, Json::Value@ input) {
            if (input is null) @input = Json::Object();
            if (!RequestFits(input)) return RequestTooLarge(input);
            const array<string> keys = {"schema"};
            auto v = Begin(input, keys);
            if (!v.ok()) return Fail(v);
            auto list = Json::Array();
            for (uint i = 0; i < scenes.Length; i++) {
                auto s = scenes[i];
                if (s.owner != owner) continue;
                auto e = Json::Object();
                e["scene"] = s.name;
                e["revision"] = int(s.revision);
                e["layer"] = s.layer;
                e["objectCount"] = int(s.objects.Length);
                e["ttlRemainingSec"] = TtlRemaining(s);
                e["scope"] = s.scope;
                e["visible"] = s.visible;
                list.Add(e);
            }
            auto o = Json::Object();
            o["scenes"] = list;
            return Ok(o);
        }

        // ---- CloseScene -----------------------------------------------------------------------

        Json::Value@ Close(const string &in owner, Json::Value@ input) {
            if (input is null) @input = Json::Object();
            if (!RequestFits(input)) return RequestTooLarge(input);
            const array<string> keys = {"scene", "all", "expectRevision", "schema"};
            auto v = Begin(input, keys);
            bool all = v.Bool(input, "all", false, "");
            if (v.ok() && all && input.HasKey("scene"))
                v.Fail("bad_value", "all", "Use scene or all:true, not both.", "Remove one of them.");
            if (v.ok() && all && input.HasKey("expectRevision"))
                v.Fail("bad_value", "expectRevision", "expectRevision needs a single scene.", "Remove expectRevision, or close one scene.");
            string name = all ? "" : SceneName(v, input);
            if (!v.ok()) return Fail(v);

            auto closed = Json::Array();
            auto warnings = Json::Array();
            if (all) {
                for (uint i = 0; i < scenes.Length; i++) {
                    if (scenes[i].owner == owner) closed.Add(Json::Value(scenes[i].name));
                    if (scenes[i].owner == owner && this is g_store) FadeOut(scenes[i]);
                }
                DropOwner(owner);
            } else {
                int i = IndexOf(owner, name);
                if (i < 0) {
                    // Closing a missing scene succeeds, so cleanup can be repeated safely.
                    warnings.Add(Json::Value("no_such_scene"));
                } else {
                    auto conflict = CheckRevision(v, input, scenes[i]);
                    if (!v.ok()) return Fail(v);
                    if (conflict !is null) return conflict;
                    if (this is g_store) FadeOut(scenes[i]);
                    scenes.RemoveAt(uint(i));
                    closed.Add(Json::Value(name));
                }
            }
            auto o = Json::Object();
            o["closed"] = closed;
            o["warnings"] = warnings;
            o["render"] = RenderState();
            return Ok(o);
        }

        // ---- Lifetimes ------------------------------------------------------------------------

        // Records real time without advancing clocks, and ends every scene whose TTL has passed, so an expired
        // scene is unreachable from the moment real time says so (not only after the next Tick).
        void SetNow(double nowMs) {
            this.nowMs = nowMs;
            hasNow = true;
            Expire();
        }

        // The TTL sweep (spec 04 § Lifetimes). A TTL set before real time was known starts now.
        void Expire() {
            for (int i = int(scenes.Length) - 1; i >= 0; i--) {
                auto s = scenes[i];
                if (s.ttlSec > 0 && s.expiresAtMs < 0) s.expiresAtMs = nowMs + double(s.ttlSec) * 1000.0;
                if (s.ttlSec > 0 && nowMs >= s.expiresAtMs) {
                    scenes.RemoveAt(uint(i));
                    expired++;
                }
            }
        }

        // nowMs is real time and drives TTLs; deltaSec is the frame time in seconds and drives playback.
        void Tick(double nowMs, double deltaSec) {
            SetNow(nowMs);
            for (uint i = 0; i < scenes.Length; i++) scenes[i].clock.Advance(deltaSec);
        }

        // Owner loss (spec 04 § Lifetimes): every plugin:<id> scene whose plugin is no longer loaded and enabled
        // ends at once. `alive` answers for a plugin id; Draw3D uses Meta (OwnerPluginAlive).
        void DropLostOwners(OwnerAlive@ alive) {
            array<string> checked, lost;
            for (uint i = 0; i < scenes.Length; i++) {
                string owner = scenes[i].owner;
                if (!owner.StartsWith("plugin:") || checked.Find(owner) >= 0) continue;
                checked.InsertLast(owner);
                if (!alive(owner.SubStr(7))) lost.InsertLast(owner);
            }
            for (uint i = 0; i < lost.Length; i++) DropOwner(lost[i]);
        }

        void DropOwner(const string &in owner) {
            for (int i = int(scenes.Length) - 1; i >= 0; i--) {
                if (scenes[i].owner == owner) scenes.RemoveAt(uint(i));
            }
        }

        void ClearAll() {
            scenes.RemoveRange(0, scenes.Length);
        }

        // Ends every map-scoped scene from another epoch; session scenes survive (spec 04 § Lifetimes).
        void OnEpoch(uint epoch) {
            this.epoch = epoch;
            for (int i = int(scenes.Length) - 1; i >= 0; i--) {
                if (scenes[i].scope == "map" && scenes[i].epoch != epoch) scenes.RemoveAt(uint(i));
            }
        }

        // Visible scenes in draw order (createdSeq).
        array<Scene@> Visible() {
            array<Scene@> r;
            for (uint i = 0; i < scenes.Length; i++) {
                if (scenes[i].visible) r.InsertLast(scenes[i]);
            }
            return r;
        }

        // Scene counts per owner, for Status.
        Json::Value@ Counts() {
            auto o = Json::Object();
            for (uint i = 0; i < scenes.Length; i++) {
                string owner = scenes[i].owner;
                o[owner] = (o.HasKey(owner) ? int(o[owner]) : 0) + 1;
            }
            return o;
        }

        array<string> StatusWarnings() {
            array<string> r;
            for (uint i = 0; i < scenes.Length; i++) {
                if (scenes[i].owner == "mcp" && scenes[i].ttlSec == 0) r.InsertLast("mcp scene '" + scenes[i].name + "' has no TTL");
            }
            return r;
        }
    }

    SceneStore g_store;

    funcdef bool OwnerAlive(const string &in pluginId);

    bool OwnerPluginAlive(const string &in pluginId) {
        auto p = Meta::GetPluginFromID(pluginId);
        return p !is null && p.Enabled;
    }

    // At every call and once per second (spec 04 § Lifetimes: owner plugin disabled or unloaded).
    void ReconcileOwners() {
        g_store.DropLostOwners(OwnerPluginAlive);
    }

    uint64 g_lastOwnerCheckMs = 0;

    void ReconcileOwnersEverySecond(uint64 nowMs) {
        if (nowMs - g_lastOwnerCheckMs < 1000) return;
        g_lastOwnerCheckMs = nowMs;
        ReconcileOwners();
    }
}
