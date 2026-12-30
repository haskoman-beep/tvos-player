import Foundation

/// One setting the search can find.
public struct SettingsSearchEntry: Sendable, Hashable, Identifiable {
    public let title: String
    public let category: SettingsCategory
    /// Section (or subpage) the row stands in; nil = directly on the page.
    public let section: String?
    /// Subpage of „Aussehen“ the row stands on; nil = on the category page.
    public let page: AppearancePage?
    /// The row that gets the focus: its title or `searchKey`, or `SettingsSearch.lookKey` for a row of „Mein
    /// Look“. Differs from `title` when the setting is on a subpage (then the row that opens it) or the row's own title
    /// says too little.
    public let rowKey: String
    /// Other words people use for it.
    public let keywords: String
    /// When the row is only there under a condition.
    public let note: String?

    public var id: String { category.rawValue + "/" + rowKey + "/" + title }
    /// „Bild & Ton › Klang“.
    public var path: String { [category.title, page?.title, section].compactMap(\.self).joined(separator: " › ") }
}

/// Search over all settings rows. The list is kept by hand next to the settings tree; a test compares it with the row
/// titles written out in the app source, so a renamed or new row shows up there.
public enum SettingsSearch {
    public static let lookPrefix = "look."
    public static func lookKey(_ key: String) -> String { lookPrefix + key }

    public static let entries: [SettingsSearchEntry] = rows + look

    /// Every word must occur in title, keywords, path or note. Title hits first (whole title, then its beginning), then
    /// keywords, then the rest; within a rank the order of the settings. Case, accents and umlaut spelling do not matter.
    /// Without any hit, words of four letters and more may differ in one letter.
    public static func search(_ query: String) -> [SettingsSearchEntry] {
        let words = RowCatalog.fold(query).split(separator: " ").map(String.init)
        let alt = RowCatalog.fold(query, transliterate: true).split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        let exact = ranked(words, alt, typos: false)
        return exact.isEmpty ? ranked(words, alt, typos: true) : exact
    }

    private static func ranked(_ words: [String], _ alt: [String], typos: Bool) -> [SettingsSearchEntry] {
        func found(_ w: [String], in text: String) -> Bool {
            w.allSatisfy { word in
                if text.contains(word) { return true }
                return typos && word.count >= 4 && text.split { !$0.isLetter && !$0.isNumber }
                    .contains { oneEditApart(word, String($0)) }
            }
        }
        /// Plain folding against plain text, or both with ae/oe/ue.
        func matches(_ text: String) -> Bool {
            let plain = RowCatalog.fold(text), other = RowCatalog.fold(text, transliterate: true)
            return found(words, in: plain) || found(words, in: other) || found(alt, in: other)
        }
        let whole = words.joined(separator: " ")
        var out: [(rank: Int, entry: SettingsSearchEntry)] = []
        for e in entries {
            let title = RowCatalog.fold(e.title)
            let rank: Int
            if title == whole { rank = 0 }
            else if title.hasPrefix(whole) { rank = 1 }
            else if matches(e.title) { rank = 2 }
            else if matches(e.title + " " + e.keywords) { rank = 3 }
            else if matches([e.title, e.keywords, e.path, e.note ?? ""].joined(separator: " ")) { rank = 4 }
            else { continue }
            out.append((rank, e))
        }
        return out.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element.entry)
    }

    /// One letter changed, added or missing, or two neighbours swapped.
    static func oneEditApart(_ a: String, _ b: String) -> Bool {
        var x = Array(a), y = Array(b)
        guard abs(x.count - y.count) <= 1 else { return false }
        while let f = x.first, f == y.first { x.removeFirst(); y.removeFirst() }
        while let l = x.last, l == y.last { x.removeLast(); y.removeLast() }
        return x.count <= 1 && y.count <= 1 || (x.count == 2 && x == y.reversed())
    }

    // MARK: Entries

    private static func e(_ c: SettingsCategory, _ section: String?, _ title: String, _ keywords: String = "",
                          row: String? = nil, page: AppearancePage? = nil, note: String? = nil) -> SettingsSearchEntry {
        SettingsSearchEntry(title: title, category: c, section: section, page: page, rowKey: row ?? title, keywords: keywords, note: note)
    }

    private static let look: [SettingsSearchEntry] = LookOptionCatalog.rows.map { o in
        SettingsSearchEntry(title: o.label, category: .appearance, section: AppearancePage.section(of: o.key),
                            page: AppearancePage.page(of: o.key), rowKey: lookKey(o.key),
                            keywords: ([lookWords[o.key] ?? ""] + o.choices.map(\.label)).joined(separator: " "), note: nil)
    }

    private static let lookWords: [String: String] = [
        "navigation": "Menü Seitenleiste Tabs", "clock": "Uhrzeit Zeit", "settingsLayout": "Menü Ansicht",
        "accent": "Farbe Theme Design", "background": "OLED Farbe schwarz dunkel Theme", "typeScale": "Text größer Schrift",
        "typeCharacter": "Font Schriftart", "motion": "Animation Überblendung Übergang", "heroStyle": "Titelbild Banner groß",
        "heroInfo": "Titelbild Text Beschreibung", "heroTitle": "Titelbild", "backdropFollowsFocus": "Titelbild Bild wechselt",
        "cardShape": "Kacheln Poster", "cardSize": "Kacheln Postergröße", "corners": "Radius rund Kacheln",
        "rowSpacing": "Abstand Kacheln", "rowTitle": "Überschrift", "cardTitles": "Name Kacheln", "expandPosters": "Vorschau",
        "focusScale": "Fokus Vergrößerung", "focusBorder": "Fokus", "focusShadow": "Fokus", "focusGlow": "Fokus Glow",
        "layout": "Detailseite", "descriptionLines": "Detailseite Text", "cast": "Detailseite Schauspieler",
        "badgeStyle": "Detailseite Badges", "ratingStyle": "Detailseite IMDb Rating", "sourceList": "Streams Detailseite",
        "controlBar": "Player", "badges": "Player Badges", "timeDisplay": "Player Restzeit Uhrzeit",
        "trackPanel": "Player Audio", "upNext": "Player Autoplay", "stillWatching": "Player", "episodes": "Serie Detailseite",
        "titleArt": "Logo Poster Detailseite", "pageStyle": "Design Theme Knöpfe Buttons Bühne Startseite Detailseite",
        "watchedCards": "Gesehen Häkchen dunkel ausgegraut Kacheln",
    ]

    private static let rows: [SettingsSearchEntry] = [
        e(.profile, "Profile", "Neues Profil …", "Benutzer anlegen hinzufügen Account"),
        e(.profile, "Profile", "Profil löschen", "Benutzer entfernen"),
        e(.profile, "Konten", "Trakt", "anmelden abmelden Login Konto Sync"),
        e(.profile, "Konten", "Simkl", "anmelden abmelden Login Konto Sync"),
        e(.profile, "Konten", NuvioTexts.rowTitle, "anmelden abmelden Login Sync"),
        e(.profile, "Schlüssel", "TMDB-Schlüssel", "API Key"),
        e(.profile, "Schlüssel", "MDBList-Schlüssel", "API Key Bewertungen"),
        e(.profile, "Schlüssel", "TorBox", "API Key Schlüssel Debrid"),
        e(.profile, "Fortschritt", "Fortschritt & Gesehen", "Weiterschauen Watched Verlauf Trakt lokal"),
        e(.addons, "Installierte Addons", "Addon hinzufügen", "Manifest installieren entfernen Reihenfolge"),
        e(.addons, "Suche", "Zeitgrenze je Addon", "Timeout warten langsam"),
        e(.sources, "Auswahl", "Quellen sortieren", "Streams Reihenfolge Smart Cache"),
        e(.sources, "Auswahl", "Sofort abspielen anzeigen", "Direkt starten beste Quelle"),
        e(.sources, "Liste", "App-Plaketten in der Liste", "Badges Größe sofort"),
        e(.sources, "Liste", "Quellen vorladen", "Prefetch schneller Streams"),
        e(.home, "Reihen", "Reihen & Collections", "Startseite ordnen ausblenden Kataloge sortieren"),
        e(.home, "Reihen", "Fusion-Kit", "Widgets"),
        e(.home, "Reihen", "Fusion-Kit neu laden", "aktualisieren", row: "Neu laden", note: "nur mit eingeschaltetem Fusion-Kit"),
        e(.home, "Reihen", "Trakt Client ID", "Schlüssel Key", note: "nur mit eingeschaltetem Fusion-Kit"),
        e(.home, "Reihen", "Collections importieren", "Link Code Liste Handy"),
        e(.home, "Reihen", "Collection-Link hinzufügen", "Widget Preview Pack Import"),
        e(.home, "Reihen", "Ton bei Kachel-Animation", "Video Vorschau Sound"),
        e(.home, "Titelbild", "Titelbild zeigt", "Hero Reihe", note: "nur mit eingeschaltetem Hero"),
        e(.home, "Kalender", "Sendezeiten von TVmaze", "Uhrzeit Zeitzone Serien"),
        e(.appearance, nil, "Mein Look", "Theme Design zurücksetzen Standard"),
        e(.appearance, "Sprache und Bilder", "Sprache der App", "Language Deutsch Englisch Titel", page: .general),
        e(.appearance, "Auswahl", "Qualität auf Postern", "4K HDR Badges Kacheln", page: .badges),
        e(.appearance, "Sprache und Bilder", "Bilder vom Metadaten-Addon", "Poster Logo", page: .general),
        e(.appearance, "Sprache und Bilder", "Bilder ungesehener Folgen weichzeichnen", "Spoiler Schutz Serie", page: .general),
        e(.appearance, "Auswahl", "Bewertungen", "IMDb Rotten Tomatoes Trakt Rating", page: .badges),
        e(.appearance, "Auswahl", "Plaketten im Detail", "Badges HDR Codec Auflösung", page: .badges),
        e(.appearance, "Auswahl", "Eigener Bewertungs-Icon-Satz", "Symbole Logos", page: .badges),
        e(.playback, "Folgen", "Nächste Folge automatisch", "Autoplay Serie weiter"),
        e(.playback, "Folgen", "„Noch da?“ fragen", "Schlafen eingeschlafen Serie"),
    ] + SkipSettings.configurableKinds.map {
        e(.playback, "Überspringen", SkipSettings.title($0), "überspringen Skip Knopf automatisch")
    } + [
        e(.playback, "Überspringen", "Karte nach dem Film", "Empfehlungen Abspann"),
        e(.playback, "Steuerung", "Sprungweite", "Sekunden spulen vor zurück iPhone Fernbedienung"),
        e(.playback, "Steuerung", "Ton & Untertitel öffnen", "Panel Player"),
        e(.playback, "Steuerung", "Bildschirmschoner in der Pause", "Screensaver"),
        e(.playback, "Zwischenspeichern", "Film zwischenspeichern", "Cache Puffer Speicher Buffer"),
        e(.audio, "Sprache", "Tonsprache", "Audio Deutsch Englisch Original"),
        e(.audio, "Sprache", "Untertitel", "Subtitles erzwungen aus"),
        e(.audio, "Sprache", "Untertitelsprache", "Subtitles Deutsch Englisch"),
        e(.audio, nil, "Untertitel-Aussehen", "Subtitles Stil"),
        e(.audio, "Untertitel-Aussehen", "Größe", "Untertitel Schrift", row: "Untertitel-Aussehen"),
        e(.audio, "Untertitel-Aussehen", "Lage", "Untertitel Position Höhe", row: "Untertitel-Aussehen"),
        e(.audio, "Untertitel-Aussehen", "Umriss", "Untertitel Rand Kontur", row: "Untertitel-Aussehen"),
        e(.audio, "Untertitel-Aussehen", "Hintergrund", "Untertitel Kasten", row: "Untertitel-Aussehen"),
        e(.audio, "Untertitel-Aussehen", "Helligkeit bei HDR/Dolby Vision", "Untertitel blenden", row: "Untertitel-Aussehen"),
        e(.audio, "Merken", "Spur-Wahl je Serie merken", "Audio Untertitel Tonspur"),
        e(.audio, "Merken", "Gemerkte Spur-Wahl löschen …", "zurücksetzen vergessen",
          note: "nur wenn „Spur-Wahl je Serie merken“ an ist"),
        e(.picture, "Bild", "HDMI-Modus zwischen Folgen halten", "Schwarzbild umschalten Bildrate fps"),
        e(.picture, "Bild", "Fernseher kann Dolby Vision (fest)", "HDR DV erzwingen"),
        e(.picture, "Bild", "Dolby Vision FEL einrechnen", "Profil 7 Remux HDR DV"),
        e(.picture, "Anlage", "Ton-Anlage", "Receiver eARC Soundbar Surround TrueHD DTS PCM Audio"),
        e(.picture, "Anlage", "Immer Stereo", "Lautsprecher Downmix Audio"),
        e(.picture, "Klang", "Nachtmodus", "leise laut Audio Kompressor"),
        e(.picture, "Klang", "Dialog anheben", "Stimmen Sprache lauter Audio"),
        e(.picture, "Klang", "Lautstärke angleichen", "Loudness LUFS Audio"),
        e(.picture, "Versatz", "Ton-Versatz", "Lippensynchron Verzögerung Audio Delay Sync"),
        e(.picture, "Prüfen", "Gerätecheck", "HDR Dolby Atmos Formate Codec Test"),
        e(.system, "App", "App aktualisieren", "Update Version Build atvloadly"),
        e(.system, "App", "Nach Update suchen", "Version Build prüfen"),
        e(.system, "App", "Lizenzen", "Open Source"),
        e(.system, "Diagnose", "Ruckler protokollieren", "Hänger Log"),
        e(.system, "Diagnose", "Gesichter bei Pause prüfen (Test)", "X-Ray"),
        e(.system, "Diagnose", "Alte Karte (Test)", "Kacheln"),
        e(.system, "Diagnose", "Hintergrund-Ruhe (Test)", "Wartezeit"),
        e(.system, "Diagnose", "Fern-Log", "Protokoll senden Empfänger"),
        e(.system, "Diagnose", "Verlauf", "Log Fehler Protokoll"),
        e(.system, "Zwischenspeicher", "Katalog-Zwischenspeicher leeren …", "Cache löschen"),
    ]
}
