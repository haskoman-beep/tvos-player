import Foundation
import Testing
@testable import PlayerCore

// Wave 2, task 4 (CONC-01/BUG-01, N-8 A): scrobbles stay with the profile they were enqueued for.

/// Test sink: records (service, owner); its first call hangs on a continuation until `release()`.
@MainActor
final class ScrobbleSinkProbe {
    var active: UUID
    private(set) var log: [(service: String, owner: UUID)] = []
    private var hold: CheckedContinuation<Void, Never>?
    private var started: CheckedContinuation<Void, Never>?
    private var hung = false
    private var firstCallStarted = false

    init(active: UUID) { self.active = active }

    func deliver(_ event: String, service: String, owner: UUID) async {
        if !hung {
            hung = true
            firstCallStarted = true
            started?.resume(); started = nil
            await withCheckedContinuation { hold = $0 }
        }
        log.append((service, owner))
    }

    /// Waits until the first (hanging) call has begun.
    func waitForFirstCall() async {
        if firstCallStarted { return }
        await withCheckedContinuation { started = $0 }
    }

    func release() { hold?.resume(); hold = nil }
}

@MainActor
@Suite struct ScrobbleChainTests {
    let a = UUID(), b = UUID()

    @Test func testOwnerIsCapturedAtEnqueue() async {
        let sink = ScrobbleSinkProbe(active: a)
        let chain = ScrobbleChain<String> { e, s, o in await sink.deliver(e, service: s, owner: o) }
        chain.enqueue(["1"], services: ["trakt"], owner: sink.active)
        await sink.waitForFirstCall()
        chain.enqueue(["2"], services: ["trakt"], owner: sink.active)
        sink.active = b   // profile switch while event 1 still hangs in the network
        sink.release()
        await chain.idle()
        #expect(sink.log.count == 2)
        #expect(sink.log.allSatisfy { $0.owner == a })
    }

    @Test func testOrderIsKeptAcrossOwners() async {
        let sink = ScrobbleSinkProbe(active: a)
        let chain = ScrobbleChain<String> { e, s, o in await sink.deliver(e, service: s, owner: o) }
        chain.enqueue(["A1"], services: ["trakt"], owner: a)
        await sink.waitForFirstCall()
        chain.enqueue(["B1"], services: ["simkl"], owner: b)
        chain.enqueue(["A2"], services: ["trakt"], owner: a)
        sink.release()
        await chain.idle()
        #expect(sink.log.map(\.service) == ["trakt", "simkl", "trakt"])
        #expect(sink.log.map(\.owner) == [a, b, a])
    }
}
