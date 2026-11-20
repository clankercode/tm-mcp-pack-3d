"""Scratch driver for the HzProbe plugin on l5: hz.py <cmd...>  (prints the HZ log lines the command produced)."""
import os
import sys
import time
from pathlib import Path

REPO = Path("/home/xertrov/src/openplanet/my-plugins/tm-mcp-pack-3d")
sys.path.insert(0, str(REPO / "tests/live"))
from conftest import Bridge, bridge_port  # noqa: E402

LOG = Path(os.environ["OPENPLANET_DIR"]) / "Openplanet.log"


def hz(b, cmd, wait=1.5):
    size = LOG.stat().st_size
    seq = int(b.ok("GetPluginSetting", {"id": "HzProbe", "varName": "S_Seq"}).get("value", 0) or 0)
    b.ok("SetPluginSetting", {"id": "HzProbe", "varName": "S_Cmd", "value": cmd, "save": False})
    b.ok("SetPluginSetting", {"id": "HzProbe", "varName": "S_Seq", "value": seq + 1, "save": False})
    time.sleep(wait)
    with open(LOG, "rb") as f:
        f.seek(size)
        out = f.read().decode("utf-8", "replace")
    lines = [ln.split("[HzProbe]", 1)[1].strip() for ln in out.splitlines() if "[HzProbe]" in ln]
    return lines


if __name__ == "__main__":
    b = Bridge(bridge_port())
    for ln in hz(b, " ".join(sys.argv[1:]), float(os.environ.get("HZ_WAIT", "1.5"))):
        print(ln)
