import Foundation

/// Where the rows of Einstellungen › Aussehen stand: a few often used options on the page itself, the rest on five
/// subpages. Pure data, so a test can prove that every option of the look has exactly one place.
public enum AppearancePage: String, CaseIterable, Sendable, Hashable {
    case home, detail, player, badges, general

    public struct Section: Sendable, Hashable {
        public let title: String
        /// `LookOptionEntry.key`.
        public let keys: [String]
    }

    public static let frequent = Section(title: "Häufig gebraucht", keys: ["pageStyle", "accent", "cardShape", "cardSize", "typeScale"])
    public static let subpagesTitle = "Alles Weitere"

    public var title: String {
        switch self {
        case .home: "Startseite"
        case .detail: "Detailseite"
        case .player: "Player"
        case .badges: "Plaketten & Bewertungen"
        case .general: "Allgemein"
        }
    }

    public var detail: String {
        switch self {
        case .home: "Titelbild, Karten und Reihen, Fokus-Effekt."
        case .detail: "Aufbau, Folgen und Quellenliste."
        case .player: "Steuerleiste, Panels und Hinweise."
        case .badges: "Stil und Auswahl der Plaketten und Bewertungen."
        case .general: "Navigation, Farbe, Schrift, Bewegung, Sprache und Bilder."
        }
    }

    public var sections: [Section] {
        switch self {
        case .home: [Section(title: "Titelbild", keys: ["heroStyle", "heroInfo", "heroTitle", "backdropFollowsFocus"]),
                     Section(title: "Karten und Reihen", keys: ["corners", "rowSpacing", "rowTitle", "cardTitles", "expandPosters", "watchedCards"]),
                     Section(title: "Fokus-Effekt", keys: ["focusScale", "focusBorder", "focusShadow", "focusGlow"])]
        case .detail: [Section(title: "Aufbau", keys: ["layout", "titleArt", "descriptionLines", "cast"]),
                       Section(title: "Folgen und Quellen", keys: ["episodes", "sourceList"])]
        case .player: [Section(title: "Steuerleiste", keys: ["controlBar", "badges", "timeDisplay"]),
                       Section(title: "Panels und Hinweise", keys: ["trackPanel", "upNext", "stillWatching"])]
        case .badges: [Section(title: "Stil", keys: ["badgeStyle", "ratingStyle"])]
        case .general: [Section(title: "Navigation", keys: ["navigation", "clock", "settingsLayout"]),
                        Section(title: "Farbe, Schrift, Bewegung", keys: ["background", "typeCharacter", "motion"])]
        }
    }

    public var keys: [String] { sections.flatMap(\.keys) }

    /// The subpage of an option; nil = on „Aussehen“ itself.
    public static func page(of key: String) -> AppearancePage? { allCases.first { $0.keys.contains(key) } }

    static func section(of key: String) -> String? {
        ([frequent] + allCases.flatMap(\.sections)).first { $0.keys.contains(key) }?.title
    }

    /// Value of the row that opens the page: how many of its options differ from the standard; empty = none.
    public func value(overridden: (String) -> Bool) -> String {
        let n = keys.filter(overridden).count
        return n == 0 ? "" : "\(n) angepasst"
    }
}
