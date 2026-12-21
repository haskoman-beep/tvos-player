import Testing
@testable import PlayerCore

// PLAY-07: a "not cached" clip instead of the film is recognised as soon as the source opens, before the TV switches
// its picture mode for it. Numbers from the device log of 19 December.

private let opened = "[SourceOpen] reader=02EEF6FF phase=first-data gen=1 result=data elapsed_ms=1268 budget=15.0s status=206 size=8053823"

@Test func placeholderReadsTheFileSizeFromTheEngineLine() {
    #expect(PlaceholderCheck.openedSize(engineLine: opened) == 8_053_823)
    #expect(PlaceholderCheck.openedSize(engineLine: opened.replacingOccurrences(of: "8053823", with: "-1")) == nil)
    #expect(PlaceholderCheck.openedSize(engineLine: opened.replacingOccurrences(of: "result=data", with: "result=timeout")) == nil)
    #expect(PlaceholderCheck.openedSize(engineLine: "[SourceOpen] reader=1 phase=size-probes mode=staggered budget=25.0s") == nil)
    #expect(PlaceholderCheck.openedSize(engineLine: "[AetherEngine] dispatch: codec=27 size=8053823") == nil)
}

@Test func placeholderByFileSizeOnlyWhenNoRealVideoCouldBeThatSmall() {
    func hit(_ size: Int64, _ minutes: Double?) -> Bool { PlaceholderCheck.tooSmall(size: size, expectedRuntimeMinutes: minutes) }
    #expect(hit(8_053_823, 85))
    #expect(hit(8_053_823, 22))
    #expect(!hit(47_546_675_939, 85))
    #expect(!hit(60_000_000, 22))        // a small, real episode
    #expect(!hit(8_053_823, 5))          // a short clip that is meant to be one
    #expect(!hit(8_053_823, nil))        // length unknown: decided after loading, as before
    #expect(!hit(40_000, 85))            // a playlist, not the video
    #expect(!hit(300_000_000, 600))      // the length of a whole season given for an episode
}

/// The running time comes later than the size, but still while the TV switches.
@Test func placeholderByRunningTimeWhileLoadingNeedsAKnownSize() {
    func hit(_ duration: Double, size: Int64?, _ minutes: Double?) -> Bool {
        PlaceholderCheck.tooShort(duration: duration, size: size, expectedRuntimeMinutes: minutes)
    }
    #expect(hit(120, size: 200_000_000, 85))
    #expect(!hit(5100, size: 200_000_000, 85))
    #expect(!hit(0, size: 200_000_000, 85))
    #expect(!hit(12, size: nil, 85))     // a source without a size can still be growing
    #expect(!hit(12, size: 40_000, 85))  // only the playlist was opened so far
}
