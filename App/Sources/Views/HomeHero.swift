import SwiftUI
import UIKit
import PlayerCore

// Startseiten-Hero (Spec §2.2, §7a.1/§7a.2): gemeinsame Hintergrund- und Info-Ebene hinter dem ScrollView.
// Die Info zeigt die aktuelle Folie oder, solange der Fokus in den Reihen liegt, die fokussierte Kachel
// (b5r: nach mindestens 800 ms Ruhe, im Drück-Takt länger als der Takt, `BackdropRest`; Quellen vorladen danach, P3).
// Die Diashow pausiert, solange der Fokus in den Reihen liegt.

/// Fokus der Startseite. Kacheln melden sich über `set`, die Hero-Knöpfe über `leaveRows`.
@MainActor @Observable
final class HomeFocus {
    /// Card the hero shows while the focus is in the rows; nil: the slide stays (until the first card has rested).
    private(set) var item: MetaPreview?
    /// The card shown last; `item` again when the focus comes back to it (`HeroBackdropFollow.visible`).
    @ObservationIgnored private var lastItem: MetaPreview?
    /// Fokus liegt in den Reihen (nicht auf den Hero-Knöpfen).
    private(set) var inRows = false
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// Task 4.1a (F-A-12): rows that hold the focus, and the rest check after the last one lost it.
    @ObservationIgnored private var focusedRows: Set<UUID> = []
    @ObservationIgnored private var outside: Task<Void, Never>?
    /// P2 fix round: the page is covered (detail page, player, other tab); no rest check ends `inRows` meanwhile.
    @ObservationIgnored private var suspended = false
    /// Task 5.2 (`backdropFollowsFocus`): the backdrop and info follow the resting card; set by `HomeView` from the
    /// look. Off: the slide stays (the show pauses while the focus is in the rows), the prefetch still runs.
    @ObservationIgnored var followsBackdrop = false
    /// Task 5.2: at most one backdrop request per rest (PlayerCore `HeroBackdropFollow`).
    @ObservationIgnored private var follow = HeroBackdropFollow()
    /// Full-screen hero of „Stille Bühne“ that follows the focus: a folder's GIF plays behind the page, its tile stays
    /// still. Set by `HomeView`.
    var playsGIF = false
    /// GIF of the focused folder; `HeroBackdropGIF` waits, loads and plays it.
    private(set) var gif: BackdropGIF?

    func showGIF(_ new: BackdropGIF?) { if new != gif { gif = new } }

    /// The folder lost the focus (perhaps to a tile that never calls `set`).
    func dropGIF(of folderID: String) { if gif?.folderID == folderID { gif = nil } }

    /// Build 5 device test 1 (item 2): up from the first row was dropped; „Abspielen“ takes the focus (observed only
    /// by `HeroButtons`). the request also reaches a button row the lazy list builds again (within a second).
    private(set) var heroFocusRequest = 0
    /// Review N1: a request nobody claimed within a second expires.
    @ObservationIgnored private var heroFocusUntil: ContinuousClock.Instant?

    func requestHeroFocus() {
        heroFocusUntil = ContinuousClock.now + .seconds(1)
        heroFocusRequest &+= 1
    }

    /// True once per unexpired request (for the button row that applies it).
    func takeHeroFocusRequest() -> Bool {
        guard let until = heroFocusUntil else { return false }
        heroFocusUntil = nil
        return ContinuousClock.now < until
    }

    /// Build 5 (b5r): rest before the backdrop follows (800 ms, longer while the user presses in a rhythm).
    @ObservationIgnored private var rest = BackdropRest()

    /// W4 task 3 (4.3): base rest of the diagnosis switch „Hintergrund-Ruhe (Test)“ (`BackdropRestTest`, set by
    /// `HomeView`). The preload wait, the swap stamp (`hero.backdrop`) and the `ruckler` tag follow it. Logged when it
    /// changes; at the start only when it is not the standard 800 ms.
    var restBase: Int {
        get { rest.base }
        set {
            let base = BackdropRestTest.base(stored: newValue)
            // Review 1: always, a rebuilt `HomeView` starts a fresh focus at 800 while the static may hold another.
            FrameMeter.restBase = base
            guard base != rest.base else { return }
            rest = BackdropRest(base: base)
            RemoteLog.info("hero", "Test Hintergrund-Ruhe \(base) ms")
        }
    }

    /// Kachel hat den Fokus: Diashow sofort anhalten, Hintergrund erst nach der Ruhe von `BackdropRest` wechseln
    /// (b5r, device test 2: with 350 ms it swapped every 1–1.5 s while the user kept pressing right).
    /// Ein neuer Fokus bricht die Wartezeit ab; pro Ruhepause höchstens eine Log-Zeile.
    /// Build 4 follow-up 2 (P3): `onRest` (Quellen vorladen, Task 7) runs only after `FocusRest.prefetchMilliseconds`
    /// (1 s) of rest, b5r: never before the backdrop crossfade is over (rest + 0.6 s); and not for the short stops
    /// while browsing (the device log showed stops 0.5–0.8 s apart, each starting a search). Also when the backdrop already shows this tile
    /// (focus came back before its prefetch). A new focus or leaving the rows cancels both steps.
    /// Intended (P3 review M4): every return to the shown tile requests again after 1 s, so `keepStream` also promotes
    /// an entry that was prefetched already; harmless, do not skip the shown tile here.
    func set(_ m: MetaPreview, onRest: (() -> Void)? = nil) {
        if !inRows { inRows = true }
        let landed = ProcessInfo.processInfo.systemUptime   // W4-1: focus landed (start of `hero.backdrop`)
        pending?.cancel()
        pending = nil
        // W4 task 2 fix 1: a card the user passed is not loaded later (W4-6: nothing while pressing in a rhythm).
        // Preload fix P2: a backdrop preloaded for a card the user left before its swap leaves the memory cache.
        HeroBackdropPreloader.focusMoved(to: m.heroPicture)
        // Task 5.2: no token = nothing to show (option off, or this card is shown already): prefetch only.
        let token = follow.focus(m.id, follows: followsBackdrop)
        syncItem()
        let restMs: Int = rest.moved(at: landed, wantsSwap: token != nil)
        let restBase: Int = rest.base   // review 1: the stamp names the base this wait was computed with
        let stop = FocusRest.stop(alreadyShown: token == nil, backdropRest: restMs,
                                  fadeMilliseconds: HeroMetrics.backdropFadeMilliseconds)
        guard stop.backdropWait != nil || onRest != nil else { return }
        // W4 task 2 (4.1): the backdrop is preloaded part way into the rest; preload fix P1: 250 ms before the swap
        // (`BackdropRest.preloadWait`, at least 250 ms after the stop, at most the whole rest).
        let preloadWait: Int? = stop.backdropWait.map { rest.preloadWait(rest: $0) }
        pending = Task { [weak self] in
            if let wait = stop.backdropWait, let token {
                let early: Int = min(wait, preloadWait ?? wait)
                try? await Task.sleep(for: .milliseconds(early))
                guard !Task.isCancelled else { return }
                // Fix 2: capped at the whole rest, the swap loads it in the same tick; no preload to count.
                // Review 2: not while the page is covered (`suspend`).
                if early < wait, self?.suspended == false { HeroBackdropPreloader.preload(m.heroPicture) }
                try? await Task.sleep(for: .milliseconds(wait - early))
                guard !Task.isCancelled, let self else { return }
                if self.follow.rested(token) != nil {
                    // W4-1: stamp for `HeroPicture`, which logs `hero.backdrop` when the crossfade begins.
                    if let pic = m.heroPicture, let picURL = URL(string: pic) {
                        let cached = ImagePipeline.shared.cachedImage(picURL, target: .heroBackdrop, count: false) != nil
                        BackdropSwapStamp.last = (pic, landed, cached, restBase)
                        HeroBackdropPreloader.swapped(pic, inMemory: cached)
                    }
                    self.lastItem = m
                    self.syncItem()
                    // b5r: rest waited and how many cards of the burst got no swap (next device test).
                    let skipped: Int = self.rest.swapped()
                    let burst: String = skipped > 0 ? " · \(skipped) Karten davor ohne Wechsel" : ""
                    RemoteLog.info("hero", "Fokus-Hintergrund \(m.id) nach \(wait) ms Ruhe\(burst)")
                }
            }
            guard let onRest else { self?.pending = nil; return }
            try? await Task.sleep(for: .milliseconds(stop.prefetchWait))
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            onRest()
        }
    }

    private func syncItem() {
        let new = follow.visible != nil && follow.visible == lastItem?.id ? lastItem : nil
        if new != item { item = new }
    }

    /// Task 4.1a (F-A-12): a row gained or lost the focus. When no row holds it for 300 ms (sidebar, top bar, the
    /// button below the rows), the show runs again and the backdrop goes back to the slide.
    /// P2 fix round: any focus inside a row (card, placeholder, status tile, restore on return) counts as "in the
    /// rows", so the hero info collapses there too, not only once a loaded card calls `set`.
    func row(_ id: UUID, focused: Bool) {
        if focused {
            focusedRows.insert(id)
            outside?.cancel()
            outside = nil
            if !inRows { inRows = true }
            return
        }
        focusedRows.remove(id)
        checkOutside()
    }

    /// P2 fix round: the home page was covered (`onDisappear`). Rows report losing the focus as they go; the rest
    /// check waits for `resume`, so the page comes back as it was left (no expand behind the detail page).
    func suspend() {
        suspended = true
        outside?.cancel()
        outside = nil
        // W4 task 2 fix 4: no preload starts behind a detail page or after playback cleared the memory cache. The
        // pending swap and source prefetch keep running (review 2: the hero must match the card on return).
        HeroBackdropPreloader.dropWaiting()
    }

    /// P2 fix round: the home page is visible again; rows that still hold the focus report it on appear and
    /// cancel the check started here. They need more than 500 ms for that, so this check waits longer.
    func resume() {
        suspended = false
        checkOutside(returning: true)
    }

    private func checkOutside(returning: Bool = false) {
        guard !suspended, focusedRows.isEmpty, inRows, outside == nil else { return }
        outside = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(HomeOutsideRest.milliseconds(returning: returning)))
            guard !Task.isCancelled, let self else { return }
            self.outside = nil
            guard self.focusedRows.isEmpty, self.inRows else { return }
            RemoteLog.info("hero", "Fokus außerhalb der Reihen: Diashow läuft weiter")
            self.leaveRows()
        }
    }

    /// Fokus ist auf den Hero-Knöpfen: Diashow läuft wieder.
    func leaveRows() {
        pending?.cancel()
        pending = nil
        // W4 task 2: a running preload ends on its own; preload fix P2: unused preloaded backdrops are discarded.
        HeroBackdropPreloader.focusMoved(to: nil)
        follow.leave()
        rest.reset()
        showGIF(nil)
        if inRows { inRows = false }
        syncItem()
    }
}

/// A page lies on top of the home page. Known as soon as the page is pushed; `onDisappear` comes only after the
/// transition (and not at all when a second page follows at once), too late for the check of `HomeFocus.checkOutside`.
@MainActor @Observable final class HomeCover {
    static let shared = HomeCover()
    var covered = false
}

/// Tells `HomeFocus` about `HomeCover`; a view of its own, so the home page does not render again for it.
struct HomeCoverWatch: View {
    let focus: HomeFocus

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: HomeCover.shared.covered) { _, covered in
                if covered { focus.suspend() } else { focus.resume() }
            }
    }
}

/// Folien der Diashow (höchstens 8, aus der Hero-Quellreihe).
@MainActor @Observable
final class HeroSlides {
    private(set) var items: [MetaPreview] = []
    private(set) var index = 0
    /// Erste Ladung abgeschlossen.
    private(set) var loaded = false
    /// Task 4.1a (F-A-4): last load failed and there is nothing to show (status tile instead of slides).
    private(set) var failed = false
    /// Raised by the status tile: loads the hero source again.
    var retry = 0

    var current: MetaPreview? { items.isEmpty ? nil : items[min(index, items.count - 1)] }

    /// Phase of the hero frame: slides, still loading, failed or empty (status tile; the layout stays).
    var phase: HomeRowPhase { HomeRowPhase(loaded: loaded, failed: failed, count: items.count) }

    /// New slides; same IDs keep the show where it is (A-B-6: a background refresh does not restart it). A failed
    /// load keeps slides already shown.
    func set(_ new: [MetaPreview], failed loadFailed: Bool = false) {
        if loadFailed, new.isEmpty, !items.isEmpty { loaded = true; return }
        if new.map(\.rowKey) != items.map(\.rowKey) { items = new; index = 0 }
        failed = loadFailed && new.isEmpty
        loaded = true
    }

    static let emptyText = "Die Hero-Quelle hat gerade keine Einträge."

    func advance() {
        guard items.count > 1 else { return }
        index = (index + 1) % items.count
    }

    var next: MetaPreview? { items.count > 1 ? items[(index + 1) % items.count] : nil }

    /// Task 5.2: carousel left/right on the hero button, wrapping at both ends (PlayerCore `HeroCarousel`).
    func step(forward: Bool) {
        guard items.count > 1 else { return }
        index = HeroCarousel.step(index, count: items.count, forward: forward)
    }
}

enum HeroMetrics {
    /// Abstand des ScrollView (Knopfzeile + Reihen) von oben; darüber steht die Info-Ebene.
    static let listTop: CGFloat = 470
    static let logoHeight: CGFloat = 140
    /// Height of the meta line ("2018 · 1 h 37 min · FSK 0").
    static let metaLineHeight: CGFloat = 30
    /// Device test 1 (user decision): logo (or title) of the collapsed info when there is room ("about 100 instead
    /// of 140").
    static let compactLogoHeight: CGFloat = 100
    /// P2 (follow-up 2): smallest logo (or title) of the collapsed info; with less room the floor of the collapsed
    /// list top wins and the tallest row no longer fits whole (logged as "passt nicht").
    static let compactLogoMin: CGFloat = 80
    /// Device test 1: tighter gaps of the collapsed info (full info: `Theme.Space.m`).
    static let compactSpacing: CGFloat = Theme.Space.s
    /// Two lines of the overview (`.callout`, `lineLimit(2)`).
    static let overviewHeight: CGFloat = (UIFont.preferredFont(forTextStyle: .callout).lineHeight * 2).rounded(.up)
    /// Task 5.2: the hero pieces for PlayerCore (`HeroInfoMetrics`, today's tokens, measured overview).
    /// Review M2: every piece that has an app token is fed from it, so a token change cannot drift.
    static let infoMetrics: HeroInfoMetrics = {
        var m = HeroInfoMetrics.standard
        m.topInset = Theme.Space.s
        m.logo = logoHeight
        m.compactLogo = compactLogoHeight
        m.compactLogoMin = compactLogoMin
        m.spacing = Theme.Space.m
        m.compactSpacing = compactSpacing
        m.metaLine = metaLineHeight
        m.overview = overviewHeight
        m.ratings = ThemeBadge.TechSize.detail.height
        m.badges = ThemeBadge.TechSize.detail.height
        m.buttonRow = Theme.Layout.rowMinHeight + 2 * Theme.Space.s   // HeroButtons: button + vertical padding
        m.listPadding = listPadding
        m.fullscreenListTop = listTop
        m.frameGap = Theme.Space.m
        m.carouselGap = Theme.Space.l
        return m
    }()
    /// Top padding of the hero list content above the button row (`HomeView.heroHome`).
    static let listPadding: CGFloat = 24
    /// „Stille Bühne“ (page coordinates, the page starts at 157): logo field and its top at rest, list top at rest
    /// (button at 572 on screen), gap logo ↔ meta line, logo field while the focus is in the rows.
    static let stageLogo = CGSize(width: 640, height: 170)
    static let stageLogoTop: CGFloat = 143
    static let stageListTop: CGFloat = 379
    static let stageGap: CGFloat = 32
    static let stageCompactLogo = CGSize(width: 480, height: 72)
    /// Longest backdrop crossfade (today's 0.6 s; `motion.backdrop` standard is 0.7). The P3 prefetch rest (1 s)
    /// starts after the backdrop rest (b5r: `BackdropRest`, at least 800 ms) plus this fade.
    static let backdropFade: Double = Double(BackdropRest.fadeMilliseconds) / 1000
    /// The same fade in ms for `FocusRest.stop(alreadyShown:backdropRest:fadeMilliseconds:)`.
    static let backdropFadeMilliseconds: Int = BackdropRest.fadeMilliseconds
}

extension Folder {
    /// Id of the hero entry that stands for a folder.
    static func heroID(_ id: String) -> String { "folder:\(id)" }
}

extension Route {
    /// Anzeige-Eintrag für die Hero-Info, wenn diese Kachel fokussiert ist.
    var heroPreview: MetaPreview {
        switch self {
        case .detail(let m): m
        case .streams(let r): r.item
        case .folder(let f): MetaPreview(id: Folder.heroID(f.id), type: "folder", name: f.heroLettering ?? "",
                                         background: f.heroScene)
        case .collection(let id): MetaPreview(id: "collection:\(id)", type: "folder", name: id)
        case .person(let id, let name): MetaPreview(id: "person:\(id)", type: "person", name: name)
        }
    }
}

/// Vollbild-Hintergrund: das Bild (`HeroPicture`) unter den Verläufen nach links und unten.
struct HeroBackdrop: View {
    let url: String?
    var fallback: String? = nil

    var body: some View {
        ZStack {
            HeroPicture(url: url, fallback: fallback)
            HeroBackdropGIF()
            HeroScrim(fullscreen: true)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// GIF of the focused folder over the still picture, below the shade. Loads after a short rest, plays once the hero names
/// the folder (never under another title) and gives its frames back when the focus leaves or a page covers the home page.
private struct HeroBackdropGIF: View {
    @Environment(HomeFocus.self) private var focus: HomeFocus?
    @Environment(\.theme) private var theme
    @State private var loaded: Loaded?

    private struct Loaded { let gif: BackdropGIF; let image: UIImage }

    private var target: BackdropGIF? { HomeCover.shared.covered ? nil : focus?.gif }

    var body: some View {
        let target = target
        let shown = loaded.flatMap { l in
            l.gif == target && focus?.item?.id == Folder.heroID(l.gif.folderID) ? l.image : nil
        }
        ZStack {
            if let shown {
                AnimatedImageView(image: shown).ignoresSafeArea()
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .animation(theme.motion.gated(.easeOut(duration: 0.38)), value: shown != nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: target) { await load(target) }
        .onDisappear { loaded = nil }
    }

    private func load(_ gif: BackdropGIF?) async {
        loaded = nil
        guard let gif, let u = URL(string: gif.url) else { return }
        try? await Task.sleep(for: .milliseconds(BackdropGIF.restMilliseconds))
        guard !Task.isCancelled else { return }
        let image = await ImagePipeline.shared.animatedImage(u, maxPixels: GIFFramePlan.backdropMaxPixels, budget: GIFFramePlan.backdropBytes)
        guard !Task.isCancelled else { return }
        guard let image else {
            RemoteLog.info("bilder", "Vollbild-GIF nicht geladen (\(u.host ?? "?") \(u.lastPathComponent))")
            return
        }
        let px = image.images?.first?.size ?? image.size
        RemoteLog.info("bilder", "Vollbild-GIF spielt (\(image.images?.count ?? 1) Bilder, \(Int(px.width))×\(Int(px.height)), \(u.lastPathComponent))")
        loaded = Loaded(gif: gif, image: image)
    }
}

/// Verläufe nach links und unten, damit die Info lesbar bleibt (Vollbild und Karten, Task 5.2).
struct HeroScrim: View {
    /// Full screen: the shade stays strong up to the end of the overview (`HeroMetrics.infoWidth`, 0.53 of the screen),
    /// so its line ends reach 4.5 : 1 even on a white picture, and is gone right after it. A card keeps the old one.
    var fullscreen = false

    private var side: [Gradient.Stop] {
        fullscreen
            ? [.init(color: .black.opacity(0.85), location: 0), .init(color: .black.opacity(0.64), location: 0.35),
               .init(color: .black.opacity(0.54), location: 0.54), .init(color: .clear, location: 0.82)]
            : [.init(color: .black.opacity(0.85), location: 0), .init(color: .black.opacity(0.35), location: 0.45),
               .init(color: .clear, location: 0.7)]
    }

    var body: some View {
        ZStack {
            LinearGradient(stops: side, startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [.init(color: .clear, location: 0.3), .init(color: .black.opacity(0.6), location: 0.6),
                                   .init(color: .black.opacity(0.95), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
    }
}

/// W4 task 2 (4.1, user decision W4-6): preloads the resting card's backdrop (`ImageTarget.heroBackdrop`, TMDB
/// `original`, ≈ 7.9 MB in the memory cache) so the swap after the rest finds it decoded. One preload at a time
/// (PlayerCore `BackdropPreloadSlot`, only the newest request waits), and only from `HomeFocus.set` after
/// `BackdropRest.preloadWait`, so a press rhythm preloads nothing and the cache does not evict more. Every 30 s
/// window with activity logs one `bilder` line (`BackdropPreloadTally`: vorgeladen · genutzt · unterwegs · schon da ·
/// verworfen). Preload fix P2: when the focus leaves a card before the swap to its preloaded backdrop, that bitmap
/// leaves the memory cache (`ImagePipeline.discard`), unless a hero view shows or loads it, the slideshow prefetches
/// it as the next slide, or the focused card has it (`BackdropPreloadDiscard`); a running preload is let finish (a
/// `HeroPicture` may share it) and checked again then. `ExpandedPoster` (the expanded card, same `.heroBackdrop`
/// bitmap) relies on the swap removing its picture from `loaded` (`swapped`), so it is never a discard candidate.
@MainActor enum HeroBackdropPreloader {
    private static var slot = BackdropPreloadSlot()
    private static var tally = BackdropPreloadTally()
    private static var window: Task<Void, Never>?
    /// Pictures this preloader loaded lately (newest last), so a swap that uses one counts as `genutzt`.
    private static var loaded: [String] = []
    private static let windowSeconds = 30
    private static let loadedLimit = 4
    /// Preload fix P2: the picture of the card focused now (nil: the focus left the rows).
    private static var focused: String?
    /// Preload fix P2: running preloads the focus left; checked again when their load ends.
    private static var discardWhenDone: Set<String> = []
    /// Preload fix P2: pictures the `HeroPicture` views show or load now, with how many claims each (a view claims
    /// the picture it loads from the start of `load()`, fix round 1, and the one it shows).
    private static var wantedCounts: [String: Int] = [:]
    /// Fix round 1: the slideshow's next slide, prefetched by `HeroLayout` (may join a running preload).
    private static var nextSlide: String?

    private static var wanted: Set<String> {
        var w = Set(wantedCounts.keys)
        if let nextSlide { w.insert(nextSlide) }
        return w
    }

    /// Preloads `picture` unless it is in memory already (`schon da`) or is the running or waiting one.
    static func preload(_ picture: String?) {
        guard let picture, let u = URL(string: picture) else { return }
        if ImagePipeline.shared.cachedImage(u, target: .heroBackdrop, count: false) != nil {
            tally.alreadyThere()
            openWindow()
            return
        }
        guard let start = slot.request(picture) else { return }
        run(start)
    }

    /// The focus left the rows: the waiting request is dropped (a running one ends on its own).
    static func dropWaiting() { slot.dropWaiting() }

    /// Preload fix P2: the focus moved to a card with `picture` (nil: it left the rows). Drops the waiting request;
    /// every preloaded picture not swapped to leaves the memory cache unless it is shown or is `picture`. A running
    /// one finishes first (a `HeroPicture` may have joined the load).
    static func focusMoved(to picture: String?) {
        slot.dropWaiting()
        focused = picture
        for p in loaded where unwanted(p) {
            if slot.isRunning(p) { discardWhenDone.insert(p) } else { discard(p) }
        }
    }

    /// Preload fix P2: a `HeroPicture` claims `new` instead of `old` (nil: nothing); once for the picture it loads,
    /// once for the one it shows.
    static func claim(_ new: String?, instead old: String?) {
        guard new != old else { return }
        if let old, let n = wantedCounts[old] { wantedCounts[old] = n > 1 ? n - 1 : nil }
        if let new { wantedCounts[new, default: 0] += 1 }
    }

    /// Fix round 1: the slideshow prefetches `picture` as its next slide (nil: none).
    static func nextSlide(_ picture: String?) { nextSlide = picture }

    private static func unwanted(_ picture: String) -> Bool {
        BackdropPreloadDiscard.shouldDiscard(preloaded: picture, wanted: wanted, focused: focused)
    }

    /// Only when `picture` is still unwanted at this moment: removes it from the candidates and drops its bitmap.
    /// Decision and removal run in the same main-actor turn (`ImagePipeline.discard` is synchronous, no actor hop
    /// between them), and `verworfen` counts only a picture that was actually removed.
    private static func discard(_ picture: String) {
        discardWhenDone.remove(picture)
        // Fix round 2: a picture kept because something wants it stays in `loaded` (a later swap counts `genutzt`).
        guard unwanted(picture) else { return }
        loaded.removeAll { $0 == picture }
        guard let u = URL(string: picture), ImagePipeline.shared.discard(u, target: .heroBackdrop) else { return }
        tally.discarded()
        openWindow()
    }

    /// The backdrop followed the focus to `picture`; `inMemory`: its bitmap was decoded already at the swap.
    /// Final review F2: a preload of `picture` still running at the swap counts as `unterwegs` (`HeroPicture` joins
    /// that load, `inFlight`), not as unused.
    static func swapped(_ picture: String, inMemory: Bool) {
        slot.dropWaiting(picture)   // fix 3: the backdrop loads it itself, it never counts as `vorgeladen`
        discardWhenDone.remove(picture)
        guard let i = loaded.firstIndex(of: picture) else { return }
        loaded.remove(at: i)
        if inMemory {
            tally.shown(preloaded: true)
            openWindow()
        } else if slot.isRunning(picture) {
            tally.joinedInFlight()
            openWindow()
        }
    }

    private static func run(_ picture: String) {
        guard let u = URL(string: picture),
              ImagePipeline.shared.cachedImage(u, target: .heroBackdrop, count: false) == nil else {
            // A waiting one may have been loaded by the backdrop itself meanwhile.
            if let next = slot.finished() { run(next) }
            return
        }
        tally.started()
        openWindow()
        loaded.append(picture)
        if loaded.count > loadedLimit { loaded.removeFirst(loaded.count - loadedLimit) }
        Task {
            // Awaits the load (`prefetch` returns at once), so the slot is busy until the bitmap is decoded. A
            // `HeroPicture` load of the same address joins this one (`inFlight`).
            _ = await ImagePipeline.shared.image(u, target: .heroBackdrop)
            // Preload fix P2: the focus left this card while it loaded; still neither shown nor focused: discard.
            if discardWhenDone.remove(picture) != nil, loaded.contains(picture) { discard(picture) }
            if let next = slot.finished() { run(next) }
        }
    }

    private static func openWindow() {
        guard window == nil else { return }
        window = Task {
            try? await Task.sleep(for: .seconds(windowSeconds))
            window = nil
            if let line = tally.take() { RemoteLog.info("bilder", line) }
        }
    }
}

/// W4-1: the last focus-driven backdrop switch (picture, uptime the focus landed, bitmap in memory, base rest in ms);
/// `HeroPicture` reads and clears it when the crossfade begins (`hero.backdrop`).
@MainActor enum BackdropSwapStamp {
    static var last: (url: String, landed: TimeInterval, cached: Bool, base: Int)?
}

/// Hero-Bild; das neue Bild wird erst geladen und dann übergeblendet (`motion.backdrop`, höchstens 0,6 s wie
/// bisher; Bewegung aus: ohne Überblendung). Task 5.2: shared by full screen, banner, carousel card and the
/// carousel's next title (`logs` false: no `bilder: Hintergrund` line for that one). Always `ImageTarget.heroBackdrop`
/// (1920×1080 px), so every variant hits the same cache entry and the slide prefetch.
/// When the picture does not load, the poster (`fallback`) or an empty background replaces the previous title's picture;
/// once the network is back the picture is tried again.
struct HeroPicture: View {
    let url: String?
    var fallback: String? = nil
    var logs = true
    @Environment(\.theme) private var theme
    @State private var shown: Shown?
    /// „Stille Bühne“: the previous picture stays below while the new one fades in. SwiftUI takes the old one away at
    /// once, so without it the page flashes black between two titles.
    @State private var under: Shown?
    /// Preload fix, fix round 1: the address `load()` works on, claimed before its await (it may join a running
    /// preload, which must not be discarded under it).
    @State private var loading: String?
    /// Raised when the network comes back while this view does not show `url`.
    @State private var retry = 0

    private struct LoadKey: Equatable { var url: String?; var fallback: String?; var retry: Int }

    private struct Shown: Equatable {
        let url: String
        let image: UIImage
    }

    private var fade: Animation? {
        theme.motion.heroPicture(limit: HeroMetrics.backdropFade)
    }

    var body: some View {
        ZStack {
            Color.black
            if let under { picture(under).transition(.identity) }
            if let shown { picture(shown).id(shown.url).transition(.opacity) }
        }
        .allowsHitTesting(false)
        .task(id: LoadKey(url: url, fallback: fallback, retry: retry)) { await load() }
        .onReceive(NetworkReturn.shared.$generation.dropFirst()) { _ in
            if url != nil, shown?.url != url { retry += 1 }
        }
        // Covered (detail page, playback): do not pin the backdrop bitmap outside the cache budget. P3 review 2 (M2):
        // since device test 1 it is ≈ 7.9 MiB, below `RemoteImage.releaseBytes`, so it is released without a size
        // check. On return `.task(id:)` runs again and takes it from the memory cache (`aus Speicher` in the
        // `bilder: Hintergrund` line) or the URLCache.
        .onDisappear { show(nil); claimLoading(nil) }
    }

    private func picture(_ p: Shown) -> some View {
        Color.clear
            .overlay { Image(uiImage: p.image).resizable().aspectRatio(contentMode: .fill) }
            .clipped()
    }

    /// Crossfade to `new`; on the stage the old bitmap is let go once the new one covers it.
    private func crossfade(to new: Shown) {
        guard theme.stage, let fade else { withAnimation(fade) { show(new) }; return }
        under = shown
        withAnimation(fade) { show(new) } completion: { if shown == new { under = nil } }
    }

    /// Preload fix P2: every change of the shown picture goes through here, so the preloader never discards it.
    private func show(_ new: Shown?) {
        HeroBackdropPreloader.claim(new?.url, instead: shown?.url)
        if new == nil { under = nil }
        shown = new
    }

    /// Fix round 1: claims the address being loaded (released on an address change or when the view disappears).
    private func claimLoading(_ new: String?) {
        HeroBackdropPreloader.claim(new, instead: loading)
        loading = new
    }

    /// W4-1: `hero.backdrop` for a focus-driven switch to `s` (the stamp is used once; other pictures log nothing).
    private func logBackdropSwap(_ s: String) {
        let stamp = BackdropSwapStamp.last
        guard let ms = BackdropSwapTiming.ms(stampedURL: stamp?.url, landedUptime: stamp?.landed, url: s,
                                             shownUptime: ProcessInfo.processInfo.systemUptime), let stamp else { return }
        BackdropSwapStamp.last = nil
        RemoteLog.metric(.heroBackdrop, ms: ms, fields: ["cache": stamp.cached ? "ja" : "nein", "ruhe": String(stamp.base)])
    }

    private func load() async {
        let addresses = TilePosterChoice.candidates([url, fallback])
        for s in addresses {
            if await load(s) || Task.isCancelled { return }
            if logs { TilePosterLog.note(url: s, next: s == addresses.last ? "kein Bild" : "Poster", kind: "Hintergrund") }
        }
        // No address, or none of them loads: never keep the picture of another title.
        claimLoading(nil)
        withAnimation(fade) { show(nil) }
    }

    /// True once `s` is on screen; false when it does not load (or the load was cancelled).
    private func load(_ s: String) async -> Bool {
        claimLoading(s)
        guard let u = URL(string: s) else { return false }
        if shown?.url == s { return true }
        let target = ImageTarget.heroBackdrop   // P3 device test 1: at most 1920×1080 px (user decision)
        let started = ContinuousClock.now
        // Speichercache-Treffer nach dem Freigeben (Rückkehr): sofort, ohne Überblendung.
        if shown == nil, let hit = ImagePipeline.shared.cachedImage(u, target: target) {
            show(Shown(url: s, image: hit))
            if logs { logBackdropSwap(s) }
            if logs { PictureArrivalLog.backdrop.note(hit, fromMemory: true, waitMs: 0, fades: false) }   // P3
            return true
        }
        // P3: from memory or loaded (disk/network + decode), and how long until the crossfade starts.
        let inMemory = ImagePipeline.shared.cachedImage(u, target: target, count: false) != nil
        guard let img = await ImagePipeline.shared.image(u, target: target), !Task.isCancelled else { return false }
        let waited = Metric.ms(started.duration(to: ContinuousClock.now))
        if logs { PictureArrivalLog.backdrop.note(img, fromMemory: inMemory, waitMs: waited, fades: true) }
        if logs { logBackdropSwap(s) }
        crossfade(to: Shown(url: s, image: img))
        return true
    }
}

/// Erste Zeile im ScrollView: [▶ Abspielen] [Details] und die Diashow-Punkte.
/// Fokus von den Reihen nach oben landet immer auf „Abspielen“ (eigene Fokus-Sektion mit Vorgabe).
struct HeroButtons: View {
    @Environment(AppModel.self) var model
    @Environment(\.navigate) private var navigate
    @Environment(HomeFocus.self) private var focus
    @Environment(\.theme) private var theme
    let slides: HeroSlides
    /// Wave F-j: the button row gains (true) or loses (false) focus; it is the top edge of the home page.
    var onFocusChange: ((Bool) -> Void)? = nil
    /// Task 5.2: leading inset (full screen: `Theme.Space.edge`; banner and carousel: inside the card).
    var leading: CGFloat = Theme.Space.edge
    /// Task 5.2 (`heroStyle` karussell): left on „Abspielen“ / right on „Details“ switches the title.
    var carousel = false
    @FocusState private var field: Field?
    @State private var starting = false
    /// Task 5.2: when the focus last moved inside the row; a move command right after it was that focus move, not a
    /// carousel step at the row's end (the order of focus update and move command is not guaranteed).
    @State private var fieldMoved = ContinuousClock.now
    /// Review N4: the running claim of a hero focus request (re-asserts „Abspielen“ for a short while).
    @State private var heroClaim: Task<Void, Never>?

    enum Field: Hashable { case play, watchlist, details, next }

    private var stage: Bool { theme.cards.home.stage }

    @ViewBuilder private var buttons: some View {
        if stage { stageButtons } else { classicButtons }
    }

    /// „Stille Bühne“: the main capsule says where it goes on; watchlist, details and the next title beside it.
    private var stageButtons: some View {
        HStack(spacing: StageMetrics.gap) {
            Button { slides.phase == .failed ? retryHero() : play() } label: {
                StageLabel(slides.phase == .failed ? "Erneut laden" : starting ? "Wird geladen …" : playLabel,
                           symbol: slides.phase == .failed ? "arrow.clockwise" : "play.fill")
            }
            .buttonStyle(StageButtonStyle(kind: .main))
            .focused($field, equals: .play)
            if let m = slides.current {
                StageWatchlistButton(item: m).focused($field, equals: .watchlist)
                Button { navigate(.detail(m)) } label: { Label("Details", systemImage: ActionSymbol.detail) }
                    .buttonStyle(StageButtonStyle(kind: .circle, name: "Details"))
                    .focused($field, equals: .details)
            }
            if slides.items.count > 1 {
                Button { slides.advance() } label: {
                    HStack(spacing: 14) {
                        Text("\(slides.index + 1) von \(slides.items.count)").monospacedDigit()
                        Image(systemName: "chevron.right").imageScale(.small)
                    }
                }
                .buttonStyle(StageButtonStyle(kind: .tall))
                .focused($field, equals: .next)
                .accessibilityLabel("Nächster Titel, \(slides.index + 1) von \(slides.items.count)")
                .padding(.leading, StageMetrics.gap)
            }
            Spacer(minLength: 0)
        }
        .padding(.bottom, StageMetrics.nameRoom - Theme.Space.s)
    }

    private var playLabel: String {
        StagePage.playLabel(slides.current.flatMap { model.progress.cardState(itemID: $0.id) })
    }

    var body: some View {
        buttons
        .padding(.leading, leading)
        .padding(.trailing, Theme.Space.edge)
        .padding(.vertical, Theme.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onMoveCommand(perform: moveAction)
        .focusSection()
        .defaultFocus($field, .play, priority: .userInitiated)
        // Die App-Akzentfarbe (RootView .tint) färbte beide Knöpfe blau; Welle F-i: Token-Knöpfe (ThemeActionButtonStyle).
        .tint(Color?.none)
        .onChange(of: field) { _, f in
            if f != nil { focus.leaveRows() }
        }
        .onChange(of: field != nil) { _, f in onFocusChange?(f) }
        .onChange(of: field) { fieldMoved = ContinuousClock.now }
        // Back from a pushed page with the focus state unchanged: report it again.
        .onAppear {
            if field != nil { onFocusChange?(true) }
            claimHeroFocusRequest()
        }
        .onChange(of: focus.heroFocusRequest) { claimHeroFocusRequest() }
        .onDisappear {
            onFocusChange?(false)
            heroClaim?.cancel()   // review N4: no late claim on a page that went away
            heroClaim = nil
        }
        .task { await claimLaunchFocus() }
    }

    private var classicButtons: some View {
        HStack(spacing: Theme.Space.l) {
            Button { slides.phase == .failed ? retryHero() : play() } label: {
                // Task 4.1a (F-A-4): failed hero source → the play button is the status tile "erneut laden".
                if slides.phase == .failed {
                    Label("Erneut laden", systemImage: "arrow.clockwise")
                } else {
                    Label(starting ? "Wird geladen …" : "Abspielen", systemImage: "play.fill")
                }
            }
            .focused($field, equals: .play)
            .buttonStyle(ThemeActionButtonStyle())
            Button { if let m = slides.current { navigate(.detail(m)) } } label: {
                Label("Details", systemImage: ActionSymbol.detail)
            }
            .focused($field, equals: .details)
            .buttonStyle(ThemeActionButtonStyle())
            Spacer(minLength: Theme.Space.xl)
            if slides.items.count > 1 {
                HStack(spacing: Theme.Space.s) {
                    ForEach(slides.items.indices, id: \.self) { i in
                        Circle().fill(.white.opacity(i == slides.index ? 1 : 0.35))
                            .frame(width: 12, height: 12)
                    }
                }
                .animation(theme.motion.gated(.easeInOut(duration: 0.3)), value: slides.index)
            }
        }
    }

    /// Kaltstart: „Abspielen“ holt sich den ersten Fokus selbst (siehe `LaunchFocus`). Verliert es ihn, bevor er
    /// 300 ms gehalten hat, war das die Seitenleiste → zurückholen. Der Anspruch endet nur, wenn „Abspielen“ den Fokus
    /// 300 ms hält, der Fokus in den Reihen war oder das Startfenster vorbei ist. Ein Wegdrücken danach ist gewollt:
    /// die Knopfzeile greift nie mehr ein.
    private func claimLaunchFocus() async {
        guard !LaunchFocus.done else { return }
        let deadline = LaunchFocus.deadline ?? ContinuousClock.now + LaunchFocus.window
        LaunchFocus.deadline = deadline
        if LaunchFocus.shownAt == nil { LaunchFocus.shownAt = ContinuousClock.now }
        var heldSince: ContinuousClock.Instant?
        while !Task.isCancelled, !LaunchFocus.done, ContinuousClock.now < deadline {
            if focus.inRows { LaunchFocus.finish("Fokus in den Reihen", way: "reihen"); return }
            switch field {
            case nil:
                if heldSince != nil { RemoteLog.info("fokus", "Start: Fokus vor dem Halten verloren, zurückholen") }
                heldSince = nil
                field = .play
            case .play:
                let since = heldSince ?? ContinuousClock.now
                heldSince = since
                if LaunchFocus.firstPlayFocus == nil { LaunchFocus.firstPlayFocus = since }
                if ContinuousClock.now - since >= LaunchFocus.hold {
                    LaunchFocus.finish("Abspielen hält den Fokus", way: "hero", usableAt: since); return
                }
            case .details, .watchlist, .next:
                heldSince = nil
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Fenster vorbei: bedienbar seit dem ersten Fokus auf „Abspielen“, sonst seit die Knopfzeile erschien.
        if !LaunchFocus.done, ContinuousClock.now >= deadline {
            LaunchFocus.finish("Startfenster vorbei", way: "fenster",
                               usableAt: LaunchFocus.firstPlayFocus ?? LaunchFocus.shownAt ?? ContinuousClock.now)
        }
    }

    /// Build 5 device test 1 (item 2): a dropped up press in the first row hands the focus to „Abspielen“.
    /// Review N4: on a button row built (or scrolled into view) in the same pass the focus engine can drop the
    /// assignment, so it is repeated (`FocusClaim`, at most half a second). b6 review 3: the claim ends as soon as the
    /// focus moved anywhere else meanwhile (the user went on in the rows), so it never pulls the focus back.
    private func claimHeroFocusRequest() {
        guard focus.takeHeroFocusRequest() else { return }
        heroClaim?.cancel()
        heroClaim = Task { @MainActor in
            let outcome = await FocusClaim.run(endsOnMove: true, held: { field != nil }, assign: { field = .play })
            switch outcome {
            case .held(let n) where n > 1: RemoteLog.info("fokus", "Abspielen nach \(n) Versuchen fokussiert")
            case .held, .cancelled: break
            case .movedAway: RemoteLog.info("fokus", "Abspielen: Anspruch beendet, Fokus woanders hin bewegt")
            case .gaveUp: RemoteLog.info("fokus", "Abspielen: Fokus nach \(FocusClaim.tries) Versuchen nicht übernommen")
            }
        }
    }

    /// Task 5.2: only the carousel listens to left/right (other styles keep the plain focus moves).
    private var moveAction: ((MoveCommandDirection) -> Void)? {
        guard carousel else { return nil }
        return { carouselMove($0) }
    }

    /// Task 5.2: carousel step at the row's ends (nothing focusable lies beyond them; the next title is a picture).
    /// Rules in PlayerCore `HeroCarousel.step(for:at:sidebar:)` (review I3): never up/down, a move inside the row is
    /// a focus move only, with the sidebar navigation left on „Abspielen“ reaches the sidebar.
    private func carouselMove(_ direction: MoveCommandDirection) {
        guard carousel, slides.items.count > 1, let move = Self.move(direction) else { return }
        guard fieldMoved.duration(to: ContinuousClock.now) > .milliseconds(150) else { return }
        let button: HeroCarousel.Button? = field.map { $0 == .play ? .first : .last }
        // Integration build 5 (review b5a2 R5): the navigation of the look (Task 5.6), as the tab view draws it.
        let sidebar: Bool = theme.chrome.navigation == .seitenleiste
        guard let forward = HeroCarousel.step(for: move, at: button, sidebar: sidebar) else { return }
        slides.step(forward: forward)
        let title = slides.current?.name ?? "?"
        RemoteLog.info("hero", "Karussell \(forward ? "vor" : "zurück") → \(title) (\(slides.index + 1)/\(slides.items.count))")
    }

    private static func move(_ d: MoveCommandDirection) -> HeroCarousel.Move? {
        switch d {
        case .left: return .left
        case .right: return .right
        case .up: return .up
        case .down: return .down
        @unknown default: return nil
        }
    }

    private func retryHero() {
        RemoteLog.info("hero", "Hero-Quelle erneut laden")
        slides.retry += 1
    }

    private func play() {
        guard !starting, let m = slides.current else { return }
        starting = true
        let start = VisiblePage.stamp
        Task {
            let r = await model.quickPlayRequest(for: m)
            starting = false
            // F-A-1: the user opened another page or tab while waiting → no late jump into the source list.
            guard VisiblePage.mayNavigate(from: start, "hero Abspielen \(m.name)") else { return }
            guard let r else {
                model.lastError = "Abspielen nicht möglich: keine IMDb-ID für \(m.name)."
                return
            }
            RemoteLog.info("hero", "Abspielen \(m.name) → \(r.id)\(r.resumeLastSource ? " (letzte Quelle)" : "")")
            navigate(.streams(r))
        }
    }
}

/// Erster Fokus nach dem Kaltstart. Die Seitenleiste (`.sidebarAdaptable`, tvOS 18) nimmt sich beim ersten
/// Fokusdurchlauf den Fokus und klappt auf; `.defaultFocus` der Startseite greift dabei nicht.
/// Gilt einmal pro App-Lauf; das Fenster beginnt mit dem ersten Erscheinen der Knopfzeile und überdauert
/// einen Neuaufbau der Startseite in dieser Zeit.
@MainActor enum LaunchFocus {
    static let window: Duration = .milliseconds(2500)
    /// So lange muss „Abspielen“ den Fokus halten, dann gilt der Start als erledigt.
    static let hold: Duration = .milliseconds(300)
    static var deadline: ContinuousClock.Instant?
    /// Task 1.8: erstes Erscheinen der Knopfzeile und erster Fokus auf „Abspielen“ (für `start.usable`).
    static var shownAt: ContinuousClock.Instant?
    static var firstPlayFocus: ContinuousClock.Instant?
    private(set) static var done = false

    static func finish(_ reason: String, way: String, usableAt: ContinuousClock.Instant = ContinuousClock.now) {
        guard !done else { return }
        done = true
        RemoteLog.info("fokus", "Start: \(reason)")
        RemoteLog.startUsable(way, at: usableAt)   // Task 1.8: once per start (other screens: RootView, HomeView)
    }
}

extension ImageTarget {
    /// Vollbild-Hintergrund (1920×1080 Punkte × Bildschirmfaktor; auf 4K also 3840 px breit), Welle C-b #16.
    /// No caller on this branch since device test 1 (P3): the home hero, its slide prefetch and the expanded card use
    /// `ImageTarget.heroBackdrop` (1920×1080 px). Kept only so concurrent branches that still call it keep compiling;
    /// remove once they are merged. A new caller would split the hero's cache entry again.
    static func fullScreen(scale: CGFloat) -> ImageTarget {
        ImageTarget(points: 1920, 1080, scale: Double(scale), fit: false) ?? ImageTarget(width: 1920, height: 1280, fit: false)
    }
}

/// Review N4 (b6): a focus assignment the focus engine can drop (a view built or scrolled into view in the same
/// pass). Assigns after one main-queue hop and then every 100 ms until `held` holds, at most `tries` times (the last
/// check at 500 ms). `endsOnMove`: the claim ends when any focus update came in that did not reach the target (the
/// user moved on), so a late retry never steals the focus.
@MainActor enum FocusClaim {
    enum Outcome: Equatable {
        /// Held at this check (0 = before the first assignment, 1 = after it).
        case held(Int)
        case movedAway, gaveUp, cancelled
    }

    static let tries = 5

    static func run(endsOnMove: Bool, held: () -> Bool, assign: () -> Void) async -> Outcome {
        let updates = FocusUpdateCount()
        defer { updates.stop() }
        for attempt in 0...tries {
            if attempt == 0 {
                await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
            } else {
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled else { return .cancelled }
            if held() { return .held(attempt) }
            if endsOnMove, updates.count > 0 { return .movedAway }
            guard attempt < tries else { break }
            assign()
        }
        return .gaveUp
    }
}

/// Counts focus updates (`UIFocusSystem.didUpdateNotification`) from its creation until `stop()`.
@MainActor private final class FocusUpdateCount {
    private(set) var count = 0
    private var token: NSObjectProtocol?

    init() {
        token = NotificationCenter.default.addObserver(forName: UIFocusSystem.didUpdateNotification, object: nil,
                                                       queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.count += 1 }
        }
    }

    func stop() {
        if let token { NotificationCenter.default.removeObserver(token) }
        token = nil
    }
}
