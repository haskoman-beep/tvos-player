import Foundation
import Testing
@testable import PlayerCore

// Series page, everything aired is seen: when the next episode comes.

private let berlin: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return c
}()
private let now = ISODate.dateTime("2026-12-30T12:00:00Z")!   // Wednesday
private func video(_ s: Int, _ e: Int, _ released: String?, _ name: String? = nil) -> MetaVideo {
    var v = try! JSONDecoder().decode(MetaVideo.self, from: Data(#"{"id":"x:\#(s):\#(e)"}"#.utf8))
    v.season = s; v.episode = e; v.released = released; v.name = name
    return v
}

@Test func nextAirNamesTheEarliestEpisodeStillToCome() {
    let v = [video(1, 1, "2026-12-01"), video(1, 4, "2027-01-21", "Später"), video(1, 3, "2027-01-14", "Tag eins")]
    let n = NextAir.of(v, now: now, calendar: berlin)
    #expect(n?.line == "Nächste Folge am Do, 14. Januar")
    #expect(n?.episode == "S1 F3 · Tag eins")
}

@Test func nextAirSaysTodayAndTomorrow() {
    #expect(NextAir.of([video(1, 2, "2026-12-30T20:00:00.000Z")], now: now, calendar: berlin)?.line == "Nächste Folge heute")
    #expect(NextAir.of([video(1, 2, "2026-12-31")], now: now, calendar: berlin)?.line == "Nächste Folge morgen")
}

@Test func nextAirUsesTheLocalDayOfATimestamp() {
    // 2 a.m. UTC is 3 a.m. in Berlin; 23:30 UTC is already the next day.
    #expect(NextAir.of([video(1, 2, "2027-01-14T23:30:00Z")], now: now, calendar: berlin)?.line == "Nächste Folge am Fr, 15. Januar")
}

@Test func nextAirNamesAFarYear() {
    #expect(NextAir.of([video(2, 1, "2028-03-01")], now: now, calendar: berlin)?.line == "Nächste Folge am Mi, 1. März 2028")
}

@Test func nextAirIsSilentWithoutADateAndForSpecials() {
    #expect(NextAir.of([video(1, 1, "2026-12-01"), video(1, 2, nil), video(1, 3, "bald")], now: now, calendar: berlin) == nil)
    #expect(NextAir.of([video(0, 5, "2027-01-14")], now: now, calendar: berlin) == nil)
    // Aired today by date alone: out already, not to come.
    #expect(NextAir.of([video(1, 2, "2026-12-30")], now: now, calendar: berlin) == nil)
}
