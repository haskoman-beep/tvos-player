import SwiftUI
import PlayerCore

/// Personenseite (aus der Besetzung): Foto, Name, Biografie, darunter die Filmografie nach Beliebtheit.
struct PersonView: View {
    @Environment(AppModel.self) var model
    let personID: Int
    let name: String
    @State private var person: PersonCredits?
    @State private var failed = false
    @State private var showBio = false

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                HStack(alignment: .top, spacing: Theme.Space.xl) {
                    RemoteImage(url: person?.photo, maxPixels: 600)
                        .frame(width: 260, height: 390).clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay { if person?.photo == nil { Text(String(name.prefix(1))).font(.system(size: 90, weight: .bold)) } }
                    VStack(alignment: .leading, spacing: Theme.Space.s) {
                        Text(person?.name ?? name).textRole(.pageTitle).accessibilityAddTraits(.isHeader)
                        if let k = person?.knownFor { Text("Bekannt für: \(Self.department(k))").textRole(.rowDetail) }
                        if let b = person?.biography {
                            Button { showBio = true } label: {
                                FocusHighlight { Text(b).font(.callout).foregroundStyle(.white).lineLimit(4).multilineTextAlignment(.leading) }
                            }
                            // Not `.plain`: its focus plate is white, like the text.
                            .buttonStyle(QuietFocusStyle())
                            // The text lines up with the name; the focus plate stands out to the left.
                            .padding(.leading, -FocusHighlightMetrics.horizontalPadding)
                        } else if person?.credits.isEmpty == false {
                            // Focus stop above the posters: without it up from the first row had no target, the page
                            // stayed scrolled and the menu bar out of reach.
                            FocusHighlight { Text("Keine Biografie vorhanden.").font(.callout).quietHintStyle() }
                                .quietFocusTarget()
                                .padding(.leading, -FocusHighlightMetrics.horizontalPadding)
                        }
                        // N6 (Welle F-c): beim Laden unsichtbares Fokusziel, bei Fehler bzw. leerer Seite „Zurück“.
                        if person == nil && !failed { ProgressView().quietFocusTarget() }
                        if failed { Text("Person konnte nicht geladen werden.").textRole(.rowDetail) }
                        if failed || (person != nil && person?.biography == nil && person?.credits.isEmpty == true) {
                            FocusAnchor(kind: .back)
                        }
                    }
                    .frame(maxWidth: 1100, alignment: .leading)
                }
                // As wide as the grid, so up from the posters on the right lands here too.
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
                // Getrennt nach Art, jeweils nach Beliebtheit (Reihenfolge aus PersonCredits); leere Abschnitte entfallen.
                let credits = person?.credits ?? []
                section("Filme", credits.filter { $0.type == "movie" })
                section("Serien", credits.filter { $0.type == "series" })
            }
            .padding(.horizontal, Theme.Space.edge).padding(.vertical, Theme.Space.edgeVertical)
        }
        .tint(Color?.none)
        .settingsSurface()
        .sheet(isPresented: $showBio) { FullTextSheet(title: person?.name ?? name, text: person?.biography ?? "") }
        // Build 5 device test 1 (item 4): the way back from this page (the app closed there once).
        .onDisappear { RemoteLog.info("person", "\(personID) verlassen · \(person?.credits.count ?? 0) Titel") }
        .task {
            guard person == nil else { return }
            guard let tmdb = model.tmdb else { failed = true; RemoteLog.info("person", "kein TMDB-Key"); return }
            do {
                let p = try await tmdb.personCredits(id: personID)
                person = p
                // F-B-7: reset only on success, so the focused "Zurück" anchor of a real failure stays until content is there.
                failed = false
                RemoteLog.info("person", "\(personID) \(p.name): \(p.credits.count) Titel, Bio \(p.biography == nil ? "fehlt" : "da")")
            } catch {
                // A cancelled task (tab switch) is no failure; the next appearance loads again.
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    RemoteLog.info("person", "\(personID) laden abgebrochen")
                    return
                }
                failed = true
                RemoteLog.error("person", "\(personID) laden fehlgeschlagen: \(error)")
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ items: [MetaPreview]) -> some View {
        if !items.isEmpty {
            Text(title).textRole(.sectionTitle).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(240), spacing: Theme.Space.l), count: 6), alignment: .leading, spacing: 50) {
                ForEach(items) { m in
                    NavigationLinkish(route: .detail(m), onActivate: { $0 }, label: PosterCard(item: m))
                        .tileMenu(m)   // Wave L
                }
            }
        }
    }

    static func department(_ d: String) -> String {
        switch d {
        case "Acting": "Schauspiel"
        case "Directing": "Regie"
        case "Writing": "Drehbuch"
        case "Production": "Produktion"
        case "Camera": "Kamera"
        case "Editing": "Schnitt"
        case "Sound": "Ton"
        default: d
        }
    }
}
