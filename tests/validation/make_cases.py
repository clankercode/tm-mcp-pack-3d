#!/usr/bin/env python3
"""Writes the validation corpus (spec 05 § Published schemas, spec 04 § Errors) as one JSON file per case.

Each case: {tool, input, setup?, expect: {adapter: "invalid_input"|null, pack: {code, path}}}.
- `setup` lists CreateScene inputs to send first; the runner prefixes every scene name it sends (setup and
  case) with a per-run token, so cases never collide with real scenes. `{scene}` stands for the case's scene.
- `adapter` is "invalid_input" when the loose published schema rejects the request before the pack runs.
- `pack` is the pack's code and path, which the bridge path and (Task 13) the exports must both return.
- Two compact forms keep large inputs small on disk; the runner expands them before sending:
  {"$repeat": [string, n]} is the string repeated n times, and {"$points": n} is n points [[0.01 i, 0, 0]].

Re-run after editing: python3 tests/validation/make_cases.py
"""
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent

ROUTE = {"id": "route", "kind": "path", "points": [[0, 0, 0], [10, 0, 0]]}
BALL = {"id": "ball", "kind": "sphere", "follow": {"path": "route"}}
BASE = {"scene": "{scene}", "objects": [ROUTE, BALL], "scope": "session", "ttlSec": 60}
STILL = {"scene": "{scene}", "objects": [], "scope": "session", "ttlSec": 60}


def obj(**fields):
    return fields


def create(*objects, **extra):
    req = {"scene": "{scene}", "objects": list(objects), "scope": "session", "ttlSec": 60}
    req.update(extra)
    return req


def case(tool, inp, code, path, adapter=None, setup=None, note=""):
    c = {"tool": tool, "input": inp, "expect": {"adapter": adapter, "pack": {"code": code, "path": path}}}
    if setup:
        c["setup"] = setup
    if note:
        c["note"] = note
    return c


P = [[0, 0, 0], [10, 0, 0]]
CASES = {
    # ---- adapter rejections: the loose published schema fails before the pack runs --------------
    "adapter-create-missing-scene": case("CreateScene", {"objects": []}, "bad_request", "scene", "invalid_input",
                                         note="required scene"),
    "adapter-create-objects-not-array": case("CreateScene", {"scene": "{scene}", "objects": {}}, "bad_value", "objects",
                                             "invalid_input"),
    "adapter-create-unknown-top-key": case("CreateScene", {"scene": "{scene}", "colour": "info"}, "bad_request", "colour",
                                           "invalid_input"),
    "adapter-apply-ops-not-array": case("ApplyScene", {"scene": "{scene}", "ops": "remove"}, "bad_value", "ops",
                                        "invalid_input", setup=[BASE]),
    "adapter-apply-set-not-object": case("ApplyScene", {"scene": "{scene}", "set": []}, "bad_value", "set",
                                         "invalid_input", setup=[BASE]),
    "adapter-playback-missing-action": case("SetPlayback", {"scene": "{scene}"}, "bad_request", "action", "invalid_input",
                                            setup=[BASE]),
    "adapter-project-missing-points": case("Project", {}, "bad_request", "points", "invalid_input"),
    "adapter-status-rebind-not-bool": case("Status", {"rebind": "yes"}, "bad_value", "rebind", "invalid_input"),
    "adapter-demo-missing-name": case("Demo", {"distanceM": 60}, "bad_request", "name", "invalid_input"),

    # ---- bad_request reachable through the adapter ----------------------------------------------
    "create-schema-version-2": case("CreateScene", create(schema=2), "bad_request", "schema"),
    "create-object-unknown-key": case("CreateScene", create(obj(id="b", kind="box", min=[0, 0, 0], max=[1, 1, 1], colour="info")),
                                      "bad_request", "objects[0].colour"),
    "apply-set-unknown-key": case("ApplyScene", {"scene": "{scene}", "set": {"ttl": 5}}, "bad_request", "set.ttl", setup=[BASE]),

    # ---- bad_value ------------------------------------------------------------------------------
    "create-bad-scene-name": case("CreateScene", {"scene": "-bad name"}, "bad_value", "scene"),
    "create-ttl-out-of-range": case("CreateScene", create(ttlSec=86401), "bad_value", "ttlSec"),
    "create-ttl-fraction": case("CreateScene", create(ttlSec=0.5), "bad_value", "ttlSec"),
    "create-scope-unknown": case("CreateScene", create(scope="world"), "bad_value", "scope"),
    "create-bad-color": case("CreateScene", create(obj(id="b", kind="box", min=[0, 0, 0], max=[1, 1, 1], color="teal")),
                             "bad_value", "objects[0].color"),
    "create-box-both-forms": case("CreateScene", create(obj(id="b", kind="box", min=[0, 0, 0], max=[1, 1, 1], center=[0, 0, 0],
                                                            size=[1, 1, 1])), "bad_value", "objects[0].center"),
    "create-coordinate-too-large": case("CreateScene", create(obj(id="s", kind="sphere", center=[0, 200000, 0])),
                                        "bad_value", "objects[0].center[1]"),
    "create-sphere-radius-range": case("CreateScene", create(obj(id="s", kind="sphere", center=[0, 0, 0], radiusM=0)),
                                       "bad_value", "objects[0].radiusM"),
    "create-path-one-point": case("CreateScene", create(obj(id="p", kind="path", points=[[0, 0, 0]])),
                                  "bad_value", "objects[0].points"),
    "create-chevron-on-tube": case("CreateScene", create(obj(id="p", kind="path", points=P, stroke={"style": "tube"},
                                                             dash={"kind": "chevron"})), "bad_value", "objects[0].dash.kind"),
    "create-callout-five-lines": case("CreateScene", create(obj(id="c", kind="callout", anchor={"point": [0, 0, 0]},
                                                                text="a\nb\nc\nd\ne")), "bad_value", "objects[0].text"),
    "create-callout-size-range": case("CreateScene", create(obj(id="c", kind="callout", anchor={"point": [0, 0, 0]}, text="x",
                                                                sizePx=41)), "bad_value", "objects[0].sizePx"),
    "apply-patch-kind": case("ApplyScene", {"scene": "{scene}", "ops": [{"op": "patch", "id": "ball", "set": {"kind": "ring"}}]},
                             "bad_value", "ops[0].set.kind", setup=[BASE]),
    "apply-patch-dotted-range": case("ApplyScene", {"scene": "{scene}", "ops": [
        {"op": "patch", "id": "ball", "set": {"follow.durationSec": 99999}}]}, "bad_value", "ops[0].set.follow.durationSec",
        setup=[BASE]),
    "apply-third-op-bad": case("ApplyScene", {"scene": "{scene}", "ops": [
        {"op": "put", "object": {"id": "a", "kind": "sphere", "center": [0, 0, 0]}},
        {"op": "put", "object": {"id": "b", "kind": "sphere", "center": [1, 0, 0]}},
        {"op": "put", "object": {"id": "c", "kind": "sphere", "center": [2, 0, 0], "radiusM": 500}}]},
        "bad_value", "ops[2].object.radiusM", setup=[BASE]),
    "playback-seek-both": case("SetPlayback", {"scene": "{scene}", "action": "seek", "t": 0.5, "timeSec": 1},
                               "bad_value", "timeSec", setup=[BASE]),
    "playback-seek-t-zero-horizon": case("SetPlayback", {"scene": "{scene}", "action": "seek", "t": 0.5},
                                         "bad_value", "t", setup=[STILL]),
    "playback-rate-range": case("SetPlayback", {"scene": "{scene}", "action": "rate", "rate": 9}, "bad_value", "rate",
                                setup=[BASE]),
    "close-scene-and-all": case("CloseScene", {"scene": "{scene}", "all": True}, "bad_value", "all"),
    "samplepath-two-selectors": case("SamplePath", {"points": P, "count": 2, "at": [0]}, "bad_value", "count"),
    "project-too-many-points": case("Project", {"points": [[0, 0, 0]] * 257}, "bad_value", "points"),
    "demo-distance-range": case("Demo", {"name": "tour", "distanceM": 5}, "bad_value", "distanceM"),
    "demo-unknown-name": case("Demo", {"name": "galaxy"}, "bad_value", "name"),

    # ---- bad_reference --------------------------------------------------------------------------
    "create-follow-missing-path": case("CreateScene", create(obj(id="s", kind="sphere", follow={"path": "nope"})),
                                       "bad_reference", "objects[0].follow.path"),
    "create-anchor-cycle": case("CreateScene", create(obj(id="a", kind="sphere", anchor={"object": "b"}),
                                                      obj(id="b", kind="ring", anchor={"object": "a"})),
                                "bad_reference", "objects[0].anchor.object"),
    "create-follow-wrong-kind": case("CreateScene", create(obj(id="r", kind="ring", center=[0, 0, 0]),
                                                           obj(id="s", kind="sphere", follow={"path": "r"})),
                                     "bad_reference", "objects[1].follow.path"),
    "apply-remove-followed-path": case("ApplyScene", {"scene": "{scene}", "ops": [{"op": "remove", "id": "route"}]},
                                       "bad_reference", "ops[0].id", setup=[BASE]),

    # ---- the remaining codes --------------------------------------------------------------------
    "create-duplicate-id": case("CreateScene", create(obj(id="s", kind="sphere", center=[0, 0, 0]),
                                                      obj(id="s", kind="sphere", center=[1, 0, 0])),
                                "duplicate_id", "objects[1].id"),
    "create-degenerate-box": case("CreateScene", create(obj(id="b", kind="box", min=[0, 0, 0], max=[1, 0, 1])),
                                  "degenerate_geometry", "objects[0].max"),
    "create-degenerate-path": case("CreateScene", create(obj(id="p", kind="path", points=[[0, 0, 0], [0, 0, 0.0005]])),
                                   "degenerate_geometry", "objects[0].points"),
    "create-terrain-visibility": case("CreateScene", create(obj(id="s", kind="sphere", center=[0, 0, 0], visibility="terrain")),
                                      "unsupported_visibility", "objects[0].visibility"),
    "create-scene-exists": case("CreateScene", create(), "scene_exists", "scene", setup=[STILL]),
    "apply-no-such-scene": case("ApplyScene", {"scene": "{scene}", "ops": []}, "no_such_scene", "scene"),
    "get-no-such-scene": case("GetScene", {"scene": "{scene}"}, "no_such_scene", "scene"),
    "inspect-no-such-scene": case("Inspect", {"scene": "{scene}"}, "no_such_scene", "scene"),
    "apply-no-such-object": case("ApplyScene", {"scene": "{scene}", "ops": [{"op": "remove", "id": "nope"}]},
                                 "no_such_object", "ops[0].id", setup=[BASE]),
    "inspect-no-such-object": case("Inspect", {"scene": "{scene}", "ids": ["nope"]}, "no_such_object", "ids[0]", setup=[BASE]),
    "apply-revision-conflict": case("ApplyScene", {"scene": "{scene}", "expectRevision": 7, "ops": []},
                                    "revision_conflict", "expectRevision", setup=[BASE]),
    "create-limit-points": case("CreateScene", create(obj(id="p", kind="path", points={"$points": 2049})),
                                "limit_points", "objects[0].points"),
    "create-limit-objects": case("CreateScene", create(*[obj(id=f"s{i}", kind="sphere", center=[i, 0, 0]) for i in range(513)]),
                                 "limit_objects", "objects"),
    "create-request-too-large": case("CreateScene", create(obj(id="c", kind="callout", anchor={"point": [0, 0, 0]},
                                                               text={"$repeat": ["x", 1 << 20]})), "request_too_large", ""),
}

# Codes from spec 04 § Errors that no input can reach over MCP, and why.
UNREACHABLE = {
    "limit_scenes": "needs 64 MCP scenes to exist first; covered by Limits_Test.as Limits_ExactBoundaries",
    "owner_unavailable": "export-only, while Gate G4 has not passed (Task 13)",
    "renderer_unavailable": "only from Demo with no camera, a game state, not an input; covered by Demo_ReplaceOnlyOwnAndNoCamera",
    "internal": "a caught exception, not an input; covered by Api_InternalAndSizeCheck",
}


def main():
    for old in HERE.glob("*.json"):
        old.unlink()
    for name, c in CASES.items():
        (HERE / f"{name}.json").write_text(json.dumps(c, indent=1) + "\n")
    (HERE / "unreachable.txt").write_text("".join(f"{k}: {v}\n" for k, v in UNREACHABLE.items()))
    print(f"wrote {len(CASES)} cases")


if __name__ == "__main__":
    main()
