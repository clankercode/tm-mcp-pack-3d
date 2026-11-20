import sys, time
sys.path.insert(0, '/home/xertrov/src/openplanet/my-plugins/tm-mcp-pack-3d/tests/live')
from conftest import Bridge
import evidence as ev, gates as G, perf as P
b = Bridge(30500)
def rp(label, secs=6):
    ev.status(b); time.sleep(secs); s = ev.status(b); r = s["frame"]["rprof"]; n = max(1, r[3])
    print(f"{label}: frames {r[3]:.0f} | per frame µs: renderTick {r[0]/n:.0f}, vector {r[1]/n:.0f}, callouts {r[2]/n:.0f}")
G.static_view(b); G.close(b, "t14-prof"); time.sleep(2)
G.scene(b, "t14-prof", P.CANONICAL); G.wait_native(b); time.sleep(2)
rp("canonical native")
P.set_renderer(b, "Vector"); ev.wait_status(b, lambda s: s["renderer"]["mode"] == "vector", 20, "vector"); time.sleep(3)
rp("canonical vector")
nocall = [o for o in P.CANONICAL if o["kind"] != "callout"]
G.scene(b, "t14-prof", nocall); time.sleep(3)
rp("canonical vector, no callout")
P.set_renderer(b, "Auto"); G.close(b, "t14-prof")
