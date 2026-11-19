namespace Draw3D {
    // The frame snapshot (spec 01 § The frame pipeline, steps 2–4): the camera, then every visible object
    // evaluated in world space (anchors, follow pose, reveal, dash, pulse, fades) and classified on screen.

    // Object states, as spec 05 § InspectScene names them, plus beyondMaxDistance for callouts.
    const string kStOnscreen = "onscreen";
    const string kStPartial = "partial";
    const string kStOffscreen = "offscreen";
    const string kStBehind = "behind";
    const string kStTooSmall = "tooSmall";
    const string kStHidden = "hidden";
    const string kStAnchorUnavailable = "anchorUnavailable";
    const string kStNoCamera = "noCamera";
    const string kStBeyondMaxDistance = "beyondMaxDistance";

    const float kSecondaryAlpha = 0.6f; // spec 04 § Objects: emphasis secondary

    // The viewed car (VehicleState::ViewingPlayerState: Position, Dir, Up, Left). The live pose is read
    // on first use in a frame, so frames without car anchors never touch VehicleState.
    class CarPose {
        bool ok;
        vec3 pos, dir, up, left;
        bool lazy;
        bool read;

        bool Get() {
            if (lazy && !read) {
                read = true;
                ok = false;
                auto vis = VehicleState::ViewingPlayerState();
                if (vis !is null) {
                    pos = vis.Position;
                    dir = vis.Dir;
                    up = vis.Up;
                    left = vis.Left;
                    ok = Finite(pos) && Finite(dir) && Finite(up) && Finite(left);
                }
            }
            return ok;
        }
    }

    class EvalObj {
        Obj@ o;
        Scene@ scene;
        uint64 sceneSeq;
        vec3 center;       // box/path bounds centre, sphere/ring centre, callout anchor (world)
        vec3 tangent;      // a following sphere's direction of travel
        float radius;      // bounding-sphere radius in metres (0 for callouts)
        float radiusPx;    // projected radius in viewport px; spheres keep minRadiusPx × pxScale
        vec2 screen;       // projected centre (valid when w < 0)
        float w;           // Camera-convention w: < 0 in front
        float depth;       // metres in front of the camera along cam.dir
        vec4 color;
        float alpha;       // opacity × emphasis × fade; the drawn alpha is color.w × alpha
        float reveal;      // path visible fraction from reveal.from
        float dashPhase;   // metres
        float pulse;       // ring pulse radius multiplier
        float pulseAlpha;  // ring pulse alpha
        bool resolved;     // position known this frame (anchor, follow, geometry)
        string state;
        bool ghost;        // a closed scene's last state, fading out
        int res;           // 0 pending, 1 resolving, 2 done

        void Reset() {
            @o = null;
            @scene = null;
            sceneSeq = 0;
            center = vec3();
            tangent = vec3(1, 0, 0);
            radius = 0;
            radiusPx = 0;
            screen = vec2();
            w = 0;
            depth = 0;
            color = vec4();
            alpha = 1;
            reveal = 1;
            dashPhase = 0;
            pulse = 1;
            pulseAlpha = 1;
            resolved = false;
            state = "";
            ghost = false;
            res = 0;
        }

        EvalObj@ Clone() {
            auto e = EvalObj();
            @e.o = o;
            @e.scene = scene;
            e.sceneSeq = sceneSeq;
            e.center = center;
            e.tangent = tangent;
            e.radius = radius;
            e.radiusPx = radiusPx;
            e.screen = screen;
            e.w = w;
            e.depth = depth;
            e.color = color;
            e.alpha = alpha;
            e.reveal = reveal;
            e.dashPhase = dashPhase;
            e.pulse = pulse;
            e.pulseAlpha = pulseAlpha;
            e.resolved = resolved;
            e.state = state;
            e.ghost = ghost;
            e.res = 2;
            return e;
        }
    }

    // Snapshots are pooled with their EvalObjs. A snapshot stays intact while it is g_snap or
    // g_lastDrawnSnap, or until two newer snapshots have been built.
    class FrameSnapshot {
        CamSnap@ cam;
        array<EvalObj@> objs;   // ghosts first, then visible scenes in draw order
        bool empty = true;
        double nowMs;
        array<EvalObj@> pool;
        uint used;

        EvalObj@ Take() {
            if (used == pool.Length) pool.InsertLast(EvalObj());
            auto e = pool[used++];
            e.Reset();
            return e;
        }
    }

    FrameSnapshot@ g_snap;
    FrameSnapshot@ g_lastDrawnSnap;
    FrameSnapshot@ g_built;           // the last snapshot built, which closing scenes copy ghosts from
    array<FrameSnapshot@> g_snapPool(4);
    uint g_snapNext = 0;
    CamSnap@ g_noCam = CamSnap();
    CarPose@ g_noCar = CarPose();
    CarPose@ g_liveCar = CarPose();

    FrameSnapshot@ NextSnapshot() {
        for (uint k = 0; k < g_snapPool.Length; k++) {
            uint i = (g_snapNext + k) % g_snapPool.Length;
            auto s = g_snapPool[i];
            if (s is null) {
                @s = FrameSnapshot();
                @g_snapPool[i] = s;
            } else if (s is g_snap || s is g_lastDrawnSnap || s is g_built) {
                continue;
            }
            g_snapNext = i + 1;
            return s;
        }
        return FrameSnapshot();
    }

    string SeqKey(uint64 seq) {
        return "" + seq;
    }

    // ---- Fades ------------------------------------------------------------------------------------

    // fade is a float (0.2f is not 0.2), so its duration is rounded to whole ms and fades end exactly.
    double FadeMs(float fadeSec) {
        return FloorD(double(fadeSec) * 1000.0 + 0.5);
    }

    // First-snapshot time per scene (createdSeq), for the fade-in when a scene appears.
    dictionary g_seen;

    float FadeIn(Scene@ s, double nowMs) {
        if (!(s.fade > 0)) return 1;
        string key = SeqKey(s.createdSeq);
        double first = nowMs;
        if (!g_seen.Get(key, first)) g_seen.Set(key, nowMs);
        double k = (nowMs - first) / FadeMs(s.fade);
        return k >= 1 ? 1.0f : k > 0 ? float(k) : 0.0f;
    }

    void PruneSeen() {
        dictionary live;
        for (uint i = 0; i < g_store.scenes.Length; i++) live.Set(SeqKey(g_store.scenes[i].createdSeq), true);
        auto keys = g_seen.GetKeys();
        for (uint i = 0; i < keys.Length; i++) {
            if (!live.Exists(keys[i])) g_seen.Delete(keys[i]);
        }
    }

    // A closed scene's last evaluated objects, drawn while their alpha falls to 0 over fadeSec.
    class Ghost {
        float fadeSec;
        double startMs = -1;  // set by the first snapshot after the close
        string scope;
        uint epoch;
        array<EvalObj@> objs;
        array<float> base;
    }

    array<Ghost@> g_ghosts;

    // Called by SceneStore.Close before a scene leaves the store (spec 05 § CreateScene: fade). TTL
    // expiry, epoch changes and owner loss remove marks at once, so they do not call it.
    void FadeOut(Scene@ s) {
        if (s is null) return;
        g_seen.Delete(SeqKey(s.createdSeq));
        if (!(s.fade > 0) || g_built is null) return;
        Ghost@ g = null;
        for (uint i = 0; i < g_built.objs.Length; i++) {
            auto e = g_built.objs[i];
            if (e.ghost || e.sceneSeq != s.createdSeq) continue;
            if (g is null) {
                @g = Ghost();
                g.fadeSec = s.fade;
                g.scope = s.scope;
                g.epoch = s.epoch;
            }
            auto c = e.Clone();
            c.ghost = true;
            g.objs.InsertLast(c);
            g.base.InsertLast(e.alpha);
        }
        if (g !is null) g_ghosts.InsertLast(g);
    }

    void UpdateGhosts(FrameSnapshot@ snap, double nowMs) {
        uint keep = 0;
        for (uint gi = 0; gi < g_ghosts.Length; gi++) {
            auto g = g_ghosts[gi];
            if (g.scope == "map" && g.epoch != g_store.epoch) continue;
            if (g.startMs < 0) g.startMs = nowMs;
            double k = 1 - (nowMs - g.startMs) / FadeMs(g.fadeSec);
            if (!(k > 0)) continue;
            if (k > 1) k = 1;
            for (uint j = 0; j < g.objs.Length; j++) {
                auto e = g.objs[j];
                e.alpha = g.base[j] * float(k);
                Classify(e, snap.cam);
                snap.objs.InsertLast(e);
            }
            @g_ghosts[keep++] = g;
        }
        g_ghosts.Resize(keep);
    }

    // Test support: forget ghosts, fade-in times and caches.
    void ClearFrameState() {
        g_ghosts.Resize(0);
        g_seen.DeleteAll();
        g_bounds.DeleteAll();
        @g_built = null;
    }

    // ---- Bounds -----------------------------------------------------------------------------------

    // Path bounding spheres, computed once per built PathGeom and dropped after kBoundsKeepFrames unused.
    class PathBounds {
        PathGeom@ g;
        vec3 c;
        float r;
        uint stamp;
    }

    dictionary g_bounds;
    uint g_buildNo = 0;
    const uint kBoundsKeepFrames = 300;

    PathBounds@ PathBoundsOf(PathObj@ p, uint64 seq) {
        string key = SeqKey(seq) + "/" + p.id;
        PathBounds@ b = null;
        if (g_bounds.Exists(key)) @b = cast<PathBounds>(g_bounds[key]);
        if (b is null || b.g !is p.geom) {
            @b = PathBounds();
            @b.g = p.geom;
            auto pts = p.geom.pts;
            if (pts.Length > 0) {
                vec3 lo = pts[0], hi = pts[0];
                for (uint i = 1; i < pts.Length; i++) {
                    vec3 q = pts[i];
                    lo = vec3(Math::Min(lo.x, q.x), Math::Min(lo.y, q.y), Math::Min(lo.z, q.z));
                    hi = vec3(Math::Max(hi.x, q.x), Math::Max(hi.y, q.y), Math::Max(hi.z, q.z));
                }
                b.c = (lo + hi) * 0.5f;
                b.r = (hi - lo).Length() * 0.5f;
            }
            @g_bounds[key] = b;
        }
        b.stamp = g_buildNo;
        return b;
    }

    void PruneBounds() {
        auto keys = g_bounds.GetKeys();
        for (uint i = 0; i < keys.Length; i++) {
            auto b = cast<PathBounds>(g_bounds[keys[i]]);
            if (b is null || g_buildNo - b.stamp > kBoundsKeepFrames) g_bounds.Delete(keys[i]);
        }
    }

    // Oriented box rotation: yaw about +Y, then pitch about +X, then roll about +Z.
    mat4 BoxRotation(BoxObj@ b) {
        return mat4::Rotate(Math::ToRad(b.yawDeg), vec3(0, 1, 0)) * mat4::Rotate(Math::ToRad(b.pitchDeg), vec3(1, 0, 0))
            * mat4::Rotate(Math::ToRad(b.rollDeg), vec3(0, 0, 1));
    }

    vec3 BoxTop(BoxObj@ b) {
        if (!b.oriented) return vec3((b.min.x + b.max.x) * 0.5f, b.max.y, (b.min.z + b.max.z) * 0.5f);
        vec4 up = BoxRotation(b) * vec4(0, 1, 0, 0);
        return b.center + vec3(up.x, up.y, up.z) * (b.size.y * 0.5f);
    }

    // ---- Evaluation -------------------------------------------------------------------------------

    class EvalCtx {
        FrameSnapshot@ snap;
        Scene@ scene;
        uint base;
        uint count;
        double t;
        bool reduced;
        CarPose@ car;
        bool idsReady;
    }

    EvalCtx g_ctx;
    dictionary g_idIndex; // id → index within the current scene, built on the first object anchor

    EvalObj@ EvalOf(const string &in id) {
        if (!g_ctx.idsReady) {
            g_idIndex.DeleteAll();
            for (uint i = 0; i < g_ctx.count; i++) g_idIndex.Set(g_ctx.snap.objs[g_ctx.base + i].o.id, int64(i));
            g_ctx.idsReady = true;
        }
        int64 i;
        if (!g_idIndex.Get(id, i) || i < 0 || uint(i) >= g_ctx.count) return null;
        return g_ctx.snap.objs[g_ctx.base + uint(i)];
    }

    bool ResolveAnchor(Anchor@ a, int depth, vec3 &out p) {
        p = vec3();
        if (a is null) return false;
        if (a.type == "point") {
            p = a.point;
            return true;
        }
        if (a.type == "car") {
            auto car = g_ctx.car;
            if (car is null || !car.Get()) return false;
            if (a.frame == "car") p = car.pos + car.left * a.offset.x + car.up * a.offset.y + car.dir * a.offset.z;
            else p = car.pos + a.offset;
            return true;
        }
        if (a.type != "object") return false;
        auto target = EvalOf(a.object);
        if (target is null) return false;
        Resolve(target, depth + 1);
        // A hidden target makes its dependents unavailable (spec 05 § Callout display).
        if (!target.resolved || !target.o.visible) return false;
        if (a.at == "top") {
            auto box = cast<BoxObj>(target.o);
            if (box is null) return false;
            p = BoxTop(box);
            return true;
        }
        if (a.at == "start" || a.at == "end" || a.at == "t") {
            auto path = cast<PathObj>(target.o);
            if (path is null || path.geom is null) return false;
            double s = a.at == "start" ? 0.0 : a.at == "end" ? path.geom.length : double(a.t) * path.geom.length;
            vec3 tangent;
            Sample(path.geom, s, p, tangent);
            return true;
        }
        p = target.center;
        return true;
    }

    // Resolves e and, first, whatever it is anchored to, so a chain reads this frame's positions.
    void Resolve(EvalObj@ e, int depth = 0) {
        if (e.res == 2) return;
        if (e.res == 1 || depth > int(kMaxRefLinks) + 1) return; // a cycle (rejected at commit) stays unresolved
        e.res = 1;
        auto o = e.o;
        double t = g_ctx.t;
        bool reduced = g_ctx.reduced;
        if (o.kind == "box") {
            auto b = cast<BoxObj>(o);
            if (b.oriented) {
                e.center = b.center;
                e.radius = b.size.Length() * 0.5f;
            } else {
                e.center = (b.min + b.max) * 0.5f;
                e.radius = (b.max - b.min).Length() * 0.5f;
            }
            e.dashPhase = DashPhase(o, b.outlineDash, t, reduced);
            e.resolved = true;
        } else if (o.kind == "path") {
            auto p = cast<PathObj>(o);
            if (p.geom !is null && p.geom.pts.Length > 0) {
                auto bounds = PathBoundsOf(p, e.sceneSeq);
                e.center = bounds.c;
                e.radius = bounds.r;
                e.resolved = true;
            }
            e.reveal = RevealFraction(p, t, reduced);
            e.dashPhase = DashPhase(o, p.dash, t, reduced);
        } else if (o.kind == "sphere") {
            auto s = cast<SphereObj>(o);
            e.radius = s.radiusM;
            if (s.hasCenter) {
                e.center = s.center;
                e.resolved = true;
            } else if (s.follow !is null) {
                auto path = cast<PathObj>(g_ctx.scene.Find(s.follow.path));
                if (path !is null && path.geom !is null && path.geom.pts.Length > 0) {
                    bool reverse;
                    float f = FollowFraction(s, t, FollowDuration(g_ctx.scene, s), reduced, reverse);
                    vec3 pos, tangent;
                    Sample(path.geom, double(f) * path.geom.length, pos, tangent);
                    e.center = pos;
                    e.tangent = reverse ? tangent * -1.0f : tangent;
                    e.resolved = true;
                }
            } else {
                vec3 p;
                e.resolved = ResolveAnchor(s.anchor, depth, p);
                e.center = p;
            }
        } else if (o.kind == "ring") {
            auto r = cast<RingObj>(o);
            float pulseAlpha;
            e.pulse = PulseScale(r, t, reduced, pulseAlpha);
            e.pulseAlpha = pulseAlpha;
            e.radius = r.radiusM * Math::Max(1.0f, e.pulse);
            if (r.hasCenter) {
                e.center = r.center;
                e.resolved = true;
            } else {
                vec3 p;
                e.resolved = ResolveAnchor(r.anchor, depth, p);
                e.center = p;
            }
        } else if (o.kind == "callout") {
            vec3 p;
            e.resolved = ResolveAnchor(cast<CalloutObj>(o).anchor, depth, p);
            e.center = p;
        }
        if (e.resolved && !Finite(e.center)) e.resolved = false;
        e.res = 2;
    }

    // Screen classification (spec 01 § The frame pipeline, step 4).
    void Classify(EvalObj@ e, CamSnap@ cam) {
        e.radiusPx = 0;
        e.depth = 0;
        e.w = 0;
        if (cam is null || !cam.ok) { e.state = kStNoCamera; return; }
        if (!e.o.visible) { e.state = kStHidden; return; }
        if (!e.resolved) { e.state = kStAnchorUnavailable; return; }
        auto callout = cast<CalloutObj>(e.o);
        vec3 rel = e.center - cam.pos;
        if (callout !is null && rel.Length() > callout.maxDistanceM) { e.state = kStBeyondMaxDistance; return; }
        e.depth = Math::Dot(rel, cam.dir);
        vec2 screen;
        float w;
        ProjectCam(cam, e.center, screen, w);
        e.screen = screen;
        e.w = w;
        float r = e.radius;
        if (e.depth + r <= cam.nearZ) { e.state = kStBehind; return; }
        if (e.depth - r < cam.nearZ) { e.state = kStPartial; return; } // crosses the near plane
        e.radiusPx = r * cam.focalPx / e.depth;
        auto sphere = cast<SphereObj>(e.o);
        if (sphere !is null) e.radiusPx = Math::Max(e.radiusPx, sphere.minRadiusPx * cam.pxScale);
        float rp = e.radiusPx;
        vec4 v = cam.viewport;
        float x0 = v.x, y0 = v.y, x1 = v.x + v.z, y1 = v.y + v.w;
        vec2 c = e.screen;
        if (c.x + rp < x0 || c.x - rp > x1 || c.y + rp < y0 || c.y - rp > y1) e.state = kStOffscreen;
        else if (callout is null && 2 * rp < 1) e.state = kStTooSmall;
        else if (c.x - rp >= x0 && c.x + rp <= x1 && c.y - rp >= y0 && c.y + rp <= y1) e.state = kStOnscreen;
        else e.state = kStPartial;
    }

    void EvalScene(FrameSnapshot@ snap, Scene@ s, double nowMs, CarPose@ car) {
        uint base = snap.objs.Length;
        uint n = s.objects.Length;
        float fade = FadeIn(s, nowMs);
        for (uint i = 0; i < n; i++) {
            auto o = s.objects[i];
            auto e = snap.Take();
            @e.o = o;
            @e.scene = s;
            e.sceneSeq = s.createdSeq;
            e.color = o.color;
            e.alpha = o.opacity * (o.secondary ? kSecondaryAlpha : 1.0f) * fade;
            snap.objs.InsertLast(e);
        }
        @g_ctx.snap = snap;
        @g_ctx.scene = s;
        g_ctx.base = base;
        g_ctx.count = n;
        g_ctx.t = s.clock.timeSec;
        g_ctx.reduced = ReduceMotion || s.motion == "reduced";
        @g_ctx.car = car;
        g_ctx.idsReady = false;
        for (uint i = 0; i < n; i++) Resolve(snap.objs[base + i]);
        for (uint i = 0; i < n; i++) Classify(snap.objs[base + i], snap.cam);
        @g_ctx.snap = null;
        @g_ctx.scene = null;
        @g_ctx.car = null;
    }

    // The test seam: car null means no viewed car.
    FrameSnapshot@ BuildSnapshotWith(CamSnap@ cam, double nowMs, CarPose@ car) {
        g_buildNo++;
        auto snap = NextSnapshot();
        if (cam is null) @snap.cam = g_noCam;
        else @snap.cam = cam;
        snap.nowMs = nowMs;
        snap.objs.Resize(0);
        snap.used = 0;
        if (car is null) @car = g_noCar;
        UpdateGhosts(snap, nowMs);
        for (uint i = 0; i < g_store.scenes.Length; i++) {
            auto s = g_store.scenes[i];
            if (s.visible) EvalScene(snap, s, nowMs, car);
        }
        snap.empty = snap.objs.IsEmpty();
        if (g_seen.GetSize() > g_store.scenes.Length + 64) PruneSeen();
        if (g_buildNo % kBoundsKeepFrames == 0) PruneBounds();
        @g_built = snap;
        return snap;
    }

    FrameSnapshot@ BuildSnapshotWith(CamSnap@ cam, double nowMs) {
        g_liveCar.lazy = true;
        g_liveCar.read = false;
        return BuildSnapshotWith(cam, nowMs, g_liveCar);
    }

    // With no scene and no ghost there is nothing to evaluate, so the camera is not read (spec 01).
    FrameSnapshot@ BuildSnapshot() {
        CamSnap@ cam = g_noCam;
        if (!g_store.scenes.IsEmpty() || !g_ghosts.IsEmpty()) @cam = ReadCamera();
        return BuildSnapshotWith(cam, double(Time::Now));
    }

    // Task 11 submits the packet here.
    void Publish() {}

    // Runs in the UpdateSceneEngine context, started from Main().
    void PublishLoop() {
        while (true) {
            ReconcileEpoch();
            @g_snap = BuildSnapshot();
            Publish();
            yield();
        }
    }
}
