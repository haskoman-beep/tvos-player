import Testing
@testable import PlayerCore

@Test func tileVideoStepsNameWhatHeldUpTheMainThread() {
    var s = TileVideoSteps()
    s.add(.teardown, seconds: 0.0042)
    s.add(.session, seconds: 0.0316)
    s.add(.setup, seconds: 0.002)
    s.add(.setup, seconds: 0.003)
    #expect(s.text(tile: "Disney+", firstPictureMs: 212)
            == "Kachel-Video: Disney+ erstes Bild nach 212 ms · Haupt-Thread: Abbau 4 ms, Aufbau 5 ms · Hintergrund: Ton 32 ms")
}

@Test func tileVideoStepsWithoutSoundLeaveTheSessionOut() {
    var s = TileVideoSteps()
    s.add(.setup, seconds: 0.002)
    #expect(s.text(tile: "Pixar", firstPictureMs: 90) == "Kachel-Video: Pixar erstes Bild nach 90 ms · Haupt-Thread: Aufbau 2 ms")
}
