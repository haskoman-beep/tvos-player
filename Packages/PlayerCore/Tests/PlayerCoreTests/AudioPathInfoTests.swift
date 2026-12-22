import Testing
@testable import PlayerCore

/// Package E (B9): the device check („Was spielt wie“) says what the audio settings really do.
@Test func audioPathDefaultConvertsLosslessToDolbyDigitalPlus() {
    let p = AudioPathInfo(AudioShapingSettings())
    #expect(p.dolby.hasPrefix("unverändert durchgereicht"))
    #expect(p.lossless.contains("Dolby Digital Plus 5.1"))
}

@Test func audioPathWithReceiverSaysPCM() {
    let p = AudioPathInfo(AudioShapingSettings(bridge: .lossless))
    #expect(p.dolby.hasPrefix("unverändert durchgereicht"))
    #expect(p.lossless.contains("Mehrkanal-PCM"))
    #expect(!p.lossless.contains("Dolby Digital Plus"))
}

@Test func audioPathAlwaysStereoWinsOverEverything() {
    for bridge in AudioShapingSettings.Bridge.allCases {
        let p = AudioPathInfo(AudioShapingSettings(nightMode: true, bridge: bridge, safeStereo: true))
        for text in [p.dolby, p.lossless, p.other] {
            #expect(text.contains("Stereo"))
            #expect(!text.contains("5.1") && !text.contains("durchgereicht"))
        }
    }
}

@Test func audioPathShapingDecodesDolbyToo() {
    let dd = AudioPathInfo(AudioShapingSettings(nightMode: true))
    #expect(dd.dolby.contains("Dolby Digital Plus 5.1") && !dd.dolby.contains("durchgereicht"))
    let pcm = AudioPathInfo(AudioShapingSettings(dialogueBoostDB: 3, bridge: .lossless))
    #expect(pcm.dolby.contains("Mehrkanal-PCM"))
    #expect(!pcm.other.contains("unverändert"))
}

/// The delay alone shapes nothing.
@Test func audioPathDelayChangesNothing() {
    #expect(AudioPathInfo(AudioShapingSettings(audioDelayMs: 100)) == AudioPathInfo(AudioShapingSettings()))
}
