import Testing
@testable import PlayerCore

@Test func seasonChipTellsCompleteStartedAndUntouched() {
    #expect(SeasonProgress([1, 1, 1]) == .complete)
    #expect(SeasonProgress([1, 1, 0, 0]) == .started(0.5))
    #expect(SeasonProgress([0.5, 0]) == .started(0.25))
    #expect(SeasonProgress([0, 0]) == .untouched)
    #expect(SeasonProgress([]) == .untouched)
    #expect(SeasonProgress([1, 0]).text(seen: 1, of: 2) == "1 von 2 gesehen")
    #expect(SeasonProgress([0.4, 0]).text(seen: 0, of: 2) == "angefangen")
    #expect(SeasonProgress([1]).text(seen: 1, of: 1) == "gesehen")
    #expect(SeasonProgress([0]).text(seen: 0, of: 1) == nil)
}
