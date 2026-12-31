import UIKit
import XCTest

/// One thing on the screen, as XCTest sees it: with nothing of XCTest in it, so that the checks can be tried on made-up screens.
struct Piece {
    enum Kind { case text, button, scroller, other }
    var kind = Kind.other, label = "", frame = CGRect.zero, inside: [Piece] = []

    init(_ kind: Kind = .other, _ label: String = "", _ frame: CGRect = .zero, inside: [Piece] = []) {
        (self.kind, self.label, self.frame, self.inside) = (kind, label, frame, inside)
    }

    @MainActor init(_ seen: any XCUIElementSnapshot) {
        kind = switch seen.elementType {
        case .staticText: .text
        case .button, .switch, .slider, .textField, .secureTextField, .searchField, .link: .button
        case .scrollView, .collectionView, .table: .scroller
        default: .other
        }
        label = seen.label
        frame = seen.frame
        inside = seen.children.map { Piece($0) }
    }
}

/// What looks wrong on a screen. A finding is a reason to look at the picture, not yet a fault.
enum Looks {
    private struct Placed { let piece: Piece, path: [Int], scroller: Int?, isInRail: Bool }

    static func wrong(on screen: Piece, size: CGSize) -> [String] {
        var all: [Placed] = [], next = 0
        func walk(_ piece: Piece, _ path: [Int], _ scroller: Int?, _ isInRail: Bool) {
            next += 1
            let id = next, isScroller = piece.kind == .scroller
            // A low scroller is a row that goes sideways: what is cut off at its edge is meant to be.
            let rail = isScroller ? piece.frame.height < size.height * 0.6 : isInRail
            all.append(Placed(piece: piece, path: path + [id], scroller: scroller, isInRail: rail))
            for p in piece.inside { walk(p, path + [id], isScroller ? id : scroller, rail) }
        }
        walk(screen, [], nil, false)
        let screenFrame = CGRect(origin: .zero, size: size)
        let words = all.filter { !$0.piece.label.isEmpty && ($0.piece.kind == .text || $0.piece.kind == .button) && $0.piece.frame.width > 0 && $0.piece.frame.height > 0 && $0.piece.frame.intersects(screenFrame) }
        var found: [String] = []
        if words.count < 2 { found.append("almost nothing on it: \(words.count) named things") }
        for w in words {
            let f = w.piece.frame
            if !w.isInRail, f.minX < -1 || f.maxX > size.width + 1 { found.append("over the edge: \(say(w.piece))") }
            if w.piece.kind == .text, w.piece.label.count > 3, f.width < 14 { found.append("squeezed: \(say(w.piece))") }
            if ["Optional(", "%@", "%lld", "%d", "Error Domain", "NSURLError", "(null)"].contains(where: w.piece.label.contains) { found.append("words of a program: \(say(w.piece))") }
        }
        // Two things that lie on each other, where both scroll together or neither does. A bar over a list is meant to be.
        for kind in [Piece.Kind.text, .button] {
            let same = words.filter { $0.piece.kind == kind }
            for (i, a) in same.enumerated() {
                for b in same.dropFirst(i + 1) where a.scroller == b.scroller && !a.path.contains(b.path.last!) && !b.path.contains(a.path.last!) {
                    let both = a.piece.frame.intersection(b.piece.frame)
                    guard !both.isNull, a.piece.frame != b.piece.frame || a.piece.label != b.piece.label else { continue }
                    let smaller = min(a.piece.frame.width * a.piece.frame.height, b.piece.frame.width * b.piece.frame.height)
                    if both.width * both.height > smaller * 0.3 { found.append("on each other: \(say(a.piece)) and \(say(b.piece))") }
                }
            }
        }
        return found
    }

    /// Everything with a name, one to a line, for a screen that seems empty.
    static func names(_ piece: Piece, _ depth: Int = 0) -> [String] {
        (piece.label.isEmpty ? [] : ["\(depth) \(piece.kind) \(say(piece))"]) + piece.inside.flatMap { names($0, depth + 1) }
    }

    static func say(_ piece: Piece) -> String {
        let f = piece.frame, label = piece.label.replacingOccurrences(of: "\n", with: " ")
        return "\"\(label.prefix(40))\" at \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))"
    }

    /// A picture of one colour, or close to it.
    static func isBlank(_ picture: UIImage) -> Bool {
        guard let image = picture.cgImage else { return true }
        let wide = 24, high = 48
        var bytes = [UInt8](repeating: 0, count: wide * high * 4)
        let isDrawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: wide, height: high))
            return true
        }
        guard isDrawn else { return true }
        // The status bar is always there.
        let below = (4..<high).flatMap { row in (0..<wide).map { bytes[(row * wide + $0) * 4 + 1] } }
        return Int(below.max() ?? 0) - Int(below.min() ?? 0) < 8
    }

    /// Every picture in one file, a page for each with its name on top: one file to fetch from a device cloud, and any computer opens it.
    static func book(_ pictures: [(name: String, jpeg: Data)]) -> Data {
        let wide: CGFloat = 375, line: CGFloat = 24
        return UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: wide, height: 700)).pdfData { context in
            for one in pictures {
                // Drawn from its JPEG, so that the file keeps that and stays small.
                guard let picture = UIImage(data: one.jpeg), picture.size.width > 0 else { continue }
                let high = (wide * picture.size.height / picture.size.width).rounded()
                context.beginPage(withBounds: CGRect(x: 0, y: 0, width: wide, height: high + line), pageInfo: [:])
                (one.name as NSString).draw(at: CGPoint(x: 8, y: 4), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 13), .foregroundColor: UIColor.black])
                picture.draw(in: CGRect(x: 0, y: line, width: wide, height: high))
            }
        }
    }
}
