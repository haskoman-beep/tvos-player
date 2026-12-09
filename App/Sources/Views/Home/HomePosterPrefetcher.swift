import Foundation
import PlayerCore

/// W4 (4.2, IMG-02): warms the posters of the home cards the focus is likely to reach next, on disk only (no
/// decoding, no memory cache). On a focus step in a poster or Top-10 row: the next six cards of that row at once;
/// after 0.4 s without a new focus the first six cards of the row underneath (from the catalog cache, no load).
/// A card with a known addon poster warms that address only; else its TMDB poster is warmed, and a TMDB card an
/// addon can serve also asks the addon (`warmTilePosters`, one attempt). Every addon request (that /meta request, or
/// a known poster address not on the TMDB picture service) takes a slot of `HomePosterPrefetchPlan.addonPerMinute`
/// and none starts while the addon pauses after errors (`AddonMetaCache.backoff`); a refused card is forgotten and
/// can be asked on a later step. Nothing new starts while home is covered (`suspend`). One `poster` line per 30 s
/// with activity.
@MainActor final class HomePosterPrefetcher {
    static let shared = HomePosterPrefetcher()

    private static let logWindowSeconds: UInt64 = 30

    private var plan = HomePosterPrefetchPlan()
    private var rows: [HomeRow] = []
    private var belowTask: Task<Void, Never>?
    private var tally = HomePosterPrefetchTally()
    private var logTask: Task<Void, Never>?
    /// Bumped by `reset`: an overlay warm-up of the old profile does not report into the new window.
    private var epoch = 0
    /// Fix round 1: home is covered (detail page, player, other tab); no new warm-up starts. Final review F4: counted
    /// per visible `HomeView` (a rebuilt tab view can show the new view before the old one disappears).
    private var visible = VisibleCount()
    private var suspended: Bool { !visible.isVisible }

    private init() {}

    /// The home rows below the hero, in page order (the row underneath a focused row).
    func setRows(_ rows: [HomeRow]) { self.rows = rows }

    /// Home left (`HomeView.onDisappear`): the waiting row-below step goes and nothing new starts. Requests already
    /// sent run on and fill the caches.
    func suspend() {
        visible.disappeared()
        guard suspended else { return }
        belowTask?.cancel()
        belowTask = nil
    }

    /// Home visible again (`HomeView.onAppear`).
    func resume() { visible.appeared() }

    /// A home card got the focus (`HomeRowView.routeChanged`). Any focus step drops the waiting row-below step.
    func focused(_ m: MetaPreview, in row: HomeRow, items: [MetaPreview], model: AppModel) {
        belowTask?.cancel()
        belowTask = nil
        guard !suspended, Self.prefetches(row) else { return }
        let keys = items.map(\.rowKey)
        guard let index = keys.firstIndex(of: m.rowKey) else { return }
        warm(plan.ahead(keys, focus: index), from: items, model: model)
        guard let next = rowBelow(row), case .list(let source) = next.content else { return }
        let top10 = next.style == .top10
        belowTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(HomePosterPrefetchPlan.belowRestMilliseconds))
            guard !Task.isCancelled, let self else { return }
            self.belowTask = nil
            guard !self.suspended else { return }
            guard let cached = model.cache[source.id] else { return }   // not loaded yet: no network here
            let shown = RowItems.deduped(cached)
            let items = top10 ? Array(shown.prefix(10)) : shown
            self.warm(self.plan.below(items.map(\.rowKey)), from: items, model: model)
        }
    }

    /// Profile or addon set changed (with `AddonMetaCache.reset()`): forget the asked cards and the budget.
    func reset() {
        belowTask?.cancel()
        belowTask = nil
        logTask?.cancel()
        logTask = nil
        if let line = tally.take() { RemoteLog.info("poster", line) }
        plan.reset()
        epoch += 1
    }

    /// Poster and Top-10 list rows; not „Weiterschauen“.
    private static func prefetches(_ row: HomeRow) -> Bool {
        guard row.style == .poster || row.style == .top10, case .list(let s) = row.content else { return false }
        return s != .continueWatching
    }

    /// The next row under `row` that is not „Weiterschauen“, if it prefetches (poster or Top-10 list row).
    private func rowBelow(_ row: HomeRow) -> HomeRow? {
        guard let i = rows.firstIndex(where: { $0.id == row.id }) else { return nil }
        let next = rows[(i + 1)...].first { $0.content != .list(.continueWatching) }
        return next.flatMap { Self.prefetches($0) ? $0 : nil }
    }

    private func warm(_ keys: [String], from items: [MetaPreview], model: AppModel) {
        guard !keys.isEmpty, !suspended else { return }
        let byKey = Dictionary(items.map { ($0.rowKey, $0) }, uniquingKeysWith: { a, _ in a })
        let width = AppModel.tilePosterSourceWidth(cardScale: model.profile.appearance.cardSize.scale, cap: nil)
        var tiles = 0
        var pictures = 0
        var addon: [MetaPreview] = []
        let now = Date()
        for key in keys {
            guard let m = byKey[key] else { continue }
            tiles += 1
            if let known = model.cachedTilePoster(for: m) {
                // A known addon address is an addon request (W4-2); a TMDB picture is not.
                if HomePosterPrefetchPlan.countsAsAddon(known), !addonSlot(now) { plan.forget(key); continue }
                if Self.warmDisk(known, width: width) { pictures += 1 }
                continue
            }
            if let p = m.poster, Self.warmDisk(p, width: width) { pictures += 1 }
            if model.tileAddonURL(for: m) != nil {
                if addonSlot(now) { addon.append(m) } else { plan.forget(key) }
            }
        }
        guard tiles > 0 else { return }
        tally.tiles(tiles, pictures: pictures)
        if !addon.isEmpty {
            let e = epoch
            model.warmTilePosters(addon, attempts: 1, report: { [weak self] t in
                guard let self, self.epoch == e else { return }
                self.tally.add(t)
                self.scheduleLog()
            })
        }
        scheduleLog()
    }

    /// One addon request may start now: the addon is not pausing after errors and the minute's budget has room.
    private func addonSlot(_ now: Date) -> Bool {
        AddonMetaCache.backoff.wait(now: now) == 0 && plan.takeAddon(now: now)
    }

    /// Detached disk warm-up of one poster picture; false for an unusable address.
    private static func warmDisk(_ url: String, width: Int) -> Bool {
        guard !url.isEmpty, let u = URL(string: url) else { return false }
        Task { await ImagePipeline.shared.warmDisk(u, neededWidth: width) }
        return true
    }

    /// One `poster` line per 30 s window with activity („Vorladen Startseite …“, `HomePosterPrefetchTally`).
    private func scheduleLog() {
        guard logTask == nil else { return }
        logTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.logWindowSeconds * 1_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.logTask = nil
            if let line = self.tally.take() { RemoteLog.info("poster", line) }
        }
    }
}
