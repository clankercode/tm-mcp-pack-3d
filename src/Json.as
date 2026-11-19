namespace Draw3D {
    Json::Value@ Ok(Json::Value@ output) {
        auto r = Json::Object();
        r["success"] = true;
        r["output"] = output;
        return r;
    }

    Json::Value@ Err(const string &in code, const string &in msg, const string &in path = "", const string &in hint = "") {
        auto r = Json::Object();
        r["success"] = false;
        r["error"] = msg;
        r["code"] = code;
        if (path.Length > 0) r["path"] = path;
        if (hint.Length > 0) r["hint"] = hint;
        r["retryable"] = false;
        return r;
    }
}
