import Foundation

/// When coming back to the app may pull from Trakt/Simkl: tvOS keeps the app suspended for hours, so a pull at launch
/// alone leaves "continue watching" old. At most one per `interval` and profile, none during playback.
public struct TrackerPullGate: Equatable, Sendable {
    public static let interval: TimeInterval = 5 * 60
    private var last: [UUID: Date] = [:]

    public init() {}

    /// May a pull start now? True also notes it. A clock set back never blocks.
    public mutating func admit(profile: UUID, now: Date, playing: Bool) -> Bool {
        guard !playing else { return false }
        if let l = last[profile], (0..<Self.interval).contains(now.timeIntervalSince(l)) { return false }
        last[profile] = now
        return true
    }

    /// A pull for another reason (login, profile switch) started.
    public mutating func note(profile: UUID, now: Date) { last[profile] = now }

    /// The pull did not get through: the next return may try again at once.
    public mutating func failed(profile: UUID) { last[profile] = nil }
}

/// Logins a service has refused, per profile. Bound to the refused token, so a new login ends the state by itself.
/// Kept in memory only: a restart asks the service once more.
public struct SyncLoginHealth: Equatable, Sendable {
    /// A refused login is not renewed again before this pause.
    public static let renewPause: TimeInterval = 15 * 60

    private struct Refusal: Equatable, Sendable { var token: SyncToken; var at: Date; var told = false }
    private struct Key: Hashable, Sendable { var service: String; var profile: UUID }
    private var refusals: [Key: Refusal] = [:]

    public init() {}

    /// Refused logins of `profile` still in use (`tokens`: service → login) the user was not told about yet, by name.
    /// Each comes once.
    public mutating func takeNotices(profile: UUID, tokens: [String: SyncToken]) -> [String] {
        let new = tokens.keys.sorted().filter { s in
            guard let r = refusals[Key(service: s, profile: profile)] else { return false }
            return !r.told && r.token == tokens[s]
        }
        for s in new { refusals[Key(service: s, profile: profile)]?.told = true }
        return new
    }

    /// The service took this login after all: a single stray refusal does not stick.
    public mutating func accepted(_ service: String, profile: UUID, token: SyncToken) {
        let k = Key(service: service, profile: profile)
        if refusals[k]?.token == token { refusals[k] = nil }
    }

    /// Notes a refusal. True the first time for this token.
    @discardableResult
    public mutating func refused(_ service: String, profile: UUID, token: SyncToken, now: Date) -> Bool {
        let k = Key(service: service, profile: profile)
        if refusals[k]?.token == token { refusals[k]?.at = now; return false }
        refusals[k] = Refusal(token: token, at: now)
        return true
    }

    /// Is the login in use (`token`) the refused one?
    public func isExpired(_ service: String, profile: UUID, token: SyncToken?) -> Bool {
        guard let token else { return false }
        return refusals[Key(service: service, profile: profile)]?.token == token
    }

    public func mayRenew(_ service: String, profile: UUID, token: SyncToken, now: Date) -> Bool {
        guard let r = refusals[Key(service: service, profile: profile)], r.token == token else { return true }
        return !(0..<Self.renewPause).contains(now.timeIntervalSince(r.at))
    }

    /// Did the service refuse the login itself? No network, rate limits and server trouble are no refusal.
    public static func isRefusal(_ error: Error) -> Bool {
        switch error as? APIError {
        case .status(let s)?: [400, 401, 403].contains(s)
        case .notConnected?: true   // no refresh token stored
        default: false
        }
    }
}

/// How often a failed send counts as an attempt: once per hour and entry, however often the queue runs. Eight attempts
/// (`SyncQueue.maxAttempts`) then outlast a service outage of several hours.
public struct SyncAttemptPacer: Equatable, Sendable {
    public static let interval: TimeInterval = 3600
    private var last: [String: Date] = [:]

    public init() {}

    public mutating func counts(_ id: String, now: Date) -> Bool {
        if let l = last[id], (0..<Self.interval).contains(now.timeIntervalSince(l)) { return false }
        last[id] = now
        return true
    }
}
