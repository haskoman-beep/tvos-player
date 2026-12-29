import SwiftUI
import PlayerCore

/// Category „Aussehen“: „Mein Look“, the often used options and five subpages (`AppearancePage`).
struct AppearanceSettings: View {
    @Environment(AppModel.self) var model

    var body: some View {
        let rows = model.profile.lookRows
        CategoryPage(.appearance) {
            LookHeaderRow()
            LookOptionRows(sections: [AppearancePage.frequent])
            SettingsSection(AppearancePage.subpagesTitle) {
                ForEach(AppearancePage.allCases, id: \.self) { page in
                    SettingsLinkRow(symbol: "paintpalette", tint: SettingsCategory.appearance.tint, title: page.title,
                                    detail: page.detail, value: page.value(overridden: rows.isOverridden),
                                    look: page.keys.first.map { .init(key: $0, isPage: true) }) {
                        AppearanceSubpage(page: page)
                    }
                }
            }
        }
    }
}

/// One subpage of „Aussehen“: its look options and the rows that are not part of the look.
struct AppearanceSubpage: View {
    let page: AppearancePage
    var keepsTarget = false
    @Environment(AppModel.self) var model
    @ObservedObject private var icons = RatingIconStore.shared

    private let tint = SettingsCategory.appearance.tint

    var body: some View {
        SettingsSubpage(title: page.title, summary: page.detail, keepsTarget: keepsTarget, summaryInPane: true) {
            LookOptionRows(sections: page.sections)
            switch page {
            case .badges: badgeRows
            case .general: generalRows
            case .home, .detail, .player: EmptyView()
            }
        }
        .task(id: model.profile.sources.ratingIconSetURL) { icons.ensure(model.profile.sources.ratingIconSetURL) }
    }

    private var generalRows: some View {
        SettingsSection("Sprache und Bilder") {
            SettingsChoiceRow(symbol: "globe", tint: tint, title: "Sprache der App",
                              detail: "Sprache von Titeln, Beschreibungen und Katalogen.",
                              options: AppLanguage.allCases, selection: model.binding(\.language),
                              alwaysList: true, label: SettingsSummary.languageName)
            MetadataAddonImagesSettingRow()
            SpoilerSettingsRow()
        }
    }

    private var badgeRows: some View {
        let a = model.profile.appearance
        return SettingsSection("Auswahl") {
            SettingsLinkRow(symbol: "list.bullet", tint: tint, title: "Plaketten im Detail",
                            detail: "Einzelne Plaketten-Arten ein- und ausschalten.",
                            value: "\(BadgeDetailPage.shownCount(a.badges)) von \(BadgeDetailPage.types.count)") {
                BadgeDetailPage()
            }
            PosterQualitySettingRow()
            SettingsLinkRow(symbol: "star", tint: tint, title: "Bewertungen",
                            detail: "Welche Bewertungen auf Detailseite und Startseite stehen.",
                            value: RatingChoiceSettingRow.summary(a.titles)) {
                RatingsSettingsPage()
            }
            SettingsLinkRow(symbol: "photo.on.rectangle", tint: tint, title: "Eigener Bewertungs-Icon-Satz",
                            detail: "Eigene Bilder für Bewertungen. Adresse am Handy.",
                            value: RatingIconSettingsPage.value(model.profile.sources.ratingIconSetURL, status: icons.status)) {
                RatingIconSettingsPage()
            }
        }
    }
}

/// Unterseite „Plaketten im Detail“: die 9 Typ-Schalter (Quellenliste, Detailseite, Poster).
struct BadgeDetailPage: View {
    @Environment(AppModel.self) var model

    /// Einzeln abschaltbare Plaketten-Typen.
    static let types: [(String, WritableKeyPath<BadgeSettings, Bool>)] = [
        ("Auflösung", \.resolution), ("HDR / Dolby Vision", \.hdr), ("Quelle (REMUX, BluRay, WEB)", \.source),
        ("Videocodec", \.videoCodec), ("Tonformat", \.audio), ("Kanäle", \.channels), ("Sprachen", \.languages),
        ("Größe", \.size), ("Cache-Status (Sofort bereit / Nicht gecacht)", \.cacheStatus),
    ]

    static func shownCount(_ b: BadgeSettings) -> Int { types.filter { b[keyPath: $0.1] }.count }

    var body: some View {
        SettingsSubpage(title: "Plaketten im Detail", summary: "Quellenliste, Detailseite und Poster") {
            ForEach(Self.types.indices, id: \.self) { i in
                SettingsToggleRow(symbol: "seal", tint: SettingsCategory.appearance.tint, title: Self.types[i].0,
                                  reserveDetailSpace: false,
                                  isOn: model.binding((\Profile.appearance.badges).appending(path: Self.types[i].1)))
            }
        }
    }
}
