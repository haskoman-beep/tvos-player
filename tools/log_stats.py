#!/usr/bin/env python3
"""Sums up the measuring lines of Player device logs (files written by tools/logcollector.py).

Usage: python3 tools/log_stats.py [--from HH:MM[:SS]] [--to HH:MM[:SS]] <log file>...
--from/--to keep only the lines of that time of day (UTC, as in the log; both ends included), so an A/B test is not
mixed with what ran before and after it on the same day.
Prints one block per file and, with more than one file, a block `gesamt` over all of them.
Exit 2 without a file, with an unreadable time or when a file is missing.

Sections (each only when the log has such lines):
  builds    distinct build labels of `start: App <version> (<label>)`; a start line without one counts as `unbekannt`
  metric    every `metric: <name> <ms>` line: n, median, p95, max; below each, the same split by the fields
            `cache`, `bewertung`, `art` and `ruhe` when present (e.g. `detail.complete [cache=nein]`)
  pictures  `bilder: Erste Poster / Hintergrund / Logos` windows
  cache     `bilder: Cache Treffer …` lines
  frames    `ruckler: Startseite …` windows (other places go to `metric ruckler.<place>`, longest frame); windows
            tagged ` · ruhe N` are also summed per rest variant (`frames Startseite [ruhe=N]`)
  backdrop preload / home prefetch / poster pauses / poster renewals
            `Hintergrund vorgeladen …` (with `inflight` = `unterwegs` and `discarded` = `verworfen` when the lines
            carry them), `Vorladen Startseite …`,
            `Addon-Poster pausiert …` and `Erneuert …` lines summed
  backdrop rest, tile swaps, overlays, detail load times (`detail: Ladezeiten …`, with `detail Vollständig fehlt: N`
            for the lines with `Vollständig –`)
  host      `bilder: Netz <host> …` lines summed per host
  memory    `speicher: RAM …` lines
  hangs     main-thread hangs (`ruckler: … hing …`)
  last-run  hangs that outlived the previous run (`ruckler: Hauptthread hing beim letzten Lauf mindestens N s …`):
            count, longest, the `zuletzt` texts

Segments: when a log holds switch lines of „Hintergrund-Ruhe (Test)“ (`hero: Test Hintergrund-Ruhe N ms`), each
file's block is followed by one block per rest variant in log order (`== Abschnitt k: ruhe=N (Zeilen a–b) ==`)
with the wave-4 figures of that part: metric hero.backdrop, pictures Erste Poster, frames Startseite, backdrop rest,
backdrop preload, home prefetch, poster pauses, poster renewals, cache evict (`perLine` = per cache line, comparable between parts of
different length), share of the started backdrop preloads that were used. Not for the `gesamt` block.

Standard library only; the files are read with errors="replace", so broken bytes never stop it."""
import argparse
import collections
import datetime
import os
import re
import sys

UNKNOWN_BUILD = "unbekannt"
DETAIL_PARTS = ("ID", "TMDB", "Basis", "Meta", "Poster", "Technik", "Bewertung", "Bedienbar", "Vollständig")
PICTURE_KINDS = ("Erste Poster", "Hintergrund", "Logos")

RE_METRIC = re.compile(r" metric: (\S+) (\d+)")
METRIC_SPLIT_FIELDS = ("cache", "bewertung", "art", "ruhe")
RE_METRIC_FIELD = re.compile(r" · (" + "|".join(METRIC_SPLIT_FIELDS) + r") (\S+)")
# The label may hold one level of parentheses (local builds: `1 (ohne CI)`); the version may be empty.
RE_START = re.compile(r" start: App (\S*)(?: \(((?:[^()]|\([^()]*\))*)\))?")
RE_PICTURES = {
    name: re.compile(r"bilder: " + name + r" (\d+) · aus Speicher (\d+) · geladen (\d+)"
                     r"(?: \(längstes (\d+) ms, Ø (\d+) ms\))?")
    for name in PICTURE_KINDS
}
RE_BIGGEST = re.compile(r"größtes (\d+×\d+)")
RE_CACHE = re.compile(
    r"bilder: Cache Treffer (\d+) / Fehlgriffe (\d+)"
    r"(?: \(neu (\d+) · andere Größe (\d+) · verdrängt (\d+) · läuft schon (\d+)\))?"
    r"(?: · Ladungen (\d+) \(lokal (\d+) · Netz (\d+)\))?"
    r"(?: · dekodiert (\d+), längstes (\d+) ms \(bis fertig (\d+) ms\) · Ø (\d+) ms)?")
CACHE_KEYS = ("hit", "miss", "neu", "size", "evict", "join", "loads", "local", "net", "dec")
RE_FREED = re.compile(r"freigegeben (\d+) \(([\d,]+) MB")
RE_FRAMES = re.compile(r"ruckler: (\S+) ([\d,]+) s: (\d+) Bilder \((\d+) Hz\) · (\d+) verpasst · ≈(\d+) Bilder fehlen"
                       r" · längstes (\d+) ms")
RE_FRAMES_RUHE = re.compile(r" · ruhe (\d+)")
RE_TIMESTAMP = re.compile(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d+)Z")
# Final review F2: `unterwegs N` (preload still running at the swap) since the final fix wave; older lines lack it.
# Preload fix P3: `verworfen N` (preloads discarded unused) at the end since the preload fix; older lines lack it.
RE_PRELOAD = re.compile(r"Hintergrund vorgeladen (\d+) · genutzt (\d+)(?: · unterwegs (\d+))? · schon da (\d+)"
                        r"(?: · verworfen (\d+))?")
RE_RENEWAL = re.compile(r"poster: Erneuert (\d+) \(neu (\d+), gleich (\d+), ohne Antwort (\d+)\)")
# Final review F1: the diagnosis switch „Hintergrund-Ruhe (Test)“ changed (HomeFocus.restBase); 800 is not logged at start.
RE_REST_SWITCH = re.compile(r" hero: Test Hintergrund-Ruhe (\d+) ms")
DEFAULT_RUHE = 800
RE_HOME_PREFETCH = re.compile(r"Vorladen Startseite (\d+) Kacheln · Bilder (\d+) · Overlays (\d+)/(\d+) \(Cache (\d+), Netz (\d+)\)")
RE_POSTER_PAUSE = re.compile(r"poster: Addon-Poster pausiert (\d+) s")
RE_NEAR = re.compile(r"verpasst bei: ([^·]+)")
RE_REST = re.compile(r"Fokus-Hintergrund \S+ nach (\d+) ms Ruhe")
RE_HANG = re.compile(r"ruckler: (.*(?:Hänger|hing|blockiert).*)")
HANG_NOT_A_HANG = ("Hänger-Wächter", "Hänger-Datei")
RE_LAST_RUN_HANG = re.compile(r"ruckler: Hauptthread hing beim letzten Lauf mindestens (\d+) s(.*)$")
RE_LAST_RUN_NOTE = re.compile(r" · zuletzt: (.*)$")
RE_SWAP = re.compile(r"Kachelwechsel (\d+) · mit Lücke (\d+) · längste Lücke (\d+) ms · längstes Warten (\d+) ms")
RE_OVERLAY = re.compile(r"poster: Overlays (\d+)/(\d+) in (\d+) ms")
RE_DETAIL = re.compile(r" detail: Ladezeiten ")
RE_DETAIL_PART = re.compile(r" · (" + "|".join(DETAIL_PARTS) + r") (?:(\d+) ms|–)")
RE_HOST = re.compile(r"bilder: Netz (\S+) (\d+)((?: · .*)?)$")
RE_HOST_MEDIAN = re.compile(r" · Median (\d+) ms")
RE_HOST_P95 = re.compile(r" · p95 (\d+) ms")
RE_HOST_REUSED = re.compile(r" · wiederverwendet (\d+) %")
RE_HOST_PROTO = re.compile(r" · (h1|h2|h3|\?) (\d+)")
RE_HOST_MB = re.compile(r" · (\d+),(\d) MB")
RE_HOST_LOCAL = re.compile(r" · lokal (\d+)")
RE_MEMORY = re.compile(r" speicher: RAM (?:(\d+) MB|\?)")
RE_MEMORY_FREE = re.compile(r" · frei (\d+) MB")
RE_MEMORY_PEAK = re.compile(r" · Spitze (\d+) MB")


def pct(values, p):
    """Percentile with linear interpolation between ranks (as the audit script); whole results as int."""
    v = sorted(values)
    if not v:
        return None
    k = (len(v) - 1) * p
    f = int(k)
    c = min(f + 1, len(v) - 1)
    r = round(v[f] + (v[c] - v[f]) * (k - f), 1)
    return int(r) if float(r).is_integer() else r


def summary(values):
    return {"n": len(values), "median": pct(values, .5), "p95": pct(values, .95),
            "max": max(values) if values else None}


def desc(values):
    s = summary(values)
    return f"n={s['n']} med={s['median']} p95={s['p95']} max={s['max']}"


def read_lines(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read().splitlines()


def clock(text):
    """`HH:MM` or `HH:MM:SS` as `HH:MM:SS`; ValueError for anything else."""
    fmt = "%H:%M:%S" if text.count(":") == 2 else "%H:%M"
    return datetime.datetime.strptime(text, fmt).strftime("%H:%M:%S")


def window_range(lines, start, end):
    """First and last+1 index per kept line: the lines whose time of day lies in `start`…`end` (whole seconds, both
    included, None = open). A line without a time belongs to the line before it."""
    kept, keep = [], start is None
    for i, line in enumerate(lines):
        m = RE_TIMESTAMP.match(line)
        if m:
            t = m.group(1)[11:19]
            keep = (start is None or t >= start) and (end is None or t <= end)
        if keep:
            kept.append(i)
    return kept


def window(lines, start, end):
    return [lines[i] for i in window_range(lines, start, end)]


def _picture_bucket():
    return {"n": 0, "mem": 0, "load": 0, "wsum": 0, "longest": [], "big": collections.Counter()}


def parse(lines):
    """All sections of one log (or of several logs' lines put together)."""
    s = {
        "lines": len(lines),
        "builds": collections.Counter(),
        "metrics": collections.defaultdict(list),
        "metric_splits": collections.defaultdict(list),
        "pictures": {name: _picture_bucket() for name in PICTURE_KINDS},
        "cache": collections.Counter(),
        "dec_long": [], "dec_avg": [],
        "frames": {"win": 0, "frames": 0, "missed": 0, "lost": 0, "longest": [], "clean": 0},
        "near": collections.Counter(),
        "frames_ruhe": {},
        "preload": {"lines": 0, "started": 0, "used": 0, "there": 0, "inflight": 0, "inflight_lines": 0,
                    "discarded": 0, "discarded_lines": 0},
        "renewals": {"lines": 0, "renewed": 0, "new": 0, "same": 0, "none": 0},
        "home_prefetch": {"lines": 0, "tiles": 0, "pictures": 0, "found": 0, "total": 0, "net": 0, "times": []},
        "poster_pauses": [],
        "rest": [], "hangs": [],
        "last_run_hangs": {"n": 0, "longest": None, "notes": collections.Counter()},
        "swaps": {"n": 0, "gap": 0, "wait": []},
        "overlays": [],
        "detail": {"lines": 0, "parts": {}, "missing": collections.Counter(), "complete_missing": 0},
    }
    hosts = {}
    mem = {"lines": 0, "ram": [], "peak": [], "free": [], "warnings": 0}

    for line in lines:
        m = RE_START.search(line)
        if m:
            s["builds"][m.group(2) if m.group(2) else UNKNOWN_BUILD] += 1
        m = RE_METRIC.search(line)
        if m:
            s["metrics"][m.group(1)].append(int(m.group(2)))
            for fm in RE_METRIC_FIELD.finditer(line, m.end()):
                s["metric_splits"][f"{m.group(1)} [{fm.group(1)}={fm.group(2)}]"].append(int(m.group(2)))
        for name, rx in RE_PICTURES.items():
            m = rx.search(line)
            if m:
                d = s["pictures"][name]
                d["n"] += int(m.group(1)); d["mem"] += int(m.group(2)); d["load"] += int(m.group(3))
                if m.group(4):
                    d["longest"].append(int(m.group(4))); d["wsum"] += int(m.group(5)) * int(m.group(3))
                if name == "Hintergrund":
                    b = RE_BIGGEST.search(line)
                    if b:
                        d["big"][b.group(1)] += 1
        m = RE_CACHE.search(line)
        if m:
            cache = s["cache"]
            for i, k in enumerate(CACHE_KEYS, start=1):
                if m.group(i):
                    cache[k] += int(m.group(i))
            if m.group(11):
                # As the audit script: the longest time until a decode was done (thread wait included).
                s["dec_long"].append(int(m.group(12))); s["dec_avg"].append(int(m.group(13)))
            f = RE_FREED.search(line)
            if f:
                cache["freed"] += int(f.group(1)); cache["freedMB"] += float(f.group(2).replace(",", "."))
            cache["lines"] += 1
        m = RE_FRAMES.search(line)
        if m and m.group(1) == "Startseite":
            fr = s["frames"]
            fr["win"] += 1; fr["frames"] += int(m.group(3)); fr["missed"] += int(m.group(5))
            fr["lost"] += int(m.group(6)); fr["longest"].append(int(m.group(7)))
            if int(m.group(5)) == 0:
                fr["clean"] += 1
            rm = RE_FRAMES_RUHE.search(line, m.end())
            if rm:
                fr2 = s["frames_ruhe"].setdefault(
                    rm.group(1), {"win": 0, "frames": 0, "missed": 0, "lost": 0, "longest": [], "clean": 0,
                                  "near": collections.Counter()})
                fr2["win"] += 1; fr2["frames"] += int(m.group(3)); fr2["missed"] += int(m.group(5))
                fr2["lost"] += int(m.group(6)); fr2["longest"].append(int(m.group(7)))
                if int(m.group(5)) == 0:
                    fr2["clean"] += 1
            n = RE_NEAR.search(line)
            if n:
                for part in n.group(1).split(","):
                    p = part.strip().rsplit(" ", 1)
                    if len(p) == 2 and p[1].isdigit():
                        s["near"][p[0]] += int(p[1])
                        if rm:
                            fr2["near"][p[0]] += int(p[1])
        elif m:
            s["metrics"]["ruckler." + m.group(1)].append(int(m.group(7)))
        m = RE_PRELOAD.search(line)
        if m:
            pl = s["preload"]
            pl["lines"] += 1; pl["started"] += int(m.group(1)); pl["used"] += int(m.group(2)); pl["there"] += int(m.group(4))
            if m.group(3) is not None:
                pl["inflight"] += int(m.group(3)); pl["inflight_lines"] += 1
            if m.group(5) is not None:
                pl["discarded"] += int(m.group(5)); pl["discarded_lines"] += 1
        m = RE_RENEWAL.search(line)
        if m:
            rn = s["renewals"]
            rn["lines"] += 1; rn["renewed"] += int(m.group(1)); rn["new"] += int(m.group(2))
            rn["same"] += int(m.group(3)); rn["none"] += int(m.group(4))
        m = RE_HOME_PREFETCH.search(line)
        if m:
            hp = s["home_prefetch"]
            hp["lines"] += 1; hp["tiles"] += int(m.group(1)); hp["pictures"] += int(m.group(2))
            hp["found"] += int(m.group(3)); hp["total"] += int(m.group(4)); hp["net"] += int(m.group(6))
            ts = RE_TIMESTAMP.match(line)
            if ts:
                hp["times"].append(datetime.datetime.strptime(ts.group(1), "%Y-%m-%dT%H:%M:%S.%f"))
        m = RE_POSTER_PAUSE.search(line)
        if m:
            s["poster_pauses"].append(int(m.group(1)))
        m = RE_REST.search(line)
        if m:
            s["rest"].append(int(m.group(1)))
        last_run = RE_LAST_RUN_HANG.search(line)
        if last_run:
            lr = s["last_run_hangs"]
            lr["n"] += 1
            lr["longest"] = max(lr["longest"] or 0, int(last_run.group(1)))
            note = RE_LAST_RUN_NOTE.search(last_run.group(2))
            if note:
                lr["notes"][note.group(1)] += 1
        m = RE_HANG.search(line)
        if m and not last_run and not any(x in line for x in HANG_NOT_A_HANG):
            s["hangs"].append(line[11:23] + " " + m.group(1)[:220])
        m = RE_SWAP.search(line)
        if m:
            sw = s["swaps"]
            sw["n"] += int(m.group(1)); sw["gap"] += int(m.group(2)); sw["wait"].append(int(m.group(4)))
        m = RE_OVERLAY.search(line)
        if m:
            s["overlays"].append(int(m.group(3)))
        if RE_DETAIL.search(line):
            d = s["detail"]
            d["lines"] += 1
            for pm in RE_DETAIL_PART.finditer(line):
                if pm.group(2) is None:
                    d["missing"][pm.group(1)] += 1
                else:
                    d["parts"].setdefault(pm.group(1), []).append(int(pm.group(2)))
        m = RE_HOST.search(line)
        if m:
            h = hosts.setdefault(m.group(1), {"lines": 0, "n": 0, "msum": 0, "mweight": 0, "p95": None,
                                              "rsum": 0, "rweight": 0, "local": 0, "tenths": 0,
                                              "proto": collections.Counter()})
            n, rest = int(m.group(2)), m.group(3)
            h["lines"] += 1
            h["n"] += n
            med = RE_HOST_MEDIAN.search(rest)
            if med and n:
                h["msum"] += int(med.group(1)) * n; h["mweight"] += n
            p95 = RE_HOST_P95.search(rest)
            if p95:
                h["p95"] = max(h["p95"] or 0, int(p95.group(1)))
            reused = RE_HOST_REUSED.search(rest)
            if reused and n:
                h["rsum"] += int(reused.group(1)) * n; h["rweight"] += n
            for pm in RE_HOST_PROTO.finditer(rest):
                h["proto"][pm.group(1)] += int(pm.group(2))
            mb = RE_HOST_MB.search(rest)
            if mb:
                h["tenths"] += int(mb.group(1)) * 10 + int(mb.group(2))
            loc = RE_HOST_LOCAL.search(rest)
            if loc:
                h["local"] += int(loc.group(1))
        m = RE_MEMORY.search(line)
        if m:
            mem["lines"] += 1
            mem["ram"].append(int(m.group(1)) if m.group(1) else None)
            pk = RE_MEMORY_PEAK.search(line)
            if pk:
                mem["peak"].append(int(pk.group(1)))
            fr = RE_MEMORY_FREE.search(line)
            if fr:
                mem["free"].append(int(fr.group(1)))
            if "(Speicherwarnung)" in line:
                mem["warnings"] += 1

    s["metrics"] = dict(s["metrics"])
    s["metric_splits"] = dict(s["metric_splits"])
    s["detail"]["complete_missing"] = s["detail"]["missing"]["Vollständig"]
    s["hosts"] = {
        name: {
            "lines": h["lines"], "n": h["n"],
            "median": round(h["msum"] / h["mweight"], 1) if h["mweight"] else None,
            "p95": h["p95"],
            "reused": round(h["rsum"] / h["rweight"], 1) if h["rweight"] else None,
            "local": h["local"], "mb": h["tenths"] / 10, "proto": dict(h["proto"]),
        }
        for name, h in hosts.items()
    }
    known = [r for r in mem["ram"] if r is not None]
    s["memory"] = None if not mem["lines"] else {
        "lines": mem["lines"], "first": mem["ram"][0], "last": mem["ram"][-1],
        "max_ram": max(known) if known else None,
        "max_peak": max(mem["peak"]) if mem["peak"] else None,
        "min_free": min(mem["free"]) if mem["free"] else None,
        "warnings": mem["warnings"],
    }
    return s


def _mb(value):
    return "?" if value is None else f"{value} MB"


def report(s):
    out = []
    if s["builds"]:
        builds = sorted(s["builds"].items(), key=lambda kv: (kv[0] == UNKNOWN_BUILD, kv[0]))
        out.append("  builds: " + " · ".join(f"{label} ×{n}" for label, n in builds))
    for name in sorted(s["metrics"]):
        out.append(f"  metric {name}: {desc(s['metrics'][name])}")
        for split in sorted(k for k in s["metric_splits"] if k.startswith(name + " [")):
            out.append(f"  metric {split}: {desc(s['metric_splits'][split])}")
    for name in PICTURE_KINDS:
        d = s["pictures"][name]
        if d["n"]:
            line = (f"  pictures {name}: n={d['n']} mem={d['mem']} loaded={d['load']}"
                    f" wAvgWait={round(d['wsum'] / max(1, d['load']))}ms windowLongest[{desc(d['longest'])}]")
            if d["big"]:
                line += f" largest {dict(d['big'])}"
            out.append(line)
    c = s["cache"]
    if c["lines"]:
        h, mi = c["hit"], c["miss"]
        out.append(f"  cache: lines={c['lines']} hit={h} miss={mi} hitrate={round(100 * h / max(1, h + mi))}%"
                   f" neu={c['neu']} size={c['size']} evict={c['evict']} join={c['join']} loads={c['loads']}"
                   f" local={c['local']} net={c['net']} freed={c['freed']} ({round(c['freedMB'])} MB)"
                   f" decLongestUntilDone[{desc(s['dec_long'])}] decAvgPerWindow[{desc(s['dec_avg'])}]")
    fr = s["frames"]
    if fr["win"]:
        out.append(f"  frames Startseite: windows={fr['win']} clean={fr['clean']} frames={fr['frames']}"
                   f" missed={fr['missed']} lost={fr['lost']}"
                   f" lostRate={round(100 * fr['lost'] / max(1, fr['frames'] + fr['lost']), 2)}%"
                   f" longest[{desc(fr['longest'])}] near={dict(s['near'])}")
    for ruhe in sorted(s["frames_ruhe"], key=int):
        f2 = s["frames_ruhe"][ruhe]
        out.append(f"  frames Startseite [ruhe={ruhe}]: windows={f2['win']} clean={f2['clean']} frames={f2['frames']}"
                   f" missed={f2['missed']} lost={f2['lost']}"
                   f" lostRate={round(100 * f2['lost'] / max(1, f2['frames'] + f2['lost']), 2)}%"
                   f" longest[{desc(f2['longest'])}] near={dict(f2['near'])}")
    if s["rest"]:
        out.append(f"  backdrop rest: {desc(s['rest'])}")
    sw = s["swaps"]
    if sw["n"]:
        out.append(f"  tile swaps: n={sw['n']} gap={sw['gap']} waitLongest[{desc(sw['wait'])}]")
    pl = s["preload"]
    if pl["lines"]:
        out.append(f"  backdrop preload: started={pl['started']} used={pl['used']} there={pl['there']}"
                   + (f" inflight={pl['inflight']}" if pl["inflight_lines"] else "")
                   + (f" discarded={pl['discarded']}" if pl["discarded_lines"] else ""))
    hp = s["home_prefetch"]
    if hp["lines"]:
        # Acceptance „≤ 30 addon requests per minute“: net requests over the span of the lines (at least one minute,
        # so a single line cannot inflate the rate).
        span = round((max(hp["times"]) - min(hp["times"])).total_seconds()) if hp["times"] else 0
        per_min = round(hp["net"] * 60 / max(span, 60), 1)
        out.append(f"  home prefetch: tiles={hp['tiles']} pictures={hp['pictures']}"
                   f" overlays={hp['found']}/{hp['total']} net={hp['net']} span={span}s perMin={per_min}")
    if s["poster_pauses"]:
        out.append(f"  poster pauses: n={len(s['poster_pauses'])} seconds[{desc(s['poster_pauses'])}]")
    rn = s["renewals"]
    if rn["lines"]:
        out.append(f"  poster renewals: lines={rn['lines']} renewed={rn['renewed']} new={rn['new']} same={rn['same']}"
                   f" noAnswer={rn['none']}")
    if s["overlays"]:
        out.append(f"  overlays warm blocks: {desc(s['overlays'])}")
    d = s["detail"]
    if d["lines"]:
        out.append(f"  detail Ladezeiten: lines={d['lines']}")
        out.append(f"  detail Vollständig fehlt: {d['complete_missing']}")
        for part in DETAIL_PARTS:
            if part in d["parts"] or d["missing"][part]:
                out.append(f"  detail {part}: {desc(d['parts'].get(part, []))} missing={d['missing'][part]}")
    for name, h in sorted(s["hosts"].items(), key=lambda kv: (-kv[1]["n"], kv[0])):
        proto = " · ".join(f"{k} {v}" for k, v in sorted(h["proto"].items()))
        out.append(f"  host {name}: n={h['n']} lines={h['lines']} median≈{h['median']} ms p95max={h['p95']} ms"
                   f" reused={h['reused']} % local={h['local']} · {h['mb']} MB" + (f" · {proto}" if proto else ""))
    m = s["memory"]
    if m:
        out.append(f"  memory: lines={m['lines']} first RAM {_mb(m['first'])} · last RAM {_mb(m['last'])}"
                   f" · highest RAM {_mb(m['max_ram'])} · highest Spitze {_mb(m['max_peak'])}"
                   f" · lowest frei {_mb(m['min_free'])} · Speicherwarnung {m['warnings']}")
    lr = s["last_run_hangs"]
    if lr["n"]:
        out.append(f"  last-run hangs: n={lr['n']} longest={lr['longest']} s")
        for note, n in sorted(lr["notes"].items(), key=lambda kv: (-kv[1], kv[0]))[:8]:
            out.append(f"  last-run zuletzt {note} ×{n}")
    for h in s["hangs"][:8]:
        out.append(f"  HANG {h}")
    out.append(f"  hangs: {len(s['hangs'])}")
    return "\n".join(out)


def segments(lines):
    """Final review F1: the log cut at every change of the rest variant, in log order (two 800 parts stay apart).
    Before the first switch line the variant is 800 (not logged at start); a `start: App` line falls back to 800 too
    (a launch with the stored 800 logs no switch line). A switch line to the current value does not cut. Without any
    switch line: no segments. Each segment: `ruhe`, `first`/`last` (1-based line numbers) and its `lines`."""
    if not any(RE_REST_SWITCH.search(line) for line in lines):
        return []
    segs = []
    ruhe = DEFAULT_RUHE
    for i, line in enumerate(lines, start=1):
        m = RE_REST_SWITCH.search(line)
        new = int(m.group(1)) if m else (DEFAULT_RUHE if RE_START.search(line) else ruhe)
        if not segs or new != ruhe:
            ruhe = new
            segs.append({"ruhe": ruhe, "first": i, "last": i, "lines": []})
        segs[-1]["lines"].append(line)
        segs[-1]["last"] = i
    return segs


# The whole-log report lines a segment block repeats (the wave-4 figures), plus `cache evict`.
SEGMENT_PREFIXES = ("  metric hero.backdrop:", "  metric hero.backdrop [", "  pictures Erste Poster", "  frames Startseite", "  backdrop rest",
                    "  backdrop preload", "  home prefetch", "  poster pauses", "  poster renewals")


def segment_report(lines, start=None, end=None):
    """One block per segment (`== Abschnitt k: ruhe=N (Zeilen a–b) ==`); empty without switch lines. With a window
    the variants still come from the whole log (the switch may lie before it); line numbers are those of the log."""
    kept = set(window_range(lines, start, end))
    parts = []
    for g in segments(lines):
        numbers = [n for n in range(g["first"], g["last"] + 1) if n - 1 in kept]
        if numbers:
            parts.append({"ruhe": g["ruhe"], "first": numbers[0], "last": numbers[-1],
                          "lines": [lines[n - 1] for n in numbers]})
    out = []
    for k, g in enumerate(parts, start=1):
        out.append(f"== Abschnitt {k}: ruhe={g['ruhe']} (Zeilen {g['first']}–{g['last']}) ==")
        s = parse(g["lines"])
        for line in report(s).splitlines():
            if line.startswith(SEGMENT_PREFIXES):
                out.append(line)
        started = s["preload"]["started"]
        if started:
            out.append(f"  backdrop preload share: used/started={round(100 * s['preload']['used'] / started)}%")
        c = s["cache"]
        if c["lines"]:
            out.append(f"  cache evict: {c['evict']} perLine={round(c['evict'] / c['lines'], 1)}"
                       f" hit={c['hit']} miss={c['miss']}")
    return "\n".join(out)


def main(argv):
    parser = argparse.ArgumentParser(prog="log_stats.py", add_help=False, allow_abbrev=False)
    parser.add_argument("--from", dest="start", type=clock)
    parser.add_argument("--to", dest="end", type=clock)
    parser.add_argument("files", nargs="+")
    try:
        args = parser.parse_args(argv)
    except SystemExit:   # argparse printed the reason
        return 2
    start, end, argv = args.start, args.end, args.files
    if start and end and start > end:   # over midnight UTC the lines are in two daily logs
        print("log_stats: --from is later than --to; over midnight UTC evaluate each day's log on its own", file=sys.stderr)
        return 2
    span = f" · {start or 'Anfang'}–{end or 'Ende'}" if start or end else ""
    missing = [p for p in argv if not os.path.isfile(p)]
    if missing:
        for p in missing:
            print(f"log_stats: file not found: {p}", file=sys.stderr)
        return 2
    every = []
    for path in argv:
        whole = read_lines(path)
        lines = window(whole, start, end)
        every += lines
        print(f"\n===== {os.path.basename(path)} · lines={len(lines)}{span}")
        print(report(parse(lines)))
        blocks = segment_report(whole, start, end)
        if blocks:
            print(blocks)
    if len(argv) > 1:
        print(f"\n===== gesamt · lines={len(every)}")
        print(report(parse(every)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
