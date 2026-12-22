import Foundation

/// What the TV presents, by the engine's `VideoFormat` names ("sdr", "hdr10", "hdr10Plus", "hlg", "dolbyVision").
///
/// The engine reads the TV while it still switches to HDR, publishes "sdr" and corrects that half a second later.
/// An audio switch right after the start (Dolby Vision profile 7 with TrueHD) rebuilds the playback item, which
/// cancels the correction for the rest of the film (AetherEngine 7.71.2). This rule repeats the engine's own proof:
/// a TV in SDR refuses an HDR master playlist before the item is playable, so an item that plays an HDR picture from
/// the engine's master shows that the TV presents HDR. A refused master is replaced by the media playlist.
public struct PresentedFormat: Equatable, Sendable {
    /// Transfer function of the picture that plays. `other` (SDR) proves nothing: every TV takes that master.
    public enum Transfer: Equatable, Sendable {
        case pq, hlg, other

        /// From the transfer function names of the item's video formats (Core Media values). nil = no video format
        /// listed yet: an HLS item can be playable before its video track shows up, so ask again.
        public static func of(transferNames: [String?]) -> Transfer? {
            if transferNames.contains("SMPTE_ST_2084_PQ") { return .pq }
            if transferNames.contains("ITU_R_2100_HLG") { return .hlg }
            return transferNames.isEmpty ? nil : .other
        }
    }

    /// How long a playable item has to stay in place before it counts as accepted (same as the engine).
    public static let settleSeconds = 0.5
    /// How often the picture is asked for before giving up, `settleSeconds` apart (10 s).
    public static let formatAttempts = 20

    private struct Proof: Equatable, Sendable {
        var transfer: Transfer
        /// The master without Dolby Vision, which the engine serves when the full one does not start.
        var reduced: Bool
    }

    private var proof: Proof?

    public init() {}

    /// The engine's own master playlist (local server), full or reduced to HDR10.
    public static func isMaster(_ url: URL?) -> Bool {
        guard let url, url.host == "127.0.0.1" else { return false }
        return url.lastPathComponent == "master.m3u8" || url.lastPathComponent == "master_hdr.m3u8"
    }

    /// A new file is loading.
    public mutating func reset() { proof = nil }

    /// The player got another item. The proof is about the TV, so it outlives the swap of an audio switch;
    /// only an item that is no master (refused, or another kind of playback) withdraws it.
    public mutating func itemChanged(url: URL?) {
        if url != nil, !Self.isMaster(url) { proof = nil }
    }

    /// The item at `url` became playable and stayed for `settleSeconds`.
    public mutating func accepted(url: URL?, transfer: Transfer) {
        guard let url, Self.isMaster(url), transfer != .other else { return }
        proof = Proof(transfer: transfer, reduced: url.lastPathComponent == "master_hdr.m3u8")
    }

    /// `engine`: the engine's answer, kept whenever it says HDR. `source`: format of the file.
    /// `dolbyVision`: the display supports Dolby Vision.
    public func name(engine: String, source: String?, dolbyVision: Bool) -> String {
        guard !SubtitleStyle.isHDR(formatName: engine), let source, SubtitleStyle.isHDR(formatName: source),
              let proof else { return engine }
        guard source == "dolbyVision" else { return source }
        if dolbyVision, !proof.reduced { return source }
        return proof.transfer == .hlg ? "hlg" : "hdr10"
    }
}
