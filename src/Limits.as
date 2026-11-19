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

    uint RequestBytes(Json::Value@ input) {
        return input is null ? 0 : uint(Json::Write(input).Length);
    }

    bool RequestFits(Json::Value@ input) {
        return RequestBytes(input) <= kMaxRequestBytes;
    }

    Json::Value@ RequestTooLarge(Json::Value@ input) {
        return Err("request_too_large", "Request is " + RequestBytes(input) + " bytes of JSON; the limit is "
            + kMaxRequestBytes + ".", "", "Split the objects over several ApplyScene calls.");
    }
}
