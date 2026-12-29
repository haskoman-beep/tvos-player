import Testing
@testable import PlayerCore

private func folder(_ id: String = "f", cover: String? = "http://x/c.jpg", backdrop: String? = nil, hide: Bool? = nil,
                    gif: String? = nil, video: String? = nil) -> Folder {
    Folder(id: id, title: "Studio", coverImage: cover, logo: "http://x/l.png", backdrop: backdrop, sources: [],
           hideTitle: hide, focusGif: gif, focusVideo: video)
}

private func collection(_ f: [Folder]) -> MediaCollection { MediaCollection(id: "c", title: "Studios", folders: f) }

/// A focused tile with a picture stands alone in the hero: no name and no logo above the row.
@Test func heroHasNoLetteringForATileWithAPicture() {
    #expect(folder().heroLettering == nil)
    #expect(folder(cover: nil, backdrop: "http://x/b.jpg").heroLettering == nil)
    #expect(folder(cover: nil).heroLettering == "Studio")
}

/// A name asked for by the import stays on still pictures, but never in a row whose tiles play something.
@Test func tileTitleGoesWhereTheRowPlaysAnimations() {
    let still = folder("a", hide: false)
    #expect(collection([still]).showsTitle(over: still))
    #expect(!collection([still, folder("b", gif: "http://x/a.gif")]).showsTitle(over: still))
    #expect(!collection([still, folder("b", video: "https://x/a.mp4")]).showsTitle(over: still))
    #expect(!collection([folder("a")]).showsTitle(over: folder("a")))
}

/// Without a cover the title is all a tile has.
@Test func tileWithoutACoverKeepsItsTitle() {
    let bare = folder("a", cover: nil)
    #expect(collection([bare, folder("b", gif: "http://x/a.gif")]).showsTitle(over: bare))
}

/// The tile picture carries the studio's lettering: blown up behind the row it would stand there a second time.
@Test func heroShowsOnlyASceneOfItsOwnNeverTheTilePicture() {
    #expect(folder().heroScene == nil)
    #expect(folder(backdrop: "http://x/c.jpg").heroScene == nil)
    #expect(folder(backdrop: "http://x/b.jpg").heroScene == "http://x/b.jpg")
}
