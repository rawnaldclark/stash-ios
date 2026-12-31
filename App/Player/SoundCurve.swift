import StashKit
import SwiftUI

/// The curve as it is heard, with a handle on each band's centre. A finger anywhere takes the nearest band, and the curve comes under it (Android's CurveCard).
struct SoundCurve: View {
    @Environment(Sound.self) private var sound
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The band under the finger.
    @State private var active: Int?
    @State private var ticks = 0

    /// Android's measures: the plot from 26 to the card's width less 6, 0 dB at 116 from its top, 12 dB is 104 high.
    private enum Plot { static let card = 294.0, top = 28.0, height = 232.0, left = 26.0, right = 6.0, zero = 116.0, twelve = 104.0, points = 140 }
    static let labels = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static func name(_ band: Int) -> String { band < 5 ? "\(labels[band]) Hz" : "\(labels[band].dropLast()) kHz" }

    var body: some View {
        let eq = sound.equalizer, curve = Self.curve(eq)
        GeometryReader { g in
            let width: Double = g.size.width - Plot.left - Plot.right, xs = Self.places(in: width)
            ZStack(alignment: .topLeading) {
                grid(xs, g.size.width)
                CurveShape(values: Values(curve.points), isArea: true).fill(album.accent.opacity(sound.isComparing ? 0.045 : 0.16)).frame(width: width, height: Plot.height).offset(x: Plot.left, y: Plot.top)
                CurveShape(values: Values(curve.points), isArea: false).stroke(album.accent.opacity(sound.isComparing ? 0.28 : 1), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .frame(width: width, height: Plot.height).offset(x: Plot.left, y: Plot.top)
                if sound.isComparing { Rectangle().fill(Color(palette.text)).frame(width: width, height: 2).offset(x: Plot.left, y: Plot.top + Plot.zero - 1) }
                ForEach(0..<10, id: \.self) { band in
                    let y = Self.y(curve.bands[band], within: 12.5)
                    handle(isActive: active == band).opacity(sound.isComparing ? 0.3 : 1).position(x: xs[band], y: Plot.top + y)
                    text(Equalizer.words(curve.bands[band]), isStrong: active == band, isQuiet: abs(curve.bands[band]) < 0.05).position(x: xs[band], y: 16)
                    text(Self.labels[band], isQuiet: true).position(x: xs[band], y: 274)
                }
                text("dB", isQuiet: true).position(x: 11, y: 16)
                text("Hz", isQuiet: true).position(x: 11, y: 274)
                ForEach([12.0, 6, 0, -6, -12], id: \.self) { db in text(Equalizer.words(db), isQuiet: true).frame(width: 20, alignment: .trailing).position(x: 10, y: Plot.top + Self.y(db, within: 12)) }
                if let active { bubble(active, curve.bands[active], x: xs[active], width: g.size.width) }
                if sound.isComparing {
                    Text("EQ off · same loudness").stashFont(.bodySmall).padding(.horizontal, 12).padding(.vertical, 4).background(Color(palette.elevated).opacity(0.92), in: Capsule())
                        .overlay { Capsule().strokeBorder(Color(palette.text).opacity(0.14)) }.frame(maxWidth: .infinity).offset(y: 40)
                }
            }
            .animation(reduceMotion || active != nil ? nil : .easeInOut(duration: 0.35), value: curve)
            .contentShape(Rectangle())
            // A finger on the curve is a band's, not the sheet's.
            .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { finger in
                let band = active ?? Self.nearest(to: finger.startLocation.x, in: xs)
                active = band
                drag(band, to: finger.location.y - Plot.top)
            }.onEnded { _ in active = nil })
            .accessibilityHidden(true)
            .overlay(alignment: .topLeading) { sliders(xs, eq) }
        }
        .frame(height: Plot.card)
        .background(Color(palette.text).opacity(0.03), in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(Color(palette.text).opacity(0.06)) }
        // Its numbers have the room they have.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .sensoryFeedback(.selection, trigger: ticks)
    }

    /// Where the bands are across the plot, from 20 Hz to 20 kHz.
    private static func places(in width: Double) -> [Double] { Equalizer.centres.map { Plot.left + width * log10($0 / 20) / 3 } }
    private static func nearest(to x: Double, in xs: [Double]) -> Int { xs.indices.min { abs(xs[$0] - x) < abs(xs[$1] - x) } ?? 0 }

    private func drag(_ band: Int, to y: Double) {
        let eq = sound.equalizer, before = eq.bands[band]
        // What Bass and Treble add there is under the finger too.
        let tone = Equalizer.response(Array(eq.filters.suffix(2)), at: Equalizer.centres[band])
        sound.edit { $0.setBand(band, (Plot.zero - y) / Plot.twelve * 12 - tone) }
        if before != 0, sound.equalizer.bands[band] == 0 { ticks += 1 }
    }

    private struct Curve: Equatable { var points, bands: [Double] }
    /// From 20 Hz to 20 kHz, and at the bands' centres; flat while it is off.
    private static func curve(_ eq: Equalizer) -> Curve {
        guard eq.on else { return Curve(points: .init(repeating: 0, count: Plot.points), bands: Equalizer.flat) }
        let filters = eq.filters
        return Curve(points: (0..<Plot.points).map { Equalizer.response(filters, at: 20 * pow(1000, Double($0) / Double(Plot.points - 1))) }, bands: Equalizer.centres.map { Equalizer.response(filters, at: $0) })
    }
    private nonisolated static func y(_ db: Double, within most: Double) -> Double { Plot.zero - Plot.twelve * min(max(db, -most), most) / 12 }

    private func grid(_ xs: [Double], _ width: Double) -> some View {
        Canvas { canvas, size in
            func line(_ from: CGPoint, _ to: CGPoint, _ opacity: Double, _ dash: [CGFloat] = []) {
                canvas.stroke(Path { $0.move(to: from); $0.addLine(to: to) }, with: .color(Color(palette.text).opacity(opacity)), style: StrokeStyle(lineWidth: 1, dash: dash))
            }
            let right = size.width - Plot.right
            for db in [12.0, 6, -6, -12] { line(CGPoint(x: Plot.left, y: Self.y(db, within: 12)), CGPoint(x: right, y: Self.y(db, within: 12)), 0.06) }
            for x in xs { line(CGPoint(x: x, y: Plot.zero - Plot.twelve), CGPoint(x: x, y: Plot.zero + Plot.twelve), 0.05) }
            line(CGPoint(x: Plot.left, y: Plot.zero), CGPoint(x: right, y: Plot.zero), 0.24, [3, 4])
        }
        .frame(width: width, height: Plot.height)
        .offset(y: Plot.top)
    }

    private func handle(isActive: Bool) -> some View {
        Circle()
            .fill(isActive ? album.accent : Color(palette.surface))
            .overlay { Circle().strokeBorder(isActive ? Color(palette.text) : album.ink, lineWidth: 2.5) }
            .frame(width: isActive ? 22 : 16, height: isActive ? 22 : 16)
            .background { if isActive { Circle().fill(album.accent.opacity(0.28)).frame(width: 34, height: 34) } }
    }

    private func text(_ words: String, isStrong: Bool = false, isQuiet: Bool = false) -> some View {
        Text(verbatim: words).font(.custom(isStrong ? "Inter-SemiBold" : "Inter-Medium", size: 11, relativeTo: .caption2)).monospacedDigit().fixedSize()
            .foregroundStyle(Color(isQuiet && !isStrong ? palette.textSecondary : palette.text))
    }

    /// The value and the band, over the finger where there is room.
    private func bubble(_ band: Int, _ db: Double, x: Double, width: Double) -> some View {
        let y = Self.y(db, within: 12.5)
        return VStack(spacing: 0) {
            Text(verbatim: "\(Equalizer.words(db)) dB").stashFont(.bodyStrong)
            Text(verbatim: Self.name(band)).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
        }
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(palette.text).opacity(0.14)) }
        .position(x: min(max(x, 40), width - 40), y: Plot.top + (y > 64 ? y - 38 : y + 42))
    }

    /// The bands for VoiceOver, each a slider over its place, by half a decibel.
    private func sliders(_ xs: [Double], _ eq: Equalizer) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<10, id: \.self) { band in
                Color.clear
                    .frame(width: 32, height: Plot.height)
                    .accessibilityElement()
                    .accessibilityLabel(Self.name(band))
                    .accessibilityValue("\(Equalizer.words(eq.bands[band])) dB")
                    .accessibilityAdjustableAction { step in sound.edit { $0.setBand(band, eq.bands[band] + (step == .increment ? 0.5 : -0.5)) } }
                    .offset(x: xs[band] - 16, y: Plot.top)
            }
        }
        .allowsHitTesting(false)
    }

    /// The curve's points, which move together from one look to the next.
    private struct Values: VectorArithmetic {
        var all: [Double]
        init(_ all: [Double]) { self.all = all }
        static let zero = Values([])
        private static func each(_ a: Values, _ b: Values, _ work: (Double, Double) -> Double) -> Values {
            Values((0..<max(a.all.count, b.all.count)).map { work($0 < a.all.count ? a.all[$0] : 0, $0 < b.all.count ? b.all[$0] : 0) })
        }
        static func + (a: Values, b: Values) -> Values { each(a, b, +) }
        static func - (a: Values, b: Values) -> Values { each(a, b, -) }
        mutating func scale(by rhs: Double) { for i in all.indices { all[i] *= rhs } }
        var magnitudeSquared: Double { all.reduce(0) { $0 + $1 * $1 } }
    }

    private struct CurveShape: Shape {
        var values: Values
        let isArea: Bool
        var animatableData: Values {
            get { values }
            set { values = newValue }
        }

        func path(in rect: CGRect) -> Path {
            Path { path in
                guard values.all.count > 1 else { return }
                path.addLines(values.all.enumerated().map { CGPoint(x: rect.width * Double($0) / Double(values.all.count - 1), y: SoundCurve.y($1, within: 13)) })
                guard isArea else { return }
                path.addLine(to: CGPoint(x: rect.width, y: Plot.zero))
                path.addLine(to: CGPoint(x: 0, y: Plot.zero))
                path.closeSubpath()
            }
        }
    }
}
