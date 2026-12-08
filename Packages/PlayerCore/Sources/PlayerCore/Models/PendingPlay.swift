import Foundation

/// W3 final review F1: an „Abspielen“ press made before the IMDb ID is known. It is carried out when the ID comes,
/// but only while the user still waits for it: focus still on the button, no full-text sheet, at most 5 s.
public struct PendingPlay: Equatable, Sendable {
    /// Seconds a kept press waits for the ID.
    public static let expiry: TimeInterval = 5

    public enum Drop: Equatable, Sendable {
        case focusLeft, sheetOpened, expired, noID, tmdbUnreachable

        /// Reason in the app log (German).
        public var logText: String {
            switch self {
            case .focusLeft: "Fokus verlassen"
            case .sheetOpened: "Volltext geöffnet"
            case .expired: "keine ID nach \(Int(PendingPlay.expiry)) s"
            case .noID: "keine IMDb-ID"
            case .tmdbUnreachable: "TMDB nicht erreichbar"
            }
        }

        public var logLine: String { "Abspielen verworfen – \(logText)" }
    }

    public let pressedAt: Date

    public init(pressedAt: Date) { self.pressedAt = pressedAt }

    /// Why the press no longer stands, or nil while it does. Expiry first, then the sheet (it also takes the focus).
    public func dropReason(now: Date, focusOnPlay: Bool, sheetOpen: Bool) -> Drop? {
        if now.timeIntervalSince(pressedAt) > Self.expiry { return .expired }
        if sheetOpen { return .sheetOpened }
        if !focusOnPlay { return .focusLeft }
        return nil
    }

    public func shouldRun(now: Date, focusOnPlay: Bool, sheetOpen: Bool) -> Bool {
        dropReason(now: now, focusOnPlay: focusOnPlay, sheetOpen: sheetOpen) == nil
    }
}

/// Why a `tmdb:` tile's detail page ends without an IMDb ID: TMDB answered without one (`noID`), or the lookup
/// failed or timed out (`unreachable`: the ID is unknown, the next visit asks again).
public enum DetailIDMiss: Equatable, Sendable {
    case noID, unreachable

    public init(lookupFailed: Bool) { self = lookupFailed ? .unreachable : .noID }

    /// The line on the page in place of the buttons (German).
    public var pageText: String {
        switch self {
        case .noID: "Keine IMDb-ID gefunden – Streams nicht abrufbar."
        case .unreachable: "TMDB nicht erreichbar – Streams nicht abrufbar."
        }
    }

    /// Why a kept „Abspielen“ press is dropped.
    public var drop: PendingPlay.Drop {
        switch self {
        case .noID: .noID
        case .unreachable: .tmdbUnreachable
        }
    }
}
