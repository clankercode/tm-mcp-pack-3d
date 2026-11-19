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
        self.assertEqual(tool_names(), listed)

    def test_descriptions(self):
        xray = literal("kFactXray")
        capture = literal("kFactCapture")
        spec = SPEC05.read_text()
        # The facts are the spec's sentences, with the spec's backticks dropped.
        self.assertIn(xray, spec)
        self.assertIn(capture.replace("Draw3D.Status capture", "Draw3D.Status\n   `capture`"), spec.replace("`capture`)", "`capture`)"))
        for tool in tool_names():
            desc = literal("kDesc" + tool)
            self.assertLessEqual(len(desc), 400, tool)
            self.assertTrue("Draw3D." in desc or "Visual." in desc, f"{tool} names no next tool")
        for tool in ("CreateScene", "Status"):
            self.assertIn(xray, literal("kDesc" + tool))
            self.assertIn(capture, literal("kDesc" + tool))

    def test_published_schemas_are_loose(self):
        for tool in tool_names():
            schema = input_schema(tool)
            jsonschema.Draft202012Validator.check_schema(schema)
            self.assertEqual(schema["type"], "object", tool)
            self.assertIs(schema["additionalProperties"], False, tool)
            for key, prop in schema["properties"].items():
                # Below the top level: container types only, no items/oneOf/enum/ranges.
                self.assertEqual(set(prop), {"type"}, f"{tool}.{key}")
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
        for tool, a in annotations.items():
            self.assertIs(a["openWorldHint"], False, tool)
            self.assertEqual(a.get("readOnlyHint", False), tool in reads, tool)
            self.assertEqual(a.get("destructiveHint", False), tool == "CloseScene", tool)
            self.assertLessEqual(set(a), {"title", "readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint"})
        for tool, schema in outputs.items():
            jsonschema.Draft202012Validator.check_schema(schema)
            self.assertEqual(schema["type"], "object", tool)

    def test_status_example_matches_output_schema(self):
        spec = SPEC05.read_text().split("## `Status`", 1)[1]
        example = re.search(r"```json\n(.*?)```", spec, re.S).group(1)
        example = re.sub(r"/\*.*?\*/", "", example)
        jsonschema.validate(json.loads(example), json.loads(literal("kOutputSchemas"))["Status"])


class Corpus(unittest.TestCase):
    def test_size_and_shape(self):
        all_cases = cases()
        self.assertGreaterEqual(len(all_cases), 30)
        names = set(tool_names())
        codes = spec_codes()
        for name, c in all_cases.items():
            self.assertLessEqual(set(c), {"tool", "input", "expect", "setup", "note"}, name)
            self.assertIn(c["tool"], names, name)
            self.assertIn(c["expect"]["adapter"], ("invalid_input", None), name)
            self.assertIn(c["expect"]["pack"]["code"], codes, name)
            self.assertIsInstance(c["expect"]["pack"]["path"], str, name)
            for setup in c.get("setup", []):
                self.assertEqual(setup["scene"], "{scene}", name)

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
            for setup in c.get("setup", []):
                setup = json.loads(json.dumps(setup).replace("{scene}", "t9-x"))
                self.assertFalse(list(jsonschema.Draft202012Validator(input_schema("CreateScene")).iter_errors(setup)), name)


if __name__ == "__main__":
    unittest.main()
