import Foundation
import Testing
@testable import PlayerCore

private let osManifest = #"{"id":"org.stremio.opensubtitlesv3","version":"1.0.0","name":"OpenSubtitles v3","catalogs":[],"resources":["subtitles"],"types":["movie","series"],"idPrefixes":["tt"]}"#
private let streamManifest = #"{"id":"com.aio","name":"AIOStreams","version":"1","resources":["stream"],"types":["movie","series"],"idPrefixes":["tt"]}"#
private let otherSubsManifest = #"{"id":"x.subs","name":"Andere UT","version":"1","resources":[{"name":"subtitles","types":["movie"]}],"types":["movie"]}"#

private func addon(_ base: String, _ json: String) throws -> InstalledAddon {
    InstalledAddon(manifestURL: base + "/manifest.json", manifest: try JSONDecoder().decode(AddonManifest.self, from: Data(json.utf8)))
}

/// Wartet lange, um den Zeitablauf zu prüfen.
private struct SlowHTTP: HTTPFetching {
    func data(from url: URL) async throws -> Data {
        try await Task.sleep(nanoseconds: 5_000_000_000)
        return Data(#"{"subtitles":[{"id":"1","url":"https://s/slow","lang":"ger"}]}"#.utf8)
    }
}

@Test func subtitlesDecodeExampleJSON() async throws {
    let a = try addon("https://os.example", osManifest)
    let http = FakeHTTP(routes: [
        "https://os.example/subtitles/movie/tt1.json":
            #"{"subtitles":[{"id":"30949","url":"https://subs.example/file/1","lang":"ger","subtitleFileName":"film.ger.srt","SubEncoding":"CP1252"},{"id":7,"url":"https://subs.example/file/2.vtt","lang":"eng"},{"lang":"fre"}]}"#,
    ])
    let subs = try await AddonClient(http: http).subtitles(a, type: "movie", id: "tt1")
    #expect(subs.map(\.id) == ["30949", "7"])          // Eintrag ohne url übersprungen, Zahl-ID gelesen
    #expect(subs.map(\.languageCode) == ["de", "en"])
    #expect(subs[0].addonName == "OpenSubtitles v3")
    #expect(subs[0].formatHint == "srt")
    #expect(subs[1].formatHint == "vtt")
    #expect(AddonSubtitle(id: "x", url: "https://a/b", lang: nil, addonName: "A", fileName: "x.ass").formatHint == "ass")
    #expect(AddonSubtitle(id: "x", url: "https://a/b", lang: nil, addonName: "A").formatHint == "srt")
}

@Test func subtitlesFromAddonsSeriesFilterAndDedupe() async throws {
    let os = try addon("https://os.example", osManifest)
    let streams = try addon("https://aio.example", streamManifest)
    let movieOnly = try addon("https://other.example", otherSubsManifest)
    let http = FakeHTTP(routes: [
        "https://os.example/subtitles/series/tt9:1:2.json":
            #"{"subtitles":[{"id":"a","url":"https://s/1","lang":"ger"},{"id":"b","url":"https://s/1","lang":"ger"},{"id":"c","url":"https://s/2","lang":"eng"}]}"#,
        // Würde bei einer Abfrage auffallen: Stream- und Nur-Film-Addon dürfen nicht gefragt werden.
        "https://aio.example/subtitles/series/tt9:1:2.json": #"{"subtitles":[{"id":"z","url":"https://s/z","lang":"ger"}]}"#,
        "https://other.example/subtitles/series/tt9:1:2.json": #"{"subtitles":[{"id":"y","url":"https://s/y","lang":"ger"}]}"#,
    ])
    let subs = await AddonClient(http: http).subtitles(from: [streams, os, movieOnly], type: "series", id: "tt9:1:2")
    #expect(subs.map(\.id) == ["a", "c"])
    #expect(AddonClient.hasSubtitleAddon([streams, os]))
    #expect(!AddonClient.hasSubtitleAddon([streams]))
}

@Test(.tags(.wallClock)) func subtitlesIgnoreFailingAndSlowAddons() async throws {
    let os = try addon("https://os.example", osManifest)
    let failing = await AddonClient(http: FakeHTTP(routes: [:])).subtitles(from: [os], type: "movie", id: "tt1")
    #expect(failing.isEmpty)
    let start = Date()
    let slow = await AddonClient(http: SlowHTTP()).subtitles(from: [os], type: "movie", id: "tt1", timeout: 0.2)
    #expect(slow.isEmpty)
    #expect(Date().timeIntervalSince(start) < 3)
}

@Test func planLanguagesAndSelection() {
    #expect(AddonSubtitlePlan.languages(subtitleLanguage: "de", audioLanguage: "eng") == ["de", "en"])
    #expect(AddonSubtitlePlan.languages(subtitleLanguage: "ger", audioLanguage: "jpn") == ["de", "ja", "en"])
    #expect(AddonSubtitlePlan.languages(subtitleLanguage: "de", audioLanguage: nil) == ["de", "en"])
    let subs = (1...5).map { AddonSubtitle(id: "e\($0)", url: "https://s/e\($0)", lang: "eng", addonName: "OS") }
        + [AddonSubtitle(id: "f", url: "https://s/f", lang: "fre", addonName: "OS")]
        + (1...4).map { AddonSubtitle(id: "g\($0)", url: "https://s/g\($0)", lang: "ger", addonName: "OS") }
        + [AddonSubtitle(id: "dup", url: "https://s/g1", lang: "ger", addonName: "OS")]
    let picked = AddonSubtitlePlan.select(subs, languages: ["de", "en"])
    #expect(picked.map(\.id) == ["g1", "g2", "g3", "e1", "e2", "e3"])
}

@Test func planTrackNames() {
    #expect(AddonSubtitlePlan.displayAddonName("OpenSubtitles v3") == "OpenSubtitles")
    #expect(AddonSubtitlePlan.displayAddonName("Subsource") == "Subsource")
    #expect(AddonSubtitlePlan.displayAddonName("Addon v") == "Addon v")
    let s = [AddonSubtitle(id: "1", url: "u1", lang: "ger", addonName: "OpenSubtitles v3"),
             AddonSubtitle(id: "2", url: "u2", lang: "ger", addonName: "OpenSubtitles v3"),
             AddonSubtitle(id: "3", url: "u3", lang: "eng", addonName: "OpenSubtitles v3")]
    #expect(AddonSubtitlePlan.trackNames(s) == ["Deutsch · OpenSubtitles", "Deutsch · OpenSubtitles 2", "Englisch · OpenSubtitles"])
}

@Test func planShouldReconsiderForcedOnlyWithoutFullEmbedded() {
    // „Nur erzwungene“, fremder Ton (Englisch), eingebettet nur Englisch und deutsche Forced: neu bewerten,
    // SubtitlePicker wählt dann die volle deutsche Addon-Spur.
    let embedded = [AudioTrackInfo(id: 2, language: "eng", name: nil),
                    AudioTrackInfo(id: 3, language: "ger", name: nil, isForced: true)]
    #expect(AddonSubtitlePlan.shouldReconsider(mode: .forcedOnly, wishLanguage: "de", embedded: embedded))
    #expect(AddonSubtitlePlan.shouldReconsider(mode: .always, wishLanguage: "de", embedded: embedded))
}

@Test func planShouldReconsiderOffNever() {
    let engOnly = [AudioTrackInfo(id: 2, language: "eng", name: nil)]
    #expect(!AddonSubtitlePlan.shouldReconsider(mode: .off, wishLanguage: "de", embedded: engOnly))
    #expect(!AddonSubtitlePlan.shouldReconsider(mode: .off, wishLanguage: "de", embedded: []))
}

@Test func planShouldReconsiderAlwaysWithMatchingEmbedded() {
    let gerFull = [AudioTrackInfo(id: 4, language: "deu", name: nil)]
    #expect(!AddonSubtitlePlan.shouldReconsider(mode: .always, wishLanguage: "de", embedded: gerFull))
    #expect(!AddonSubtitlePlan.shouldReconsider(mode: .forcedOnly, wishLanguage: "de", embedded: gerFull))
}

@Test func planHasEmbeddedTrackNameAware() {
    // Erzwungen/Kommentar nur am Namen erkennbar (Flags fehlen): zählt nicht als volle Spur, wie bei SubtitlePicker.
    let byName = [AudioTrackInfo(id: 5, language: "ger", name: "Forced"),
                  AudioTrackInfo(id: 6, language: "ger", name: "Kommentar"),
                  AudioTrackInfo(id: 7, language: "ger", name: "Addon", isExternal: true)]
    #expect(!AddonSubtitlePlan.hasEmbeddedTrack(in: "de", tracks: byName))
    #expect(AddonSubtitlePlan.hasEmbeddedTrack(in: "de", tracks: byName + [AudioTrackInfo(id: 8, language: "ger", name: "Full")]))
    #expect(!AddonSubtitlePlan.hasEmbeddedTrack(in: nil, tracks: byName))
}

@Test func externalRestoreOnlyForExternalTracks() {
    #expect(ExternalSubtitleRestore(track: nil, url: "u", byUser: true) == nil)
    #expect(ExternalSubtitleRestore(track: AudioTrackInfo(id: 1, language: "ger", name: "Deutsch"), url: nil, byUser: true) == nil)
    let r = ExternalSubtitleRestore(track: AudioTrackInfo(id: 9, language: "ger", name: "Deutsch · OpenSubtitles", isExternal: true),
                                    url: "https://x/de2.srt", byUser: true)
    #expect(r?.name == "Deutsch · OpenSubtitles" && r?.url == "https://x/de2.srt" && r?.byUser == true)
}

@Test func externalRestoreMatchesURLBeforeName() {
    let r = ExternalSubtitleRestore(track: AudioTrackInfo(id: 9, language: "ger", name: "Deutsch · OpenSubtitles", isExternal: true),
                                    url: "https://x/de2.srt", byUser: false)!
    // Addon liefert die Liste anders sortiert: gleicher Name, andere URL → die URL gewinnt.
    let reordered: [ExternalSubtitleRestore.Candidate] = [
        (id: 20, url: "https://x/de1.srt", name: "Deutsch · OpenSubtitles", language: "de"),
        (id: 21, url: "https://x/de2.srt", name: "Deutsch · OpenSubtitles 2", language: "de"),
    ]
    #expect(r.match(reordered) == 21)
    // Ohne URL-Treffer: Name und Sprache (Sprachcode normalisiert).
    let other: [ExternalSubtitleRestore.Candidate] = [
        (id: 30, url: "https://y/a.srt", name: "Deutsch · OpenSubtitles", language: "en"),
        (id: 31, url: "https://y/b.srt", name: "Deutsch · OpenSubtitles", language: "deu"),
    ]
    #expect(r.match(other) == 31)
    #expect(r.match([(id: 40, url: nil, name: "Englisch · OpenSubtitles", language: "en")]) == nil)
    #expect(r.match([]) == nil)
}

@Test func externalRestoreWithoutURLUsesName() {
    let r = ExternalSubtitleRestore(track: AudioTrackInfo(id: 9, language: "eng", name: "Englisch · OS", isExternal: true),
                                    url: nil, byUser: true)!
    #expect(r.match([(id: 50, url: "https://z/e.srt", name: "Englisch · OS", language: "en")]) == 50)
}

@Test func openSubtitlesHashSumsLittleEndianWithOverflow() {
    let n = OpenSubtitlesHash.chunkSize
    let zeros = Data(count: n)
    #expect(OpenSubtitlesHash.compute(size: 131_072, head: zeros, tail: zeros) == "0000000000020000")
    var head = Data(count: n); head[0] = 0x01; head[8] = 0x00; head[15] = 0x01   // 1 + 2^56
    var tail = Data(count: n); for i in 0..<8 { tail[i] = 0xFF }                   // 2^64 - 1 → Überlauf
    #expect(OpenSubtitlesHash.compute(size: 131_072, head: head, tail: tail) == "0100000000020000")
    #expect(OpenSubtitlesHash.compute(size: 1_000, head: zeros, tail: zeros) == nil)
    // Nicht-Null-Muster, Sollwert unabhängig mit Python (struct '<Q') berechnet.
    let pHead = Data((0..<n).map { UInt8($0 % 251) })
    let pTail = Data((0..<n).map { UInt8(($0 * 7 + 3) % 256) })
    #expect(OpenSubtitlesHash.compute(size: 1_000_000, head: pHead, tail: pTail) == "1a960f900b952903")
    #expect(OpenSubtitlesHash.compute(size: 131_072, head: Data(count: 10), tail: zeros) == nil)
}

@Test func openSubtitlesHashHelpers() {
    #expect(OpenSubtitlesHash.totalSize(contentRange: "bytes 0-65535/1234567890") == 1_234_567_890)
    #expect(OpenSubtitlesHash.totalSize(contentRange: "bytes 0-65535/*") == nil)
    #expect(OpenSubtitlesHash.totalSize(contentRange: nil) == nil)
    #expect(OpenSubtitlesHash.rangeStart(contentRange: "bytes 934464-999999/1000000") == 934_464)
    #expect(OpenSubtitlesHash.rangeStart(contentRange: "bytes 0-65535/1000000") == 0)
    #expect(OpenSubtitlesHash.rangeStart(contentRange: "bytes */1000000") == nil)
    #expect(OpenSubtitlesHash.rangeStart(contentRange: nil) == nil)
    #expect(OpenSubtitlesHash.isHashable(URL(string: "https://cdn.example/f/Film.mkv")!))
    #expect(!OpenSubtitlesHash.isHashable(URL(string: "https://cdn.example/master.m3u8")!))
    #expect(!OpenSubtitlesHash.isHashable(URL(string: "http://127.0.0.1:8080/x.mkv")!))
    #expect(!OpenSubtitlesHash.isHashable(URL(string: "https://www.youtube.com/watch?v=x")!))
    #expect(!OpenSubtitlesHash.isHashable(URL(string: "file:///x.mkv")!))
}

@Test func subtitlesQueryCarriesHashExtras() async throws {
    let a = try addon("https://os.example", osManifest)
    let http = FakeHTTP(routes: [
        "https://os.example/subtitles/movie/tt1/videoHash=0123456789abcdef&videoSize=1234.json":
            #"{"subtitles":[{"id":"h","url":"https://s/h","lang":"ger"}]}"#,
    ])
    let subs = await AddonClient(http: http).subtitles(from: [a], type: "movie", id: "tt1",
                                                       extra: OpenSubtitlesHash.extras(hash: "0123456789abcdef", size: 1234))
    #expect(subs.map(\.id) == ["h"])
}
