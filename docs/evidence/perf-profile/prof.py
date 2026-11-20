import sys, time, json
sys.path.insert(0, '/home/xertrov/src/openplanet/my-plugins/tm-mcp-pack-3d/tests/live')
from conftest import Bridge
import evidence as ev, gates as G, perf as P
b = Bridge(30500)
names = ["gate", "stats", "sample", "tess", "encode", "submit", "n", "take", "resolve", "classify"]
def prof(label, secs=6):
    ev.status(b)  # reset
    t0 = time.monotonic(); time.sleep(secs)
    s = ev.status(b); dt = time.monotonic() - t0
    p = s["frame"]["prof"]; n = max(1, p[6])
    f = s["frame"]
    print(f"{label}: ticks~{p[6]:.0f} in {dt:.1f}s | per submit µs: " + ", ".join(f"{k} {p[i]/n:.0f}" for i, k in enumerate(names) if k != "n")
          + f" | evalUs {f['evalUs']:.0f} publishUs {f['publishUs']:.0f} renderUs {f['renderUs']:.0f}")
G.static_view(b)
G.close(b, "t14-prof"); time.sleep(2)
prof("none")
G.scene(b, "t14-prof", P.CANONICAL); G.wait_native(b); time.sleep(2)
prof("canonical")
G.scene(b, "t14-prof", P.mixed512()); time.sleep(8)
prof("mixed512", 20)
G.close(b, "t14-prof")
