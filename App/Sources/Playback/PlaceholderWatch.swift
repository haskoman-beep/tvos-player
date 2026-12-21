import AetherFEL
import Combine
import Foundation
import PlayerCore

/// PLAY-07: recognises a placeholder clip while the engine still opens it: by the file size before the TV switches its
/// picture mode, by the running time during the switch. What is not recognised here is decided after loading.
extension AetherBackend {
    /// The backend whose load is being watched; the engine's log lines do not say which engine wrote them.
    private static weak var watching: AetherBackend?

    /// Watches the next load. `found` is called at most once, on the main actor, with a text for the log.
    func watchForPlaceholder(_ id: UUID, runtimeMinutes: Double?, usualMinutes: Double?, _ found: @escaping @MainActor (String) -> Void) {
        placeholderWatch = PlaceholderWatch(id: id, runtimeMinutes: runtimeMinutes, usualMinutes: usualMinutes, found: found)
    }

    /// Right before `engine.load`: an earlier probe of the same file does not count.
    func armPlaceholderWatch() {
        guard placeholderWatch != nil else { return }
        Self.watching = self
        // Assigned in a second step: the first value arrives at once and reads `placeholderWatch`.
        let duration = engine.$duration.sink { [weak self] d in
            guard let self, let w = self.placeholderWatch, self.engine.state == .loading,
                  PlaceholderCheck.tooShort(duration: d, size: w.size, expectedRuntimeMinutes: w.runtimeMinutes) else { return }
            self.reportPlaceholder("\(Int(d))s", w)
        }
        placeholderWatch?.duration = duration
    }

    /// `id`: a cancelled load that ends late must not end the watch of its successor.
    func endPlaceholderWatch(_ id: UUID) {
        guard placeholderWatch?.id == id else { return }
        placeholderWatch = nil
        if Self.watching === self { Self.watching = nil }
    }

    /// From the engine's log handler (PlaybackEngine.swift).
    static func sourceOpened(size: Int64) {
        guard size >= PlaceholderCheck.minSize,   // a playlist or subtitle file is not the video
              let b = watching, let w = b.placeholderWatch, w.size == nil, b.engine.state == .loading else { return }
        b.placeholderWatch?.size = size
        if PlaceholderCheck.tooSmall(size: size, expectedRuntimeMinutes: w.runtimeMinutes ?? w.usualMinutes) {
            b.reportPlaceholder("\(size / 1_000_000) MB", w)
        }
    }

    private func reportPlaceholder(_ what: String, _ watch: PlaceholderWatch) {
        endPlaceholderWatch(watch.id)
        // Not inside the engine's own update: the answer stops the engine.
        Task { @MainActor in watch.found(what) }
    }
}

struct PlaceholderWatch {
    let id: UUID
    let runtimeMinutes: Double?
    /// Usual length of the episodes of a series: good enough for the file size, not for the running time.
    let usualMinutes: Double?
    let found: @MainActor (String) -> Void
    var size: Int64?
    var duration: AnyCancellable?
}
