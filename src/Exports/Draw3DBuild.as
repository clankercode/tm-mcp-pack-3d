// Typed builders, compiled into each dependent plugin (spec 06). They only build Json::Value fragments and
// never call into the pack, so typed values (vec3, array<vec3>) never cross a plugin boundary. They fill in only
// what their parameters say; everything else is the pack's default. Edit a fragment further before sending it
// (obj["dash"] = ...).
namespace Draw3D {
    Json::Value@ V3(const vec3 &in v) {
        auto a = Json::Array();
        a.Add(Json::Value(v.x));
        a.Add(Json::Value(v.y));
        a.Add(Json::Value(v.z));
        return a;
    }

    Json::Value@ _Points(const array<vec3> &in pts) {
        auto a = Json::Array();
        for (uint i = 0; i < pts.Length; i++) a.Add(V3(pts[i]));
        return a;
    }

    Json::Value@ _Obj(const string &in id, const string &in kind) {
        auto o = Json::Object();
        o["id"] = id;
        o["kind"] = kind;
        return o;
    }

    Json::Value@ BoxMinMax(const string &in id, const vec3 &in mn, const vec3 &in mx, const string &in color = "accent") {
        auto o = _Obj(id, "box");
        o["min"] = V3(mn);
        o["max"] = V3(mx);
        o["color"] = color;
        return o;
    }

    Json::Value@ BoxCenter(const string &in id, const vec3 &in center, const vec3 &in size, float yawDeg = 0, const string &in color = "accent") {
        auto o = _Obj(id, "box");
        o["center"] = V3(center);
        o["size"] = V3(size);
        o["yawDeg"] = yawDeg;
        o["color"] = color;
        return o;
    }

    Json::Value@ PathPoints(const string &in id, const array<vec3> &in pts, float widthPx = 4, const string &in color = "accent") {
        auto o = _Obj(id, "path");
        o["points"] = _Points(pts);
        auto stroke = Json::Object();
        stroke["style"] = "screen";
        stroke["widthPx"] = widthPx;
        o["stroke"] = stroke;
        o["color"] = color;
        return o;
    }

    // A screen path whose points are read from a JSON file under PluginStorage (file relative to it, `at` a
    // JSON pointer to the [[x,y,z], ...] array; "" is the file root). The pack reads it once, at validation.
    Json::Value@ PathRef(const string &in id, const string &in file, const string &in at = "", float widthPx = 4, const string &in color = "accent") {
        auto o = _Obj(id, "path");
        auto ref = Json::Object();
        ref["file"] = file;
        ref["at"] = at;
        o["pointsRef"] = ref;
        auto stroke = Json::Object();
        stroke["style"] = "screen";
        stroke["widthPx"] = widthPx;
        o["stroke"] = stroke;
        o["color"] = color;
        return o;
    }

    Json::Value@ Tube(const string &in id, const array<vec3> &in pts, float diameterM = 0.6, const string &in color = "accent") {
        auto o = _Obj(id, "path");
        o["points"] = _Points(pts);
        auto stroke = Json::Object();
        stroke["style"] = "tube";
        stroke["diameterM"] = diameterM;
        o["stroke"] = stroke;
        o["color"] = color;
        return o;
    }

    Json::Value@ SphereAt(const string &in id, const vec3 &in center, float radiusM = 0.6, const string &in color = "accent") {
        auto o = _Obj(id, "sphere");
        o["center"] = V3(center);
        o["radiusM"] = radiusM;
        o["color"] = color;
        return o;
    }

    Json::Value@ SphereFollow(const string &in id, const string &in pathId, float durationSec, const string &in loop = "loop") {
        auto o = _Obj(id, "sphere");
        auto follow = Json::Object();
        follow["path"] = pathId;
        follow["durationSec"] = durationSec;
        follow["loop"] = loop;
        o["follow"] = follow;
        return o;
    }

    Json::Value@ RingAt(const string &in id, const vec3 &in center, float radiusM = 2, const string &in color = "accent") {
        auto o = _Obj(id, "ring");
        o["center"] = V3(center);
        o["radiusM"] = radiusM;
        o["color"] = color;
        return o;
    }

    Json::Value@ CalloutAt(const string &in id, const vec3 &in point, const string &in text, const vec2 &in screen01) {
        auto o = _Obj(id, "callout");
        auto anchor = Json::Object();
        anchor["point"] = V3(point);
        o["anchor"] = anchor;
        o["text"] = text;
        auto target = Json::Object();
        auto screen = Json::Array();
        screen.Add(Json::Value(screen01.x));
        screen.Add(Json::Value(screen01.y));
        target["screen"] = screen;
        o["target"] = target;
        return o;
    }

    // target is "auto" (the only string form of a callout target).
    Json::Value@ CalloutOn(const string &in id, const string &in objectId, const string &in text, const string &in target = "auto") {
        auto o = _Obj(id, "callout");
        auto anchor = Json::Object();
        anchor["object"] = objectId;
        o["anchor"] = anchor;
        o["text"] = text;
        o["target"] = target;
        return o;
    }

    // Request helpers
    // R77 (ApiVersion 2): the layer is required on CreateScene — "world" (hidden behind the game's world;
    // native only) or "overlay" (always on top, every renderer). Choose it per scene and say why.
    Json::Value@ Scene(const string &in name, const string &in layer, Json::Value@ objects) {
        auto r = Json::Object();
        r["scene"] = name;
        r["layer"] = layer;
        r["objects"] = objects is null ? Json::Array() : objects;
        return r;
    }

    // The SetLayer input: {scene, layer}.
    Json::Value@ Layer(const string &in name, const string &in layer) {
        auto r = Json::Object();
        r["scene"] = name;
        r["layer"] = layer;
        return r;
    }

    Json::Value@ OpPut(Json::Value@ object) {
        auto op = Json::Object();
        op["op"] = "put";
        op["object"] = object;
        return op;
    }

    // `fields` is the op's "set" object (`set` is an AngelScript keyword, so it cannot be the parameter name).
    Json::Value@ OpPatch(const string &in id, Json::Value@ fields) {
        auto op = Json::Object();
        op["op"] = "patch";
        op["id"] = id;
        op["set"] = fields is null ? Json::Object() : fields;
        return op;
    }

    Json::Value@ OpRemove(const string &in id) {
        auto op = Json::Object();
        op["op"] = "remove";
        op["id"] = id;
        return op;
    }

    // Result helpers
    bool Ok(Json::Value@ result) {
        return result !is null && result.GetType() == Json::Type::Object && result.HasKey("success")
            && result["success"].GetType() == Json::Type::Boolean && bool(result["success"]);
    }

    string Code(Json::Value@ result) {
        if (Ok(result)) return "";
        if (result is null || result.GetType() != Json::Type::Object || !result.HasKey("code")) return "internal";
        return string(result["code"]);
    }
}
