/// How long the steps of one tile video took, for the log: a step on the main thread that waits for the system costs
/// frames without showing up as load.
public struct TileVideoSteps: Sendable, Equatable {
    public enum Step: String, Sendable, CaseIterable {
        case teardown = "Abbau", setup = "Aufbau", attach = "Anzeigen"
        /// Activating the audio session; runs off the main thread.
        case session = "Ton"

        var onMain: Bool { self != .session }
    }

    private var seconds: [Step: Double] = [:]

    public init() {}

    public mutating func add(_ step: Step, seconds s: Double) { seconds[step, default: 0] += s }

    public func text(tile: String, firstPictureMs: Int) -> String {
        func list(main: Bool) -> String {
            Step.allCases.filter { $0.onMain == main }
                .compactMap { s in seconds[s].map { "\(s.rawValue) \(Int(($0 * 1000).rounded())) ms" } }
                .joined(separator: ", ")
        }
        var t = "Kachel-Video: \(tile) erstes Bild nach \(firstPictureMs) ms"
        let main = list(main: true), back = list(main: false)
        if !main.isEmpty { t += " · Haupt-Thread: \(main)" }
        if !back.isEmpty { t += " · Hintergrund: \(back)" }
        return t
    }
}
