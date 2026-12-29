import Testing
@testable import PlayerCore

// Order of the rows below a title (user decision 30.12.: the studios stand above the cast).

@Test func studiosStandAboveTheCast() {
    #expect(DetailSection.order(cast: true, studios: true, series: true, similar: true, about: true)
            == [.studios, .cast, .series, .similar, .about])
}

@Test func emptySectionsAreLeftOut() {
    #expect(DetailSection.order(cast: true, studios: false, series: false, similar: true, about: false) == [.cast, .similar])
    #expect(DetailSection.order(cast: false, studios: false, series: false, similar: false, about: false).isEmpty)
}
