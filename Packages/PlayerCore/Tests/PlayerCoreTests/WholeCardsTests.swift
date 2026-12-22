import Testing
@testable import PlayerCore

// Rows show whole cards only: the row stops with a card on the title line, a card that does not fit is hidden.

@Test func evenRowStepsByWholeCards() {
    let g = WholeCards(width: 288, gap: 32)                       // large posters: five fit into 1680
    #expect(g.visibleWidth(room: 1680) == 1568)
    #expect(g.target(proposed: 320, current: 0) == 320)
    #expect(g.target(proposed: 290, current: 0) == 320)           // right: never cuts the focused card
    #expect(g.target(proposed: 1500, current: 1600) == 1280)      // left: down to the start of the revealed card
    #expect(g.target(proposed: 1600, current: 1600) == 1600)
    #expect(g.target(proposed: -20, current: 320) == 0)
    #expect(g.target(proposed: 319.8, current: 0) == 320)
    #expect(g.target(proposed: 320.2, current: 0) == 320)         // rounding noise is no further card
}

@Test func rowWiderThanTheRoomKeepsOneCard() {
    #expect(WholeCards(width: 1600, gap: 24).visibleWidth(room: 1680) == 1600)
    #expect(WholeCards(width: 1900, gap: 24).visibleWidth(room: 1680) == 1900)
}

@Test func rankedRowUsesTheRealWidths() {
    let g = WholeCards(widths: [400, 500, 500, 500, 700], gap: 30)   // starts 0, 430, 960, 1490, 2020; end 2720
    #expect(g.target(proposed: 500, current: 0) == 960)
    #expect(g.target(proposed: 1200, current: 1490) == 960)
    #expect(g.target(proposed: 2500, current: 1490) == 2500)      // past the last card: unchanged
    #expect(g.visibleWidth(room: 1680) == 1230)                   // the last two cards; three need 1760
    #expect(WholeCards(widths: [], gap: 30).visibleWidth(room: 1680) == 1680)
}

@Test func cardThatDoesNotFitIsHidden() {
    func o(_ a: Double, _ b: Double) -> Double { WholeCards.opacity(minX: a, maxX: b, leading: 160, trailing: 1904) }
    #expect(o(160, 448) == 1)
    #expect(o(1600, 1888) == 1)
    #expect(o(1760, 2048) == WholeCards.hidden)
    #expect(o(-160, 128) == WholeCards.hidden)
    #expect(WholeCards.hidden > 0.01)                             // UIKit skips views below that for the focus
    #expect(o(140, 428) > 0.4 && o(140, 428) < 0.6)               // fades while the row moves
}

@Test func trailingMarginMakesTheLastStopACardStart() {
    // Detail page: 1760 wide row, episode cards 432 wide, 48 apart: three fit (1392).
    let g = WholeCards(width: 432, gap: 48)
    #expect(g.trailingMargin(container: 1760) == 368)
    let content = 10 * 480.0 - 48
    #expect((content + 368 - 1760).truncatingRemainder(dividingBy: 480) == 0)
    #expect(g.trailingMargin(container: 0) == 0)                  // not laid out yet
    #expect(WholeCards(width: 0, gap: 48).trailingMargin(container: 1760) == 0)
}

@Test func onlyWholeCardsFit() {
    // Up and down skip a card that does not fit ("Staffel 12" went to the hidden fourth episode).
    func f(_ a: Double, _ b: Double) -> Bool { WholeCards.fits(minX: a, maxX: b, leading: 0, trailing: 1760) }
    #expect(f(0, 432))
    #expect(f(1328, 1760.5))                                      // rounding noise
    #expect(!f(1440, 1872))
    #expect(!f(-20, 412))
}
