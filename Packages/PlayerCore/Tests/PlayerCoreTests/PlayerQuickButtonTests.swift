import Testing
@testable import PlayerCore

@Test func quickButtonsShowOnlyWhatTheTitleOffers() {
    let all: [SidePanelPage] = [.episodes, .chapters, .sources, .sleep, .info]
    #expect(PlayerQuickButton.available(bar: .standard, audioTracks: 2, subtitleTracks: 1, sidePanel: all) == [.audio, .subtitles, .chapters, .sleep])
    #expect(PlayerQuickButton.available(bar: .ausfuehrlich, audioTracks: 1, subtitleTracks: 0, sidePanel: [.sleep, .info]) == [.audio, .sleep])
    #expect(PlayerQuickButton.available(bar: .standard, audioTracks: 1, subtitleTracks: 0, sidePanel: nil) == [.audio])
    #expect(PlayerQuickButton.available(bar: .minimal, audioTracks: 2, subtitleTracks: 1, sidePanel: all).isEmpty)
}

@Test func downEntersTheQuickButtonsAndOnceMoreKeepsTheOldWay() {
    func step(_ g: TrackPanelGesture, _ available: Bool, _ active: Bool, _ t: Double? = nil) -> QuickButtonStep {
        QuickButtonStep.decide(g, available: available, active: active, sinceChange: t)
    }
    for down in [TrackPanelGesture.clickDown, .swipeDown] {
        #expect(step(down, true, false) == .enter)
        #expect(step(down, false, false) == .pass)       // bar hidden, no buttons: as before
        #expect(step(down, true, true) == .leaveAndPass)
    }
    for up in [TrackPanelGesture.clickUp, .swipeUp] {
        #expect(step(up, true, false) == .pass)
        #expect(step(up, true, true) == .leave)
    }
    // One press that arrives as click and swipe acts once.
    #expect(step(.swipeDown, true, true, 0.1) == .ignore)
    #expect(step(.swipeUp, true, false, 0.1) == .ignore)
    #expect(step(.swipeDown, true, true, 0.5) == .leaveAndPass)
}

@Test func scrubFlagStaysInsideTheBar() {
    #expect(TimelineFlag.leading(fraction: 0.5, bar: 1760, flag: 300) == 730)
    #expect(TimelineFlag.leading(fraction: 0, bar: 1760, flag: 300) == 0)
    #expect(TimelineFlag.leading(fraction: 1, bar: 1760, flag: 300) == 1460)
    #expect(TimelineFlag.leading(fraction: 0.5, bar: 200, flag: 300) == 0)
    #expect(TimelineFlag.leading(fraction: .nan, bar: 1760, flag: 300) == 0)
    #expect(TimelineFlag.text(time: "53:00", chapter: "Kapitel 3") == "53:00 · Kapitel 3")
    #expect(TimelineFlag.text(time: "53:00", chapter: nil) == "53:00")
}

@Test func trackPanelOpensOnTheAskedColumn() {
    let a = AudioTrackInfo(id: 0, language: "de", name: "A"), s = AudioTrackInfo(id: 5, language: "de", name: "S")
    let columns = [TrackPanelLayout.audioColumn([a], activeID: 0, priority: []),
                   TrackPanelLayout.subtitleColumn([s], activeID: 5, preferredLanguage: "de")]
    #expect(TrackPanelLayout.initialSpot(columns, prefer: .subtitles) == TrackPanelSpot(.subtitles, .track(5)))
    #expect(TrackPanelLayout.initialSpot(columns, prefer: .audio)?.column == .audio)
    #expect(TrackPanelLayout.initialSpot([columns[0]], prefer: .subtitles)?.column == .audio)
}
