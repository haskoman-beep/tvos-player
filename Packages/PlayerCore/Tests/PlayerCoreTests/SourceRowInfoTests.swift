import Foundation
import Testing
@testable import PlayerCore

private func stream(_ file: String?, title: String? = nil, name: String? = "Addon", size: Int64? = nil, cached: Bool? = nil) -> StreamItem {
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

/// The addon's formatter decides the text: its two columns, line breaks and emoji come through unchanged.
@Test func addonFormattingComesThroughUnchanged() {
    let i = info(stream("Film.2014.mkv", title: "🎥 REMUX  🎞️ HEVC\n🎧 Atmos | 7.1\n\n🗣️ 🇩🇪 🇬🇧", name: "⚡ TB\n4K UHD"))
    #expect(i.text.name == "⚡ TB\n4K UHD")
    #expect(i.text.body == "🎥 REMUX  🎞️ HEVC\n🎧 Atmos | 7.1\n\n🗣️ 🇩🇪 🇬🇧")
}

/// The app adds a badge only for what the addon text leaves out; the file name is no readable place for it.
@Test func badgesFillOnlyWhatTheAddonTextLeavesOut() {
    let file = "Film.2014.2160p.REMUX.DV.TrueHD.7.1.Atmos-GRP.mkv"
    #expect(info(stream(file, title: "🎥 REMUX", name: "TB 4K")).badges.map(\.text) == ["DV", "Atmos"])
    #expect(info(stream(file, title: "🎥 REMUX | DV\n🎧 Atmos", name: "TB 4K")).badges.isEmpty)
    #expect(info(stream(file, title: "📁 " + file, name: "TB")).badges.map(\.text) == ["4K", "DV", "Atmos"])
}

@Test func fileNameFollowsWhenTheAddonTextHasNone() {
    #expect(info(stream("Film.2014.mkv", title: "Etwas anderes")).text.fileName == "Film.2014.mkv")
    #expect(info(stream("Film.2014.mkv", title: "📁 Film.2014.mkv")).text.fileName == nil)
}

@Test func sizeShowsOnceWithOneDecimal() {
    #expect(info(stream("a.mkv", size: 24_130_000_000)).size == "24,1 GB")
    #expect(info(stream("a.mkv", size: 854_000_000)).size == "854 MB")
    #expect(info(stream("a.mkv", title: "💾 24.1 GB", size: 24_130_000_000)).size == nil)
    #expect(info(stream("a.mkv")).size == nil)
}

@Test func recommendedSourceMovesToTheTopOnce() {
    #expect(SourceRowInfo.lead(["a", "b", "c"], first: "c", id: \.self) == ["c", "a", "b"])
    #expect(SourceRowInfo.lead(["a", "b"], first: "x", id: \.self) == ["a", "b"])
    #expect(SourceRowInfo.lead(["a", "b"], first: nil, id: \.self) == ["a", "b"])
}
