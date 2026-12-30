/// SF Symbols of the buttons and menu entries: plain lines without a circle, one symbol per meaning in the whole app.
/// Filled only where a button shows a state that is on (`watchlist(on:)`, `seen(_:)`).
public enum ActionSymbol {
    public static let restart = "backward.end"
    public static let otherSource = "square.stack"
    public static let markUnwatched = "arrow.uturn.backward"
    public static let remove = "xmark"
    public static let episodeSeen = "checkmark.rectangle"
    public static let seenUpTo = "checkmark.rectangle.stack"
    public static let detail = "info"
    public static let editRow = "pencil"
    public static let hide = "rectangle.slash"
    public static let delete = "trash"
    public static let trailer = "play.rectangle"
    public static let more = "ellipsis"

    public static func watchlist(on: Bool) -> String { on ? "bookmark.fill" : "bookmark" }
    public static func seen(_ seen: Bool) -> String { seen ? "checkmark.circle.fill" : "checkmark" }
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
