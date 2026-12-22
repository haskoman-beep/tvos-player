import Foundation
import Testing
@testable import PlayerCore

// Package D: hero return, picture fallback, search race, repeated push.

// MARK: Hero

/// Device logs: after a detail page the row reports its focus 540–590 ms after the page is back.
@Test func returnWaitsLongerThanTheRowsNeedToReport() {
    #expect(HomeOutsideRest.milliseconds(returning: true) >= 850)
    #expect(HomeOutsideRest.milliseconds(returning: false) == 300)
}

@Test func enteringTheRowsKeepsTheSlideUntilTheFirstCardRested() {
    var f = HeroBackdropFollow()
    #expect(f.visible == nil)
    show(&f, "b")
    #expect(f.visible == "b")
    f.leave()
    #expect(f.visible == nil)
    // Another card: the old one never comes up in between.
    let a = f.focus("a", follows: true)
    #expect(a != nil && f.visible == nil)
    let r2 = f.rested(a!)
    #expect(r2 == "a")
    #expect(f.visible == "a")
}

@Test func enteringTheRowsOnTheSameCardShowsItAtOnce() {
    var f = HeroBackdropFollow()
    show(&f, "b")
    f.leave()
    let r3 = f.focus("b", follows: true)
    #expect(r3 == nil)
    #expect(f.visible == "b")
}

@Test func passingTheOldCardAfterEnteringElsewhereWaitsForTheRest() {
    var f = HeroBackdropFollow()
    show(&f, "b")
    f.leave()
    _ = f.focus("a", follows: true)
    let b = f.focus("b", follows: true)
    #expect(b != nil && f.visible == nil)
    let c = f.focus("c", follows: true)
    #expect(f.visible == nil)
    let late = b.flatMap { f.rested($0) }
    #expect(late == nil)
    let rested = c.flatMap { f.rested($0) }
    #expect(rested == "c" && f.visible == "c")
}

@Test func movingInsideTheRowsKeepsTheCardShown() {
    var f = HeroBackdropFollow()
    show(&f, "b")
    _ = f.focus("c", follows: true)
    #expect(f.visible == "b")
}

@Test func focusOnTheOldCardWithoutFollowingShowsNothing() {
    var f = HeroBackdropFollow()
    show(&f, "b")
    f.leave()
    let r4 = f.focus("b", follows: false)
    #expect(r4 == nil)
    #expect(f.visible == nil)
}

@Test func heroFallsBackToThePoster() {
    func item(_ background: String?, _ poster: String?) -> MetaPreview {
        MetaPreview(id: "tt1", type: "movie", name: "A", poster: poster, background: background)
    }
    #expect(item("b", "p").heroPictureFallback == "p")
    #expect(item(nil, "p").heroPictureFallback == nil)
    #expect(item("p", "p").heroPictureFallback == nil)
    #expect(item("b", nil).heroPictureFallback == nil)
}

// MARK: Pictures

@Test func pictureChoiceTakesTheNextAddress() {
    let all: [String?] = ["still", nil, "back", "still", " ", "poster"]
    #expect(TilePosterChoice.candidates(all) == ["still", "back", "poster"])
    #expect(TilePosterChoice.current(all, failed: []) == "still")
    #expect(TilePosterChoice.current(all, failed: ["still"]) == "back")
    #expect(TilePosterChoice.current(all, failed: ["still", "back", "poster"]) == nil)
}

// MARK: Search

private func finish(_ s: inout SearchState, text: String, context: String, hits: [MetaPreview]?) {
    guard let token = s.begin(text: text, context: context) else { return }
    s.finish(token, hits: hits)
}
private func show(_ f: inout HeroBackdropFollow, _ id: String) {
    if let token = f.focus(id, follows: true) { _ = f.rested(token) }
}
private func hit(_ id: String) -> MetaPreview { MetaPreview(id: id, type: "movie", name: id) }

@Test func lateAnswerNeverReplacesTheNewerOne() {
    var s = SearchState()
    let old = s.begin(text: "matrix", context: "p")!
    let new = s.begin(text: "matrix 2", context: "p")!
    s.finish(new, hits: [hit("new")])
    s.finish(old, hits: [hit("old")])
    #expect(s.items.map(\.id) == ["new"])
    #expect(s.phase == .shown)
}

@Test func searchTellsEmptyFromFailed() {
    var s = SearchState()
    finish(&s, text: "abc", context: "p", hits: [])
    #expect(s.phase == .empty && s.items.isEmpty)
    finish(&s, text: "abcd", context: "p", hits: [hit("a")])
    finish(&s, text: "abcde", context: "p", hits: nil)
    // Hits of another text would be wrong under a failed search.
    #expect(s.phase == .failed && s.items.isEmpty)
}

@Test func hitsStayWhileTheNextSearchRuns() {
    var s = SearchState()
    finish(&s, text: "abc", context: "p", hits: [hit("a")])
    _ = s.begin(text: "abcd", context: "p")
    #expect(s.phase == .searching && s.items.count == 1)
}

@Test func returningFromADetailPageDoesNotSearchAgain() {
    var s = SearchState()
    finish(&s, text: "abc", context: "p", hits: [hit("a")])
    let r5 = s.begin(text: " abc ", context: "p")
    #expect(r5 == nil)
    #expect(s.phase == .shown && s.items.count == 1)
    // Another profile or language, a failed or an interrupted search: again.
    let r6 = s.begin(text: "abc", context: "q")
    #expect(r6 != nil)
    let r7 = s.begin(text: "abc", context: "q")
    #expect(r7 != nil)
}

@Test func shortTextClearsAndDropsTheRunningSearch() {
    var s = SearchState()
    let run = s.begin(text: "abc", context: "p")!
    let r8 = s.begin(text: "a ", context: "p")
    #expect(r8 == nil)
    #expect(s.phase == .idle)
    s.finish(run, hits: [hit("a")])
    #expect(s.phase == .idle && s.items.isEmpty)
}

// MARK: Repeated push

@Test func doublePressOpensThePageOnce() {
    var g = RepeatedPush<String>()
    let r9 = g.allows("detail a", depth: 0, now: 10)
    #expect(r9)
    let r10 = g.allows("detail a", depth: 1, now: 10.3)
    #expect(!r10)
    // Later, another page, or after going back: allowed.
    let r11 = g.allows("detail b", depth: 1, now: 10.4)
    #expect(r11)
    let r12 = g.allows("detail b", depth: 2, now: 12)
    #expect(r12)
}

@Test func openingAgainAfterGoingBackIsNoDoublePress() {
    var g = RepeatedPush<String>()
    let r13 = g.allows("detail a", depth: 0, now: 10)
    #expect(r13)
    let r14 = g.allows("detail a", depth: 0, now: 10.4)
    #expect(r14)
}
