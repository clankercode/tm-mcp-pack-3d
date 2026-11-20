import sys, time
sys.path.insert(0, '/home/xertrov/src/openplanet/my-plugins/tm-mcp-pack-3d/tests/live')
from conftest import Bridge
import evidence as ev, gates as G, perf as P
b = Bridge(30500)
def vp(label, secs=6):
    time.sleep(2); ev.status(b); time.sleep(secs); f = ev.status(b)["frame"]; v = f["vprof"]; n = max(1, v[5])
    print(f"{label}: frames {v[5]:.0f} | per frame µs: path {v[0]/n:.0f}, box {v[1]/n:.0f}, sphere {v[2]/n:.0f}, ring {v[3]/n:.0f}, begin {v[4]/n:.0f} | renderUs {f['renderUs']:.0f}")
G.static_view(b); G.close(b, "t14-q"); time.sleep(2)
G.scene(b, "t14-q", P.CANONICAL)
P.set_renderer(b, "Vector"); ev.wait_status(b, lambda s: s["renderer"]["mode"] == "vector", 20, "vector")
vp("canonical vector")
P.set_renderer(b, "Auto"); G.close(b, "t14-q")
