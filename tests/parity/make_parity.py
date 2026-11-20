#!/usr/bin/env python3
"""Writes the export-vs-MCP parity corpus (spec 06 § Parity requirement): tests/parity/NN-<name>.json.

Each case is {"tool", "input", "setup": [CreateScene inputs]}. "{scene}" is replaced by a per-run scene name,
the same in both namespaces. Every input means the same through MCP and through the export, so the two results
must match apart from `owner` and the volatile fields (tests/live/test_parity.py VOLATILE). Run:
    python3 tests/parity/make_parity.py
"""
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent

ROUTE = {"id": "route", "kind": "path", "points": [[0, 10, 0], [20, 12, 10], [40, 10, 0]], "smooth": "catmull"}
BALL = {"id": "ball", "kind": "sphere", "radiusM": 0.8, "follow": {"path": "route", "durationSec": 4, "loop": "loop"}}
ZONE = {"id": "zone", "kind": "box", "min": [0, 0, 0], "max": [10, 5, 10], "color": "info"}
RING = {"id": "ring", "kind": "ring", "center": [5, 10, 5], "radiusM": 3}
NOTE = {"id": "note", "kind": "callout", "anchor": {"object": "ball"}, "text": "Shortcut", "target": {"screen": [0.7, 0.2]}}
BASE = {"scene": "{scene}", "layer": "overlay", "objects": [ROUTE, BALL, ZONE], "scope": "session", "ttlSec": 120}


def with_objects(*objs, **extra):
    s = {"scene": "{scene}", "layer": "overlay", "objects": list(objs), "scope": "session", "ttlSec": 120}
    s.update(extra)
    return s


CASES = [
    # CreateScene: every kind and the main options.
    ("create-box-minmax", "CreateScene", with_objects(ZONE), []),
    ("create-box-center", "CreateScene", with_objects({"id": "b", "kind": "box", "center": [1, 2, 3], "size": [2, 2, 2], "yawDeg": 30}), []),
    ("create-path-screen", "CreateScene", with_objects(ROUTE), []),
    ("create-path-tube", "CreateScene", with_objects({"id": "t", "kind": "path", "points": [[0, 0, 0], [10, 0, 0]], "stroke": {"style": "tube", "diameterM": 0.8}}), []),
    ("create-path-dash", "CreateScene", with_objects({"id": "d", "kind": "path", "points": [[0, 0, 0], [10, 0, 0]], "dash": {"kind": "dash", "onM": 2, "offM": 1}}), []),
    ("create-path-chevron", "CreateScene", with_objects({"id": "c", "kind": "path", "points": [[0, 0, 0], [10, 0, 0]], "dash": {"kind": "chevron"}, "endCap": "arrow"}), []),
    ("create-path-reveal", "CreateScene", with_objects({"id": "r", "kind": "path", "points": [[0, 0, 0], [10, 0, 0]], "reveal": {"durationSec": 2}}), []),
    ("create-sphere-center", "CreateScene", with_objects({"id": "s", "kind": "sphere", "center": [1, 2, 3]}), []),
    ("create-sphere-follow", "CreateScene", with_objects(ROUTE, BALL), []),
    ("create-sphere-anchor", "CreateScene", with_objects({"id": "s", "kind": "sphere", "anchor": {"point": [0, 1, 0]}}), []),
    ("create-ring", "CreateScene", with_objects(RING), []),
    ("create-ring-pulse", "CreateScene", with_objects(dict(RING, pulse=True)), []),
    ("create-callout-point", "CreateScene", with_objects({"id": "c", "kind": "callout", "anchor": {"point": [0, 1, 0]}, "text": "Here"}), []),
    ("create-callout-object", "CreateScene", with_objects(ROUTE, BALL, NOTE), []),
    ("create-empty", "CreateScene", with_objects(), []),
    ("create-paused-reduced", "CreateScene", with_objects(ROUTE, BALL, startPaused=True, motion="reduced", fade=0.5), []),
    ("create-replace", "CreateScene", with_objects(RING, replace=True), [BASE]),
    # CreateScene errors that mean the same through both entry points (pack-level codes).
    ("create-scene-exists", "CreateScene", with_objects(RING), [BASE]),
    ("create-degenerate-box", "CreateScene", with_objects({"id": "b", "kind": "box", "min": [0, 0, 0], "max": [1, 0, 1]}), []),
    ("create-zero-radius", "CreateScene", with_objects({"id": "s", "kind": "sphere", "center": [0, 0, 0], "radiusM": 0}), []),
    ("create-duplicate-id", "CreateScene", with_objects(RING, RING), []),
    ("create-bad-reference", "CreateScene", with_objects({"id": "s", "kind": "sphere", "follow": {"path": "nope"}}), []),
    # ApplyScene: every op and the scene-level settings.
    ("apply-put", "ApplyScene", {"scene": "{scene}", "ops": [{"op": "put", "object": RING}]}, [BASE]),
    ("apply-patch", "ApplyScene", {"scene": "{scene}", "ops": [{"op": "patch", "id": "ball", "set": {"color": "focus"}}]}, [BASE]),
    ("apply-remove", "ApplyScene", {"scene": "{scene}", "ops": [{"op": "remove", "id": "zone"}]}, [BASE]),
    ("apply-remove-where", "ApplyScene", {"scene": "{scene}", "ops": [{"op": "removeWhere", "kind": "box"}]}, [BASE]),
    ("apply-set", "ApplyScene", {"scene": "{scene}", "set": {"visible": False, "motion": "reduced"}}, [BASE]),
    ("apply-expect-revision", "ApplyScene", {"scene": "{scene}", "expectRevision": 1, "ops": [{"op": "remove", "id": "zone"}]}, [BASE]),
    ("apply-revision-conflict", "ApplyScene", {"scene": "{scene}", "expectRevision": 5, "ops": [{"op": "remove", "id": "zone"}]}, [BASE]),
    ("apply-no-such-object", "ApplyScene", {"scene": "{scene}", "ops": [{"op": "remove", "id": "nope"}]}, [BASE]),
    ("apply-no-such-scene", "ApplyScene", {"scene": "{scene}", "ops": [{"op": "remove", "id": "zone"}]}, []),
    # SetLayer (R77): the layer is a revisioned write on both paths.
    ("setlayer-overlay", "SetLayer", {"scene": "{scene}", "layer": "overlay"}, [BASE]),
    ("setlayer-world", "SetLayer", {"scene": "{scene}", "layer": "world"}, [BASE]),
    ("setlayer-no-such-scene", "SetLayer", {"scene": "{scene}", "layer": "world"}, []),
    ("setlayer-bad-layer", "SetLayer", {"scene": "{scene}", "layer": "terrain"}, [BASE]),
    ("apply-set-layer", "ApplyScene", {"scene": "{scene}", "set": {"layer": "overlay"}}, [BASE]),
    # SetPlayback: every action.
    ("playback-pause", "SetPlayback", {"scene": "{scene}", "action": "pause"}, [BASE]),
    ("playback-play", "SetPlayback", {"scene": "{scene}", "action": "play"}, [BASE]),
    ("playback-rate", "SetPlayback", {"scene": "{scene}", "action": "rate", "rate": 2}, [BASE]),
    ("playback-seek", "SetPlayback", {"scene": "{scene}", "action": "seek", "timeSec": 1.5}, [BASE]),
    ("playback-seek-t", "SetPlayback", {"scene": "{scene}", "action": "seek", "t": 0.5}, [BASE]),
    # GetScene / ListScenes / CloseScene.
    ("get-scene", "GetScene", {"scene": "{scene}"}, [BASE]),
    ("get-no-such-scene", "GetScene", {"scene": "{scene}"}, []),
    ("list-scenes", "ListScenes", {}, [BASE]),
    ("close-scene", "CloseScene", {"scene": "{scene}"}, [BASE]),
    ("close-missing", "CloseScene", {"scene": "{scene}"}, []),
    # Inspect, SamplePath, Project, Status.
    ("inspect-scene", "Inspect", {"scene": "{scene}"}, [BASE]),
    ("inspect-ids", "Inspect", {"scene": "{scene}", "ids": ["zone"]}, [BASE]),
    ("samplepath-scene", "SamplePath", {"scene": "{scene}", "id": "route", "count": 5}, [BASE]),
    ("samplepath-inline-at", "SamplePath", {"points": [[0, 0, 0], [10, 0, 0], [10, 0, 10]], "at": [0, 0.5, 1]}, []),
    ("samplepath-inline-spacing", "SamplePath", {"points": [[0, 0, 0], [10, 0, 0]], "spacingM": 2.5}, []),
    ("samplepath-two-selectors", "SamplePath", {"points": [[0, 0, 0], [10, 0, 0]], "count": 2, "at": [0]}, []),
    ("project-points", "Project", {"points": [[0, 10, 0], [100, 10, 100]]}, []),
    ("status", "Status", {}, []),
]


def main():
    for old in HERE.glob("[0-9][0-9]-*.json"):
        old.unlink()
    for i, (name, tool, inp, setup) in enumerate(CASES, 1):
        case = {"tool": tool, "input": inp, "setup": setup}
        (HERE / f"{i:02d}-{name}.json").write_text(json.dumps(case, indent=1) + "\n")
    print(f"wrote {len(CASES)} parity cases")


if __name__ == "__main__":
    main()
