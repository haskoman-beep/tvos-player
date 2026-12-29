import Foundation

/// Whether a logo survives being drawn as a shape in one colour (studio plates).
public enum LogoShape {
    /// Share of the logo's box that is filled, from which on its drawing may lie inside the filled area.
    static let filled = 0.55
    /// Spread (standard deviation, 0…255) of the brightness inside the filled area from which on it carries a drawing.
    static let spread = 30.0

    /// True for a filled plate with a drawing inside (a shield, a coloured box with letters): in one colour only its
    /// outline is left. `alpha` and `luminance` row by row, of the logo without its transparent border.
    public static func lostInOneColour(alpha: [UInt8], luminance: [UInt8], width: Int, height: Int) -> Bool {
        let n = width * height
        guard n > 0, alpha.count >= n, luminance.count >= n else { return false }
        var count = 0.0, sum = 0.0, squares = 0.0
        for i in 0..<n where alpha[i] > 127 {
            let l = Double(luminance[i])
            count += 1; sum += l; squares += l * l
        }
        guard count / Double(n) >= filled else { return false }
        let mean = sum / count
        return (squares / count - mean * mean).squareRoot() >= spread
    }
}
