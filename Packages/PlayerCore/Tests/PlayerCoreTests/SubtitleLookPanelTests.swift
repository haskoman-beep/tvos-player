import Foundation
import Testing
@testable import PlayerCore

// Size and position of the subtitles in the player's panel.

private func track(_ id: Int, image: Bool = false) -> AudioTrackInfo {
    AudioTrackInfo(id: id, language: "de", name: "Deutsch", codec: image ? "hdmv_pgs_subtitle" : "subrip", isImage: image)
}

@Test func theLookRowShowsSizeAndPosition() {
    let c = TrackPanelLayout.lookColumn(SubtitleStyle(size: .large, position: .raised), active: track(1))
    #expect(c?.column == .look)
    #expect(c?.rows.map(\.id) == [.size, .position])
    #expect(c?.rows.map(\.line) == ["Größe: Groß", "Lage: Angehoben"])
}

@Test func pictureSubtitlesOnlyMoveAndNoSubtitlesMeanNoRow() {
    #expect(TrackPanelLayout.lookColumn(SubtitleStyle(), active: track(1, image: true))?.rows.map(\.id) == [.position])
    #expect(TrackPanelLayout.lookColumn(SubtitleStyle(), active: nil) == nil)
}

@Test func aPressGoesToTheNextValueAndWrapsAround() {
    let s = SubtitleStyle(size: .extraLarge, position: .low, outline: .strong)
    #expect(s.stepped(.size) == SubtitleStyle(size: .small, position: .low, outline: .strong))
    #expect(s.stepped(.position)?.position == .standard)
    #expect(s.stepped(.off) == nil)
}

@Test func theLookRowNeverTakesTheFirstFocusAndStaysFree() {
    let look = TrackPanelLayout.lookColumn(SubtitleStyle(), active: track(1))!
    #expect(TrackPanelLayout.initialSpot([look]) == nil)
    #expect(TrackPanelLayout.applying(.audioSwitching, to: [look])[0].isLocked == false)
    #expect(TrackPanelLayout.redirect(from: TrackPanelSpot(.offset, .reset), to: TrackPanelSpot(.look, .position), columns: [look]) == nil)
}

@Test func theLookRowIsTheLowestOneInTheCardBelow() {
    let look = TrackPanelLayout.lookColumn(SubtitleStyle(), active: track(1))!
    let offset = TrackPanelLayout.offsetColumn(offset: 0, nativeTrack: false)
    func closes(_ s: TrackPanelSpot, _ c: [TrackPanelColumnModel]) -> Bool {
        TrackPanelLayout.closesOnSwipe(.swipeDown, style: .bottomBar, startSpot: s, columns: c)
    }
    #expect(closes(TrackPanelSpot(.look, .size), [offset, look]))
    #expect(!closes(TrackPanelSpot(.offset, .step(0)), [offset, look]))
    #expect(closes(TrackPanelSpot(.offset, .step(0)), [offset]))
}
