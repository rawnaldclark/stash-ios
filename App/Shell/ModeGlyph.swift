import SwiftUI

/// The mark for Online and Offline as Android draws it (ModeGlyph.kt): a globe, and the globe filled into a disc with a down arrow. One turns into the other.
struct ModeGlyph: View {
    let isOffline: Bool
    /// The globe's colour, the disc's, and the arrow's on the disc.
    let tint, disc, ink: Color
    var size: CGFloat = 24
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let u = size / ModeMark.grid, wait = ModeGlyph.wait
        ZStack {
            Circle().fill(disc).frame(width: 20.2 * u, height: 20.2 * u).opacity(isOffline ? 1 : 0)
            Circle().stroke(isOffline ? disc : tint, lineWidth: 1.8 * u).frame(width: 18.4 * u, height: 18.4 * u)
            ModeMark(part: .lines).stroke(tint, style: .round(1.8 * u))
                .opacity(isOffline ? 0 : 1)
                .animation(move(ModeGlyph.short, after: isOffline ? 0 : wait), value: isOffline)
                .rotationEffect(.degrees(isOffline ? 90 : 0))
                .scaleEffect(isOffline ? 0.6 : 1)
                .animation(move(ModeGlyph.long, after: isOffline ? 0 : wait), value: isOffline)
            // Drawn in, the head along with the shaft.
            Group {
                ModeMark(part: .shaft).trim(from: 0, to: isOffline ? 1 : 0).stroke(ink, style: .round(2 * u))
                ModeMark(part: .head).trim(from: 0, to: isOffline ? 1 : 0).stroke(ink, style: .round(2 * u))
            }
            .animation(isOffline ? move(ModeGlyph.long, after: wait) : move(ModeGlyph.short), value: isOffline)
        }
        .frame(width: size, height: size)
        .animation(move(ModeGlyph.long), value: isOffline)
    }

    /// Android's StashMotion.
    static let short = 0.18, long = 0.26, wait = 0.08
    static func move(_ seconds: Double, after: Double = 0) -> Animation { .timingCurve(0.4, 0, 0.2, 1, duration: seconds).delay(after) }
    private func move(_ seconds: Double, after: Double = 0) -> Animation? { reduceMotion ? nil : ModeGlyph.move(seconds, after: after) }
}

/// The same two marks in one colour, for the choice between them (Android's ModeIcons): the arrow is cut out of its disc.
struct ModeIcon: View {
    let isOffline: Bool
    let tint: Color
    var size: CGFloat = 28

    var body: some View {
        let u = size / ModeMark.grid
        ZStack {
            if isOffline {
                Circle().fill(tint).frame(width: 20.2 * u, height: 20.2 * u)
                ModeMark(part: .arrow).stroke(.black, style: .round(2 * u)).blendMode(.destinationOut)
            } else {
                ModeMark(part: .globe).stroke(tint, style: .round(1.8 * u))
            }
        }
        .compositingGroup()
        .frame(width: size, height: size)
    }
}

/// The tick on the choice that is on.
struct ModeTick: View {
    let disc, ink: Color
    var body: some View {
        Circle().fill(disc).frame(width: 22, height: 22)
            .overlay { ModeMark(part: .tick).stroke(ink, style: .round(2.4 * 14 / ModeMark.grid)).frame(width: 14, height: 14) }
    }
}

/// The marks' strokes, on a grid of 24.
private struct ModeMark: Shape {
    enum Part { case lines, globe, shaft, head, arrow, tick }
    static let grid: CGFloat = 24
    let part: Part

    func path(in rect: CGRect) -> Path {
        Path { p in
            func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            if part == .globe { p.addEllipse(in: CGRect(x: 2.8, y: 2.8, width: 18.4, height: 18.4)) }
            switch part {
            case .lines, .globe:
                p.move(to: at(12, 2.8))
                p.addCurve(to: at(8.2, 12), control1: at(9.6, 5.3), control2: at(8.2, 8.5))
                p.addCurve(to: at(12, 21.2), control1: at(8.2, 15.5), control2: at(9.6, 18.7))
                p.addCurve(to: at(15.8, 12), control1: at(14.4, 18.7), control2: at(15.8, 15.5))
                p.addCurve(to: at(12, 2.8), control1: at(15.8, 8.5), control2: at(14.4, 5.3))
                p.closeSubpath()
                p.addLines([at(2.8, 12), at(21.2, 12)])
            case .shaft: p.addLines([at(12, 7.4), at(12, 16.1)])
            case .head: p.addLines([at(8.5, 12.6), at(12, 16.1), at(15.5, 12.6)])
            case .arrow:
                p.addLines([at(12, 7.4), at(12, 16.1)])
                p.addLines([at(8.5, 12.6), at(12, 16.1), at(15.5, 12.6)])
            case .tick: p.addLines([at(7.8, 12.3), at(10.7, 15.2), at(16.2, 9.2)])
            }
        }
        .applying(CGAffineTransform(scaleX: rect.width / Self.grid, y: rect.height / Self.grid))
    }
}

private extension StrokeStyle {
    static func round(_ width: CGFloat) -> StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round) }
}
