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
    var s = DetailStages(id: .known("tt1"), isSeries: false)
    s.baseSettled = true
    s.localizedSettled = true
    #expect(!s.imagesSettled(preferAddonImages: true, hasAddon: true))
    s.addonSettled = true
    #expect(s.imagesSettled(preferAddonImages: true, hasAddon: true))

    // Without the addon preference, or without an addon: base or localized meta is enough.
    var t = DetailStages(id: .known("tt1"), isSeries: false)
    #expect(!t.imagesSettled(preferAddonImages: false, hasAddon: true))
    #expect(!t.imagesSettled(preferAddonImages: true, hasAddon: false))
    t.localizedSettled = true
    #expect(t.imagesSettled(preferAddonImages: false, hasAddon: true))
    #expect(t.imagesSettled(preferAddonImages: true, hasAddon: false))
    t.localizedSettled = false
    t.baseSettled = true
    #expect(t.imagesSettled(preferAddonImages: false, hasAddon: true))
    #expect(t.imagesSettled(preferAddonImages: true, hasAddon: false))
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
