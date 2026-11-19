namespace Draw3D {
    class PathGeom {
        array<vec3> pts;
        // cum[i] is the distance to pts[i]. A closed path adds cum[pts.Length]
        // for the closing span, without duplicating pts[0].
        array<double> cum;
        double length;
        bool closed;
    }

    const double kMinPathSpan = 0.001;
    const float kPathChordError = 0.02f;
    const uint kMaxPathSubdivisions = 64;
    const uint kMaxPathInputPoints = 2048;
    const uint kMaxFlattenedPathPoints = 16384;

    double PathEdgeLength(const vec3 &in a, const vec3 &in b) {
        double x = double(b.x) - double(a.x), y = double(b.y) - double(a.y), z = double(b.z) - double(a.z);
        double sq = x*x + y*y + z*z;
        if (sq == 0.0) return 0.0;
        // Openplanet only has float Sqrt. Refine its result in double precision.
        double root = double(Math::Sqrt(float(sq)));
        return root == 0.0 ? 0.0 : 0.5 * (root + sq / root);
    }

    array<vec3> PathDropShortSpans(const array<vec3> &in input, bool closed) {
        array<vec3> points;
        for (uint i = 0; i < input.Length; i++) {
            if (points.IsEmpty() || PathEdgeLength(points[points.Length - 1], input[i]) >= kMinPathSpan)
                points.InsertLast(input[i]);
        }
        while (closed && points.Length > 1 && PathEdgeLength(points[points.Length - 1], points[0]) < kMinPathSpan)
            points.RemoveLast();
        return points;
    }

    float PathChordDistSq(const vec3 &in p, const vec3 &in a, const vec3 &in b) {
        vec3 edge = b - a, offset = p - a;
        float edgeSq = Math::Dot(edge, edge);
        if (edgeSq == 0.0f) return Math::Dot(offset, offset);
        vec3 error = offset - edge * Math::Clamp(Math::Dot(offset, edge) / edgeSq, 0.0f, 1.0f);
        return Math::Dot(error, error);
    }

    class PathBezier {
        vec3 a, b, c, d;
        float errorSq;

        PathBezier(const vec3 &in a, const vec3 &in b, const vec3 &in c, const vec3 &in d) {
            this.a = a;
            this.b = b;
            this.c = c;
            this.d = d;
            // The Bézier lies in its control hull. Distance to the chord segment
            // is convex, so these distances bound even inflections and overshoots.
            errorSq = Math::Max(PathChordDistSq(b, a, d), PathChordDistSq(c, a, d));
        }
    }

    bool PathFlattenSpan(array<vec3> &inout flat, const vec3 &in from, const vec3 &in to,
                         const vec3 &in prevEdge, const vec3 &in nextEdge, bool closing) {
        vec3 edge = to - from;
        // Knot intervals are |edge|^0.5 (centripetal alpha = 0.5).
        float h0 = Math::Sqrt(Math::Sqrt(Math::Dot(prevEdge, prevEdge)));
        float h = Math::Sqrt(Math::Sqrt(Math::Dot(edge, edge)));
        float h2 = Math::Sqrt(Math::Sqrt(Math::Dot(nextEdge, nextEdge)));
        // Convert the Catmull-Rom endpoint derivatives to Bézier controls in
        // coordinates relative to 'from'. Reflection supplies equal endpoint edges.
        vec3 m0 = (prevEdge * (h*h / h0) + edge * h0) / (h0 + h);
        vec3 m1 = (nextEdge * (h*h / h2) + edge * h2) / (h + h2);
        array<PathBezier@> pieces = {PathBezier(vec3(0), m0 / 3.0f, edge - m1 / 3.0f, edge)};
        while (pieces.Length < kMaxPathSubdivisions) {
            // Spend the subdivision budget where the remaining bound is worst.
            uint worst = pieces.Length;
            float errorSq = kPathChordError * kPathChordError;
            for (uint i = 0; i < pieces.Length; i++) {
                if (pieces[i].errorSq > errorSq) {
                    errorSq = pieces[i].errorSq;
                    worst = i;
                }
            }
            if (worst == pieces.Length) break;
            auto p = pieces[worst];
            vec3 ab = (p.a + p.b) * 0.5f, bc = (p.b + p.c) * 0.5f, cd = (p.c + p.d) * 0.5f;
            vec3 abc = (ab + bc) * 0.5f, bcd = (bc + cd) * 0.5f;
            vec3 mid = (abc + bcd) * 0.5f;
            @pieces[worst] = PathBezier(p.a, ab, abc, mid);
            pieces.InsertAt(worst + 1, PathBezier(mid, bcd, cd, p.d));
        }

        uint count = pieces.Length - (closing ? 1 : 0);
        if (flat.Length + count > kMaxFlattenedPathPoints) return false;
        for (uint i = 0; i < count; i++)
            flat.InsertLast(i + 1 == pieces.Length ? to : from + pieces[i].d);
        return true;
    }

    PathGeom@ BuildPath(const array<vec3> &in input, bool closed, bool catmull, string &out errCode) {
        errCode = "";
        // Finite world-coordinate bounds are validated by the caller.
        if (input.Length > kMaxPathInputPoints) {
            errCode = "limit_points";
            return null;
        }
        auto points = PathDropShortSpans(input, closed);
        if (points.Length < 2) {
            errCode = "degenerate_geometry";
            return null;
        }

        auto g = PathGeom();
        g.closed = closed;
        if (catmull) {
            uint n = points.Length, spans = closed ? n : n - 1;
            array<vec3> flat = {points[0]};
            for (uint i = 0; i < spans; i++) {
                vec3 from = points[i], to = points[(i + 1) % n], edge = to - from;
                vec3 prev = !closed && i == 0 ? edge : from - points[(i + n - 1) % n];
                vec3 next = !closed && i + 2 == n ? edge : points[(i + 2) % n] - to;
                if (!PathFlattenSpan(flat, from, to, prev, next, closed && i + 1 == spans)) {
                    errCode = "limit_points";
                    return null;
                }
            }
            g.pts = PathDropShortSpans(flat, closed);
        } else {
            g.pts = points;
        }
        if (g.pts.Length < 2) {
            errCode = "degenerate_geometry";
            return null;
        }

        uint n = g.pts.Length, spans = closed ? n : n - 1;
        g.cum.Resize(spans + 1);
        for (uint i = 0; i < spans; i++) {
            g.length += PathEdgeLength(g.pts[i], g.pts[(i + 1) % n]);
            g.cum[i + 1] = g.length;
        }
        return g;
    }

    vec3 PathDirection(const vec3 &in from, const vec3 &in to) {
        vec3 edge = to - from;
        return edge / Math::Sqrt(Math::Dot(edge, edge));
    }

    void Sample(PathGeom@ g, double s, vec3 &out pos, vec3 &out tangent) {
        pos = vec3(0);
        tangent = vec3(1, 0, 0);
        if (g is null || g.pts.IsEmpty()) return;
        pos = g.pts[0];
        if (!(g.length > 0.0) || g.cum.Length < 2) return;

        if (s != s) s = 0.0; // NaN
        uint n = g.pts.Length;
        if (g.closed) {
            s = s % g.length;
            if (s != s) s = 0.0; // an infinite input has no phase
            if (s < 0.0) s += g.length;
            if (s >= g.length) s = 0.0;
        } else {
            if (s < 0.0) s = 0.0;
            if (s >= g.length) {
                pos = g.pts[n - 1];
                tangent = PathDirection(g.pts[n - 2], pos);
                return;
            }
        }

        // Find cum[lo] <= s < cum[hi]. Exact joins use the outgoing span.
        uint lo = 0, hi = g.cum.Length - 1;
        while (hi - lo > 1) {
            uint mid = lo + (hi - lo) / 2;
            if (g.cum[mid] <= s) lo = mid;
            else hi = mid;
        }
        vec3 a = g.pts[lo], b = g.pts[(lo + 1) % n];
        tangent = PathDirection(a, b);
        if (s == g.cum[lo]) {
            pos = a;
            if (lo > 0 || g.closed) {
                vec3 sum = PathDirection(g.pts[(lo + n - 1) % n], a) + tangent;
                float sumSq = Math::Dot(sum, sum);
                if (sumSq >= 1e-12f) tangent = sum / Math::Sqrt(sumSq);
            }
        } else {
            double t = (s - g.cum[lo]) / (g.cum[hi] - g.cum[lo]);
            // Round only the final position, not the fraction along a long span.
            pos = vec3(float(double(a.x) + (double(b.x) - double(a.x)) * t),
                       float(double(a.y) + (double(b.y) - double(a.y)) * t),
                       float(double(a.z) + (double(b.z) - double(a.z)) * t));
        }
    }

    // errCode is "bad_value" for a non-positive or non-finite spacing, and
    // "limit_samples" when the grid needs more than maxSamples samples.
    array<double> SpacedS(PathGeom@ g, double spacingM, uint maxSamples, string &out errCode) {
        errCode = "";
        array<double> distances;
        if (!(spacingM > 0.0) || spacingM - spacingM != 0.0) {
            errCode = "bad_value";
            return distances;
        }
        if (g is null || !(g.length > 0.0)) return distances;
        for (uint i = 0; i <= maxSamples; i++) {
            double s = double(i) * spacingM;
            // Within kMinPathSpan of the length is the same point as the end:
            // the seam s = 0 on a closed path, the endpoint on an open one.
            bool atEnd = g.length - s < kMinPathSpan;
            if (atEnd && (g.closed || s - g.length >= kMinPathSpan)) break;
            // Signal an over-budget request rather than returning a partial grid.
            if (i == maxSamples) {
                errCode = "limit_samples";
                return {};
            }
            distances.InsertLast(atEnd ? g.length : s);
            if (atEnd) break;
        }
        return distances;
    }
}
