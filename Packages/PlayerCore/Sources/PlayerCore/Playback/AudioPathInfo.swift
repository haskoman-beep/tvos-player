/// How each kind of sound track reaches the HDMI output with these settings (device check, „Was spielt wie“).
/// State of AetherEngine 7.71.2: Dolby Digital tracks are passed through unless the sound is shaped; everything the
/// output cannot take goes through the bridge the settings name.
public struct AudioPathInfo: Sendable, Equatable {
    /// Dolby Digital / Dolby Digital Plus / Atmos (DD+).
    public let dolby: String
    /// TrueHD / DTS / DTS-HD MA.
    public let lossless: String
    /// AAC / FLAC.
    public let other: String

    public init(_ s: AudioShapingSettings) {
        if s.safeStereo {
            dolby = "in Stereo umgewandelt, Atmos-Höhen fallen weg („Immer Stereo“ ist an)"
            lossless = "in Stereo umgewandelt („Immer Stereo“ ist an)"
            other = "als Stereo („Immer Stereo“ ist an)"
            return
        }
        let pcm = s.bridge == .lossless
        lossless = pcm
            ? "verlustfrei als Mehrkanal-PCM bis 7.1 (Ton-Anlage mit eARC/Receiver); Atmos-/DTS:X-Höhen fallen weg"
            : "in Dolby Digital Plus 5.1 umgewandelt (768 kbit/s), 7.1 wird 5.1; Atmos-/DTS:X-Höhen fallen weg"
        if s.shapesAudio {
            dolby = "dekodiert und geformt, dann als \(pcm ? "Mehrkanal-PCM" : "Dolby Digital Plus 5.1") ausgegeben; "
                + "Atmos-Höhen fallen weg (Ton-Formung ist an)"
            other = "dekodiert, geformt und neu kodiert (Ton-Formung ist an)"
        } else {
            dolby = "unverändert durchgereicht; Atmos geht als Dolby MAT 2.0 an HDMI"
            other = "unverändert; Stereo-Quellen anderer Formate werden verlustfrei als FLAC gebrückt"
        }
    }
}
