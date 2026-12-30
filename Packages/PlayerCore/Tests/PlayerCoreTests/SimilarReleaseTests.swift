import Foundation
import Testing
@testable import PlayerCore

// A series stays with its release: when the remembered source is gone, the most similar one starts instead of
// „bitte wählen“. Only a source with the same group, pattern or resolution and all known languages counts.

private func stream(_ file: String, name: String = "[TB⚡] Addon", binge: String? = nil) -> StreamItem {
    var h = StreamBehaviorHints()
    h.filename = file
    h.bingeGroup = binge
    return StreamItem(name: name, url: "https://x/\(file)", behaviorHints: h)
}

private let last = LastSource(stream: stream("Show.S01E01.German.DL.2160p.WEB.h265-GRP.mkv", binge: "old"), addon: "A", contentID: "tt1:1:1")

@Test func similarReleasePrefersTheSameGroup() {
    let list = [("B", stream("Show.S01E02.German.DL.2160p.WEB.h265-OTHER.mkv")),
                ("A", stream("Show.S01E02.German.DL.2160p.WEB.h265-GRP.mkv"))]
    #expect(last.similar(in: list)?.behaviorHints?.filename == "Show.S01E02.German.DL.2160p.WEB.h265-GRP.mkv")
}

@Test func similarReleaseFallsBackToTheSameResolutionAndLanguage() {
    let list = [("B", stream("Show.S01E02.German.DL.1080p.WEB.h264-X.mkv")),
                ("B", stream("Show.S01E02.2160p.WEB.h265-Y.mkv")),
                ("B", stream("Show.S01E02.German.DL.2160p.WEB.h265-Z.mkv"))]
    #expect(last.similar(in: list)?.behaviorHints?.filename == "Show.S01E02.German.DL.2160p.WEB.h265-Z.mkv")
}

@Test func nothingSimilarAsksTheUser() {
    // Another resolution and group, or the language is missing: no silent start.
    #expect(last.similar(in: [("B", stream("Show.S01E02.German.DL.720p.HDTV.x264-X.mkv"))]) == nil)
    #expect(last.similar(in: [("B", stream("Show.S01E02.2160p.WEB.h265-GRP.mkv"))]) == nil)
    #expect(last.similar(in: []) == nil)
}

@Test func anUncachedSourceIsNeverSimilar() {
    #expect(last.similar(in: [("A", stream("Show.S01E02.German.DL.2160p.WEB.h265-GRP.mkv", name: "[TB⏳] Addon"))]) == nil)
}

@Test func theNextEpisodeKeepsTheGroupThoughAnotherRowComesFirst() {
    // Same addon, row name and resolution, but another group stands first in the list.
    let list = [("A", stream("Show.S01E02.German.DL.2160p.WEB.h265-OTHER.mkv")),
                ("A", stream("Show.S01E02.German.DL.2160p.WEB.h265-GRP.mkv"))]
    let r = last.resume(in: list, title: "tt1:1:2", series: true)
    #expect(r?.stream.behaviorHints?.filename == "Show.S01E02.German.DL.2160p.WEB.h265-GRP.mkv")
    #expect(r?.usual == true)
}

@Test func aSubstituteIsNamedAsOne() {
    let r = last.resume(in: [("B", stream("Show.S01E02.German.DL.2160p.WEB.x265-Z.mkv", name: "Other"))], title: "tt1:1:2", series: true)
    #expect(r?.stream.behaviorHints?.filename == "Show.S01E02.German.DL.2160p.WEB.x265-Z.mkv")
    #expect(r?.usual == false)
}

@Test func theSameFileAndTheSameBingeGroupComeFirst() {
    let same = ("A", stream("Show.S01E01.German.DL.2160p.WEB.h265-GRP.mkv"))
    #expect(last.resume(in: [("A", stream("Show.S01E01.German.DL.2160p.WEB.h265-X.mkv")), same], title: "tt1:1:1", series: true)?.stream == same.1)
    let binge = ("A", stream("Show.S01E02.German.DL.2160p.WEB.h265-Q.mkv", binge: "old"))
    let r = last.resume(in: [("A", stream("Show.S01E02.German.DL.2160p.WEB.h265-GRP.mkv")), binge], title: "tt1:1:2", series: true)
    #expect(r?.stream == binge.1)
    #expect(r?.usual == true)
}

@Test func aFilmGetsNoSubstitute() {
    let film = LastSource(stream: stream("Film.2020.German.DL.2160p.WEB.h265-GRP.mkv", name: "Gone"), addon: "A", contentID: "tt2")
    #expect(film.resume(in: [("B", stream("Film.2020.German.DL.2160p.WEB.h265-Z.mkv"))], title: "tt2", series: false) == nil)
}
