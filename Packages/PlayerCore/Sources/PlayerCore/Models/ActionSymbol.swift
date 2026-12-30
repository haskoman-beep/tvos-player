/// SF Symbols of the buttons and menu entries: one line family (medium weight), one symbol per meaning in the whole app.
/// Filled only where a button shows a state that is on (`watchlist(on:)`, `seen(_:)`, `seriesSeen(_:)`), always as the
/// filled form of the same symbol, so nothing jumps when the state changes. All exist on tvOS 18.
public enum ActionSymbol {
    public static let restart = "backward.end"
    public static let otherSource = "slider.horizontal.3"
    public static let markUnwatched = "arrow.uturn.backward"
    /// Out of „Weiterschauen“: the title stays, it only leaves the row.
    public static let remove = "eye.slash"
    public static let close = "xmark"
    public static let episodeSeen = "checkmark.rectangle"
    public static let seenUpTo = "checklist.checked"
    public static let detail = "info.circle"
    public static let editRow = "pencil"
    public static let hide = "rectangle.slash"
    public static let delete = "trash"
    public static let trailer = "film"
    public static let more = "ellipsis"
    public static let episodes = "square.stack.3d.up"

    public static func watchlist(on: Bool) -> String { on ? "bookmark.fill" : "bookmark" }
    public static func seen(_ seen: Bool) -> String { seen ? "checkmark.circle.fill" : "checkmark.circle" }
    /// A whole season or series.
    public static func seriesSeen(_ seen: Bool) -> String { seen ? "checkmark.square.fill" : "checkmark.square" }
}

extension TileMenuAction {
    public var symbol: String {
        switch self {
        case .restart: ActionSymbol.restart
        case .otherSource: ActionSymbol.otherSource
        case .watchlistAdd: ActionSymbol.watchlist(on: false)
        case .watchlistRemove: "bookmark.slash"
        case .markWatched: ActionSymbol.seen(false)
        case .markEpisodeWatched: ActionSymbol.episodeSeen
        case .markUnwatched: ActionSymbol.markUnwatched
        case .removeFromContinue: ActionSymbol.remove
        case .openDetail: ActionSymbol.detail
        }
    }
}
