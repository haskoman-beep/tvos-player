import Foundation
import Testing
@testable import PlayerCore

// Wave 0 T7: hang watchdog that survives an endless hang (background check + file for the next launch).

private let wall: Double = 1_800_000_000

@Test func hangMonitorNoReportWhileAsleep() {
    var m = HangMonitor()
    m.step(at: 10)
    m.willSleep(at: 10)
    let r1 = m.check(at: 15, wallClock: wall)
    #expect(r1 == nil)
    let r2 = m.check(at: 10_000, wallClock: wall)
    #expect(r2 == nil)
    m.didWake(at: 10_000)
    let r3 = m.check(at: 10_001, wallClock: wall)
    #expect(r3 == nil)     // awake again, but below threshold
}

@Test func hangMonitorNoReportBeforeFirstStep() {
    var m = HangMonitor()
    let r4 = m.check(at: 100, wallClock: wall)
    #expect(r4 == nil)
}

@Test func hangMonitorNoReportBelowThreshold() {
    var m = HangMonitor()
    m.step(at: 10)
    let r5 = m.check(at: 10 + HangMonitor.threshold - 0.01, wallClock: wall)
    #expect(r5 == nil)
}

@Test func hangMonitorReportsAtThresholdWithLatestNote() {
    var m = HangMonitor()
    m.note("Taste Zurück", at: 9)
    m.step(at: 10)
    m.note("Engine stop", at: 10)
    let r = m.check(at: 12, wallClock: wall)
    #expect(r == HangReport(seconds: 2, note: "Engine stop", startedAt: wall - 2, noteAgo: 0))
}

@Test func hangMonitorNoteAfterLastStepIsReported() {
    // The main use: a note is written right before a blocking call, then no step follows.
    var m = HangMonitor()
    m.step(at: 5)
    m.note("Engine togglePlayPause", at: 5.25)
    let r6 = m.check(at: 9.5, wallClock: wall)
    #expect(r6?.note == "Engine togglePlayPause")
}

@Test func hangMonitorDurationGrowsOnRepeatedChecks() {
    var m = HangMonitor()
    m.step(at: 0)
    let r7 = m.check(at: 2.4, wallClock: wall + 2.4)
    #expect(r7?.seconds == 2)
    let r8 = m.check(at: 3.9, wallClock: wall + 3.9)
    #expect(r8?.seconds == 3)
    let late = m.check(at: 60.2, wallClock: wall + 60.2)
    #expect(late?.seconds == 60)
    #expect(abs((late?.startedAt ?? 0) - wall) < 0.001)      // start stays the moment of the last step
    let r9 = m.takeHangEnded()
    #expect(!r9)                                // still hanging
}

@Test func hangMonitorStepEndsTheHang() {
    var m = HangMonitor()
    m.step(at: 0)
    let r10 = m.check(at: 3, wallClock: wall)
    #expect(r10 != nil)
    m.step(at: 4)
    let r11 = m.check(at: 4.5, wallClock: wall)
    #expect(r11 == nil)
    let r12 = m.takeHangEnded()
    #expect(r12)
    let r13 = m.takeHangEnded()
    #expect(!r13)                                // reported only once
}

@Test func hangMonitorNoEndWithoutReportedHang() {
    var m = HangMonitor()
    m.step(at: 0)
    m.step(at: 1)
    let r14 = m.check(at: 1.5, wallClock: wall)
    #expect(r14 == nil)
    let r15 = m.takeHangEnded()
    #expect(!r15)
}

@Test func hangMonitorSleepAfterReportedHangEndsIt() {
    var m = HangMonitor()
    m.step(at: 0)
    let r16 = m.check(at: 3, wallClock: wall)
    #expect(r16 != nil)
    m.step(at: 7)
    m.willSleep(at: 7)
    let r17 = m.check(at: 20, wallClock: wall)
    #expect(r17 == nil)
    let r18 = m.takeHangEnded()
    #expect(r18)
}

@Test func hangReportTextWithAndWithoutNote() {
    // wall = 1_800_000_000 is 08:00:00 UTC.
    #expect(HangReport.text(HangReport(seconds: 7, note: "Engine stop", startedAt: wall + 3_723.9, noteAgo: 1.25))
            == "Hauptthread hing beim letzten Lauf mindestens 7 s · Beginn 09:02:03 · zuletzt: Engine stop (1,3 s vor Hängerbeginn)")
    #expect(HangReport.text(HangReport(seconds: 7, note: "Engine stop", startedAt: wall, noteAgo: -0.4))
            == "Hauptthread hing beim letzten Lauf mindestens 7 s · Beginn 08:00:00 · zuletzt: Engine stop (im hängenden Schritt)")
    #expect(HangReport.text(HangReport(seconds: 7, note: "Engine stop", startedAt: wall, noteAgo: 0))
            == "Hauptthread hing beim letzten Lauf mindestens 7 s · Beginn 08:00:00 · zuletzt: Engine stop (im hängenden Schritt)")
    #expect(HangReport.text(HangReport(seconds: 2, note: nil, startedAt: wall))
            == "Hauptthread hing beim letzten Lauf mindestens 2 s · Beginn 08:00:00")
    #expect(HangReport.text(HangReport(seconds: 2, note: "", startedAt: wall, noteAgo: 3))
            == "Hauptthread hing beim letzten Lauf mindestens 2 s · Beginn 08:00:00")
    // Old file without `noteAgo`: note without age; no start time without `startedAt`.
    #expect(HangReport.text(HangReport(seconds: 2, note: "Engine stop", startedAt: 0))
            == "Hauptthread hing beim letzten Lauf mindestens 2 s · zuletzt: Engine stop")
    // Just before midnight UTC.
    #expect(HangReport.text(HangReport(seconds: 2, note: nil, startedAt: 86_400 * 3 - 0.5))
            == "Hauptthread hing beim letzten Lauf mindestens 2 s · Beginn 23:59:59")
}

@Test func hangMonitorNoteBeforeLastStepHasPositiveAge() {
    var m = HangMonitor()
    m.note("Taste Select", at: 9.2)
    m.step(at: 10)
    let r = m.check(at: 12.5, wallClock: wall)
    #expect(r?.note == "Taste Select")
    #expect(abs((r?.noteAgo ?? -99) - 0.8) < 0.000_1)
    #expect(HangReport.text(try! #require(r)).hasSuffix("· zuletzt: Taste Select (0,8 s vor Hängerbeginn)"))
}

@Test func hangMonitorNoteInsideHungStepIsMarked() {
    var m = HangMonitor()
    m.step(at: 5)
    m.note("Engine stop", at: 5.3)
    let r = m.check(at: 8, wallClock: wall)
    #expect(r?.note == "Engine stop")
    #expect((r?.noteAgo ?? 99) < 0)
    #expect(HangReport.text(try! #require(r)).hasSuffix("· zuletzt: Engine stop (im hängenden Schritt)"))
}

@Test func hangMonitorNoNoteHasNoAge() {
    var m = HangMonitor()
    m.step(at: 5)
    let r = m.check(at: 8, wallClock: wall)
    #expect(r != nil)
    #expect(r?.note == nil)
    #expect(r?.noteAgo == nil)
}

@Test func hangReportDecodesOldFileWithoutNoteAgo() throws {
    let old = Data("{\"note\":\"Engine stop\",\"seconds\":5,\"startedAt\":1800000000}".utf8)
    let r = try #require(HangReport.decode(old))
    #expect(r == HangReport(seconds: 5, note: "Engine stop", startedAt: wall, noteAgo: nil))
    #expect(HangReport.text(r) == "Hauptthread hing beim letzten Lauf mindestens 5 s · Beginn 08:00:00 · zuletzt: Engine stop")
}

@Test func hangReportFileRoundTripIsOneLine() throws {
    let r = HangReport(seconds: 12, note: "Fortschritt speichern", startedAt: wall, noteAgo: -0.25)
    let data = try #require(HangReport.encode(r))
    #expect(!data.contains(UInt8(ascii: "\n")))
    #expect(HangReport.decode(data) == r)
}

@Test func hangReportDecodeGarbageIsNil() {
    #expect(HangReport.decode(Data()) == nil)
    #expect(HangReport.decode(Data("nicht json".utf8)) == nil)
    #expect(HangReport.decode(Data("{\"seconds\":\"x\"}".utf8)) == nil)
    #expect(HangReport.decode(Data([0xFF, 0x00, 0x7B])) == nil)
}

@Test func hangBreadcrumbsPassLogRedactUnchanged() {
    // Exactly the breadcrumbs the app writes (PlaybackEngine, PlayerScreen, AppModel, AppModel+Nuvio, …).
    let notes = [
        "Engine load", "Engine reloadAtCurrentPosition", "Engine play", "Engine pause", "Engine togglePlayPause",
        "Engine seek", "Engine selectAudioTrack", "Engine selectSubtitleTrack", "Engine clearSubtitle", "Engine stop",
        "Engine addExternalSubtitleTrack", "Engine stop (Modus halten)", "Engine setSoftwareSubtitleDelay",
        "Taste Play/Pause", "Taste Select", "Taste Pfeil", "Taste Menu", "Taste Play/Pause (System)",
        "Taste Sprung (System)", "Fortschritt speichern", "Fortschrittsbuch speichern",
        "Nuvio Wiedergabe-Abgleich", "Nuvio Stand speichern",
    ]
    for n in notes { #expect(LogRedact.text(n) == n) }
}
