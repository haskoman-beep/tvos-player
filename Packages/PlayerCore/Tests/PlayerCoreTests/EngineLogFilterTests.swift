import Foundation
import Testing
@testable import PlayerCore

// Engine log filter: normal rule, and the 20 s window after a seek began.

private let seekBegan = "[AetherEngine] seek#1 programmatic began target=920.13 from=263.44"
private let demuxQuiet = "[AVIOReader] pump conn gen=21 range=3098214400- opened"
private let sessionQuiet = "[HLSVideoEngine] seg179: march-rate wait branch=b"

@Test func engineLogNormalRule() {
    let f = EngineLogFilter()
    // Lifecycle, audio bridge, muxer pass.
    #expect(f.verdict(line: "[AetherEngine] session started", category: "engine", now: 0) == .pass)
    #expect(f.verdict(line: "[AudioBridge] primed", category: "audio.bridge", now: 0) == .pass)
    #expect(f.verdict(line: "[HLSSegmentProducer] init segment", category: "muxer", now: 0) == .pass)
    // Noisy engine lines drop unless they report a failure.
    #expect(f.verdict(line: "[NativeAVPlayerHost] #1 accessLog uri=- bytes=5", category: "engine", now: 0) == .drop)
    #expect(f.verdict(line: "[AetherEngine] memprobe 300 MB", category: "engine", now: 0) == .drop)
    #expect(f.verdict(line: "[AetherEngine] cpuprobe failed", category: "engine", now: 0) == .pass)
    // Session and demux: only failures and restarts, and no `restarted=false`.
    #expect(f.verdict(line: demuxQuiet, category: "demux", now: 0) == .drop)
    #expect(f.verdict(line: sessionQuiet, category: "session", now: 0) == .drop)
    #expect(f.verdict(line: "[AVIOReader] pump conn gen=9 ended with error: cancelled", category: "demux", now: 0) == .pass)
    #expect(f.verdict(line: "[HLSVideoEngine] producer restarted at idx=179", category: "session", now: 0) == .pass)
    #expect(f.verdict(line: "[HLSVideoEngine] budget check restarted=false", category: "session", now: 0) == .drop)
    // Other categories drop, Dolby Vision profile 7 passes from anywhere.
    #expect(f.verdict(line: "[HLSLocalServer] GET seg179 error", category: "hls.server", now: 0) == .drop)
    #expect(f.verdict(line: "[x] DV P7 converted to 8.1", category: "sw.playback", now: 0) == .pass)
    #expect(f.verdict(line: "[FELCurves] loaded", category: "ffmpeg", now: 0) == .pass)
}

@Test func engineLogSeekOpensWindow() {
    let f = EngineLogFilter()
    #expect(f.verdict(line: seekBegan, category: "engine", now: 100) == .pass)
    #expect(f.verdict(line: demuxQuiet, category: "demux", now: 100.5) == .pass)
    #expect(f.verdict(line: sessionQuiet, category: "session", now: 110) == .pass)
    #expect(f.verdict(line: "[HLSVideoEngine] budget check restarted=false", category: "session", now: 110) == .pass)
    #expect(f.verdict(line: "[NativeAVPlayerHost] #1 accessLog uri=- bytes=5", category: "engine", now: 119.9) == .pass)
    // Still closed inside the window: the other noisy engine lines and the other categories.
    #expect(f.verdict(line: "[AetherEngine] memprobe 300 MB", category: "engine", now: 101) == .drop)
    #expect(f.verdict(line: "[AetherEngine] ledger 12 entries", category: "engine", now: 101) == .drop)
    #expect(f.verdict(line: "[HLSLocalServer] GET seg179", category: "hls.server", now: 101) == .drop)
    // The window ends after 20 s.
    #expect(f.verdict(line: demuxQuiet, category: "demux", now: 120) == .drop)
    #expect(f.verdict(line: sessionQuiet, category: "session", now: 121) == .drop)
}

@Test func engineLogOnlySeekBeginOpens() {
    let f = EngineLogFilter()
    // The end of a seek, and a "began" line of another category, open nothing.
    #expect(f.verdict(line: "[AetherEngine] seek#1 programmatic landed target=920.13", category: "engine", now: 0) == .pass)
    #expect(f.verdict(line: demuxQuiet, category: "demux", now: 1) == .drop)
    #expect(f.verdict(line: "[x] seek#1 began", category: "scrub", now: 2) == .drop)
    #expect(f.verdict(line: demuxQuiet, category: "demux", now: 3) == .drop)
}

@Test func engineLogSecondSeekRestartsWindow() {
    let f = EngineLogFilter()
    _ = f.verdict(line: seekBegan, category: "engine", now: 0)
    _ = f.verdict(line: "[AetherEngine] seek#2 user began target=30.00", category: "engine", now: 15)
    #expect(f.verdict(line: demuxQuiet, category: "demux", now: 34.9) == .pass)
    #expect(f.verdict(line: demuxQuiet, category: "demux", now: 35) == .drop)
}

@Test func engineLogWindowLineLimit() {
    let f = EngineLogFilter()
    _ = f.verdict(line: seekBegan, category: "engine", now: 0)
    let limit = EngineLogFilter.windowLineLimit
    for _ in 0..<(limit - 1) {
        #expect(f.verdict(line: demuxQuiet, category: "demux", now: 1) == .pass)
    }
    // Lines of the normal rule do not count against the limit.
    #expect(f.verdict(line: "[AVIOReader] read error", category: "demux", now: 1) == .pass)
    #expect(f.verdict(line: demuxQuiet, category: "demux", now: 1) == .passAtLimit)
    #expect(f.verdict(line: demuxQuiet, category: "demux", now: 1) == .drop)
    #expect(f.verdict(line: "[AVIOReader] read error", category: "demux", now: 1) == .pass)
    // A new seek gives a new budget.
    _ = f.verdict(line: seekBegan, category: "engine", now: 5)
    #expect(f.verdict(line: demuxQuiet, category: "demux", now: 6) == .pass)
    #expect(EngineLogFilter.limitNote.contains("\(limit)"))
}

@Test func engineLogThreadSafe() async {
    let f = EngineLogFilter()
    _ = f.verdict(line: seekBegan, category: "engine", now: 0)
    let passed = await withTaskGroup(of: Int.self) { group in
        for _ in 0..<8 {
            group.addTask {
                (0..<500).reduce(0) { n, _ in
                    f.verdict(line: demuxQuiet, category: "demux", now: 1) == .drop ? n : n + 1
                }
            }
        }
        return await group.reduce(0, +)
    }
    #expect(passed == EngineLogFilter.windowLineLimit)
}
