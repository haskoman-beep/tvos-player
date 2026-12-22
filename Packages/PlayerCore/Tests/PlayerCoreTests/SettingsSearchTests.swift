import Foundation
import Testing
@testable import PlayerCore

private func titles(_ q: String) -> [String] { SettingsSearch.search(q).map(\.title) }

@Test func settingsSearchFindsTitlesFirst() {
    #expect(titles("Nachtmodus").first == "Nachtmodus")
    #expect(titles("untertitelsprache").first == "Untertitelsprache")
    // A title hit stands before entries that only carry the word as a keyword or in their path.
    let hits = titles("untertitel")
    #expect(hits.first == "Untertitel")
    #expect(hits.contains("Tonsprache") == false || hits.firstIndex(of: "Untertitelsprache")! < hits.firstIndex(of: "Tonsprache")!)
}

@Test func settingsSearchKnowsOtherWords() {
    #expect(titles("receiver").contains("Ton-Anlage"))
    #expect(titles("oled").contains("Hintergrundton"))
    #expect(titles("animation").contains("Bewegung"))
    #expect(titles("lippensynchron").contains("Ton-Versatz"))
    #expect(titles("api key").contains("TMDB-Schlüssel"))
}

@Test func settingsSearchFoldsUmlautsAndNeedsEveryWord() {
    #expect(titles("schriftgrosse").first == "Schriftgröße")
    #expect(titles("schriftgroesse").first == "Schriftgröße")
    #expect(titles("dolby fel") == ["Dolby Vision FEL einrechnen"])
    #expect(titles("nachtmodus gibtsnicht").isEmpty)
    #expect(titles("  ").isEmpty)
}

@Test func settingsSearchForgivesOneTypo() {
    #expect(titles("nachtmudus").first == "Nachtmodus")
    #expect(titles("akzentfrbe").first == "Akzentfarbe")
    #expect(titles("xyzxyz").isEmpty)
    #expect(titles("tqn").isEmpty)                        // short words are never guessed
}

@Test func settingsSearchEntriesAreUnique() {
    let e = SettingsSearch.entries
    #expect(Set(e.map(\.id)).count == e.count)
    #expect(Set(e.map(\.category)) == Set(SettingsCategory.allCases))
    #expect(LookOptionCatalog.rows.allSatisfy { r in e.contains { $0.rowKey == SettingsSearch.lookKey(r.key) } })
}

/// The jump looks the row up by its title, so index and app source must not drift apart (a renamed or new row).
@Test func settingsSearchMatchesTheRowsOfTheApp() throws {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    let views = root.appendingPathComponent("App/Sources/Views")
    let files = ["Settings/ProfileSettings", "Settings/ServiceSettings", "Settings/AddonSettings", "Settings/SourceCategorySettings",
                 "Settings/StreamListSettingsRows", "Settings/HomeCategorySettings", "Settings/HomeSettings", "Settings/FusionKitSettings",
                 "Settings/AppearanceSettings", "Settings/TitleDisplaySettingsRows", "Settings/SourceSettingsRows", "Settings/PlaybackSettings",
                 "Settings/AudioSettings", "Settings/SubtitleStyleSettingsRows", "Settings/PictureSoundSettings", "Settings/SystemSettings",
                 "Settings/SystemMaintenanceRows", "Settings/LookHeaderRow", "Player/SkipSettingsRows", "Player/PlayerPictureSound"]
    var source = try files.map { try String(contentsOf: views.appendingPathComponent($0 + ".swift"), encoding: .utf8) }.joined(separator: "\n")
    source += try String(contentsOf: root.appendingPathComponent("App/Sources/AppModel+StreamSearch.swift"), encoding: .utf8)
    let byName = Set(SkipSettings.configurableKinds.map(SkipSettings.title) + ["Trakt", "Simkl", NuvioTexts.rowTitle])
    for e in SettingsSearch.entries where !e.rowKey.hasPrefix(SettingsSearch.lookPrefix) && !byName.contains(e.rowKey) {
        #expect(source.contains("\"\(e.rowKey)\""), "no row titled \(e.rowKey)")
    }
    // Rows of subpages and rows that only appear in a certain state.
    let notListed: Set<String> = [
        "Kataloge", "Server", "Nach oben", "Nach unten", "Addon entfernen …", "Addon", "Name", "Status",
        "Eingebaute Plaketten verwenden", "Adresse am Handy eintragen", "Bewertungs-Icon-Satz", "Standard wiederherstellen",
        "Ereignis-Log senden", "Gemeinsamer Schlüssel", "Nur Fehler", "Diagnose",
    ]
    let known = Set(SettingsSearch.entries.flatMap { [$0.title, $0.rowKey] })
    for m in source.matches(of: /\btitle: "([^"\\]+)"/) {
        let t = String(m.1)
        #expect(known.contains(t) || notListed.contains(t), "row „\(t)“ is missing in SettingsSearch")
    }
}
