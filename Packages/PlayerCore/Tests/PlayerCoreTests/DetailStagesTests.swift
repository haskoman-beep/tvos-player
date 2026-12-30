import Foundation
import Testing
@testable import PlayerCore

// Wave 3 task 2 (DET-01/02/03): the loading stages of the detail page as pure rules.

@Test func moviePlayReadyAtOnceForIMDbTiles() {
    let s = DetailStages(id: .known("tt1"), isSeries: false)
    #expect(s.moviePlay == .ready)
    #expect(s.usable)
    #expect(!s.complete)
}

@Test func moviePlayWaitsForIDButStaysFocusable() {
    // W3-3: the button stays focusable; a press is remembered until the ID comes.
    let pending = DetailStages(id: .pending, isSeries: false)
    #expect(pending.moviePlay == .waitingForID)
    #expect(!pending.usable)
    #expect(!pending.needsQuietTarget)

    let missing = DetailStages(id: .missing, isSeries: false)
    #expect(missing.moviePlay == .none)
    #expect(missing.usable)
}

@Test func seriesUsableOnlyWithEpisodes() {
    var s = DetailStages(id: .known("tt1"), isSeries: true)
    #expect(s.moviePlay == .none)
    #expect(!s.showsEpisodes)
    #expect(!s.usable)
    #expect(s.needsQuietTarget)

    s.baseSettled = true
    #expect(s.showsEpisodes)
    #expect(s.usable)
    #expect(!s.needsQuietTarget)
}

@Test func unknownTypeWaitsForBase() {
    let s = DetailStages(id: .known("tt1"), isSeries: nil)
    #expect(s.moviePlay == .none)
    #expect(s.needsQuietTarget)
    #expect(!s.usable)
}

@Test func completeIgnoresAddonAndNeedsRatings() {
    var s = DetailStages(id: .known("tt1"), isSeries: false)
    s.baseSettled = true
    s.localizedSettled = true
    s.ratingsSettled = true
    #expect(s.complete)
    #expect(s.showsExtras)

    s.ratingsSettled = false
    #expect(!s.complete)

    // A pending ID is never complete.
    var p = DetailStages(id: .pending, isSeries: false)
    p.baseSettled = true; p.localizedSettled = true; p.ratingsSettled = true
    #expect(!p.complete)
    #expect(!p.showsExtras)
}

@Test func imagesHeldWhileAddonOpen() {
    // Fix round 1: Cinemeta and TMDB must both settle (TMDB's logo wins the merge), plus the addon when preferred.
    var s = DetailStages(id: .known("tt1"), isSeries: false)
    s.baseSettled = true
    s.localizedSettled = true
    #expect(!s.imagesSettled(preferAddonImages: true, hasAddon: true))
    s.addonSettled = true
    #expect(s.imagesSettled(preferAddonImages: true, hasAddon: true))

    // Without the addon preference, or without an addon: Cinemeta and TMDB, neither alone.
    var t = DetailStages(id: .known("tt1"), isSeries: false)
    #expect(!t.imagesSettled(preferAddonImages: false, hasAddon: true))
    #expect(!t.imagesSettled(preferAddonImages: true, hasAddon: false))
    t.localizedSettled = true
    #expect(!t.imagesSettled(preferAddonImages: false, hasAddon: true))
    #expect(!t.imagesSettled(preferAddonImages: true, hasAddon: false))
    t.localizedSettled = false
    t.baseSettled = true
    #expect(!t.imagesSettled(preferAddonImages: false, hasAddon: true))
    #expect(!t.imagesSettled(preferAddonImages: true, hasAddon: false))
    t.localizedSettled = true
    #expect(t.imagesSettled(preferAddonImages: false, hasAddon: true))
    #expect(t.imagesSettled(preferAddonImages: true, hasAddon: false))
}

@Test func imagesWaitForCinemetaEvenWhenTheAddonSettled() {
    var s = DetailStages(id: .known("tt1"), isSeries: false)
    s.addonSettled = true
    s.localizedSettled = true
    #expect(!s.imagesSettled(preferAddonImages: true, hasAddon: true))
    s.baseSettled = true
    #expect(s.imagesSettled(preferAddonImages: true, hasAddon: true))
}

@Test func unknownTypeResolvesWhenBaseSettles() throws {
    // No meta (Cinemeta failed): a movie, ready to play.
    var m = DetailStages(id: .known("tt1"), isSeries: nil)
    m.settleBase(meta: nil, catalogType: "other")
    #expect(m.baseSettled)
    #expect(m.isSeries == false)
    #expect(m.moviePlay == .ready)
    #expect(m.usable)
    #expect(!m.needsQuietTarget)

    // Meta with more than one video: a series with its episodes.
    let json = #"{"id":"tt0000001","type":"other","name":"X","videos":[{"id":"tt0000001:1:1"},{"id":"tt0000001:1:2"}]}"#
    let meta = try JSONDecoder().decode(MetaDetail.self, from: Data(json.utf8))
    var s = DetailStages(id: .known("tt1"), isSeries: nil)
    s.settleBase(meta: meta, catalogType: "other")
    #expect(s.isSeries == true)
    #expect(s.showsEpisodes)
    #expect(s.usable)

    // The catalog type decides on its own; a fixed type is never overwritten.
    var c = DetailStages(id: .known("tt1"), isSeries: nil)
    c.settleBase(meta: nil, catalogType: "series")
    #expect(c.isSeries == true)
    var f = DetailStages(id: .known("tt1"), isSeries: false)
    f.settleBase(meta: meta, catalogType: "series")
    #expect(f.isSeries == false)
}

@Test func missingIDNeedsOnlyTheBase() {
    // A series without an IMDb ID: nothing to wait for, no quiet target.
    var s = DetailStages(id: .missing, isSeries: true)
    #expect(s.usable)
    #expect(!s.needsQuietTarget)
    // TMDB and ratings are never fetched without the ID: complete once the base meta settled.
    #expect(!s.complete)
    s.baseSettled = true
    #expect(s.complete)
}

private func meta(_ img: String, rating: String?) throws -> MetaDetail {
    var json = #"{"id":"tt0000001","type":"movie","name":"X","poster":"https://example.invalid/\#(img)/p.jpg","#
        + #""background":"https://example.invalid/\#(img)/b.jpg","logo":"https://example.invalid/\#(img)/l.png""#
    if let rating { json += #","imdbRating":"\#(rating)""# }
    json += "}"
    return try JSONDecoder().decode(MetaDetail.self, from: Data(json.utf8))
}

@Test func lateAddonKeepsImages() throws {
    // W3-2: an addon answer after 3 s swaps no images on the open page, only the rating comes over.
    let current = try meta("a", rating: nil)
    let addon = try meta("b", rating: "7.1")
    let merged = DetailStages.lateAddon(current, addon: addon)
    #expect(merged.poster == current.poster)
    #expect(merged.background == current.background)
    #expect(merged.logo == current.logo)
    #expect(merged.imdbRating == "7.1")
    // An addon without a rating keeps the current one.
    let rated = try meta("a", rating: "6.0")
    #expect(DetailStages.lateAddon(rated, addon: try meta("b", rating: nil)).imdbRating == "6.0")
}

@Test func missingIDSettlesImagesWithoutTMDB() {
    // Fix round 2: without an ID TMDB is never fetched, so the base meta settles the images.
    var s = DetailStages(id: .missing, isSeries: false)
    #expect(!s.imagesSettled(preferAddonImages: false, hasAddon: false))
    s.baseSettled = true
    #expect(s.imagesSettled(preferAddonImages: false, hasAddon: false))
    #expect(s.imagesSettled(preferAddonImages: true, hasAddon: false))
    // Preferred addon images still wait for the addon.
    #expect(!s.imagesSettled(preferAddonImages: true, hasAddon: true))
    s.addonSettled = true
    #expect(s.imagesSettled(preferAddonImages: true, hasAddon: true))
}

// MARK: No episodes: failed, still loading or none

@Test func failedEpisodeRequestIsNotAnEmptySeries() {
    var s = DetailStages(id: .known("tt1"), isSeries: true)
    s.settleBase(meta: nil, catalogType: "series", failed: true)
    #expect(s.showsEpisodes)
    #expect(s.episodeGap == .loading)      // the metadata addon may still bring them
    s.addonSettled = true
    #expect(s.episodeGap == .failed)
}

@Test func answeredSeriesWithoutEpisodesIsEmpty() {
    var s = DetailStages(id: .known("tt1"), isSeries: true)
    s.settleBase(meta: nil, catalogType: "series")
    s.addonSettled = true
    #expect(s.episodeGap == .empty)
}

@Test func retryAsksAgainWithoutTakingTheEpisodeAreaAway() {
    var s = DetailStages(id: .known("tt1"), isSeries: true)
    s.settleBase(meta: nil, catalogType: "series", failed: true)
    s.addonSettled = true
    s.retryEpisodes()
    #expect(s.showsEpisodes && s.episodeGap == .loading)
}
