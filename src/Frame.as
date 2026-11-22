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
    const string kStLayerUnavailable = "layerUnavailable"; // a world scene that is being skipped (R77)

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

    // Per-scene frame state, kept in g_caches sorted by createdSeq (store order), so a build finds each
    // scene's entry by walking both lists together: no string keys and no per-frame allocation. Entries
    // of scenes that left the store are dropped by the same walk.
    class SceneCache {
        uint64 seq;
        double firstMs = -1;     // first snapshot time, for the fade-in when the scene appears
        uint boundsRevision;     // the revision whose removed paths were last dropped from bounds
        dictionary bounds;       // path id → PathBounds
        SceneIds@ ids;           // id → index, built on the scene's first object anchor
    }

    array<SceneCache@> g_caches;
    uint g_cacheCursor = 0;      // the walk position within g_caches during a build

    uint SceneCacheCount() {
        return g_caches.Length;
    }

    // The entry for s during a build, creating it in sorted position. Entries before it whose scenes
    // have gone are removed (scenes are visited in createdSeq order, so they are passed over for good).
    SceneCache@ CacheOf(Scene@ s) {
        uint64 seq = s.createdSeq;
        uint drop = g_cacheCursor;
        while (drop < g_caches.Length && g_caches[drop].seq < seq) drop++;
        if (drop > g_cacheCursor) g_caches.RemoveRange(g_cacheCursor, drop - g_cacheCursor);
        if (g_cacheCursor < g_caches.Length && g_caches[g_cacheCursor].seq == seq) return g_caches[g_cacheCursor++];
        auto c = SceneCache();
        c.seq = seq;
        c.boundsRevision = s.revision;
        g_caches.InsertAt(g_cacheCursor++, c);
        return c;
    }

    // Removes the entries of scenes not visited this build (those after the last visited one).
    void EndCacheWalk() {
        if (g_cacheCursor < g_caches.Length) g_caches.RemoveRange(g_cacheCursor, g_caches.Length - g_cacheCursor);
        g_cacheCursor = 0;
    }

    // Test support: the cache entry for a live scene, or null.
    SceneCache@ FindCache(uint64 seq) {
        for (uint i = 0; i < g_caches.Length; i++) {
            if (g_caches[i].seq == seq) return g_caches[i];
        }
        return null;
    }

    float FadeIn(SceneCache@ c, Scene@ s, double nowMs) {
        if (!(s.fade > 0)) return 1;
        if (c.firstMs < 0) c.firstMs = nowMs;
        double k = (nowMs - c.firstMs) / FadeMs(s.fade);
        return k >= 1 ? 1.0f : k > 0 ? float(k) : 0.0f;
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
    // than kMaxObjectsTotal objects. The oldest ghosts are dropped first. Called at build time, after
    // closed scenes have left the store.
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
        if (s is null || !(s.fade > 0) || g_built is null) return;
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
        // No cap here: the closing scene is still in the store. The next build caps (CopyGhosts), once
        // the closed scenes' objects no longer count as live.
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
        g_caches.Resize(0);
        g_cacheCursor = 0;
        @g_built = null;
    }

    // ---- Bounds -----------------------------------------------------------------------------------

    // Path bounding spheres, computed once per built PathGeom and held in the scene's SceneCache, so
    // they go when the scene goes. A new revision drops the bounds of paths the scene no longer has.
    class PathBounds {
        PathGeom@ g;
        vec3 c;
        float r;
    }

    uint g_buildNo = 0;

    uint BoundsCacheSize() {
        uint n = 0;
        for (uint i = 0; i < g_caches.Length; i++) n += g_caches[i].bounds.GetSize();
        return n;
    }

    PathBounds@ PathBoundsOf(PathObj@ p) {
        auto c = g_ctx.cache;
        PathBounds@ b = null;
        if (c.bounds.Exists(p.id)) @b = cast<PathBounds>(c.bounds[p.id]);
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
            @c.bounds[p.id] = b;
        }
        return b;
    }

    // Once per revision, visible or hidden: drop the bounds of paths the scene no longer has or has
    // rebuilt, and an id index for an older revision (rebuilt on the next object anchor).
    void PruneSceneBounds(Scene@ s, SceneCache@ c) {
        if (c.boundsRevision == s.revision) return;
        c.boundsRevision = s.revision;
        if (c.ids !is null && c.ids.revision != s.revision) @c.ids = null;
        if (c.bounds.GetSize() == 0) return;
        auto ids = c.bounds.GetKeys();
        for (uint i = 0; i < ids.Length; i++) {
            auto p = cast<PathObj>(s.Find(ids[i]));
            auto b = cast<PathBounds>(c.bounds[ids[i]]);
            if (p is null || b is null || p.geom !is b.g) c.bounds.Delete(ids[i]);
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
        SceneCache@ cache;
        uint base;
        uint count;
        double t;
        bool reduced;
        CarPose@ car;
    }

    // id → index in scene.objects, built on a scene's first object anchor and kept in its SceneCache
    // until the revision or object count changes.
    class SceneIds {
        uint revision;
        uint count;
        dictionary index;
    }

    EvalCtx g_ctx;

    // Test support: the id index a live scene's cache holds, or null.
    SceneIds@ IdIndexOf(Scene@ s) {
        if (s is null) return null;
        auto c = FindCache(s.createdSeq);
        return c is null ? null : c.ids;
    }

    EvalObj@ EvalOf(const string &in id) {
        auto c = g_ctx.cache;
        if (c.ids is null || c.ids.revision != g_ctx.scene.revision || c.ids.count != g_ctx.count) {
            @c.ids = SceneIds();
            c.ids.revision = g_ctx.scene.revision;
            c.ids.count = g_ctx.count;
            for (uint i = 0; i < g_ctx.count; i++) c.ids.index.Set(g_ctx.scene.objects[i].id, int64(i));
        }
        int64 i;
        if (!c.ids.index.Get(id, i) || i < 0 || uint(i) >= g_ctx.count) return null;
        auto e = g_ctx.snap.objs[g_ctx.base + uint(i)];
        return e.o.id == id ? e : null;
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
        if (callout is null && e.depth - r >= cam.farZ) { e.state = kStOffscreen; return; }
        if (e.depth - r < n) {
            // The bound crosses the near plane, so its centre pixels cannot bound it: test the frustum's
            // side planes in camera space instead. Centre pixels are kept when the centre is in front.
            float ax = Math::Dot(rel, cam.right), ay = Math::Dot(rel, cam.up);
            bool outside = OutsideSides(ax, e.depth, r, cam.tanX) || OutsideSides(ay, e.depth, r, cam.tanY);
            if (e.depth > n && !ProjectInto(e, cam)) return; // keeps behind / noCamera
            e.state = outside ? kStOffscreen : kStPartial;
            return;
        }
        if (!ProjectInto(e, cam)) return; // keeps behind / noCamera
        // Pixel radii, with any pixel minimum applied before the viewport test.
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

    void EvalScene(FrameSnapshot@ snap, Scene@ s, SceneCache@ cache, double nowMs, CarPose@ car) {
        uint base = snap.objs.Length;
        uint n = s.objects.Length;
        float fade = FadeIn(cache, s, nowMs);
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
        @g_ctx.cache = cache;
        g_ctx.base = base;
        g_ctx.count = n;
        g_ctx.t = s.clock.timeSec;
        // The setting is only the create-time default of scene.motion (spec 04 § Motion rules).
        g_ctx.reduced = s.motion == "reduced";
        @g_ctx.car = car;
        for (uint i = 0; i < n; i++) Resolve(snap.objs[base + i]);
        for (uint i = 0; i < n; i++) Classify(snap.objs[base + i], snap.cam);
        @g_ctx.snap = null;
        @g_ctx.scene = null;
        @g_ctx.cache = null;
        @g_ctx.car = null;
    }

    // Starts a snapshot in a free pool slot. cam null means no camera.
    FrameSnapshot@ BeginSnapshot(double nowMs) {
        g_buildNo++;
        g_cacheCursor = 0;
        auto snap = NextSnapshot();
        snap.nowMs = nowMs;
        snap.objs.Resize(0);
        snap.used = 0;
        return snap;
    }

    FrameSnapshot@ FinishSnapshot(FrameSnapshot@ snap, double nowMs, CarPose@ car) {
        if (car is null) @car = g_noCar;
        CopyGhosts(snap, nowMs);
        // Every scene is visited in store (createdSeq) order so its cache survives while it is hidden.
        // A changed revision is pruned here, hidden or not; only visible scenes are evaluated.
        for (uint i = 0; i < g_store.scenes.Length; i++) {
            auto s = g_store.scenes[i];
            auto cache = CacheOf(s);
            PruneSceneBounds(s, cache);
            if (s.visible) EvalScene(snap, s, cache, nowMs, car);
        }
        EndCacheWalk();
        snap.empty = snap.objs.IsEmpty();
        snap.ReleaseUnused();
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

    // Writes this tick's packet with the next seq and submits it (one empty packet when visible content
    // becomes empty), after the native checks and any queued Status {rebind:true} (Native.as).
    void Publish() {
        Native::PublishTick(g_snap);
    }

    string g_lastPublishError;

    // AngelScript frame costs (spec 08 § Performance budgets: evaluation and tessellation timed separately,
    // returned by Status). Last value and a mean over about the last 300 samples, in microseconds.
    class FrameTimes {
        float evalUs, publishUs, renderUs;
        float evalMeanUs, publishMeanUs, renderMeanUs;
        void Eval(int64 us) { evalUs = float(us); evalMeanUs = Mean(evalMeanUs, evalUs); }
        void Publish(int64 us) { publishUs = float(us); publishMeanUs = Mean(publishMeanUs, publishUs); }
        void Render(int64 us) { renderUs = float(us); renderMeanUs = Mean(renderMeanUs, renderUs); }
        float Mean(float mean, float v) { return mean + (v - mean) / 300.0f; }
    }
    FrameTimes g_frameTimes;

    // Idle (spec 01: "with nothing to draw, the pipeline does no work"; spec 08 no-scenes budget): no scenes, no
    // ghosts, the last snapshot empty, its one empty packet already sent (or nothing bound), no rebind request and
    // the same Renderer setting. Then the tick skips the snapshot, the native checks and the renderer state. A full
    // tick still runs at least once a second, so gate, setting and device changes land within a second as before.
    const double kIdleFullTickMs = 1000;
    double g_lastFullTickMs = -1e9;
    RendererChoice g_lastTickSetting = RendererChoice::Auto;

    bool IdleTick(double nowMs, RendererChoice setting) {
#if DEV
        // M3 (spec 09): DebugTextures advances only on the publish tick (list/hide/show resolution,
        // the sample polling, the TTL/epoch/not_native auto-offs). A pending request or a hold keeps
        // the full ticks coming, so the tool answers per tick instead of stalling to the once-a-second
        // idle tick (~1 s per step with no scene open, which spec 09 explicitly supports).
        if (!g_debugTex.pending.IsEmpty() || g_debugTex.holding || g_picker.enabled) return false;
#endif
        return g_store.scenes.IsEmpty() && g_ghosts.IsEmpty() && g_snap !is null && g_snap.empty
            && (g_native.lastSubmitEmpty || !g_native.bound) && !g_native.requestRunning
            && !g_renderer.Pending() && setting == g_lastTickSetting
            && nowMs - g_lastFullTickMs < kIdleFullTickMs;
    }

    // Runs in the UpdateSceneEngine context, started from Main().
    void PublishLoop() {
        while (true) {
            ReconcileEpoch();
            int64 i0 = Time::MicroStamp;
            double nowMs = double(Time::Now);
            if (IdleTick(nowMs, Renderer)) {
                // Status reports what an idle tick costs (spec 08 no-scenes budget), not the last full tick.
                g_frameTimes.Eval(Time::MicroStamp - i0);
                g_frameTimes.Publish(0);
                yield();
                continue;
            }
            g_lastFullTickMs = nowMs;
            g_lastTickSetting = Renderer;
            int64 t0 = Time::MicroStamp;
            @g_snap = BuildSnapshot();
            int64 t1 = Time::MicroStamp;
            g_frameTimes.Eval(t1 - t0);
            try {
                Publish();
                g_frameTimes.Publish(Time::MicroStamp - t1);
            } catch {
                // The next tick tries again; a repeated failure is logged once.
                string error = getExceptionInfo();
                if (error != g_lastPublishError) warn("Draw3D: publish failed: " + error);
                g_lastPublishError = error;
            }
            TickRenderer();
            yield();
        }
    }
}
