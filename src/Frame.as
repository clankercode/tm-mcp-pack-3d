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
        float radiusPx;    // projected radius in viewport px, max(radiusPxX, radiusPxY); spheres keep minRadiusPx × pxScale
        float radiusPxX;   // projected horizontal radius in viewport px (projection and viewport aspects differ)
        float radiusPxY;   // projected vertical radius in viewport px
        float distanceM;   // metres from cam.pos to center (0 without a camera or position)
        bool beyondMaxDistance; // a callout whose anchor is farther than maxDistanceM (spec 05 hiddenDistance)
        vec2 screen;       // projected centre (valid when w < 0)
        float w;           // Camera-convention w: < 0 in front
        float depth;       // metres in front of the camera along cam.dir
        vec4 color;        // sRGB, exactly o.color; the native producer converts to linear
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
            radiusPxX = 0;
            radiusPxY = 0;
            distanceM = 0;
            beyondMaxDistance = false;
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

        void CopyFrom(EvalObj@ e) {
            @o = e.o;
            @scene = e.scene;
            sceneSeq = e.sceneSeq;
            center = e.center;
            tangent = e.tangent;
            radius = e.radius;
            radiusPx = e.radiusPx;
            radiusPxX = e.radiusPxX;
            radiusPxY = e.radiusPxY;
            distanceM = e.distanceM;
            beyondMaxDistance = e.beyondMaxDistance;
            screen = e.screen;
            w = e.w;
            depth = e.depth;
            color = e.color;
            alpha = e.alpha;
            reveal = e.reveal;
            dashPhase = e.dashPhase;
            pulse = e.pulse;
            pulseAlpha = e.pulseAlpha;
            resolved = e.resolved;
            state = e.state;
            ghost = e.ghost;
            res = 2;
        }

        EvalObj@ Clone() {
            auto e = EvalObj();
            e.CopyFrom(this);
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
        CamSnap ownCam;         // the slot's camera, refilled by ReadCameraInto (no per-frame allocation)

        EvalObj@ Take() {
            if (used == pool.Length) pool.InsertLast(EvalObj());
            auto e = pool[used++];
            e.Reset();
            return e;
        }

        // Unused slots drop their object and scene handles, so closed scenes are not kept alive.
        void ReleaseUnused() {
            for (uint i = used; i < pool.Length; i++) {
                if (pool[i].o is null && pool[i].scene is null) break;
                pool[i].Reset();
            }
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

    // A closed scene's last evaluated objects, drawn while their alpha falls to 0 over fadeSec. The
    // stored EvalObjs are never published: each snapshot draws its own copies (CopyGhosts).
    class Ghost {
        float fadeSec;
        double startMs;       // the store's time when CloseScene ran
        string scope;
        uint epoch;
        array<EvalObj@> objs;
        array<float> base;
    }

    array<Ghost@> g_ghosts;   // oldest first
    uint g_ghostObjs = 0;     // objects held by g_ghosts

    uint GhostObjectCount() {
        return g_ghostObjs;
    }

    // Ghosts count against the live-object budget (spec 04 § Limits), so a snapshot never holds more
    // than kMaxObjectsTotal objects. The oldest ghosts are dropped first.
    void CapGhosts() {
        uint live = g_store.TotalObjects();
        uint budget = live >= kMaxObjectsTotal ? 0 : kMaxObjectsTotal - live;
        uint drop = 0;
        while (drop < g_ghosts.Length && g_ghostObjs > budget) g_ghostObjs -= g_ghosts[drop++].objs.Length;
        if (drop > 0) g_ghosts.RemoveRange(0, drop);
    }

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
                g.startMs = g_store.hasNow ? g_store.nowMs : double(Time::Now);
                g.scope = s.scope;
                g.epoch = s.epoch;
            }
            auto c = e.Clone();
            c.ghost = true;
            g.objs.InsertLast(c);
            g.base.InsertLast(e.alpha);
        }
        if (g is null) return;
        g_ghosts.InsertLast(g);
        g_ghostObjs += g.objs.Length;
        CapGhosts();
    }

    // Drops finished and stale ghosts, then appends this snapshot's own faded copies of the rest.
    void CopyGhosts(FrameSnapshot@ snap, double nowMs) {
        CapGhosts();
        uint keep = 0;
        for (uint gi = 0; gi < g_ghosts.Length; gi++) {
            auto g = g_ghosts[gi];
            double k = 1 - (nowMs - g.startMs) / FadeMs(g.fadeSec);
            if ((g.scope == "map" && g.epoch != g_store.epoch) || !(k > 0)) {
                g_ghostObjs -= g.objs.Length;
                continue;
            }
            if (k > 1) k = 1;
            for (uint j = 0; j < g.objs.Length; j++) {
                auto e = snap.Take();
                e.CopyFrom(g.objs[j]);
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
        g_ghostObjs = 0;
        g_seen.DeleteAll();
        g_bounds.DeleteAll();
        g_idCache.DeleteAll();
        @g_built = null;
    }

    // ---- Bounds -----------------------------------------------------------------------------------

    // Path bounding spheres, computed once per built PathGeom. Each scene's entry lists its paths by
    // id and is keyed by createdSeq; scenes that are no longer evaluated are evicted after every build.
    class PathBounds {
        PathGeom@ g;
        vec3 c;
        float r;
    }

    class SceneBounds {
        dictionary byId;
        uint stamp;
        uint revision;
    }

    dictionary g_bounds;      // SeqKey(createdSeq) → SceneBounds
    uint g_buildNo = 0;
    uint g_boundsLive = 0;    // scenes stamped this build

    uint BoundsCacheSize() {
        uint n = 0;
        auto keys = g_bounds.GetKeys();
        for (uint i = 0; i < keys.Length; i++) {
            auto sb = cast<SceneBounds>(g_bounds[keys[i]]);
            if (sb !is null) n += sb.byId.GetSize();
        }
        return n;
    }

    SceneBounds@ SceneBoundsOf(Scene@ s) {
        string key = SeqKey(s.createdSeq);
        SceneBounds@ sb = null;
        if (g_bounds.Exists(key)) @sb = cast<SceneBounds>(g_bounds[key]);
        if (sb is null) {
            @sb = SceneBounds();
            sb.revision = s.revision;
            @g_bounds[key] = sb;
        }
        if (sb.stamp != g_buildNo) {
            sb.stamp = g_buildNo;
            g_boundsLive++;
        }
        return sb;
    }

    PathBounds@ PathBoundsOf(PathObj@ p) {
        auto sb = SceneBoundsOf(g_ctx.scene);
        PathBounds@ b = null;
        if (sb.byId.Exists(p.id)) @b = cast<PathBounds>(sb.byId[p.id]);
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
            @sb.byId[p.id] = b;
        }
        return b;
    }

    // Keeps only the scenes evaluated this build, and drops paths a scene no longer has.
    void PruneBounds() {
        auto keys = g_bounds.GetKeys();
        if (keys.Length == g_boundsLive) return;
        for (uint i = 0; i < keys.Length; i++) {
            auto sb = cast<SceneBounds>(g_bounds[keys[i]]);
            if (sb is null || sb.stamp != g_buildNo) g_bounds.Delete(keys[i]);
        }
    }

    void PruneSceneBounds(Scene@ s, SceneBounds@ sb) {
        auto ids = sb.byId.GetKeys();
        for (uint i = 0; i < ids.Length; i++) {
            auto p = cast<PathObj>(s.Find(ids[i]));
            auto b = cast<PathBounds>(sb.byId[ids[i]]);
            if (p is null || b is null || p.geom !is b.g) sb.byId.Delete(ids[i]);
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
        SceneIds@ ids;
    }

    // id → index in scene.objects, built on a scene's first object anchor and kept until its revision
    // or object list changes. Keyed by createdSeq; evicted with the path bounds.
    class SceneIds {
        uint revision;
        uint count;
        dictionary index;
    }

    EvalCtx g_ctx;
    dictionary g_idCache;

    EvalObj@ EvalOf(const string &in id) {
        if (g_ctx.ids is null) {
            string key = SeqKey(g_ctx.scene.createdSeq);
            SceneIds@ ids = null;
            if (g_idCache.Exists(key)) @ids = cast<SceneIds>(g_idCache[key]);
            if (ids is null || ids.revision != g_ctx.scene.revision || ids.count != g_ctx.count) {
                @ids = SceneIds();
                ids.revision = g_ctx.scene.revision;
                ids.count = g_ctx.count;
                for (uint i = 0; i < g_ctx.count; i++) ids.index.Set(g_ctx.scene.objects[i].id, int64(i));
                @g_idCache[key] = ids;
            }
            @g_ctx.ids = ids;
        }
        int64 i;
        if (!g_ctx.ids.index.Get(id, i) || i < 0 || uint(i) >= g_ctx.count) return null;
        auto e = g_ctx.snap.objs[g_ctx.base + uint(i)];
        return e.o.id == id ? e : null;
    }

    void PruneIdCache() {
        if (g_idCache.GetSize() <= g_boundsLive) return;
        auto keys = g_idCache.GetKeys();
        for (uint i = 0; i < keys.Length; i++) {
            if (!g_bounds.Exists(keys[i])) g_idCache.Delete(keys[i]);
        }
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
                auto bounds = PathBoundsOf(p);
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

    // True when a sphere (camera-space depth z, lateral offset a along one axis, radius r) lies wholly
    // outside that axis's pair of side planes |a| = tan · z. The plane normals are (1, −tan)/√(1+tan²).
    bool OutsideSides(float a, float z, float r, float tanHalf) {
        return (Math::Abs(a) - tanHalf * z) > r * Math::Sqrt(1 + tanHalf * tanHalf);
    }

    // Screen classification (spec 01 § The frame pipeline, step 4). The bound is the object's bounding
    // sphere; callouts are points. World geometry is also tested against the far plane (spec 02).
    void Classify(EvalObj@ e, CamSnap@ cam) {
        e.radiusPx = 0;
        e.radiusPxX = 0;
        e.radiusPxY = 0;
        e.depth = 0;
        e.w = 0;
        e.screen = vec2();
        e.distanceM = 0;
        e.beyondMaxDistance = false;
        if (cam is null || !cam.ok) { e.state = kStNoCamera; return; }
        if (!e.o.visible) { e.state = kStHidden; return; }
        if (!e.resolved) { e.state = kStAnchorUnavailable; return; }
        auto callout = cast<CalloutObj>(e.o);
        vec3 rel = e.center - cam.pos;
        e.distanceM = rel.Length();
        // The distance rule is callout display, kept apart from the spatial state (spec 05 hiddenDistance).
        if (callout !is null) e.beyondMaxDistance = e.distanceM > callout.maxDistanceM;
        e.depth = Math::Dot(rel, cam.dir);
        float r = e.radius;
        float n = cam.nearZ;
        if (e.depth + r <= n) { e.state = kStBehind; return; }
        // Side planes, before projection: a bound crossing the near plane can still be wholly outside.
        float ax = Math::Dot(rel, cam.right), ay = Math::Dot(rel, cam.up);
        if (OutsideSides(ax, e.depth, r, cam.tanX) || OutsideSides(ay, e.depth, r, cam.tanY)) {
            // Centre pixels only when the centre is in front, for edge chips; the state stays offscreen.
            if (e.depth > n) ProjectInto(e, cam);
            e.state = kStOffscreen;
            return;
        }
        if (callout is null && e.depth - r >= cam.farZ) { e.state = kStOffscreen; return; }
        if (e.depth - r < n) { e.state = kStPartial; return; } // crosses the near plane: no centre pixels
        if (!ProjectInto(e, cam)) return;
        e.radiusPxX = r * cam.focalPxX / e.depth;
        e.radiusPxY = r * cam.focalPx / e.depth;
        auto sphere = cast<SphereObj>(e.o);
        if (sphere !is null) {
            float minPx = sphere.minRadiusPx * cam.pxScale;
            e.radiusPxX = Math::Max(e.radiusPxX, minPx);
            e.radiusPxY = Math::Max(e.radiusPxY, minPx);
        }
        e.radiusPx = Math::Max(e.radiusPxX, e.radiusPxY);
        float rx = e.radiusPxX, ry = e.radiusPxY;
        vec4 v = cam.viewport;
        float x0 = v.x, y0 = v.y, x1 = v.x + v.z, y1 = v.y + v.w;
        vec2 c = e.screen;
        if (c.x + rx < x0 || c.x - rx > x1 || c.y + ry < y0 || c.y - ry > y1) e.state = kStOffscreen;
        else if (callout is null && 2 * e.radiusPx < 1) e.state = kStTooSmall;
        else if (callout is null && e.depth + r > cam.farZ) e.state = kStPartial; // crosses the far plane
        else if (c.x - rx >= x0 && c.x + rx <= x1 && c.y - ry >= y0 && c.y + ry <= y1) e.state = kStOnscreen;
        else e.state = kStPartial;
    }

    // Projects e.center; on failure the pixels stay unset and the state says why: w = 0 or w > 0 for a
    // point in front is behind, a non-finite result is noCamera.
    bool ProjectInto(EvalObj@ e, CamSnap@ cam) {
        vec2 screen;
        float w;
        bool ok = ProjectCam(cam, e.center, screen, w);
        e.w = w;
        if (ok && w < 0) {
            e.screen = screen;
            return true;
        }
        e.screen = vec2();
        e.state = Finite(w) ? kStBehind : kStNoCamera;
        return false;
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
        // The setting is only the create-time default of scene.motion (spec 04 § Motion rules).
        g_ctx.reduced = s.motion == "reduced";
        @g_ctx.car = car;
        @g_ctx.ids = null;
        for (uint i = 0; i < n; i++) Resolve(snap.objs[base + i]);
        for (uint i = 0; i < n; i++) Classify(snap.objs[base + i], snap.cam);
        // A changed scene drops the bounds of paths it no longer has (once per revision).
        string key = SeqKey(s.createdSeq);
        if (g_bounds.Exists(key)) {
            auto sb = cast<SceneBounds>(g_bounds[key]);
            if (sb !is null && sb.revision != s.revision) {
                PruneSceneBounds(s, sb);
                sb.revision = s.revision;
            }
        }
        @g_ctx.snap = null;
        @g_ctx.scene = null;
        @g_ctx.car = null;
        @g_ctx.ids = null;
    }

    // Starts a snapshot in a free pool slot. cam null means no camera.
    FrameSnapshot@ BeginSnapshot(double nowMs) {
        g_buildNo++;
        g_boundsLive = 0;
        auto snap = NextSnapshot();
        snap.nowMs = nowMs;
        snap.objs.Resize(0);
        snap.used = 0;
        return snap;
    }

    FrameSnapshot@ FinishSnapshot(FrameSnapshot@ snap, double nowMs, CarPose@ car) {
        if (car is null) @car = g_noCar;
        CopyGhosts(snap, nowMs);
        for (uint i = 0; i < g_store.scenes.Length; i++) {
            auto s = g_store.scenes[i];
            if (s.visible) EvalScene(snap, s, nowMs, car);
        }
        snap.empty = snap.objs.IsEmpty();
        snap.ReleaseUnused();
        if (g_seen.GetSize() > g_store.scenes.Length + 64) PruneSeen();
        PruneBounds();
        PruneIdCache();
        @g_built = snap;
        return snap;
    }

    // The test seam: car null means no viewed car.
    FrameSnapshot@ BuildSnapshotWith(CamSnap@ cam, double nowMs, CarPose@ car) {
        auto snap = BeginSnapshot(nowMs);
        @snap.cam = cam is null ? g_noCam : cam;
        return FinishSnapshot(snap, nowMs, car);
    }

    FrameSnapshot@ BuildSnapshotWith(CamSnap@ cam, double nowMs) {
        g_liveCar.lazy = true;
        g_liveCar.read = false;
        return BuildSnapshotWith(cam, nowMs, g_liveCar);
    }

    bool AnyVisibleScene() {
        for (uint i = 0; i < g_store.scenes.Length; i++) {
            if (g_store.scenes[i].visible) return true;
        }
        return false;
    }

    // The camera is read into the slot's own CamSnap, and only when something is visible or fading
    // (spec 01: with nothing to draw, the pipeline does no work).
    FrameSnapshot@ BuildSnapshot() {
        double nowMs = double(Time::Now);
        auto snap = BeginSnapshot(nowMs);
        if (AnyVisibleScene() || !g_ghosts.IsEmpty()) {
            ReadCameraInto(snap.ownCam);
            @snap.cam = snap.ownCam;
        } else {
            @snap.cam = g_noCam;
        }
        g_liveCar.lazy = true;
        g_liveCar.read = false;
        return FinishSnapshot(snap, nowMs, g_liveCar);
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
