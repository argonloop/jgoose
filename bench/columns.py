#!/usr/bin/env python3
"""Column (vertical bar) charts of the jgoose performance measurements.

Writes bench/perf_columns.svg and, when rsvg-convert is on PATH, bench/perf_columns.png.
Agent numbers come from bench/results.json (measured 2026-12-21 on jgoose 0.5.0; Claude Code
is the 2026-12-20 run, its local install had no valid API key). The local headless numbers
(startup, turn, subprocess, grep) are from tests/fixtures/fake_provider.py, no model latency,
taken on an Apple M1 Max, macOS 27.3, 2026-12-21.

Usage: python3 bench/columns.py [out.svg]
"""
import json
import math
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, "perf_columns.svg")

C_INK = "#1e1e1e"
C_MUTED = "#5c6570"
C_GRID = "#dfe3e8"
C_JGOOSE = "#2f9e44"
C_JCODE = "#1971c2"
C_PI = "#e8590c"
C_CLAUDE = "#9c36b5"
C_REF = "#adb5bd"

FONT = "Helvetica Neue, Helvetica, Arial, sans-serif"

# --------------------------------------------------------------------------- data

# Startup: `--version` wall time, median of 30 runs (hyperfine).
PANELS = [
    {
        "title": "Process startup",
        "sub": "`--version`, wall time (ms) · lower is better",
        "unit": "ms",
        "decimals": 1,
        "log": True,
        "bars": [
            ("jgoose", 4.8, C_JGOOSE),
            ("jgoose before", 12.8, C_JGOOSE),
            ("jcode", 8.7, C_JCODE),
            ("Claude Code", 14.9, C_CLAUDE),
            ("pi", 208.6, C_PI),
        ],
        "note": "jgoose 0.5.0 (lazy curl) vs the same binary earlier (linked); others from results.json",
    },
    {
        "title": "One headless turn",
        "sub": "prompt → answer → exit (s), incl. network · lower is better",
        "unit": "s",
        "decimals": 2,
        "bars": [
            ("jgoose", 0.79, C_JGOOSE),
            ("jcode", 9.06, C_JCODE),
            ("pi", 2.03, C_PI),
            ("Claude Code", 4.08, C_CLAUDE),
        ],
        "note": "Claude Haiku 4.5 · bench/results.json (jgoose/jcode/pi 2026-12-21, Claude Code 2026-12-20)",
    },
    {
        "title": "Local turn: 113 ms -> 21 ms",
        "sub": "fake provider, no model latency (ms) · lower is better",
        "unit": "ms",
        "decimals": 0,
        "bars": [
            ("before", 113, C_JGOOSE),
            ("after", 21, C_JGOOSE),
        ],
        "note": "one headless turn, fake provider (ms): 113 -> 21 after the startup-path fixes",
    },
    {
        "title": "Subprocesses spawned per turn",
        "sub": "headless `-p` turn in a repo · lower is better",
        "unit": "",
        "decimals": 0,
        "bars": [
            ("before", 5, C_PI),
            ("after", 0, C_JGOOSE),
        ],
        "note": "5 execs -> 0: git HEAD/branch/toplevel read from .git, date/uname from syscalls",
    },
    {
        "title": "grep on a 394 MB tree",
        "sub": "same query, 29,886 hits, 30 KB output cap (ms) · lower is better",
        "unit": "ms",
        "decimals": 0,
        "bars": [
            ("before", 483, C_JGOOSE),
            ("after", 38, C_JGOOSE),
            ("ripgrep", 53, C_REF),
        ],
        "note": "bounded read (4 MB cap), buffer-wide substring scan, stop when 30 KB output is full",
    },
    {
        "title": "Peak RSS during a turn",
        "sub": "resident set size (MB) · lower is better",
        "unit": "MB",
        "decimals": 1,
        "bars": [
            ("jgoose", 19.0, C_JGOOSE),
            ("jcode", 76.8, C_JCODE),
            ("pi", 138.4, C_PI),
            ("Claude Code", 270.2, C_CLAUDE),
        ],
        "note": "jgoose includes the dlopen'd curl pages during a turn",
    },
    {
        "title": "Install size",
        "sub": "on disk (MB) · lower is better",
        "unit": "MB",
        "decimals": 1,
        "bars": [
            ("jgoose", 1.6, C_JGOOSE),
            ("jcode", 182.1, C_JCODE),
            ("pi", 123.8, C_PI),
            ("Claude Code", 337.3, C_CLAUDE),
        ],
        "note": "pi excludes the Node.js runtime it needs",
    },
    {
        "title": "Swarm: 50 subagent tasks",
        "sub": "wall time (s), cap 24 parallel · lower is better",
        "unit": "s",
        "decimals": 1,
        "bars": [
            ("12 parallel", 6.5, C_JGOOSE),
            ("24 parallel", 4.4, C_JGOOSE),
        ],
        "note": "≈18 MB per child; 25 processes at the 24 cap (from bench/README.md)",
    },
]

# --------------------------------------------------------------------------- svg

W = 1810
H = 880
PAD = 28
COLS = 4
PW = (W - 2 * PAD - (COLS - 1) * 24) // COLS
PH = 340
ROW_GAP = 24
TOP = 96


def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def fmt(v, decimals, unit):
    if decimals == 0:
        return f"{v:.0f} {unit}".strip()
    return f"{v:.{decimals}f} {unit}".strip()


def wrap(label, width=11):
    return wrap_chars(label, width)[:2]


def wrap_chars(label, width):
    words = label.split(" ")
    lines, cur = [], ""
    for w in words:
        if cur and len(cur) + 1 + len(w) > width:
            lines.append(cur)
            cur = w
        else:
            cur = w if not cur else cur + " " + w
    if cur:
        lines.append(cur)
    return lines


def ticks(vmax):
    """5 nice ticks from 0 to >= vmax."""
    raw = vmax / 4.0
    mag = 10 ** (len(str(int(raw))) - 1) if raw >= 1 else 0.1
    step = mag
    for m in (1, 2, 2.5, 5, 10):
        if raw <= m * mag:
            step = m * mag
            break
    top = step * 4
    while top < vmax:
        top += step
    return [step * i for i in range(5)]


def val_pos(v, top, log):
    """0..1 position of v on the axis (log axis for panels whose range spans an order of magnitude)."""
    return math.log10(v) / math.log10(top) if log else v / top


def panel(px, py, p):
    o = []
    log = p.get("log", False)
    o.append(f'<rect x="{px}" y="{py}" width="{PW}" height="{PH}" rx="10" fill="#ffffff" stroke="#d5dae0"/>')
    o.append(f'<text x="{px + 18}" y="{py + 32}" font-family="{FONT}" font-size="19" font-weight="700" fill="{C_INK}">{esc(p["title"])}</text>')
    o.append(f'<text x="{px + 18}" y="{py + 54}" font-family="{FONT}" font-size="12.5" fill="{C_MUTED}">{esc(p["sub"])}</text>')

    note_lines = wrap_chars(p.get("note", ""), 62)
    plot_l = px + 50
    plot_r = px + PW - 18
    plot_t = py + 80
    plot_b = py + PH - 62 - (len(note_lines) - 1) * 12
    plot_w = plot_r - plot_l
    plot_h = plot_b - plot_t

    vals = [b[1] for b in p["bars"]]
    vmax = max(vals)
    if log:
        top_val = 10 ** math.ceil(math.log10(vmax))
        tk = [10 ** i for i in range(0, int(math.floor(math.log10(top_val))) + 1)]
    else:
        tk = ticks(vmax)
        top_val = tk[-1]

    # gridlines + y ticks
    for t in tk:
        y = plot_b - plot_h * val_pos(t, top_val, log)
        o.append(f'<line x1="{plot_l}" y1="{y:.1f}" x2="{plot_r}" y2="{y:.1f}" stroke="{C_GRID}" stroke-width="1"/>')
        lab = f"{t:g}"
        o.append(f'<text x="{plot_l - 8}" y="{y + 4:.1f}" text-anchor="end" font-family="{FONT}" font-size="11" fill="{C_MUTED}">{lab}</text>')

    # bars
    n = len(p["bars"])
    slot = plot_w / n
    bw = min(slot * 0.58, 52)
    for i, (name, v, color) in enumerate(p["bars"]):
        cx = plot_l + slot * (i + 0.5)
        h = max(plot_h * val_pos(v, top_val, log), 2)
        x = cx - bw / 2
        y = plot_b - h
        o.append(f'<rect x="{x:.1f}" y="{y:.1f}" width="{bw:.1f}" height="{h:.1f}" rx="4" fill="{color}"/>')
        o.append(f'<text x="{cx:.1f}" y="{y - 7:.1f}" text-anchor="middle" font-family="{FONT}" font-size="13" font-weight="700" fill="{color}">{esc(fmt(v, p["decimals"], p["unit"]))}</text>')
        for j, line in enumerate(wrap(name)):
            o.append(f'<text x="{cx:.1f}" y="{plot_b + 18 + j * 14}" text-anchor="middle" font-family="{FONT}" font-size="11.5" fill="{C_INK}">{esc(line)}</text>')

    # baseline
    o.append(f'<line x1="{plot_l}" y1="{plot_b}" x2="{plot_r}" y2="{plot_b}" stroke="#9aa3ad" stroke-width="1.2"/>')

    # footnote inside panel (wrapped)
    for k, line in enumerate(note_lines):
        o.append(f'<text x="{px + 18}" y="{py + PH - 14 - (len(note_lines) - 1 - k) * 12}" font-family="{FONT}" font-size="10.5" fill="{C_MUTED}">{esc(line)}</text>')
    return o


def main():
    o = []
    o.append(f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}">')
    o.append(f'<rect width="{W}" height="{H}" fill="#f5f7fa"/>')
    o.append(f'<text x="{PAD}" y="40" font-family="{FONT}" font-size="30" font-weight="800" fill="{C_INK}">jgoose performance: column charts</text>')
    o.append(f'<text x="{PAD}" y="68" font-family="{FONT}" font-size="14" fill="{C_MUTED}">'
             'Apple M1 Max · macOS 27.3 · 2026-12-21 · lower is better in every panel · '
             'agent numbers from bench/results.json, local-turn numbers against tests/fixtures/fake_provider.py</text>')

    for i, p in enumerate(PANELS):
        col = i % COLS
        row = i // COLS
        px = PAD + col * (PW + 24)
        py = TOP + row * (PH + ROW_GAP)
        o.extend(panel(px, py, p))

    o.append('</svg>')
    svg = "\n".join(o) + "\n"
    open(OUT, "w").write(svg)
    print("wrote", OUT)

    rsvg = shutil.which("rsvg-convert")
    if rsvg:
        png = os.path.splitext(OUT)[0] + ".png"
        subprocess.run([rsvg, "-z", "1.5", "-o", png, OUT], check=True)
        print("wrote", png)


if __name__ == "__main__":
    main()
