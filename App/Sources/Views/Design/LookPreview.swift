import SwiftUI
import PlayerCore

/// Small drawing of what an option of „Mein Look“ changes: the home page, the detail page, the player or the settings,
/// with the values of `profile`. One `Canvas`, no pictures and no animation, so walking through the choices costs one
/// draw per step. Decorative (the pane is hidden from VoiceOver).
struct LookPreview: View {
    let profile: Profile
    let key: String

    /// Options without anything to see in a still picture.
    static func has(_ key: String) -> Bool { key != "motion" }

    var body: some View {
        let scene = Scene(look: profile.themeLook, titleArt: profile.lookRawValue("titleArt") ?? "",
                          episodes: profile.lookRawValue("episodes") ?? "", key: key,
                          stage: profile.detailExtras.pageStyle == .buehne)
        Canvas { context, size in scene.draw(&context, size) }
            .frame(width: Theme.Layout.paneWidth, height: Theme.Layout.paneWidth * 9 / 16)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    .strokeBorder(.white.opacity(0.2), lineWidth: 1)
            }
    }

    /// Positions are fractions of the picture (0…1), text sizes points at the pane's width.
    private struct Scene {
        let look: LookValues
        let titleArt: String
        let episodes: String
        let key: String
        /// „Seitenlook: Stille Bühne“ (home: full-screen hero, detail page: layout „links“).
        let stage: Bool

        private var accent: Color { ThemeValues.rgb(LookTheme.accent(look.global.accent).accent) }
        private var base: Color { ThemeValues.rgb(LookTheme.background(look.global.background).base) }
        private var raised: Color { ThemeValues.rgb(LookTheme.background(look.global.background).raised) }
        private static let sky = Gradient(colors: [Color(red: 0.13, green: 0.29, blue: 0.38),
                                                   Color(red: 0.05, green: 0.11, blue: 0.16)])
        private static let cards: [Color] = [Color(red: 0.77, green: 0.60, blue: 0.45), Color(red: 0.18, green: 0.44, blue: 0.53),
                                             Color(red: 0.43, green: 0.29, blue: 0.41), Color(red: 0.24, green: 0.40, blue: 0.50),
                                             Color(red: 0.56, green: 0.70, blue: 0.74)]

        func draw(_ c: inout GraphicsContext, _ size: CGSize) {
            let p = Pen(size: size, type: look.global)
            switch LookOptionCatalog.entry(key)?.area {
            case .player: player(&c, p)
            case .detail: key == "sourceList" ? sources(&c, p) : detail(&c, p)
            default: key == "settingsLayout" ? settings(&c, p) : home(&c, p)
            }
        }

        // MARK: Home

        private func home(_ c: inout GraphicsContext, _ p: Pen) {
            let h = look.home
            if stage, h.heroStyle == .vollbild, look.global.navigation != .seitenleiste { return stageHome(&c, p) }
            p.box(&c, 0, 0, 1, 1, base)
            switch h.heroStyle {
            case .vollbild:
                p.box(&c, 0, 0, 1, 1, Self.sky)
                p.box(&c, 0, 0.35, 1, 0.65, Gradient(colors: [base.opacity(0), base.opacity(0.85)]))
            case .banner: p.box(&c, 0.08, 0.13, 0.84, 0.34, Self.sky, radius: 10)
            case .karussell:
                p.box(&c, 0.12, 0.13, 0.74, 0.34, Self.sky, radius: 10)
                p.box(&c, 0.88, 0.13, 0.2, 0.34, .white.opacity(0.2), radius: 10)
            case .aus: break
            }
            let sidebar = look.global.navigation == .seitenleiste
            if sidebar {
                p.box(&c, 0.015, 0.05, 0.05, 0.9, .white.opacity(0.18), radius: 10)
                for i in 0..<5 { p.box(&c, 0.03, 0.12 + Double(i) * 0.1, 0.02, 0.035, .white.opacity(i == 0 ? 1 : 0.5), radius: 4) }
            } else {
                p.box(&c, 0.3, 0.03, 0.4, 0.065, .white.opacity(0.18), radius: 9)
                for i in 0..<5 { p.box(&c, 0.33 + Double(i) * 0.072, 0.055, 0.045, 0.016, .white.opacity(i == 0 ? 1 : 0.5), radius: 2) }
            }
            if look.global.clock { p.text(&c, "20:15", 0.92, 0.03, 15, anchor: .topTrailing) }
            let x = sidebar ? 0.1 : 0.08
            if h.heroStyle != .aus {
                let tx = x + (h.heroStyle == .vollbild ? 0 : 0.06)
                if h.heroTitle == .logo, key != "typeCharacter" {
                    p.text(&c, "BEISPIEL", tx, 0.16, 28, design: .serif)
                } else {
                    p.text(&c, "Beispiel", tx, 0.16, 27, role: .display)
                }
                if h.heroInfo != .minimal { p.text(&c, "2024 · 1 h 40 min", tx, 0.295, 14, .white.opacity(0.75)) }
                if h.heroInfo == .ausfuehrlich {
                    p.lines(&c, 2, tx, 0.37, 0.4, step: 0.035)
                }
            }
            let titleSize: CGFloat = switch h.rowTitle { case .dezent: 14; case .standard: 18; case .gross: 24 }
            if h.cardShape == .mischung {
                // Continue watching landscape, the next row posters.
                p.text(&c, "Weiterschauen", x, 0.49, titleSize)
                row(&c, p, x, 0.6, LookMetrics.cardSize(h.cardSize, shape: .querformat), factor: 0.13, focused: 1)
                row(&c, p, x, 0.84, LookMetrics.cardSize(h.cardSize, shape: .poster), factor: 0.18, focused: nil)
            } else {
                p.text(&c, "Weiterschauen", x, 0.46, titleSize)
                row(&c, p, x, 0.585, LookMetrics.cardSize(h.cardSize, shape: h.cardShape), factor: 0.18, focused: 1)
            }
        }

        /// Low stage: large title, capsule and round buttons, landscape cards with the text in the picture.
        private func stageHome(_ c: inout GraphicsContext, _ p: Pen) {
            p.box(&c, 0, 0, 1, 1, Self.sky)
            p.box(&c, 0, 0.35, 1, 0.65, Gradient(colors: [base.opacity(0), base.opacity(0.85)]))
            p.box(&c, 0.21, 0.04, 0.58, 0.065, .white.opacity(0.18), radius: 9)
            for i in 0..<5 { p.box(&c, 0.24 + Double(i) * 0.108, 0.065, 0.06, 0.016, .white.opacity(i == 0 ? 1 : 0.5), radius: 2) }
            p.text(&c, "BEISPIEL", 0.083, 0.27, 40, weight: .black)
            p.text(&c, "2024 · 1 h 40 min", 0.083, 0.455, 14)
            stageButtons(&c, p, 0.54)
            p.text(&c, "Weiterschauen", 0.083, 0.66, 14)
            for i in 0..<4 {
                let x = 0.083 + Double(i) * 0.223
                p.box(&c, x, 0.745, 0.206, 0.206, Self.cards[i], radius: 6)
                p.box(&c, x + 0.01, 0.92, 0.186, 0.008, .black.opacity(0.4), radius: 1)
                p.box(&c, x + 0.01, 0.92, 0.09, 0.008, .white, radius: 1)
            }
        }

        private func stageButtons(_ c: inout GraphicsContext, _ p: Pen, _ y: Double) {
            p.box(&c, 0.083, y, 0.177, 0.078, .white, radius: 100)
            p.text(&c, "▶ Weiter", 0.125, y + 0.012, 13, .black)
            for i in 0..<2 { p.box(&c, 0.278 + Double(i) * 0.056, y, 0.044, 0.078, .white.opacity(0.28), radius: 100) }
        }

        private func row(_ c: inout GraphicsContext, _ p: Pen, _ x0: Double, _ y: Double, _ card: CGSize, factor: CGFloat, focused: Int?) {
            let h = look.home
            let height = card.height * factor, gap = LookMetrics.rowSpacing(h.rowSpacing).card * factor * 1.6
            // With glow tvOS draws the card: its own lift and radius, no border.
            let scale = h.focusGlow ? 1.1 : LookMetrics.focusScale(h.focusScale)
            let radius = h.focusGlow ? 6 : LookMetrics.cornerRadius(h.corners) * 0.45
            let shadow = h.focusGlow ? LookMetrics.focusShadow(.weich) : LookMetrics.focusShadow(h.focusShadow)
            var x = x0 * p.size.width
            let top = y * p.size.height
            for i in 0..<12 where x < p.size.width {
                let on = i == focused
                let wide = on && h.expandPosters && card.width < card.height
                let width = wide ? LookMetrics.expandedWidth(height: height) : card.width * factor
                var r = CGRect(x: x, y: top, width: width, height: height)
                if on { r = r.insetBy(dx: -width * (scale - 1) / 2, dy: -height * (scale - 1) / 2) }
                let shape = Path(roundedRect: r, cornerRadius: radius, style: .continuous)
                let color = Self.cards[i % Self.cards.count]
                if on, let shadow {
                    c.drawLayer { l in
                        l.addFilter(.shadow(color: .black.opacity(shadow.opacity), radius: shadow.radius * 0.35, y: shadow.y * 0.35))
                        l.fill(shape, with: .color(color))
                    }
                } else {
                    c.fill(shape, with: .color(color))
                }
                if on, h.focusGlow {
                    c.fill(shape, with: .linearGradient(Gradient(colors: [.white.opacity(0.6), .white.opacity(0)]),
                                                        startPoint: r.origin, endPoint: CGPoint(x: r.midX, y: r.midY)))
                }
                let border = LookOptionCatalog.effectiveFocusBorder(look)
                if on, !h.focusGlow, border != .keiner {
                    c.stroke(Path(roundedRect: r.insetBy(dx: -3, dy: -3), cornerRadius: radius + 3, style: .continuous),
                             with: .color(border == .akzent ? accent : .white), lineWidth: 2.5)
                }
                if h.cardTitles == .immer || (h.cardTitles == .fokus && on) {
                    p.text(&c, "Titel \(i + 1)", x / p.size.width, (r.maxY + 3) / p.size.height, 12)
                }
                // Progress of a started title: where the accent shows on the home page.
                if focused != nil {
                    let bar = CGRect(x: r.minX + 4, y: r.maxY - 7, width: r.width - 8, height: 3)
                    c.fill(Path(bar), with: .color(.black.opacity(0.5)))
                    c.fill(Path(CGRect(x: bar.minX, y: bar.minY, width: bar.width * 0.55, height: 3)), with: .color(accent))
                }
                x += width + gap
            }
        }

        // MARK: Detail

        private func detail(_ c: inout GraphicsContext, _ p: Pen) {
            let d = look.detail
            p.box(&c, 0, 0, 1, 1, Self.sky)
            p.box(&c, 0, 0.4, 1, 0.6, Gradient(colors: [.black.opacity(0), .black.opacity(0.85)]))
            if stage, d.layout == .links, titleArt == "logo", key != "episodes" {
                p.text(&c, "BEISPIEL", 0.083, 0.2, 40, weight: .black)
                badge(&c, p, 0.083, 0.42)
                p.text(&c, d.ratingStyle == .text ? "IMDb 7,9" : "★ 7,9", 0.2, 0.42, 14)
                p.lines(&c, min(4, LookMetrics.descriptionLines(d.descriptionLines)), 0.083, 0.53, 0.36, step: 0.04)
                stageButtons(&c, p, 0.7)
                if d.cast != .aus { for i in 0..<6 { p.box(&c, 0.083 + Double(i) * 0.13, 0.9, 0.094, 0.167, Self.cards[i % 5], radius: 100) } }
                return
            }
            let centered = d.layout == .zentriert
            let x = centered ? 0.32 : 0.08
            // The episodes need room below, so the picture then starts at the top in every layout.
            var y = d.layout == .kino && key != "episodes" ? 0.42 : 0.1
            var tx = x
            if titleArt == "poster" {
                p.box(&c, x, y, 0.09, 0.24, Self.cards[0], radius: 4)
                tx += 0.11
            }
            p.text(&c, "BEISPIEL", tx, y, 28, design: .serif)
            y += 0.14
            badge(&c, p, tx, y)
            switch d.ratingStyle {
            case .symbole: p.text(&c, "★ 7,9", tx + 0.13, y, 14)
            case .text: p.text(&c, "IMDb 7,9", tx + 0.13, y, 14)
            case .kacheln:
                p.box(&c, tx + 0.12, y - 0.012, 0.17, 0.085, .white.opacity(0.18), radius: 4)
                p.text(&c, "IMDb 7,9", tx + 0.13, y, 14)
            }
            y += 0.11
            let lines = LookMetrics.descriptionLines(d.descriptionLines)
            p.lines(&c, lines, x, y, 0.36, step: 0.04)
            y += Double(lines) * 0.04 + 0.03
            switch d.cast {
            case .aus: break
            case .text: p.text(&c, "Mit A. Muster, B. Beispiel", x, y, 14, .white.opacity(0.75))
            case .kreise: for i in 0..<6 { p.box(&c, x + Double(i) * 0.07, y, 0.052, 0.092, Self.cards[i % 5], radius: 100) }
            case .karten: for i in 0..<6 { p.box(&c, x + Double(i) * 0.07, y, 0.055, 0.14, Self.cards[i % 5], radius: 4) }
            }
            guard key == "episodes" else { return }
            y += 0.17
            if episodes == "reihe" {
                for i in 0..<5 { p.box(&c, 0.08 + Double(i) * 0.21, y, 0.19, 0.19, Self.cards[(i + 1) % 5], radius: 4) }
            } else {
                for i in 0..<4 {
                    p.box(&c, 0.08, y + Double(i) * 0.12, 0.12, 0.1, Self.cards[(i + 1) % 5], radius: 4)
                    p.lines(&c, 2, 0.22, y + 0.02 + Double(i) * 0.12, 0.5, step: 0.04)
                }
            }
        }

        private func badge(_ c: inout GraphicsContext, _ p: Pen, _ x: Double, _ y: Double) {
            let r = p.rect(x - 0.008, y - 0.005, 0.075, 0.075)
            switch look.detail.badgeStyle {
            case .umriss:
                c.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(.white.opacity(0.8)), lineWidth: 1.5)
                p.text(&c, "4K", x + 0.008, y, 14)
            case .gefuellt:
                c.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(.white.opacity(0.25)))
                p.text(&c, "4K", x + 0.008, y, 14)
            case .text: p.text(&c, "4K", x, y, 14)
            case .logos: p.text(&c, "4K", x, y - 0.012, 18, weight: .black)
            }
        }

        private func sources(_ c: inout GraphicsContext, _ p: Pen) {
            p.box(&c, 0, 0, 1, 1, base)
            let style = look.detail.sourceList
            if style == .karten {
                for i in 0..<6 {
                    let x = 0.08 + Double(i % 3) * 0.29, y = 0.12 + Double(i / 3) * 0.4
                    p.box(&c, x, y, 0.26, 0.34, i == 0 ? .white : raised, radius: 6)
                    p.box(&c, x + 0.02, y + 0.04, 0.07, 0.05, .gray, radius: 2)
                    p.lines(&c, 3, x + 0.02, y + 0.14, 0.2, step: 0.05, .gray)
                }
                return
            }
            let height = switch style { case .kompakt: 0.09; case .ausfuehrlich: 0.24; default: 0.17 }
            var y = 0.1, i = 0
            while y < 1 {
                p.box(&c, 0.08, y, 0.84, height, i == 0 ? .white : raised, radius: 5)
                if style == .klassisch {
                    p.box(&c, 0.1, y + 0.035, 0.12, 0.03, .gray, radius: 2)
                    p.box(&c, 0.1, y + 0.09, 0.07, 0.04, accent, radius: 2)
                }
                let text = style == .klassisch ? 0.28 : 0.1
                p.lines(&c, style == .kompakt ? 1 : (style == .klassisch ? 2 : 4), text, y + 0.035, 0.44, step: 0.048, .gray)
                p.box(&c, 0.82, y + 0.035, 0.08, 0.03, .gray, radius: 2)
                y += height + 0.03
                i += 1
            }
        }

        // MARK: Player

        private func player(_ c: inout GraphicsContext, _ p: Pen) {
            let v = look.player
            p.box(&c, 0, 0, 1, 1, Self.sky)
            p.box(&c, 0, 0.6, 1, 0.4, Gradient(colors: [.black.opacity(0), .black.opacity(0.8)]))
            p.box(&c, 0.08, 0.84, 0.84, 0.016, .white.opacity(0.35), radius: 2)
            p.box(&c, 0.08, 0.84, 0.4, 0.016, .white, radius: 2)
            let time = switch v.timeDisplay { case .rest: "−52:10"; case .gesamt: "48:20 / 1:40:30"; case .ende: "Endet um 22:41" }
            p.text(&c, time, 0.92, 0.875, 15, anchor: .topTrailing)
            if v.controlBar != .minimal {
                p.text(&c, "Beispielfilm", 0.08, 0.72, 19)
                for i in 0..<3 { p.box(&c, 0.8 + Double(i) * 0.045, 0.745, 0.03, 0.053, .white.opacity(0.4), radius: 100) }
            }
            if v.controlBar == .ausfuehrlich { for x in [0.2, 0.4, 0.63, 0.8] { p.box(&c, x, 0.828, 0.006, 0.04, .white) } }
            if v.badges != .aus {
                p.text(&c, v.badges == .voll ? "4K · HDR · Atmos · HEVC" : "4K · HDR", 0.08, 0.875, 14, .white.opacity(0.8))
            }
            switch key {
            case "trackPanel":
                let r: (Double, Double, Double, Double) = switch v.trackPanel {
                case .seite: (0.64, 0.05, 0.33, 0.9)
                case .unten: (0.08, 0.42, 0.84, 0.36)
                case .mitte: (0.28, 0.2, 0.44, 0.54)
                }
                panel(&c, p, r.0, r.1, r.2, r.3)
                p.text(&c, "Ton", r.0 + 0.03, r.1 + 0.05, 17)
                p.text(&c, "✓ Deutsch", r.0 + 0.03, r.1 + 0.15, 15)
                p.text(&c, "Englisch", r.0 + 0.03, r.1 + 0.24, 15, .white.opacity(0.7))
            case "upNext":
                switch v.upNext {
                case .karte:
                    panel(&c, p, 0.6, 0.46, 0.36, 0.24)
                    p.text(&c, "Nächste Folge in 8", 0.62, 0.5, 15)
                case .leiste:
                    panel(&c, p, 0, 0.84, 1, 0.16)
                    p.text(&c, "Nächste Folge in 8", 0.08, 0.88, 16)
                case .vollbild:
                    p.box(&c, 0, 0, 1, 1, .black.opacity(0.75))
                    p.box(&c, 0.08, 0.2, 0.42, 0.42, Self.cards[1], radius: 8)
                    p.text(&c, "Nächste Folge in 8", 0.54, 0.34, 18)
                }
            case "stillWatching":
                if v.stillWatching == .dialog {
                    p.box(&c, 0, 0, 1, 1, .black.opacity(0.6))
                    panel(&c, p, 0.3, 0.3, 0.4, 0.34)
                    p.text(&c, "Noch da?", 0.5, 0.42, 20, anchor: .top)
                } else {
                    panel(&c, p, 0.33, 0.48, 0.34, 0.2)
                    p.text(&c, "Noch da?", 0.5, 0.54, 17, anchor: .top)
                }
            default: break
            }
        }

        private func panel(_ c: inout GraphicsContext, _ p: Pen, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
            p.box(&c, x, y, w, h, raised.opacity(0.95), radius: 8)
            c.stroke(Path(roundedRect: p.rect(x, y, w, h), cornerRadius: 8), with: .color(.white.opacity(0.2)), lineWidth: 1)
        }

        // MARK: Settings

        private func settings(_ c: inout GraphicsContext, _ p: Pen) {
            p.box(&c, 0, 0, 1, 1, base)
            switch look.global.settingsLayout {
            case .spalten:
                for i in 0..<9 { p.box(&c, 0.05, 0.08 + Double(i) * 0.095, 0.22, 0.075, i == 3 ? .white : raised, radius: 4) }
                for i in 0..<7 { p.box(&c, 0.31, 0.18 + Double(i) * 0.105, 0.36, 0.085, raised, radius: 4) }
                p.box(&c, 0.71, 0.18, 0.24, 0.24, Self.sky, radius: 5)
                p.lines(&c, 3, 0.71, 0.48, 0.22, step: 0.05)
            case .kacheln:
                for i in 0..<9 {
                    p.box(&c, 0.05 + Double(i % 3) * 0.305, 0.2 + Double(i / 3) * 0.25, 0.285, 0.22, i == 0 ? .white : raised, radius: 7)
                }
                p.box(&c, 0.05, 0.08, 0.25, 0.04, .white.opacity(0.8), radius: 2)
            case .liste:
                for i in 0..<9 { p.box(&c, 0.16, 0.16 + Double(i) * 0.092, 0.68, 0.075, i == 0 ? .white : raised, radius: 4) }
                p.box(&c, 0.16, 0.07, 0.25, 0.04, .white.opacity(0.8), radius: 2)
            }
        }
    }

    /// Draws in fractions of the picture.
    private struct Pen {
        let size: CGSize
        let type: LookGlobal

        func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
            CGRect(x: x * size.width, y: y * size.height, width: w * size.width, height: h * size.height)
        }

        private func shape(_ r: CGRect, _ radius: CGFloat) -> Path {
            Path(roundedRect: r, cornerRadius: min(radius, r.width / 2, r.height / 2), style: .continuous)
        }

        func box(_ c: inout GraphicsContext, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: Color, radius: CGFloat = 0) {
            c.fill(shape(rect(x, y, w, h), radius), with: .color(color))
        }

        func box(_ c: inout GraphicsContext, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ g: Gradient, radius: CGFloat = 0) {
            let r = rect(x, y, w, h)
            c.fill(shape(r, radius), with: .linearGradient(g, startPoint: CGPoint(x: r.midX, y: r.minY), endPoint: CGPoint(x: r.midX, y: r.maxY)))
        }

        /// Lines of running text; the last one is shorter.
        func lines(_ c: inout GraphicsContext, _ n: Int, _ x: Double, _ y: Double, _ w: Double, step: Double, _ color: Color = .white.opacity(0.6)) {
            for i in 0..<n { box(&c, x, y + Double(i) * step, i == n - 1 && n > 1 ? w * 0.6 : w, 0.018, color, radius: 2) }
        }

        func text(_ c: inout GraphicsContext, _ s: String, _ x: Double, _ y: Double, _ points: CGFloat, _ color: Color = .white,
                  role: LookTheme.Role = .bodyEmphasis, weight: Font.Weight? = nil, design: Font.Design = .default,
                  anchor: UnitPoint = .topLeading) {
            let r = LookTheme.type(role, scale: type.typeScale, character: type.typeCharacter)
            let t = Text(verbatim: s)
                .font(.system(size: points * LookMetrics.typeScale(type.typeScale), weight: weight ?? ThemeValues.TypeScale.weight(r.weight), design: design))
                .tracking(points * r.tracking)
                .foregroundStyle(color)
            c.draw(t, at: CGPoint(x: x * size.width, y: y * size.height), anchor: anchor)
        }
    }
}
