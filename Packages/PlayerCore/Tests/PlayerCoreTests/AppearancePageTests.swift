import Testing
@testable import PlayerCore

@Test func everyLookOptionHasExactlyOnePlace() {
    let placed = AppearancePage.frequent.keys + AppearancePage.allCases.flatMap(\.keys)
    #expect(placed.count == Set(placed).count)
    #expect(Set(placed) == Set(LookOptionCatalog.rows.map(\.key)))
}

@Test func appearanceSearchHitsNameTheirSubpage() {
    let e = SettingsSearch.entries.filter { $0.category == .appearance }
    for r in LookOptionCatalog.rows {
        #expect(e.first { $0.rowKey == SettingsSearch.lookKey(r.key) }?.page == AppearancePage.page(of: r.key))
    }
    #expect(e.first { $0.title == "Ecken" }?.path == "Aussehen › Startseite › Karten und Reihen")
    #expect(e.first { $0.title == "Akzentfarbe" }?.path == "Aussehen › Häufig gebraucht")
    #expect(e.first { $0.title == "Sprache der App" }?.page == .general)
    #expect(SettingsSearch.entries.allSatisfy { $0.page == nil || $0.category == .appearance })
}

@Test func appearancePageCountsWhatDiffers() {
    #expect(AppearancePage.home.value { _ in false } == "")
    #expect(AppearancePage.home.value { ["corners", "focusGlow", "accent"].contains($0) } == "2 angepasst")
}
