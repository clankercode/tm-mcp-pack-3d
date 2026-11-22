namespace Draw3D {
    // Path points by reference (design: docs/superpowers/specs/2026-11-23-path-points-ref-design.md).
    // A path names a JSON file under Openplanet's PluginStorage folder and a JSON pointer to its points array.
    // The file is read once, while the request is validated, and the points are copied into the object.

    const int64 kMaxPointsFileBytes = 4 * 1024 * 1024;

    // Where pointsRef files come from. Live: the PluginStorage folder. Tests swap in an in-memory source.
    class PointsSource {
        int64 Size(const string &in file) { return -1; }        // -1: missing or unreadable
        bool Read(const string &in file, string &out text) { text = ""; return false; }
        string Folder() { return ""; }                          // the folder file names are relative to, '/'-separated
    }

    class StoragePoints : PointsSource {
        string Folder() override {
            // The parent of this plugin's own storage folder; FromStorageFolder creates its folder if missing.
            string own = IO::FromStorageFolder("").Replace("\\", "/");
            if (own.EndsWith("/")) own = own.SubStr(0, own.Length - 1);
            int slash = own.LastIndexOf("/");
            return slash < 0 ? own + "/" : own.SubStr(0, uint(slash) + 1);
        }
        int64 Size(const string &in file) override {
            string abs = Folder() + file;
            if (!IO::FileExists(abs)) return -1;
            try {
                IO::File f(abs, IO::FileMode::Read);
                int64 n = int64(f.Size());
                f.Close();
                return n;
            } catch {
                return -1; // unreadable (locked)
            }
        }
        bool Read(const string &in file, string &out text) override {
            text = "";
            try {
                IO::File f(Folder() + file, IO::FileMode::Read);
                text = f.ReadToEnd();
                f.Close();
                return true;
            } catch {
                return false; // unreadable (locked, or removed since Size)
            }
        }
    }

    PointsSource@ g_pointsSource = StoragePoints();

    // Windows device names: opening "nul.json" or "con.json" reaches the device, not a file (live 2026-11-23:
    // nul.json "exists" and reads empty). Matched on the part before the first '.', case-insensitively.
    const array<string> kReservedNames = {"con", "prn", "aux", "nul", "com1", "com2", "com3", "com4", "com5", "com6",
        "com7", "com8", "com9", "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9", "conin$", "conout$"};

    // A PluginStorage-relative file name: '/'-separated segments of [A-Za-z0-9_.-], no '.'/'..' segment, no
    // segment ending in '.', no device name, ending in .json. Anything else (absolute, drive letters,
    // backslashes, empty segments) is refused.
    bool ValidPointsFile(const string &in file) {
        if (file.Length == 0 || file.Length > 256 || !file.EndsWith(".json")) return false;
        auto parts = file.Split("/");
        for (uint i = 0; i < parts.Length; i++) {
            string s = parts[i];
            if (s.Length == 0 || s == "." || s == ".." || s.EndsWith(".")) return false;
            int dot = s.IndexOf(".");
            string stem = (dot < 0 ? s : s.SubStr(0, dot)).ToLower();
            if (kReservedNames.Find(stem) >= 0) return false;
            for (int k = 0; k < s.Length; k++) {
                uint8 ch = s[k];
                bool ok = (ch >= 0x30 && ch <= 0x39) || (ch >= 0x41 && ch <= 0x5A) || (ch >= 0x61 && ch <= 0x7A)
                    || ch == 0x5F || ch == 0x2E || ch == 0x2D;
                if (!ok) return false;
            }
        }
        return true;
    }

    // RFC 6901: "" is the whole document; otherwise "/"-separated tokens with ~1 -> '/' and ~0 -> '~'.
    // Returns null when the pointer is malformed or misses.
    Json::Value@ JsonPointer(Json::Value@ doc, const string &in ptr) {
        if (ptr.Length == 0) return doc;
        if (!ptr.StartsWith("/")) return null;
        auto tokens = ptr.SubStr(1).Split("/");
        Json::Value@ cur = doc;
        for (uint i = 0; i < tokens.Length; i++) {
            string t = tokens[i].Replace("~1", "/").Replace("~0", "~");
            auto type = cur.GetType();
            if (type == Json::Type::Object) {
                if (!cur.HasKey(t)) return null;
                @cur = cur[t];
            } else if (type == Json::Type::Array) {
                if (t.Length == 0 || t.Length > 9 || (t.Length > 1 && t[0] == 0x30)) return null;
                uint idx = 0;
                for (int k = 0; k < t.Length; k++) {
                    if (t[k] < 0x30 || t[k] > 0x39) return null;
                    idx = idx * 10 + (t[k] - 0x30);
                }
                if (idx >= cur.Length) return null;
                @cur = cur[int(idx)];
            } else {
                return null;
            }
        }
        return cur;
    }

    // FNV-1a 32-bit over a string's bytes, as 8 lowercase hex digits.
    string Fnv1a(const string &in s) {
        uint h = 0x811C9DC5;
        for (int i = 0; i < s.Length; i++) {
            h ^= uint(s[i]);
            h *= 0x01000193;
        }
        return Text::Format("%08x", h);
    }

    // Reads 2..kMaxPathInputPoints [x,y,z] items into pts; errors name `at` and the item index.
    void ReadPathPoints(Json::Value@ points, array<vec3> &out pts, V@ v, const string &in at) {
        uint count = points.Length;
        if (count > kMaxPathInputPoints) {
            v.Fail("limit_points", at, "A path takes at most " + kMaxPathInputPoints + " points; got " + count + ".",
                "Split the path, or thin its points.");
            return;
        }
        if (count < 2) {
            v.Fail("bad_value", at, "A path needs at least 2 points.", "Use 2 to " + kMaxPathInputPoints + " points.");
            return;
        }
        pts.Resize(count);
        auto holder = Json::Object();
        for (uint i = 0; i < count && v.ok(); i++) {
            holder["p"] = points[int(i)];
            pts[i] = v.Vec3(holder, "p", "", true);
            if (!v.ok()) v.err.path = at + "[" + i + "]" + v.err.path.SubStr(1);
        }
    }

    // Resolves s.pointsRef into o.points (and the pointsLoaded receipt). `path` is the object's path.
    // Fills c.root["pointsRef"] with {file, at}.
    void LoadPointsRef(PathObj@ o, Json::Value@ s, V@ v, const string &in path, Canon@ c) {
        string at = JoinPath(path, "pointsRef");
        auto ref = s["pointsRef"];
        if (ref.GetType() != Json::Type::Object) {
            v.Fail("bad_value", at, "Expected an object.", "Use {\"file\": \"<plugin>/<name>.json\", \"at\": \"/json/pointer\"}.");
            return;
        }
        const array<string> keys = {"file", "at"};
        v.NoUnknownKeys(ref, keys, at);
        if (!v.ok()) return;
        string fileAt = JoinPath(at, "file");
        if (!ref.HasKey("file") || ref["file"].GetType() != Json::Type::String) {
            v.Fail("bad_value", fileAt, ref.HasKey("file") ? "Expected a string." : "Missing required field.",
                "Name a .json file relative to PluginStorage, e.g. \"tm-mcp-pack-presentations/car-paths/ch7e.json\".");
            return;
        }
        string file = string(ref["file"]);
        if (!ValidPointsFile(file)) {
            v.Fail("bad_value", fileAt, "Invalid file name.",
                "Use '/'-separated segments of letters, digits, '_', '.' or '-', relative to PluginStorage, ending in .json (no '..', no absolute path).");
            return;
        }
        string ptrAt = JoinPath(at, "at");
        string ptr = "";
        if (ref.HasKey("at")) {
            if (ref["at"].GetType() != Json::Type::String) {
                v.Fail("bad_value", ptrAt, "Expected a string.", "Use a JSON pointer such as \"/draw/0/points\", or \"\" for the root.");
                return;
            }
            ptr = string(ref["at"]);
        }
        auto src = g_pointsSource;
        int64 size = src.Size(file);
        if (size < 0) {
            v.Fail("bad_reference", fileAt, "No readable file '" + file + "'.",
                "Put the file under " + src.Folder() + " (this game instance's PluginStorage).");
            return;
        }
        if (size > kMaxPointsFileBytes) {
            v.Fail("limit_file", fileAt, "The file is " + size + " bytes; the limit is " + kMaxPointsFileBytes + ".",
                "Write only the points the scene needs.");
            return;
        }
        string text;
        if (!src.Read(file, text)) {
            v.Fail("bad_reference", fileAt, "Could not read '" + file + "'.", "Check the file is not locked, under " + src.Folder() + ".");
            return;
        }
        // Re-checked after the read: the file may have grown between Size and Read.
        if (int64(text.Length) > kMaxPointsFileBytes) {
            v.Fail("limit_file", fileAt, "The file is " + text.Length + " bytes; the limit is " + kMaxPointsFileBytes + ".",
                "Write only the points the scene needs.");
            return;
        }
        Json::Value@ doc;
        try {
            @doc = Json::Parse(text);
        } catch {
            @doc = null;
        }
        if (doc is null || (doc.GetType() != Json::Type::Object && doc.GetType() != Json::Type::Array)) {
            v.Fail("bad_value", fileAt, "The file is not a JSON object or array.", "Write the file as JSON.");
            return;
        }
        auto points = JsonPointer(doc, ptr);
        if (points is null || points.GetType() != Json::Type::Array) {
            v.Fail("bad_value", ptrAt, points is null ? "The pointer '" + ptr + "' does not name a value in the file."
                : "The pointer '" + ptr + "' names a value that is not an array.",
                "Point at the points array, e.g. \"/draw/0/points\" for car_path.py output, or \"\" when the file is the array.");
            return;
        }
        ReadPathPoints(points, o.points, v, ptrAt);
        if (!v.ok()) return;
        string bytes = Json::Write(points);
        o.pointsFile = file;
        o.pointsAt = ptr;
        o.pointsCount = o.points.Length;
        o.pointsBytes = uint(bytes.Length);
        o.pointsDigest = Fnv1a(bytes);
        auto cr = Json::Object();
        cr["file"] = file;
        c.Fill(cr, ref, "at", Json::Value(""), "pointsRef");
        c.root["pointsRef"] = cr;
    }

    // Inspect / GetScene receipt: which file was drawn, as sent, plus a digest of the points read.
    Json::Value@ PointsLoadedJson(PathObj@ o) {
        auto j = Json::Object();
        j["count"] = int(o.pointsCount);
        j["bytes"] = int(o.pointsBytes);
        j["fnv1a"] = o.pointsDigest;
        return j;
    }
}
