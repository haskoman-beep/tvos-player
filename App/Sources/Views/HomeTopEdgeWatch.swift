import SwiftUI
import UIKit
import PlayerCore

/// Wave F-j: keeps the top tab bar reachable from the topmost element of the home page and logs why it was not.
/// The views report focus per part (button row, first row, empty-page button). The tab bar is requested
/// (`HomeTabBarRequest`) while the top edge or the bar holds focus or the page sits at its top position
/// (`HomeTopRules.barRequest`); after the focus scroll the page snaps to the very top if the bar is not on screen.
/// Only `barRequest` is observed (and only assigned on change), so scrolling and focus moves never re-render the
/// home page.
@MainActor @Observable final class HomeTopEdgeWatch {
    /// ID of the whole scroll content (scroll target "very top").
    static let topID = "home.top"
    /// Review N2: ID of the „Reihen & Collections“ button below the rows (scroll target of a rescued down press).
    static let actionButtonID = "home.actionButton"

    private(set) var barRequest: HomeTopRules.BarRequest = .automatic
    /// Where „down“ from the tab bar leads (`BarReturn`); read by `BarReturnGate` only.
    private(set) var barReturn = BarReturn<UUID>()
    /// The shown rows in page order (from `keepRows`), for `barReturn`.
    private(set) var shownRows: [UUID] = []

    @ObservationIgnored private var focus = HomeTopFocus(edge: .heroButtons)
    @ObservationIgnored private var tracker = TopEdgeTracker()
    @ObservationIgnored private var navigation: NavigationStyle = .sidebar
    /// Distance from the very top of the vertical home scroll view (points).
    @ObservationIgnored private var offset: Double = 0
    /// Focus is in the tab bar (from `didUpdateNotification`, top navigation only).
    @ObservationIgnored private var inBar = false
    @ObservationIgnored private var throttle = LogThrottle(interval: 1)
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var settle: Task<Void, Never>?
    /// The first arrival per appearance is always logged, later ones only when something is off.
    @ObservationIgnored private var loggedArrival = false
    /// Set by `HomeView`: the focus came down from the tab bar and belongs into this row.
    @ObservationIgnored var onBarReturn: ((UUID) -> Void)?
    /// Set by the scroll view (ScrollViewReader): scrolls to `topID`.
    @ObservationIgnored var scrollToTop: (() -> Void)?
    /// Set by the scroll view (ScrollViewReader): scrolls a home row (heading included) to the list's top edge.
    @ObservationIgnored var scrollToRow: ((UUID) -> Void)?
    /// Review N2: set by the scroll view (ScrollViewReader): scrolls the „Reihen & Collections“ button into view.
    @ObservationIgnored var scrollToActionButton: (() -> Void)?
    /// Build 5 device test 1 (items 2, 7): an up (true) or down (false) press the focus engine dropped on the home
    /// page; `HomeView` moves the focus itself (`HomeMoveRescue`).
    /// Review W2/M1: with the row that kept the focus (from the focused element's frame, never from the row presence).
    @ObservationIgnored var onFailedMove: ((Bool, UUID) -> Void)?
    /// Review W2: successful focus updates; a rescue waits one main-queue hop and is dropped when one came in.
    @ObservationIgnored private var updateSerial = 0

    /// S5 (Build 4 follow-up): coordinate space of the list content; row frames in it only change with the layout.
    static let contentSpace = "home.list.content"
    /// S5: vertical scroll state of the list and the rows' frames in `contentSpace` (written per change, never
    /// observed: the heading checks read them, nothing re-renders).
    @ObservationIgnored private(set) var listScroll: HomeListScroll?
    @ObservationIgnored private var rowSpans: [UUID: HomeRowSpan] = [:]
    /// S5: the running heading checks of the focused row (a new row or a hand-over replaces them).
    @ObservationIgnored var headingChecks: Task<Void, Never>?

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    func configure(edge: HomeTopEdge, navigation: NavigationStyle) {
        focus.edge = edge
        self.navigation = navigation
        refresh()
    }

    func report(_ part: HomeTopFocus.Part, _ isFocused: Bool) {
        if part == .heroButtons, isFocused { noteReturn { $0.focusedButtons() } }
        focus.set(part, isFocused)
        refresh()
    }

    func setOffset(_ value: Double) {
        offset = value
        updateRequest()
    }

    /// S5: scroll geometry of the list (offset from the very top and the largest offset).
    func setScroll(_ value: HomeListScroll) {
        if listScroll?.offset != value.offset { lastScrollMove = Self.now }
        listScroll = value
        if offset != value.offset { setOffset(value.offset) }
    }

    /// S5: a row's frame in `contentSpace` changed (row built by the lazy list, or its height changed).
    func setRowFrame(_ id: UUID, _ frame: CGRect, from place: HomeRowPlaces<UUID>.Place) {
        rowPlaces.report(id, HomeRowSpan(minY: Double(frame.minY), maxY: Double(frame.maxY)), from: place)
        rowSpans[id] = rowPlaces.span(id)
        unconfirmedRows.remove(id)
    }

    /// S5: row frame, list scroll state and the list's UIKit view for the heading check and its log line.
    func headingSample(row id: UUID) -> HeadingSnapSample {
        HeadingSnapSample(row: usableRowSpans[id], scroll: listScroll, list: Self.listView())
    }

    /// Build 7 device test: target of a focus scroll of the home list (`HomeFocusScroll`). Build 8 (b7-1 log: 0
    /// `Fokus-Scroll auf Reihenoberkante` lines): the row comes from the proposed target rect (its centre, where the
    /// focus engine put the focused card), no longer from UIKit's focused item, which can still be the previous
    /// row's card at this point. `y`: the proposed visible rect's top; like the strips' target rect (b7-1: "vorher"
    /// = "Versatz" + inset) it is inset-adjusted, i.e. in `HomeListScroll.offset` terms. Every call is counted and
    /// the first ones logged with the guard that decided (`FocusScrollProbe`). nil: leave the target as proposed.
    func focusScrollTarget(y: Double, height: Double) -> Double? {
        let now = Self.now
        guard let scroll = listScroll else {
            noteFocusScroll(.noScroll, proposed: y, height: height)
            return nil
        }
        // b8 review 2: no SwiftUI focus state here (it lags behind the focus engine); very top, content end and
        // the half-height limit keep the hero buttons and the bottom button out.
        let decision: FocusScrollTarget.VerticalDecision
        if !FocusScrollTarget.mayRetarget(now: now, lastRescue: lastRescue) {
            decision = FocusScrollTarget.VerticalDecision(outcome: .rescue, target: y, probeY: nil, row: nil, span: nil)
        } else {
            decision = FocusScrollTarget.rowTop(proposed: y, height: height,
                                                rows: usableRowSpans.map { ($0.key, $0.value) },
                                                maxOffset: scroll.maxOffset, pin: pin, now: now)
        }
        let retargeted = decision.outcome == .retargeted || decision.outcome == .pinned
        // Build 8: the heading checks compare against this target (no snap while the list is on its way), and a
        // retargeted row change is owned by this scroll (`showHeading` adds none).
        flight = FocusScrollFlight(target: decision.target, at: now, row: retargeted ? decision.row : nil)
        record(decision, proposed: y, height: height)
        if retargeted, let span = decision.span, throttle.allow("focus scroll", now: now) {
            RemoteLog.info("nav", FocusScrollTarget.rowLine(proposed: y, adjusted: decision.target, row: span))
        }
        return retargeted ? decision.target : nil
    }

    /// Build 8: calls of the vertical behaviour per outcome (log only).
    @ObservationIgnored private var probe = FocusScrollProbe()
    /// Build 8: the last target a scroll of the list was heading for (`FocusScrollFlight`).
    @ObservationIgnored private(set) var flight: FocusScrollFlight?

    /// Build 8: a call the behaviour turned away before any lookup (`notVertical`, `offMain`).
    func noteFocusScroll(_ outcome: FocusScrollTarget.VerticalOutcome, proposed: Double, height: Double?) {
        let d = FocusScrollTarget.VerticalDecision(outcome: outcome, target: proposed, probeY: nil, row: nil, span: nil)
        record(d, proposed: proposed, height: height)
    }

    private func record(_ d: FocusScrollTarget.VerticalDecision, proposed: Double, height: Double?) {
        if probe.note(d.outcome) {
            RemoteLog.info("nav", FocusScrollTarget.verticalLine(number: probe.total, outcome: d.outcome,
                                                                 proposed: proposed, target: d.target, height: height,
                                                                 probeY: d.probeY, span: d.span))
        }
        if probe.summaryDue { logFocusScrollSummary() }
    }

    /// Build 8: a row gained the focus (`showHeading`), for the summary line's comparison.
    func noteRowEntry() { probe.noteRowEntry() }

    /// Build 8: a recent focus scroll was retargeted to this row's top; it owns the row change.
    func focusScrollOwns(row id: UUID) -> Bool { flight?.owns(row: id, now: Self.now) == true }

    /// Build 8: the list is still on its way to the last target (heading checks wait).
    func scrollInFlight() -> FocusScrollFlight? {
        guard let flight, let scroll = listScroll,
              flight.inFlight(now: Self.now, offset: scroll.offset, lastMove: lastScrollMove) else { return nil }
        return flight
    }

    /// b8 review 4: uptime of the last change of the list's offset (moving or at rest).
    @ObservationIgnored private var lastScrollMove: Double?

    /// b8 review 3: only the rows on the page keep a frame (hidden or deleted rows leave `rowSpans`).
    /// Phase 0a.1 (28.11. 09:33:12.501, `Reihe 3930…4362` = Genres before "Reihe verschoben 5→8"): a changed order
    /// marks the frames it may have moved unconfirmed (`HomeRowJump.keptFrames`); rows the lazy list has not built
    /// kept their old place and misled the focus scroll target, the heading checks and the rescue. Review of
    /// 51392a0: the frames are kept, not dropped, since `onGeometryChange` rewrites only a frame that changed (a
    /// built row the change did not move would have none); `usableRowSpans` ignores an unconfirmed frame only where
    /// a confirmed one overlaps it. The first call (page built, no order yet) confirms nothing new, as before.
    func keepRows(_ ids: [UUID]) {
        let shown = Set(ids)
        let kept = rowOrder.isEmpty ? shown : HomeRowJump.keptFrames(old: rowOrder, new: ids)
        rowSpans = rowSpans.filter { shown.contains($0.key) }
        unconfirmedRows = unconfirmedRows.union(shown.subtracting(kept)).intersection(shown)
        // The first row changed: the old and the new one stand in another stack now, with a frame written there.
        let moved = Set([rowOrder.first, ids.first].compactMap { $0 }).intersection(shown)
        let newFirst = rowOrder.first != ids.first
        rowPlaces.ordered(ids)
        if newFirst {
            for id in moved { if let s = rowPlaces.span(id), s != rowSpans[id] { rowSpans[id] = s; unconfirmedRows.remove(id) } }
        }
        rowOrder = ids
        if shownRows != ids { shownRows = ids }
    }

    /// Assigns only a real change (the gates of the rows read it).
    private func noteReturn(_ change: (inout BarReturn<UUID>) -> Void) {
        var r = barReturn
        change(&r)
        if r != barReturn { barReturn = r }
    }

    @ObservationIgnored private var rowPlaces = HomeRowPlaces<UUID>()

    /// Phase 0a.1: rows whose stored frame an order change may have moved and that have not written it since.
    @ObservationIgnored private var unconfirmedRows: Set<UUID> = []

    /// Phase 0a.1: the row frames the focus scroll target, the heading checks, the rescue and the jump log use.
    private var usableRowSpans: [UUID: HomeRowSpan] {
        HomeRowJump.usableSpans(rowSpans, unconfirmed: unconfirmedRows)
    }

    /// Phase 0a.1: the shown rows in page order (from `keepRows`).
    @ObservationIgnored private var rowOrder: [UUID] = []

    // MARK: Row jump diagnosis (Phase 0a.1)

    /// Set by `HomeView`: title of a shown row (log lines only).
    @ObservationIgnored var rowTitle: ((UUID) -> String)?
    /// The row under UIKit's focused item after the last focus update (nil: not in a row with a known frame).
    @ObservationIgnored private var uikitRow: UUID?
    /// Uptime of the last vertical focus update between two rows.
    @ObservationIgnored private var lastVerticalMove: Double?
    /// Uptime of each row's last focus report (`onFocusInside(true)`).
    @ObservationIgnored private var rowReports: [UUID: Double] = [:]

    /// A row reported that it holds the focus (`HomeRowView.onFocusInside`).
    func noteRowReported(_ id: UUID) {
        rowReports[id] = Self.now
        noteReturn { $0.focused(row: id) }
    }

    /// The row under a focus item of the home list (its centre in the list content, as `rescueLater`), or which
    /// step of the lookup failed (Phase 0a.2).
    private func lookup(_ item: UIFocusItem?, in sv: UIScrollView, spans: [UUID: HomeRowSpan]) -> HomeRowLookup {
        guard let item else { return .miss(.noItem) }
        if let view = item as? UIView {
            guard view.window != nil else { return .miss(.offWindow) }
            guard view.isDescendant(of: sv) else { return .miss(.outsideList) }
        }
        guard Self.isInside(item, sv) else { return .miss(.outsideList) }
        guard let y = Self.contentMidY(of: item, in: sv) else {
            return .miss(.notView(type: String(String(describing: type(of: item)).prefix(60))))
        }
        return HomeRowLookup.locate(y: y, spans: spans)
    }

    /// SwiftUI's focus items are no views; their place in the page is known through the focus environments above them.
    private static func isInside(_ item: UIFocusItem, _ sv: UIScrollView) -> Bool {
        var env: UIFocusEnvironment? = item
        var steps = 0
        while let e = env, steps < 64 {
            if e === sv { return true }
            if let view = e as? UIView { return view.isDescendant(of: sv) }
            env = e.parentFocusEnvironment
            steps += 1
        }
        return false
    }

    /// Centre of a focus item in the list content; nil when no container says where its frame lies. A view is
    /// measured itself, any other item has its frame in the coordinate space of the container that holds it.
    private static func contentMidY(of item: UIFocusItem, in sv: UIScrollView) -> Double? {
        if let view = item as? UIView { return Double(view.convert(view.bounds, to: sv).midY) }
        var env = item.parentFocusEnvironment
        var steps = 0
        while let e = env, steps < 64 {
            if let container = e.focusItemContainer {
                return Double(container.coordinateSpace.convert(item.frame, to: sv).midY)
            }
            env = e.parentFocusEnvironment
            steps += 1
        }
        return nil
    }

    /// Phase 0a.2: rate limit and tally of the `Reihenwechsel ungeprüft (UIKit)` lines (summary on `stop()`).
    @ObservationIgnored private var gapProbe = HomeRowGapProbe()

    /// Phase 0a.2: a row change the diagnosis below cannot judge, with the lookup that failed. Log only.
    private func noteGap(_ gap: HomeRowGap, up: Bool, vertical: Bool, spans: [UUID: HomeRowSpan]) {
        guard gapProbe.note(gap, now: Self.now) else { return }
        let frames = HomeRowGap.Frames(stored: rowSpans.count, usable: spans.count, unconfirmed: unconfirmedRows.count,
                                       rows: rowOrder.count,
                                       missing: rowOrder.filter { spans[$0] == nil }.map { title(of: $0) })
        RemoteLog.info("nav", gap.line(title: { self.title(of: $0) }, up: up, vertical: vertical, frames: frames,
                                       order: rowOrder, count: gapProbe.count(gap)))
    }

    /// Phase 0a.1 (4 of 79 row changes on 28.11. jumped over rows): tells a real jump of the focus engine (one update
    /// over several rows: `Fokus sprang über Reihen (UIKit)`) from rows the focus passed through without reporting it
    /// (`… hatte den Fokus (UIKit), meldete ihn nicht …`). Log only; nothing moves.
    /// Phase 0a.2 (28.11. 10:32:03.745 → 04.151: Trending → Weiterschauen without a line for For You and without
    /// either line here): the updates this cannot judge log which lookup failed (`HomeRowGap`).
    private func noteListMove(_ context: UIFocusUpdateContext) {
        let up = context.focusHeading.contains(.up)
        let vertical = up || context.focusHeading.contains(.down)
        if vertical { gapProbe.noteStep() }
        guard let sv = TabBarGuard.shared.knownScrollView, sv.window != nil else {
            if vertical { noteGap(.target(.noList, from: uikitRow), up: up, vertical: true, spans: [:]) }
            return
        }
        let spans = usableRowSpans
        let previous = lookup(context.previouslyFocusedItem, in: sv, spans: spans)
        let nextLookup = lookup(context.nextFocusedItem, in: sv, spans: spans)
        let remembered = uikitRow
        let from = previous.row ?? remembered
        let next = nextLookup.row
        uikitRow = next
        if let gap = HomeRowGap.of(vertical: vertical, up: up, previous: previous, remembered: remembered,
                                   next: nextLookup, order: rowOrder) {
            noteGap(gap, up: up, vertical: vertical, spans: spans)
        }
        guard vertical, let next, let from, next != from else { return }
        let now = Self.now
        let since = lastVerticalMove.map { Int(((now - $0) * 1000).rounded()) }
        lastVerticalMove = now
        let skipped = HomeRowJump.skipped(from: from, to: next, order: rowOrder)
        if !skipped.isEmpty {
            let rows = skipped.map { HomeRowJump.SkippedRow(title: title(of: $0), span: usableRowSpans[$0]) }
            RemoteLog.info("nav", HomeRowJump.jumpLine(from: title(of: from), to: title(of: next), down: !up,
                                                       skipped: rows, offset: listScroll?.offset,
                                                       flightTarget: flight?.target, sinceLastMs: since))
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int(HomeRowJump.reportWait * 1000)))
            guard let self, !self.observers.isEmpty,
                  !HomeRowJump.reported(enteredAt: now, lastReport: self.rowReports[next]),
                  self.throttle.allow("unreported \(next.uuidString)", now: HomeTopEdgeWatch.now) else { return }
            RemoteLog.info("nav", HomeRowJump.unreportedLine(title: self.title(of: next),
                                                             now: self.uikitRow.map { self.title(of: $0) }))
        }
    }

    private func title(of id: UUID) -> String { rowTitle?(id) ?? "?" }

    private func logFocusScrollSummary() {
        guard let line = probe.summaryLine() else { return }
        probe.markSummarized()
        RemoteLog.info("nav", line)
    }

    /// b7 review 5: uptime of the last rescued up/down press (`HomeView.rescueFailedMove`).
    @ObservationIgnored private var lastRescue: Double?
    /// The row held at the list's top while the hero info collapses (`FocusScrollPin`).
    @ObservationIgnored private var pin: FocusScrollPin?

    /// A row gained the focus. `collapsing`: from the hero buttons, the info collapses now; the list stays on this
    /// row meanwhile. Any other row, or the next up/down press (`focusEvent`), ends the hold: the user moved on.
    func holdRow(_ id: UUID, collapsing: Bool) {
        if collapsing {
            pin = FocusScrollPin(row: id, until: Self.now + FocusScrollPin.duration)
        } else if pin?.row != id {
            pin = nil
        }
    }

    /// The list is held on this row while the info collapses.
    func holds(row id: UUID) -> Bool { pin.map { $0.row == id && Self.now < $0.until } ?? false }

    /// b7 review 5: a rescue scrolls the list itself; `focusScrollTarget` keeps out of its way for
    /// `FocusScrollTarget.rescueQuiet`.
    func noteRescue() { lastRescue = Self.now }

    /// Set by a rescue whose target row is not built yet: called once with the next focus move. The user moved on, so
    /// the waiting request must not pull the focus back when the row appears.
    @ObservationIgnored var onMoveAfterRescue: (() -> Void)?

    /// S5: the home list's scroll view as UIKit sees it (read only): raw offset and its end, frame in the window,
    /// adjusted insets, and the safe area top of the page's view controller (cause 2 of the brief: differs it
    /// between launch and the return from a detail page?).
    private static func listView() -> HeadingSnapSample.ListView? {
        guard let sv = TabBarGuard.shared.knownScrollView, sv.window != nil else { return nil }
        let frame = sv.convert(sv.bounds, to: nil)
        var responder: UIResponder? = sv
        while let r = responder, !(r is UIViewController) { responder = r.next }
        let safeTop = (responder as? UIViewController)?.view.safeAreaInsets.top ?? sv.safeAreaInsets.top
        return HeadingSnapSample.ListView(
            offsetY: Double(sv.contentOffset.y),
            maxOffsetY: Double(sv.contentSize.height + sv.adjustedContentInset.bottom - sv.bounds.height),
            frameMinY: Double(frame.minY), frameMaxY: Double(frame.maxY),
            insetTop: Double(sv.adjustedContentInset.top), insetBottom: Double(sv.adjustedContentInset.bottom),
            safeTop: Double(safeTop))
    }

    // MARK: Focus state

    /// Called per scroll frame too: cheap, and assigns (re-renders the carrier) only when the request changes.
    private func updateRequest() {
        let request = HomeTopRules.barRequest(atTop: focus.atTop, inBar: inBar, offset: offset, navigation: navigation)
        if barRequest != request { barRequest = request }
    }

    private func refresh() {
        let top = focus.atTop
        updateRequest()
        guard tracker.set(top, now: Self.now) else { return }
        settle?.cancel()
        settle = nil
        guard top else { return }
        // After the focus scroll settled: snap to the very top and log the state of the bar.
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(HomeTopRules.settleMilliseconds))
            guard !Task.isCancelled else { return }
            self?.settled()
        }
    }

    private func settled() {
        guard tracker.atTop else { return }
        let before = offset
        let bar = Self.tabBarState()
        // Wave F-m: a bar stuck off screen goes to the tab-wide guard; the request and the snap cannot move it.
        if HomeTopRules.barStranded(bar, offset: before, navigation: navigation) {
            TabBarGuard.shared.check(.arrivedAtTop)
        }
        // Review F-j M1: with the bar on screen a residual offset stays (no shift of its own while the user moves on).
        let scroll = HomeTopRules.shouldScrollToTop(atTop: true, offset: before, barOnScreen: bar.onScreen,
                                                    navigation: navigation)
        if scroll, let scrollToTop {
            withAnimation(.easeOut(duration: 0.2)) { scrollToTop() }   // motion-ok: focus scroll
        }
        guard !loggedArrival || scroll || (navigation == .top && !bar.onScreen),
              throttle.allow("arrived", now: Self.now) else { return }
        loggedArrival = true
        RemoteLog.info("nav", TabBarReachLog.arrived(edge: focus.edge, offset: before, scrolledToTop: scroll && scrollToTop != nil,
                                                     bar: bar, request: barRequest, navigation: navigation))
    }

    // MARK: Focus system (only while the home page is visible)

    func start() {
        guard observers.isEmpty else { return }
        loggedArrival = false
        // Back from another tab via the bar: the focus may still be in it.
        inBar = navigation == .top && Self.focusedItem().map(Self.isInTabBar) == true
        noteReturn { $0.bar(entered: inBar) }
        updateRequest()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIFocusSystem.movementDidFailNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.focusEvent(note, failed: true) }
        })
        observers.append(center.addObserver(forName: UIFocusSystem.didUpdateNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated { self?.focusEvent(note, failed: false) }
        })
    }

    func stop() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers = []
        noteReturn { $0.pageLeft() }
        settle?.cancel()
        settle = nil
        headingChecks?.cancel()
        headingChecks = nil
        logFocusScrollSummary()   // Build 8: calls of the vertical behaviour while the page was shown
        // Phase 0a.2: vertical steps and unjudged row changes while the page was shown.
        if let line = gapProbe.summaryLine() { RemoteLog.info("nav", line) }
        gapProbe = HomeRowGapProbe()
    }

    private func focusEvent(_ note: Notification, failed: Bool) {
        guard let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
        else { return }
        // Review F-j I1: track every focus change into and out of the bar, so the request holds while it has focus.
        let nextInBar = !failed && navigation == .top && context.nextFocusedItem.map(Self.isInTabBar) == true
        if !failed, nextInBar != inBar {
            inBar = nextInBar
            noteReturn { $0.bar(entered: nextInBar) }
            if let row = barReturn.returning, shownRows.contains(row) {
                // One hop: the rows learn first that those above are out of reach.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.barReturn.returning == row else { return }
                    self.onBarReturn?(row)
                }
            }
            updateRequest()
        }
        if !failed {
            updateSerial &+= 1
            // The next press moved the focus on while the info still collapses: the list follows it again. (The press
            // that entered the row comes before `holdRow`; moves by the system itself have no up/down heading.)
            if context.focusHeading.contains(.up) || context.focusHeading.contains(.down) { pin = nil }
            // The rescue's own claim cleared its request before this update; anything still waiting is outdated.
            let moved = onMoveAfterRescue
            onMoveAfterRescue = nil
            moved?()
        }
        if failed { rescueLater(context) } else { noteListMove(context) }
        guard context.focusHeading.contains(.up) else { return }
        // Review F-j M2: up inside the bar itself has no target; that is not a home page failure.
        if failed, context.previouslyFocusedItem.map(Self.isInTabBar) == true { return }
        let now = Self.now
        let atTop = tracker.wasAtTop(now: now)
        // Up moves inside the content (away from the top) produce no line; stop before describing the target.
        guard atTop || failed else { return }
        let outcome: TabBarReachLog.UpOutcome
        if failed {
            outcome = .failed
        } else if nextInBar {
            outcome = .reachedBar
        } else {
            outcome = .stayedInContent(context.nextFocusedItem.map(Self.describe) ?? "nichts")
        }
        // Throttle (key per case, review M3) before the UIKit lookup (review M2).
        guard TabBarReachLog.logs(outcome, atTop: atTop), throttle.allow("up \(outcome.kind)", now: now),
              let line = TabBarReachLog.up(outcome, atTop: atTop, edge: focus.edge, bar: Self.tabBarState(),
                                           offset: offset, navigation: navigation) else { return }
        RemoteLog.info("nav", line)
    }

    /// Build 5 device test 1 (items 2, 7) with review W2/M1/N3: a dropped up/down press of an element inside the
    /// home list goes to `onFailedMove` with the row under that element, one hop later and only when no focus
    /// update came in meanwhile; at most one per row, direction and second (review N3: a held direction against a row that
    /// cannot take the focus logs and rescues once a second, a rescue that moved on to the next row is not held back).
    private func rescueLater(_ context: UIFocusUpdateContext) {
        let up = context.focusHeading.contains(.up)
        // A press while a page slides in is meant for that page.
        guard up || context.focusHeading.contains(.down), onFailedMove != nil, !HomeCover.shared.covered,
              let item = context.previouslyFocusedItem, let sv = TabBarGuard.shared.knownScrollView,
              sv.window != nil, Self.isInside(item, sv), let y = Self.contentMidY(of: item, in: sv) else { return }
        guard let row = HomeMoveRescue.row(atContentY: y, spans: usableRowSpans.map { ($0.key, $0.value) }),
              throttle.allow("rescue \(up ? "up" : "down") \(row.uuidString)", now: Self.now) else { return }
        let serial = updateSerial
        Task { @MainActor [weak self] in
            guard let self, self.updateSerial == serial, !HomeCover.shared.covered else { return }
            self.onFailedMove?(up, row)
        }
    }

    // MARK: UIKit lookup (read only)

    /// Type and screen position of the element that took the move (SwiftUI host names can be long).
    private static func describe(_ item: UIFocusItem) -> String {
        let name = String(String(describing: type(of: item)).prefix(60))
        guard let view = item as? UIView, view.window != nil else { return name }
        let f = view.convert(view.bounds, to: nil)
        return "\(name), y \(Int(f.minY.rounded()))"
    }

    static func focusedItem() -> UIFocusItem? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first else { return nil }
        return UIFocusSystem.focusSystem(for: window)?.focusedItem
    }

    /// Only a `UITabBar` ancestor counts (review M4: should the tvOS bar ever not be one, a successful move up is
    /// logged as "Fokus blieb im Inhalt" with y near 0, and the request is still held by the unchanged offset).
    static func isInTabBar(_ item: UIFocusItem) -> Bool {
        var env: UIFocusEnvironment? = item
        var steps = 0
        while let e = env, steps < 64 {
            if e is UITabBar { return true }
            env = e.parentFocusEnvironment
            steps += 1
        }
        return false
    }

    static func keyWindow() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    static func tabBarController() -> UITabBarController? {
        tabBarController(from: keyWindow()?.rootViewController, depth: 0)
    }

    static func tabBarState() -> TabBarState {
        guard let window = keyWindow() else { return .notFound }
        let controller = tabBarController(from: window.rootViewController, depth: 0)
        guard let bar = controller?.tabBar ?? findTabBar(in: window) else { return .notFound }
        let frame = bar.convert(bar.bounds, to: window)
        return TabBarState(found: true, hidden: bar.isHidden || bar.window == nil,
                           controllerHidden: controller?.isTabBarHidden ?? false, alpha: Double(bar.alpha),
                           minY: Double(frame.minY), maxY: Double(frame.maxY),
                           windowHeight: Double(window.bounds.height))
    }

    private static func tabBarController(from vc: UIViewController?, depth: Int) -> UITabBarController? {
        guard let vc, depth < 12 else { return nil }
        if let t = vc as? UITabBarController { return t }
        for child in vc.children {
            if let t = tabBarController(from: child, depth: depth + 1) { return t }
        }
        return nil
    }

    private static func findTabBar(in root: UIView) -> UITabBar? {
        var queue: [UIView] = [root]
        var i = 0
        while i < queue.count, i < 4000 {
            let v = queue[i]
            if let bar = v as? UITabBar { return bar }
            queue.append(contentsOf: v.subviews)
            i += 1
        }
        return nil
    }
}

/// Zero-size carrier of the tab bar request: only this view re-renders when the top edge gains or loses focus.
struct HomeTabBarRequest: View {
    let watch: HomeTopEdgeWatch

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .toolbar(watch.barRequest == .visible ? .visible : .automatic, for: .tabBar)
    }
}
