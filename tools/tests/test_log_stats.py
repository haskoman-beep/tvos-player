"""Tests for tools/log_stats.py. Run: python3 -I -m unittest discover -s tools/tests -v"""
import contextlib
import io
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import log_stats  # noqa: E402

FIXTURES = os.path.join(HERE, "fixtures")
SAMPLE = os.path.join(FIXTURES, "sample.log")
BROKEN = os.path.join(FIXTURES, "broken_bytes.log")

# Lines in the formats from before wave 0: no build label, no host, memory or new detail parts.
OLD_LINES = [
    "2026-11-21T09:00:00.000Z [DDDD0004] INFO  start: App 0.3.0 · 1 Profil(e) · Addons [] · Reihen 3 · Quelle lokal",
    "2026-11-21T09:00:01.000Z [DDDD0004] INFO  metric: start.usable 900 · weg hero",
    "2026-11-21T09:00:20.000Z [DDDD0004] INFO  bilder: Cache Treffer 5 / Fehlgriffe 1 (neu 1 · andere Größe 0 · verdrängt 0 · läuft schon 0)",
    "2026-11-21T09:00:25.000Z [DDDD0004] INFO  ruckler: Startseite 5,0 s: 300 Bilder (60 Hz) · 0 verpasst · ≈0 Bilder fehlen · längstes 17 ms",
    "2026-11-21T09:00:30.000Z [DDDD0004] INFO  detail: Ladezeiten Altfilm · ID 0 ms · TMDB 200 ms · Meta 500 ms · Poster 600 ms",
]


def sample_stats():
    with open(SAMPLE, encoding="utf-8") as f:
        return log_stats.parse(f.read().splitlines())


class SampleTests(unittest.TestCase):
    def setUp(self):
        self.s = sample_stats()

    def test_line_count(self):
        self.assertEqual(self.s["lines"], 35)

    def test_builds(self):
        self.assertEqual(dict(self.s["builds"]), {"unbekannt": 1, "342 · audit-w0 · abc1234": 1})

    def test_metrics(self):
        m = self.s["metrics"]
        self.assertEqual(m["start.process"], [180])
        self.assertEqual(m["start.profilePicked"], [2400])
        self.assertEqual(m["start.usable"], [1300, 2410])
        self.assertEqual(m["home.usable"], [640])
        self.assertEqual(m["detail.ready"], [900, 1500, 700])
        self.assertEqual(m["detail.complete"], [1100])

    def test_metric_summary(self):
        self.assertEqual(log_stats.summary([900, 1500, 700]), {"n": 3, "median": 900, "p95": 1440, "max": 1500})
        self.assertEqual(log_stats.summary([]), {"n": 0, "median": None, "p95": None, "max": None})

    def test_hosts(self):
        h = self.s["hosts"]
        self.assertEqual(sorted(h), ["example.invalid", "image.tmdb.org"])
        self.assertEqual(h["image.tmdb.org"], {
            "lines": 2, "n": 40, "median": 125.0, "p95": 700, "reused": 97.5, "local": 3, "mb": 4.0,
            "proto": {"h2": 38, "h3": 2}})
        self.assertEqual(h["example.invalid"], {
            "lines": 2, "n": 2, "median": 400.0, "p95": 900, "reused": 50.0, "local": 3, "mb": 0.2,
            "proto": {"h1": 2}})

    def test_host_lines_are_not_cache_lines(self):
        self.assertEqual(self.s["cache"]["lines"], 3)
        self.assertEqual(self.s["cache"]["hit"], 75)
        self.assertEqual(self.s["cache"]["net"], 5)

    def test_memory(self):
        self.assertEqual(self.s["memory"], {
            "lines": 3, "first": 300, "last": None, "max_ram": 350, "max_peak": 360, "min_free": 120, "warnings": 1})

    def test_detail(self):
        d = self.s["detail"]
        self.assertEqual(d["lines"], 1)
        self.assertEqual(d["parts"], {"ID": [0], "TMDB": [300], "Basis": [300], "Meta": [800],
                                      "Technik": [1200], "Bewertung": [900], "Bedienbar": [1250],
                                      "Vollständig": [1100]})
        self.assertEqual(dict(d["missing"]), {"Poster": 1})

    def test_ported_sections(self):
        s = self.s
        self.assertEqual(s["pictures"]["Erste Poster"]["n"], 12)
        self.assertEqual(s["pictures"]["Erste Poster"]["longest"], [400])
        self.assertEqual(s["pictures"]["Hintergrund"]["big"], {"1920×1080": 1})
        self.assertEqual(s["cache"]["freed"], 2)
        self.assertEqual(s["dec_long"], [60])
        self.assertEqual(s["frames"]["win"], 2)
        self.assertEqual(s["frames"]["missed"], 3)
        self.assertEqual(dict(s["near"]), {"Poster": 2, "Hintergrund": 1})
        self.assertEqual(s["rest"], [350])
        self.assertEqual(s["swaps"], {"n": 6, "gap": 1, "wait": [120]})
        self.assertEqual(s["overlays"], [90])
        self.assertEqual(len(s["hangs"]), 1)

    def test_report_has_new_sections(self):
        r = log_stats.report(self.s)
        self.assertIn("builds: 342 · audit-w0 · abc1234 ×1 · unbekannt ×1", r)
        self.assertIn("metric detail.ready: n=3 med=900 p95=1440 max=1500", r)
        self.assertIn("host image.tmdb.org: n=40", r)
        self.assertIn("memory: lines=3", r)
        self.assertIn("detail Bedienbar:", r)
        self.assertIn("detail Vollständig:", r)
        self.assertIn("metric detail.complete:", r)


class WaveFourSectionTests(unittest.TestCase):
    """W4-1: backdrop switch time split by rest variant, preload and prefetch tallies, poster pauses."""

    def setUp(self):
        self.s = sample_stats()
        self.r = log_stats.report(self.s)

    def test_backdrop_metric_split_by_rest(self):
        self.assertEqual(self.s["metric_splits"]["hero.backdrop [ruhe=600]"], [870])
        self.assertEqual(self.s["metric_splits"]["hero.backdrop [cache=nein]"], [870])
        self.assertIn("metric hero.backdrop [ruhe=600]:", self.r)

    def test_frames_per_rest_variant(self):
        self.assertEqual(self.s["frames_ruhe"]["600"]["win"], 1)
        self.assertEqual(dict(self.s["frames_ruhe"]["600"]["near"]), {"Hintergrund": 1})
        self.assertIn("near={'Hintergrund': 1}", self.r.split("frames Startseite [ruhe=600]:")[1].splitlines()[0])
        self.assertIn("frames Startseite [ruhe=600]:", self.r)

    def test_preload_prefetch_and_pauses(self):
        self.assertIn("backdrop preload: started=5 used=3 there=2", self.r)
        self.assertIn("home prefetch: tiles=14 pictures=9 overlays=5/6 net=5 span=0s perMin=5.0", self.r)
        self.assertIn("poster pauses: n=1 seconds[n=1 med=15", self.r)

    def test_old_log_has_none_of_them(self):
        r = log_stats.report(log_stats.parse(OLD_LINES))
        for word in ("backdrop preload", "home prefetch", "poster pauses", "[ruhe="):
            self.assertNotIn(word, r)


def _w4(t, text):
    return f"2026-12-06T10:{t}.000Z [CCCC0003] INFO  {text}"


# A/B session: 800 (not logged) → 600 → 800, every wave-4 figure in each part.
AB_LINES = [
    _w4("00:00", "start: App 0.4.0 (b1) · 1 Profil(e)"),
    _w4("00:10", "metric: hero.backdrop 700 · cache ja · ruhe 800"),
    _w4("00:11", "bilder: Hintergrund vorgeladen 2 · genutzt 1 · schon da 1"),
    _w4("00:12", "poster: Vorladen Startseite 10 Kacheln · Bilder 6 · Overlays 3/4 (Cache 1, Netz 3)"),
    _w4("00:13", "poster: Addon-Poster pausiert 15 s (Fehler 1)"),
    _w4("00:14", "bilder: Erste Poster 12 · aus Speicher 4 · geladen 8 (längstes 400 ms, Ø 200 ms) · eingeblendet 8"),
    _w4("00:15", "bilder: Cache Treffer 30 / Fehlgriffe 10 (neu 8 · andere Größe 1 · verdrängt 3 · läuft schon 0)"),
    _w4("00:16", "hero: Fokus-Hintergrund tt0000001 nach 800 ms Ruhe"),
    _w4("00:17", "poster: Erneuert 3 (neu 1, gleich 1, ohne Antwort 1)"),
    _w4("00:18", "ruckler: Startseite 5,0 s: 300 Bilder (60 Hz) · 0 verpasst · ≈0 Bilder fehlen · längstes 17 ms · ruhe 800"),
    _w4("01:00", "hero: Test Hintergrund-Ruhe 600 ms"),
    _w4("01:10", "metric: hero.backdrop 500 · cache nein · ruhe 600"),
    _w4("01:11", "bilder: Hintergrund vorgeladen 4 · genutzt 2 · unterwegs 1 · schon da 0"),
    _w4("01:12", "poster: Vorladen Startseite 20 Kacheln · Bilder 9 · Overlays 1/2 (Cache 0, Netz 2)"),
    _w4("01:15", "bilder: Cache Treffer 5 / Fehlgriffe 5 (neu 4 · andere Größe 0 · verdrängt 7 · läuft schon 0)"),
    _w4("01:16", "hero: Fokus-Hintergrund tt0000002 nach 600 ms Ruhe"),
    _w4("01:17", "poster: Erneuert 2 (neu 2, gleich 0, ohne Antwort 0)"),
    _w4("02:00", "hero: Test Hintergrund-Ruhe 800 ms"),
    _w4("02:10", "metric: hero.backdrop 900 · cache nein · ruhe 800"),
    _w4("02:11", "bilder: Hintergrund vorgeladen 3 · genutzt 1 · unterwegs 0 · schon da 1 · verworfen 2"),
]


class SegmentTests(unittest.TestCase):
    """Final review F1: every wave-4 figure per rest variant, segmented at the switch lines in log order."""

    def test_two_switch_lines_give_three_segments(self):
        segs = log_stats.segments(AB_LINES)
        self.assertEqual([(g["ruhe"], g["first"], g["last"]) for g in segs], [(800, 1, 10), (600, 11, 17), (800, 18, 20)])
        a, b, c = (log_stats.parse(g["lines"]) for g in segs)
        self.assertEqual(a["preload"]["started"], 2)
        self.assertEqual(b["preload"]["started"], 4)
        self.assertEqual(b["preload"]["inflight"], 1)
        self.assertEqual(a["home_prefetch"]["net"], 3)
        self.assertEqual(b["home_prefetch"]["net"], 2)
        self.assertEqual(a["cache"]["evict"], 3)
        self.assertEqual(b["cache"]["evict"], 7)
        self.assertEqual(a["renewals"]["renewed"], 3)
        self.assertEqual(b["renewals"]["new"], 2)
        self.assertEqual(c["metrics"]["hero.backdrop"], [900])
        self.assertEqual(c["preload"]["lines"], 1)
        self.assertEqual(c["preload"]["discarded"], 2)
        self.assertEqual(b["preload"]["discarded"], 0)

    def test_segment_report_blocks(self):
        r = log_stats.segment_report(AB_LINES)
        blocks = r.split("== Abschnitt ")[1:]
        self.assertEqual(len(blocks), 3)
        self.assertTrue(blocks[0].startswith("1: ruhe=800 (Zeilen 1–10) =="))
        self.assertTrue(blocks[1].startswith("2: ruhe=600 (Zeilen 11–17) =="))
        self.assertTrue(blocks[2].startswith("3: ruhe=800 (Zeilen 18–20) =="))
        first = blocks[0]
        for part in ("metric hero.backdrop: n=1", "backdrop preload: started=2 used=1 there=1",
                     "home prefetch: tiles=10", "poster pauses: n=1", "pictures Erste Poster: n=12",
                     "cache evict: 3", "backdrop rest: n=1", "poster renewals: lines=1 renewed=3 new=1 same=1 noAnswer=1",
                     "frames Startseite: windows=1"):
            self.assertIn(part, first)
        self.assertIn("backdrop preload: started=4 used=2 there=0 inflight=1", blocks[1])
        self.assertIn("cache evict: 7", blocks[1])
        self.assertNotIn("poster pauses", blocks[1])
        self.assertIn("metric hero.backdrop: n=1 med=900", blocks[2])
        # Preload fix P3: `discarded=` per segment, only where the lines carry `verworfen`.
        self.assertIn("backdrop preload: started=3 used=1 there=1 inflight=0 discarded=2", blocks[2])
        self.assertNotIn("discarded=", blocks[1])
        self.assertNotIn("discarded=", blocks[0])

    def test_whole_log_sums_renewals_and_inflight(self):
        r = log_stats.report(log_stats.parse(AB_LINES))
        self.assertIn("poster renewals: lines=2 renewed=5 new=3 same=1 noAnswer=1", r)
        self.assertIn("backdrop preload: started=9 used=4 there=2 inflight=1 discarded=2", r)

    def test_segment_rates(self):
        blocks = log_stats.segment_report(AB_LINES).split("== Abschnitt ")[1:]
        self.assertIn("cache evict: 3 perLine=3.0 hit=30 miss=10", blocks[0])
        self.assertIn("backdrop preload share: used/started=50%", blocks[0])
        self.assertIn("backdrop preload share: used/started=33%", blocks[2])
        self.assertNotIn("cache evict", blocks[2])

    def test_window_keeps_only_the_test_period(self):
        lines = AB_LINES + ["  a line without a time belongs to the one before"]
        cut = log_stats.window(lines, "10:01:00", "10:01:15")
        self.assertEqual((cut[0], cut[-1]), (AB_LINES[10], AB_LINES[14]))
        self.assertEqual(log_stats.window(lines, "10:02:11", None), lines[-2:])
        self.assertEqual(log_stats.window(lines, None, None), lines)

    def test_window_keeps_the_rest_variant_set_before_it(self):
        blocks = log_stats.segment_report(AB_LINES, "10:01:10", None)
        self.assertIn("== Abschnitt 1: ruhe=600 (Zeilen 12–", blocks)
        self.assertNotIn("ruhe=800 (Zeilen 1–", blocks)

    def test_main_with_a_window(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "ab.log")
            with open(path, "w", encoding="utf-8") as f:
                f.write("\n".join(AB_LINES))
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(log_stats.main(["--from", "10:02:00", "--to=10:03", path]), 0)
            self.assertIn("lines=3 · 10:02:00–10:03:00", out.getvalue())
            self.assertIn("ruhe=800", out.getvalue())
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(log_stats.main(["--from", "25:99", path]), 2)
                self.assertEqual(log_stats.main(["--from"]), 2)
                # Over midnight UTC: two daily logs, so never an empty result without a word.
                self.assertEqual(log_stats.main(["--from", "23:50", "--to", "00:10", path]), 2)

    def test_repeated_switch_to_the_same_value_does_not_split(self):
        lines = AB_LINES[:11] + [_w4("01:01", "hero: Test Hintergrund-Ruhe 600 ms")] + AB_LINES[11:]
        self.assertEqual([g["ruhe"] for g in log_stats.segments(lines)], [800, 600, 800])

    def test_restart_falls_back_to_800(self):
        # A launch with the stored 800 logs no switch line, so the start line itself ends the 600 part.
        lines = AB_LINES[:17] + [_w4("01:50", "start: App 0.4.0 (b1) · 1 Profil(e)"),
                                 _w4("01:51", "metric: hero.backdrop 950 · cache nein · ruhe 800")]
        segs = log_stats.segments(lines)
        self.assertEqual([(g["ruhe"], g["first"], g["last"]) for g in segs], [(800, 1, 10), (600, 11, 17), (800, 18, 19)])

    def test_no_switch_line_no_segments(self):
        self.assertEqual(log_stats.segments(OLD_LINES), [])
        self.assertEqual(log_stats.segment_report(OLD_LINES), "")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            log_stats.main([SAMPLE])
        self.assertNotIn("Abschnitt", out.getvalue())

    def test_main_prints_segments_after_the_whole_log(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "ab.log")
            with open(path, "w", encoding="utf-8") as f:
                f.write("\n".join(AB_LINES) + "\n")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(log_stats.main([path]), 0)
        text = out.getvalue()
        self.assertIn("== Abschnitt 3: ruhe=800", text)
        self.assertLess(text.index("hangs: "), text.index("== Abschnitt 1"))

    def test_old_preload_line_still_parses(self):
        s = log_stats.parse(["x bilder: Hintergrund vorgeladen 5 · genutzt 3 · schon da 2"])
        p = s["preload"]
        self.assertEqual((p["started"], p["used"], p["there"], p["inflight"]), (5, 3, 2, 0))
        self.assertIn("backdrop preload: started=5 used=3 there=2\n", log_stats.report(s) + "\n")

    def test_preload_line_three_four_and_five_fields(self):
        s = log_stats.parse(["x bilder: Hintergrund vorgeladen 5 · genutzt 3 · schon da 2",
                             "x bilder: Hintergrund vorgeladen 4 · genutzt 2 · unterwegs 1 · schon da 0",
                             "x bilder: Hintergrund vorgeladen 6 · genutzt 3 · unterwegs 0 · schon da 1 · verworfen 3"])
        p = s["preload"]
        self.assertEqual((p["lines"], p["started"], p["used"], p["there"], p["inflight"], p["discarded"]),
                         (3, 15, 8, 3, 1, 3))
        self.assertIn("backdrop preload: started=15 used=8 there=3 inflight=1 discarded=3\n",
                      log_stats.report(s) + "\n")


class MetricSplitTests(unittest.TestCase):
    """Wave 3 final review F2: metric summaries split by `cache`, `bewertung`, `art`; missing „Vollständig“ counted."""
    LINES = [
        "2026-12-08T10:00:00.000Z [FFFF0006] INFO  metric: detail.complete 1000 · art film · cache ja · bewertung neu",
        "2026-12-08T10:00:01.000Z [FFFF0006] INFO  metric: detail.complete 3000 · art film · cache nein · bewertung alt",
        "2026-12-08T10:00:02.000Z [FFFF0006] INFO  metric: detail.complete 2000 · art serie · cache nein · bewertung keine",
        "2026-12-08T10:00:03.000Z [FFFF0006] INFO  metric: detail.head 120 · art offen",
        "2026-12-08T10:00:04.000Z [FFFF0006] INFO  metric: start.usable 900 · weg hero",
        "2026-12-08T10:00:05.000Z [FFFF0006] INFO  detail: Ladezeiten A · ID 0 ms · Bedienbar 900 ms · Vollständig –",
        "2026-12-08T10:00:06.000Z [FFFF0006] INFO  detail: Ladezeiten B · ID 0 ms · Bedienbar 800 ms · Vollständig 1200 ms",
        "2026-12-08T10:00:07.000Z [FFFF0006] INFO  detail: Ladezeiten C · ID – · Vollständig –",
    ]

    def setUp(self):
        self.s = log_stats.parse(self.LINES)

    def test_split_by_fields(self):
        sp = self.s["metric_splits"]
        self.assertEqual(sp["detail.complete [cache=nein]"], [3000, 2000])
        self.assertEqual(sp["detail.complete [cache=ja]"], [1000])
        self.assertEqual(sp["detail.complete [bewertung=neu]"], [1000])
        self.assertEqual(sp["detail.complete [bewertung=alt]"], [3000])
        self.assertEqual(sp["detail.complete [bewertung=keine]"], [2000])
        self.assertEqual(sp["detail.complete [art=film]"], [1000, 3000])
        self.assertEqual(sp["detail.head [art=offen]"], [120])
        # Other fields (`weg`) give no split; the whole figure stays.
        self.assertFalse(any(k.startswith("start.usable [") for k in sp))
        self.assertEqual(self.s["metrics"]["detail.complete"], [1000, 3000, 2000])

    def test_split_report(self):
        r = log_stats.report(self.s)
        self.assertIn("metric detail.complete: n=3 med=2000", r)
        self.assertIn("metric detail.complete [cache=nein]: n=2 med=2500 p95=2950 max=3000", r)
        self.assertIn("metric detail.complete [bewertung=keine]: n=1", r)
        # Each split right below its metric.
        lines = r.splitlines()
        i = lines.index(next(l for l in lines if l.startswith("  metric detail.complete:")))
        self.assertTrue(lines[i + 1].startswith("  metric detail.complete ["))

    def test_complete_missing_count(self):
        self.assertEqual(self.s["detail"]["complete_missing"], 2)
        self.assertIn("detail Vollständig fehlt: 2", log_stats.report(self.s))

    def test_complete_missing_zero_is_shown(self):
        s = log_stats.parse(self.LINES[6:7])
        self.assertEqual(s["detail"]["complete_missing"], 0)
        self.assertIn("detail Vollständig fehlt: 0", log_stats.report(s))

    def test_no_splits_without_fields(self):
        s = log_stats.parse(OLD_LINES)
        self.assertEqual(s["metric_splits"], {})
        self.assertNotIn("metric start.usable [", log_stats.report(s))


class StartAndHangLineTests(unittest.TestCase):
    def test_local_build_label_with_parentheses(self):
        s = log_stats.parse([
            "2026-12-05T10:00:00.000Z [EEEE0005] INFO  start: App 0.4.0 (1 (ohne CI)) · 1 Profil(e) · Addons [] · Reihen 3 · Quelle lokal",
        ])
        self.assertEqual(dict(s["builds"]), {"1 (ohne CI)": 1})

    def test_empty_version(self):
        s = log_stats.parse([
            "2026-12-05T10:00:00.000Z [EEEE0005] INFO  start: App  (1 (ohne CI)) · 1 Profil(e) · Addons [] · Reihen 3 · Quelle lokal",
            "2026-12-05T10:01:00.000Z [EEEE0005] INFO  start: App  · 1 Profil(e) · Addons [] · Reihen 3 · Quelle lokal",
        ])
        self.assertEqual(dict(s["builds"]), {"1 (ohne CI)": 1, "unbekannt": 1})

    def test_unreadable_hang_file_is_not_a_hang(self):
        s = log_stats.parse([
            "2026-12-05T10:00:00.000Z [EEEE0005] INFO  ruckler: Hänger-Datei vom letzten Lauf unlesbar, verworfen",
        ])
        self.assertEqual(s["hangs"], [])
        self.assertEqual(s["last_run_hangs"]["n"], 0)

    def test_last_run_hangs_are_their_own_category(self):
        s = log_stats.parse([
            "2026-12-05T10:00:00.000Z [EEEE0005] ERROR ruckler: Hauptthread hing beim letzten Lauf mindestens 7 s"
            " · Beginn 09:59:01 · zuletzt: Engine stop (im hängenden Schritt)",
            "2026-12-05T11:00:00.000Z [EEEE0005] ERROR ruckler: Hauptthread hing beim letzten Lauf mindestens 31 s"
            " · Beginn 10:58:01 · zuletzt: Taste Select (0,8 s vor Hängerbeginn)",
            "2026-12-05T12:00:00.000Z [EEEE0005] ERROR ruckler: Hauptthread hing beim letzten Lauf mindestens 3 s",
            "2026-12-05T12:00:05.000Z [EEEE0005] ERROR ruckler: Hauptthread hing beim letzten Lauf mindestens 4 s"
            " · Beginn 11:58:01 · zuletzt: Engine stop (im hängenden Schritt)",
            "2026-12-05T12:01:00.000Z [EEEE0005] INFO  ruckler: Hauptthread hing 812 ms · zuletzt: Testansicht",
        ])
        lr = s["last_run_hangs"]
        self.assertEqual(lr["n"], 4)
        self.assertEqual(lr["longest"], 31)
        self.assertEqual(dict(lr["notes"]), {"Engine stop (im hängenden Schritt)": 2,
                                             "Taste Select (0,8 s vor Hängerbeginn)": 1})
        self.assertEqual(len(s["hangs"]), 1)
        r = log_stats.report(s)
        self.assertIn("last-run hangs: n=4 longest=31 s", r)
        self.assertIn("zuletzt Engine stop (im hängenden Schritt) ×2", r)
        self.assertIn("hangs: 1", r)

    def test_no_last_run_section_without_lines(self):
        self.assertNotIn("last-run", log_stats.report(log_stats.parse(OLD_LINES)))


class RobustnessTests(unittest.TestCase):
    def test_old_log_has_no_new_sections(self):
        s = log_stats.parse(OLD_LINES)
        self.assertEqual(dict(s["builds"]), {"unbekannt": 1})
        self.assertEqual(s["hosts"], {})
        self.assertIsNone(s["memory"])
        r = log_stats.report(s)
        self.assertNotIn("host ", r)
        self.assertNotIn("memory", r)
        self.assertIn("metric start.usable", r)
        self.assertIn("builds: unbekannt ×1", r)

    def test_empty_input(self):
        r = log_stats.report(log_stats.parse([]))
        self.assertIn("hangs: 0", r)

    def test_invalid_utf8_does_not_raise(self):
        lines = log_stats.read_lines(BROKEN)
        s = log_stats.parse(lines)
        self.assertEqual(sum(s["builds"].values()), 1)
        self.assertEqual(s["metrics"]["start.usable"], [9])
        log_stats.report(s)

    def test_main_without_arguments(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(log_stats.main([]), 2)

    def test_main_missing_file(self):
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(log_stats.main([os.path.join(FIXTURES, "does-not-exist.log")]), 2)

    def test_main_two_files_prints_total(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(log_stats.main([SAMPLE, BROKEN]), 0)
        text = out.getvalue()
        self.assertIn("===== sample.log", text)
        self.assertIn("===== broken_bytes.log", text)
        self.assertIn("===== gesamt", text)

    def test_main_one_file_has_no_total(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(log_stats.main([SAMPLE]), 0)
        self.assertNotIn("gesamt", out.getvalue())


if __name__ == "__main__":
    unittest.main()
