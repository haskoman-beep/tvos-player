import Foundation
import Testing
@testable import PlayerCore

// DET-04: the merged metadata (Cinemeta + addon + TMDB) of a detail page, kept in memory so a second visit needs
// no network. Keyed by type, IMDb id, language and the "Addon-Bilder" setting; bound to the profile scope.

private let profileA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
private let profileB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!
private let t0 = Date(timeIntervalSince1970: 1_000_000)

private func key(_ imdb: String = "tt0000001", language: String = "de-DE", addonImages: Bool = true) -> MergedMetaCache.Key {
    MergedMetaCache.Key(type: "movie", imdb: imdb, language: language, addonImages: addonImages)
}

private func meta(_ imdb: String = "tt0000001") -> MetaDetail {
    MetaDetail(id: imdb, type: "movie", name: "Titel \(imdb)")
}

@Test func secondReadWithoutNetworkGivesTheSameMeta() {
    let clock = ScopeClock(profile: profileA)
    var cache = MergedMetaCache()
    let stored = cache.store(meta(), for: key(), from: clock.current, current: clock.current, now: t0)
    #expect(stored)
    #expect(cache.value(for: key(), in: clock.current, now: t0.addingTimeInterval(60)) == meta())
}

@Test func keyIncludesLanguageAndAddonImages() {
    let clock = ScopeClock(profile: profileA)
    var cache = MergedMetaCache()
    cache.store(meta(), for: key(), from: clock.current, current: clock.current, now: t0)
    #expect(cache.value(for: key(language: "en-US"), in: clock.current, now: t0) == nil)
    #expect(cache.value(for: key(addonImages: false), in: clock.current, now: t0) == nil)
    #expect(cache.value(for: key(), in: clock.current, now: t0) == meta())
}

@Test func entriesExpireAfterSixHours() {
    let clock = ScopeClock(profile: profileA)
    var cache = MergedMetaCache()
    cache.store(meta(), for: key(), from: clock.current, current: clock.current, now: t0)
    #expect(MergedMetaCache.lifetime == 6 * 3600)
    #expect(cache.value(for: key(), in: clock.current, now: t0.addingTimeInterval(MergedMetaCache.lifetime - 1)) == meta())
    #expect(cache.value(for: key(), in: clock.current, now: t0.addingTimeInterval(MergedMetaCache.lifetime + 1)) == nil)
}

@Test func otherScopeStartsEmpty() {
    var clock = ScopeClock(profile: profileA)
    var cache = MergedMetaCache()
    cache.store(meta(), for: key(), from: clock.current, current: clock.current, now: t0)
    clock.advance(to: profileB)
    #expect(cache.value(for: key(), in: clock.current, now: t0) == nil)
    clock.advance(to: profileA)          // back to A: a new epoch, still empty
    #expect(cache.value(for: key(), in: clock.current, now: t0) == nil)
}

@Test func staleOriginIsNotStored() {
    var clock = ScopeClock(profile: profileA)
    var cache = MergedMetaCache()
    let started = clock.current
    clock.bump()                         // language or addon set changed while the page loaded
    let stored = cache.store(meta(), for: key(), from: started, current: clock.current, now: t0)
    #expect(!stored)
    #expect(cache.value(for: key(), in: clock.current, now: t0) == nil)
}

@Test func limitDropsTheOldest() {
    let clock = ScopeClock(profile: profileA)
    var cache = MergedMetaCache()
    #expect(MergedMetaCache.limit == 100)
    for i in 1...101 {
        let id = "tt\(String(format: "%07d", i))"
        cache.store(meta(id), for: key(id), from: clock.current, current: clock.current, now: t0)
    }
    #expect(cache.value(for: key("tt0000001"), in: clock.current, now: t0) == nil)
    #expect(cache.value(for: key("tt0000002"), in: clock.current, now: t0) == meta("tt0000002"))
    #expect(cache.value(for: key("tt0000101"), in: clock.current, now: t0) == meta("tt0000101"))
}

@Test func onlyCompleteResultsAreStored() {
    #expect(!MergedMetaCache.shouldStore(base: nil, addonPending: false, textsMissing: false))
    #expect(!MergedMetaCache.shouldStore(base: meta(), addonPending: true, textsMissing: false))
    #expect(!MergedMetaCache.shouldStore(base: meta(), addonPending: false, textsMissing: true))
    #expect(MergedMetaCache.shouldStore(base: meta(), addonPending: false, textsMissing: false))
}

// Fix round 1: what happens with a finished merge (store, merge again with a late answer, wait, skip).

private func plan(addonExpected: Bool = true, addonUsed: Bool = false, fresh: MergedMetaCache.AddonEntry = .none,
                  flightPending: Bool = false, baseComplete: Bool = true, textsMissing: Bool = false) -> MergedMetaCache.Plan {
    MergedMetaCache.plan(addonExpected: addonExpected, addonUsed: addonUsed, fresh: fresh, flightPending: flightPending,
                         baseComplete: baseComplete, textsMissing: textsMissing)
}

@Test func planStoresWithoutMetadataAddon() {
    #expect(plan(addonExpected: false) == .store)
}

@Test func planStoresWhenTheAddonAnswerWasMerged() {
    #expect(plan(addonUsed: true, fresh: .answer(meta())) == .store)
}

@Test func planMergesAgainWhenTheAddonAnsweredBetweenThreeSecondsAndMergeEnd() {
    let late = MetaDetail(id: "tt0000001", type: "movie", name: "Addon")
    #expect(plan(addonUsed: false, fresh: .answer(late)) == .mergeAgain(late))
}

@Test func planWaitsForAStillPendingAddon() {
    #expect(plan(flightPending: true) == .waitForLateAnswer)
}

@Test func planSkipsAFastAddonFailure() {
    #expect(plan(fresh: .failed) == .skip)
}

@Test func planSkipsACancelledAddonRequest() {
    #expect(plan(fresh: .none, flightPending: false) == .skip)
}

@Test func planSkipsIncompleteBaseOrMissingTexts() {
    #expect(plan(addonExpected: false, baseComplete: false) == .skip)
    #expect(plan(addonExpected: false, textsMissing: true) == .skip)
    #expect(plan(fresh: .answer(meta()), baseComplete: false) == .skip)
    #expect(plan(flightPending: true, textsMissing: true) == .skip)
}

@Test func removeAllEmptiesTheCache() {
    let clock = ScopeClock(profile: profileA)
    var cache = MergedMetaCache()
    cache.store(meta(), for: key(), from: clock.current, current: clock.current, now: t0)
    cache.removeAll()                    // TMDB key added or changed: texts of the page change
    #expect(cache.value(for: key(), in: clock.current, now: t0) == nil)
}
