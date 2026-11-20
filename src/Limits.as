namespace Draw3D {
    // Spec 04 § Limits. Path input points use kMaxPathInputPoints (Paths.as).
    const uint kMaxScenesPerOwner = 64;
    const uint kMaxScenesTotal = 256;
    const uint kMaxObjectsPerScene = 512;
    const uint kMaxObjectsTotal = 4096;
    const uint kMaxOpsPerRequest = 256;
    const uint kMaxCalloutTextBytes = 256;
    const uint kMaxCalloutLines = 4;
    const uint kMaxRequestBytes = 1048576;
    const uint kMaxSolidVertices = 300000;
    const uint kMaxTranslucentVertices = 200000;
    const uint kMaxStrokeSegments = 64000;

    uint g_requestMeasures = 0;       // serialisations for the size check, for the DEV test
    Json::Value@ g_sizeChecked;       // the input Api::Call has already measured, during its dispatch

    uint RequestBytes(Json::Value@ input) {
        if (input is null) return 0;
        g_requestMeasures++;
        return uint(Json::Write(input).Length);
    }

    // Inside an Api::Call the request was measured once at entry, so the handlers do not serialise it again.
    bool RequestFits(Json::Value@ input) {
        if (input !is null && input is g_sizeChecked) return true;
        return RequestBytes(input) <= kMaxRequestBytes;
    }

    Json::Value@ RequestTooLarge(uint bytes) {
        return Err("request_too_large", "Request is " + bytes + " bytes of JSON; the limit is "
            + kMaxRequestBytes + ".", "", "Split the objects over several ApplyScene calls.");
    }

    Json::Value@ RequestTooLarge(Json::Value@ input) {
        return RequestTooLarge(RequestBytes(input));
    }
}
