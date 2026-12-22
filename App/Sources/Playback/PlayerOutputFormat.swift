import AVFoundation
import Combine
import AetherFEL
import PlayerCore

/// What the TV presents, corrected where the engine's `videoFormat` stays on "sdr" (rule: PlayerCore
/// `PresentedFormat`). Used by the subtitle look (HDR brightness) and the info column („Ausgabe“).
@MainActor
final class OutputFormatTracker: ObservableObject {
    @Published private(set) var name = "sdr"

    private var rule = PresentedFormat()
    private var engineName = "sdr"
    private var sourceName = "sdr"
    private var dolbyVision = false
    private var bag: Set<AnyCancellable> = []
    private var check: Task<Void, Never>?
    private weak var item: AVPlayerItem?

    /// @Published sinks run in willSet: always take the value passed in.
    func attach(_ engine: AetherEngine) {
        engine.$videoFormat.sink { [weak self] f in
            self?.engineName = "\(f)"
            self?.update()
        }.store(in: &bag)
        engine.$sourceVideoFormat.sink { [weak self] f in
            self?.sourceName = "\(f)"
            self?.update()
        }.store(in: &bag)
        engine.$currentAVPlayerItem.sink { [weak self] item in self?.itemChanged(item) }.store(in: &bag)
    }

    /// A new file starts loading. `assertsDolbyVision`: the user's setting that the TV supports Dolby Vision (the engine
    /// gets it too). The display is asked here only: in the background tvOS answers "no" to everything.
    func reset(assertsDolbyVision: Bool) {
        dolbyVision = assertsDolbyVision || AetherEngine.displayCapabilities.supportsDolbyVision
        check?.cancel()
        check = nil
        item = nil
        rule.reset()
        update()
    }

    private func itemChanged(_ new: AVPlayerItem?) {
        guard new !== item || new == nil else { return }
        check?.cancel()
        check = nil
        item = new
        let url = (new?.asset as? AVURLAsset)?.url
        rule.itemChanged(url: url)
        update()
        guard let new, PresentedFormat.isMaster(url) else { return }
        check = Task { [weak self, weak new] in
            while new?.status == .unknown {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
            }
            for _ in 0..<PresentedFormat.formatAttempts {
                try? await Task.sleep(for: .seconds(PresentedFormat.settleSeconds))
                guard !Task.isCancelled, let new, new.status == .readyToPlay else { return }
                let transfer = await Self.transfer(of: new)
                guard !Task.isCancelled, let self, self.item === new, new.status == .readyToPlay else { return }
                guard let transfer else { continue }
                self.rule.accepted(url: url, transfer: transfer)
                self.update()
                return
            }
            RemoteLog.info("bild", "Ausgabe unklar: Bildformat der Wiedergabe nicht lesbar")
        }
    }

    private func update() {
        let now = rule.name(engine: engineName, source: sourceName, dolbyVision: dolbyVision)
        guard now != name else { return }
        name = now
        if now != engineName { RemoteLog.info("bild", "Ausgabe \(now) (Engine meldet \(engineName), HDR-Strom angenommen)") }
    }

    /// Transfer function of the picture the item plays; nil = not listed yet.
    private static func transfer(of item: AVPlayerItem) async -> PresentedFormat.Transfer? {
        var names: [String?] = []
        for track in item.tracks {
            guard let asset = track.assetTrack, asset.mediaType == .video,
                  let formats = try? await asset.load(.formatDescriptions) else { continue }
            names += formats.map {
                CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            }
        }
        return PresentedFormat.Transfer.of(transferNames: names)
    }
}
