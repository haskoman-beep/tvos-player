import Foundation
import Testing
@testable import PlayerCore

private func stream(_ file: String?, title: String? = nil, name: String? = "Addon\n4K", size: Int64? = nil, cached: Bool? = nil) -> StreamItem {
    StreamItem(name: name, title: title, url: "http://x/\(file ?? title ?? "a")",
               behaviorHints: StreamBehaviorHints(filename: file, videoSize: size, cached: cached))
}

private func info(_ s: StreamItem) -> SourceRowInfo { SourceRowInfo(s, traits: .parse(s), settings: BadgeSettings()) }

@Test func rowNamesResolutionPictureAndAtmosAsBadges() {
    #expect(info(stream("Film.2014.2160p.BluRay.REMUX.DV.HDR10.TrueHD.7.1.Atmos.mkv")).badges.map(\.text) == ["4K", "DV", "Atmos"])
    #expect(info(stream("Film.2014.2160p.WEBRip.HDR10.DDP5.1.mkv")).badges.map(\.text) == ["4K", "HDR10"])
    #expect(info(stream("Film.2014.1080p.WEB-DL.mkv")).badges.map(\.text) == ["1080p"])
}

/// The resolution and the cache state belong to the row, whatever the badge settings of the pages say.
@Test func resolutionAndCacheStateStayWithBadgesSwitchedOff() {
    let s = stream("Film.2014.1080p.WEB-DL.mkv", cached: true)
    let i = SourceRowInfo(s, traits: .parse(s), settings: BadgeSettings(resolution: false, cacheStatus: false))
    #expect(i.badges.map(\.text) == ["1080p"])
    #expect(i.cache?.text == QualityBadges.cachedText)
    #expect(info(stream("Film.2014.1080p.WEB-DL.mkv")).cache == nil)
}

@Test func rowSaysLanguagesSoundAndOriginInWords() {
    #expect(info(stream("Film.2014.2160p.REMUX.TrueHD.7.1.Atmos.mkv", title: "🇩🇪 🇬🇧")).line == "Deutsch, Englisch · Dolby Atmos 7.1 · REMUX")
    #expect(info(stream("Film.2014.1080p.WEB-DL.DDP5.1.GERMAN.mkv")).line == "Deutsch · Dolby Digital+ 5.1 · WEB-DL")
    #expect(info(stream("Film.2014.MULTI.AAC.mkv")).line == "Mehrsprachig · AAC")
}

@Test func fileNameComesFromTheHintsOrTheAddonText() {
    #expect(info(stream("Film.2014.mkv", title: "Etwas anderes")).file == "Film.2014.mkv")
    #expect(info(stream(nil, title: "⚡ Ready\nFilm.2014.1080p.WEB-DL-GRP\n💾 9 GB")).file == "Film.2014.1080p.WEB-DL-GRP")
    #expect(info(stream(nil, title: "Film in HD\n💾 9 GB")).file == "Film in HD")
}

/// An addon text without any known detail: the addon's own name is the line, so no row stays empty.
@Test func rowWithoutDetailsShowsTheAddonName() {
    let i = info(stream(nil, title: "Film", name: "Mein Addon\nSD"))
    #expect(i.line == "Mein Addon SD")
    #expect(i.file == "Film")
    #expect(i.badges.isEmpty)
}

@Test func sizeHasOneDecimal() {
    #expect(info(stream("a.mkv", size: 24_130_000_000)).size == "24,1 GB")
    #expect(info(stream("a.mkv", size: 854_000_000)).size == "854 MB")
    #expect(info(stream("a.mkv")).size == nil)
}

@Test func recommendedSourceMovesToTheTopOnce() {
    #expect(SourceRowInfo.lead(["a", "b", "c"], first: "c", id: \.self) == ["c", "a", "b"])
    #expect(SourceRowInfo.lead(["a", "b"], first: "x", id: \.self) == ["a", "b"])
    #expect(SourceRowInfo.lead(["a", "b"], first: nil, id: \.self) == ["a", "b"])
}
