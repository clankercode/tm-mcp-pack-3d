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
                for (uint j = 0; j < count; j++) {
                    vec3 ref = RefCatmull(a, b, c, d, float(j) / float(count - 1));
                    float bestSq = 1e10f;
                    for (uint k = first; k < last; k++) {
                        vec3 p = g.pts[k], edge = g.pts[(k + 1) % g.pts.Length] - p;
                        float t = Math::Clamp(Math::Dot(ref - p, edge) / Math::Dot(edge, edge), 0.0f, 1.0f);
                        vec3 error = ref - (p + edge * t);
                        bestSq = Math::Min(bestSq, Math::Dot(error, error));
                    }
                    if (!(bestSq <= 0.02f * 0.02f)) throw("Catmull-Rom chord error exceeds 2 cm: " + Math::Sqrt(bestSq));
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
        if (split == 0 || split >= g.pts.Length || split > 64 || g.pts.Length - 1 - split > 64)
            throw("Expected at most 64 subdivisions in each input span");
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
    void SpacedS_GridAndSeam(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(0), vec3(5, 0, 0)};
        auto open = ExpectPath(points);
        auto spaced = Draw3D::SpacedS(open, 2.0);
        if (spaced.Length != 3 || spaced[0] != 0.0 || spaced[1] != 2.0 || spaced[2] != 4.0)
            throw("Expected evenly spaced samples starting at 0");
        spaced = Draw3D::SpacedS(open, 2.5);
        if (spaced.Length != 3 || spaced[2] != 5.0) throw("Expected an open endpoint on the grid");
        spaced = Draw3D::SpacedS(ExpectPath(points, true), 2.5);
        if (spaced.Length != 4 || spaced[3] != 7.5) throw("Expected no repeated closed seam");
    }

    [Test]
    void SpacedS_4096(Tests::Context@ ctx) {
        const array<vec3> points = {vec3(0), vec3(4095, 0, 0)};
        auto g = ExpectPath(points);
        if (Draw3D::SpacedS(g, 1.0).Length != 4096) throw("Expected to allow 4096 spaced samples");
        if (Draw3D::SpacedS(g, 0.5).Length != 0) throw("Expected an empty result for too many samples");
        if (Draw3D::SpacedS(g, 0.0).Length != 0) throw("Expected an empty result for invalid spacing");
    }
}
#endif
