namespace Draw3D {
    // Typed scene objects. Every field is already defaulted; `sparse` is the caller's input, kept so
    // colour-paired defaults are derived again on every put and patch (spec 05 § Colour-paired defaults).
    abstract class Obj {
        string id;
        string kind;
        vec4 color;
        string colorName;
        float opacity = 1;
        bool visible = true;
        bool secondary;
        Json::Value@ sparse;
        // Canonical JSON (the sparse input with every default filled in) and the defaulted field paths.
        Json::Value@ canonical;
        array<string> defaulted;
    }

    class Anchor {
        string type;   // object | point | car
        string object;
        string at = "center"; // center | top | start | end | t
        float t;
        vec3 point;
        string car = "viewed";
        vec3 offset;
        string frame = "world";
    }

    class Dash {
        string kind = "dash";
        float onM = 2;
        float offM = 1.5f;
        float speedMps = 2;
    }

    class BoxObj : Obj {
        bool oriented;
        vec3 min, max;
        vec3 center, size;
        float yawDeg, pitchDeg, rollDeg;
        bool fill = true;
        float fillOpacity = 0.16f;
        bool outline = true;
        float outlineWidthPx = 2.5f;
        Dash@ outlineDash;
    }

    class RevealSpec {
        float durationSec;
        float delaySec;
        string from = "start";
    }

    class PathObj : Obj {
        array<vec3> points;
        // pointsRef receipt (PointsRef.as); empty/0 for inline points.
        string pointsFile;
        string pointsAt;
        uint pointsCount;
        uint pointsBytes;
        string pointsDigest;
        bool closed;
        string smooth = "none";
        string style = "screen";
        float widthPx = 4;
        bool halo = true;
        float haloWidthPx = 10;
        float haloOpacity = 0.3f;
        float diameterM = 0.6f;
        Dash@ dash;
        string startCap = "round";
        string endCap = "round";
        RevealSpec@ reveal;
        PathGeom@ geom;
        TessCache@ tessCache; // native tube frames for this immutable revision (Tessellate.as)
    }

    class FollowSpec {
        string path;
        bool bySpeed;
        float durationSec = 4;
        float speedMps;
        string loop = "loop";
        string ease = "linear";
        float startT;
        float delaySec;
    }

    class SphereObj : Obj {
        bool hasCenter;
        vec3 center;
        FollowSpec@ follow;
        Anchor@ anchor;
        float radiusM = 0.6f;
        float minRadiusPx = 4;
        float outlinePx = 2;
    }

    class RingObj : Obj {
        bool hasCenter;
        vec3 center;
        Anchor@ anchor;
        float radiusM = 2;
        vec3 normal = vec3(0, 1, 0);
        float widthPx = 3;
        bool pulse;
        float pulsePeriodSec = 1.2f;
        vec2 pulseScale = vec2(0.5f, 1.5f);
    }

    class CalloutObj : Obj {
        CalloutAnim@ animation = CalloutAnim(); // interned scene/object identity, shared by same-ID callout revisions
        CalloutMeasureCache@ renderCache; // text metrics belong only to this immutable object revision
        Anchor@ anchor;
        string text;
        array<string> lines;
        string target = "auto"; // auto | screen | offset
        vec2 targetScreen;
        vec2 targetOffsetPx;
        string offscreen = "hide";
        float maxDistanceM = 800;
        float sizePx = 22;
    }

    const array<string> kObjectKinds = {"box", "path", "sphere", "ring", "callout"};
    const array<string> kCommonKeys = {"id", "kind", "color", "opacity", "visible", "emphasis"};

    // A detached deep copy. Scalars are rebuilt directly rather than parsed as a document.
    Json::Value@ CloneJson(Json::Value@ value) {
        if (value is null) return null;
        auto type = value.GetType();
        if (type == Json::Type::Object || type == Json::Type::Array) return Json::Parse(Json::Write(value));
        if (type == Json::Type::String) return Json::Value(string(value));
        if (type == Json::Type::Number) return Json::Value(double(value));
        if (type == Json::Type::Boolean) return Json::Value(bool(value));
        return Json::Value();
    }

    string JoinPath(const string &in path, const string &in key) {
        return path.Length == 0 ? key : path + "." + key;
    }

    Json::Value@ JVec3(const vec3 &in p) {
        auto a = Json::Array();
        a.Add(Json::Value(p.x));
        a.Add(Json::Value(p.y));
        a.Add(Json::Value(p.z));
        return a;
    }

    Json::Value@ JVec2(const vec2 &in p) {
        auto a = Json::Array();
        a.Add(Json::Value(p.x));
        a.Add(Json::Value(p.y));
        return a;
    }

    // Builds the canonical JSON while each normaliser reads its sparse input. Fields the caller
    // omitted are filled in and their dotted paths recorded; explicit fields are copied as sent.
    class Canon {
        Json::Value@ root = Json::Object();
        array<string> defaulted;

        void Fill(Json::Value@ into, Json::Value@ from, const string &in key, Json::Value@ def, const string &in path) {
            if (from !is null && from.GetType() == Json::Type::Object && from.HasKey(key)) {
                into[key] = CloneJson(from[key]);
                return;
            }
            into[key] = def;
            defaulted.InsertLast(JoinPath(path, key));
        }
    }

    // Object-valued fields that are absent count as {} (or as their default when `false` is allowed).
    Json::Value@ SubObject(V@ v, Json::Value@ obj, const string &in key, const string &in path) {
        if (!v.ok() || !obj.HasKey(key)) return null;
        auto value = obj[key];
        if (value.GetType() == Json::Type::Object) return value;
        v.Fail("bad_value", JoinPath(path, key), "Expected an object.", "Use a JSON object for this field.");
        return null;
    }

    Obj@ NormalizeObject(Json::Value@ sparse, V@ v, const string &in path) {
        if (v is null || !v.ok()) return null;
        if (sparse is null || sparse.GetType() != Json::Type::Object) {
            v.Fail("bad_value", path, "Expected an object.", "Each object is a JSON object with id and kind.");
            return null;
        }
        string id = v.Id(sparse, "id", path);
        string kind = v.Enum(sparse, "kind", kObjectKinds, "", path);
        if (v.ok() && kind.Length == 0)
            v.Fail("bad_value", JoinPath(path, "kind"), "Missing required field.", "Use one of: " + Text::Join(kObjectKinds, ", ") + ".");
        if (!v.ok()) return null;

        Obj@ o;
        if (kind == "box") @o = BoxObj();
        else if (kind == "path") @o = PathObj();
        else if (kind == "sphere") @o = SphereObj();
        else if (kind == "ring") @o = RingObj();
        else @o = CalloutObj();
        o.id = id;
        o.kind = kind;
        @o.sparse = CloneJson(sparse);

        auto c = Canon();
        c.root["id"] = id;
        c.root["kind"] = kind;
        NormalizeCommon(o, sparse, v, path, c);
        if (kind == "box") NormalizeBox(cast<BoxObj>(o), sparse, v, path, c);
        else if (kind == "path") NormalizePath(cast<PathObj>(o), sparse, v, path, c);
        else if (kind == "sphere") NormalizeSphere(cast<SphereObj>(o), sparse, v, path, c);
        else if (kind == "ring") NormalizeRing(cast<RingObj>(o), sparse, v, path, c);
        else NormalizeCallout(cast<CalloutObj>(o), sparse, v, path, c);
        if (!v.ok()) return null;

        @o.canonical = c.root;
        o.defaulted = c.defaulted;
        return o;
    }

    void NormalizeCommon(Obj@ o, Json::Value@ s, V@ v, const string &in path, Canon@ c) {
        // R77: `visibility` is removed; occlusion is the scene's layer (spec 04 § Objects). The unknown-key
        // rejection names it, with a hint that says where the choice lives now.
        if (v.ok() && s.HasKey("visibility"))
            v.Fail("bad_request", JoinPath(path, "visibility"), "Unknown key.",
                "visibility is removed; occlusion is the scene's layer (\"world\" or \"overlay\", Draw3D.CreateScene / Draw3D.SetLayer).");
        string color = "accent";
        if (v.ok() && s.HasKey("color")) {
            if (s["color"].GetType() == Json::Type::String) color = string(s["color"]);
            else v.Fail("bad_value", JoinPath(path, "color"), "Expected a string.", "Use a named colour or #RRGGBB / #RRGGBBAA.");
        }
        bool parsed;
        o.color = ParseColor(color, parsed);
        if (v.ok() && !parsed)
            v.Fail("bad_value", JoinPath(path, "color"), "Unknown colour.",
                "Use accent, info, good, bad, focus, neutral, #RRGGBB or #RRGGBBAA.");
        o.colorName = ColorName(color);
        o.opacity = v.Num(s, "opacity", 1, 0, 1, path);
        o.visible = v.Bool(s, "visible", true, path);
        const array<string> emphasis = {"primary", "secondary"};
        o.secondary = v.Enum(s, "emphasis", emphasis, "primary", path) == "secondary";

        c.Fill(c.root, s, "color", Json::Value("accent"), "");
        c.Fill(c.root, s, "opacity", Json::Value(1), "");
        c.Fill(c.root, s, "visible", Json::Value(true), "");
        c.Fill(c.root, s, "emphasis", Json::Value("primary"), "");
    }

    // Colour-paired default width for path stroke, box outline and ring widths. Integer percentages
    // keep the double exact, so 0.6 × 3 is stored as 1.8 and not 1.7999999999999998.
    double PairedWidth(Obj@ o, double base) {
        int pct = o.colorName == "focus" ? 150 : o.colorName == "neutral" ? 60 : 100;
        return base * pct / 100.0;
    }

    // Colour-paired dash: `bad` defaults to a static dash.
    Json::Value@ PairedDashDefault(Obj@ o) {
        if (o.colorName != "bad") return Json::Value(false);
        auto d = Json::Object();
        d["kind"] = "dash";
        d["onM"] = 2;
        d["offM"] = 1.5;
        d["speedMps"] = 0;
        return d;
    }

    // Validates a dash value (object or false). Returns null for false and for a paired default of false.
    Dash@ NormalizeDash(Obj@ o, Json::Value@ parent, const string &in key, V@ v, const string &in path, Canon@ c,
                        Json::Value@ canonParent, const string &in canonPath, bool allowChevron) {
        if (!v.ok()) return null;
        string at = JoinPath(path, key);
        Json::Value@ value = null;
        if (parent !is null && parent.HasKey(key)) @value = parent[key];
        if (value is null) {
            auto def = PairedDashDefault(o);
            c.Fill(canonParent, null, key, def, canonPath);
            if (def.GetType() != Json::Type::Object) return null;
            auto d = Dash();
            d.speedMps = 0;
            return d;
        }
        if (value.GetType() == Json::Type::Boolean && !bool(value)) {
            canonParent[key] = false;
            return null;
        }
        if (value.GetType() != Json::Type::Object) {
            v.Fail("bad_value", at, "Expected a dash object or false.", "Use {kind, onM, offM, speedMps} or false.");
            return null;
        }
        const array<string> keys = {"kind", "onM", "offM", "speedMps"};
        v.NoUnknownKeys(value, keys, at);
        auto d = Dash();
        const array<string> kinds = {"dash", "chevron"};
        d.kind = v.Enum(value, "kind", kinds, "dash", at);
        if (v.ok() && d.kind == "chevron" && !allowChevron)
            v.Fail("bad_value", JoinPath(at, "kind"), "chevron dashes need a screen-style stroke.",
                "Use kind \"dash\" on tubes and box outlines, or stroke.style \"screen\".");
        d.onM = v.Num(value, "onM", 2, 0.05f, 100, at);
        d.offM = v.Num(value, "offM", 1.5f, 0.05f, 100, at);
        d.speedMps = v.Num(value, "speedMps", 2, -50, 50, at);
        auto cd = Json::Object();
        string cp = JoinPath(canonPath, key);
        c.Fill(cd, value, "kind", Json::Value("dash"), cp);
        c.Fill(cd, value, "onM", Json::Value(2), cp);
        c.Fill(cd, value, "offM", Json::Value(1.5), cp);
        c.Fill(cd, value, "speedMps", Json::Value(2), cp);
        canonParent[key] = cd;
        return d;
    }

    // `anchor`: {object, at?} | {point} | {car, offset?, frame?}.
    Anchor@ NormalizeAnchor(Json::Value@ s, V@ v, const string &in path, Canon@ c) {
        auto value = SubObject(v, s, "anchor", path);
        if (value is null) return null;
        string at = JoinPath(path, "anchor");
        auto a = Anchor();
        auto ca = Json::Object();
        int forms = (value.HasKey("object") ? 1 : 0) + (value.HasKey("point") ? 1 : 0) + (value.HasKey("car") ? 1 : 0);
        if (forms != 1) {
            v.Fail("bad_value", at, "An anchor needs exactly one of object, point or car.",
                "Use {object: id}, {point: [x,y,z]} or {car: \"viewed\"}.");
            return null;
        }
        if (value.HasKey("object")) {
            a.type = "object";
            const array<string> keys = {"object", "at"};
            v.NoUnknownKeys(value, keys, at);
            a.object = v.Id(value, "object", at);
            ca["object"] = a.object;
            if (v.ok() && value.HasKey("at")) {
                auto where = value["at"];
                if (where.GetType() == Json::Type::Object) {
                    const array<string> tkeys = {"t"};
                    v.NoUnknownKeys(where, tkeys, JoinPath(at, "at"));
                    if (v.ok() && !where.HasKey("t"))
                        v.Fail("bad_value", JoinPath(at, "at.t"), "Missing required field.", "Use {t: 0..1}.");
                    a.at = "t";
                    a.t = v.Num(where, "t", 0, 0, 1, JoinPath(at, "at"));
                } else {
                    const array<string> places = {"center", "top", "start", "end"};
                    a.at = v.Enum(value, "at", places, "center", at);
                }
            }
            c.Fill(ca, value, "at", Json::Value("center"), "anchor");
        } else if (value.HasKey("point")) {
            a.type = "point";
            const array<string> keys = {"point"};
            v.NoUnknownKeys(value, keys, at);
            a.point = v.Vec3(value, "point", at, true);
            if (!v.ok()) return null;
            ca["point"] = CloneJson(value["point"]);
        } else {
            a.type = "car";
            const array<string> keys = {"car", "offset", "frame"};
            v.NoUnknownKeys(value, keys, at);
            const array<string> cars = {"viewed"};
            a.car = v.Enum(value, "car", cars, "viewed", at);
            a.offset = v.Vec3(value, "offset", at, false);
            const array<string> frames = {"world", "car"};
            a.frame = v.Enum(value, "frame", frames, "world", at);
            ca["car"] = a.car;
            c.Fill(ca, value, "offset", JVec3(vec3()), "anchor");
            c.Fill(ca, value, "frame", Json::Value("world"), "anchor");
        }
        c.root["anchor"] = ca;
        return a;
    }

    // Returns the stored canonical JSON, a copy the caller may change.
    Json::Value@ CanonicalJson(Obj@ o, array<string> &out defaulted) {
        defaulted = {};
        if (o is null || o.canonical is null) return null;
        defaulted = o.defaulted;
        return CloneJson(o.canonical);
    }
}
