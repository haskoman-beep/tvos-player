import Foundation
import Testing
@testable import PlayerCore

// Package C (A-5): the remote log tells how many lines were lost and never deletes lines it did not send.

private func line(_ n: Int) -> LogLine { LogLine(time: "t\(n)", session: "s", level: "info", category: "c", message: "\(n)") }
private func filled(_ range: ClosedRange<Int>, capacity: Int, batch: Int) -> LogOutbox {
    var o = LogOutbox(capacity: capacity, batchLimit: batch)
    for n in range { o.append(line(n)) }
    return o
}

@Test func outboxSendsInOrderAndInParts() throws {
    var o = filled(1...5, capacity: 10, batch: 3)
    let a = try #require(o.next())
    #expect(a.lines.map(\.message) == ["1", "2", "3"])
    o.confirm(a)
    let b = try #require(o.next())
    #expect(b.lines.map(\.message) == ["4", "5"])
    o.confirm(b)
    #expect(o.isEmpty && o.next() == nil)
}

@Test func outboxKeepsLinesWithoutConfirmation() throws {
    let o = filled(1...2, capacity: 10, batch: 5)
    #expect(o.next()?.lines.count == 2 && o.next()?.lines.count == 2)
}

@Test func linesArrivingWhileSendingAreNotDeleted() throws {
    // The old buffer dropped `count` lines from the front after sending, also ones that were never sent.
    var o = filled(1...4, capacity: 4, batch: 4)
    let a = try #require(o.next())
    for n in 5...7 { o.append(line(n)) }   // pushes out 1…3, all of them on their way
    o.confirm(a)
    let b = try #require(o.next())
    #expect(b.lines.map(\.message) == ["5", "6", "7"])
}

@Test func lostLinesAreReportedOnce() throws {
    var o = filled(1...10, capacity: 4, batch: 10)
    let a = try #require(o.next())
    #expect(a.lines.count == 5)
    #expect(a.lines[0].message == "6 Zeilen verworfen (Puffer voll)" && a.lines[0].category == "log" && a.lines[0].isError)
    #expect(a.lines[0].time == "t7" && a.lines.dropFirst().map(\.message) == ["7", "8", "9", "10"])
    o.confirm(a)
    o.append(line(11))
    #expect(o.next()?.lines.map(\.message) == ["11"])
}

@Test func linesLostWhileSendingAreReportedWithTheNextBatch() throws {
    var o = filled(1...3, capacity: 3, batch: 2)
    let a = try #require(o.next())         // 1, 2 on their way
    for n in 4...6 { o.append(line(n)) }   // pushes out 1…3; only 3 is really lost
    o.confirm(a)
    let b = try #require(o.next())
    #expect(b.lines.map(\.message) == ["1 Zeile verworfen (Puffer voll)", "4", "5"])
}
