import Foundation
import Testing
@testable import PlayerCore

private func sub(_ id: Int, _ lang: String?, name: String? = nil, forced: Bool = false, sdh: Bool = false) -> AudioTrackInfo {
    AudioTrackInfo(id: id, language: lang, name: name, codec: "subrip", isForced: forced, isHearingImpaired: sdh)
}
private func wish(_ lang: String, forced: Bool = false, sdh: Bool = false) -> TrackMemory {
    TrackMemory(subtitle: .language(lang, forced: forced, hearingImpaired: sdh))
}

// MARK: Track memory reads "Forced"/SDH from the track name too

@Test func memoryStoresForcedAndSDHFromTheTrackName() {
    #expect(TrackMemoryPlan.choice(for: sub(1, "ger", name: "German (Forced)")) == .language("de", forced: true, hearingImpaired: false))
    #expect(TrackMemoryPlan.choice(for: sub(1, "eng", name: "English SDH")) == .language("en", forced: false, hearingImpaired: true))
}

@Test func memoryFindsForcedTrackThatOnlyItsNameTells() {
    let tracks = [sub(1, "ger", name: "Forced"), sub(2, "ger", name: "Full")]
    #expect(TrackMemoryPlan.subtitle(wish("de"), tracks: tracks) == .track(2))
    #expect(TrackMemoryPlan.subtitle(wish("de", forced: true), tracks: tracks) == .track(1))
    // Flag in one episode, name only in the next one.
    let next = [sub(3, "ger"), sub(4, "ger", name: "Deutsch erzwungen")]
    #expect(TrackMemoryPlan.subtitle(TrackMemory(subtitle: TrackMemoryPlan.choice(for: sub(1, "ger", forced: true))), tracks: next) == .track(4))
}

@Test func memoryNeverPicksCommentaryNamedTrack() {
    let tracks = [sub(1, "eng", name: "Director's Commentary"), sub(2, "eng", name: "SDH")]
    #expect(TrackMemoryPlan.subtitle(wish("en"), tracks: tracks) == .fallback(2))
}

// MARK: Error ladder

@Test func failedTLSHandshakeIsRetriedOnceThenNextSource() {
    let shapes = [
        PlaybackFailure(kind: "vodSourceFailed", domain: "NSURLErrorDomain", code: -1200),
        // The engine reports -1200 under its certificate kind as well.
        PlaybackFailure(kind: "sourceCertificateRejected", domain: "NSURLErrorDomain", code: -1200),
        PlaybackFailure(kind: "nativeItemFailed", domain: "AVFoundationErrorDomain", code: -11800, underlyingURLCode: -1200),
    ]
    for f in shapes {
        var p = RecoveryPlanner()
        #expect(p.next(for: f) == (.hostUnreachable, .retrySame(delay: 2)))
        #expect(p.next(for: f).1 == .nextSource)
    }
}

@Test func realCertificateErrorsStillStopAtOnce() {
    for code in [-1201, -1202, -1203, -1204, -1205, -1206] {
        var p = RecoveryPlanner()
        let (cls, step) = p.next(for: PlaybackFailure(kind: "sourceCertificateRejected", domain: "NSURLErrorDomain", code: code))
        #expect(cls == .certificate)
        if case .giveUp = step {} else { Issue.record("\(code) must stop") }
    }
}

@Test func throttledSourceIsRetriedOnceAfterAWait() {
    var p = RecoveryPlanner()
    let f = PlaybackFailure(kind: "sourceRateLimited", code: 429)
    #expect(p.next(for: f).1 == .retrySame(delay: 10))
    if case .giveUp(let m) = p.next(for: f).1 { #expect(m.contains("bremst")) } else { Issue.record("second 429 must stop") }
}

@Test func throttledSourceWithoutBudgetStopsInsteadOfSwitching() {
    // Another source hits the same limit, so an empty budget must not switch on.
    var p = RecoveryPlanner()
    p.maxAttempts = 0
    if case .giveUp = p.next(for: PlaybackFailure(kind: "sourceRefused", code: 503)).1 {} else { Issue.record("must stop") }
    #expect(p.next(for: PlaybackFailure(kind: "vodSourceFailed", domain: "NSURLErrorDomain", code: -1001)).1 == .nextSource)
}

@Test func pressingRetryNeverWaitsForTheThrottle() {
    #expect(RecoveryStep.retrySame(delay: 10).forManualRetry == .retrySame(delay: 2))
    #expect(RecoveryStep.retrySame(delay: 0).forManualRetry == .retrySame(delay: 0))
    #expect(RecoveryStep.giveUp(message: "x").forManualRetry == .retrySame(delay: 0))
    #expect(RecoveryStep.nextSource.forManualRetry == .nextSource)
    #expect(RecoveryStep.reresolve.forManualRetry == .reresolve)
}

@Test func longWaitsHaveAHint() {
    #expect(RecoveryStep.retrySame(delay: 10).waitHint(for: .rateLimited) == "Dienst drosselt gerade. Neuer Versuch in 10 Sekunden …")
    #expect(RecoveryStep.retrySame(delay: 2).waitHint(for: .timeout) == nil)
    #expect(RecoveryStep.nextSource.waitHint(for: .timeout) == nil)
}

// MARK: Subtitle charset by language

@Test func damagedUTF8StaysUTF8InLegacyLanguages() {
    let text = "Kérem, őrizze meg a nyugalmát, és üljön le! Köszönöm szépen, viszontlátásra."
    let d = SubtitleCharset.decode(Data(Array(text.utf8) + [0xFF]), language: "hu")
    #expect(d.text.hasPrefix(text) && d.source == .utf8)
}

@Test func legacyCharsetFollowsTheSubtitleLanguage() {
    // "Zażółć gęślą" in CP1250, "Привет" in CP1251, "Γειά" in CP1253.
    let polish: [UInt8] = [0x5A, 0x61, 0xBF, 0xF3, 0xB3, 0xE6, 0x20, 0x67, 0xEA, 0x9C, 0x6C, 0xB9]
    let russian: [UInt8] = [0xCF, 0xF0, 0xE8, 0xE2, 0xE5, 0xF2]
    let greek: [UInt8] = [0xC3, 0xE5, 0xE9, 0xDC]
    let pl = SubtitleCharset.decode(Data(polish), language: "pol")
    #expect(pl.text == "Zażółć gęślą" && pl.source == .cp1250)
    let ru = SubtitleCharset.decode(Data(russian), language: "ru")
    #expect(ru.text == "Привет" && ru.source == .cp1251)
    let el = SubtitleCharset.decode(Data(greek), language: "el")
    #expect(el.text == "Γειά" && el.source == .cp1253)
}

@Test func otherLanguagesAndUTF8AreUntouchedByTheLanguage() {
    let german: [UInt8] = [0x47, 0x72, 0xFC, 0xDF, 0x65]
    for lang in ["de", "en", nil, "xx"] {
        let d = SubtitleCharset.decode(Data(german), language: lang)
        #expect(d.text == "Grüße" && d.source == .cp1252)
    }
    #expect(SubtitleCharset.decode(Data("Привет".utf8), language: "ru").source == .utf8)
}

@Test func undefinedBytesDoNotDropALegacyFile() {
    // 0x98 is not assigned in CP1251, 0x81 not in CP1250: the rest of the text must survive.
    #expect(SubtitleCharset.decode(Data([0xCF, 0x98, 0xF0]), language: "ru").text.contains("П"))
    #expect(SubtitleCharset.decode(Data([0x81, 0xB9]), language: "pl").text.contains("ą"))
}

// MARK: Start audio per file (no second load at the next start)

@Test func startAudioIsRememberedPerFile() {
    var b = TrackMemoryBook()
    #expect(b.startAudio(file: "tt1|a.mkv") == nil)
    let added = b.rememberStartAudio(2, file: "tt1|a.mkv")
    #expect(added)
    #expect(b.startAudio(file: "tt1|a.mkv") == 2)
    #expect(b.startAudio(file: "tt1|b.mkv") == nil)
    let again = b.rememberStartAudio(2, file: "tt1|a.mkv")
    #expect(!again)
    b.rememberStartAudio(3, file: "tt1|a.mkv")
    #expect(b.startAudio(file: "tt1|a.mkv") == 3)
}

@Test func startAudioListIsBounded() {
    var b = TrackMemoryBook()
    for i in 0..<(TrackMemoryBook.startAudioLimit + 5) { b.rememberStartAudio(1, file: "f\(i)") }
    #expect(b.startAudio(file: "f4") == nil)
    #expect(b.startAudio(file: "f5") == 1)
}

@Test func startAudioFileKeyNeedsARealFileName() {
    #expect(TrackMemoryBook.startAudioKey(id: "tt1", file: "Film.2024.mkv") == "tt1|Film.2024.mkv")
    #expect(TrackMemoryBook.startAudioKey(id: "tt1", file: nil) == nil)
    #expect(TrackMemoryBook.startAudioKey(id: "tt1", file: "") == nil)
}

@Test func bookWithoutStartAudioStillLoads() throws {
    let old = try JSONDecoder().decode(TrackMemoryBook.self, from: Data(#"{"entries":{"tt1":{"audioLanguage":"de"}}}"#.utf8))
    #expect(old.memory(for: "tt1")?.audioLanguage == "de")
    #expect(old.startAudio(file: "x") == nil)
    var b = old
    b.rememberStartAudio(4, file: "x")
    #expect(try JSONDecoder().decode(TrackMemoryBook.self, from: JSONEncoder().encode(b)) == b)
}
