# Task 17 world-layer probes — answers (Step 1)

**Step 1 is answered by the HyperZ feasibility probe** (t13-impl-2, lease l5, commit `97c807d`); this
document records its results and re-ran nothing that it already decided. Full evidence:
[`gallery-hyperz-report.md`](../gallery-hyperz-report.md) and `docs/evidence/gallery-hyperz/` (sidecars;
MP4s gitignored; the scratch HzProbe driver is preserved under `gallery-hyperz/probe/`).

**Environment.** Game build `2026-02-02_17_51` (git 128149-c7d05ad2551, game 3.3.0), Openplanet 1.29.14
DEV, lease l5 at 1920×1058, render scale 100 %, game AA default (the scene depth is 1× sample in every
observed context), probe pass at our default 4× MSAA.

## P1 — the scene depth texture: ANSWERED

- **The chain is `CDx11Viewport + 0x1640` → `CPlugBitmap` → `+0xA8` (render info) → `+0x258`
  `ID3D11Texture2D`.** The E++ offsets the spec carried (`+0x1620` HyperZ, `+0x16c0` DepthBuffer) are
  **NULL in this build**; a vtable scan of the viewport found the depth at `+0x1640`. Spec 02 § Finding
  the scene depth is corrected to `0x1640` in this task's commit (ruling by the controller; see
  `gallery-hyperz-report.md` § 1).
- Descriptor (validated in the DLL, `D3_DevDepthProbe` op 1): `R32G8X24_TYPELESS` (D32S8), **1920×1058
  = the backbuffer**, 1 mip, `ArraySize` 1, 1 sample, BindFlags `0x48` = `DEPTH_STENCIL |
  SHADER_RESOURCE`. SRV `R32_FLOAT_X8X24_TYPELESS` creates with hr 0.
- Other depth textures in the viewport (`+0x1648/+0x1650` at 960×529, `+0x1668/+0x1670` at 640×353) are
  the half- and third-resolution passes; the profile's chain does not read them.
- **Stability:** the slot is stable; the *pointer* changes on map reload (SaveMapAs → menu → reopen:
  `0x1766cd10` → `0x324b08330`, same desc) and in an editor test-drive (the race camera's depth appears
  there). T17 therefore re-resolves the chain **every frame in `Render()`** and hands the DLL a new
  pointer, which releases the old view (`sceneDepthChanges` steps). Holding a stale SRV would not fail —
  it silently occludes against the old map.
- The reflected `CVisionResourceFile.BitmapHyperZ` (`+0x1170`) cross-check and the FID lookup were not
  re-run for this document; the vtable scan plus native validation identified the texture unambiguously,
  and `+0x1170` is the nod the E++ struct names for a slot that is null here.

## P2 — depth mapping and planes: ANSWERED to ~200 m; beyond that unverified

- **Reversed-Z, non-cleared:** sky reads `d = 0`, nearer is larger. Confirmed by texel readback
  (`gallery-hyperz/depth-vis.json`, `depth-vis.jpg`).
- **Linearisation:** the finite reversed-Z form `z = n·f / (n + d·(f − n))` with the camera's
  NearZ/FarZ (**0.05 / 50000**) reproduces geometry: the wall face at px (960, 529) read **187 m**
  against ~**186 m** by map geometry — within 1 %, and within the probe's ~1 m measurement window.
- **Fitted vs header:** the fitted plane pair equals the snapshot's `CHmsCamera` planes to within the
  187 m check's precision. The finite-vs-infinite-far forms differ by `z²/f` (≈ 0.7 m at 187 m), which
  that check cannot separate; both forms match the header at that distance.
- **Far sample (≥ 500 m): NOT re-run.** The stadium stands at px (960, 300) read `d = 3.99e-5`
  (1253 m under the infinite reading, 1223 m under the finite one) but no geometry reference exists at
  that distance, and — as spec 02 notes — a *relative* occlusion test cannot separate the forms either
  (the linearisation error is nearly identical for two marks a few metres apart). Per the brief's
  default: **occlusion beyond ~200 m is unverified**, the DLL uses the finite packet planes (the
  producer's `nearZ`/`farZ`), and the probes record the limitation. At the slack scale this is sound:
  the two forms differ by more than the slack only beyond ~250 m (`z²/f > 0.1 + 0.002 z`).

## P3 — this frame's depth at Present: ANSWERED

- **Same frame, 0 late frames.** Measured by pairing each grab's occlusion-hole edge with the game
  image's silhouette of the occluder in that same frame (the corrected mask covers the pillar's lit
  bluish face; the earlier 10 px outlier was a mask bug — ruling R85):
  - `lag-pan.mp4`: 21 moving pairs, world shifts up to 75 px/frame; edge offset **median 1.0 px**,
    p90 2.5, **max 3.0**; offset-vs-shift slope ≈ 0.002 (a one-frame-stale depth would read ≈ 1);
    **0** frames where the world moved and the cut did not.
  - `lag-orbit.mp4` (pivot 30 m ahead, ±40°): 28 pairs up to 58 px/frame; **median 1.5 px**, p90 4.3,
    **max 5.0**; slope ≈ 0.001–0.005; **0 late**.
  - Static: hole edges agree with the pillar silhouette to **0.5 px** (hole 939.5–979.5 vs pillar
    940–979.25).
- One frame of stale depth under these motions would offset the edge by the per-frame shift (28–75 px,
  slope ≈ 1). The measured slope is ≈ 0: the depth is the same frame's.
- The 1–5 px residual is edge quantisation plus the detector, at 4×-MSAA pass vs 1× scene-depth texels
  (see the MSAA decision below). **G9 re-measures on the shipped path with the corrected metric**
  (R85): ≤ 1 px still, ≤ 2 px moving, 1× render scale.
- Contexts beyond the editor (playground/test-drive, replay, solo play, pause menu) and render-scale /
  AA variants were probe-covered only in the editor and a test drive (the pointer changes but stays
  resolvable, and the test-drive occlusion was correct via `car-anchor.mp4`). **G8 covers every context
  the lease allows**, as the brief requires, on the shipped path.

## Decisions carried into the implementation (per the controller's dispatch)

1. **Re-resolve the chain every frame** in `Render()` (never in the publish tick); the DLL validates a
   new pointer once, caches the view, and releases the old one on change, `D3_SetSceneDepth(0)`, detach
   and device loss (spec 02 § World layer).
2. **Formats:** the DLL views `R32G8X24_TYPELESS`, `R24G8_TYPELESS` and `R32_TYPELESS` (spec 02's
   list); anything else, `ArraySize != 1` or a missing `DEPTH_STENCIL|SHADER_RESOURCE` bind is
   `bad_texture` and the world layer is unavailable for that frame. (The DEV probe additionally views
   R16/R32_FLOAT/R16_UNORM; that table is not shipped.)
3. **MSAA: per-sample discard against a 1× texel is unnecessary on this build — the scene depth is
   1×.** The DLL still accepts a multisampled scene depth (spec 02's TEXTURE2DMS view) and the shader
   reads **all samples of the texel, hiding the fragment only when every sample is nearer** (min d),
   which is the spec 02 § The depth test rule and is exercised by `world_msaa_all_samples_rule` on a
   synthetic 4× depth. Our own 4× MSAA smooths *between marks*; edges against the world are as sharp as
   the scene depth's texels, which the probe measured as pixel-accurate (static ≤ 0.5 px). Accepted,
   per spec 02's "overdraw the occluder's edge by up to one scene texel, never lose visible pixels".
4. **Planes:** the packet's finite `nearZ`/`farZ` (the snapshot's `CHmsCamera` planes), reversed-Z,
   `d = 0` never occludes. No fitted-plane override is applied (P2 matched within its window); the
   >200 m caveat is recorded here rather than narrowing availability.

## Not re-run (already answered), and open items

- P1 descriptor logging, structural validation, QI/GetDevice identity: probe ops 1–4, `97c807d`.
- P3 static/orbit/pan alignment: probe MP4s above; G8/G9 re-verify on the shipped DLL.
- Open: a ≥ 500 m geometry-referenced far sample (P2's form separation) — unverified, low risk
  (the error grows as `z²/f` and biases toward visibility, at most ~24 m at 1 km against 2.1 m slack,
  per spec 02's own arithmetic).
