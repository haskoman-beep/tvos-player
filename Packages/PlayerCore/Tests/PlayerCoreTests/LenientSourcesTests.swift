import Foundation
import Testing
@testable import PlayerCore

// Package C: one unreadable value no longer costs the whole import, manifest or episode list; source lists expire
// after 10 minutes (decision N-18).

// MARK: Collection import

@Test func importSkipsOneUnreadableSourceAndKeepsTheRest() throws {
    let json = """
    [{"id":"c1","title":"A","folders":[{"id":"f1","title":"F","sources":[
       {"provider":"trakt","traktListId":5,"title":"ok"},
       {"provider":"trakt","traktListId":6,"title":{"de":"x"}},
       "broken"]}]},
     {"id":"c2","title":"B","folders":[{"id":"f2","title":"G","sources":[{"provider":"trakt","traktListId":7}]}]}]
    """
    let r = try NuvioImport.parse(Data(json.utf8))
    #expect(r.collections.map(\.title) == ["A", "B"])
    #expect(r.collections[0].folders[0].sources.map(\.title) == ["ok"])
    #expect(r.skippedSources == 2 && r.unreadable == ["Quelle unlesbar": 2])
}

@Test func importReadsNumbersAsText() throws {
    let json = """
    [{"id":7,"title":2024,"folders":[{"id":8,"title":1999,"sources":[
       {"provider":"addon","addonId":"a","catalogId":42,"type":"movie","title":300}]}]}]
    """
    let r = try NuvioImport.parse(Data(json.utf8))
    #expect(r.collections.first?.id == "7" && r.collections.first?.title == "2024")
    let f = try #require(r.collections.first?.folders.first)
    #expect(f.id == "8" && f.title == "1999")
    #expect(f.sources.first?.title == "300")
    #expect(f.sources.first?.kind == .addon(addonId: "a", catalogId: "42", type: "movie"))
    #expect(r.skippedSources == 0)
}

@Test func importCountsUnreadableFoldersAndCollections() throws {
    let json = """
    [5, {"title":"A","folders":["x", {"title":"F","sources":[{"provider":"trakt","traktListId":5}]}]}]
    """
    let r = try NuvioImport.parse(Data(json.utf8))
    #expect(r.collections.map(\.title) == ["A"] && r.collections[0].folders.map(\.title) == ["F"])
    #expect(r.warnings["Sammlung unlesbar"] == 1 && r.warnings["Kachel unlesbar"] == 1)
}

@Test func importWithoutAnyReadableEntryStillFails() {
    #expect(throws: (any Error).self) { try NuvioImport.parse(Data(#"{"a":1}"#.utf8)) }
    #expect(throws: (any Error).self) { try NuvioImport.parse(Data("[1,2]".utf8)) }
    #expect((try? NuvioImport.parse(Data("[]".utf8)))?.collections.isEmpty == true)
}

/// One tile per variant: a value that is there but unreadable skips the tile, so a refresh changes nothing about it.
@Test(arguments: [#""title":{"de":"F"}"#, #""title":"F","coverImageUrl":{"x":1}"#, #""title":"F","focusGifEnabled":[1]"#,
                  #""title":"F","sources":{"a":1}"#])
func importSkipsATileWithAnUnreadableValue(_ fields: String) throws {
    let r = try NuvioImport.parse(Data(#"[{"title":"A","folders":[{\#(fields)},{"title":"G","coverImageUrl":null}]}]"#.utf8))
    #expect(r.collections.first?.folders.map(\.title) == ["G"])
    #expect(r.unreadable == ["Kachel unlesbar": 1])
}

@Test func importSkipsCollectionsWithAnUnreadableTitleOrFolderList() throws {
    let r = try NuvioImport.parse(Data(#"[{"title":{"a":1},"folders":[]},{"title":"B","folders":{"a":1}},{"title":"C"}]"#.utf8))
    #expect(r.collections.map(\.title) == ["C"] && r.unreadable == ["Sammlung unlesbar": 2])
}

/// The user's own cover survives a refresh with an unreadable tile and the good refresh after it.
@Test func partialRefreshKeepsTheUsersImage() throws {
    func parse(_ cover: String) throws -> NuvioImportResult {
        try NuvioImport.parse(Data(#"[{"title":"A","folders":[{"title":"F","coverImageUrl":\#(cover)},{"title":"G"}]}]"#.utf8))
    }
    let good = try parse(#""orig.png""#), broken = try parse(#"{"x":1}"#)
    var folders = good.collections[0].folders
    var snapshot = good.media(of: good.collections, previous: nil)
    folders[0].coverImage = "mine.png"
    for r in [broken, good] {
        folders = NuvioImport.refreshFolders(folders, fresh: r.collections[0].folders, collection: "A", previous: snapshot)
        snapshot = r.media(of: r.collections, previous: snapshot)
        #expect(folders.first { $0.title == "F" }?.coverImage == "mine.png")
    }
    // A readable export without the tile forgets it, as before.
    let without = try NuvioImport.parse(Data(#"[{"title":"A","folders":[{"title":"G"}]}]"#.utf8))
    #expect(without.media(of: without.collections, previous: snapshot).keys.sorted() == ["A|G"])
}

// MARK: Manifest

/// A resource whose own lists are all unreadable falls back to the manifest's; an empty list stays an empty list.
@Test func resourceWithOnlyUnreadableListsUsesTheManifest() throws {
    func manifest(_ lists: String) throws -> AddonManifest {
        try JSONDecoder().decode(AddonManifest.self, from: Data(
            #"{"id":"x","name":"X","types":["movie"],"idPrefixes":["tt"],"resources":[{"name":"stream",\#(lists)}]}"#.utf8))
    }
    let m = try manifest(#""types":[null],"idPrefixes":[null]"#)
    #expect(m.supports("stream", type: "movie", id: "tt1") && !m.supports("stream", type: "movie", id: "kitsu:1"))
    #expect(try manifest(#""types":[]"#).resources.first?.types == [])
}

@Test func manifestKeepsReadableTypesAndPrefixes() throws {
    let json = """
    {"id":"x","name":"X","version":"1","types":["movie",null,"series"],"idPrefixes":["tt",{"a":1}],
     "resources":["stream",{"name":"meta","types":["series",{}],"idPrefixes":["tt",null]}]}
    """
    let m = try JSONDecoder().decode(AddonManifest.self, from: Data(json.utf8))
    #expect(m.types == ["movie", "series"] && m.idPrefixes == ["tt"])
    #expect(m.supports("stream", type: "movie", id: "tt1") && !m.supports("stream", type: "movie", id: "kitsu:1"))
    #expect(m.supports("meta", type: "series", id: "tt1") && !m.supports("meta", type: "movie", id: "tt1"))
    #expect(!m.supports("meta", type: "series", id: "kitsu:1"))
}

@Test func manifestWithoutPrefixesStillTakesEveryID() throws {
    let json = #"{"id":"x","name":"X","types":["movie"],"resources":["stream"],"idPrefixes":null}"#
    let m = try JSONDecoder().decode(AddonManifest.self, from: Data(json.utf8))
    #expect(m.idPrefixes == nil && m.supports("stream", type: "movie", id: "anything"))
}

// MARK: Episodes

private func series(_ name: String, _ videos: String?) throws -> MetaDetail {
    let v = videos.map { #","videos":\#($0)"# } ?? ""
    return try JSONDecoder().decode(MetaDetail.self, from: Data(#"{"id":"tt1","type":"series","name":"\#(name)"\#(v)}"#.utf8))
}

@Test func episodesOfTheAddonFillAnEmptyList() throws {
    let addon = try series("Addon", #"[{"id":"tt1:1:1","season":1,"episode":1}]"#)
    for base in [try series("Base", nil), try series("Base", "[]")] {
        let m = MetaImageChoice.merge(base: base, addon: addon, localized: nil, preferAddonImages: false)
        #expect(m?.videos?.map(\.id) == ["tt1:1:1"] && m?.name == "Base")
        #expect(DetailStages.lateAddon(base, addon: addon).videos?.count == 1)
    }
}

@Test func episodesOfTheBaseStayWhenThereAreAny() throws {
    let base = try series("Base", #"[{"id":"tt1:1:1","season":1,"episode":1},{"id":"tt1:1:2","season":1,"episode":2}]"#)
    let addon = try series("Addon", #"[{"id":"other:1:1","season":1,"episode":1}]"#)
    #expect(MetaImageChoice.merge(base: base, addon: addon, localized: nil, preferAddonImages: true)?.videos == base.videos)
    #expect(DetailStages.lateAddon(base, addon: addon).videos == base.videos)
    // Entries without season and episode are no episode list.
    let clips = try series("Addon", #"[{"id":"clip1"}]"#)
    #expect(MetaImageChoice.merge(base: try series("Base", nil), addon: clips, localized: nil, preferAddonImages: true)?.videos == nil)
}

// MARK: Source lists

@Test func sourceListsExpireAfterTenMinutes() {
    #expect(RevalidationPolicy.streams.state(age: 9 * 60) == .stale)
    #expect(RevalidationPolicy.streams.state(age: 10 * 60) == .expired)
}

/// The visible-tile prefetch may fetch a tile again as soon as its sources have expired, or its badge stays away.
@Test func visiblePrefetchRemembersATileAsLongAsItsSourcesLast() {
    #expect(VisiblePrefetchPlan.Limits().doneFor == RevalidationPolicy.streams.usableFor)
}
