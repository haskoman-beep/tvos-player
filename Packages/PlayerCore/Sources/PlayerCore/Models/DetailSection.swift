/// Rows below a title, in the order of the page: who made it, who is in it, then where to go next.
public enum DetailSection: Sendable, CaseIterable {
    case studios, cast, series, similar, about

    /// The sections that have content.
    public static func order(cast: Bool, studios: Bool, series: Bool, similar: Bool, about: Bool) -> [DetailSection] {
        allCases.filter {
            switch $0 {
            case .studios: studios
            case .cast: cast
            case .series: series
            case .similar: similar
            case .about: about
            }
        }
    }
}
