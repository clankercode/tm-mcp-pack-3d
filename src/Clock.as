namespace Draw3D {
    // Update(dt) milliseconds to seconds. Divides by 1000.0: Openplanet parses the literal 0.001 one
    // ulp high, so `dt × 0.001` would turn 250 ms into 0.25000000000000006 s.
    double MsToSec(float dtMs) {
        return double(dtMs) / 1000.0;
    }

    // One clock per scene (spec 04 § Playback). The evaluators below map its time to poses.
    class Clock {
        string state = "playing";
        double timeSec = 0;
        float rate = 1;

        // deltaSec is the frame time already converted from milliseconds.
        void Advance(double deltaSec) {
            if (state == "playing" && deltaSec > 0) timeSec += deltaSec * double(rate);
        }
    }

    // Math::Floor is float-only, which loses scene time; this is exact for |x| < 2^53.
    double FloorD(double x) {
        if (x != x || x >= 9.0e15 || x <= -9.0e15) return x;
        double t = double(int64(x));
        return t > x ? t - 1 : t;
    }

    // The traversal duration D (spec 04 § Playback): durationSec, or the followed path's sampled
    // length divided by speedMps. 0 when the path cannot be resolved.
    double FollowDuration(Scene@ s, SphereObj@ o) {
        if (o is null || o.follow is null) return 0;
        if (!o.follow.bySpeed) return double(o.follow.durationSec);
        if (s is null || !(o.follow.speedMps > 0)) return 0;
        auto target = cast<PathObj>(s.Find(o.follow.path));
        if (target is null || target.geom is null) return 0;
        return target.geom.length / double(o.follow.speedMps);
    }

    // Horizon: the maximum of delaySec + D over follows, and delaySec + durationSec over reveals.
    // Dashes and pulses never extend it, so a scene with neither follow nor reveal has horizon 0.
    double SceneHorizon(Scene@ s) {
        double h = 0;
        if (s is null) return h;
        for (uint i = 0; i < s.objects.Length; i++) {
            double end = 0;
            auto p = cast<PathObj>(s.objects[i]);
            if (p !is null && p.reveal !is null) end = double(p.reveal.delaySec) + double(p.reveal.durationSec);
            auto sphere = cast<SphereObj>(s.objects[i]);
            if (sphere !is null && sphere.follow !is null) end = double(sphere.follow.delaySec) + FollowDuration(s, sphere);
            if (end > h) h = end;
        }
        return h;
    }

    // inOut ease E(x) = x²(3 − 2x).
    float EaseInOut(float x) {
        return x * x * (3 - 2 * x);
    }

    // E⁻¹ by bisection on [0, 1]: 20 halvings leave an interval of 2^-20 < 1e-6.
    float EaseInOutInv(float y) {
        if (!(y > 0)) return 0;
        if (y >= 1) return 1;
        double lo = 0, hi = 1;
        for (int i = 0; i < 20; i++) {
            double mid = (lo + hi) / 2;
            if (mid * mid * (3 - 2 * mid) < double(y)) lo = mid;
            else hi = mid;
        }
        return float((lo + hi) / 2);
    }

    // Active time a = max(0, sceneTime − delaySec). Reduced motion floors it to multiples of D / 4;
    // the 1e-6 keeps a step that rounding leaves just short (seek t:1 at delaySec + D) on that step.
    double EvaluatedActive(double sceneTime, float delaySec, double D, bool reduced) {
        double a = sceneTime - double(delaySec);
        if (!(a > 0)) return 0;
        if (!reduced) return a;
        if (!(D > 0)) return 0;
        double step = D / 4;
        return FloorD(a / step + 1e-6) * step;
    }

    // The follow evaluator (spec 04 § Playback, normative): the position fraction f, so the sphere is
    // at sample(f × length). reverse is set on a pingpong return leg. secondary never stops it.
    float FollowFraction(SphereObj@ o, double sceneTime, double D, bool reduced, bool &out reverse) {
        reverse = false;
        if (o is null || o.follow is null) return 0;
        auto f = o.follow;
        // Zero active time (before and at delaySec): the startT pose directly, without steps 1-3.
        double raw = EvaluatedActive(sceneTime, f.delaySec, D, false);
        if (raw == 0 || !(D > 0)) return f.startT;
        bool inOut = f.ease == "inOut";
        double p0 = inOut ? double(EaseInOutInv(f.startT)) : double(f.startT);
        // once arrives at active time (1 − E⁻¹(startT)) × D and holds the end pose, also when reduced.
        if (f.loop == "once" && p0 + raw / D >= 1 - 1e-6) return 1;
        double a = reduced ? EvaluatedActive(sceneTime, f.delaySec, D, true) : raw;
        if (a == 0) return f.startT; // the first reduced-motion step
        double p = p0 + a / D;
        // A phase within 1e-6 of a whole traversal is exactly on it, so seek t:1 is deterministic.
        double whole = FloorD(p + 0.5);
        bool onWhole = p - whole <= 1e-6 && whole - p <= 1e-6;
        if (onWhole) p = whole;
        double q;
        if (f.loop == "once") {
            q = p < 1 ? p : 1;
        } else if (f.loop == "pingpong") {
            double r = p - 2 * FloorD(p / 2);
            reverse = r > 1;
            q = reverse ? 2 - r : r;
        } else {
            // A loop that has just completed a lap shows the end, as once does at its arrival.
            q = onWhole && p >= 1 ? 1 : p - FloorD(p);
        }
        return inOut ? EaseInOut(float(q)) : float(q);
    }

    // The visible share of a path, from its reveal `from` end (the renderer applies the direction).
    // Reduced motion shows nothing before delaySec + durationSec and everything from then on.
    float RevealFraction(PathObj@ o, double sceneTime, bool reduced) {
        if (o is null || o.reveal is null) return 1;
        double delay = double(o.reveal.delaySec), d = double(o.reveal.durationSec);
        if (reduced) return sceneTime >= delay + d ? 1 : 0;
        double a = sceneTime - delay;
        if (!(a > 0)) return 0;
        if (!(d > 0) || a >= d) return 1;
        return float(a / d);
    }

    // Dash scroll: how far the dash pattern has moved along the path, in metres, wrapped into
    // [0, onM + offM). Static (0) for secondary objects and reduced motion.
    float DashPhase(Obj@ o, Dash@ dash, double sceneTime, bool reduced) {
        if (dash is null || reduced || (o !is null && o.secondary)) return 0;
        double period = double(dash.onM) + double(dash.offM);
        if (!(period > 0) || dash.speedMps == 0) return 0;
        double s = sceneTime * double(dash.speedMps);
        double r = s - period * FloorD(s / period);
        return r >= 0 && r < period ? float(r) : 0;
    }

    // Ring pulse: the radius multiplier, growing from scale[0] to scale[1] over each period while
    // alpha falls from 1 to 0. Static rings (no pulse, secondary, reduced) are at 1 with alpha 1.
    float PulseScale(RingObj@ o, double sceneTime, bool reduced, float &out alpha) {
        alpha = 1;
        if (o is null || !o.pulse || o.secondary || reduced) return 1;
        double period = double(o.pulsePeriodSec);
        if (!(period > 0)) return 1;
        double u = sceneTime / period;
        u -= FloorD(u);
        if (!(u >= 0 && u < 1)) u = 0;
        alpha = float(1 - u);
        return float(double(o.pulseScale.x) + (double(o.pulseScale.y) - double(o.pulseScale.x)) * u);
    }
}
