import Foundation
import Testing
@testable import PlayerCore

@Suite struct PresentedFormatTests {
    static let master = URL(string: "http://127.0.0.1:49356/token/master.m3u8")
    static let reduced = URL(string: "http://127.0.0.1:49356/token/master_hdr.m3u8")
    static let media = URL(string: "http://127.0.0.1:49356/token/media.m3u8")

    /// A proof as it stands after the TV took the item at `url`.
    static func taken(_ url: URL?, _ transfer: PresentedFormat.Transfer) -> PresentedFormat {
        var f = PresentedFormat()
        f.itemChanged(url: url)
        f.accepted(url: url, transfer: transfer)
        return f
    }

    @Test func profile7AfterAudioSwitchCountsAsDolbyVision() {
        // Device log 22 Dec 2026: load reads "sdr" mid-switch, the audio switch swaps the item, no correction follows.
        var f = PresentedFormat()
        f.itemChanged(url: Self.master)
        f.itemChanged(url: Self.master)
        #expect(f.name(engine: "sdr", source: "dolbyVision", dolbyVision: true) == "sdr")
        f.accepted(url: Self.master, transfer: .pq)
        #expect(f.name(engine: "sdr", source: "dolbyVision", dolbyVision: true) == "dolbyVision")
    }

    @Test func anEngineAnswerOfHDRStays() {
        #expect(PresentedFormat().name(engine: "hdr10Plus", source: "dolbyVision", dolbyVision: false) == "hdr10Plus")
        #expect(Self.taken(Self.master, .pq).name(engine: "hdr10", source: "dolbyVision", dolbyVision: true) == "hdr10")
    }

    @Test func anSDRFileStaysSDR() {
        #expect(Self.taken(Self.master, .pq).name(engine: "sdr", source: "sdr", dolbyVision: true) == "sdr")
        #expect(Self.taken(Self.master, .pq).name(engine: "sdr", source: nil, dolbyVision: true) == "sdr")
    }

    @Test func anSDRPictureProvesNothing() {
        // Dolby Vision over an SDR base gets a master on an SDR TV too.
        #expect(Self.taken(Self.master, .other).name(engine: "sdr", source: "dolbyVision", dolbyVision: true) == "sdr")
    }

    @Test func withoutDolbyVisionTheBaseCounts() {
        #expect(Self.taken(Self.master, .pq).name(engine: "sdr", source: "dolbyVision", dolbyVision: false) == "hdr10")
        #expect(Self.taken(Self.master, .hlg).name(engine: "sdr", source: "dolbyVision", dolbyVision: false) == "hlg")
        #expect(Self.taken(Self.reduced, .pq).name(engine: "sdr", source: "dolbyVision", dolbyVision: true) == "hdr10")
    }

    @Test func plainHDRKeepsItsName() {
        #expect(Self.taken(Self.master, .pq).name(engine: "sdr", source: "hdr10", dolbyVision: true) == "hdr10")
        #expect(Self.taken(Self.master, .pq).name(engine: "sdr", source: "hdr10Plus", dolbyVision: true) == "hdr10Plus")
        #expect(Self.taken(Self.master, .hlg).name(engine: "sdr", source: "hlg", dolbyVision: true) == "hlg")
    }

    @Test func aRefusedMasterWithdrawsTheProof() {
        var f = Self.taken(Self.master, .pq)
        f.itemChanged(url: Self.media)
        #expect(f.name(engine: "sdr", source: "dolbyVision", dolbyVision: true) == "sdr")
        f.accepted(url: Self.media, transfer: .pq)
        #expect(f.name(engine: "sdr", source: "dolbyVision", dolbyVision: true) == "sdr")
    }

    @Test func theProofSurvivesTheNextItemSwapButNotANewFile() {
        var f = Self.taken(Self.master, .pq)
        f.itemChanged(url: nil)
        f.itemChanged(url: Self.master)
        #expect(f.name(engine: "sdr", source: "dolbyVision", dolbyVision: true) == "dolbyVision")
        f.reset()
        #expect(f.name(engine: "sdr", source: "dolbyVision", dolbyVision: true) == "sdr")
    }

    @Test func aPictureNotListedYetIsUnknownNotSDR() {
        #expect(PresentedFormat.Transfer.of(transferNames: []) == nil)
        #expect(PresentedFormat.Transfer.of(transferNames: [nil]) == .other)
        #expect(PresentedFormat.Transfer.of(transferNames: ["ITU_R_709_2"]) == .other)
        #expect(PresentedFormat.Transfer.of(transferNames: ["SMPTE_ST_2084_PQ"]) == .pq)
        #expect(PresentedFormat.Transfer.of(transferNames: [nil, "ITU_R_2100_HLG"]) == .hlg)
    }

    @Test func onlyTheEnginesOwnServerCounts() {
        #expect(PresentedFormat.isMaster(Self.master))
        #expect(PresentedFormat.isMaster(Self.reduced))
        #expect(!PresentedFormat.isMaster(Self.media))
        #expect(!PresentedFormat.isMaster(URL(string: "https://example.com/master.m3u8")))
        #expect(!PresentedFormat.isMaster(nil))
    }
}
