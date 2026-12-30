import Testing
@testable import PlayerCore

@Test func stageMotionFollowsTheOption() {
    #expect(StageMotion.of(.standard, reduceMotion: false) == .standard)
    let quiet = StageMotion.of(.dezent, reduceMotion: false)
    #expect(quiet.focusIn < 0.19 && quiet.focusIn > quiet.focusOut && quiet.hero < 0.52)
    #expect(quiet.press == 0.085)
    #expect(StageMotion.of(.aus, reduceMotion: false) == .off)
    #expect(StageMotion.of(.standard, reduceMotion: true) == .off)
    // The source prefetch waits for the crossfade (`BackdropRest.fadeMilliseconds`).
    #expect((StageMotion.standard.hero + StageMotion.standard.heroTextDelay) * 1000 <= Double(BackdropRest.fadeMilliseconds))
}

@Test func folderGIFPlaysBehindThePageOnlyWhereTheHeroFollows() {
    var f = Folder(id: "a", title: "A", sources: [], focusGif: "https://x.test/a.gif")
    func gif(_ f: Folder, on: Bool = true, still: Bool = false, reduced: Bool = false) -> BackdropGIF? {
        BackdropGIF.of(f, playsInBackdrop: on, stillRow: still, reduceMotion: reduced)
    }
    #expect(gif(f)?.url == "https://x.test/a.gif")
    #expect(gif(f, on: false) == nil)
    #expect(gif(f, still: true) == nil)
    #expect(gif(f, reduced: true) == nil)
    f.focusVideo = "https://x.test/a.mp4"
    #expect(gif(f) == nil)
    #expect(gif(Folder(id: "b", title: "B", sources: [])) == nil)
}

@Test func fullScreenGIFStaysWithinItsMemory() {
    for (w, h, n) in [(1920, 1080, 48), (1920, 1080, 300), (1920, 1080, 10), (800, 800, 48), (500, 1000, 30), (4000, 100, 48)] {
        let long = GIFFramePlan.pixels(width: w, height: h, frameCount: n)
        let short = Double(long) * Double(min(w, h)) / Double(max(w, h))
        #expect(Double(long) * short * 4 * Double(min(n, 48)) <= Double(GIFFramePlan.backdropBytes) * 1.001)
        #expect(long <= 1280)
    }
    #expect(GIFFramePlan.pixels(width: 1920, height: 1080, frameCount: 10) == 1280)
    #expect((560...620).contains(GIFFramePlan.pixels(width: 1920, height: 1080, frameCount: 48)))
    #expect(GIFFramePlan.pixels(width: 0, height: 0, frameCount: 0) == 520)
}
