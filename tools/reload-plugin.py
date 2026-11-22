#!/usr/bin/env python3
"""Managed DEV reload against the local tm-control-mcp endpoint."""
import json
import os
from pathlib import Path, PureWindowsPath
import re
import socket
import struct
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]


def _call_py():
    """tm-control-mcp sits beside the main checkout, never beside a worktree copy of this repo
    (a worktree's parent is .claude/worktrees/). Resolve the main checkout through git."""
    bases = [ROOT]
    try:
        git = subprocess.run(
            ["git", "-C", str(ROOT), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True, text=True, check=True).stdout.strip()
        bases.insert(0, Path(git).resolve().parent)
    except (subprocess.CalledProcessError, OSError):
        pass
    for base in bases:
        call = base.parent / "tm-control-mcp" / "tools" / "call.py"
        if call.is_file():
            return call
    raise RuntimeError(f"tm-control-mcp/tools/call.py not found beside {ROOT} or its main checkout")


CALL = _call_py()
HOST = "127.0.0.1"
PROC_ROOT = Path("/proc")
SLUG = "tm-mcp-pack-3d"


def bridge_port():
    raw = os.environ.get("TM_MCP_PORT", "").strip()
    if not raw:  # fail closed: no default port (30006 is the user's primary game)
        raise ValueError("TM_MCP_PORT must be set explicitly")
    port = int(raw)
    if not 1 <= port <= 65535:
        raise ValueError("TM_MCP_PORT must be between 1 and 65535")
    return port


# A DEV load runs the plugin's self-check suite (~10-25 s for Draw3D) before the bridge can answer, so the load
# call gets a long socket timeout; call.py's 5 s default lost the reply and left dependents unloaded (2026-11-23).
LOAD_TIMEOUT_S = 90
# After a lost load reply: how long to wait for the log's "Loaded plugin" line, and for the bridge to answer again.
LOST_REPLY_LOG_WAIT_S = 90
BRIDGE_BACK_WAIT_S = 60
TRANSPORT_ERRORS = ("timed out", "Could not reach", "Connection refused", "Connection reset")


def tool(name, args, *, missing_ok=False, timeout=None):
    env = dict(os.environ, TM_OPENPLANET_LOG=str(log))
    argv = [sys.executable, "-B", str(CALL), "--skip-process-check", "--host", HOST,
            "--port", str(bridge_port())]
    if timeout is not None:
        argv += ["--timeout", str(timeout)]
    run = subprocess.run(argv + [name, json.dumps(args)], text=True, stdout=subprocess.PIPE, env=env)
    try:
        response = json.loads(run.stdout)
        result = response.get("data", {}).get("result", {})
        if run.returncode == 0 and response.get("ok") is True:
            if result.get("success") is True:
                return result["output"]
            if missing_ok and result.get("code") == "not_found":
                return None
    except (ValueError, AttributeError, KeyError):
        pass
    raise RuntimeError(f"{name} {args} failed (exit {run.returncode}): {run.stdout.strip()}")


def control(action, plugin_id, **args):
    return tool("ControlPlugin", {"action": action, "id": plugin_id, **args},
                missing_ok=action == "status", timeout=LOAD_TIMEOUT_S if action == "load" else None)


def transport_error(exc):
    return any(marker in str(exc) for marker in TRANSPORT_ERRORS)


def wait_for_bridge(plugin_id):
    """After a lost reply the game may still be busy (the self-check suite); poll status until it answers."""
    deadline = time.monotonic() + BRIDGE_BACK_WAIT_S
    while True:
        try:
            return control("status", plugin_id)
        except RuntimeError as exc:
            if not transport_error(exc) or time.monotonic() >= deadline:
                raise
        time.sleep(1.0)


def wine_path(path, prefix):
    if path.startswith("/"):
        return Path(path)
    win = PureWindowsPath(path)
    if not win.is_absolute() or not re.fullmatch(r"[A-Za-z]:", win.drive):
        raise RuntimeError(f"Cannot map bridge path: {path}")
    drive = prefix / "dosdevices" / win.drive.lower()
    return drive.joinpath(*win.parts[1:])


def listener(port, proc_root):
    """Resolve the local TCP listener to its Wine prefix and Linux process identity."""
    # Linux prints the address as native-endian 32-bit words in /proc/net/tcp*.
    sockets = set()
    for table, family, host in (("tcp", socket.AF_INET, HOST),
                                ("tcp6", socket.AF_INET6, f"::ffff:{HOST}")):
        packed = socket.inet_pton(family, host)
        address = "".join(f"{word:08X}" for word, in struct.iter_unpack("=I", packed))
        endpoints = {f"{address}:{port:04X}", f"{'0' * len(address)}:{port:04X}"}
        try:
            rows = (proc_root / "net" / table).read_text().splitlines()[1:]
        except FileNotFoundError:
            continue
        for row in rows:
            fields = row.split()
            if len(fields) > 9 and fields[3] == "0A" and fields[1] in endpoints:
                sockets.add(f"socket:[{fields[9]}]")
    if not sockets:
        raise RuntimeError(f"No local listener found on port {port}")
    owners = []
    for process in proc_root.iterdir():
        if not process.name.isdecimal():
            continue
        try:
            for fd in (process / "fd").iterdir():
                try:
                    if os.readlink(fd) in sockets:
                        owners.append(process)
                        break
                except FileNotFoundError:
                    continue
        except (FileNotFoundError, PermissionError):
            continue
    if len(owners) != 1:
        raise RuntimeError(f"Cannot identify a unique Wine listener on {HOST}:{port}")
    process = owners[0]
    # /proc/<pid>/stat field 22. The comm field can contain spaces and ')'.
    start_time = (process / "stat").read_text().rsplit(")", 1)[1].split()[19]
    boot_id = (proc_root / "sys/kernel/random/boot_id").read_text().strip()
    for entry in (process / "environ").read_bytes().split(b"\0"):
        if entry.startswith(b"WINEPREFIX="):
            return Path(os.fsdecode(entry.split(b"=", 1)[1])), [boot_id, process.name, start_time]
    raise RuntimeError(f"No Wine prefix for the listener on {HOST}:{port}")


def verify_destination(dest):
    bridge = tool("GetPlugin", {"id": "tm-control-mcp", "includeSourcePath": True})
    # Bridge user-folder loads resolve under IO::FromDataFolder("Plugins/").
    # Resolve its own user-folder source using the prefix of the actual listener.
    if bridge["source"] != "UserFolder":
        raise RuntimeError("Cannot establish the running game's user Plugins directory")
    prefix, identity = listener(bridge_port(), PROC_ROOT)
    path = wine_path(bridge["sourcePath"], prefix)
    if (path.parent / SLUG).resolve() != dest.resolve():
        raise RuntimeError(f"Staged destination {dest} does not match the running game's {path.parent / SLUG}")
    return prefix, identity


def dependent_order(plugins):
    """Find the transitive required closure, then emit providers first."""
    closure = {SLUG}
    while True:
        extra = {p["id"] for p in plugins if closure.intersection(p["dependencies"])} - closure
        if not extra:
            break
        closure.update(extra)
    pending = [p for p in plugins if p["id"] in closure and p["id"] != SLUG]
    order = []
    while pending:
        providers = {p["id"] for p in pending}
        layer = [p for p in pending if not providers.intersection(p["dependencies"])]
        if not layer:
            raise RuntimeError("Cycle in loaded Draw3D dependents; refusing reload")
        order.extend(layer)
        pending = [p for p in pending if p not in layer]
    return order


def log_mark():
    stat = log.stat()
    return (stat.st_dev, stat.st_ino), stat.st_size


def load_and_verify(plugin_id, **args):
    identity, before = log_mark()
    print(f"Loading {plugin_id} via tm-control-mcp (fresh log starts at byte {before})", flush=True)
    bridge_error = None
    result = None
    try:
        result = control("load", plugin_id, **args)
        if result["plugin"]["id"] != plugin_id:
            raise RuntimeError(f"Bridge loaded unexpected plugin: {result['plugin']['id']}")
    except RuntimeError as exc:
        bridge_error = exc
    # A lost reply (transport timeout) is not a failed load: the game may have loaded the plugin and still be busy.
    # Let the log decide, waiting longer, then wait for the bridge to answer before anything else is sent.
    lost_reply = bridge_error is not None and transport_error(bridge_error)
    polls = int(LOST_REPLY_LOG_WAIT_S / 0.25) if lost_reply else 20

    for _ in range(polls):
        with log.open("rb") as stream:
            stat = os.fstat(stream.fileno())
            if (stat.st_dev, stat.st_ino) != identity or stat.st_size < before:
                raise RuntimeError("Openplanet.log rotated or truncated; cannot verify this load")
            stream.seek(before)
            lines = stream.read().decode(errors="replace").splitlines()
        building = loaded = failed = False
        relevant = []
        for line in lines:
            if "Starting build for " in line:
                building = f'"{plugin_id}"' in line or f"'{plugin_id}'" in line
            named = (f"'{plugin_id}'" in line or f'"{plugin_id}"' in line
                     or f"[{plugin_id}]" in line or f"/{plugin_id}/" in line.replace("\\", "/"))
            if named or building:
                relevant.append(line)
                if re.search(r"\[\s*(?:ERR|ERROR)\s*\]|:\s*ERR\s*:|compilation failed", line, re.I):
                    failed = True
            if re.search(r"Loaded (?:zipped |legacy )?plugin '" + re.escape(plugin_id) + "'", line):
                loaded = True
                building = False
        if failed or loaded or (bridge_error and not lost_reply):
            break
        time.sleep(0.25)
    for line in relevant:
        if not ('-- Add source:' in line):
            print(line)
    if bridge_error and not (lost_reply and loaded and not failed):
        raise bridge_error
    if not loaded or failed:
        raise RuntimeError(f"No successful load of {plugin_id} in {log} after byte {before}")
    if lost_reply:
        print(f"Load reply for {plugin_id} was lost ({bridge_error}); the log shows the load. Waiting for the bridge.",
              flush=True)
        status = wait_for_bridge(plugin_id)
        if status is None:
            raise RuntimeError(f"{plugin_id} logged a load but the bridge does not list it")
        return status
    return result["plugin"]


def reload(dest):
    # First load legitimately returns not_found; transport/protocol errors do not.
    current = control("status", SLUG)
    prefix, identity = verify_destination(dest)
    # A log rotation invalidates a load's evidence, not the pending recovery.
    key = {"dest": str(dest.resolve()), "listener": identity, "prefix": str(prefix.resolve())}
    snapshot = ROOT / ".superpowers/draw3d-reload.json"
    if snapshot.exists():
        saved = json.loads(snapshot.read_text())
        if saved["target"] != key:
            raise RuntimeError(f"Unrestored dependent snapshot is for a different session: {snapshot}")
        dependents = saved["dependents"]
    else:
        # This bridge's status has no dependents field; ListPlugins supplies the
        # required-dependency and enabled state of every loaded plugin.
        if current is not None and current.get("dependents") == []:
            dependents = []
        else:
            plugins = tool("ListPlugins", {"includeSourcePath": True})["plugins"]
            dependents = dependent_order(plugins)
        if dependents:
            snapshot.parent.mkdir(parents=True, exist_ok=True)
            pending = snapshot.with_suffix(".tmp")
            pending.write_text(json.dumps({"target": key, "dependents": dependents}, indent=2) + "\n")
            pending.replace(snapshot)
    print("Loaded dependents: " + (", ".join(p["id"] for p in dependents) or "none"), flush=True)
    load_and_verify(SLUG)
    for plugin in dependents:
        plugin_id = plugin["id"]
        restored = control("status", plugin_id)
        if restored is None:
            args = {k: plugin[k] for k in ("source", "type")}
            if "sourcePath" in plugin:
                args["path"] = plugin["sourcePath"]
            restored = load_and_verify(plugin_id, **args)
        if restored["enabled"] != plugin["enabled"]:
            output = control("setEnabled", plugin_id, enabled=plugin["enabled"])
            if output["enabled"] != plugin["enabled"]:
                raise RuntimeError(f"Failed to restore enabled state for {plugin_id}")
    snapshot.unlink(missing_ok=True)


if __name__ == "__main__":
    if not os.environ.get("OPENPLANET_DIR", "").strip() or not os.environ.get("TM_MCP_PORT", "").strip():
        sys.exit("Managed reload refused: set OPENPLANET_DIR and TM_MCP_PORT explicitly (no primary defaults)")
    op_dir = Path(os.environ["OPENPLANET_DIR"])
    dest = Path(sys.argv[1]) if len(sys.argv) > 1 else op_dir / "Plugins" / SLUG
    log = dest.parent.parent / "Openplanet.log"
    try:
        reload(dest)
    except (RuntimeError, OSError, ValueError, KeyError) as error:
        sys.exit(f"Managed reload failed: {error}")
