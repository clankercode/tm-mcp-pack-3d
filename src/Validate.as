namespace Draw3D {
    class VErr {
        string code;
        string path;
        string msg;
        string hint;
    }

    class V {
        VErr@ err;

        V(Json::Value@ root) {
            CheckObject(root, "");
        }

        bool ok() { return err is null; }

        float Num(Json::Value@ obj, const string &in key, float def, float lo, float hi, const string &in path) {
            auto value = Field(obj, key, path, Json::Type::Number, "a number");
            if (value is null) return def;
            // Bounds are checked at float precision, so a value that rounds to a bound is accepted.
            float n = float(value);
            if (n >= lo && n <= hi && !Math::IsInf(n)) return n;
            Fail("bad_value", FieldPath(path, key), "Number is not finite or is out of range.",
                "Use a finite number between " + lo + " and " + hi + " (inclusive).");
            return def;
        }

        bool Bool(Json::Value@ obj, const string &in key, bool def, const string &in path) {
            auto value = Field(obj, key, path, Json::Type::Boolean, "a boolean");
            return value is null ? def : bool(value);
        }

        string Enum(Json::Value@ obj, const string &in key, const array<string> &in allowed,
                    const string &in def, const string &in path) {
            auto value = Field(obj, key, path, Json::Type::String, "a string");
            if (value is null) return def;
            string name = string(value);
            if (allowed.Find(name) >= 0) return name;
            Fail("bad_value", FieldPath(path, key), "Unrecognized option.", "Use one of: " + Text::Join(allowed, ", ") + ".");
            return def;
        }

        vec3 Vec3(Json::Value@ obj, const string &in key, const string &in path, bool required) {
            auto value = Field(obj, key, path, Json::Type::Array, "an array", required);
            if (value is null) return vec3();
            string at = FieldPath(path, key);
            uint length = value.Length;
            if (length != 3) {
                uint index = length < 3 ? length : 3;
                Fail("bad_value", at + "[" + index + "]", "Expected exactly three coordinates.", "Use [x, y, z].");
                return vec3();
            }

            float x, y, z;
            if (!Coordinate(value[0], at + "[0]", x) || !Coordinate(value[1], at + "[1]", y)
                || !Coordinate(value[2], at + "[2]", z)) return vec3();
            return vec3(x, y, z);
        }

        string Id(Json::Value@ obj, const string &in key, const string &in path) {
            auto value = Field(obj, key, path, Json::Type::String, "a string", true);
            if (value is null) return "";
            string id = string(value);
            if (ValidId(id)) return id;
            Fail("bad_value", FieldPath(path, key), "Invalid identifier.",
                "Use 1–48 ASCII letters, digits, underscores, dots or hyphens, starting with a letter or digit.");
            return "";
        }

        void NoUnknownKeys(Json::Value@ obj, const array<string> &in allowed, const string &in path) {
            if (!ok() || !CheckObject(obj, path)) return;
            auto keys = obj.GetKeys();
            for (uint i = 0; i < keys.Length; i++) {
                if (allowed.Find(keys[i]) >= 0) continue;
                Fail("bad_request", FieldPath(path, keys[i]), "Unknown key.", "Remove the key or check its spelling.");
                return;
            }
        }

        private Json::Value@ Field(Json::Value@ obj, const string &in key, const string &in path,
                                  Json::Type type, const string &in expected, bool required = false) {
            if (!ok() || !CheckObject(obj, path)) return null;
            if (!obj.HasKey(key)) {
                if (required) Fail(path.Length == 0 ? "bad_request" : "bad_value", FieldPath(path, key),
                    "Missing required field.", "Supply " + expected + " for this field.");
                return null;
            }
            auto value = obj[key];
            if (value.GetType() == type) return value;
            Fail("bad_value", FieldPath(path, key), "Expected " + expected + ".", "Supply " + expected + " for this field.");
            return null;
        }

        private bool CheckObject(Json::Value@ obj, const string &in path) {
            if (obj !is null && obj.GetType() == Json::Type::Object) return true;
            Fail(path.Length == 0 ? "bad_request" : "bad_value", path, "Expected an object.", "Use a JSON object.");
            return false;
        }

        private bool Coordinate(Json::Value@ value, const string &in path, float &out result) {
            if (value.GetType() == Json::Type::Number) {
                double n = double(value);
                // Check before narrowing so an out-of-range coordinate cannot round to the limit.
                if (n >= -100000 && n <= 100000) {
                    result = float(n);
                    return true;
                }
            }
            Fail("bad_value", path, "Invalid coordinate.", "Use a finite number between -100000 and 100000 (inclusive).");
            return false;
        }

        private bool ValidId(const string &in id) {
            uint length = uint(id.Length);
            if (length == 0 || length > 48) return false;
            for (uint i = 0; i < length; i++) {
                uint8 c = id[i];
                // ASCII: 0–9, A–Z, a–z; underscore, dot and hyphen after the first byte.
                if ((c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122)) continue;
                if (i > 0 && (c == 95 || c == 46 || c == 45)) continue;
                return false;
            }
            return true;
        }

        private string FieldPath(const string &in path, const string &in key) {
            return path.Length == 0 ? key : path + "." + key;
        }

        // Public so normalisers can record codes the typed readers don't produce (degenerate_geometry, ...).
        void Fail(const string &in code, const string &in path, const string &in msg, const string &in hint) {
            if (!ok()) return;
            @err = VErr();
            err.code = code;
            err.path = path;
            err.msg = msg;
            err.hint = hint;
        }
    }
}
