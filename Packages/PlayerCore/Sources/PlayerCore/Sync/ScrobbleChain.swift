import Foundation

/// Wave 2, task 4 (CONC-01/BUG-01, N-8 A): scrobbles are sent one after another, so start/pause/stop arrive in
/// order, and each event carries the profile it was enqueued for. `deliver(event, service, owner)` must use the
/// token and client of `owner`, never of the profile that is active when the event finally goes out.
@MainActor public final class ScrobbleChain<E: Sendable> {
    private let deliver: @MainActor (E, String, UUID) async -> Void
    private var tail: Task<Void, Never>?

    public init(deliver: @escaping @MainActor (E, String, UUID) async -> Void) {
        self.deliver = deliver
    }

    /// `owner` is captured here, at enqueue time. Events go out in enqueue order, each to every service.
    public func enqueue(_ events: [E], services: [String], owner: UUID) {
        guard !events.isEmpty, !services.isEmpty else { return }
        let previous = tail, deliver = deliver
        tail = Task { @MainActor in
            await previous?.value
            for e in events {
                for s in services { await deliver(e, s, owner) }
            }
        }
    }

    /// Waits until the chain is empty (including events enqueued while waiting).
    public func idle() async {
        while let t = tail {
            await t.value
            if tail == t { tail = nil }
        }
    }
}
