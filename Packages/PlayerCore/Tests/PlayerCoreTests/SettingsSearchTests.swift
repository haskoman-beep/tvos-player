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

@Test func settingsSearchLeadsToTheRowItself() {
    #expect(SettingsSearch.search("profil löschen").first?.rowKey == "Profil löschen")
    #expect(titles("trakt client id").contains("Trakt Client ID"))
    #expect(titles("neu laden").contains("Fusion-Kit neu laden"))
}

/// The jump looks a row up by its title or its `searchKey`, so index and app source must not drift apart. Files of
/// subpages are left out by name; a new file in Views/Settings is checked. Titles put together at run time are not seen.
@Test func settingsSearchMatchesTheRowsOfTheApp() throws {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    let views = root.appendingPathComponent("App/Sources/Views")
    let subpages: Set<String> = ["CollectionLinksView", "DeviceCheckSettings", "NuvioImportRow", "NuvioSettings", "SettingsKit",
                                 "SettingsListView", "SettingsSearchView", "SettingsTilesView", "UpdatePage"]
    var files = try FileManager.default.contentsOfDirectory(at: views.appendingPathComponent("Settings"), includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "swift" && !subpages.contains($0.deletingPathExtension().lastPathComponent) }
    files += ["Views/Player/SkipSettingsRows.swift", "Views/Player/PlayerPictureSound.swift", "AppModel+StreamSearch.swift"]
        .map { root.appendingPathComponent("App/Sources/" + $0) }
    let source = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")

    let byName = Set(SkipSettings.configurableKinds.map(SkipSettings.title) + ["Trakt", "Simkl", NuvioTexts.rowTitle])
    for e in SettingsSearch.entries where !e.rowKey.hasPrefix(SettingsSearch.lookPrefix) && !byName.contains(e.rowKey) {
        #expect(source.contains("itle: \"\(e.rowKey)\"") || source.contains("itle = \"\(e.rowKey)\"")
                || source.contains("searchKey: \"\(e.rowKey)\""), "no row for \(e.rowKey)")
    }
    // Rows of subpages that share a file with their page.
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
    // A title that depends on the state needs a constant `searchKey`: without it the row loses the focus when it changes.
    for row in source.components(separatedBy: "SettingsRow(").dropFirst()
    where row.prefix(300).firstMatch(of: /title: \w+ \? "/) != nil {
        let key = row.firstMatch(of: /searchKey: "([^"]+)"/).map { String($0.1) }
        #expect(key.map(known.contains) == true, "changing title without a known searchKey: \(row.prefix(200))")
    }
}

/// One place per setting: the test switches stand on their own subpage, doubled rows are gone.
@Test func settingsHaveNoDoubledRows() {
    let all = SettingsSearch.entries
    #expect(!all.contains { $0.category == .system && $0.title == "Nach Update suchen" })
    #expect(titles("nach update suchen").first == "App aktualisieren")
    #expect(!all.contains { $0.title == "Collection-Link hinzufügen" || $0.title == "Ton & Untertitel öffnen" })
    #expect(titles("collection link").contains("Collections importieren"))
    #expect(titles("alte karte").first == "Alte Karte (Test)")
    #expect(all.filter { $0.title.hasSuffix("(Test)") }.allSatisfy { $0.rowKey == "Testschalter" })
}
