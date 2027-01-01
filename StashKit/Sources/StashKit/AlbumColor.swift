import Foundation

/// The album's colour, as Android works it out (AmbientPalette.kt, AccentRoles.kt): a vote on the cover's hues, then each
/// colour the app paints moved in lightness until it reads on every surface it can sit on.
public struct AlbumRoles: Equatable, Sendable {
    /// Play buttons, progress lines, the lit chip: 3:1 on every surface.
    public let accent: ARGB
    /// White or near-black on `accent`, 4.5:1.
    public let onAccent: ARGB
    /// Text in the song's colour, 4.5:1.
    public let ink: ARGB
    /// How strong a tint of `accent` may be with the theme's text on it.
    public let washAlpha: Double
    /// Now Playing's three background lights.
    public let dom, vib, mut: ARGB

    /// Nothing playing, or a song without a readable cover.
    public static func idle(on ground: ThemeGround) -> AlbumRoles { CoverPalette.idle.roles(on: ground) }
}

public struct CoverPalette: Equatable, Sendable {
    enum Kind { case idle, cover, neutral }
    /// Black and white, or nearly.
    public var isGrey: Bool { kind == .neutral }
    let hue, vibSaturation, vibLightness: Double
    let dom, vib, mut: ARGB
    let textDark: ARGB
    let kind: Kind

    static let idle = CoverPalette(hue: 0, vibSaturation: 0, vibLightness: 0.5, dom: ARGB(0xFF3D3D3D), vib: ARGB(0xFF808080),
                                   mut: ARGB(0xFF454545), textDark: ARGB(0xFFD9D9D9), kind: .idle)
    static let neutralMaxSaturation = 0.06

    /// From a small picture's pixels, 0xAARRGGBB (the app reads 32 by 32); nil when none of it can be seen.
    public init?(pixels: [UInt32]) {
        struct Bucket { var score = 0.0, x = 0.0, y = 0.0, saturation = 0.0, lightness = 0.0, count = 0.0 }
        var buckets = [Bucket](repeating: Bucket(), count: 12)
        var seen = 0.0, leanX = 0.0, leanY = 0.0, lightness = 0.0
        for p in pixels where p >> 24 >= 128 {
            let c = ARGB(p), hsl = c.hsl, turn = hsl.h * .pi / 180
            let chroma = max(c.red, c.green, c.blue) - min(c.red, c.green, c.blue)
            seen += 1
            leanX += cos(turn) * chroma
            leanY += sin(turn) * chroma
            lightness += hsl.l
            guard hsl.s >= 0.18, hsl.l >= 0.08, hsl.l <= 0.94 else { continue }
            // Colourful, mid-light pixels vote harder.
            let weight = hsl.s * hsl.s * (1 - abs(hsl.l - 0.5)), i = Int(hsl.h / 30) % 12
            buckets[i].score += weight
            buckets[i].x += cos(turn) * weight
            buckets[i].y += sin(turn) * weight
            buckets[i].saturation += hsl.s
            buckets[i].lightness += hsl.l
            buckets[i].count += 1
        }
        guard seen > 0 else { return nil }
        var best = buckets[0]
        for b in buckets where b.score > best.score { best = b }
        if best.count >= max(6, seen * 0.02) {
            let h = degrees(best.x, best.y), s = best.saturation / best.count
            hue = h
            vibSaturation = clamp(s, 0.55, 0.9)
            vibLightness = clamp(best.lightness / best.count, 0.45, 0.62)
            dom = ARGB(h: h, s: clamp(s, 0.4, 0.8), l: 0.24)
            mut = ARGB(h: h, s: 0.18, l: 0.27)
            textDark = ARGB(h: h, s: clamp(s + 0.1, 0.55, 0.95), l: 0.74)
            kind = .cover
        } else {
            // Black and white, or sepia: a grey that keeps the picture's faint lean.
            let lean = (leanX * leanX + leanY * leanY).squareRoot() / seen, leaning = lean >= 1e-4
            let h = leaning ? degrees(leanX, leanY) : 0, s = leaning ? min(lean, Self.neutralMaxSaturation) : 0
            hue = h
            vibSaturation = s
            vibLightness = clamp(lightness / seen, 0.45, 0.62)
            dom = ARGB(h: h, s: s, l: 0.24)
            mut = ARGB(h: h, s: s, l: 0.27)
            textDark = ARGB(h: h, s: s, l: 0.80)
            kind = .neutral
        }
        vib = ARGB(h: hue, s: vibSaturation, l: vibLightness)
    }

    private init(hue: Double, vibSaturation: Double, vibLightness: Double, dom: ARGB, vib: ARGB, mut: ARGB, textDark: ARGB, kind: Kind) {
        self.hue = hue; self.vibSaturation = vibSaturation; self.vibLightness = vibLightness
        self.dom = dom; self.vib = vib; self.mut = mut; self.textDark = textDark; self.kind = kind
    }

    public func roles(on theme: ThemeGround) -> AlbumRoles {
        let light = theme == .light, ground = Ground.of(theme)
        let grey = min(vibSaturation, Self.neutralMaxSaturation)
        let lit = light && kind != .idle
        let liftedDom = lit ? ARGB(h: hue, s: kind == .neutral ? grey : clamp(vibSaturation, 0.5, 0.85), l: 0.5) : dom
        let liftedMut = lit ? ARGB(h: hue, s: kind == .neutral ? grey : 0.4, l: 0.58) : mut

        func dress(accent start: HSL, ink inkStart: HSL) -> AlbumRoles? {
            guard let (accent, on) = ground.accent(from: start), let ink = ground.ink(from: inkStart, accent: accent) else { return nil }
            return AlbumRoles(accent: accent, onAccent: on, ink: ink, washAlpha: ground.wash(of: accent), dom: liftedDom, vib: vib, mut: liftedMut)
        }
        if kind == .cover {
            let ink = light ? textLight(on: liftedDom, saturation: 0.55) : textDark.hsl
            if let roles = dress(accent: HSL(h: hue, s: vibSaturation, l: vibLightness), ink: ink) { return roles }
        }
        // Colourless covers, and any too extreme to dress safely.
        let start = HSL(h: hue, s: grey, l: light ? 0.30 : 0.80)
        return dress(accent: start, ink: kind == .neutral && light ? textLight(on: liftedDom, saturation: grey) : start)
            ?? AlbumRoles(accent: ARGB(0xFF808080), onAccent: ARGB(0xFF121212), ink: light ? Palette.light.text : Palette.dark.text,
                          washAlpha: ground.wash(of: ARGB(0xFF808080)), dom: liftedDom, vib: vib, mut: liftedMut)
    }

    /// Dark enough to hold 5:1 on the light theme's wash of `dom` (yellows need it).
    private func textLight(on dom: ARGB, saturation: Double) -> HSL {
        let washed = dom.over(ARGB(0xFFFFFFFF), alpha: 0.22)
        var text = HSL(h: hue, s: saturation, l: 0.3)
        while text.l > 0.14, washed.contrast(with: ARGB(text)) < 5 { text.l -= 0.02 }
        return text
    }
}

/// The surfaces a colour must read on, in one theme.
private struct Ground {
    let bases: [ARGB]
    /// Which way is away from the ground: lighter on dark, darker on light.
    let away: Double
    let washAlpha: Double
    let text, textSecondary: ARGB

    static func of(_ theme: ThemeGround) -> Ground {
        switch theme {
        case .dark: dark
        case .black: black
        case .light: light
        }
    }

    static let dark = Ground(bases: [Palette.dark.background, Palette.dark.surface, Palette.dark.elevated,
                                     Palette.dark.surface.over(Palette.dark.background, alpha: 0.7)],
                             away: 1, washAlpha: 0.16, text: Palette.dark.text, textSecondary: Palette.dark.textSecondary)
    static let black = Ground(bases: [Palette.black.background, ARGB(0xFF14141E)], away: 1, washAlpha: 0.24, text: Palette.dark.text, textSecondary: Palette.dark.textSecondary)
    static let light = Ground(bases: [Palette.light.background, Palette.light.surface, Palette.light.elevated, ARGB(0xFFF4F1FA)],
                              away: -1, washAlpha: 0.12, text: Palette.light.text, textSecondary: Palette.light.textSecondary)

    /// The nearest lightness that holds 3:1 on every surface and carries an ink at 4.5:1.
    func accent(from start: HSL) -> (ARGB, ARGB)? {
        for k in 0...17 {
            for way in k == 0 ? [away] : [away, -away] {
                let l = start.l + way * Double(k) * 0.02
                guard (0...1).contains(l) else { continue }
                let c = ARGB(h: start.h, s: start.s, l: l)
                guard bases.allSatisfy({ c.contrast(with: $0) >= 3 }) else { continue }
                let white = ARGB(0xFFFFFFFF), black = ARGB(0xFF121212)
                let on = c.contrast(with: white) >= c.contrast(with: black) ? white : black
                if c.contrast(with: on) >= 4.5 { return (c, on) }
            }
        }
        return nil
    }

    /// Text in the song's colour: 4.5:1 on every surface, and on the playing row's tint over it.
    func ink(from start: HSL, accent: ARGB) -> ARGB? {
        let alpha = wash(of: accent)
        let grounds = bases + bases.map { accent.over($0, alpha: alpha) }
        for k in 0...17 {
            let l = start.l + away * Double(k) * 0.02
            guard (0...1).contains(l) else { return nil }
            let c = ARGB(h: start.h, s: start.s, l: l)
            if grounds.allSatisfy({ c.contrast(with: $0) >= 4.5 }) { return c }
        }
        return nil
    }

    func wash(of accent: ARGB) -> Double {
        var alpha = washAlpha
        while alpha > 0 {
            let holds = bases.allSatisfy { base in
                let c = accent.over(base, alpha: alpha)
                return text.contrast(with: c) >= 7 && textSecondary.contrast(with: c) >= 4.5
            }
            if holds { return alpha }
            alpha -= 0.02
        }
        return 0
    }
}

struct HSL { var h, s, l: Double }

private func clamp(_ n: Double, _ low: Double, _ high: Double) -> Double { min(high, max(low, n)) }
private func degrees(_ x: Double, _ y: Double) -> Double {
    (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
}

extension ARGB {
    init(_ c: HSL) { self.init(h: c.h, s: c.s, l: c.l) }

    init(h: Double, s: Double, l: Double) {
        let a = s * min(l, 1 - l)
        func channel(_ n: Double) -> UInt32 {
            let k = (n + h / 30).truncatingRemainder(dividingBy: 12)
            return UInt32(clamp(((l - a * max(-1, min(k - 3, 9 - k, 1))) * 255).rounded(), 0, 255))
        }
        self.init(0xFF00_0000 | channel(0) << 16 | channel(8) << 8 | channel(4))
    }

    var hsl: HSL {
        let high = max(red, green, blue), low = min(red, green, blue), d = high - low, l = (high + low) / 2
        guard d > 0 else { return HSL(h: 0, s: 0, l: l) }
        let s = d / (1 - abs(2 * l - 1))
        let h: Double
        if high == red { h = (green - blue) / d } else if high == green { h = (blue - red) / d + 2 } else { h = (red - green) / d + 4 }
        return HSL(h: (h * 60 + 360).truncatingRemainder(dividingBy: 360), s: s, l: l)
    }

    /// This colour at `alpha` over an opaque one.
    public func over(_ base: ARGB, alpha: Double) -> ARGB {
        func mix(_ a: Double, _ b: Double) -> UInt32 { UInt32(clamp(((a * alpha + b * (1 - alpha)) * 255).rounded(), 0, 255)) }
        return ARGB(0xFF00_0000 | mix(red, base.red) << 16 | mix(green, base.green) << 8 | mix(blue, base.blue))
    }
}
