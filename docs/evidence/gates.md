
## G1: PASS (Observed)

*Does the native draw stay aligned with the snapshot camera during fast motion, and do frames get their packet?*

- orbit capture 00 at h≈214°: sphere 798.5,457.1 dot 799.4,456.5 offset 1.02 px
- orbit capture 01 at h≈19°: sphere 1331.1,509.6 dot 1331.8,509.0 offset 0.97 px
- orbit capture 02 at h≈177°: sphere 660.0,470.0 dot 661.0,469.5 offset 1.17 px
- orbit capture 03 at h≈316°: sphere 1306.7,479.7 dot 1307.5,479.0 offset 1.06 px
- orbit capture 04: duplicate frame (same sphere position as an earlier grab); not counted
- orbit capture 05: duplicate frame (same sphere position as an earlier grab); not counted
- orbit capture 06: duplicate frame (same sphere position as an earlier grab); not counted
- orbit capture 07 at h≈174°: sphere 675.8,467.9 dot 677.0,467.2 offset 1.43 px
- orbit capture 08 at h≈15°: sphere 1340.2,495.5 dot 1340.9,494.7 offset 1.12 px
- orbit capture 09 at h≈183°: sphere 647.5,472.2 dot 648.6,471.4 offset 1.36 px
- orbit capture 10 at h≈11°: sphere 1320.0,483.8 dot 1321.0,483.0 offset 1.28 px
- orbit capture 11 at h≈223°: sphere 752.8,460.0 dot 753.9,459.4 offset 1.26 px
- orbit capture 12 at h≈47°: sphere 1307.2,518.0 dot 1308.0,517.5 offset 0.97 px
- orbit capture 13 at h≈242°: sphere 898.1,453.3 dot 899.1,452.6 offset 1.24 px
- orbit capture 14 at h≈94°: sphere 1208.6,534.1 dot 1209.4,533.2 offset 1.16 px
- orbit capture 15: duplicate frame (same sphere position as an earlier grab); not counted
- steady window: {'drawOpportunities': 3078, 'framesDrawn': 3078, 'missedOpportunities': 0, 'packetsAccepted': 3078, 'packetsRejected': 0} → missed rate 0.00000 (budget < 1/500 = 0.002) over 96 s
- sphere screen-x spread across orbit captures: 693 px (must move for the check to mean anything)
- offsets measured 12/16 distinct frames, worst 1.43 px (budget ≤ 2 px at 1080p)
- Captures (raw, not committed): `docs/evidence/raw/gates/G1/orbit-00.png`, `docs/evidence/raw/gates/G1/orbit-01.png`, `docs/evidence/raw/gates/G1/orbit-02.png`, `docs/evidence/raw/gates/G1/orbit-03.png`, `docs/evidence/raw/gates/G1/orbit-04.png`, `docs/evidence/raw/gates/G1/orbit-05.png`, `docs/evidence/raw/gates/G1/orbit-06.png`, `docs/evidence/raw/gates/G1/orbit-07.png`, `docs/evidence/raw/gates/G1/orbit-08.png`, `docs/evidence/raw/gates/G1/orbit-09.png`, `docs/evidence/raw/gates/G1/orbit-10.png`, `docs/evidence/raw/gates/G1/orbit-11.png`, `docs/evidence/raw/gates/G1/orbit-12.png`, `docs/evidence/raw/gates/G1/orbit-13.png`, `docs/evidence/raw/gates/G1/orbit-14.png`, `docs/evidence/raw/gates/G1/orbit-15.png`
- Previews: `docs/evidence/gates/G1/orbit-00.jpg`, `docs/evidence/gates/G1/orbit-05.jpg`

```json
{
 "window": {
  "drawOpportunities": 3078,
  "framesDrawn": 3078,
  "missedOpportunities": 0,
  "packetsAccepted": 3078,
  "packetsRejected": 0
 },
 "final": {
  "strokeSegs": 0,
  "msaa": 4,
  "overlayH": 1080,
  "wrongThreadCalls": 0,
  "lastPacketBytes": 13600,
  "binds": 15,
  "pinned": 1,
  "abiVersion": 65536,
  "drawOpportunities": 76378,
  "deviceLost": 0,
  "cpuUsLast": 126.7,
  "state": 1,
  "backbufferFormat": 91,
  "size": 92,
  "missedOpportunities": 50887,
  "translucentVerts": 0,
  "overlayW": 1920,
  "framesDrawn": 19792,
  "packetsRejected": 0,
  "solidVerts": 672,
  "packetsAccepted": 25491,
  "gpuMsLast": 0,
  "resizes": 0
 }
}
```
