import Testing
import Foundation
@testable import PlayerCore

// Phase 0a.2 (28.11. 10:32:03.745 → 04.151): row changes the Phase 0a.1 diagnosis could not judge get a reason.

private let ids = (0..<4).map { _ in UUID() }
private let spans: [UUID: HomeRowSpan] = [
    ids[0]: HomeRowSpan(minY: 1000, maxY: 1400),
    ids[1]: HomeRowSpan(minY: 1440, maxY: 1840),
    ids[2]: HomeRowSpan(minY: 1880, maxY: 2280),
    ids[3]: HomeRowSpan(minY: 2320, maxY: 2720),
]

@Test func locateFindsTheSameRowAsTheRescue() {
    for y in stride(from: 900.0, through: 2800, by: 20) {
        let rescue = HomeMoveRescue.row(atContentY: y, spans: spans.map { ($0.key, $0.value) })
        #expect(HomeRowLookup.locate(y: y, spans: spans).row == rescue)
    }
}

@Test func locateNamesWhereAMissLies() {
    #expect(HomeRowLookup.locate(y: 500, spans: spans) == .miss(.aboveRows(y: 500)))
    #expect(HomeRowLookup.locate(y: 3000, spans: spans) == .miss(.belowRows(y: 3000)))
    #expect(HomeRowLookup.locate(y: 1420, spans: spans) == .miss(.betweenRows(y: 1420)))
    #expect(HomeRowLookup.locate(y: 1420, spans: [:]) == .miss(.noFrames))
    // Row 1's frame ignored (unconfirmed): its cards lie between rows 0 and 2.
    var withoutOne = spans; withoutOne[ids[1]] = nil
    #expect(HomeRowLookup.locate(y: 1600, spans: withoutOne) == .miss(.betweenRows(y: 1600)))
}

@Test func judgedRowChangesAreNoGap() {
    // Up/down between two known rows: the jump / unreported diagnosis judges it.
    #expect(HomeRowGap.of(vertical: true, up: false, previous: .row(ids[0]), remembered: nil, next: .row(ids[1]),
                          order: ids) == nil)
    // Origin unknown on the item, remembered from the last update.
    #expect(HomeRowGap.of(vertical: true, up: false, previous: .miss(.notView(type: "X")), remembered: ids[0],
                          next: .row(ids[2]), order: ids) == nil)
    // Left/right inside a row, and left/right outside the rows.
    #expect(HomeRowGap.of(vertical: false, up: false, previous: .row(ids[1]), remembered: ids[1], next: .row(ids[1]),
                          order: ids) == nil)
    #expect(HomeRowGap.of(vertical: false, up: false, previous: .miss(.aboveRows(y: 400)), remembered: nil,
                          next: .miss(.aboveRows(y: 400)), order: ids) == nil)
}

@Test func edgesOfTheRowsAreNoGap() {
    let hero = HomeRowMiss.aboveRows(y: 400), bar = HomeRowMiss.outsideList, button = HomeRowMiss.belowRows(y: 2900)
    // First row ↔ hero buttons / tab bar, last row ↔ the button below.
    #expect(HomeRowGap.of(vertical: true, up: true, previous: .row(ids[0]), remembered: ids[0], next: .miss(hero), order: ids) == nil)
    #expect(HomeRowGap.of(vertical: true, up: true, previous: .row(ids[0]), remembered: ids[0], next: .miss(bar), order: ids) == nil)
    #expect(HomeRowGap.of(vertical: true, up: false, previous: .miss(hero), remembered: nil, next: .row(ids[0]), order: ids) == nil)
    #expect(HomeRowGap.of(vertical: true, up: false, previous: .row(ids[3]), remembered: ids[3], next: .miss(button), order: ids) == nil)
    #expect(HomeRowGap.of(vertical: true, up: true, previous: .miss(button), remembered: nil, next: .row(ids[3]), order: ids) == nil)
    // Hero ↔ tab bar: no row on either side.
    #expect(HomeRowGap.of(vertical: true, up: true, previous: .miss(hero), remembered: nil, next: .miss(bar), order: ids) == nil)
}

@Test func unjudgedRowChangesNameTheFailedLookup() {
    // The device case: down from Trending, the next item no UIView.
    let notView = HomeRowMiss.notView(type: "_UIHostingFocusItem")
    #expect(HomeRowGap.of(vertical: true, up: false, previous: .row(ids[0]), remembered: ids[0], next: .miss(notView), order: ids)
            == .target(notView, from: ids[0]))
    // ... and the step after it: origin lost, so a row change into Weiterschauen is not judged either.
    #expect(HomeRowGap.of(vertical: true, up: false, previous: .miss(notView), remembered: nil, next: .row(ids[2]), order: ids)
            == .origin(notView, to: ids[2]))
    // A frame missing between rows, the list unknown, the item outside the list away from the edges.
    #expect(HomeRowGap.of(vertical: true, up: false, previous: .row(ids[0]), remembered: ids[0],
                          next: .miss(.betweenRows(y: 1600)), order: ids) == .target(.betweenRows(y: 1600), from: ids[0]))
    #expect(HomeRowGap.of(vertical: true, up: true, previous: .miss(.noList), remembered: nil, next: .miss(.noList), order: ids)
            == .target(.noList, from: nil))
    #expect(HomeRowGap.of(vertical: true, up: false, previous: .row(ids[1]), remembered: ids[1], next: .miss(.outsideList), order: ids)
            == .target(.outsideList, from: ids[1]))
    // Up from the last row to "below all frames" is no edge.
    #expect(HomeRowGap.of(vertical: true, up: true, previous: .row(ids[3]), remembered: ids[3],
                          next: .miss(.belowRows(y: 2900)), order: ids) == .target(.belowRows(y: 2900), from: ids[3]))
    // Overlapping / stale frames: up or down, both items in one frame.
    #expect(HomeRowGap.of(vertical: true, up: true, previous: .row(ids[1]), remembered: ids[1], next: .row(ids[1]), order: ids)
            == .sameRow(ids[1]))
    // Programmatic focus change between rows.
    #expect(HomeRowGap.of(vertical: false, up: false, previous: .row(ids[0]), remembered: ids[0], next: .row(ids[2]), order: ids)
            == .noHeading(from: ids[0], to: ids[2]))
}

@Test func gapLineSaysWhichLookupFailed() {
    let names = ["Trending", "For You", "Weiterschauen", "Genres"]
    let title: (UUID) -> String = { names[ids.firstIndex(of: $0)!] }
    let frames = HomeRowGap.Frames(stored: 3, usable: 2, unconfirmed: 1, rows: 4, missing: ["For You", "Genres"])
    let target = HomeRowGap.target(.notView(type: "_UIHostingFocusItem"), from: ids[0])
    #expect(target.line(title: title, up: false, vertical: true, frames: frames, order: ids, count: 1)
            == "Reihenwechsel ungeprüft (UIKit): Ziel in keiner Reihe: kein UIView (_UIHostingFocusItem) · von Trending · runter · Rahmen 2 nutzbar von 4 Reihen (gespeichert 3, unbestätigt 1) · ohne Rahmen 2: For You, Genres · Fall 1")
    let origin = HomeRowGap.origin(.betweenRows(y: 1600.4), to: ids[2])
    #expect(origin.line(title: title, up: true, vertical: true, frames: frames, order: ids, count: 4)
            == "Reihenwechsel ungeprüft (UIKit): Herkunft in keiner Reihe: zwischen Rahmen, Reihenrahmen fehlt (y 1600) · nach Weiterschauen · hoch · Rahmen 2 nutzbar von 4 Reihen (gespeichert 3, unbestätigt 1) · ohne Rahmen 2: For You, Genres · Fall 4")
    let all = HomeRowGap.Frames(stored: 4, usable: 4, unconfirmed: 0, rows: 4, missing: [])
    #expect(HomeRowGap.noHeading(from: ids[0], to: ids[2]).line(title: title, up: false, vertical: false, frames: all, order: ids, count: 2)
            == "Reihenwechsel ungeprüft (UIKit): ohne hoch/runter: Trending → Weiterschauen · übersprungen 1 · Rahmen 4 nutzbar von 4 Reihen (gespeichert 4, unbestätigt 0) · Fall 2")
    let many = HomeRowGap.Frames(stored: 0, usable: 0, unconfirmed: 0, rows: 4, missing: names)
    #expect(HomeRowGap.sameRow(ids[1]).line(title: title, up: true, vertical: true, frames: many, order: ids, count: 1)
            == "Reihenwechsel ungeprüft (UIKit): hoch/runter, aber beide in For You · hoch · Rahmen 0 nutzbar von 4 Reihen (gespeichert 0, unbestätigt 0) · ohne Rahmen 4: Trending, For You, Weiterschauen, … · Fall 1")
}

@Test func probeLimitsLinesPerKindAndSummarizes() {
    var probe = HomeRowGapProbe()
    #expect(probe.summaryLine() == nil)
    let a = HomeRowGap.target(.notView(type: "A"), from: ids[0])
    let b = HomeRowGap.target(.notView(type: "B"), from: nil)   // same kind as a
    let c = HomeRowGap.noHeading(from: ids[0], to: ids[1])
    var shown: [Bool] = []
    for i in 0..<5 { probe.noteStep(); shown.append(probe.note(i.isMultiple(of: 2) ? a : b, now: Double(i))) }
    #expect(shown == [true, true, true, false, false])
    #expect(probe.count(a) == 5)
    let afterInterval = probe.note(a, now: 2 + HomeRowGapProbe.interval)   // one per interval after the first three
    let otherKind = probe.note(c, now: 6)
    #expect(afterInterval && otherKind)
    #expect(probe.summaryLine() == "Reihen-Zuordnung (UIKit): 5 senkrechte Schritte · ungeprüft 7: Ziel kein UIView 6, ohne Richtung 1")
    var steps = HomeRowGapProbe(); steps.noteStep()
    #expect(steps.summaryLine() == "Reihen-Zuordnung (UIKit): 1 senkrechte Schritte · ungeprüft 0")
}
