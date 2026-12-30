import SwiftUI
import PlayerCore

@main
struct PlayerApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView().environment(model).task { DiskCacheProxy.cleanupAtLaunch(); MainThreadWatchdog.apply(); await model.trackerForegroundPass() }
        }
    }
}

/// Ziel einer Navigation.
enum Route: Hashable {
    case detail(MetaPreview)
    case folder(Folder)
    case collection(String)
    case streams(PlayRequest)
    case person(id: Int, name: String)

    /// Kurzname fürs Log.
    var logName: String {
        switch self {
        case .detail(let m): "detail \(m.name)"
        case .folder(let f): "folder \(f.title)"
        case .collection(let id): "collection \(id)"
        case .streams(let r): "streams \(r.title)"
        case .person(let id, let name): "person \(id) \(name)"
        }
    }
}

/// Was abgespielt werden soll: Stremio-ID ("tt…" oder "tt…:S:E") plus Anzeige-Eintrag für Weiterschauen.
struct PlayRequest: Hashable {
    var type: String
    var id: String
    var title: String
    var item: MetaPreview
    var season: Int?
    var episode: Int?
    /// Alle Folgen der Serie (für die nächste Folge).
    var episodes: [EpisodeRef] = []
    /// Erwartete Laufzeit in Minuten (für die Platzhalter-Erkennung), falls bekannt.
    var runtimeMinutes: Double? = nil
    /// Aus Weiterschauen: zuletzt gespielte Quelle ohne Auswahl starten.
    var resumeLastSource = false
    /// Welle G-a: „Sofort abspielen“ – diese Quelle (Beste Wahl der Detailseite) ohne Auswahl starten.
    var bestChoice: LastSource? = nil
    /// „Von vorn“: progress saved up to this moment does not count (`ProgressBook.resumePosition(for:restartedAt:)`).
    var restartedAt: Date? = nil

    var nextRequest: PlayRequest? {
        guard let s = season, let e = episode, let n = EpisodeRef.next(after: s, e, in: episodes),
              let base = id.split(separator: ":").first else { return nil }
        return PlayRequest(type: type, id: "\(base):\(n.season):\(n.episode)", title: EpisodeTitle.text(name: item.name, season: n.season, episode: n.episode),
                           item: item, season: n.season, episode: n.episode, episodes: episodes)
    }
}

struct RootView: View {
    @Environment(AppModel.self) var model
    @State private var tab: AppTab = .home
    @State private var path = NavigationPath()
    @State private var searchPath = NavigationPath()
    @State private var libraryPath = NavigationPath()
    @State private var calendarPath = NavigationPath()
    @State private var settingsPath = NavigationPath()
    /// Profile picker only at launch (F-B-2): once the tabs are on screen this is true, so a second profile created
    /// in the settings (or a backup with several profiles from the phone page) does not swap the TabView out.
    @State private var pickedProfile = false
    /// Gewählte Einstellungs-Kategorie; liegt hier, damit sie den Neuaufbau beim Wechsel der Navigationsart übersteht.
    @State private var settingsCategory: SettingsCategory = .profile
    /// Wurzel der Einstellungen sichtbar (keine NavigationLink-Unterseite offen): deren Unterseiten liegen nicht
    /// in `settingsPath`, darum zählt hier onAppear/onDisappear der Wurzel (Review F-c I2).
    @State private var settingsRootVisible = false
    @State private var settingsMenu = CategoryMenuStep()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        // Task 4.4: runtime theme from the profile's look (derived from the old fields, `Profile.themeLook`).
        let theme = ThemeValues.make(model.profile.themeLook, pageStyle: model.profile.detailExtras.pageStyle,
                                     reduceMotion: reduceMotion,
                                     reduceTransparency: reduceTransparency)
        Group {
            if case .unreadable(let reason, let candidates) = model.storeState {
                // Task 1.3: nothing is saved until the user picks a way out here.
                ProfileRecoveryView(reason: reason, candidates: candidates)
                    .onAppear { RemoteLog.startUsable("wiederherstellung") }   // Task 1.8
            } else if model.hasMultipleProfiles && !pickedProfile {
                ProfilePickerView {
                    RemoteLog.profilePicked()   // Wave 0: start.profilePicked, origin of home.usable
                    pickedProfile = true
                }
                    .onAppear { RemoteLog.startUsable("profilwahl") }   // Task 1.8
            } else {
                // Task 5.6: navigation, clock and settings layout read the theme (`theme.chrome`, from the look).
                styled(tabs(theme.chrome), chrome: theme.chrome)
                    .modifier(StageTabBar())
                    .overlay(alignment: .topTrailing) { ClockOverlay(overPushedPage: clockOverPushedPage) }
                    // Task 4.5 (D-14): the tint is the look's accent (all eight configurator colours).
                    .tint(theme.color.accent)
                    .onAppear { pickedProfile = true }   // F-B-2: the picker decision is made once
            }
        }
        .environment(\.theme, theme)
        // Task 5.6: the tab view is rebuilt on a change (see `styled`), so the line is logged out here.
        .onChange(of: theme.chrome.navigation) { _, n in
            RemoteLog.info("nav", "Hauptnavigation \(n.rawValue), Inhalt ab \(Int(LookMetrics.contentLeading(n)))")
        }
        .alert("Fehler", isPresented: Binding(get: { model.lastError != nil }, set: { if !$0 { model.lastError = nil } })) {
            Button("OK") { model.lastError = nil }
        } message: { Text(LogRedact.text(model.lastError ?? "")) }   // Schlüssel nie auf dem Bildschirm
    }

    private func tabs(_ chrome: LookChrome) -> some View {
        TabView(selection: tabSelection) {
            Tab("Start", systemImage: "house", value: AppTab.home) {
                stack($path, tab: .home) { HomeView() }
            }
            Tab("Suche", systemImage: "magnifyingglass", value: AppTab.search) {
                stack($searchPath, tab: .search) { SearchView() }
            }
            Tab("Bibliothek", systemImage: "books.vertical", value: AppTab.library) {
                stack($libraryPath, tab: .library) { LibraryView() }
            }
            Tab("Kalender", systemImage: "calendar", value: AppTab.calendar) {
                stack($calendarPath, tab: .calendar) { CalendarView() }
            }
            Tab("Einstellungen", systemImage: "gearshape", value: AppTab.settings) {
                // Menu-Kette der Einstellungen: Inhalt → aktive Kategorie (CategoryList) → Start-Tab (N2).
                stack($settingsPath, tab: .settings, rootHandlesMenu: false) {
                    SettingsView(selected: $settingsCategory, leave: { toStartTab(from: .settings, level: $0) }, menuStep: settingsMenu)
                        .onAppear { settingsRootVisible = true }
                        .onDisappear { settingsRootVisible = false }
                }
            }
        }
        .onChange(of: tab) { old, new in RemoteLog.info("nav", "Tab \(old.logName) → \(new.logName)") }
        // Task 3.1 (F-B-10): pages of the other tabs hold the old profile's state (texts, sources, badges) in @State;
        // a new profile scope closes them. The visible tab stays as it is (focus keeps its view).
        .onChange(of: model.scopes.current) { _, _ in closeOtherTabs() }
        // Menu in der Tab-/Seitenleiste eines anderen Tabs als Start: erst zum Start-Tab (N2). Auf Start und mit
        // gepushten Seiten `nil`: dann gilt das System (Stack poppen bzw. App verlassen). Einstellungen: nur bei
        // sichtbarer Wurzel (Unterseiten sind NavigationLinks außerhalb des Pfads). This handler wins over every inner
        // one, so it asks the category list first (`settingsMenu`).
        .onExitCommand(perform: tabBarExit)
        // Wave F-m: after every pop (any tab) the guard checks that the top bar still follows the visible page.
        .modifier(TabBarGuardHook(tab: tab, depth: depth(tab), navigation: chrome.navigationStyle))
        .onChange(of: path.isEmpty) { _, empty in HomeCover.shared.covered = !empty }
    }

    private var tabBarExit: (() -> Void)? {
        let t = tab
        let d = t == .settings && !settingsRootVisible ? depth(t) + 1 : depth(t)
        guard MenuChain.handlesAtTabLevel(tab: t, depth: d) else { return nil }
        return {
            if t == .settings, settingsMenu.toActiveEntry() {
                RemoteLog.info("nav", "Menu in der rechten Spalte → Kategorie \(settingsCategory.title)")
                return
            }
            toStartTab(from: t, level: "Handler Leiste")
        }
    }

    /// Auswahl der TabView. Zweiter Druck auf den aktiven Tab (§3.3) poppt NICHT: SwiftUI bietet für `Tab`/
    /// `.sidebarAdaptable` keinen Rückruf für die erneute Wahl; ob der Setter dann mit gleichem Wert kommt, ist
    /// nicht zugesichert (auf tvOS wählt schon der Fokus einen Tab). Regel nach Plan §6.4 gestrichen, die
    /// Menu-Kette reicht. Die Log-Zeile zeigt am Gerät, ob und wann der Setter mit gleichem Wert kommt.
    private var tabSelection: Binding<AppTab> {
        Binding(get: { tab }, set: { new in
            if new == tab {
                RemoteLog.info("nav", "Tab \(new.logName) erneut gewählt (Tiefe \(depth(new)), kein Pop)")
            } else {
                tab = new
            }
        })
    }

    /// Task 3.1: closes the pushed pages of every tab but the visible one.
    private func closeOtherTabs() {
        var closed: [String] = []
        if tab != .home, !path.isEmpty { path = NavigationPath(); closed.append(AppTab.home.logName) }
        if tab != .search, !searchPath.isEmpty { searchPath = NavigationPath(); closed.append(AppTab.search.logName) }
        if tab != .library, !libraryPath.isEmpty { libraryPath = NavigationPath(); closed.append(AppTab.library.logName) }
        if tab != .calendar, !calendarPath.isEmpty { calendarPath = NavigationPath(); closed.append(AppTab.calendar.logName) }
        if tab != .settings, !settingsPath.isEmpty { settingsPath = NavigationPath(); closed.append(AppTab.settings.logName) }
        if !closed.isEmpty { RemoteLog.info("nav", "Profil-Epoche neu: Seiten geschlossen in \(closed.joined(separator: ", "))") }
    }

    /// Task 5.6 (review minor): a page is pushed on the visible tab (a settings subpage counts too). In the sidebar
    /// the clock then goes, as it does with the top bar, which tvOS hides on pushed pages: grids (genre, person)
    /// scroll under the top right corner.
    private var clockOverPushedPage: Bool {
        depth(tab) > 0 || (tab == .settings && !settingsRootVisible)
    }

    /// Gepushte Seiten im Pfad eines Tabs (ohne NavigationLink-/navigationDestination(item:)-Seiten).
    private func depth(_ t: AppTab) -> Int {
        switch t {
        case .home: path.count
        case .search: searchPath.count
        case .library: libraryPath.count
        case .calendar: calendarPath.count
        case .settings: settingsPath.count
        }
    }

    /// N2: Menu auf der Tab-Ebene eines anderen Tabs führt zum Start-Tab; erst dort verlässt Menu die App.
    private func toStartTab(from t: AppTab, level: String) {
        RemoteLog.info("nav", "Menu auf Tab-Ebene (\(t.logName), \(level)) → Start")
        tab = .home
    }

    /// Seitenleiste oder Standard-Leiste oben. SwiftUI hat keinen typgelöschten TabViewStyle, daher bleibt die
    /// Verzweigung: beim Umschalten baut sich die TabView neu auf. Tab-Auswahl, Pfade und Einstellungs-Kategorie
    /// liegen deshalb in RootView und überstehen das.
    @ViewBuilder private func styled<V: View>(_ v: V, chrome: LookChrome) -> some View {
        if chrome.navigation == .seitenleiste {
            v.tabViewStyle(.sidebarAdaptable)
        } else {
            v
        }
    }

    /// Eigener Navigationspfad je Tab.
    /// `\.navigate` wird zusätzlich IN jeder Destination gesetzt: mit der Tab-API (`Tab {}` / `.sidebarAdaptable`)
    /// erreicht der außen am NavigationStack gesetzte Wert die gepushten Seiten nicht (dort galt der No-op-Standard,
    /// Abspielen/Ähnliche Titel auf der Detailseite taten nichts).
    /// `rootHandlesMenu`: Menu im Inhalt der Wurzelseite führt zum Start-Tab (N2, nur Tabs außer Start). Der
    /// Handler sitzt an der Wurzelseite und greift nicht in gepushten Seiten (eigene Hosting-Ebene, der Stack
    /// geht dort selbst zurück); innere Handler (Blätter, Spalten) haben Vorrang.
    private func stack<V: View>(_ p: Binding<NavigationPath>, tab t: AppTab, rootHandlesMenu: Bool = true,
                                @ViewBuilder root: () -> V) -> some View {
        let r = root()
        let push: (Route) -> Void = { route in
            guard DoublePress.allows(route, tab: t, depth: p.wrappedValue.count) else {
                RemoteLog.info("nav", "Doppelter Druck: \(route.logName) ist schon offen")
                return
            }
            RemoteLog.info("nav", "→ \(route.logName)")
            if case .detail(let m) = route { DetailNavStamp.last = (m.id, ProcessInfo.processInfo.systemUptime) }   // W3: head time
            StreamListAutostarts.shared.pushed(route)   // Task 3.4: a new list may autostart again
            p.wrappedValue.append(route)
        }
        let exit: (() -> Void)? = rootHandlesMenu && MenuChain.target(.tabRoot, tab: t) == .startTab
            ? { toStartTab(from: t, level: "Handler Inhalt") } : nil
        return NavigationStack(path: p) {
            r.onExitCommand(perform: exit)
                .navigationDestination(for: Route.self) { RouteView(route: $0).environment(\.navigate, push) }
        }
        .environment(\.navigate, push)
    }
}

/// W3: press time of the last push to a detail page; `DetailView` reads and clears it on its first appearance.
@MainActor enum DetailNavStamp {
    static var last: (id: String, uptime: TimeInterval)?
}

/// A quick double press on a card or button opens its page once (PlayerCore `RepeatedPush`).
@MainActor enum DoublePress {
    private struct Page: Hashable { var tab: AppTab; var route: Route }
    private static var guardRule = RepeatedPush<Page>()

    static func allows(_ route: Route, tab: AppTab, depth: Int) -> Bool {
        guardRule.allows(Page(tab: tab, route: route), depth: depth, now: ProcessInfo.processInfo.systemUptime)
    }
}

struct RouteView: View {
    let route: Route
    var body: some View {
        switch route {
        case .detail(let m): DetailView(item: m)
        case .folder(let f): FolderRouteView(folder: f)   // Wave G2: genre folders → GenrePageView
        case .collection(let id): CollectionView(collectionID: id)
        case .streams(let r): StreamListView(request: r)
        case .person(let id, let name): PersonView(personID: id, name: name)
        }
    }
}

struct ProfilePickerView: View {
    @Environment(AppModel.self) var model
    @Environment(\.theme) private var theme
    let done: () -> Void
    var body: some View {
        VStack(spacing: theme.space.xxl) {
            Text("Wer schaut?").textRole(.display)
            HStack(spacing: theme.space.m) {
                let profiles = model.stored.profiles
                ForEach(Array(profiles.enumerated()), id: \.element.id) { i, p in
                    // Each profile shows its own accent; the system settings come from the root theme.
                    let color = ThemeValues.make(p.themeLook, reduceMotion: theme.system.reduceMotion,
                                                 reduceTransparency: theme.system.reduceTransparency).color
                    Button {
                        model.switchProfile(p.id); done()
                    } label: {
                        ProfilePickerLabel(name: p.name, accent: color.accent, onAccent: color.onAccent)
                    }
                    // Build 4 follow-up 2: `.borderless` gave this label no focus sign on tvOS (device test 25.11.).
                    .buttonStyle(ProfilePickerButtonStyle(ring: color.accent, onFocus: {
                        RemoteLog.info("fokus", "Profilwahl: Fokus auf Profil \(i + 1) von \(profiles.count)")
                    }))
                    .accessibilityLabel(p.name)
                    .accessibilityHint("Profil \(i + 1) von \(profiles.count). Auswählen öffnet dieses Profil.")
                }
            }
        }
        .settingsSurface()
    }
}

/// Circle in the profile's own accent (letter in `onAccent`) and the name below.
private struct ProfilePickerLabel: View {
    let name: String
    let accent: Color
    let onAccent: Color
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.space.m) {
            Text(String(name.prefix(1))).font(theme.type.glyph(.monogram))
                .foregroundStyle(onAccent)
                .frame(width: Theme.Layout.profileCircle, height: Theme.Layout.profileCircle)
                .background(accent.gradient, in: Circle())
            // Font only (no `textRole`): the button style dims the name at rest through the foreground.
            Text(name).font(theme.type.font(.sectionTitle).weight(.regular))
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        // Same width for every name, so the circles stand evenly.
        .frame(width: Theme.Layout.profileColumn)
    }
}

/// Build 4 follow-up 2: focus-aware style of the profile picker: focused, the circle grows and gets an accent ring
/// with a gap, the name turns primary and the whole label lifts with the focus shadow; at rest no ring, name dimmed.
private struct ProfilePickerButtonStyle: ButtonStyle {
    /// Outer size of the ring (circle + gap + stroke on both sides).
    static let ringSize: CGFloat = Theme.Layout.profileCircle
        + 2 * (Theme.Layout.profileRingGap + Theme.Layout.profileRingWidth)
    let ring: Color
    let onFocus: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        PickerBody(configuration: configuration, ring: ring, onFocus: onFocus)
    }

    private struct PickerBody: View {
        let configuration: Configuration
        let ring: Color
        let onFocus: () -> Void
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            let shadow = theme.elevation.focus
            configuration.label
                .foregroundStyle(focused ? theme.color.primary : theme.color.secondary)
                .overlay(alignment: .top) {
                    Circle()
                        .strokeBorder(ring, lineWidth: Theme.Layout.profileRingWidth)
                        .frame(width: ProfilePickerButtonStyle.ringSize, height: ProfilePickerButtonStyle.ringSize)
                        // The ring is centred on the circle (top of the label), not on the whole label.
                        .offset(y: -(ProfilePickerButtonStyle.ringSize - Theme.Layout.profileCircle) / 2)
                        .opacity(focused ? 1 : 0)
                }
                .scaleEffect(configuration.isPressed ? theme.focus.pressedScale : (focused ? Theme.Layout.profileFocusScale : 1))
                .shadow(color: .black.opacity(focused ? shadow.opacity : 0),
                        radius: focused ? shadow.radius : 0, y: focused ? shadow.y : 0)
                .animation(theme.motion.focusChange(focused), value: focused)
                .animation(theme.motion.pressChange(configuration.isPressed), value: configuration.isPressed)
                .onChange(of: focused) { _, f in if f { onFocus() } }
        }
    }
}
