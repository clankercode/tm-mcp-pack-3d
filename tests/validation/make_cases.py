#!/usr/bin/env python3
"""Writes the validation corpus (spec 05 § Published schemas, spec 04 § Errors) as one JSON file per case.

Each case: {tool, input, setup?, setupFill?, expect: {adapter: "invalid_input"|null, pack: {code, path, hint}}}.
- `setup` lists CreateScene inputs to send first; the runner prefixes every scene name it sends (setup and
  case) with a per-run token, so cases never collide with real scenes. `{scene}` stands for the case's scene.
- `setupFill` {count, input} creates scenes from `input` until the caller owns `count` of them, counting the
  ones that already exist; `{i}` in the input is the index. The runner closes them afterwards.
- `adapter` is "invalid_input" when the loose published schema rejects the request before the pack runs.
- `pack` is the pack's code, path and exact hint (spec 08 A9), which the bridge path and (Task 13) the
  exports must both return.
- Two compact forms keep large inputs small on disk; the runner expands them before sending:
  {"$repeat": [string, n]} is the string repeated n times, and {"$points": n} is n points [[0.01 i, 0, 0]].

Re-run after editing: python3 tests/validation/make_cases.py
"""
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent

ROUTE = {"id": "route", "kind": "path", "points": [[0, 0, 0], [10, 0, 0]]}
BALL = {"id": "ball", "kind": "sphere", "follow": {"path": "route"}}
BASE = {"scene": "{scene}", "layer": "overlay", "objects": [ROUTE, BALL], "scope": "session", "ttlSec": 60}
STILL = {"scene": "{scene}", "layer": "overlay", "objects": [], "scope": "session", "ttlSec": 60}


def obj(**fields):
    return fields


def create(*objects, **extra):
    req = {"scene": "{scene}", "layer": "overlay", "objects": list(objects), "scope": "session", "ttlSec": 60}
    req.update(extra)
    return req


def create_raw(*objects, **extra):
    """A create without layer: what the layer_required and adapter cases send."""
    req = {"scene": "{scene}", "objects": list(objects), "scope": "session", "ttlSec": 60}
    req.update(extra)
    return req


def case(tool, inp, code, path, hint, adapter=None, setup=None, fill=None, note=""):
    c = {"tool": tool, "input": inp, "expect": {"adapter": adapter, "pack": {"code": code, "path": path, "hint": hint}}}
    if setup:
        c["setup"] = setup
    if fill:
        c["setupFill"] = fill
    if note:
        c["note"] = note
    return c


def num_range(lo, hi):
    """V.Num's hint. lo and hi are written as the game formats a float (%g style: 0.02, 0.1, 86400)."""
    return f"Use a finite number between {lo} and {hi} (inclusive)."


# The pack's hints, verbatim from src/*.as.
NO_SCENE = 'Check ListScenes. Scenes end on CloseScene, TTL expiry, or a map change for scope "map".'
UNKNOWN_KEY = "Remove the key or check its spelling."
NO_OBJECT = "Check GetScene for the current ids."
LAYER_REQUIRED = 'layer is required: "world" (hidden behind the game\'s world; native only) or "overlay" (always on top; every mode)'
LAYER_ENUM = "Use one of: world, overlay."
VISIBILITY_REMOVED = 'visibility is removed; occlusion is the scene\'s layer ("world" or "overlay", Draw3D.CreateScene / Draw3D.SetLayer).'

P = [[0, 0, 0], [10, 0, 0]]
CASES = {
    # ---- adapter rejections: the loose published schema fails before the pack runs --------------
    "adapter-create-missing-scene": case("CreateScene", {"objects": []}, "bad_request", "scene", "Supply the scene name.", "invalid_input",
                                         note="required scene"),
    "adapter-create-missing-layer": case("CreateScene", {"scene": "{scene}"}, "layer_required", "layer", LAYER_REQUIRED,
                                         "invalid_input", note="required layer (R77): the adapter rejects it first"),
    "adapter-create-objects-not-array": case("CreateScene", {"scene": "{scene}", "objects": {}}, "bad_value", "objects", "Use an array of objects.",
                                             "invalid_input"),
    "adapter-create-unknown-top-key": case("CreateScene", {"scene": "{scene}", "colour": "info"}, "bad_request", "colour", UNKNOWN_KEY,
                                           "invalid_input"),
    "adapter-apply-ops-not-array": case("ApplyScene", {"scene": "{scene}", "ops": "remove"}, "bad_value", "ops", "Use an array of operations.",
                                        "invalid_input", setup=[BASE]),
    "adapter-apply-set-not-object": case("ApplyScene", {"scene": "{scene}", "set": []}, "bad_value", "set", "Use {ttlSec, visible, motion, fade, scope}.",
                                         "invalid_input", setup=[BASE]),
    "adapter-playback-missing-action": case("SetPlayback", {"scene": "{scene}"}, "bad_request", "action", "Use play, pause, seek, rate or manual.", "invalid_input",
                                            setup=[BASE]),
    "adapter-project-missing-points": case("Project", {}, "bad_request", "points", "Give 1 to 256 points [[x,y,z], ...].", "invalid_input"),
    "adapter-status-rebind-not-bool": case("Status", {"rebind": "yes"}, "bad_value", "rebind", "Supply a boolean for this field.", "invalid_input"),
    "adapter-demo-missing-name": case("Demo", {"distanceM": 60}, "bad_request", "name", "Use tour, region, route or callout.", "invalid_input"),

    # ---- bad_request reachable through the adapter ----------------------------------------------
    "create-schema-version-1": case("CreateScene", create(schema=1), "bad_request", "schema",
                                    "schema 2: CreateScene needs layer; see consumer-migration-r77.md"),
    "create-object-unknown-key": case("CreateScene", create(obj(id="b", kind="box", min=[0, 0, 0], max=[1, 1, 1], colour="info")),
                                      "bad_request", "objects[0].colour", UNKNOWN_KEY),
    "apply-set-unknown-key": case("ApplyScene", {"scene": "{scene}", "set": {"ttl": 5}}, "bad_request", "set.ttl", UNKNOWN_KEY, setup=[BASE]),
    # ---- the layer (R77) ------------------------------------------------------------------------
    # layer_required over MCP is the adapter's invalid_input (the published schema requires layer);
    # through an export it is the pack's layer_required (spec 05 § Common input fields).
    "create-layer-required-export": case("CreateScene", create_raw(), "layer_required", "layer", LAYER_REQUIRED,
                                         "invalid_input"),
    "create-layer-bad-value": case("CreateScene", create(layer="terrain"), "bad_value", "layer", LAYER_ENUM),
    "apply-set-layer": case("ApplyScene", {"scene": "{scene}", "set": {"layer": "overlay"}}, "bad_request", "set.layer",
                            "use Draw3D.SetLayer", setup=[BASE]),
    "setlayer-no-such-scene": case("SetLayer", {"scene": "{scene}", "layer": "world"}, "no_such_scene", "scene", NO_SCENE),
    "setlayer-bad-layer": case("SetLayer", {"scene": "{scene}", "layer": "terrain"}, "bad_value", "layer", LAYER_ENUM, setup=[BASE]),
    "setlayer-missing-layer": case("SetLayer", {"scene": "{scene}"}, "layer_required", "layer", LAYER_REQUIRED,
                                   "invalid_input", setup=[BASE]),

    # ---- bad_value ------------------------------------------------------------------------------
    "create-bad-scene-name": case("CreateScene", {"scene": "-bad name", "layer": "overlay"}, "bad_value", "scene", "Use 1–48 ASCII letters, digits, underscores, dots or hyphens, starting with a letter or digit."),
    "create-ttl-out-of-range": case("CreateScene", create(ttlSec=86401), "bad_value", "ttlSec", num_range("0", "86400")),
    "create-ttl-fraction": case("CreateScene", create(ttlSec=0.5), "bad_value", "ttlSec", "Use 0 to keep the scene until it is closed."),
    "create-scope-unknown": case("CreateScene", create(scope="world"), "bad_value", "scope", "Use one of: map, session."),
    "create-bad-color": case("CreateScene", create(obj(id="b", kind="box", min=[0, 0, 0], max=[1, 1, 1], color="teal")),
                             "bad_value", "objects[0].color", "Use accent, info, good, bad, focus, neutral, #RRGGBB or #RRGGBBAA."),
    "create-box-both-forms": case("CreateScene", create(obj(id="b", kind="box", min=[0, 0, 0], max=[1, 1, 1], center=[0, 0, 0],
                                                            size=[1, 1, 1])), "bad_value", "objects[0].center", "Use min and max for an axis-aligned box, or center, size and angles for an oriented one."),
    "create-coordinate-too-large": case("CreateScene", create(obj(id="s", kind="sphere", center=[0, 200000, 0])),
                                        "bad_value", "objects[0].center[1]", "Use a finite number between -100000 and 100000 (inclusive)."),
    "create-sphere-radius-range": case("CreateScene", create(obj(id="s", kind="sphere", center=[0, 0, 0], radiusM=101)),
                                       "bad_value", "objects[0].radiusM", num_range("0.02", "100")),
    # A size of exactly 0 is degenerate geometry, not an out-of-range number (T13 fix batch AS item 1).
    "create-sphere-radius-zero": case("CreateScene", create(obj(id="s", kind="sphere", center=[0, 0, 0], radiusM=0)),
                                      "degenerate_geometry", "objects[0].radiusM", "Use 0.02 to 100."),
    "create-path-one-point": case("CreateScene", create(obj(id="p", kind="path", points=[[0, 0, 0]])),
                                  "bad_value", "objects[0].points", "Use 2 to 2048 points."),
    "create-chevron-on-tube": case("CreateScene", create(obj(id="p", kind="path", points=P, stroke={"style": "tube"},
                                                             dash={"kind": "chevron"})), "bad_value", "objects[0].dash.kind", 'Use kind "dash" on tubes and box outlines, or stroke.style "screen".'),
    "create-callout-five-lines": case("CreateScene", create(obj(id="c", kind="callout", anchor={"point": [0, 0, 0]},
                                                                text="a\nb\nc\nd\ne")), "bad_value", "objects[0].text", "Lines wrap at 32 characters. Shorten the text or use fewer line breaks."),
    "create-callout-size-range": case("CreateScene", create(obj(id="c", kind="callout", anchor={"point": [0, 0, 0]}, text="x",
                                                                sizePx=41)), "bad_value", "objects[0].sizePx", num_range("14", "40")),
    "apply-patch-kind": case("ApplyScene", {"scene": "{scene}", "ops": [{"op": "patch", "id": "ball", "set": {"kind": "ring"}}]},
                             "bad_value", "ops[0].set.kind", "Put a new object to change its kind.", setup=[BASE]),
    "apply-patch-dotted-range": case("ApplyScene", {"scene": "{scene}", "ops": [
        {"op": "patch", "id": "ball", "set": {"follow.durationSec": 99999}}]}, "bad_value", "ops[0].set.follow.durationSec", num_range("0.1", "3600"),
        setup=[BASE]),
    "apply-third-op-bad": case("ApplyScene", {"scene": "{scene}", "ops": [
        {"op": "put", "object": {"id": "a", "kind": "sphere", "center": [0, 0, 0]}},
        {"op": "put", "object": {"id": "b", "kind": "sphere", "center": [1, 0, 0]}},
        {"op": "put", "object": {"id": "c", "kind": "sphere", "center": [2, 0, 0], "radiusM": 500}}]},
        "bad_value", "ops[2].object.radiusM", num_range("0.02", "100"), setup=[BASE]),
    "playback-seek-both": case("SetPlayback", {"scene": "{scene}", "action": "seek", "t": 0.5, "timeSec": 1},
                               "bad_value", "timeSec", "Use t (0..1 of the horizon) or timeSec (seconds).", setup=[BASE]),
    "playback-seek-t-zero-horizon": case("SetPlayback", {"scene": "{scene}", "action": "seek", "t": 0.5},
                                         "bad_value", "t", "Seek with timeSec instead.", setup=[STILL]),
    "playback-rate-range": case("SetPlayback", {"scene": "{scene}", "action": "rate", "rate": 9}, "bad_value", "rate", num_range("0", "8"),
                                setup=[BASE]),
    "close-scene-and-all": case("CloseScene", {"scene": "{scene}", "all": True}, "bad_value", "all", "Remove one of them."),
    "samplepath-two-selectors": case("SamplePath", {"points": P, "count": 2, "at": [0]}, "bad_value", "count", "Remove count or at."),
    "project-too-many-points": case("Project", {"points": [[0, 0, 0]] * 257}, "bad_value", "points", "Use [[x,y,z], ...]."),
    "demo-distance-range": case("Demo", {"name": "tour", "distanceM": 5}, "bad_value", "distanceM", num_range("10", "1000")),
    "create-schema-fraction": case("CreateScene", create(schema=1.5), "bad_value", "schema", "This pack supports schema 2."),
    "apply-revision-fraction": case("ApplyScene", {"scene": "{scene}", "expectRevision": 1.5, "ops": []}, "bad_value",
                                    "expectRevision", "Use the revision returned by the last write.", setup=[BASE]),
    "samplepath-count-fraction": case("SamplePath", {"points": P, "count": 2.5}, "bad_value", "count", "Use 1 to 4096."),
    "demo-unknown-name": case("Demo", {"name": "galaxy"}, "bad_value", "name", "Use one of: tour, region, route, callout."),

    # ---- bad_reference --------------------------------------------------------------------------
    "create-follow-missing-path": case("CreateScene", create(obj(id="s", kind="sphere", follow={"path": "nope"})),
                                       "bad_reference", "objects[0].follow.path", "Remove or retarget 's' in the same request, or point it at an existing object."),
    "create-anchor-cycle": case("CreateScene", create(obj(id="a", kind="sphere", anchor={"object": "b"}),
                                                      obj(id="b", kind="ring", anchor={"object": "a"})),
                                "bad_reference", "objects[0].anchor.object", "Break the cycle by anchoring one object to a point or to an object without an anchor."),
    "create-follow-wrong-kind": case("CreateScene", create(obj(id="r", kind="ring", center=[0, 0, 0]),
                                                           obj(id="s", kind="sphere", follow={"path": "r"})),
                                     "bad_reference", "objects[1].follow.path", "Point follow.path at a path object."),
    "apply-remove-followed-path": case("ApplyScene", {"scene": "{scene}", "ops": [{"op": "remove", "id": "route"}]},
                                       "bad_reference", "ops[0].id", "Remove or retarget 'ball' in the same request, or point it at an existing object.", setup=[BASE]),

    # ---- the remaining codes --------------------------------------------------------------------
    "create-duplicate-id": case("CreateScene", create(obj(id="s", kind="sphere", center=[0, 0, 0]),
                                                      obj(id="s", kind="sphere", center=[1, 0, 0])),
                                "duplicate_id", "objects[1].id", "Give every object a unique id."),
    "create-degenerate-box": case("CreateScene", create(obj(id="b", kind="box", min=[0, 0, 0], max=[1, 0, 1])),
                                  "degenerate_geometry", "objects[0].max", "Give min and max different values on every axis."),
    "create-degenerate-path": case("CreateScene", create(obj(id="p", kind="path", points=[[0, 0, 0], [0, 0, 0.0005]])),
                                   "degenerate_geometry", "objects[0].points", "Use at least two points more than 1 mm apart."),
    # R77: `visibility` is removed; occlusion is the scene's layer (spec 04 § Objects).
    "create-visibility-removed": case("CreateScene", create(obj(id="s", kind="sphere", center=[0, 0, 0], visibility="terrain")),
                                      "bad_request", "objects[0].visibility", VISIBILITY_REMOVED),
    "create-scene-exists": case("CreateScene", create(), "scene_exists", "scene", "Pass replace:true to replace it, or edit it with ApplyScene.", setup=[STILL]),
    "apply-no-such-scene": case("ApplyScene", {"scene": "{scene}", "ops": []}, "no_such_scene", "scene", NO_SCENE),
    "get-no-such-scene": case("GetScene", {"scene": "{scene}"}, "no_such_scene", "scene", NO_SCENE),
    "inspect-no-such-scene": case("Inspect", {"scene": "{scene}"}, "no_such_scene", "scene", NO_SCENE),
    "apply-no-such-object": case("ApplyScene", {"scene": "{scene}", "ops": [{"op": "remove", "id": "nope"}]},
                                 "no_such_object", "ops[0].id", NO_OBJECT, setup=[BASE]),
    "inspect-no-such-object": case("Inspect", {"scene": "{scene}", "ids": ["nope"]}, "no_such_object", "ids[0]", NO_OBJECT, setup=[BASE]),
    "apply-revision-conflict": case("ApplyScene", {"scene": "{scene}", "expectRevision": 7, "ops": []},
                                    "revision_conflict", "expectRevision", "Read the scene again with GetScene, then retry with its revision.", setup=[BASE]),
    "create-limit-points": case("CreateScene", create(obj(id="p", kind="path", points={"$points": 2049})),
                                "limit_points", "objects[0].points", "Split the path, or thin its points."),
    "create-limit-objects": case("CreateScene", create(*[obj(id=f"s{i}", kind="sphere", center=[i, 0, 0]) for i in range(513)]),
                                 "limit_objects", "objects", "Split the objects over several scenes."),
    "create-limit-scenes": case("CreateScene", create(), "limit_scenes", "scene", "Close scenes you no longer need.",
                                fill={"count": 64, "input": {"scene": "{scene}-f{i}", "layer": "overlay", "objects": [],
                                                             "scope": "session", "ttlSec": 60}},
                                note="the 65th scene of one owner (per-owner limit 64)"),
    "create-request-too-large": case("CreateScene", create(obj(id="c", kind="callout", anchor={"point": [0, 0, 0]},
                                                               text={"$repeat": ["x", 1 << 20]})), "request_too_large", "", "Split the objects over several ApplyScene calls."),
}

# Codes from spec 04 § Errors that no input can reach over MCP, and why.
UNREACHABLE = {
    "owner_unavailable": "export-only, while Gate G4 has not passed (Task 13)",
    "renderer_unavailable": "only from Demo with no camera, a game state, not an input; covered by Demo_ReplaceOnlyOwnAndNoCamera",
    "internal": "a caught exception, not an input; covered by Api_InternalAndSizeCheck",
    "bad_state": "DEV DebugTextures only (T18, 09-debug-textures.md): a state mismatch of the held texture",
    "limit_requests": "DEV DebugTextures only (T18, 09-debug-textures.md): more than 4 pending requests",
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
