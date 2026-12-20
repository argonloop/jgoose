#!/usr/bin/env python3
"""Turns bench/results.json into bench/results.excalidraw: four hand-drawn bar charts.
Usage: bench/diagram.py [results.json] [out.excalidraw]"""
import json, os, random, sys

HERE = os.path.dirname(os.path.abspath(__file__))
src = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "results.json")
dst = sys.argv[2] if len(sys.argv) > 2 else os.path.join(HERE, "results.excalidraw")
R = json.load(open(src))
rnd = random.Random(7)

# pale fill + saturated stroke per agent (readable in light and dark mode)
COLORS = {
    "jgoose":      ("#2f9e44", "#b2f2bb"),
    "jcode":       ("#1971c2", "#a5d8ff"),
    "pi":          ("#e8590c", "#ffd8a8"),
    "Claude Code": ("#9c36b5", "#eebefa"),
}
INK = "#1e1e1e"
MUTED = "#495057"
els = []

def base(kind, x, y, w, h, **kw):
    e = {"id": f"{kind}-{len(els)}", "type": kind, "x": x, "y": y, "width": w, "height": h, "angle": 0,
         "strokeColor": INK, "backgroundColor": "transparent", "fillStyle": "solid", "strokeWidth": 2,
         "strokeStyle": "solid", "roughness": 1, "opacity": 100, "groupIds": [], "frameId": None,
         "roundness": None, "seed": rnd.randint(1, 2**31), "version": 1, "versionNonce": rnd.randint(1, 2**31),
         "isDeleted": False, "boundElements": None, "updated": 1, "link": None, "locked": False}
    e.update(kw)
    els.append(e)
    return e

def text(x, y, s, size=20, color=INK, align="left", family=5, width=None):
    lines = s.split("\n")
    w = width or max(len(l) for l in lines) * size * 0.56
    h = len(lines) * size * 1.25
    if align == "center": x -= w / 2
    elif align == "right": x -= w
    return base("text", x, y, w, h, strokeColor=color, text=s, originalText=s, fontSize=size, fontFamily=family,
                textAlign=align, verticalAlign="top", containerId=None, lineHeight=1.25, autoResize=True)

def rect(x, y, w, h, stroke=INK, fill="transparent", **kw):
    return base("rectangle", x, y, w, h, strokeColor=stroke, backgroundColor=fill,
                roundness={"type": 3}, **kw)

def fmt(v, unit):
    if unit == "ms": return f"{v:.1f} ms" if v < 100 else f"{v:.0f} ms"
    if unit == "s": return f"{v:.2f} s"
    return f"{v:.1f} MB" if v < 10 else f"{v:.0f} MB"

agents = R["agents"]
PW, PH = 700, 330          # panel size
LBL = 150                  # agent label column
BAR_MAX = 360              # longest bar

def panel(px, py, title, sub, unit, vals, best_word, notes=None):
    rect(px, py, PW, PH, stroke=MUTED, strokeWidth=1)
    text(px + 24, py + 18, title, size=26)
    text(px + 24, py + 56, sub, size=16, color=MUTED)
    vmax = max(vals) or 1
    best = min(vals)
    for i, (a, v) in enumerate(zip(agents, vals)):
        y = py + 100 + i * 54
        stroke, fill = COLORS.get(a["name"], (INK, "#e9ecef"))
        text(px + 24, y + 6, a["name"], size=20, color=INK)
        w = max(6, BAR_MAX * v / vmax)
        rect(px + 24 + LBL, y, w, 36, stroke=stroke, fill=fill, fillStyle="hachure" if a["name"] != "jgoose" else "solid")
        label = fmt(v, unit)
        if notes and notes[i]: label += f"  {notes[i]}"
        if v == best and len(vals) > 1:
            label += f"   {best_word}, {sorted(vals)[1] / v:.0f}x ahead" if sorted(vals)[1] / v >= 2 else f"   {best_word}"
        text(px + 24 + LBL + w + 12, y + 7, label, size=18, color=stroke)

X0, Y0, GAP = 0, 170, 40
text(X0, 0, "Coding agent speed: jgoose vs jcode vs pi vs Claude Code", size=40)
text(X0, 58, f"{R['machine']} · same prompt \"{R['prompt']}\" · model {R['model']} · lower is better everywhere", size=18, color=MUTED)
vers = " · ".join(f"{a['name']} {a['version'].replace('jgoose ', '').replace('jcode ', '').split(' (')[0]}" for a in agents)
text(X0, 88, f"versions: {vers}", size=16, color=MUTED)
text(X0, 114, "medians from hyperfine (30 runs startup, 8 runs per turn after 1 warmup); peak RSS via /usr/bin/time -l", size=16, color=MUTED)

panel(X0, Y0, "Startup", "`--version`, wall time", "ms",
      [a["startup"]["median"] * 1000 for a in agents], "fastest")
panel(X0 + PW + GAP, Y0, "One headless turn", "prompt -> answer -> exit, wall time incl. network", "s",
      [a["turn"]["median"] for a in agents], "fastest")
panel(X0, Y0 + PH + GAP, "Memory during a turn", "peak resident set size", "MB",
      [a["turn_rss_mb"] for a in agents], "lowest")
panel(X0 + PW + GAP, Y0 + PH + GAP, "Install size", "on disk", "MB",
      [a["size_mb"] for a in agents], "smallest", notes=[a.get("size_note", "") for a in agents])

ny = Y0 + 2 * PH + GAP + 30
notes = [
    "Notes",
    "· jgoose, jcode, pi call Claude Haiku 4.5 via OpenRouter; Claude Code calls the Anthropic API directly (--model haiku).",
    "· jcode ran with its installed config: it reported ~45k uploaded prompt tokens per turn (system prompt, skills, tools).",
    "· pi ran with a clean config dir and no extensions (-ne); its size excludes the Node.js runtime it needs.",
    "· Claude Code ran with the installed user config. Memory is the measured process tree only; background daemons, if any, are not counted.",
]
text(X0, ny, "\n".join(notes), size=16, color=MUTED)

json.dump({"type": "excalidraw", "version": 2, "source": "https://excalidraw.com", "elements": els,
           "appState": {"viewBackgroundColor": "#ffffff", "gridSize": None}, "files": {}}, open(dst, "w"), indent=1)
print(dst)
