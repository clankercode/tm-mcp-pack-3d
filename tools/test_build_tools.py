"""Host-only fixtures; never contact a real game or stage into its Plugins tree."""
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

TOOLS = Path(__file__).resolve().parent
ROOT = TOOLS.parent
SLUG = "tm-mcp-pack-3d"


def load_tool(name):
    spec = importlib.util.spec_from_file_location(name, TOOLS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def maps_entry(path):
    info = path.stat()
    return f"1-2 r-xp 00000000 {os.major(info.st_dev):02x}:{os.minor(info.st_dev):02x} {info.st_ino} {path}\n"


class BuildToolsTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix=".draw3d-host-test.", dir=ROOT)
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.proc = self.root / "proc"
        self.proc.mkdir()

    def set_up_bridge(self):
        self.reload = load_tool("reload-plugin")
        prefix = self.root / "lease-prefix"
        (prefix / "dosdevices").mkdir(parents=True)
        (prefix / "dosdevices/c:").symlink_to("../drive_c")
        self.op = prefix / "drive_c/users/steamuser/OpenplanetNext"
        self.dest = self.op / "Plugins" / SLUG
        self.dest.mkdir(parents=True)
        self.log = self.op / "Openplanet.log"
        self.log.write_text("before\n")
        (self.proc / "net").mkdir()
        (self.proc / "net/tcp").write_text(
            "header\n 0: 0100007F:7544 00000000:0000 0A 0:0 0:0 0 1000 0 87654\n"
        )
        (self.proc / "sys/kernel/random").mkdir(parents=True)
        (self.proc / "sys/kernel/random/boot_id").write_text("fixture-boot\n")
        pid = self.proc / "321"
        (pid / "fd").mkdir(parents=True)
        (pid / "fd/10").symlink_to("socket:[87654]")
        (pid / "environ").write_bytes(os.fsencode(f"WINEPREFIX={prefix}") + b"\0")
        self.listener_stat = pid / "stat"
        self.listener_stat.write_text("321 (mock listener) S " + "0 " * 18 + "1234 0\n")
        self.actions = []
        self.loaded = {}
        self.rotate = False
        self.mock_port_verified = False
        self.timeouts = {}          # tool/action -> the --timeout call.py was given
        self.load_times_out = set() # plugin ids whose load reply is lost (the self-check suite outlasts the socket)
        self.busy_after_lost = 0    # status calls that time out after such a load, before the bridge answers again
        self.busy_polls = 0

    def call_cli(self, argv, **options):
        del options
        self.mock_port_verified = self.mock_port_verified or argv[argv.index("--port") + 1] == "30020"
        name, args = argv[-2], json.loads(argv[-1])
        self.actions.append((name, args))
        key = f"{name}:{args.get('action', '')}"
        self.timeouts[key] = float(argv[argv.index("--timeout") + 1]) if "--timeout" in argv else 5.0
        lost = {"ok": False, "error": "Could not reach TM Control MCP at 127.0.0.1:30020: timed out", "data": None}
        if name == "ControlPlugin" and args.get("action") == "status" and self.busy_polls > 0:
            self.busy_polls -= 1
            return subprocess.CompletedProcess(argv, 4, json.dumps(lost))
        response = {"success": True}
        if name == "GetPlugin":
            self.assertEqual(args, {"id": "tm-control-mcp", "includeSourcePath": True})
            output = {"source": "UserFolder", "sourcePath": "C:/users/steamuser/OpenplanetNext/Plugins/tm-control-mcp/"}
        elif name == "ListPlugins":
            output = {"plugins": list(self.loaded.values())}
        else:
            self.assertEqual(name, "ControlPlugin")
            plugin_id = args["id"]
            if args["action"] == "status":
                output = self.loaded.get(plugin_id)
                if output is None:
                    response.update(success=False, code="not_found")
            elif args["action"] == "load":
                if plugin_id == SLUG:
                    self.loaded.clear()
                plugin = dict(id=plugin_id, enabled=True)
                self.loaded[plugin_id] = plugin
                if self.rotate:
                    self.log.rename(self.log.with_suffix(".old"))
                    self.log.write_text("replacement\n")
                    self.rotate = False
                with self.log.open("a") as output_log:
                    output_log.write(f"[ScriptEngine] [TRAC] Loaded plugin '{plugin_id}'\n")
                if plugin_id in self.load_times_out:
                    self.load_times_out.discard(plugin_id)
                    self.busy_polls = self.busy_after_lost
                    return subprocess.CompletedProcess(argv, 4, json.dumps(lost))
                output = {"plugin": plugin}
            else:
                self.assertEqual(args["action"], "setEnabled")
                output = {"enabled": args["enabled"]}
        response["output"] = output
        return subprocess.CompletedProcess(argv, 0, json.dumps({"ok": True, "data": {"result": response}}))

    @contextlib.contextmanager
    def bridge(self):
        with (patch.object(self.reload, "ROOT", self.root),
              patch.object(self.reload, "PROC_ROOT", self.proc, create=True),
              patch.object(self.reload, "log", self.log, create=True),
              patch.object(self.reload.subprocess, "run", side_effect=self.call_cli),
              patch.dict(os.environ, OPENPLANET_DIR=str(self.op), TM_MCP_PORT="30020"),
              contextlib.redirect_stdout(io.StringIO())):
            yield

    def test_empty_dependents_checks_destination_and_loads_via_lease_port(self):
        self.set_up_bridge()
        with self.bridge():
            with self.assertRaisesRegex(RuntimeError, "does not match"):
                self.reload.reload(self.dest.with_name("wrong-plugin-directory"))
            self.assertFalse(any(args.get("action") == "load" for _, args in self.actions))
            self.actions.clear()
            self.reload.reload(self.dest)
        self.assertTrue(self.mock_port_verified)
        self.assertEqual(self.actions[-2:], [
            ("ListPlugins", {"includeSourcePath": True}),
            ("ControlPlugin", {"action": "load", "id": SLUG}),
        ])
        self.assertFalse((self.root / ".superpowers/draw3d-reload.json").exists())

    def test_rotated_log_retry_restores_saved_dependents(self):
        self.set_up_bridge()
        consumer = "fixture-consumer"
        self.loaded[consumer] = dict(id=consumer, dependencies=[SLUG], source="UserFolder", type="Folder", enabled=False)
        self.rotate = True
        snapshot = self.root / ".superpowers/draw3d-reload.json"
        with self.bridge():
            with self.assertRaisesRegex(RuntimeError, "rotated or truncated"):
                self.reload.reload(self.dest)
            self.assertTrue(snapshot.exists())
            self.assertNotIn(consumer, self.loaded)
            # PID reuse (different /proc start time) must not reuse the snapshot.
            original = self.listener_stat.read_text()
            self.listener_stat.write_text(original.replace("1234", "1235"))
            with self.assertRaisesRegex(RuntimeError, "different session"):
                self.reload.reload(self.dest)
            self.listener_stat.write_text(original)
            self.actions.clear()
            self.reload.reload(self.dest)
        self.assertNotIn("ListPlugins", [name for name, _ in self.actions])
        self.assertEqual([(args["action"], args["id"]) for _, args in self.actions if args.get("action") in ("load", "setEnabled")],
                         [("load", SLUG), ("load", consumer), ("setEnabled", consumer)])
        self.assertFalse(snapshot.exists())

    def test_load_uses_a_long_socket_timeout(self):
        # The DEV load runs the self-check suite (~10-25 s) before the bridge answers; call.py's 5 s default lost
        # the reply (tm-map-pack-presentations, 2026-11-23).
        self.set_up_bridge()
        with self.bridge():
            self.reload.reload(self.dest)
        self.assertGreaterEqual(self.timeouts["ControlPlugin:load"], 60)

    def test_lost_load_reply_still_restores_dependents(self):
        # The load reply times out, but the log shows the load: the reload waits for the bridge to answer again
        # and then restores the dependents instead of leaving them unloaded.
        self.set_up_bridge()
        consumer = "fixture-consumer"
        self.loaded[consumer] = dict(id=consumer, dependencies=[SLUG], source="UserFolder", type="Folder", enabled=True)
        self.load_times_out = {SLUG}
        self.busy_after_lost = 2
        with self.bridge(), patch.object(self.reload.time, "sleep"):
            self.reload.reload(self.dest)
        loads = [args["id"] for _, args in self.actions if args.get("action") == "load"]
        self.assertEqual(loads, [SLUG, consumer])
        self.assertIn(consumer, self.loaded)
        self.assertEqual(self.busy_polls, 0)
        self.assertFalse((self.root / ".superpowers/draw3d-reload.json").exists())

    def test_lost_load_reply_without_a_log_load_fails_and_keeps_the_snapshot(self):
        # No "Loaded plugin" line: the lost reply is a real failure, and the dependents snapshot stays for a retry.
        self.set_up_bridge()
        consumer = "fixture-consumer"
        self.loaded[consumer] = dict(id=consumer, dependencies=[SLUG], source="UserFolder", type="Folder", enabled=True)
        original = self.call_cli

        def no_load(argv, **options):
            if json.loads(argv[-1]).get("action") == "load":
                self.actions.append((argv[-2], json.loads(argv[-1])))
                return subprocess.CompletedProcess(argv, 4, json.dumps(
                    {"ok": False, "error": "Could not reach TM Control MCP at 127.0.0.1:30020: timed out", "data": None}))
            return original(argv, **options)

        with self.bridge(), patch.object(self.reload.subprocess, "run", side_effect=no_load), \
                patch.object(self.reload.time, "sleep"):
            with self.assertRaisesRegex(RuntimeError, "timed out"):
                self.reload.reload(self.dest)
        self.assertTrue((self.root / ".superpowers/draw3d-reload.json").exists())

    def test_listener_ignores_same_port_on_unrelated_addresses(self):
        self.set_up_bridge()
        with (self.proc / "net/tcp").open("a") as ipv4:
            ipv4.write(" 1: 0200007F:7544 00000000:0000 0A 0:0 0:0 0 1000 0 98765\n")
        (self.proc / "net/tcp6").write_text(
            "header\n 0: 00000000000000000000000001000000:7544 00000000000000000000000000000000:0000 0A 0:0 0:0 0 1000 0 98766\n"
        )
        other = self.proc / "456" / "fd"
        other.mkdir(parents=True)
        (other / "10").symlink_to("socket:[98765]")
        (other / "11").symlink_to("socket:[98766]")
        prefix, _ = self.reload.listener(30020, self.proc)
        self.assertEqual(prefix, self.root / "lease-prefix")

    def test_listener_rejects_ipv4_wildcard_and_mapped_ipv6_owners(self):
        self.set_up_bridge()
        port = 30020
        (self.proc / "net/tcp").write_text(
            f"header\n 0: 00000000:{port:04X} 00000000:0000 0A 0:0 0:0 0 1000 0 87654\n"
        )
        (self.proc / "net/tcp6").write_text(
            f"header\n 0: 0000000000000000FFFF00000100007F:{port:04X} 00000000000000000000000000000000:0000 0A 0:0 0:0 0 1000 0 98766\n"
        )
        other = self.proc / "456" / "fd"
        other.mkdir(parents=True)
        (other / "10").symlink_to("socket:[98766]")
        with self.assertRaisesRegex(RuntimeError, "Cannot identify a unique Wine listener"):
            self.reload.listener(port, self.proc)

    def test_prune_keeps_overlay_mapping_by_basename_despite_device_mismatch(self):
        bin_dir = self.root / "bin"
        bin_dir.mkdir()
        old = bin_dir / "draw3d_0100_11111111.dll"
        old.touch()
        info = old.stat()
        device = f"{os.major(info.st_dev):02x}:{os.minor(info.st_dev) + 1:02x}"
        game = self.proc / "222"
        game.mkdir()
        (game / "cmdline").write_bytes(b"Trackmania.exe\0")
        (game / "maps").write_text(f"1-2 r-xp 00000000 {device} {info.st_ino} {old} (deleted)\n")
        with contextlib.redirect_stdout(io.StringIO()):
            load_tool("prune-dlls").prune(bin_dir, "draw3d_0100_22222222.dll", self.proc)
        self.assertTrue(old.exists())

    def test_prune_retains_same_basename_in_another_prefix(self):
        old = self.root / "prefix-1/bin/draw3d_0100_11111111.dll"
        other_image = self.root / "prefix-2/bin" / old.name
        for image in (old, other_image):
            image.parent.mkdir(parents=True)
            image.touch()
        self.assertNotEqual(old.stat().st_ino, other_image.stat().st_ino)
        game = self.proc / "222"
        game.mkdir()
        (game / "cmdline").write_bytes(b"C:\\Games\\Trackmania.exe\0")
        (game / "maps").write_text(maps_entry(other_image))
        with contextlib.redirect_stdout(io.StringIO()):
            load_tool("prune-dlls").prune(old.parent, "draw3d_0100_22222222.dll", self.proc)
        self.assertTrue(old.exists())
        self.assertTrue(other_image.exists())

    def test_prune_preserves_mapped_image_for_trackmania_without_exe(self):
        old = self.root / "bin/draw3d_0100_11111111.dll"
        old.parent.mkdir()
        old.touch()
        game = self.proc / "222"
        game.mkdir()
        (game / "cmdline").write_bytes(b"C:\\Games\\Trackmania\0")
        (game / "maps").write_text(maps_entry(old).replace(old.name, "alias.dll"))
        with contextlib.redirect_stdout(io.StringIO()):
            load_tool("prune-dlls").prune(old.parent, "draw3d_0100_22222222.dll", self.proc)
        self.assertTrue(old.exists())

    def test_prune_retains_candidate_swapped_during_scan(self):
        old = self.root / "bin/draw3d_0100_11111111.dll"
        old.parent.mkdir()
        mapped = self.root / "other/alias.dll"
        mapped.parent.mkdir()
        mapped.touch()
        game = self.proc / "222"
        game.mkdir()
        (game / "cmdline").write_bytes(b"Trackmania.exe\0")
        (game / "maps").write_text(maps_entry(mapped))
        tool = load_tool("prune-dlls")
        scan = tool.mapped_images
        # Atomically replace the candidate after its pre-scan stat: first with a hard
        # link to a DLL mapped under another basename, then with an unmapped file.
        swap = old.with_name("swap.tmp")
        for make_swap in (lambda: os.link(mapped, swap), swap.touch):
            old.touch()

            def swapping_scan(proc_root):
                result = scan(proc_root)
                make_swap()
                swap.replace(old)
                return result

            with (patch.object(tool, "mapped_images", swapping_scan),
                  contextlib.redirect_stdout(io.StringIO())):
                tool.prune(old.parent, "draw3d_0100_22222222.dll", self.proc)
            self.assertTrue(old.exists())
            old.unlink()

    def test_prune_keeps_current_mapped_and_unknown_images(self):
        bin_dir = self.root / "Plugins" / SLUG / "bin"
        bin_dir.mkdir(parents=True)
        current, mapped, old = (bin_dir / name for name in (
            "draw3d_0100_11111111.dll", "draw3d_0100_22222222.dll", "draw3d_0100_33333333.dll"))
        for image in (current, mapped, old):
            image.touch()
        game = self.proc / "222"
        game.mkdir()
        cmdline = game / "cmdline"
        cmdline.write_bytes(b"C:\\Games\\Trackmania.exe\0")
        (game / "comm").write_text("MainThread\n")
        prune = load_tool("prune-dlls").prune
        with contextlib.redirect_stdout(io.StringIO()):
            # No maps file: this live game makes the mapping status unknown.
            prune(bin_dir, current.name, self.proc)
            self.assertTrue(old.exists())
            (game / "maps").touch()
            prune(bin_dir, current.name, self.proc)
            self.assertTrue(old.exists())
            # An unresolved file-backed line cannot prove any image unmapped.
            (game / "maps").write_text("1-2 r-xp 00000000 00:00 0 /unresolved/image.dll\n")
            prune(bin_dir, current.name, self.proc)
            self.assertTrue(old.exists())
            (game / "maps").write_text(maps_entry(mapped))
            read_bytes = Path.read_bytes

            def restricted_read(path):
                if path == cmdline:
                    raise PermissionError("hidden argv[0]")
                return read_bytes(path)

            with patch.object(Path, "read_bytes", restricted_read):
                prune(bin_dir, current.name, self.proc)
            self.assertTrue(old.exists())

            def denied_maps(path):
                if path == game / "maps":
                    raise PermissionError("restricted maps")
                return read_bytes(path)

            with patch.object(Path, "read_bytes", denied_maps):
                prune(bin_dir, current.name, self.proc)
            self.assertTrue(old.exists())

            stat, lstat = Path.stat, Path.lstat

            def deny_stat(read):
                def denied(path, *args, **kwargs):
                    if path == old:
                        raise PermissionError("restricted stat")
                    return read(path, *args, **kwargs)
                return denied

            with (patch.object(Path, "stat", deny_stat(stat)),
                  patch.object(Path, "lstat", deny_stat(lstat))):
                prune(bin_dir, current.name, self.proc)
            self.assertTrue(old.exists())
            # A non-Trackmania process mapping the stale DLL does not block pruning.
            other = self.proc / "333"
            other.mkdir()
            (other / "cmdline").write_bytes(b"other.exe\0")
            (other / "maps").write_text(maps_entry(old))
            prune(bin_dir, current.name, self.proc)
        self.assertTrue(current.exists())
        self.assertTrue(mapped.exists())
        self.assertFalse(old.exists())


if __name__ == "__main__":
    unittest.main()
