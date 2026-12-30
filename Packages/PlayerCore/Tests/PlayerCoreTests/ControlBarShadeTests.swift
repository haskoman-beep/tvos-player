import Foundation
import Testing
@testable import PlayerCore

/// White text over the lightest possible picture (white) behind the shade.
private func contrastOnWhite(_ shade: Double) -> Double {
    let v = 1 - shade
    let l = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    return 1.05 / (l + 0.05)
}

@Test func controlBarTextIsReadableOnAWhitePicture() {
    #expect(contrastOnWhite(ControlBarShade.top) >= 4.5)
    #expect(ControlBarShade.bottom >= ControlBarShade.top && ControlBarShade.bottom <= 0.9)
    #expect(ControlBarShade.fade > 0)
}
