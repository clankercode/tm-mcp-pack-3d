"""Host-only checks of the pack surface and the validation corpus. No game, no bridge.

The published schemas, descriptions and metadata are read from the JSON literals in src/Schemas.as, and
validated with a real Draft 2020-12 validator, the same draft the Rust MCP adapter compiles
(tm-control-mcp/mcp-cli/src/lib.rs compile_schema).
"""
import json
from pathlib import Path
import re
import unittest

import jsonschema

ROOT = Path(__file__).resolve().parents[1]
SCHEMAS_AS = ROOT / "src" / "Schemas.as"
CORPUS = ROOT / "tests" / "validation"
SPEC04 = ROOT / "docs" / "spec" / "04-scene-model.md"
SPEC05 = ROOT / "docs" / "spec" / "05-tools.md"


def schemas_source():
    return SCHEMAS_AS.read_text()


def literal(name):
    """A `const string <name>` literal from Schemas.as: triple-quoted, or an ordinary escaped string."""
    src = schemas_source()
    m = re.search(r'const string ' + name + r' = """(.*?)""";', src, re.S)
    if m:
        return m.group(1)
    m = re.search(r'const string ' + name + r' = "((?:[^"\\]|\\.)*)";', src)
    assert m, name
    return m.group(1).replace('\\"', '"').replace("\\\\", "\\")


def tool_names():
    m = re.search(r'kToolNames = \{(.*?)\};', schemas_source(), re.S)
    return re.findall(r'"(\w+)"', m.group(1))


def input_schema(tool):
    schema = json.loads(literal("kInput" + tool))
    if tool in ("CreateScene", "ApplyScene"):
        schema["$defs"] = json.loads(literal("kObjectDefs"))
    return schema


def spec_codes():
    text = SPEC04.read_text().split("## Errors", 1)[1].split("## Accepted", 1)[0]
    codes = set()
    for row in re.findall(r"^\| (`[^|]+) \|", text, re.M):
        codes.update(re.findall(r"`([a-z_]+)`", row))
    return codes


def expand(value):
    if isinstance(value, dict):
        if set(value) == {"$repeat"}:
            return value["$repeat"][0] * value["$repeat"][1]
        if set(value) == {"$points"}:
            return [[round(i * 0.01, 2), 0, 0] for i in range(value["$points"])]
        return {k: expand(v) for k, v in value.items()}
    if isinstance(value, list):
        return [expand(v) for v in value]
    return value


def cases():
    return {p.stem: json.loads(p.read_text()) for p in sorted(CORPUS.glob("*.json"))}


class PackSurface(unittest.TestCase):
    def test_tool_list_matches_spec05(self):
        spec = SPEC05.read_text().split("## Tool list", 1)[1].split("## Common", 1)[0]
        listed = re.findall(r"^\| `(\w+)` \|", spec, re.M)
        # DebugTextures is the DEV-only T18 tool (09-debug-textures.md); it joins kToolNames with T18.
        listed = [t for t in listed if t != "DebugTextures"]
        self.assertEqual(tool_names(), listed)

    def test_descriptions(self):
        layer = literal("kFactLayer")
        capture = literal("kFactCapture")
        # The spec wraps its sentences and backticks `capture`; collapse whitespace and drop backticks.
        spec = " ".join(SPEC05.read_text().replace('\\"', '"').replace("`", "").split())
        self.assertIn(layer, spec)
        self.assertIn(capture, spec)
        for tool in tool_names():
            desc = literal("kDesc" + tool)
            self.assertLessEqual(len(desc), 400, tool)
            self.assertTrue("Draw3D." in desc or "Visual." in desc, f"{tool} names no next tool")
        for tool in ("CreateScene", "SetLayer", "Status"):
            self.assertIn(layer, literal("kDesc" + tool))
            self.assertIn(capture, literal("kDesc" + tool))

    def test_published_schemas_are_loose(self):
        for tool in tool_names():
            schema = input_schema(tool)
            jsonschema.Draft202012Validator.check_schema(schema)
            self.assertEqual(schema["type"], "object", tool)
            self.assertIs(schema["additionalProperties"], False, tool)
            for key, prop in schema["properties"].items():
                # Below the top level: container types only, no items/oneOf/enum/ranges. Top-level
                # properties may carry an enum of names (Demo.layer since T17); the pack still validates.
                self.assertTrue(set(prop) <= {"type", "enum"}, f"{tool}.{key}: {sorted(prop)}")
            self.assertIn("schema", schema["properties"], tool)
            self.assertNotIn("oneOf", schema, tool)
            for key in schema.get("required", []):
                self.assertIn(key, schema["properties"], tool)
        # $defs are informational: valid schemas, unreferenced from the root.
        defs = json.loads(literal("kObjectDefs"))
        for name, d in defs.items():
            jsonschema.Draft202012Validator.check_schema({"$defs": defs, **d})
        self.assertNotIn("$ref", json.dumps({k: v for k, v in input_schema("CreateScene").items() if k != "$defs"}))

    def test_metadata(self):
        annotations = json.loads(literal("kAnnotations"))
        outputs = json.loads(literal("kOutputSchemas"))
        self.assertEqual(sorted(annotations), sorted(tool_names()))
        self.assertEqual(sorted(outputs), sorted(tool_names()))
        reads = {"GetScene", "ListScenes", "Inspect", "SamplePath", "Project"}
        # Spec 05 (0281d2b): MCP defaults destructiveHint to true without readOnlyHint, so the other writes
        # say false explicitly.
        explicit_false = {"Status", "CreateScene", "ApplyScene", "SetLayer", "SetPlayback", "Demo"}
        for tool, a in annotations.items():
            self.assertIs(a["openWorldHint"], False, tool)
            self.assertEqual(a.get("readOnlyHint", False), tool in reads, tool)
            self.assertEqual(a.get("destructiveHint", False), tool == "CloseScene", tool)
            if tool in explicit_false:
                self.assertIs(a.get("destructiveHint"), False, f"{tool} must carry destructiveHint: false")
            if tool == "CloseScene":
                self.assertIs(a.get("destructiveHint"), True, tool)
            self.assertLessEqual(set(a), {"title", "readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint"})
        for tool, schema in outputs.items():
            jsonschema.Draft202012Validator.check_schema(schema)
            self.assertEqual(schema["type"], "object", tool)

    def test_status_example_matches_output_schema(self):
        spec = SPEC05.read_text().split("## `Status`", 1)[1]
        example = re.search(r"```json\n(.*?)```", spec, re.S).group(1)
        example = re.sub(r"/\*.*?\*/", "", example)
        jsonschema.validate(json.loads(example), json.loads(literal("kOutputSchemas"))["Status"])

    def test_world_gate_table_is_wired_to_the_build_flag(self):
        """T15 final review I1: the world gate table must be able to take effect in a release build.

        WorldReasonText feeds the table IsDevBuild() — the same flag native's Gate() uses — never
        Meta::IsDeveloperMode(), which is true in every state where the world layer could draw (native
        needs developer mode), so the table was bypassed exactly when it mattered. The DEV suite cannot
        see this (its build flag is true there too), so the wiring is pinned here, where both profiles
        are inspectable.
        """
        renderer_state = (ROOT / "src" / "RendererState.as").read_text()
        self.assertIn(
            "FirstFailedWorldGate(IsDevBuild())", renderer_state,
            "WorldReasonText must feed the world gate table the build flag",
        )
        self.assertNotIn(
            "FirstFailedWorldGate(Meta::IsDeveloperMode())", renderer_state,
            "Meta::IsDeveloperMode() bypasses the world gate table in every state where the world layer could draw",
        )
        native = (ROOT / "src" / "Native.as").read_text()
        self.assertIn(
            "Meta::IsDeveloperMode(), IsDevBuild()", native,
            "the publish tick feeds Tick (and so Gate) the build flag as its dev argument",
        )


class Corpus(unittest.TestCase):
    def test_size_and_shape(self):
        all_cases = cases()
        self.assertGreaterEqual(len(all_cases), 30)
        names = set(tool_names())
        codes = spec_codes()
        for name, c in all_cases.items():
            self.assertLessEqual(set(c), {"tool", "input", "expect", "setup", "setupFill", "note"}, name)
            self.assertIn(c["tool"], names, name)
            self.assertIn(c["expect"]["adapter"], ("invalid_input", None), name)
            self.assertEqual(set(c["expect"]["pack"]), {"code", "path", "hint"}, name)
            self.assertIn(c["expect"]["pack"]["code"], codes, name)
            self.assertIsInstance(c["expect"]["pack"]["path"], str, name)
            # Spec 08 A9: the exact hint, a non-empty sentence. Three spec hints (R77) are not sentences:
            # layer_required ends with its closing parenthesis, ApplyScene's set.layer hint is the verbatim
            # "use Draw3D.SetLayer" (spec 05 § ApplyScene), and the schema-1 hint names the migration note
            # (spec 06 § R77 contract change).
            hint = c["expect"]["pack"]["hint"]
            self.assertIsInstance(hint, str, name)
            self.assertTrue(hint.endswith((".", ")"))
                            or hint in ("use Draw3D.SetLayer",
                                        "schema 2: CreateScene needs layer; see consumer-migration-r77.md"),
                            f"{name}: {hint!r}")
            for setup in c.get("setup", []):
                self.assertEqual(setup["scene"], "{scene}", name)
            if "setupFill" in c:
                fill = c["setupFill"]
                self.assertEqual(set(fill), {"count", "input"}, name)
                self.assertTrue(fill["input"]["scene"].startswith("{scene}-") and "{i}" in fill["input"]["scene"], name)

    def test_hints_appear_in_the_source(self):
        """Every expected hint is a literal in src/*.as, or the output of one of the pack's concatenations."""
        source = "".join(p.read_text() for p in (ROOT / "src").glob("*.as") if not p.stem.endswith("_Test"))
        source = source.replace('\\"', '"')
        templates = {  # hint pattern -> the concatenation in the source that builds it
            r"Use a finite number between -?[0-9.]+ and -?[0-9.]+ \(inclusive\)\.":
                '"Use a finite number between " + lo + " and " + hi + " (inclusive)."',
            r"Supply (a|an) \w+ for this field\.": '"Supply " + expected + " for this field."',
            r"Use one of: [a-z, ]+\.": '"Use one of: " + Text::Join(allowed, ", ") + "."',
            r"Remove or retarget '[^']+' in the same request, or point it at an existing object\.":
                '"Remove or retarget \'" + o.id + "\' in the same request, or point it at an existing object."',
            r"Use 2 to 2048 points\.": '"Use 2 to " + kMaxPathInputPoints + " points."',
            r"Use 1 to 4096\.": '"Use 1 to " + kMaxSamples + "."',
            r"Use 0\.02 to 100\.": '"Use " + lo + " to " + hi + "."',  # SizeNum's degenerate_geometry hint
            r"Remove count or at\.": '"Remove " + selectors[i] + " or " + selector + "."',
        }
        for name, c in cases().items():
            hint = c["expect"]["pack"]["hint"]
            if hint in source:
                continue
            built = [code for pattern, code in templates.items() if re.fullmatch(pattern, hint)]
            self.assertTrue(built, f"{name}: hint {hint!r} is neither a literal nor a known concatenation")
            self.assertIn(built[0], source, f"{name}: the concatenation for {hint!r} is gone")

    def test_every_reachable_code_is_covered(self):
        covered = {c["expect"]["pack"]["code"] for c in cases().values()}
        unreachable = {line.split(":", 1)[0] for line in (CORPUS / "unreachable.txt").read_text().splitlines() if line}
        self.assertEqual(spec_codes() - covered, unreachable)
        self.assertFalse(covered & unreachable)

    def test_adapter_layer_agrees_with_published_schemas(self):
        """An adapter case fails the published schema; a pack case passes it, so it reaches the pack."""
        for name, c in cases().items():
            schema = input_schema(c["tool"])
            inp = json.loads(json.dumps(expand(c["input"])).replace("{scene}", "t9-x"))
            errors = list(jsonschema.Draft202012Validator(schema).iter_errors(inp))
            if c["expect"]["adapter"] == "invalid_input":
                self.assertTrue(errors, f"{name}: the adapter would accept it")
            else:
                self.assertFalse(errors, f"{name}: the adapter would reject it: {[e.message for e in errors]}")
            fills = [c["setupFill"]["input"]] if "setupFill" in c else []
            for setup in c.get("setup", []) + fills:
                setup = json.loads(json.dumps(setup).replace("{scene}", "t9-x").replace("{i}", "0"))
                self.assertFalse(list(jsonschema.Draft202012Validator(input_schema("CreateScene")).iter_errors(setup)), name)

    def test_dev_tool_never_reaches_a_release_build(self):
        """T18 (spec 09 § Gating): DebugTextures is DEV-only in the release surface and the source.

        The release tool registry must not list it, DebugTextures.as must be wholly #if DEV-wrapped, and
        every mention in the other sources must sit inside a #if DEV region (Openplanet's preprocessor
        strips them in a release build).
        """
        self.assertNotIn("DebugTextures", tool_names())
        dev = (ROOT / "src" / "DebugTextures.as").read_text().splitlines()
        self.assertEqual(dev[0].strip(), "#if DEV", "DebugTextures.as must start with #if DEV")
        self.assertEqual(dev[-1].strip(), "#endif", "DebugTextures.as must end with #endif")

        def strip_dev_blocks(text):
            # Models the preprocessor a release build runs: drops #if DEV blocks, keeps everything
            # else. M8: a nested non-DEV #if inside a DEV block must not eat the DEV #endif (its
            # #endif belongs to the nested condition), and the #else branch of a #if DEV is
            # release-side content that stays visible to the guard.
            out = []
            dev_depth = 0     # open #if DEV blocks (dropped, or past their #else: kept)
            in_else = []      # per open #if DEV: True once its #else started
            nested = []       # per open #if DEV: nested #if/#endif pairs opened inside it
            other_depth = 0   # a non-DEV conditional at top level (kept; tracked so its #endif is not miscounted)
            for line in text.splitlines():
                stripped = line.strip()
                if stripped.startswith("#if "):
                    if dev_depth == 0:
                        if stripped.startswith("#if DEV"):
                            dev_depth += 1
                            in_else.append(False)
                            nested.append(0)
                        else:
                            other_depth += 1
                            out.append(line)
                    else:
                        nested[-1] += 1
                    continue
                if stripped == "#else" and dev_depth > 0 and nested[-1] == 0:
                    in_else[-1] = True
                    continue
                if stripped == "#endif":
                    if dev_depth > 0:
                        if nested[-1] > 0:
                            nested[-1] -= 1
                        else:
                            dev_depth -= 1
                            in_else.pop()
                            nested.pop()
                    else:
                        if other_depth > 0:
                            other_depth -= 1
                        out.append(line)
                    continue
                if dev_depth == 0 or in_else[-1]:
                    out.append(line)
            return "\n".join(out)

        for path in sorted((ROOT / "src").glob("*.as")):
            if path.name == "DebugTextures.as" or path.stem.endswith("_Test"):
                continue  # test sources only ever compile in DEV builds
            remaining = strip_dev_blocks(path.read_text())
            self.assertNotIn(
                "DebugTextures", remaining,
                f"{path.name}: a release-build reference to the DEV tool outside #if DEV",
            )


if __name__ == "__main__":
    unittest.main()
