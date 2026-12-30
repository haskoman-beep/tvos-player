import Foundation
import QuartzCore
import UIKit
import PlayerCore

/// Build 4 follow-up S1: frame meter of the home page and the detail page. The hitch watchdog only sees the main thread stopping for
/// 250 ms; the stutter of the Build 4 device test (fast right presses while posters arrive) lies at 30–100 ms.
/// While one of them is visible and focus moves (or the page opens), a display link counts frames; every 5 s with activity one
/// `ruckler` line goes out (frames, missed frames, dropped frames, longest frame, P3: events of the window and the missed
/// frames near them, last note; rules in `FramePacing`). Silent when
/// nothing moves, off during playback and with Settings › System › Diagnose › „Ruckler protokollieren“ off.
@MainActor
enum FrameMeter {
    private static var pacing = FramePacing()
    private static var link: CADisplayLink?
    /// The page on screen; `id` tells two detail pages apart (the old one disappears after the new one appeared).
    private static var page: (place: Place, id: UUID)?

    enum Place: String { case home = "Startseite", detail = "Detailseite" }
    /// W4-1: the home windows say which backdrop rest variant they ran with (`log_stats` splits by it).
    /// W4 task 3: the variant of the diagnosis switch (`HomeFocus.restBase` sets it).
    static var restBase = BackdropRest.baseMilliseconds
    private static var restTag: String? { page?.place == .home ? "ruhe \(restBase)" : nil }

    /// A page appeared: ends the line of the page before and measures the opening itself.
    static func appeared(_ place: Place, id: UUID) {
        stop()
        page = (place, id)
        observeFocus()
        guard mayMeasure else { return }
        if pacing.opened(at: CACurrentMediaTime()) { start() }
    }

    /// A page disappeared; nothing when another one took over already.
    static func disappeared(id: UUID) {
        guard page?.id == id else { return }
        stop()
        page = nil
    }

    /// Focus moved to another card of a home row. Starts the display link when it is not running.
    static func focusMoved(row: String) {
        guard page?.place == .home, mayMeasure else { return }
        if pacing.moved(row: row, at: CACurrentMediaTime()) { start() }
    }

    /// Focus or scroll position of the page `id` changed (detail page).
    static func pageMoved(id: UUID) {
        guard page?.id == id, mayMeasure else { return }
        if pacing.activity(at: CACurrentMediaTime()) { start() }
    }

    /// Counts the focus steps of the detail page. From UIKit, not from `@FocusState`: with a held key SwiftUI reports
    /// only about 3 of 60 steps, and cards without a tag none.
    private static var focusObserver: NSObjectProtocol?

    private static func observeFocus() {
        guard focusObserver == nil else { return }
        focusObserver = NotificationCenter.default.addObserver(forName: UIFocusSystem.didUpdateNotification, object: nil, queue: nil) { n in
            let context = n.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            MainActor.assumeIsolated {
                guard let context, page?.place == .detail, mayMeasure else { return }
                let vertical = context.focusHeading.contains(.up) || context.focusHeading.contains(.down)
                guard vertical || context.focusHeading.contains(.left) || context.focusHeading.contains(.right) else { return }   // set by the app
                if pacing.stepped(changedRow: vertical, at: CACurrentMediaTime()) { start() }
            }
        }
    }

    private static var mayMeasure: Bool { !StreamPrefetcher.shared.playerActive && MainThreadWatchdog.isEnabled }

    private static func log(_ r: FramePacing.Report) {
        RemoteLog.info("ruckler", FramePacing.text(r, place: (page?.place ?? .home).rawValue, tag: restTag))
    }

    /// CPU time of the calling thread (the display link ticks on the main thread).
    private static var threadTime: TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

    /// Short event note for the next line (e.g. „Poster angekommen“, „Quellen abgelegt“); kept only while measuring.
    static func note(_ s: String) {
        guard link != nil else { return }
        pacing.note(s)
    }

    /// Build 4 follow-up 2 (P3): a render-side event (backdrop swap, card expansion, poster picture, badge pass, stored
    /// sources, prefetch start). Counted in the next `ruckler` line and named as its note while measuring; its time
    /// says whether the next missed frames lie near it (rules in `FramePacing`).
    static func event(_ kind: FramePacing.Event) {
        pacing.event(kind, at: CACurrentMediaTime())
    }

    /// Playback starts (`StreamPrefetcher.playerAppeared`): no measuring under the player.
    static func playbackStarted() { stop() }

    private static func start() {
        guard link == nil else { return }
        let l = CADisplayLink(target: Ticker(), selector: #selector(Ticker.tick(_:)))
        l.add(to: .main, forMode: .common)   // native rate: the UI's own frame pace
        link = l
    }

    private static func stop() {
        if let r = pacing.stop() { log(r) }
        link?.invalidate()
        link = nil
    }

    fileprivate static func tick(timestamp: CFTimeInterval, target: CFTimeInterval) {
        let t = pacing.frame(at: timestamp, nominal: target - timestamp, mainBusy: threadTime)
        if let r = t.report { log(r) }
        if !t.keepRunning {
            link?.invalidate()
            link = nil
        }
    }

    /// CADisplayLink retains its target; the stateless ticker forwards the two timestamps (no allocation per frame).
    private final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) {
            let ts = link.timestamp, target = link.targetTimestamp
            MainActor.assumeIsolated { FrameMeter.tick(timestamp: ts, target: target) }
        }
    }
}

/// p0a1 panel: the same frame count while focus moves in the open track panel (playback runs below it; with frame
/// rate matching the TV may run at 24 Hz, then every focus animation shows only 24 pictures per second). One
/// `ruckler` line „Spur-Panel …“ per 5 s window with focus moves, a last one when the panel closes. Off with
/// „Ruckler protokollieren“ off. Shows the UI frame rate under the panel and whether focus steps miss frames.
@MainActor
enum PanelFrameMeter {
    private static var pacing = FramePacing()
    private static var link: CADisplayLink?

    /// The user moved focus in the panel. Starts the display link when it is not running.
    static func focusMoved() {
        guard MainThreadWatchdog.isEnabled else { return }
        guard pacing.activity(at: CACurrentMediaTime()) else { return }
        guard link == nil else { return }
        let l = CADisplayLink(target: Ticker(), selector: #selector(Ticker.tick(_:)))
        l.add(to: .main, forMode: .common)   // native rate: the UI's own frame pace (24 Hz in a matched 24p mode)
        link = l
    }

    /// The panel closed: the partial window's line.
    static func stop() {
        if let r = pacing.stop() { RemoteLog.info("ruckler", FramePacing.text(r, place: "Spur-Panel")) }
        link?.invalidate()
        link = nil
    }

    fileprivate static func tick(timestamp: CFTimeInterval, target: CFTimeInterval) {
        let t = pacing.frame(at: timestamp, nominal: target - timestamp)
        if let r = t.report { RemoteLog.info("ruckler", FramePacing.text(r, place: "Spur-Panel")) }
        if !t.keepRunning {
            link?.invalidate()
            link = nil
        }
    }

    private final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) {
            let ts = link.timestamp, target = link.targetTimestamp
            MainActor.assumeIsolated { PanelFrameMeter.tick(timestamp: ts, target: target) }
        }
    }
}
