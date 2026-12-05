import Foundation
import Testing
@testable import PlayerCore

// Wave 0: memory line of the remote log (`speicher: RAM … · frei … · Spitze …`).

private let mb: UInt64 = 1_048_576

@Test func memoryLineNormal() {
    #expect(MemoryLine.category == "speicher")
    #expect(MemoryLine.interval == 60)
    // Rounded down: a few bytes more stay in the same MB.
    let line = MemoryLine.text(footprintBytes: 312 * mb + 500, availableBytes: 1780 * mb + mb - 1, peakBytes: 340 * mb)
    #expect(line == "RAM 312 MB · frei 1780 MB · Spitze 340 MB")
}

@Test func memoryLineUnknownValues() {
    #expect(MemoryLine.text(footprintBytes: nil, availableBytes: 1780 * mb, peakBytes: 340 * mb)
            == "RAM ? · frei 1780 MB · Spitze 340 MB")
    #expect(MemoryLine.text(footprintBytes: 312 * mb, availableBytes: 0, peakBytes: 340 * mb)
            == "RAM 312 MB · frei unbekannt · Spitze 340 MB")
    #expect(MemoryLine.text(footprintBytes: 312 * mb, availableBytes: 1780 * mb, peakBytes: nil)
            == "RAM 312 MB · frei 1780 MB")
    #expect(MemoryLine.text(footprintBytes: nil, availableBytes: 0, peakBytes: nil) == "RAM ? · frei unbekannt")
}

@Test func memoryLineWithReason() {
    #expect(MemoryLine.text(footprintBytes: 312 * mb, availableBytes: 1780 * mb, peakBytes: 340 * mb,
                            reason: "Speicherwarnung")
            == "RAM 312 MB · frei 1780 MB · Spitze 340 MB (Speicherwarnung)")
}

@Test func memoryLineSurvivesRedaction() {
    let lines = [
        MemoryLine.text(footprintBytes: 312 * mb, availableBytes: 1780 * mb, peakBytes: 340 * mb),
        MemoryLine.text(footprintBytes: nil, availableBytes: 0, peakBytes: nil, reason: "Hintergrund"),
        MemoryLine.text(footprintBytes: 312 * mb, availableBytes: 1780 * mb, peakBytes: 340 * mb, reason: "Speicherwarnung"),
    ]
    for line in lines { #expect(LogRedact.text(line) == line) }
}
