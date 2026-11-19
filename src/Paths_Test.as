#if DEV
namespace Tests {
    Draw3D::PathGeom@ ExpectPath(const array<vec3> &in points, bool closed = false, bool catmull = false) {
        string code;
        auto g = Draw3D::BuildPath(points, closed, catmull, code);
        if (g is null || code != "") throw("Expected a valid path, got " + code);
        return g;
    }

    void ExpectPathVec(const vec3 &in actual, const vec3 &in expected, const string &in label, float tol = 1e-6f) {
        vec3 d = actual - expected;
        if (!(Math::Dot(d, d) <= tol * tol)) throw("Unexpected " + label + ": " + actual.ToString());
    }

    void ExpectPathSample(Draw3D::PathGeom@ g, double s, const vec3 &in expectedPos, const vec3 &in expectedTangent) {
        vec3 pos, tangent;
        Draw3D::Sample(g, s, pos, tangent);
        ExpectPathVec(pos, expectedPos, "position at " + s);
        ExpectPathVec(tangent, expectedTangent, "tangent at " + s);
    }

    [Test]
    void Sample_Reversal(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(0), vec3(1, 0, 0), vec3(0)};
        auto g = ExpectPath(points);
        if (g.length != 2.0) throw("Expected reversal length 2 m");
        ExpectPathSample(g, 1.0, vec3(1, 0, 0), vec3(-1, 0, 0));
    }

    [Test]
    void Sample_OpenEnds(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(0), vec3(2, 0, 0), vec3(2, 3, 0)};
        auto g = ExpectPath(points);
        ExpectPathSample(g, 0.0, points[0], vec3(1, 0, 0));
        ExpectPathSample(g, g.length, points[2], vec3(0, 1, 0));
    }

    [Test]
    void Sample_JoinUsesUnitDirections(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(0), vec3(2, 0, 0), vec3(2, 5, 0)};
        auto g = ExpectPath(points);
        ExpectPathSample(g, 2.0, points[1], vec3(0.70710678f, 0.70710678f, 0));
        ExpectPathSample(g, 4.0, vec3(2, 2, 0), vec3(0, 1, 0));
    }

    [Test]
    void Sample_PreservesSmallDistanceAtLargeS(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(-100000, 0, 0), vec3(100000, 0, 0), vec3(100000, 0.004f, 0)};
        auto g = ExpectPath(points);
        if (!(g.length > 200000.003999 && g.length < 200000.004001)) throw("Expected the short final span in the length");
        ExpectPathSample(g, 200000.002, vec3(100000, 0.002f, 0), vec3(0, 1, 0));

        const array<vec3> descending = {vec3(100000, 0, 0), vec3(0)};
        ExpectPathSample(ExpectPath(descending), 99999.999, vec3(0.001f, 0, 0), vec3(-1, 0, 0));
    }

    [Test]
    void Sample_ZeroLengthAndNull(Tests::Context@ ctx) {
        auto g = Draw3D::PathGeom();
        g.pts.InsertLast(vec3(2, 3, 4));
        ExpectPathSample(g, 42.0, g.pts[0], vec3(1, 0, 0));
        ExpectPathSample(null, 42.0, vec3(0), vec3(1, 0, 0));
    }

    [Test]
    void Closed_RepeatEqualsNoRepeat(Tests::Context@ ctx) {
        array<vec3> points = {vec3(0), vec3(1, 0, 0), vec3(1, 1, 0), vec3(0, 1, 0)};
        auto g = ExpectPath(points, true);
        points.InsertLast(points[0]);
        auto repeated = ExpectPath(points, true);
        if (g.length != 4.0 || repeated.length != 4.0 || g.pts.Length != 4 || repeated.pts.Length != 4)
            throw("Expected equivalent four-point squares with length 4 m");
        const vec3 seamDir(0.70710678f, -0.70710678f, 0);
        ExpectPathSample(g, 0.0, points[0], seamDir);
        ExpectPathSample(repeated, 4.0, points[0], seamDir);
        ExpectPathSample(repeated, 3.5, vec3(0, 0.5f, 0), vec3(0, -1, 0));
    }

    [Test]
    void Dedup_1mm(Tests::Context@ ctx) {
        array<vec3> points = {vec3(0), vec3(0, 0.0005f, 0), vec3(1, 0, 0), vec3(0, 0.0005f, 0)};
        auto g = ExpectPath(points, true);
        if (g.pts.Length != 2 || g.length != 2.0) throw("Expected both submillimetre repeats to collapse");
        ExpectPathVec(g.pts[0], points[0], "retained first point", 0);
        points = {vec3(0), vec3(0.001f, 0, 0)};
        if (ExpectPath(points).pts.Length != 2) throw("Expected a 1 mm span to remain");
    }

    array<vec3> PathCurveFixture() {
        // The middle S-span has its midpoint on the chord; midpoint-only flattening misses it.
        return {vec3(-6, -8, 2), vec3(0), vec3(10, 0, 0), vec3(16, 8, -2), vec3(17, 13, 1)};
    }

    [Test]
    void Catmull_PassesThroughPoints(Tests::Context@ ctx) {
        auto points = PathCurveFixture();
        for (uint mode = 0; mode < 2; mode++) {
            auto g = ExpectPath(points, mode == 1, true);
            for (uint i = 0; i < points.Length; i++) {
                bool found = false;
                for (uint j = 0; j < g.pts.Length; j++) {
                    vec3 d = g.pts[j] - points[i];
                    if (Math::Dot(d, d) <= 1e-8f) { found = true; break; }
                }
                if (!found) throw("Expected Catmull-Rom to pass through input point " + i);
            }
        }
    }

    float RefKnot(const vec3 &in a, const vec3 &in b) {
        vec3 d = b - a;
        return Math::Sqrt(Math::Sqrt(Math::Dot(d, d)));
    }

    vec3 RefLerp(const vec3 &in a, const vec3 &in b, float ta, float tb, float t) {
        return ((tb - t) / (tb - ta)) * a + ((t - ta) / (tb - ta)) * b;
    }

    // Independent Barry–Goldman evaluator; production flattening uses a cubic Bézier.
    vec3 RefCatmull(const vec3 &in a, const vec3 &in b, const vec3 &in c, const vec3 &in d, float u) {
        float t1 = RefKnot(a, b), t2 = t1 + RefKnot(b, c), t3 = t2 + RefKnot(c, d);
        float t = t1 + u * (t2 - t1);
        vec3 ab = RefLerp(a, b, 0, t1, t), bc = RefLerp(b, c, t1, t2, t), cd = RefLerp(c, d, t2, t3, t);
        return RefLerp(RefLerp(ab, bc, 0, t2, t), RefLerp(bc, cd, t1, t3, t), t1, t2, t);
    }

    float RefSegmentDistSq(const vec3 &in p, const vec3 &in a, const vec3 &in b) {
        vec3 edge = b - a;
        float t = Math::Clamp(Math::Dot(p - a, edge) / Math::Dot(edge, edge), 0.0f, 1.0f);
        vec3 error = p - (a + edge * t);
        return Math::Dot(error, error);
    }

    [Test]
    void Catmull_ChordError2cm(Tests::Context@ ctx) {
        auto points = PathCurveFixture();
        for (uint mode = 0; mode < 2; mode++) {
            bool closed = mode == 1;
            auto g = ExpectPath(points, closed, true);
            uint n = points.Length, spans = closed ? n : n - 1, first = 0;
            for (uint i = 0; i < spans; i++) {
                vec3 b = points[i], c = points[(i + 1) % n];
                vec3 a = (!closed && i == 0) ? 2 * b - c : points[(i + n - 1) % n];
                vec3 d = (!closed && i + 2 == n) ? 2 * c - b : points[(i + 2) % n];
                uint last = first + 1;
                while (last < g.pts.Length && g.pts[last] != c) last++;
                if (last == g.pts.Length && (!closed || i != spans - 1)) throw("Missing flattened span endpoint");
                uint count = 4096 * (i + 1) / spans - 4096 * i / spans;
                array<vec3> ref(count);
                for (uint j = 0; j < count; j++) ref[j] = RefCatmull(a, b, c, d, float(j) / float(count - 1));
                for (uint j = 0; j < count; j++) {
                    float bestSq = 1e10f;
                    for (uint k = first; k < last; k++)
                        bestSq = Math::Min(bestSq, RefSegmentDistSq(ref[j], g.pts[k], g.pts[(k + 1) % g.pts.Length]));
                    if (!(bestSq <= 0.02f * 0.02f)) throw("Catmull-Rom chord error exceeds 2 cm: " + Math::Sqrt(bestSq));
                }
                // The flattened polyline must also stay on the curve, not just near it.
                for (uint k = first + 1; k < last; k++) {
                    float bestSq = 1e10f;
                    for (uint j = 0; j + 1 < count; j++)
                        bestSq = Math::Min(bestSq, RefSegmentDistSq(g.pts[k], ref[j], ref[j + 1]));
                    if (!(bestSq <= 0.02f * 0.02f)) throw("Flattened point " + k + " is off the curve: " + Math::Sqrt(bestSq));
                }
                first = last;
            }
        }
    }

    [Test]
    void Catmull_SpanSubdivisionCap(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(0), vec3(100000, 0, 0), vec3(100000, 100000, 0)};
        auto g = ExpectPath(points, false, true);
        uint split = 0;
        while (split < g.pts.Length && g.pts[split] != points[1]) split++;
        if (split != 64 || g.pts.Length != 1 + 64 + 64)
            throw("Expected each input span to stop at exactly 64 subdivisions, got " + split + " of " + g.pts.Length);
    }

    [Test]
    void Degenerate_AllSamePoint(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(3), vec3(3), vec3(3)};
        string code;
        auto g = Draw3D::BuildPath(points, true, true, code);
        if (g !is null || code != "degenerate_geometry") throw("Expected degenerate_geometry, got " + code);
    }

    [Test]
    void Limit_16384(Tests::Context@ ctx) {
        const array<vec3> corners = {vec3(0), vec3(20, 0, 0), vec3(20, 20, 0), vec3(0, 20, 0)};
        array<vec3> points(2048);
        for (uint i = 0; i < points.Length; i++) points[i] = corners[i % 4];
        if (ExpectPath(points, true).pts.Length != 2048) throw("Expected the same input to fit without smoothing");
        string code;
        auto g = Draw3D::BuildPath(points, true, true, code);
        if (g !is null || code != "limit_points") throw("Expected limit_points instead of truncation, got " + code);
    }

    [Test]
    void Limit_16384_ExactBoundary(Tests::Context@ ctx) {
        // Every 20 km span stops at the 64-piece cap, so a closed loop of 256
        // spans flattens to exactly 64 * 256 points, an open path of 255 spans
        // to 1 + 64 * 255, and an open path of 256 spans to 1 + 64 * 256 = 16385.
        const array<vec3> corners = {vec3(0), vec3(20000, 0, 0), vec3(20000, 20000, 0), vec3(0, 20000, 0)};
        array<vec3> points(256);
        for (uint i = 0; i < points.Length; i++) points[i] = corners[i % 4];
        uint closedCount = ExpectPath(points, true, true).pts.Length;
        if (closedCount != 16384) throw("Expected exactly 16384 flattened points, got " + closedCount);
        uint openCount = ExpectPath(points, false, true).pts.Length;
        if (openCount != 1 + 64 * 255) throw("Expected every open span to reach the cap, got " + openCount);
        points.InsertLast(corners[0]);
        string code;
        auto g = Draw3D::BuildPath(points, false, true, code);
        if (g !is null || code != "limit_points") throw("Expected limit_points for 16385 flattened points, got " + code);
    }

    [Test]
    void BuildPath_InputLimit2048(Tests::Context@ ctx) {
        array<vec3> points(2048);
        for (uint i = 0; i < points.Length; i++) points[i] = vec3(float(i), 0, 0);
        if (ExpectPath(points).pts.Length != 2048) throw("Expected 2048 input points to be accepted");
        points.InsertLast(vec3(2048, 0, 0));
        string code;
        auto g = Draw3D::BuildPath(points, false, false, code);
        if (g !is null || code != "limit_points") throw("Expected limit_points for 2049 input points, got " + code);
        // The limit counts input points, before duplicates collapse.
        array<vec3> same(2049);
        @g = Draw3D::BuildPath(same, false, false, code);
        if (g !is null || code != "limit_points") throw("Expected limit_points for 2049 repeated points, got " + code);
    }

    [Test]
    void Clamp_And_Wrap(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(0), vec3(2, 0, 0)};
        auto open = ExpectPath(points);
        ExpectPathSample(open, -5.0, points[0], vec3(1, 0, 0));
        ExpectPathSample(open, 5.0, points[1], vec3(1, 0, 0));
        auto closed = ExpectPath(points, true);
        ExpectPathSample(closed, 5.0, vec3(1, 0, 0), vec3(1, 0, 0));
        ExpectPathSample(closed, -1.0, vec3(1, 0, 0), vec3(-1, 0, 0));
        ExpectPathSample(closed, 400000001.0, vec3(1, 0, 0), vec3(1, 0, 0));
    }

    [Test]
    void Sample_TinyNegativeClosed(Tests::Context@ ctx) {
        // -1e-300 + length rounds to length, which is the seam at s = 0.
        const array<vec3> points = {vec3(0), vec3(1, 0, 0), vec3(1, 1, 0), vec3(0, 1, 0)};
        ExpectPathSample(ExpectPath(points, true), -1e-300, points[0], vec3(0.70710678f, -0.70710678f, 0));
    }

    [Test]
    void SpacedS_GridAndSeam(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(0), vec3(5, 0, 0)};
        auto open = ExpectPath(points);
        string code;
        auto spaced = Draw3D::SpacedS(open, 2.0, 4096, code);
        if (code != "" || spaced.Length != 3 || spaced[0] != 0.0 || spaced[1] != 2.0 || spaced[2] != 4.0)
            throw("Expected evenly spaced samples starting at 0");
        spaced = Draw3D::SpacedS(open, 2.5, 4096, code);
        if (code != "" || spaced.Length != 3 || spaced[2] != 5.0) throw("Expected an open endpoint on the grid");
        spaced = Draw3D::SpacedS(ExpectPath(points, true), 2.5, 4096, code);
        if (code != "" || spaced.Length != 4 || spaced[3] != 7.5) throw("Expected no repeated closed seam");
    }

    [Test]
    void SpacedS_FloatNoisySeam(Tests::Context@ ctx) {
        // float32 corners make this 160 m square 160.0000029 m long.
        array<vec3> points = {vec3(-244.9f, 0, -4.6f), vec3(-204.9f, 0, -4.6f), vec3(-204.9f, 0, 35.4f), vec3(-244.9f, 0, 35.4f)};
        auto closed = ExpectPath(points, true);
        if (!(closed.length > 160.0 && closed.length < 160.00001)) throw("Expected a float-noisy length: " + closed.length);
        string code;
        auto spaced = Draw3D::SpacedS(closed, 5.0, 4096, code);
        if (code != "" || spaced.Length != 32 || spaced[31] != 155.0)
            throw("Expected 32 samples and none at the closed seam, got " + spaced.Length);

        // Open, the same 2.9 um past the last grid step is the endpoint itself.
        points.InsertLast(points[0]);
        auto open = ExpectPath(points);
        spaced = Draw3D::SpacedS(open, 5.0, 4096, code);
        if (code != "" || spaced.Length != 33 || spaced[32] != open.length)
            throw("Expected the open endpoint at exactly the length, got " + spaced.Length);

        // An edge 1 um short of the grid still ends on its endpoint.
        const array<vec3> edge = {vec3(12.3f, 0, 0), vec3(52.3f, 0, 0)};
        auto shortEdge = ExpectPath(edge);
        if (!(shortEdge.length < 40.0 && shortEdge.length > 39.99999)) throw("Expected a float-short edge: " + shortEdge.length);
        spaced = Draw3D::SpacedS(shortEdge, 5.0, 4096, code);
        if (code != "" || spaced.Length != 9 || spaced[8] != shortEdge.length)
            throw("Expected the short edge's endpoint as its last sample, got " + spaced.Length);
    }

    [Test]
    void SpacedS_4096(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(0), vec3(4095, 0, 0)};
        auto g = ExpectPath(points);
        string code;
        if (Draw3D::SpacedS(g, 1.0, 4096, code).Length != 4096 || code != "")
            throw("Expected to allow 4096 spaced samples");
        if (Draw3D::SpacedS(g, 0.5, 4096, code).Length != 0 || code != "limit_samples")
            throw("Expected limit_samples for too many samples, got " + code);
        const array<vec3> loop = {vec3(0), vec3(2048, 0, 0)};
        if (Draw3D::SpacedS(ExpectPath(loop, true), 1.0, 4096, code).Length != 4096 || code != "")
            throw("Expected the closed seam not to count against 4096 samples");
        const array<double> bad = {0.0, -1.0, Math::PosInfl, Math::PosInfl - Math::PosInfl};
        for (uint i = 0; i < bad.Length; i++) {
            if (Draw3D::SpacedS(g, bad[i], 4096, code).Length != 0 || code != "bad_value")
                throw("Expected bad_value for spacing " + bad[i] + ", got " + code);
        }
    }
}
#endif
