"""Performance budgets (spec 08 § Performance budgets) on a lease: four scenarios over >= 300 settled frames.

Run:  TM_MCP_PORT=<port> OPENPLANET_DIR=<lease OpenplanetNext> python3 tests/live/perf.py
Writes docs/evidence/perf.md (+ raw samples under docs/evidence/raw/perf/).

Sources: Status.frame (AngelScript eval / publish / render, µs, last + ~300-sample mean) and D3Stats.cpuUsLast
(the DLL's pass, µs). D3Stats.gpuMsLast is always 0 in v1 (spec 03: no timestamp queries), so the GPU share of
the "CPU + GPU" budgets is not measured here; the report says so rather than counting it as zero.
"""
import json
import statistics
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from conftest import Bridge, bridge_port  # noqa: E402
import evidence as ev  # noqa: E402
import gates as G  # noqa: E402

OUT = ev.RAW / "perf"
MD = ev.EVIDENCE / "perf.md"
SETTLE_FRAMES = 300

CANONICAL = [
    {"id": "zone", "kind": "box", "min": [748, 9, 748], "max": [788, 25, 788], "color": "info"},
    {"id": "route", "kind": "path", "points": [[720, 10, 740], [750, 12, 770], [790, 18, 780], [820, 10, 800]],
     "smooth": "catmull", "stroke": {"style": "screen", "widthPx": 5}, "endCap": "arrow"},
    {"id": "ball", "kind": "sphere", "radiusM": 0.8, "follow": {"path": "route", "durationSec": 4, "loop": "loop"}},
    {"id": "note", "kind": "callout", "anchor": {"object": "ball"}, "text": "Shortcut: 1.2 s faster",
     "target": {"screen": [0.72, 0.18]}},
]


def mixed512():
    """512 objects across every kind, all in view (spec 08: '512 objects, mixed')."""
    objs = []
    tx, ty, tz = G.TARGET
    kinds = ["box", "sphere", "ring", "path"]
    for i in range(512):
        x, z = tx - 40 + (i % 32) * 2.5, tz - 20 + (i // 32) * 2.5
        k = kinds[i % 4]
        oid = f"o{i}"
        if k == "box":
            objs.append({"id": oid, "kind": "box", "center": [x, ty + 1, z], "size": [1, 1, 1], "color": "info"})
        elif k == "sphere":
            objs.append({"id": oid, "kind": "sphere", "center": [x, ty + 1, z], "radiusM": 0.5, "color": "bad"})
        elif k == "ring":
            objs.append({"id": oid, "kind": "ring", "center": [x, ty + 0.2, z], "radiusM": 0.8, "color": "good"})
        else:
            objs.append({"id": oid, "kind": "path", "points": [[x - 1, ty + 0.5, z], [x, ty + 1.5, z + 1], [x + 1, ty + 0.5, z]],
                         "smooth": "catmull", "stroke": {"style": "screen", "widthPx": 3}})
    return objs


def set_renderer(b, name):
    ordinal = {"Auto": 0, "Native": 1, "Vector": 2}[name]  # Draw3D::RendererChoice
    b.ok("SetPluginSetting", {"id": "tm-mcp-pack-3d", "varName": "Renderer", "value": ordinal, "save": False})


def sample(b, label):
    """Wait SETTLE_FRAMES draw opportunities, then sample Status every ~0.25 s over another SETTLE_FRAMES frames."""
    a = G.native(b)
    t0 = time.monotonic()
    while G.native(b)["drawOpportunities"] - a["drawOpportunities"] < SETTLE_FRAMES and time.monotonic() - t0 < 60:
        time.sleep(0.5)
    start = ev.status(b)
    rows = []
    t0 = time.monotonic()
    while True:
        s = ev.status(b)
        rows.append({"t": time.monotonic() - t0, "frame": s["frame"], "native": s["native"], "mode": s["renderer"]["mode"]})
        if s["native"].get("drawOpportunities", 0) - start["native"].get("drawOpportunities", 0) >= SETTLE_FRAMES \
                and len(rows) >= 30:
            break
        if time.monotonic() - t0 > 90:
            break
        time.sleep(0.25)
    end = rows[-1]
    ev.write_json(OUT / f"{label}.json", rows)
    cpu = [r["native"].get("cpuUsLast", 0) for r in rows]
    window = {k: end["native"].get(k, 0) - start["native"].get(k, 0) for k in ("drawOpportunities", "framesDrawn", "missedOpportunities")}
    return {
        "label": label,
        "mode": end["mode"],
        "frames": window,
        "seconds": round(end["t"], 1),
        "evalUs": end["frame"]["evalMeanUs"],
        "publishUs": end["frame"]["publishMeanUs"],
        "renderUs": end["frame"]["renderMeanUs"],
        "dllCpuUsMedian": statistics.median(cpu),
        "dllCpuUsP95": sorted(cpu)[int(0.95 * (len(cpu) - 1))],
        "budgetSkipped": end["frame"]["budgetSkipped"],
        "samples": len(rows),
    }


def as_us(r):
    return r["evalUs"] + r["publishUs"] + r["renderUs"]


def main():
    b = Bridge(bridge_port())
    G.static_view(b)
    results = {}
    set_renderer(b, "Auto")
    try:
        G.close(b, "t14-perf")
        time.sleep(2)
        results["none"] = sample(b, "none")
        G.scene(b, "t14-perf", CANONICAL)
        G.wait_native(b)
        results["canonical"] = sample(b, "canonical")
        G.scene(b, "t14-perf", mixed512())
        results["mixed512"] = sample(b, "mixed512")
        G.scene(b, "t14-perf", CANONICAL)
        set_renderer(b, "Vector")
        ev.wait_status(b, lambda s: s["renderer"]["mode"] == "vector", 20, "renderer.mode vector")
        results["vector"] = sample(b, "vector")
    finally:
        G.close(b, "t14-perf")
        set_renderer(b, "Auto")

    base = as_us(results["none"])
    budgets = {  # spec 08: increase over no scenes; µs
        "none": ("≤ 0.05 ms CPU (AngelScript)", lambda r: as_us(r) <= 50, lambda r: as_us(r)),
        "canonical": ("≤ 0.5 ms total (CPU + GPU)", lambda r: as_us(r) - base + r["dllCpuUsMedian"] <= 500,
                      lambda r: as_us(r) - base + r["dllCpuUsMedian"]),
        "mixed512": ("≤ 2.5 ms total (CPU + GPU)", lambda r: as_us(r) - base + r["dllCpuUsMedian"] <= 2500,
                     lambda r: as_us(r) - base + r["dllCpuUsMedian"]),
        "vector": ("≤ 1.0 ms CPU", lambda r: as_us(r) - base <= 1000, lambda r: as_us(r) - base),
    }
    lines = ["# Draw3D performance (spec 08 § Performance budgets)", "",
             f"Lease instance {ev.lease_instance()}, 1920×1080 window, stadium editor (blank map), "
             f"{time.strftime('%Y-%m-%d %H:%M')}. Each scenario: {SETTLE_FRAMES} settled frames, then Status sampled "
             f"every 0.25 s over at least {SETTLE_FRAMES} more frames. AS costs are Status.frame means (~300 samples); "
             "the DLL cost is the median and p95 of D3Stats.cpuUsLast over the samples.", "",
             "**GPU time is not measured:** D3Stats.gpuMsLast is always 0 in v1 (spec 03, no timestamp queries). The "
             "'total' column below is CPU only (AS increase + DLL pass); the GPU share is open.", "",
             "| Scenario | Mode | AS eval µs | AS publish µs | AS render µs | AS total µs | DLL pass µs (median / p95) | "
             "Budget | Measured | Result |",
             "|---|---|---|---|---|---|---|---|---|---|"]
    verdicts = {}
    for k, (budget, ok, measured) in budgets.items():
        r = results[k]
        verdicts[k] = ok(r)
        lines.append(f"| {k} | {r['mode']} | {r['evalUs']:.1f} | {r['publishUs']:.1f} | {r['renderUs']:.1f} | {as_us(r):.1f} | "
                     f"{r['dllCpuUsMedian']:.1f} / {r['dllCpuUsP95']:.1f} | {budget} | {measured(r) / 1000:.3f} ms | "
                     f"{'PASS (CPU)' if verdicts[k] and k in ('canonical', 'mixed512') else 'PASS' if verdicts[k] else 'FAIL'} |")
    lines += ["", "Counters per window (draw opportunities / frames drawn / missed), budgetSkipped:", ""]
    for k, r in results.items():
        lines.append(f"- {k}: {r['frames']}, budgetSkipped {r['budgetSkipped']}, {r['samples']} samples over {r['seconds']} s")
    lines += ["", "Raw samples: `docs/evidence/raw/perf/<scenario>.json` (not committed).", ""]
    MD.write_text("\n".join(lines))
    print("\n".join(lines))
    return results, verdicts


if __name__ == "__main__":
    main()
