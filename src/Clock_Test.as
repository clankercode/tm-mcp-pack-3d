#if DEV
namespace Tests {
    // A follow sphere built directly, so the evaluator is tested without a store.
    Draw3D::SphereObj@ ClkBall(const string &in loop, const string &in ease, float startT, float delaySec, float durationSec = 4) {
        auto o = Draw3D::SphereObj();
        o.id = "ball";
        o.kind = "sphere";
        @o.follow = Draw3D::FollowSpec();
        o.follow.path = "route";
        o.follow.loop = loop;
        o.follow.ease = ease;
        o.follow.startT = startT;
        o.follow.delaySec = delaySec;
        o.follow.durationSec = durationSec;
        return o;
    }

    float ClkFrac(Draw3D::SphereObj@ o, double sceneTime, bool reduced = false) {
        bool reverse;
        return Draw3D::FollowFraction(o, sceneTime, o.follow.durationSec, reduced, reverse);
    }

    double ClkTime(Draw3D::SceneStore@ store, const string &in name) {
        return double(GetQ(store, "mcp", name)["playback"]["timeSec"]);
    }

    [Test]
    void Advance_MsToSeconds(Tests::Context@ ctx) {
        Draw3D::Clock clock;
        clock.rate = 2;
        clock.Advance(Draw3D::MsToSec(250));
        if (clock.timeSec != 0.5) throw("Expected Update(250) at rate 2 to add exactly 0.5 s, got " + Text::Format("%.17g", clock.timeSec));
        // Through the store, as Update(dt) drives it: four 250 ms frames at rate 2.
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kRoute + "]")), "create");
        OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'rate','rate':2")), "rate");
        for (int i = 0; i < 4; i++) store.Tick(0, Draw3D::MsToSec(250));
        double t = ClkTime(store, "tour");
        if (t != 2.0) throw("Expected 4 x 250 ms at rate 2 to reach exactly 2 s, got " + Text::Format("%.17g", t));
    }

    [Test]
    void Paused_DoesNotAdvance(Tests::Context@ ctx) {
        Draw3D::Clock clock;
        clock.state = "manual";
        clock.Advance(1);
        if (clock.timeSec != 0) throw("Expected a manual clock to hold");
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("still", "'startPaused':true")), "create paused");
        store.Tick(0, 1);
        if (ClkTime(store, "still") != 0) throw("Expected a startPaused scene to stay at 0");
        OkOut(store.Create("mcp", CreateReq("tour")), "create playing");
        store.Tick(0, 0.5);
        OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'pause'")), "pause");
        store.Tick(0, 1);
        if (ClkTime(store, "tour") != 0.5) throw("Expected a paused scene to hold 0.5 s");
        OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'manual','timeSec':2")), "manual");
        store.Tick(0, 1);
        if (ClkTime(store, "tour") != 2) throw("Expected a manual scene to hold 2 s");
    }

    [Test]
    void Seek_T_UsesHorizon(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[{'id':'route','kind':'path','points':[[0,0,0],[10,0,0]],"
            "'reveal':{'durationSec':3,'delaySec':1}},{'id':'ball','kind':'sphere','follow':{'path':'route','durationSec':6,'delaySec':0.5}}]")), "create");
        auto res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','t':0.5")), "seek t");
        if (double(res["durationSec"]) != 6.5) throw("Expected horizon 6.5, got " + Json::Write(res));
        if (double(res["timeSec"]) != 3.25) throw("Expected t 0.5 to seek to 3.25 s, got " + Json::Write(res));
        @res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','t':1")), "seek t 1");
        if (double(res["timeSec"]) != 6.5) throw("Expected t 1 to seek to the horizon, got " + Json::Write(res));
    }

    [Test]
    void Seek_T_ZeroHorizonRejected(Tests::Context@ ctx) {
        // Dash scrolling and ring pulses animate, but only follow and reveal make a horizon.
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[{'id':'route','kind':'path','points':[[0,0,0],[10,0,0]],"
            "'dash':{'speedMps':2}},{'id':'r','kind':'ring','center':[0,0,0],'pulse':true}]")), "create");
        auto s = store.scenes[uint(store.IndexOf("mcp", "tour"))];
        if (Draw3D::SceneHorizon(s) != 0) throw("Expected horizon 0 without follow or reveal");
        ExpectErr(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','t':0.5")), "bad_value", "t", "t seek with horizon 0");
        if (Revision(store, "mcp", "tour") != 1) throw("Expected a rejected seek to keep revision 1");
        auto res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','timeSec':3")), "timeSec seek");
        if (double(res["timeSec"]) != 3) throw("Expected a timeSec seek to work at horizon 0");
    }

    [Test]
    void Seek_DoesNotChangeState(Tests::Context@ ctx) {
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kRoute + ",{'id':'ball','kind':'sphere','follow':{'path':'route'}}]")), "create");
        OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'rate','rate':0.5")), "rate");
        auto res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','timeSec':1.5")), "seek playing");
        if (string(res["state"]) != "playing" || double(res["rate"]) != 0.5) throw("Expected seek to keep playing at 0.5: " + Json::Write(res));
        OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'manual','timeSec':1")), "manual");
        @res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','t':0.25")), "seek manual");
        if (string(res["state"]) != "manual" || double(res["timeSec"]) != 1) throw("Expected seek to keep manual: " + Json::Write(res));
        OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'pause'")), "pause");
        @res = OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','t':0.5")), "seek paused");
        if (string(res["state"]) != "paused" || double(res["rate"]) != 0.5 || double(res["timeSec"]) != 2)
            throw("Expected seek to keep paused: " + Json::Write(res));
    }

    [Test]
    void Follow_StartTHalf_OnceArrivesAt(Tests::Context@ ctx) {
        auto o = ClkBall("once", "linear", 0.5f, 1);
        AssertNear(ClkFrac(o, 0), 0.5f, 1e-6f, "before the delay");
        AssertNear(ClkFrac(o, 2.0), 0.75f, 1e-6f, "at scene time 2");
        AssertNear(ClkFrac(o, 2.999), 0.99975f, 1e-6f, "just before arrival");
        AssertNear(ClkFrac(o, 3.0), 1, 0, "arrival at scene time 3");
        AssertNear(ClkFrac(o, 100), 1, 0, "holds the end pose");
        bool reverse = true;
        Draw3D::FollowFraction(o, 100, 4, false, reverse);
        if (reverse) throw("Expected once never to reverse");
    }

    [Test]
    void Follow_LoopStartT1_HoldsEndDuringDelay(Tests::Context@ ctx) {
        auto o = ClkBall("loop", "linear", 1, 2);
        AssertNear(ClkFrac(o, 0), 1, 0, "scene time 0");
        AssertNear(ClkFrac(o, 1.5), 1, 0, "inside the delay");
        AssertNear(ClkFrac(o, 2), 1, 0, "at the delay");
        AssertNear(ClkFrac(o, 3), 0.25f, 1e-6f, "wraps after the delay");
        AssertNear(ClkFrac(o, 0.5, true), 1, 0, "reduced, inside the delay");
        AssertNear(ClkFrac(o, 2.5, true), 1, 0, "reduced, first step");
    }

    [Test]
    void Follow_Pingpong_ReflectsAndReverses(Tests::Context@ ctx) {
        auto o = ClkBall("pingpong", "linear", 0, 0);
        bool reverse = true;
        AssertNear(Draw3D::FollowFraction(o, 1, 4, false, reverse), 0.25f, 1e-6f, "outbound");
        if (reverse) throw("Expected the outbound leg not to reverse");
        AssertNear(Draw3D::FollowFraction(o, 4, 4, false, reverse), 1, 0, "at the far end");
        if (reverse) throw("Expected r = 1 to count as outbound");
        AssertNear(Draw3D::FollowFraction(o, 6, 4, false, reverse), 0.5f, 1e-6f, "return leg");
        if (!reverse) throw("Expected reverse on the return leg");
        AssertNear(Draw3D::FollowFraction(o, 7.5, 4, false, reverse), 0.125f, 1e-6f, "late return leg");
        if (!reverse) throw("Expected reverse late on the return leg");
        AssertNear(Draw3D::FollowFraction(o, 9, 4, false, reverse), 0.25f, 1e-6f, "second lap");
        if (reverse) throw("Expected the second outbound leg not to reverse");
    }

    [Test]
    void Follow_InOut_InverseRoundTrip(Tests::Context@ ctx) {
        for (int i = 0; i <= 10; i++) {
            float y = float(i) / 10;
            AssertNear(Draw3D::EaseInOut(Draw3D::EaseInOutInv(y)), y, 1e-5f, "E(E^-1(" + y + "))");
        }
        AssertNear(Draw3D::EaseInOut(0.25f), 0.15625f, 1e-7f, "E(0.25)");
        AssertNear(Draw3D::EaseInOutInv(0.5f), 0.5f, 1e-6f, "E^-1(0.5)");
        AssertNear(Draw3D::EaseInOutInv(0.15625f), 0.25f, 1e-6f, "E^-1(0.15625)");
        // Closed form: E^-1(y) = 0.5 - sin(asin(1 - 2y) / 3), so E^-1(0.25) = 0.5 - sin(pi/18).
        AssertNear(Draw3D::EaseInOutInv(0.25f), 0.3263518f, 1e-6f, "E^-1(0.25)");
        // startT is a position: an inOut follow starts exactly there and moves on from it.
        auto o = ClkBall("once", "inOut", 0.25f, 0);
        AssertNear(ClkFrac(o, 0), 0.25f, 0, "inOut at startT");
        float f = ClkFrac(o, 0.01);
        if (!(f > 0.25f && f < 0.26f)) throw("Expected inOut to continue from startT, got " + f);
        // Arrival at (1 - E^-1(0.25)) x 4 = 2.6945927 s.
        AssertNear(ClkFrac(o, 2.6945927), 1, 1e-6f, "inOut once arrival");
    }

    [Test]
    void Follow_InOut_LoopAndPingpongPerTraversal(Tests::Context@ ctx) {
        // startT 0.84375 = E(0.75), so the phase starts at 0.75 and wraps after 1 s (D = 4).
        auto o = ClkBall("loop", "inOut", 0.84375f, 0);
        AssertNear(ClkFrac(o, 0.5), Draw3D::EaseInOut(0.875f), 1e-5f, "loop inOut before the wrap");
        AssertNear(ClkFrac(o, 2), 0.15625f, 1e-5f, "loop inOut across the wrap: E(0.25)");
        AssertNear(ClkFrac(o, 4), 0.84375f, 1e-5f, "loop inOut one lap on: back at startT");
        AssertNear(ClkFrac(o, 6), 0.15625f, 1e-5f, "loop inOut eases again each lap");
        @o = ClkBall("pingpong", "inOut", 0.84375f, 0);
        bool reverse;
        AssertNear(Draw3D::FollowFraction(o, 2, 4, false, reverse), 0.84375f, 1e-5f, "pingpong inOut return: E(0.75)");
        if (!reverse) throw("Expected the pingpong return leg to reverse");
        AssertNear(Draw3D::FollowFraction(o, 4, 4, false, reverse), 0.15625f, 1e-5f, "pingpong inOut late return: E(0.25)");
        if (!reverse) throw("Expected the late return leg to reverse");
        AssertNear(Draw3D::FollowFraction(o, 6, 4, false, reverse), 0.15625f, 1e-5f, "pingpong inOut next outbound: E(0.25)");
        if (reverse) throw("Expected the next outbound leg not to reverse");
    }

    [Test]
    void Follow_Loop_LargeTime(Tests::Context@ ctx) {
        auto o = ClkBall("loop", "linear", 0, 0);
        AssertNear(ClkFrac(o, 1000001), 0.25f, 1e-6f, "loop at t = 1e6 + 1");
        @o = ClkBall("pingpong", "linear", 0, 0);
        bool reverse;
        AssertNear(Draw3D::FollowFraction(o, 1000005, 4, false, reverse), 0.75f, 1e-6f, "pingpong at t = 1e6 + 5");
        if (!reverse) throw("Expected pingpong at t = 1e6 + 5 to be on the return leg");
    }

    [Test]
    void Reduced_SeekEnd_SpeedFollowWithDelay(Tests::Context@ ctx) {
        // 10 m at 12.5 m/s: D = 0.8. delaySec 1.3 is the float 1.2999999523, so the horizon is
        // 2.0999999523 and the active time at t:1 is 0.7999999999999998, just under D.
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'motion':'reduced','objects':[" + kRoute + ","
            "{'id':'ball','kind':'sphere','follow':{'path':'route','speedMps':12.5,'delaySec':1.3,'loop':'once','ease':'inOut'}},"
            "{'id':'ping','kind':'sphere','follow':{'path':'route','speedMps':12.5,'delaySec':1.3,'loop':'pingpong','ease':'inOut'}}]")), "create");
        OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','t':1")), "seek t 1");
        auto s = store.scenes[uint(store.IndexOf("mcp", "tour"))];
        if (s.motion != "reduced") throw("Expected a reduced-motion scene");
        array<string> ids = {"ball", "ping"};
        for (uint i = 0; i < ids.Length; i++) {
            auto o = cast<Draw3D::SphereObj>(s.Find(ids[i]));
            double D = Draw3D::FollowDuration(s, o);
            bool reverse;
            AssertNear(Draw3D::FollowFraction(o, s.clock.timeSec, D, true, reverse), 1, 0, ids[i] + " reduced at t:1");
            if (reverse) throw("Expected " + ids[i] + " at its far end to be outbound");
            AssertNear(Draw3D::FollowFraction(o, s.clock.timeSec, D, false, reverse), 1, 1e-6f, ids[i] + " normal at t:1");
        }
        // The documented arrival delaySec + (1 - E^-1(startT)) x D for startT 0.7 (float 0.69999999), D 4.
        AssertNear(ClkFrac(ClkBall("once", "linear", 0.7f, 0), 1.2, true), 1, 0, "reduced once at the documented arrival");
    }

    [Test]
    void Loop_SeekEnd_ShowsEnd(Tests::Context@ ctx) {
        // 10 m at 11 m/s after delaySec 0.7: the phase at t:1 is 1.0000000000000002, past the wrap.
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[" + kRoute + ","
            "{'id':'ball','kind':'sphere','follow':{'path':'route','speedMps':11,'delaySec':0.7}}]")), "create");
        OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'seek','t':1")), "seek t 1");
        auto s = store.scenes[uint(store.IndexOf("mcp", "tour"))];
        auto o = cast<Draw3D::SphereObj>(s.Find("ball"));
        bool reverse;
        AssertNear(Draw3D::FollowFraction(o, s.clock.timeSec, Draw3D::FollowDuration(s, o), false, reverse), 1, 0, "loop at t:1 just past the wrap");
        // The reduced-motion repro's times, where the phase lands just short of the wrap.
        auto b = ClkBall("loop", "linear", 0, 1.3f);
        AssertNear(Draw3D::FollowFraction(b, double(1.3f) + 0.8, 0.8, false, reverse), 1, 0, "loop at delay + D near the wrap");
        // An exact lap shows the end, as once does at its arrival; the next instant wraps.
        @b = ClkBall("loop", "linear", 0, 0);
        AssertNear(ClkFrac(b, 4), 1, 0, "loop after exactly one lap");
        AssertNear(ClkFrac(b, 8), 1, 0, "loop after exactly two laps");
        AssertNear(ClkFrac(b, 4.4), 0.1f, 1e-6f, "loop after the wrap");
        AssertNear(ClkFrac(b, 4, true), 1, 0, "reduced loop after exactly one lap");
    }

    [Test]
    void Pulse_PastFirstPeriod(Tests::Context@ ctx) {
        auto ring = Draw3D::RingObj(); // period 1.2, scale [0.5, 1.5]
        ring.pulse = true;
        float alpha;
        AssertNear(Draw3D::PulseScale(ring, 1.5, false, alpha), 0.75f, 1e-5f, "second period scale");
        AssertNear(alpha, 0.75f, 1e-5f, "second period alpha");
        AssertNear(Draw3D::PulseScale(ring, 12.9, false, alpha), 1.25f, 1e-5f, "eleventh period scale");
        AssertNear(alpha, 0.25f, 1e-5f, "eleventh period alpha");
        ring.pulsePeriodSec = 2;
        ring.pulseScale = vec2(1, 2);
        AssertNear(Draw3D::PulseScale(ring, 1000001, false, alpha), 1.5f, 1e-5f, "custom pulse at t = 1e6 + 1");
        AssertNear(alpha, 0.5f, 1e-5f, "custom pulse alpha at t = 1e6 + 1");
    }

    [Test]
    void Reduced_QuarterSteps(Tests::Context@ ctx) {
        auto o = ClkBall("loop", "linear", 0, 0);
        AssertNear(ClkFrac(o, 2.4), 0.6f, 1e-6f, "normal at 2.4");
        AssertNear(ClkFrac(o, 2.4, true), 0.5f, 0, "reduced at 2.4");
        AssertNear(ClkFrac(o, 0.9, true), 0, 0, "reduced first step holds startT");
        if (Draw3D::EvaluatedActive(2.4, 0, 4, true) != 2) throw("Expected active 2.4 to floor to 2");
        if (Draw3D::EvaluatedActive(2.4, 0, 4, false) != 2.4) throw("Expected normal active time 2.4");
        if (Draw3D::EvaluatedActive(0.5, 1, 4, false) != 0) throw("Expected active time 0 before the delay");
        if (Draw3D::EvaluatedActive(3.5, 1, 4, true) != 2) throw("Expected reduced active time from the delay");
        // Quantised time still runs through the easing.
        @o = ClkBall("once", "inOut", 0, 0);
        AssertNear(ClkFrac(o, 3.2, true), 0.84375f, 1e-6f, "reduced inOut at E(0.75)");
        // once shows its end pose from the arrival time, even between steps.
        @o = ClkBall("once", "linear", 0.3f, 0);
        AssertNear(ClkFrac(o, 2.79, true), 0.8f, 1e-6f, "reduced once before arrival");
        AssertNear(ClkFrac(o, 2.8, true), 1, 0, "reduced once at arrival");
        // Reversal keeps its meaning.
        @o = ClkBall("pingpong", "linear", 0, 0);
        bool reverse;
        AssertNear(Draw3D::FollowFraction(o, 6.9, 4, true, reverse), 0.5f, 1e-6f, "reduced pingpong");
        if (!reverse) throw("Expected reduced pingpong to reverse on the return leg");
    }

    [Test]
    void Reduced_RevealAllOrNothing(Tests::Context@ ctx) {
        auto p = Draw3D::PathObj();
        AssertNear(Draw3D::RevealFraction(p, 0, true), 1, 0, "no reveal is fully shown");
        @p.reveal = Draw3D::RevealSpec();
        p.reveal.durationSec = 2;
        p.reveal.delaySec = 1;
        AssertNear(Draw3D::RevealFraction(p, 0.5, false), 0, 0, "normal before the delay");
        AssertNear(Draw3D::RevealFraction(p, 2, false), 0.5f, 1e-6f, "normal halfway");
        AssertNear(Draw3D::RevealFraction(p, 5, false), 1, 0, "normal after");
        AssertNear(Draw3D::RevealFraction(p, 2, true), 0, 0, "reduced halfway");
        AssertNear(Draw3D::RevealFraction(p, 2.999, true), 0, 0, "reduced just before");
        AssertNear(Draw3D::RevealFraction(p, 3, true), 1, 0, "reduced at delay + duration");
        AssertNear(Draw3D::RevealFraction(p, 50, true), 1, 0, "reduced after");
    }

    [Test]
    void Secondary_StopsDashNotFollow(Tests::Context@ ctx) {
        auto path = Draw3D::PathObj();
        auto dash = Draw3D::Dash(); // onM 2, offM 1.5, speedMps 2: period 3.5
        AssertNear(Draw3D::DashPhase(path, dash, 1, false), 2, 1e-6f, "primary dash at 1 s");
        AssertNear(Draw3D::DashPhase(path, dash, 2, false), 0.5f, 1e-6f, "primary dash wraps");
        AssertNear(Draw3D::DashPhase(path, dash, 2, true), 0, 0, "reduced dash is static");
        dash.speedMps = -2;
        AssertNear(Draw3D::DashPhase(path, dash, 1, false), 1.5f, 1e-6f, "negative speed wraps into the period");
        path.secondary = true;
        AssertNear(Draw3D::DashPhase(path, dash, 1, false), 0, 0, "secondary dash is static");

        auto ring = Draw3D::RingObj();
        ring.pulse = true;
        float alpha;
        AssertNear(Draw3D::PulseScale(ring, 0.3, false, alpha), 0.75f, 1e-5f, "primary pulse scale");
        AssertNear(alpha, 0.75f, 1e-5f, "primary pulse alpha");
        AssertNear(Draw3D::PulseScale(ring, 0.3, true, alpha), 1, 0, "reduced pulse at base radius");
        AssertNear(alpha, 1, 0, "reduced pulse alpha");
        ring.secondary = true;
        AssertNear(Draw3D::PulseScale(ring, 0.3, false, alpha), 1, 0, "secondary pulse at base radius");

        auto o = ClkBall("loop", "linear", 0, 0);
        float primary = ClkFrac(o, 1);
        o.secondary = true;
        AssertNear(ClkFrac(o, 1), primary, 0, "secondary follow");
        AssertNear(primary, 0.25f, 1e-6f, "follow keeps moving");
        @path.reveal = Draw3D::RevealSpec();
        path.reveal.durationSec = 2;
        AssertNear(Draw3D::RevealFraction(path, 1, false), 0.5f, 1e-6f, "secondary reveal grows");
    }

    [Test]
    void Horizon_IsMaxDelayPlusD(Tests::Context@ ctx) {
        // route is 10 m: ball1 6 (1 + 10/2), ball2 5 (2 + 3), reveal 6.5 (0.5 + 6).
        auto store = Draw3D::SceneStore();
        OkOut(store.Create("mcp", CreateReq("tour", "'objects':[{'id':'route','kind':'path','points':[[0,0,0],[10,0,0]],"
            "'reveal':{'durationSec':6,'delaySec':0.5}},"
            "{'id':'ball1','kind':'sphere','follow':{'path':'route','speedMps':2,'delaySec':1,'loop':'pingpong','startT':0.5}},"
            "{'id':'ball2','kind':'sphere','follow':{'path':'route','durationSec':3,'delaySec':2}}]")), "create");
        auto s = store.scenes[uint(store.IndexOf("mcp", "tour"))];
        if (Draw3D::SceneHorizon(s) != 6.5) throw("Expected the reveal horizon 6.5, got " + Draw3D::SceneHorizon(s));
        auto ball1 = cast<Draw3D::SphereObj>(s.Find("ball1"));
        if (Draw3D::FollowDuration(s, ball1) != 5) throw("Expected D = 10 m / 2 m/s = 5");
        OkOut(store.SetPlayback("mcp", SceneReq("tour", "'action':'rate','rate':2")), "rate");
        OkOut(store.Apply("mcp", SceneReq("tour", "'ops':[{'op':'patch','id':'ball1','set':{'follow.speedMps':0.5}}]")), "patch speed");
        @s = store.scenes[uint(store.IndexOf("mcp", "tour"))];
        if (Draw3D::SceneHorizon(s) != 21) throw("Expected the speed horizon 1 + 10/0.5 = 21, got " + Draw3D::SceneHorizon(s));
        if (double(GetQ(store, "mcp", "tour")["playback"]["durationSec"]) != 21) throw("Expected GetScene durationSec 21");
    }
}
#endif
