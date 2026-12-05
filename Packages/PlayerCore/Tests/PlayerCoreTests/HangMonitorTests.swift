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
    m.note("Taste Zurück")
    m.step(at: 10)
    m.note("Engine stop")
    let r = m.check(at: 12, wallClock: wall)
    #expect(r == HangReport(seconds: 2, note: "Engine stop", startedAt: wall - 2))
}

@Test func hangMonitorNoteAfterLastStepIsReported() {
    // The main use: a note is written right before a blocking call, then no step follows.
    var m = HangMonitor()
    m.step(at: 5)
    m.note("Engine togglePlayPause")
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
    #expect(HangReport.text(HangReport(seconds: 7, note: "Engine stop", startedAt: wall))
            == "Hauptthread hing beim letzten Lauf mindestens 7 s · zuletzt: Engine stop")
    #expect(HangReport.text(HangReport(seconds: 2, note: nil, startedAt: wall))
            == "Hauptthread hing beim letzten Lauf mindestens 2 s")
    #expect(HangReport.text(HangReport(seconds: 2, note: "", startedAt: wall))
            == "Hauptthread hing beim letzten Lauf mindestens 2 s")
}

@Test func hangReportFileRoundTripIsOneLine() throws {
    let r = HangReport(seconds: 12, note: "Fortschritt speichern", startedAt: wall)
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
