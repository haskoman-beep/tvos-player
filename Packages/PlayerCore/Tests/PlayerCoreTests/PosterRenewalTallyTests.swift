import Foundation
import Testing
@testable import PlayerCore

// Final review F3: one `poster` line per 30 s window of background poster renewals.

@Test func renewalTallyCountsNewSameAndNoAnswer() {
    var t = PosterRenewalTally()
    #expect(t.take() == nil)
    let old = "https://example.invalid/p/1.jpg"
    t.record(previous: old, renewed: "https://example.invalid/p/2.jpg")   // neu
    t.record(previous: old, renewed: old)                                  // gleich
    t.record(previous: nil, renewed: old)                                  // no stale address known: neu
    t.record(previous: old, renewed: nil)                                  // failed, cancelled or poster-less
    t.record(previous: old, renewed: "")                                   // empty address: no answer
    #expect(t.take() == "Erneuert 5 (neu 2, gleich 1, ohne Antwort 2)")
    #expect(t.take() == nil)
}
