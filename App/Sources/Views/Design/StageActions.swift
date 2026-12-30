import SwiftUI
import PlayerCore

/// Round button „Merken“ of the stage; not there when no service with a watchlist is connected.
struct StageWatchlistButton: View {
    @Environment(AppModel.self) private var model
    let item: MetaPreview

    var body: some View {
        let action = model.tileMenu(for: item, inContinueRow: false).first { $0 == .watchlistAdd || $0 == .watchlistRemove }
        if let action {
            let on = action == .watchlistRemove
            Button { Task { await model.perform(action, on: item) } } label: {
                Label(on ? "Gemerkt" : "Merken", systemImage: ActionSymbol.watchlist(on: on))
            }
            .buttonStyle(StageButtonStyle(kind: .circle, name: on ? "Gemerkt" : "Merken", active: on))
        }
    }
}

/// Round button „Gesehen“ of a film.
struct StageSeenButton: View {
    @Environment(AppModel.self) private var model
    let item: MetaPreview

    var body: some View {
        let seen = model.tileMenu(for: item, inContinueRow: false).contains(.markUnwatched)
        Button { Task { await model.perform(seen ? .markUnwatched : .markWatched, on: item) } } label: {
            Label(seen ? "Gesehen" : "Als gesehen markieren", systemImage: ActionSymbol.seen(seen))
        }
        .buttonStyle(StageButtonStyle(kind: .circle, name: seen ? "Gesehen" : "Als gesehen", active: seen))
    }
}
