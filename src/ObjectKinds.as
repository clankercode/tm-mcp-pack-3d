namespace Draw3D {
    // Per-kind normalisers for spec 05 § Object schemas. Each one validates the sparse input, fills
    // the typed object, and writes the canonical JSON (defaults filled in) through `c`.

    void NormalizeBox(BoxObj@ o, Json::Value@ s, V@ v, const string &in path, Canon@ c) {
        const array<string> keys = {"min", "max", "center", "size", "yawDeg", "pitchDeg", "rollDeg", "fill", "outline"};
        CheckKeys(s, keys, v, path);
        bool aligned = s.HasKey("min") || s.HasKey("max");
        bool oriented = s.HasKey("center") || s.HasKey("size");
        if (v.ok() && aligned && oriented) {
            v.Fail("bad_value", JoinPath(path, "center"), "A box takes min/max or center/size, not both.",
                "Use min and max for an axis-aligned box, or center, size and angles for an oriented one.");
        } else if (v.ok() && !aligned && !oriented) {
            v.Fail("bad_value", path, "A box needs min/max or center/size.",
                "Use min and max for an axis-aligned box, or center, size and angles for an oriented one.");
        }
        if (!v.ok()) return;
        o.oriented = oriented;
        if (aligned) {
            o.min = v.Vec3(s, "min", path, true);
            o.max = v.Vec3(s, "max", path, true);
            if (v.ok()) {
                vec3 lo = vec3(Math::Min(o.min.x, o.max.x), Math::Min(o.min.y, o.max.y), Math::Min(o.min.z, o.max.z));
                vec3 hi = vec3(Math::Max(o.min.x, o.max.x), Math::Max(o.min.y, o.max.y), Math::Max(o.min.z, o.max.z));
                o.min = lo;
                o.max = hi;
                o.center = (lo + hi) * 0.5f;
                o.size = hi - lo;
                if (o.size.x <= 0 || o.size.y <= 0 || o.size.z <= 0)
                    v.Fail("degenerate_geometry", JoinPath(path, "max"), "The box has zero size on an axis.",
                        "Give min and max different values on every axis.");
            }
            const array<string> angles = {"yawDeg", "pitchDeg", "rollDeg"};
            for (uint i = 0; i < angles.Length && v.ok(); i++) {
                if (s.HasKey(angles[i]))
                    v.Fail("bad_value", JoinPath(path, angles[i]), "Angles only apply to the oriented form.",
                        "Use center and size with " + angles[i] + ".");
            }
            if (!v.ok()) return;
            c.root["min"] = CloneJson(s["min"]);
            c.root["max"] = CloneJson(s["max"]);
        } else {
            o.center = v.Vec3(s, "center", path, true);
            o.size = v.Vec3(s, "size", path, true);
            if (v.ok() && (o.size.x < 0 || o.size.y < 0 || o.size.z < 0))
                v.Fail("bad_value", JoinPath(path, "size"), "Size components cannot be negative.", "Use positive sizes in metres.");
            if (v.ok() && (o.size.x == 0 || o.size.y == 0 || o.size.z == 0))
                v.Fail("degenerate_geometry", JoinPath(path, "size"), "The box has zero size on an axis.", "Use positive sizes in metres.");
            o.yawDeg = v.Num(s, "yawDeg", 0, -100000, 100000, path);
            o.pitchDeg = v.Num(s, "pitchDeg", 0, -100000, 100000, path);
            o.rollDeg = v.Num(s, "rollDeg", 0, -100000, 100000, path);
            o.min = o.center - o.size * 0.5f;
            o.max = o.center + o.size * 0.5f;
            if (!v.ok()) return;
            c.root["center"] = CloneJson(s["center"]);
            c.root["size"] = CloneJson(s["size"]);
            c.Fill(c.root, s, "yawDeg", Json::Value(0), "");
            c.Fill(c.root, s, "pitchDeg", Json::Value(0), "");
            c.Fill(c.root, s, "rollDeg", Json::Value(0), "");
        }

        // fill: {opacity} | false
        if (!v.ok()) return;
        if (s.HasKey("fill") && s["fill"].GetType() == Json::Type::Boolean && !bool(s["fill"])) {
            o.fill = false;
            c.root["fill"] = false;
        } else {
            auto fill = SubObject(v, s, "fill", path);
            const array<string> fillKeys = {"opacity"};
            if (fill !is null) v.NoUnknownKeys(fill, fillKeys, JoinPath(path, "fill"));
            if (fill !is null) o.fillOpacity = v.Num(fill, "opacity", 0.16f, 0, 1, JoinPath(path, "fill"));
            auto cf = Json::Object();
            c.Fill(cf, fill, "opacity", Json::Value(0.16), "fill");
            c.root["fill"] = cf;
        }

        // outline: {widthPx, dash?} | false, with colour-paired width and dash defaults.
        if (!v.ok()) return;
        if (s.HasKey("outline") && s["outline"].GetType() == Json::Type::Boolean && !bool(s["outline"])) {
            o.outline = false;
            c.root["outline"] = false;
            return;
        }
        auto outline = SubObject(v, s, "outline", path);
        string at = JoinPath(path, "outline");
        const array<string> outlineKeys = {"widthPx", "dash"};
        if (outline !is null) v.NoUnknownKeys(outline, outlineKeys, at);
        double defWidth = PairedWidth(o, 2.5);
        o.outlineWidthPx = float(defWidth);
        if (outline !is null) o.outlineWidthPx = v.Num(outline, "widthPx", float(defWidth), 0.5f, 32, at);
        auto co = Json::Object();
        c.Fill(co, outline, "widthPx", Json::Value(defWidth), "outline");
        @o.outlineDash = NormalizeDash(o, outline, "dash", v, at, c, co, "outline", false);
        c.root["outline"] = co;
    }

    void NormalizePath(PathObj@ o, Json::Value@ s, V@ v, const string &in path, Canon@ c) {
        const array<string> keys = {"points", "closed", "smooth", "stroke", "dash", "startCap", "endCap", "reveal"};
        CheckKeys(s, keys, v, path);
        if (!v.ok()) return;
        string at = JoinPath(path, "points");
        if (!s.HasKey("points") || s["points"].GetType() != Json::Type::Array) {
            v.Fail("bad_value", at, s.HasKey("points") ? "Expected an array of points." : "Missing required field.",
                "Use 2 to " + kMaxPathInputPoints + " points as [[x,y,z], ...].");
            return;
        }
        auto points = s["points"];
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
        o.points.Resize(count);
        auto holder = Json::Object();
        for (uint i = 0; i < count && v.ok(); i++) {
            holder["p"] = points[int(i)];
            o.points[i] = v.Vec3(holder, "p", "", true);
            if (!v.ok()) v.err.path = at + "[" + i + "]" + v.err.path.SubStr(1);
        }
        if (!v.ok()) return;
        c.root["points"] = CloneJson(points);
        o.closed = v.Bool(s, "closed", false, path);
        const array<string> smooth = {"none", "catmull"};
        o.smooth = v.Enum(s, "smooth", smooth, "none", path);
        c.Fill(c.root, s, "closed", Json::Value(false), "");
        c.Fill(c.root, s, "smooth", Json::Value("none"), "");

        // stroke: screen {widthPx, halo} or tube {diameterM}.
        auto stroke = SubObject(v, s, "stroke", path);
        string sp = JoinPath(path, "stroke");
        const array<string> styles = {"screen", "tube"};
        o.style = stroke is null ? "screen" : v.Enum(stroke, "style", styles, "screen", sp);
        auto cs = Json::Object();
        c.Fill(cs, stroke, "style", Json::Value("screen"), "stroke");
        if (o.style == "screen") {
            const array<string> screenKeys = {"style", "widthPx", "halo"};
            if (stroke !is null) v.NoUnknownKeys(stroke, screenKeys, sp);
            double defWidth = PairedWidth(o, 4);
            o.widthPx = float(defWidth);
            if (stroke !is null) o.widthPx = v.Num(stroke, "widthPx", float(defWidth), 0.5f, 64, sp);
            c.Fill(cs, stroke, "widthPx", Json::Value(defWidth), "stroke");
            if (v.ok() && stroke !is null && stroke.HasKey("halo") && stroke["halo"].GetType() == Json::Type::Boolean
                && !bool(stroke["halo"])) {
                o.halo = false;
                cs["halo"] = false;
            } else {
                Json::Value@ halo = null;
                if (stroke !is null) @halo = SubObject(v, stroke, "halo", sp);
                string hp = JoinPath(sp, "halo");
                const array<string> haloKeys = {"widthPx", "opacity"};
                if (halo !is null) {
                    v.NoUnknownKeys(halo, haloKeys, hp);
                    o.haloWidthPx = v.Num(halo, "widthPx", 10, 0.5f, 64, hp);
                    o.haloOpacity = v.Num(halo, "opacity", 0.3f, 0, 1, hp);
                }
                auto ch = Json::Object();
                c.Fill(ch, halo, "widthPx", Json::Value(10), "stroke.halo");
                c.Fill(ch, halo, "opacity", Json::Value(0.3), "stroke.halo");
                cs["halo"] = ch;
            }
        } else {
            const array<string> tubeKeys = {"style", "diameterM"};
            v.NoUnknownKeys(stroke, tubeKeys, sp);
            o.diameterM = SizeNum(stroke, "diameterM", 0.6f, 0.02f, 50, v, sp);
            c.Fill(cs, stroke, "diameterM", Json::Value(0.6), "stroke");
        }
        c.root["stroke"] = cs;

        @o.dash = NormalizeDash(o, s, "dash", v, path, c, c.root, "", o.style == "screen");
        const array<string> caps = {"none", "round", "arrow", "dot"};
        o.startCap = v.Enum(s, "startCap", caps, "round", path);
        o.endCap = v.Enum(s, "endCap", caps, "round", path);
        c.Fill(c.root, s, "startCap", Json::Value("round"), "");
        c.Fill(c.root, s, "endCap", Json::Value("round"), "");

        // reveal: {durationSec, delaySec?, from?} | false
        if (!v.ok()) return;
        if (!s.HasKey("reveal") || (s["reveal"].GetType() == Json::Type::Boolean && !bool(s["reveal"]))) {
            c.Fill(c.root, s, "reveal", Json::Value(false), "");
        } else {
            auto reveal = SubObject(v, s, "reveal", path);
            string rp = JoinPath(path, "reveal");
            const array<string> revealKeys = {"durationSec", "delaySec", "from"};
            v.NoUnknownKeys(reveal, revealKeys, rp);
            if (v.ok() && !reveal.HasKey("durationSec"))
                v.Fail("bad_value", JoinPath(rp, "durationSec"), "Missing required field.", "Use durationSec from 0.1 to 3600.");
            @o.reveal = RevealSpec();
            o.reveal.durationSec = v.Num(reveal, "durationSec", 1, 0.1f, 3600, rp);
            o.reveal.delaySec = v.Num(reveal, "delaySec", 0, 0, 3600, rp);
            const array<string> froms = {"start", "end"};
            o.reveal.from = v.Enum(reveal, "from", froms, "start", rp);
            if (!v.ok()) return;
            auto cr = Json::Object();
            cr["durationSec"] = CloneJson(reveal["durationSec"]);
            c.Fill(cr, reveal, "delaySec", Json::Value(0), "reveal");
            c.Fill(cr, reveal, "from", Json::Value("start"), "reveal");
            c.root["reveal"] = cr;
        }

        // Derived data: path sampling (spec 04 § Transactions step 3).
        if (!v.ok()) return;
        string errCode;
        @o.geom = BuildPath(o.points, o.closed, o.smooth == "catmull", errCode);
        if (o.geom is null) {
            v.Fail(errCode.Length > 0 ? errCode : "degenerate_geometry", at,
                errCode == "limit_points" ? "The smoothed path has more than 16384 points." : "The path has zero length.",
                errCode == "limit_points" ? "Use fewer points or smooth \"none\"." : "Use at least two points more than 1 mm apart.");
        }
    }

    // A size of exactly 0 is degenerate geometry, not an out-of-range number (spec 04 § Errors: "zero radius").
    // Checked before the range read so the code names the real problem.
    float SizeNum(Json::Value@ obj, const string &in key, float def, float lo, float hi, V@ v, const string &in path) {
        if (v.ok() && obj !is null && obj.GetType() == Json::Type::Object && obj.HasKey(key)
            && obj[key].GetType() == Json::Type::Number && double(obj[key]) == 0)
            v.Fail("degenerate_geometry", JoinPath(path, key), "A size of 0 has nothing to draw.",
                "Use " + lo + " to " + hi + ".");
        return v.Num(obj, key, def, lo, hi, path);
    }

    void NormalizeSphere(SphereObj@ o, Json::Value@ s, V@ v, const string &in path, Canon@ c) {
        const array<string> keys = {"center", "follow", "anchor", "radiusM", "minRadiusPx", "outlinePx"};
        CheckKeys(s, keys, v, path);
        int forms = (s.HasKey("center") ? 1 : 0) + (s.HasKey("follow") ? 1 : 0) + (s.HasKey("anchor") ? 1 : 0);
        if (v.ok() && forms != 1) {
            // Report the second form given, in the order center, follow, anchor.
            string second = s.HasKey("center") && s.HasKey("follow") ? "follow" : "anchor";
            v.Fail("bad_value", forms == 0 ? path : JoinPath(path, second), "A sphere takes exactly one of center, follow or anchor.",
                "Use center for a fixed ball, follow to ride a path, or anchor to attach it.");
        }
        if (!v.ok()) return;
        if (s.HasKey("center")) {
            o.hasCenter = true;
            o.center = v.Vec3(s, "center", path, true);
            c.root["center"] = CloneJson(s["center"]);
        } else if (s.HasKey("follow")) {
            @o.follow = NormalizeFollow(s, v, path, c);
        } else {
            @o.anchor = NormalizeAnchor(s, v, path, c);
        }
        o.radiusM = SizeNum(s, "radiusM", 0.6f, 0.02f, 100, v, path);
        o.minRadiusPx = v.Num(s, "minRadiusPx", 4, 0, 32, path);
        o.outlinePx = v.Num(s, "outlinePx", 2, 0, 8, path);
        c.Fill(c.root, s, "radiusM", Json::Value(0.6), "");
        c.Fill(c.root, s, "minRadiusPx", Json::Value(4), "");
        c.Fill(c.root, s, "outlinePx", Json::Value(2), "");
    }

    FollowSpec@ NormalizeFollow(Json::Value@ s, V@ v, const string &in path, Canon@ c) {
        auto value = SubObject(v, s, "follow", path);
        if (value is null) return null;
        string at = JoinPath(path, "follow");
        const array<string> keys = {"path", "durationSec", "speedMps", "loop", "ease", "startT", "delaySec"};
        v.NoUnknownKeys(value, keys, at);
        auto f = FollowSpec();
        f.path = v.Id(value, "path", at);
        if (v.ok() && value.HasKey("durationSec") && value.HasKey("speedMps"))
            v.Fail("bad_value", JoinPath(at, "speedMps"), "follow takes durationSec or speedMps, not both.",
                "Remove one of them.");
        f.bySpeed = value.HasKey("speedMps");
        f.durationSec = v.Num(value, "durationSec", 4, 0.1f, 3600, at);
        f.speedMps = v.Num(value, "speedMps", 0, 0.01f, 1000, at);
        const array<string> loops = {"once", "loop", "pingpong"};
        f.loop = v.Enum(value, "loop", loops, "loop", at);
        string defEase = f.loop == "loop" ? "linear" : "inOut";
        const array<string> eases = {"linear", "inOut"};
        f.ease = v.Enum(value, "ease", eases, defEase, at);
        f.startT = v.Num(value, "startT", 0, 0, 1, at);
        f.delaySec = v.Num(value, "delaySec", 0, 0, 3600, at);
        if (!v.ok()) return null;
        auto cf = Json::Object();
        cf["path"] = f.path;
        if (f.bySpeed) cf["speedMps"] = CloneJson(value["speedMps"]);
        else c.Fill(cf, value, "durationSec", Json::Value(4), "follow");
        c.Fill(cf, value, "loop", Json::Value("loop"), "follow");
        c.Fill(cf, value, "ease", Json::Value(defEase), "follow");
        c.Fill(cf, value, "startT", Json::Value(0), "follow");
        c.Fill(cf, value, "delaySec", Json::Value(0), "follow");
        c.root["follow"] = cf;
        return f;
    }

    void NormalizeRing(RingObj@ o, Json::Value@ s, V@ v, const string &in path, Canon@ c) {
        const array<string> keys = {"center", "anchor", "radiusM", "normal", "widthPx", "pulse"};
        CheckKeys(s, keys, v, path);
        int forms = (s.HasKey("center") ? 1 : 0) + (s.HasKey("anchor") ? 1 : 0);
        if (v.ok() && forms != 1)
            v.Fail("bad_value", forms == 0 ? path : JoinPath(path, "anchor"), "A ring takes exactly one of center or anchor.",
                "Use center for a fixed ring, or anchor to attach it.");
        if (!v.ok()) return;
        if (s.HasKey("center")) {
            o.hasCenter = true;
            o.center = v.Vec3(s, "center", path, true);
            c.root["center"] = CloneJson(s["center"]);
        } else {
            @o.anchor = NormalizeAnchor(s, v, path, c);
        }
        o.radiusM = SizeNum(s, "radiusM", 2, 0.05f, 500, v, path);
        c.Fill(c.root, s, "radiusM", Json::Value(2), "");
        if (v.ok() && s.HasKey("normal")) {
            o.normal = v.Vec3(s, "normal", path, true);
            if (v.ok() && o.normal.LengthSquared() <= 0)
                v.Fail("bad_value", JoinPath(path, "normal"), "The normal must be non-zero.", "Use [0,1,0] for a horizontal ring.");
        }
        c.Fill(c.root, s, "normal", JVec3(vec3(0, 1, 0)), "");
        double defWidth = PairedWidth(o, 3);
        o.widthPx = v.Num(s, "widthPx", float(defWidth), 0.5f, 32, path);
        c.Fill(c.root, s, "widthPx", Json::Value(defWidth), "");

        // pulse: true | false | {periodSec, scale}
        if (!v.ok()) return;
        if (!s.HasKey("pulse")) {
            c.Fill(c.root, s, "pulse", Json::Value(false), "");
            return;
        }
        auto pulse = s["pulse"];
        string at = JoinPath(path, "pulse");
        if (pulse.GetType() == Json::Type::Boolean) {
            if (!bool(pulse)) {
                c.root["pulse"] = false;
                return;
            }
            // `true` stands for the defaults; the canonical form spells them out.
            @pulse = Json::Object();
        } else if (pulse.GetType() != Json::Type::Object) {
            v.Fail("bad_value", at, "Expected true, false or {periodSec, scale}.", "Use true for the default pulse.");
            return;
        }
        o.pulse = true;
        const array<string> pulseKeys = {"periodSec", "scale"};
        v.NoUnknownKeys(pulse, pulseKeys, at);
        o.pulsePeriodSec = v.Num(pulse, "periodSec", 1.2f, 0.2f, 10, at);
        if (v.ok() && pulse.HasKey("scale")) {
            auto scale = pulse["scale"];
            string scp = JoinPath(at, "scale");
            if (scale.GetType() != Json::Type::Array || scale.Length != 2 || scale[0].GetType() != Json::Type::Number
                || scale[1].GetType() != Json::Type::Number) {
                v.Fail("bad_value", scp, "Expected [min, max].", "Use two numbers, for example [0.5, 1.5].");
            } else {
                o.pulseScale = vec2(float(scale[0]), float(scale[1]));
                if (!(o.pulseScale.x >= 0 && o.pulseScale.y >= o.pulseScale.x && o.pulseScale.y <= 100))
                    v.Fail("bad_value", scp, "Expected 0 <= min <= max <= 100.", "Use for example [0.5, 1.5].");
            }
        }
        auto cp = Json::Object();
        c.Fill(cp, pulse, "periodSec", Json::Value(1.2), "pulse");
        c.Fill(cp, pulse, "scale", JVec2(vec2(0.5f, 1.5f)), "pulse");
        c.root["pulse"] = cp;
    }

    void NormalizeCallout(CalloutObj@ o, Json::Value@ s, V@ v, const string &in path, Canon@ c) {
        const array<string> keys = {"anchor", "text", "target", "offscreen", "maxDistanceM", "sizePx"};
        CheckKeys(s, keys, v, path);
        if (v.ok() && !s.HasKey("anchor"))
            v.Fail("bad_value", JoinPath(path, "anchor"), "Missing required field.", "Use {object: id}, {point: [x,y,z]} or {car: \"viewed\"}.");
        @o.anchor = NormalizeAnchor(s, v, path, c);
        o.sizePx = v.Num(s, "sizePx", 22, 14, 40, path);
        c.Fill(c.root, s, "sizePx", Json::Value(22), "");

        string tp = JoinPath(path, "text");
        if (v.ok()) {
            if (!s.HasKey("text") || s["text"].GetType() != Json::Type::String) {
                v.Fail("bad_value", tp, s.HasKey("text") ? "Expected a string." : "Missing required field.", "Use 1–256 bytes of text.");
            } else {
                o.text = string(s["text"]);
                uint bytes = uint(o.text.Length);
                if (bytes == 0 || bytes > kMaxCalloutTextBytes) {
                    v.Fail("bad_value", tp, "Callout text must be 1–" + kMaxCalloutTextBytes + " bytes; got " + bytes + ".",
                        "Shorten the text.");
                } else {
                    o.lines = WrapText(o.text);
                    if (o.lines.Length > kMaxCalloutLines)
                        v.Fail("bad_value", tp, "The text wraps to " + o.lines.Length + " lines; the limit is " + kMaxCalloutLines + ".",
                            "Lines wrap at 32 characters. Shorten the text or use fewer line breaks.");
                }
                c.root["text"] = o.text;
            }
        }

        // target: "auto" | {screen: [u,v]} | {offsetPx: [dx,dy]}
        if (v.ok() && s.HasKey("target")) {
            auto target = s["target"];
            string at = JoinPath(path, "target");
            if (target.GetType() == Json::Type::String && string(target) == "auto") {
                o.target = "auto";
            } else if (target.GetType() == Json::Type::Object && target.GetKeys().Length == 1
                       && (target.HasKey("screen") || target.HasKey("offsetPx"))) {
                bool screen = target.HasKey("screen");
                o.target = screen ? "screen" : "offset";
                string key = screen ? "screen" : "offsetPx";
                auto xy = target[key];
                string kp = JoinPath(at, key);
                if (xy.GetType() != Json::Type::Array || xy.Length != 2 || xy[0].GetType() != Json::Type::Number
                    || xy[1].GetType() != Json::Type::Number) {
                    v.Fail("bad_value", kp, "Expected two numbers.", screen ? "Use [u, v] in 0..1." : "Use [dx, dy] in pixels.");
                } else {
                    vec2 p = vec2(float(xy[0]), float(xy[1]));
                    float lim = screen ? 1.0f : 4096.0f;
                    float lo = screen ? 0.0f : -4096.0f;
                    if (!(p.x >= lo && p.x <= lim && p.y >= lo && p.y <= lim))
                        v.Fail("bad_value", kp, "Out of range.", screen ? "Use [u, v] in 0..1." : "Use pixel offsets within ±4096.");
                    if (screen) o.targetScreen = p;
                    else o.targetOffsetPx = p;
                }
            } else {
                v.Fail("bad_value", at, "Expected \"auto\", {screen: [u,v]} or {offsetPx: [dx,dy]}.", "Use \"auto\" to place the label automatically.");
            }
        }
        c.Fill(c.root, s, "target", Json::Value("auto"), "");
        const array<string> offscreen = {"hide", "pin"};
        o.offscreen = v.Enum(s, "offscreen", offscreen, "hide", path);
        o.maxDistanceM = v.Num(s, "maxDistanceM", 800, 1, 20000, path);
        c.Fill(c.root, s, "offscreen", Json::Value("hide"), "");
        c.Fill(c.root, s, "maxDistanceM", Json::Value(800), "");
    }

    void CheckKeys(Json::Value@ s, const array<string> &in kindKeys, V@ v, const string &in path) {
        array<string> allowed = kCommonKeys;
        for (uint i = 0; i < kindKeys.Length; i++) allowed.InsertLast(kindKeys[i]);
        v.NoUnknownKeys(s, allowed, path);
    }
}
