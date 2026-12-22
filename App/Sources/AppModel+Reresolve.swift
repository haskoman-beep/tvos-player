import Foundation
import PlayerCore

extension AppModel {
    /// Link der laufenden Quelle neu auflösen (abgelaufener Debrid-Link): das Addon der gemerkten Quelle
    /// frisch fragen (am Quellen- und am URL-Cache vorbei, höchstens `AddonSearch.reresolveLimit`) und genau dieselbe Datei suchen; mit den Kopfzeilen der frischen
    /// Quelle. nil = nicht gefunden.
    func freshStream(for r: PlayRequest) async -> (url: URL, headers: [String: String])? {
        guard let last = progress.lastSource(for: r.id), last.contentID == r.id else {
            RemoteLog.info("player", "Neu auflösen: keine gemerkte Quelle für \(r.id)"); return nil
        }
        // Task 3.6 (A-A-9): the remembered label points at one installation, also among same-named ones.
        guard let addon = AddonIdentity.addon(labeled: last.addon, in: profile.addons) else {
            RemoteLog.info("player", "Neu auflösen: Addon \(last.addon) nicht installiert"); return nil
        }
        let client = addons, limit = AddonSearch.reresolveLimit(profile: profile.addonTimeout)
        switch await AddonSearch.withDeadline(limit, { try await client.streams(addon, type: r.type, id: r.id) }) {
        case .success(let list):
            let hit = last.exactStream(in: list)
            RemoteLog.info("player", "Neu auflösen bei \(last.addon): \(list.count) Quellen · \(hit == nil ? "Datei nicht mehr da" : "frischer Link")")
            guard let hit, let url = hit.url.flatMap(URL.init(string:)) else { return nil }
            return (url, hit.behaviorHints?.proxyHeaders?.request ?? [:])
        case .failure(let error):
            RemoteLog.error("player", "Neu auflösen fehlgeschlagen: \(error)")
            return nil
        case nil:
            RemoteLog.error("player", "Neu auflösen bei \(last.addon): keine Antwort nach \(Int(limit)) s")
            return nil
        }
    }
}
