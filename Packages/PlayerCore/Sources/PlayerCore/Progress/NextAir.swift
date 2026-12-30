import Foundation

/// The next episode still to come, for the page of a series whose aired episodes are all seen.
public struct NextAir: Sendable, Equatable {
    /// „Nächste Folge am Do, 14. Januar“.
    public let line: String
    /// „S2 F4 · Tag eins“.
    public let episode: String

    private static let months = ["Januar", "Februar", "März", "April", "Mai", "Juni", "Juli", "August", "September", "Oktober",
                                 "November", "Dezember"]

    /// nil when no regular episode with a readable date lies ahead. A date without a time counts as out on that day.
    public static func of(_ videos: [MetaVideo], now: Date = Date(), calendar: Calendar = Upcoming.localCalendar) -> NextAir? {
        // Runs with the page: long series drop their old episodes by text, only what is left gets parsed.
        let floor = Upcoming.dayKey(now.addingTimeInterval(-2 * 86_400), calendar: calendar)
        let coming = videos.compactMap { v -> (day: Date, video: MetaVideo)? in
            guard (v.season ?? 0) > 0, v.episode != nil, let released = v.released, released >= floor else { return nil }
            if let t = ISODate.dateTime(released) { return t > now ? (t, v) : nil }
            guard let offset = Upcoming.dayOffset(released, today: now, calendar: calendar), offset > 0,
                  let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { return nil }
            return (day, v)
        }
        guard let next = coming.min(by: { ($0.day, $0.video.season ?? 0, $0.video.episode ?? 0) < ($1.day, $1.video.season ?? 0, $1.video.episode ?? 0) })
        else { return nil }
        let label = UpcomingEpisode(seriesID: "", seriesName: "", season: next.video.season ?? 0, episode: next.video.episode ?? 0,
                                    title: next.video.name ?? next.video.title, airDate: "")
        return NextAir(line: "Nächste Folge \(dayText(next.day, now: now, calendar: calendar))", episode: label.detailLabel)
    }

    private static func dayText(_ day: Date, now: Date, calendar: Calendar) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: day)).day ?? 0
        if days == 0 { return "heute" }
        if days == 1 { return "morgen" }
        let c = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
        // The year only when the month alone could mislead.
        let year = days > 300 ? " \(c.year ?? 0)" : ""
        return "am \(Upcoming.weekdays[(c.weekday ?? 1) - 1]), \(c.day ?? 0). \(months[(c.month ?? 1) - 1])\(year)"
    }
}
