import CoreGraphics
import Foundation
import Testing
@testable import PlayerCore

@Test func stageCardsFillTheWidthBetweenTheEdges() {
    var home = LookPreset.values(.appleTV).home
    home.heroStyle = .vollbild
    home.cardSize = .gross
    home.cardShape = .poster
    let stage = home.onStage()
    let poster = CardLayout.row(kind: .poster, home: stage, badgeBand: 0, titleLine: 30)
    let wide = CardLayout.row(kind: .landscape, home: stage, badgeBand: 0, titleLine: 30)
    #expect(poster.tile == CGSize(width: 253, height: 380))
    #expect(wide.tile == CGSize(width: 396, height: 223))
    #expect(6 * poster.tile.width + 5 * poster.cardGap <= 1680)
    #expect(4 * wide.tile.width + 3 * wide.cardGap <= 1680)
    #expect(poster.titleStrip == 0)
    #expect(stage.cardShape == .mischung)
    #expect(CardLayout.tileSize(.poster, home: home) == CardLayout.tileSize(.poster, size: .gross))
    #expect(CardLayout.rowGap(home) == CardLayout.rowGap(home.rowSpacing))
}

@Test func stageNeedsTheFullScreenHeroAndIsNeverExported() throws {
    var home = LookPreset.values(.appleTV).home
    home.heroStyle = .banner
    #expect(home.onStage() == home)
    home.heroStyle = .vollbild
    let json = String(decoding: try JSONEncoder().encode(home.onStage()), as: UTF8.self)
    #expect(!json.contains("\"stage\""))
    #expect(json.contains("focusGlow"))
}

@Test func stageTextsNameWhereItGoesOn() {
    #expect(StagePage.playLabel(nil) == "Abspielen")
    #expect(StagePage.playLabel(CardState(watched: true)) == "Abspielen")
    #expect(StagePage.playLabel(CardState(fraction: 0.4)) == "Weiter")
    #expect(StagePage.playLabel(CardState(fraction: 0.4, episode: "S1 F8")) == "Weiter · S1 F8")
    #expect(StagePage.playLabel(CardState(episode: "S1 F8")) == "Weiter")
    #expect(StagePage.remaining(6720) == "noch 1 Std. 52 Min.")
    #expect(StagePage.remaining(20) == "noch 1 Min.")
    #expect(StagePage.remaining(.nan) == nil)
    #expect(StagePage.cardLine(CardState(fraction: 0.4, remainingSeconds: 1400, episode: "S1 F8")) == "S1 F8 · noch 23 Min.")
}

@Test func stageOpensWithTheTitleStartedLast() {
    let a = MetaPreview(id: "tt1", type: "movie", name: "A", background: "a")
    let b = MetaPreview(id: "tt2", type: "movie", name: "B", background: "b")
    #expect(StagePage.slides(last: b, source: [a, b]).map(\.id) == ["tt2", "tt1"])
    #expect(StagePage.slides(last: nil, source: [a, b], limit: 1).map(\.id) == ["tt1"])
    let bare = MetaPreview(id: "tt3", type: "movie", name: "C")
    #expect(StagePage.slides(last: bare, source: [a]).map(\.id) == ["tt1"])
}

@Test func liftOfAWholeCardDoesNotMoveTheRow() {
    let row = WholeCards(width: 396, gap: 32, lift: 32)
    #expect(row.target(proposed: 1712 - 24, current: 1712) == 1712)
    #expect(row.target(proposed: 1284 - 24, current: 1712) == 1284)
    #expect(WholeCards(width: 396, gap: 32).target(proposed: 1712 - 24, current: 1712) == 1284)
}

@Test func alphaBoundsDropTheTransparentBorder() {
    var alpha = [UInt8](repeating: 0, count: 20)
    alpha[1 * 5 + 2] = 255
    alpha[2 * 5 + 3] = 255
    #expect(AlphaBounds.of(alpha, width: 5, height: 4, threshold: 24) == AlphaBounds(minX: 2, minY: 1, maxX: 3, maxY: 2))
    #expect(AlphaBounds.of([0, 0], width: 2, height: 1, threshold: 24) == nil)
}
