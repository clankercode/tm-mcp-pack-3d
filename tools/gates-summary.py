#!/usr/bin/env python3
"""Rewrite the summary table at the top of docs/evidence/gates.md from its "## G<n>: VERDICT (claim)" sections.

The newest section for each gate wins (gates.py appends). The table sits between the SUMMARY markers.
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MD = ROOT / "docs" / "evidence" / "gates.md"
BEGIN, END = "<!-- SUMMARY BEGIN -->", "<!-- SUMMARY END -->"
QUESTIONS = {
    "G0": "D3_DrawNow() from Render() inside the game's Present",
    "G1": "alignment during fast motion; packet freshness",
    "G2": "context state restored",
    "G3": "callouts above native marks",
    "G4": "export owner attribution",
    "G5": "map epoch transitions",
    "G6": ".op install loads its DLL",
    "G7": "coexistence with EppLines",
    "G8": "the scene depth is this frame's, in every context (R77 world)",
    "G9": "world occlusion is frame-aligned under motion (R77 world)",
    "G10": "the world layer survives the lifecycle (R77 world)",
}


def main():
    text = MD.read_text()
    body = text.split(END, 1)[1] if END in text else text
    latest = {}
    for m in re.finditer(r"^## (G\d{1,2}): ([A-Z ]+?)(?: \((.*)\))?$", body, re.M):
        latest[m.group(1)] = (m.group(2).strip(), m.group(3) or "")
    rows = ["# Draw3D runtime gates (spec 08 § Runtime gates)", "", BEGIN, "",
            "| Gate | Question | Result | Claim |", "|---|---|---|---|"]
    for g in sorted(QUESTIONS):
        verdict, claim = latest.get(g, ("NOT RUN", ""))
        rows.append(f"| {g} | {QUESTIONS[g]} | **{verdict}** | {claim} |")
    rows += ["", "Native eligibility (spec 02 § Draw path) needs G0–G3. Compiled table: `kGatesPassed` in "
             "`src/BuildProfiles.as`. Sections below are appended per run; the newest section for a gate is the result.",
             "", END, ""]
    MD.write_text("\n".join(rows) + body.lstrip("\n"))
    for g in sorted(QUESTIONS):
        print(g, latest.get(g, ("NOT RUN", ""))[0])


if __name__ == "__main__":
    sys.exit(main())
