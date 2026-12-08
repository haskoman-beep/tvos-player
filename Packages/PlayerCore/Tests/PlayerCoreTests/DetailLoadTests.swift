import Foundation
import Testing
@testable import PlayerCore

// Wave F-p: detail page load times and the parallel TMDB request.

@Test func typeDecidesOnlyForKnownTypes() {
    #expect(ContentKind.typeDecides("movie"))
    #expect(ContentKind.typeDecides("series"))
    #expect(ContentKind.typeDecides("anime"))
    #expect(ContentKind.typeDecides("tmdb.movie"))
    // Unknown addon types: the meta's episode list decides, so TMDB waits for it.
    #expect(!ContentKind.typeDecides("tv"))
    #expect(!ContentKind.typeDecides(""))
}

@Test func timelineLogsOnceWhenAllRequiredPartsArrived() {
    var t = DetailLoadTimeline(title: "Die Odyssee", expectsTech: true)
    t.mark(.id, ms: 425)
    t.mark(.tmdb, ms: 430)
    t.mark(.base, ms: 500)
    t.mark(.poster, ms: 460)
    #expect(t.takeLine() == nil)
    t.mark(.meta, ms: 1834)
    #expect(t.takeLine() == nil)   // tech still missing
    t.mark(.tech, ms: 3236, source: "neu, 900 Quellen")
    #expect(t.takeLine() == nil)   // not usable yet
    t.mark(.ratings, ms: 2100)
    t.mark(.usable, ms: 2200)
    #expect(t.takeLine() == nil)   // not complete yet
    t.mark(.complete, ms: 3300)
    #expect(t.takeLine() == "Ladezeiten Die Odyssee · ID 425 ms · TMDB 430 ms · Basis 500 ms · Meta 1834 ms · Poster 460 ms · Technik 3236 ms (neu, 900 Quellen) · Bewertung 2100 ms · Bedienbar 2200 ms · Vollständig 3300 ms")
    #expect(t.takeLine() == nil)
    #expect(t.takeLine(force: true) == nil)
}

@Test func timelineKeepsTheFirstArrival() {
    var t = DetailLoadTimeline(title: "x", expectsTech: true)
    t.mark(.tech, ms: 12, source: "Cache")
    t.mark(.tech, ms: 900, source: "neu, 3 Quellen")
    t.mark(.id, ms: -5)
    #expect(t.times[.tech] == 12)
    #expect(t.techSource == "Cache")
    #expect(t.times[.id] == 0)
}

@Test func seriesTimelineNeedsNoTechAndForceShowsMissingParts() {
    var s = DetailLoadTimeline(title: "Serie", expectsTech: false)
    s.mark(.id, ms: 0)
    s.mark(.tmdb, ms: 300)
    s.mark(.base, ms: 310)
    s.mark(.meta, ms: 800)
    s.mark(.usable, ms: 820)
    s.mark(.complete, ms: 830)
    #expect(s.takeLine() == "Ladezeiten Serie · ID 0 ms · TMDB 300 ms · Basis 310 ms · Meta 800 ms · Poster – · Bewertung – · Bedienbar 820 ms · Vollständig 830 ms")

    var m = DetailLoadTimeline(title: "Film", expectsTech: true)
    m.mark(.id, ms: 0)
    #expect(m.takeLine() == nil)
    #expect(m.takeLine(force: true) == "Ladezeiten Film · ID 0 ms · TMDB – · Basis – · Meta – · Poster – · Technik – · Bewertung – · Bedienbar – · Vollständig –")
    #expect(m.logged)
}

@Test func detailTimelineWaitsForUsable() {
    var t = DetailLoadTimeline(title: "Serie", expectsTech: false)
    t.mark(.id, ms: 0); t.mark(.tmdb, ms: 300); t.mark(.base, ms: 310); t.mark(.meta, ms: 800)
    #expect(t.takeLine() == nil)                       // not usable yet
    t.mark(.ratings, ms: 900); t.mark(.usable, ms: 950); t.mark(.complete, ms: 960)
    #expect(t.takeLine() == "Ladezeiten Serie · ID 0 ms · TMDB 300 ms · Basis 310 ms · Meta 800 ms · Poster – · Bewertung 900 ms · Bedienbar 950 ms · Vollständig 960 ms")
}

@Test func detailTimelineLeftBeforeUsable() {
    var t = DetailLoadTimeline(title: "Film", expectsTech: true)
    t.mark(.id, ms: 10)
    #expect(t.takeLine(force: true) == "Ladezeiten Film · ID 10 ms · TMDB – · Basis – · Meta – · Poster – · Technik – · Bewertung – · Bedienbar – · Vollständig –")
}

@Test func sharedLookupRetriesOnlyAfterAnError() {
    let found = SharedLookup<Int>.found(7), none = SharedLookup<Int>.none, failed = SharedLookup<Int>.failed
    #expect(found.value == 7 && !found.retriesOnJoin)
    // „kein TMDB-Treffer“: no second lookup, no second log line.
    #expect(none.value == nil && !none.retriesOnJoin)
    #expect(failed.value == nil && failed.retriesOnJoin)
}

@Test func detailHeadTimingMatchesOnlyTheSamePush() {
    #expect(DetailHeadTiming.ms(pushedID: "tt1", pushedUptime: 10.0, itemID: "tt1", appearedUptime: 10.12) == 120)
    #expect(DetailHeadTiming.ms(pushedID: "tt1", pushedUptime: 10.0, itemID: "tt2", appearedUptime: 10.12) == nil)
    #expect(DetailHeadTiming.ms(pushedID: "tt1", pushedUptime: nil, itemID: "tt1", appearedUptime: 10.12) == nil)
    #expect(DetailHeadTiming.ms(pushedID: nil, pushedUptime: 10.0, itemID: "tt1", appearedUptime: 10.12) == nil)
    #expect(DetailHeadTiming.ms(pushedID: "tt1", pushedUptime: 10.0, itemID: "tt1", appearedUptime: 16.0) == nil)
    #expect(DetailHeadTiming.ms(pushedID: "tt1", pushedUptime: 10.0, itemID: "tt1", appearedUptime: 9.5) == nil)
}

@Test func timelineNeedsBaseAndComplete() {
    var t = DetailLoadTimeline(title: "x", expectsTech: false)
    #expect(t.required == [.id, .tmdb, .base, .meta, .usable, .complete])
    #expect(DetailLoadTimeline(title: "x", expectsTech: true).required == [.id, .tmdb, .base, .meta, .tech, .usable, .complete])
    t.mark(.id, ms: 0); t.mark(.tmdb, ms: 100); t.mark(.base, ms: 300); t.mark(.meta, ms: 500); t.mark(.usable, ms: 600)
    #expect(t.takeLine() == nil)
    t.mark(.complete, ms: 900)
    let line = t.takeLine()
    #expect(line?.contains("Basis 300 ms") == true)
    #expect(line?.contains("Vollständig 900 ms") == true)
}
