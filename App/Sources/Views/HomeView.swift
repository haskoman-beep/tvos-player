import SwiftUI
import PlayerCore

/// Startseite. Langer Druck auf eine Kachel → Kontextmenü der Reihe („Reihe bearbeiten“, „Ganz nach oben“, „Ausblenden …“);
/// geordnet wird im Verwalter „Reihen & Collections“ (Welle F-b2, Plan §2.5), nicht mehr im Vollbild-Editor.
/// Mit Hero (Spec §7a.1): hinten Hintergrund + Info des angezeigten Titels, darüber der ScrollView mit
/// Knopfzeile und Reihen. Angezeigt wird die Diashow-Folie oder, solange der Fokus in den Reihen liegt, die Kachel.
struct HomeView: View {
    @Environment(AppModel.self) var model
    @State private var focus = HomeFocus()
    /// This page in the frame meter.
    @State private var meterID = UUID()
    /// Verwalter öffnen (Kontextmenü, Knopf unten, leere Startseite).
    @State private var manager: ManagerTarget?
    /// Rückfrage „Ausblenden“ aus dem Kontextmenü.
    @State private var hideCandidate: HomeRow?
    /// Welle F-f: Rückfrage „Löschen“ aus dem Kontextmenü.
    @State private var deleteCandidate: HomeRow?
    @State private var slides = HeroSlides()
    /// Welle C-b (#19): Fokus-Gedächtnis je Reihe; verdeckt, solange eine andere Seite darüber liegt.
    @State private var rowFocus = HomeRowFocusMemory()
    /// Wave F-j: top edge of the page, tab bar request and focus log.
    @State private var topWatch = HomeTopEdgeWatch()
    /// Build 3 device test: row whose heading is being snapped to the list's top edge (focus inside it).
    @State private var headingRow: UUID?
    /// Task 4.1a (F-A-3): focus target after a context-menu action (claimed by the row or the action button).
    @State private var focusTarget = HomeFocusTarget()
    /// Task 4.1a (F-A-11): rows holding the focus (launch claim of the page without hero).
    @State private var focusedRows: Set<UUID> = []
    /// P2 (follow-up 2): collapsing hero info while the focus is in the rows (read by `HeroListFrame` and `HeroLayout`).
    @State private var collapse = HeroCollapse()
    @Environment(\.theme) private var theme
    /// Integration build 5 (review b5a1 I1): diagnosis switch „alte Karte“ (Build 4 cards); the list bands and the
    /// collapsed list top measure the rows as `HomeRowView` draws them.
    @AppStorage(CardDiagnostics.oldCardKey) private var oldCard = false
    /// W4 task 3 (4.3): diagnosis switch „Hintergrund-Ruhe (Test)“ (800 / 600 / 400 ms, device A/B).
    @AppStorage(BackdropRestTest.key) private var restTest = BackdropRest.baseMilliseconds

    var body: some View {
        let layout = model.profile.home
        let appearance = model.profile.appearance
        let hero = layout.heroSource(appearance)
        let rows = model.homeRows
        // Task 4.1a (F-A-4): a failed or empty hero source keeps the hero layout (status in the hero frame); switching
        // the whole layout rebuilt every row and lost the focus.
        // Task 5.2: hero style, info and title from the look (`aus` = no hero source, `Profile.themeLook`).
        let look = model.profile.themeLook.home
        let showsHero = HomeTopEdge.showsHero(look.heroStyle, hasHeroSource: hero != nil)
        let edge = HomeTopEdge.topmost(heroStyle: look.heroStyle, hasHeroSource: hero != nil, rowCount: rows.count,
                                       layoutEmpty: layout.rows.isEmpty)
        // CI (Xcode 26.3) could not type-check the whole chain in one expression: content, page lifecycle, data and
        // confirmations are separate steps (same modifiers, same order).
        let page = pageLifecycle(pageContent(rows, showsHero: showsHero, look: look),
                                 showsHero: showsHero, look: look, edge: edge)
        return pageConfirmations(pageEmptyRows(pageData(page, hero: hero, rows: rows), rows: rows))
    }

    /// With hero: the hero page; without: the row list alone.
    private func pageContent(_ rows: [HomeRow], showsHero: Bool, look: LookHome) -> some View {
        Group {
            if showsHero {
                heroHome(rows, look: look)
            } else {
                ScrollViewReader { proxy in
                    // Wave F-m: focus scrolling stops a card's frame at the list's edges, the lift reaches past them.
                    // The list is inset by the lift at the top and at the bottom and draws into that room; the mask
                    // keeps the old top clip line (review F-m I3: nothing in the overscan or the bar area) and lets
                    // the bottom room show. Bottom at least the safe area (review M2: overscan on some TVs).
                    let room = listBottomRoom(rows)
                    let bottom = max(room, Self.bottomSafeArea)
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: rowGap) { rowList(rows, hero: false) }
                            .padding(.top, max(0, 40 - room))
                            .padding(.bottom, 40)
                            .coordinateSpace(.named(HomeTopEdgeWatch.contentSpace))   // S5: row frames
                            // b8 review 3: frames of rows no longer on the page are dropped.
                            .onChange(of: rows.map(\.id), initial: true) { _, ids in topWatch.keepRows(ids) }
                            .id(HomeTopEdgeWatch.topID)
                            // Wave F-m R2: the tab bar guard binds the bar to this list, not to a tall row.
                            .background(alignment: .topLeading) { PageScrollViewProbe() }
                    }
                    .modifier(TopEdgeScroll(watch: topWatch, proxy: proxy))
                    .scrollClipDisabled()
                    .mask(alignment: .top) { Color.black.padding(.top, -room).padding(.bottom, -bottom).padding(.horizontal, -Theme.Space.edge) }
                    .padding(.top, room)
                    .padding(.bottom, bottom)
                    .ignoresSafeArea(edges: .bottom)
                }
                .task { await claimLaunchFocusWithoutHero(rows) }
            }
        }
    }

    /// Row focus memory, tab bar request, start/hero/rest/navigation logs and the appear/disappear bookkeeping.
    private func pageLifecycle(_ content: some View, showsHero: Bool, look: LookHome, edge: HomeTopEdge) -> some View {
        content
            .environment(\.homeRowFocusMemory, rowFocus)
            .background { HomeTabBarRequest(watch: topWatch) }
            .background { HomeCoverWatch(focus: focus) }
            // Task 1.8: start page without hero (none configured or no slides): usable as soon as it shows; with a hero
            // the button row reports `start.usable` (`LaunchFocus`).
            .onChange(of: showsHero, initial: true) { _, hero in if !hero { RemoteLog.startUsable("ohneHero") } }
            // Task 5.2: the hero variant in use (once per change) and whether the backdrop follows the focus.
            .onChange(of: HeroStyleKey(look, stage: theme.stage), initial: true) { _, k in
                focus.followsBackdrop = k.follows
                focus.playsGIF = k.stage && k.follows && k.style == .vollbild
                RemoteLog.info("hero", k.line)
            }
            // W4 task 3: the backdrop rest variant of the diagnosis switch (logged by `HomeFocus.restBase`).
            .onChange(of: restTest, initial: true) { _, ms in focus.restBase = ms }
            // Integration build 5 (review b5a2 R5): the navigation of the look (Task 5.6), as the tab view draws it.
            .onChange(of: "\(edge.rawValue)|\(theme.chrome.navigation.rawValue)", initial: true) {
                topWatch.configure(edge: edge, navigation: theme.chrome.navigationStyle)
            }
            .onAppear {
                rowFocus.state.covered = false
                focus.resume()   // P2 fix round: the F-A-12 rest check runs again
                HomePosterPrefetcher.shared.resume()   // W4 (4.2)
                topWatch.start()
                topWatch.onFailedMove = { up, row in rescueFailedMove(up: up, from: row) }
                topWatch.onBarReturn = { focusTarget.request(.row($0)) }
                // Phase 0a.1: row titles for the row jump diagnosis (log lines only).
                topWatch.rowTitle = { id in
                    model.profile.home.rows.first { $0.id == id }.map { model.homeRowTitle($0.content) } ?? "?"
                }
                FrameMeter.appeared(.home, id: meterID)   // S1: frame meter while focus moves on this page
            }
            .onDisappear {
                VisiblePage.covered()   // F-A-1: the manager is outside the path; a late hero jump is dropped too
                rowFocus.state.covered = true
                focus.suspend()   // P2 fix round: no expand of the hero info behind the detail page
                HomePosterPrefetcher.shared.suspend()   // W4 (4.2): no poster prefetch behind a covering page
                topWatch.stop()
                topWatch.onFailedMove = nil   // review N5
                topWatch.onBarReturn = nil
                topWatch.onMoveAfterRescue = nil
                topWatch.rowTitle = nil
                FrameMeter.disappeared(id: meterID)
                focusTarget.drop("verworfen, Startseite verlassen")   // review I1
            }
    }

    /// „Stille Bühne“ opens with the title started last.
    private var stageLead: MetaPreview? {
        theme.cards.home.stage ? model.progress.continueWatching().first?.item : nil
    }

    /// Hero slides, row preload, prefetch rows and the manager.
    private func pageData(_ page: some View, hero: HomeRow?, rows: [HomeRow]) -> some View {
        page
            // Task 4.1a (F-A-4, A-B-6): the catalog stamp of the source is part of the key, so the slides follow a
            // background refresh and a failed source tries again at the next `catalogWake`; `retry` is the status tile.
            .task(id: hero.map { "\($0.id)|\($0.content.key)\(model.catalogStamp($0.content))|h\(slides.retry)|\(stageLead?.id ?? "")" } ?? "-") {
                guard let hero else { return }
                guard case .list(let s) = hero.content else { slides.set([]); return }
                let r = await model.homeRowItems(s)   // same shared load as the row (heroItems without the failure)
                // Abgebrochene Ladung (Neuaufbau beim Start, Katalog -999) liefert []: nicht als „kein Hero“ werten.
                guard !Task.isCancelled else { return }
                slides.set(StagePage.slides(last: stageLead, source: RowItems.deduped(r.items)), failed: r.failed)
                RemoteLog.info("hero", "\(slides.items.count) Folien\(slides.phase == .failed ? " (Laden fehlgeschlagen)" : "")")
            }
            // Welle F-f: alle Listen vorladen (oben zuerst, begrenzt); sichtbare Reihen laden zusätzlich sofort selbst.
            // Neue Reihen ändern den Schlüssel und laden damit gleich.
            .task(id: rows.map(\.content.key)) { await model.preloadHomeRows(rows) }
            // W4 (4.2): the poster prefetch finds the row underneath a focused row here.
            .onChange(of: rows, initial: true) { _, r in HomePosterPrefetcher.shared.setRows(r) }
            .navigationDestination(item: $manager) { t in HomeManagerView(focusRow: t.row, openBrowser: t.openBrowser) }
            // Task 4.1a (F-A-8): back from the manager (outside the path, no depth change): a new visit with a check.
            .onChange(of: manager) { _, new in HomeCover.shared.covered = new != nil }   // outside the path too
            .onChange(of: manager) { old, new in if old != nil, new == nil { TabBarGuard.shared.check(.popped) } }
    }

    /// Rows that come and go with their first and last title (split from `pageData` for the type checker).
    private func pageEmptyRows(_ page: some View, rows: [HomeRow]) -> some View {
        let ids: [UUID] = rows.map(\.id)
        return page
            // Rows left out because they are empty ask again whenever a shown row would (watched, marked, new day …).
            .task(id: emptyRowsKey) { for s in model.hiddenHomeSources { _ = await model.homeRowItems(s) } }
            // The watchlist changes without a load (title marked or taken off): the row comes or goes with it.
            .task(id: model.watchlistRevision) {
                guard model.profile.home.rows.contains(where: { $0.content == .list(.watchlist) }) else { return }
                _ = await model.homeRowItems(.watchlist)
            }
            .onChange(of: ids) { old, new in
                guard !rowFocus.state.covered, let row = topWatch.barReturn.focusedRow,
                      let next = HomeLayout.neighbour(of: row, old: old, new: new) else { return }
                focusTarget.request(.row(next))
            }
    }

    private var emptyRowsKey: String {
        let hidden = model.hiddenHomeSources
        guard !hidden.isEmpty else { return "" }
        let progress = model.progress.continueWatching().first.map { "\($0.item.id)\($0.updated.timeIntervalSince1970)" } ?? ""
        return hidden.map { $0.id + model.catalogStamp(.list($0)) }.joined(separator: ",") + progress
    }

    /// Hide/delete confirmations of the context menu (split from `pageData` for the type checker).
    private func pageConfirmations(_ page: some View) -> some View {
        page
            // Eigene Rückfrage (F-a SettingsConfirmationView): „Behalten“ zuerst, mit sicherem Standardfokus (§2.4).
            .settingsConfirmation(item: $hideCandidate, title: { "„\(model.homeRowTitle($0.content))“ ausblenden?" },
                                  message: { _ in "Die Reihe verschwindet von der Startseite. In „Reihen & Collections“ lässt sie sich wieder einblenden." },
                                  verb: "Ausblenden") { row in
                quick { $0.hide(row.id) }
            }
            .settingsConfirmation(item: $deleteCandidate, title: { "„\(model.homeRowTitle($0.content))“ löschen?" },
                                  message: { HomeView.deleteMessage($0) }, verb: "Löschen") { row in
                quick { $0.delete(row.id) }
            }
    }

    /// Folge des Löschens (Startseite und Verwalter gleich).
    static func deleteMessage(_ row: HomeRow) -> String {
        if case .collection = row.content {
            return "Die Reihe verschwindet für immer von der Startseite und steht nicht unter „Ausgeblendet“. "
                + "Die Collection selbst bleibt und lässt sich über „Reihe hinzufügen“ wieder anlegen."
        }
        return "Die Reihe verschwindet für immer von der Startseite und steht nicht unter „Ausgeblendet“. "
            + "Über „Reihe hinzufügen“ lässt sie sich neu anlegen."
    }

    /// Hintergrund- und Info-Ebene hinter dem ScrollView; der Hero ist kein eigener Scroll-Abschnitt.
    private func heroHome(_ rows: [HomeRow], look: LookHome) -> some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .topLeading) {
                // Task 5.2: one variant per `heroStyle`; the list on top is the same for all of them.
                HeroLayout(style: look.heroStyle, level: look.heroInfo, title: look.heroTitle,
                           followsFocus: look.backdropFollowsFocus, slides: slides, collapse: collapse)
                ScrollView(.vertical) {
                    heroListContent(rows, look: look)
                    .padding(.top, HeroMetrics.listPadding)
                    // Stage: with more room the button below pushed the heading of the last row into the info text.
                    .padding(.bottom, theme.cards.home.stage ? Theme.Space.s : 60)
                    .coordinateSpace(.named(HomeTopEdgeWatch.contentSpace))   // S5: row frames
                    // b8 review 3: frames of rows no longer on the page are dropped.
                    .onChange(of: rows.map(\.id), initial: true) { _, ids in topWatch.keepRows(ids) }
                    .id(HomeTopEdgeWatch.topID)
                    .background(alignment: .topLeading) { PageScrollViewProbe() }
                }
                .modifier(TopEdgeScroll(watch: topWatch, proxy: proxy))
                .environment(\.heroBackdropShared, true)
                // Wave F-k: focus scrolling keeps only the card's frame inside the list, the lift (tag at the poster's
                // top edge) reaches above it. The list draws past its top edge into a band as high as that lift
                // (`Theme.Focus.listEdgeBand`, clear of the expanded hero info; the collapsed info reaches into it, device test 1); only the band's top fades.
                .scrollClipDisabled()
                // Weicher Rand oben, damit hochgescrollte Reihen nicht hart an der Info abreißen.
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: Theme.Focus.listFade)
                        Color.black
                    }
                    .padding(.top, -listEdgeBand(rows))
                    // Wave F-m: the mask reaches into the room below the list too (lifted card stays opaque).
                    .padding(.bottom, -listBottomRoom(rows))
                    // The list's frame ends at the safe area (80 pt), the rows draw to the screen edge: without this
                    // the lifted card at the right and the next card were cut hard at x 1840.
                    .padding(.horizontal, -Theme.Space.edge)
                }
                // P2 (follow-up 2): list top (collapsing info) and the wave F-m room below the list.
                .modifier(heroListFrame(rows, look: look))
            }
        }
        .environment(focus)
    }

    /// The button row and the rows. „Stille Bühne“ keeps the buttons and the first row („Weiterschauen“, low
    /// cards) outside the lazy stack: the stack dropped them above the focused row, and „hoch“ went past them.
    @ViewBuilder private func heroListContent(_ rows: [HomeRow], look: LookHome) -> some View {
        let stage = theme.cards.home.stage
        let buttons = HeroButtons(slides: slides, onFocusChange: { heroButtonsFocus($0) },
                                  leading: HeroMetrics.buttonLeading(look.heroStyle),
                                  carousel: look.heroStyle == .karussell)
        if stage {
            VStack(alignment: .leading, spacing: 0) {
                buttons.modifier(StageButtonsFade(collapse: collapse)).modifier(BarReturnGate(watch: topWatch))
                VStack(alignment: .leading, spacing: rowGap) {
                    rowList(Array(rows.prefix(1)), hero: true, more: rows.count > 1)
                    if rows.count > 1 { LazyVStack(alignment: .leading, spacing: rowGap) { rowList(Array(rows.dropFirst()), hero: true, after: rows.first) } }
                }
            }
        } else {
            LazyVStack(alignment: .leading, spacing: rowGap) {
                // The buttons keep the device-verified Build 4 gap to the first row (`Theme.Space.xl`).
                buttons.padding(.bottom, Theme.Space.xl - rowGap).modifier(BarReturnGate(watch: topWatch))
                rowList(rows, hero: true)
            }
        }
    }

    /// Wave F-j: the hero button row is the top edge. P2 fix round: only the hero buttons expand the collapsed info
    /// (`HeroCollapse`).
    private func heroButtonsFocus(_ f: Bool) {
        topWatch.report(.heroButtons, f)
        if collapse.heroButtonsFocused != f { collapse.heroButtonsFocused = f }
    }

    /// P2 (follow-up 2): frame of the hero list; the collapsed top fits the tallest row (`HeroInfoCollapse`).
    private func heroListFrame(_ rows: [HomeRow], look: LookHome) -> HeroListFrame {
        let a = model.profile.appearance
        let strip = a.titles.posterBadges == .bottom ? PosterQualityBadges.bandHeight : 0
        return HeroListFrame(focus: focus, collapse: collapse, rows: rows, home: theme.cards.home, oldCard: oldCard,
                             posterStrip: strip, bottomRoom: listBottomRoom(rows),
                             style: look.heroStyle, level: look.heroInfo)
    }

    /// Wave F-k: band above the hero list for the lift of its tallest tile (card size, quality strip below posters).
    private func listEdgeBand(_ rows: [HomeRow]) -> CGFloat {
        let a = model.profile.appearance
        let strip = a.titles.posterBadges == .bottom ? PosterQualityBadges.bandHeight : 0
        let kinds = tileKinds(rows)
        return Theme.Focus.listEdgeBand(height: tallestTile(kinds, a, strip),
                                        lift: listLift)
    }

    /// Integration build 5 (review b5a1 m3/n2): row ↔ row gap of `rowSpacing` as the list spacing, so a row's frame is
    /// exactly what `CardLayout.tallestHomeRow` measures (Build 4 `Theme.Space.xl` with „alte Karte“).
    private var rowGap: CGFloat { oldCard ? Theme.Space.xl : CardLayout.rowGap(theme.cards.home) }

    /// Integration build 5 (review b5a1 I1): tile kinds as the rows draw them (card form option, „alte Karte“).
    private func tileKinds(_ rows: [HomeRow]) -> [TileKind] {
        CardLayout.homeTileKinds(rows, home: theme.cards.home, oldCard: oldCard)
    }

    private func tallestTile(_ kinds: [TileKind], _ a: Appearance, _ strip: CGFloat) -> CGFloat {
        theme.cards.home.stage && !oldCard ? CardLayout.tallest(kinds, home: theme.cards.home, posterExtra: strip)
            : FocusHeadroom.tallest(kinds, cardScale: a.cardSize.scale, posterExtra: strip)
    }

    /// Review b5i M1: how a focused home card grows, from the look (Task 5.1 `FocusHeadroom.lift`: glow = system card
    /// style, otherwise focusScale, border and shadow); „alte Karte“ draws the system card style (`CardStyle.legacyStyle`).
    private var listLift: FocusHeadroom.CardLift {
        oldCard ? Theme.Focus.systemLift : FocusHeadroom.lift(theme.cards.home)
    }

    /// tvOS bottom safe area (the list ended there before wave F-m).
    private static let bottomSafeArea: CGFloat = 60

    /// Wave F-m: room below the home list for the lift of its tallest tile (same tile heights as `listEdgeBand`).
    private func listBottomRoom(_ rows: [HomeRow]) -> CGFloat {
        let a = model.profile.appearance
        let strip = a.titles.posterBadges == .bottom ? PosterQualityBadges.bandHeight : 0
        let kinds = tileKinds(rows)
        return Theme.Focus.listBottomRoom(height: tallestTile(kinds, a, strip),
                                          lift: listLift)
    }

    /// Build 5 device test 1 (items 2, 7): the focus engine dropped an up/down press in the rows (target not built
    /// by the lazy list or outside it after the heading snap). Up from the first row goes to „Abspielen“ (scrolled
    /// to the very top), other presses to the neighbour row (remembered or first card, `HomeFocusTarget`); review N2:
    /// down from the last row to the „Reihen & Collections“ button.
    private func rescueFailedMove(up: Bool, from row: UUID) {
        // b7 review 5: the rescue's own scroll wins; the focus scroll target stays as proposed for a moment.
        topWatch.noteRescue()
        let rows = model.homeRows
        let look = model.profile.themeLook.home
        let hasHero = HomeTopEdge.showsHero(look.heroStyle, hasHeroSource: model.profile.home.heroSource(model.profile.appearance) != nil)
        let edge: HomeTopEdge = hasHero ? .heroButtons : .firstRow
        let index = rows.firstIndex { $0.id == row }   // review W2: the row under the focused element
        guard let index, let rescue = HomeMoveRescue.decide(up: up, focusedRow: index, rowCount: rows.count, edge: edge)
        else { return }
        var target: HomeRow?
        if case .row(let i) = rescue { target = rows[i] }
        RemoteLog.info("nav", rescue.line(up: up, from: index, fromTitle: model.homeRowTitle(rows[index].content),
                                          toTitle: target.map { model.homeRowTitle($0.content) }))
        switch rescue {
        case .row:
            guard let target else { return }
            focusTarget.request(.row(target.id))
            dropRescueTargetOnMove()
            if let scroll = topWatch.scrollToRow {
                DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.25)) { scroll(target.id) } }   // motion-ok: focus scroll
            }
        case .actionButton:
            // Review N2: the button claims `.add` when the lazy list builds it after the scroll; no heading check of
            // the last row may scroll back against that scroll (b6 review 2, as on the way to the hero buttons).
            topWatch.headingChecks?.cancel()
            topWatch.headingChecks = nil
            headingRow = nil
            focusTarget.request(.add)
            dropRescueTargetOnMove()
            if let scroll = topWatch.scrollToActionButton {
                DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.25)) { scroll() } }   // motion-ok: focus scroll
            }
        case .heroButtons:
            // Review M2: no heading check of the first row may scroll against the way to the top.
            topWatch.headingChecks?.cancel()
            topWatch.headingChecks = nil
            headingRow = nil
            if let top = topWatch.scrollToTop { withAnimation(.easeOut(duration: 0.2)) { top() } }   // motion-ok: focus scroll
            focus.requestHeroFocus()
        }
    }

    private func dropRescueTargetOnMove() {
        let serial = focusTarget.serial
        topWatch.onMoveAfterRescue = { [focusTarget] in
            if focusTarget.serial == serial { focusTarget.drop("verworfen, Fokus ist weitergezogen") }
        }
    }

    /// Build 2 device test: focus scrolling only keeps the focused card's frame inside the list, so a row entered
    /// from above (hero buttons, tab bar) ended with its heading above the list's top edge, in the faded band.
    /// When focus enters a row, the row (heading included) scrolls to the list's top edge like in the Apple TV app.
    /// Queued after the focus update so this scroll replaces the system's focus scroll instead of racing it.
    private func showHeading(of row: HomeRow) {
        guard let scroll = topWatch.scrollToRow else { return }
        let id = row.id
        // S5: a hand-over inside the row (placeholder → card) calls this again: the checks restart, no second line.
        let restart = headingRow == id
        if !restart { headingRow = id }
        // Device test 1 (Build 4 follow-up 2): no scroll (and no animation) while the row's top already sits at the
        // list's top edge (`HeadingSnap` tolerance, 2 pt), e.g. focus back in the row it just left.
        let now = topWatch.headingSample(row: id)
        let inPlace = HeadingSnap.decide(row: now.row, scroll: now.scroll) == .inPlace
        // Build 8 (one owner per row change): a focus scroll already retargeted to this row's top
        // (`HomeFocusScroll`) moves the list there; no second scroll of our own. Otherwise this is the fallback and
        // scrolls at once. Should the focus scroll be retargeted after this, both head for the same row top.
        // While the info collapses the held row (`holdRow`) owns it too: SwiftUI repeats a `scrollTo` with every size
        // change of the list, which pulled the list back after a quick second press and left no card focused.
        let owned = !inPlace && (topWatch.focusScrollOwns(row: id) || topWatch.holds(row: id))
        if !inPlace, !owned {
            DispatchQueue.main.async {
                withAnimation(.easeOut(duration: 0.25)) { scroll(id) }   // motion-ok: focus scroll
            }
        }
        let title = model.homeRowTitle(row.content)
        if !restart {
            topWatch.noteRowEntry()
            let note = inPlace ? " (steht schon oben)" : owned ? " (Fokus-Scroll übernimmt)" : ""
            RemoteLog.info("nav", "Reihe fokussiert, Überschrift nach oben: \(title)\(note)")
        }
        // Build 3 device test: the row stopped too low (heading visible, posters cut at the bottom); the system's
        // focus scroll finished after ours. S5 (Build 4 follow-up): one blind re-snap at 400 ms was not enough on
        // first entry (hand-overs, slow first decodes). While focus stays in the row it is checked at 0.4, 0.9 and
        // 1.5 s and snapped again only when its top is off the list's top edge (`HeadingSnap`).
        let watch = topWatch
        watch.headingChecks?.cancel()
        watch.headingChecks = Task { @MainActor in
            let start = ContinuousClock.now
            let checks = HeadingSnap.checksMs
            for (i, at) in checks.enumerated() {
                try? await Task.sleep(until: start + Duration.milliseconds(at), clock: ContinuousClock())
                guard !Task.isCancelled, headingRow == id else { return }
                let before = watch.headingSample(row: id)
                // Build 8: rows closer than `snapMinimum` stay (no animated −2 pt snap), and no snap while a
                // scroll of the list is still on its way (b7-1 17:53:16.2: a snap against the running focus scroll
                // made +15 into +71); the next check looks again.
                let decision = HeadingSnap.decide(row: before.row, scroll: before.scroll,
                                                  tolerance: HeadingSnap.snapMinimum)
                let flight = watch.scrollInFlight()
                if let flight, case .snap = decision {
                    RemoteLog.info("nav", HeadingSnap.flightLine(title: title, ms: at, target: flight.target,
                                                                 sample: before))
                }
                guard HeadingSnap.shouldSnap(decision, check: i, inFlight: flight != nil) else {
                    if i == checks.count - 1 {
                        RemoteLog.info("nav", HeadingSnap.checkLine(title: title, ms: at, decision: decision, sample: before))
                    }
                    continue
                }
                withAnimation(.easeOut(duration: 0.2)) { scroll(id) }   // motion-ok: focus scroll
                try? await Task.sleep(for: .milliseconds(HeadingSnap.afterSnapMs))
                guard !Task.isCancelled else { return }
                RemoteLog.info("nav", HeadingSnap.snapLine(title: title, ms: at, before: before,
                                                           after: watch.headingSample(row: id)))
            }
        }
    }

    /// Stage: the first row stands in a stack of its own. `after`: that row, for the call with the others; `more`:
    /// others follow, so no button below yet.
    @ViewBuilder private func rowList(_ rows: [HomeRow], hero: Bool, after: HomeRow? = nil, more: Bool = false) -> some View {
        let layout = model.profile.home
        let firstRow = (after ?? rows.first)?.id
        let space = HomeTopEdgeWatch.contentSpace
        let watch = topWatch
        let all = model.homeRows
        let place: HomeRowPlaces<UUID>.Place = !hero || !theme.cards.home.stage ? .whole : after == nil ? .head : .list
        ForEach(rows) { row in
            HomeRowView(row: row, onActivate: { $0 }, focusTarget: focusTarget, menu: HomeRowMenu(
                canMoveUp: layout.canMoveUp(row.id),
                edit: { manager = ManagerTarget(row: row.id) },
                moveToTop: { quick { $0.moveToTop(row.id) } },
                hide: { hideCandidate = row },
                delete: { deleteCandidate = row }),
                onFocusInside: { inside in
                    if row.id == firstRow { topWatch.report(.firstRow, inside) }
                    if inside { topWatch.holdRow(row.id, collapsing: hero && !collapse.collapsed) }
                    if hero { focus.row(row.id, focused: inside) }   // F-A-12
                    if inside { focusedRows.insert(row.id) } else { focusedRows.remove(row.id) }
                    if inside { topWatch.noteRowReported(row.id) }   // Phase 0a.1: row jump diagnosis
                    // Without a hero the first row is the top edge: `TopEdgeScroll` snaps the page to the very top.
                    if inside, hero || row.id != firstRow { showHeading(of: row) }
                    if !inside, headingRow == row.id { headingRow = nil }
                }, above: RowItems.sourcesAbove(row.id, rows: all))
            .modifier(BarReturnGate(watch: watch, row: row.id))
            // S5: the row's frame in the list content (the scroll target of `scrollToRow`); changes only with the
            // layout, not per scroll frame, and is stored without a re-render.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(space)) } action: { watch.setRowFrame(row.id, $0, from: place) }
        }
        if layout.rows.isEmpty, after == nil {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Text("Deine Startseite ist leer. Füge Reihen aus Addons, Collections oder dem Fusion-Kit hinzu.")
                    .textRole(.rowDetail)
                    .multilineTextAlignment(.leading)
                FocusReportingButton(title: "Reihen hinzufügen", action: { manager = ManagerTarget(openBrowser: true) },
                                     onFocus: { topWatch.report(.actionButton, $0) }, focusTarget: focusTarget)
            }
            .padding(.leading, Theme.Space.edge)
        } else if !more {
            // Keine Akzentfarbe (RootView .tint) auf der Startseite; Welle F-i: Token-Knopf wie Abspielen/Details.
            FocusReportingButton(title: "Reihen & Collections", action: { manager = ManagerTarget() },
                                 onFocus: { topWatch.report(.actionButton, $0) }, focusTarget: focusTarget)
                .id(HomeTopEdgeWatch.actionButtonID)   // review N2: scroll target of a rescued down press
                .padding(.top, 20)
                .padding(.leading, Theme.Space.edge)
        }
    }

    /// Task 4.1a (F-A-11): without a hero nobody claimed the first focus after a cold start, so the sidebar kept
    /// it. Same rule as `HeroButtons.claimLaunchFocus`: the first row (remembered or first tile, else placeholder 0;
    /// empty page: the action button) takes it back until a row held it 300 ms or the launch window is over.
    private func claimLaunchFocusWithoutHero(_ rows: [HomeRow]) async {
        guard !LaunchFocus.done else { return }
        let deadline = LaunchFocus.deadline ?? ContinuousClock.now + LaunchFocus.window
        LaunchFocus.deadline = deadline
        if LaunchFocus.shownAt == nil { LaunchFocus.shownAt = ContinuousClock.now }
        let target: HomeManager.Focus = rows.first.map { .row($0.id) } ?? .add
        var heldSince: ContinuousClock.Instant?
        while !Task.isCancelled, !LaunchFocus.done, ContinuousClock.now < deadline {
            if focusedRows.isEmpty {
                heldSince = nil
                if !focusTarget.isPending { focusTarget.request(target) }
            } else {
                let since = heldSince ?? ContinuousClock.now
                heldSince = since
                if ContinuousClock.now - since >= LaunchFocus.hold {
                    LaunchFocus.finish("Reihe hält den Fokus (ohne Hero)", way: "reihen", usableAt: since); return
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if !LaunchFocus.done, ContinuousClock.now >= deadline {
            LaunchFocus.finish("Startfenster vorbei (ohne Hero)", way: "fenster", usableAt: LaunchFocus.shownAt ?? ContinuousClock.now)
        }
    }

    /// Kontextmenü-Aktion über dieselbe Logik wie der Verwalter; speichert und loggt nur mit Wirkung.
    /// Task 4.1a (F-A-3): the outcome's focus target is applied too (hide/delete: the row moving up, else the
    /// action button; "Ganz nach oben": the moved row, scrolled to). The confirmations run this in `onDismiss`,
    /// after the system put the focus back on the tile, so the request wins over the vanished tile.
    private func quick(_ action: (inout HomeManager) -> HomeManager.Outcome) {
        var m = HomeManager(layout: model.profile.home, hidden: model.profile.hiddenRows)
        let outcome = action(&m)
        guard let e = outcome.event else { return }
        let layout = m.layout, hidden = m.hidden
        model.update { $0.home = layout; $0.hiddenRows = hidden }
        RemoteLog.info("home", e.logText(title: model.homeRowTitle(e.row.content)) + " (Kontextmenü)")
        let shown = model.homeRows.map(\.id)
        let target = HomeManager.homeTarget(outcome.focus, rows: layout.rows.map(\.id), shown: shown)
        focusTarget.request(target)
        let name = focusTarget.logName(target) { id in
            layout.rows.first { $0.id == id }.map { model.homeRowTitle($0.content) } ?? "?"
        }
        RemoteLog.info("fokus", "Kontextmenü: Ziel \(name)")
        if case .row(let id) = target, let scroll = topWatch.scrollToRow {
            // The row may sit outside the built part of the lazy list (moved to the top): scroll there first.
            DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.25)) { scroll(id) } }   // motion-ok: focus scroll
        }
    }
}

/// Out of reach while the tab bar holds the focus and the way back leads to a row further down (`BarReturn`). A
/// modifier of its own, so a change does not run the page.
private struct BarReturnGate: ViewModifier {
    let watch: HomeTopEdgeWatch
    /// nil: the button row.
    var row: UUID?

    func body(content: Content) -> some View {
        let order = watch.shownRows
        content.disabled(row.map { watch.barReturn.isBlocked(row: $0, order: order) } ?? watch.barReturn.blocksButtons(order: order))
    }
}

/// Stage: the button row stays loaded above the rows; its lower edge showed through the description there. Not fully
/// clear, so „up“ still finds it.
private struct StageButtonsFade: ViewModifier {
    let collapse: HeroCollapse

    func body(content: Content) -> some View { content.opacity(collapse.collapsed ? WholeCards.hidden : 1) }
}

/// Wave F-j: vertical home scroll view reports its distance from the very top and can scroll there.
private struct TopEdgeScroll: ViewModifier {
    let watch: HomeTopEdgeWatch
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        content
            // S5: offset from the very top plus the largest offset (heading check); the bar logic reads the offset.
            .onScrollGeometryChange(for: HomeListScroll.self, of: { g in
                HomeListScroll(contentOffsetY: Double(g.contentOffset.y), contentHeight: Double(g.contentSize.height),
                               insetTop: Double(g.contentInsets.top), insetBottom: Double(g.contentInsets.bottom),
                               viewportHeight: Double(g.containerSize.height))
            }) { _, v in
                watch.setScroll(v)
            }
            // Build 7 device test: the focus scroll itself ends with the focused row at the list's top edge.
            .scrollTargetBehavior(HomeFocusScroll(watch: watch))
            .onAppear {
                watch.scrollToTop = { proxy.scrollTo(HomeTopEdgeWatch.topID, anchor: .top) }
                watch.scrollToRow = { proxy.scrollTo($0, anchor: .top) }
                watch.scrollToActionButton = { proxy.scrollTo(HomeTopEdgeWatch.actionButtonID, anchor: .bottom) }
            }
    }
}

/// Build 7 device test ("beim Stoppen geht die Karte etwas hoch"): the focus engine centred the focused card in the
/// list, so short rows (landscape/logo tiles) stopped ~80 pt low and the heading snap moved them up afterwards. This
/// behaviour corrects the focus scroll's target to the row's top (`HomeTopEdgeWatch.focusScrollTarget`); the heading
/// checks stay as the fallback. Device check: `nav: Fokus-Scroll auf Reihenoberkante …` lines show it is called.
private struct HomeFocusScroll: ScrollTargetBehavior {
    let watch: HomeTopEdgeWatch

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let y = Double(target.rect.minY)
        let height = Double(target.rect.height)
        let watch = self.watch
        // Build 8: every call is counted with the guard that turned it away (`FocusScrollProbe`).
        guard Thread.isMainThread else {   // b7 review 4
            DispatchQueue.main.async {
                MainActor.assumeIsolated { watch.noteFocusScroll(.offMain, proposed: y, height: height) }
            }
            return
        }
        let vertical = context.axes.contains(.vertical)
        let adjusted: Double? = MainActor.assumeIsolated {
            guard vertical else {
                watch.noteFocusScroll(.notVertical, proposed: y, height: height)
                return nil
            }
            return watch.focusScrollTarget(y: y, height: height)
        }
        if let adjusted { target.rect.origin.y = CGFloat(adjusted) }
    }
}

/// Action button of the home page that reports its focus (wave F-j: top edge of a page without rows).
private struct FocusReportingButton: View {
    let title: LocalizedStringKey
    let action: () -> Void
    let onFocus: (Bool) -> Void
    /// Task 4.1a (F-A-3): claims a pending `.add` target (last row hidden or deleted).
    var focusTarget: HomeFocusTarget? = nil
    @FocusState private var focused: Bool
    /// b6 review 1: the running claim of a pending `.add` target (`FocusClaim`).
    @State private var claim: Task<Void, Never>?

    var body: some View {
        Button(title, action: action)
            .buttonStyle(ThemeActionButtonStyle())
            .focused($focused)
            .onChange(of: focused) { _, f in onFocus(f) }
            .onDisappear {
                onFocus(false)
                claim?.cancel()
                claim = nil
            }
            .onChange(of: focusTarget?.serial, initial: true) { _, _ in
                guard focusTarget?.claim(.add) == true else { return }
                claimFocus()
            }
    }

    /// b6 review 1: a button the lazy list builds in this pass can lose the one assignment, so it is repeated
    /// (`FocusClaim`, at most half a second). Not ended by other focus moves: after a context-menu action the system
    /// moves the focus off the vanished tile, and the target must win over that move (Task 4.1a F-A-3).
    private func claimFocus() {
        claim?.cancel()
        claim = Task { @MainActor in
            let outcome = await FocusClaim.run(endsOnMove: false, held: { focused }, assign: { focused = true })
            switch outcome {
            case .held(let n): RemoteLog.info("fokus", "Knopf unten fokussiert" + (n > 1 ? " (nach \(n) Versuchen)" : ""))
            case .movedAway, .cancelled: break
            case .gaveUp: RemoteLog.info("fokus", "Knopf unten: Fokus nach \(FocusClaim.tries) Versuchen nicht übernommen")
            }
        }
    }
}

/// Task 4.1a (F-A-3): pending focus target of the home page after a context-menu action. The row (or the action
/// button) it names claims it once: on the change, or when the lazy list builds it after the scroll.
@MainActor @Observable final class HomeFocusTarget {
    private(set) var pending: HomeManager.Focus?
    /// Increases with every request, so the same target twice still fires `onChange`.
    private(set) var serial = 0
    /// Review I1: a target that nobody claimed in time expires, so a row built minutes later (scrolled to, or
    /// back from a detail page) does not pull the focus, and the F-A-11 launch claim is not blocked.
    @ObservationIgnored private var pendingUntil: ContinuousClock.Instant?
    static let lifetime: Duration = .seconds(2)

    func request(_ f: HomeManager.Focus) {
        pending = f
        pendingUntil = ContinuousClock.now + Self.lifetime
        serial += 1
    }

    /// A target is pending and not expired yet (an expired one is dropped here).
    var isPending: Bool {
        guard pending != nil else { return false }
        if let until = pendingUntil, ContinuousClock.now >= until { drop("verfallen"); return false }
        return true
    }

    /// True once for the view that matches the pending, unexpired target.
    func claim(_ f: HomeManager.Focus) -> Bool {
        guard isPending, pending == f else { return false }
        pending = nil
        pendingUntil = nil
        return true
    }

    /// Clears a target nobody claimed (expired, or the home page went away).
    func drop(_ reason: String) {
        guard let p = pending else { return }
        pending = nil
        pendingUntil = nil
        RemoteLog.info("fokus", "Ziel \(reason) (\(logName(p) { _ in "Reihe" }))")
    }

    func logName(_ f: HomeManager.Focus, title: (UUID) -> String) -> String {
        switch f {
        case .row(let id): "Reihe \(title(id))"
        case .add, .hidden: "Knopf unten"
        }
    }
}

/// Ziel der Verwalter-Navigation von der Startseite.
private struct ManagerTarget: Identifiable, Hashable {
    let id = UUID()
    var row: UUID? = nil
    var openBrowser = false
}

/// Task 5.2: what of the look changes the hero (style, info, title, backdrop after focus); one `hero: Stil` line per
/// change.
private struct HeroStyleKey: Equatable {
    let style: LookHeroStyle
    let info: LookHeroInfo
    let title: LookHeroTitle
    let follows: Bool
    let stage: Bool

    init(_ h: LookHome, stage: Bool) {
        self.stage = stage
        style = h.heroStyle; info = h.heroInfo; title = h.heroTitle; follows = h.backdropFollowsFocus
    }

    var line: String {
        "Stil \(style.rawValue), Info \(info.rawValue), Titel \(title.rawValue), Hintergrund folgt Fokus \(follows ? "an" : "aus")"
    }
}
