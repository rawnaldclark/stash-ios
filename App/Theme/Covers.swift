import StashKit
import SwiftUI

/// Covers at the size they're shown, kept in memory while there's room.
final class Covers: @unchecked Sendable {
    static let shared = Covers()
    private let memory = NSCache<NSString, UIImage>()
    private let files = MusicFiles(root: .applicationSupportDirectory.appending(path: "Stash"))

    init() { memory.totalCostLimit = 64 << 20 }

    func remembered(_ name: String, side: Int) -> UIImage? { memory.object(forKey: "\(name)@\(side)" as NSString) }

    /// Reads the cover with its longer side at most [side] pixels, without ever opening it at full size.
    func load(_ name: String, side: Int) -> UIImage? {
        if let known = remembered(name, side: side) { return known }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side]
        guard let source = CGImageSourceCreateWithURL(files.cover(name) as CFURL, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: small)
        memory.setObject(image, forKey: "\(name)@\(side)" as NSString, cost: small.bytesPerRow * small.height)
        return image
    }

    /// The colours of a cover, from a 32 by 32 copy, as Android and the web read it.
    func palette(_ name: String) -> CoverPalette? { load(name, side: 64).flatMap { Self.palette(of: $0) } }

    static func palette(of image: UIImage) -> CoverPalette? { pixels(of: image).flatMap { CoverPalette(pixels: $0) } }

    /// The lowest part of a picture, for what Full art melts into.
    static func foot(of image: UIImage) -> [ARGB] { (pixels(of: image) ?? []).suffix(64).map(ARGB.init) }

    /// A 32 by 32 copy, from the top down.
    private static func pixels(of image: UIImage) -> [UInt32]? {
        guard let image = image.cgImage else { return nil }
        var bytes = [UInt8](repeating: 0, count: 32 * 32 * 4)
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: raw.baseAddress, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
            return true
        }
        guard drawn else { return nil }
        var pixels: [UInt32] = []
        pixels.reserveCapacity(1024)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let red = UInt32(bytes[i]), green = UInt32(bytes[i + 1]), blue = UInt32(bytes[i + 2]), alpha = UInt32(bytes[i + 3])
            var pixel = alpha << 24
            pixel |= red << 16
            pixel |= green << 8
            pixel |= blue
            pixels.append(pixel)
        }
        return pixels
    }
}

/// A song's cover, or Android's music note on a quiet square.
struct Cover: View {
    let name: String?
    let side: CGFloat
    var corner: CGFloat = 8
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var loaded: (name: String, image: UIImage)?

    private func image(_ pixels: Int) -> UIImage? {
        guard let name else { return nil }
        if let loaded, loaded.name == name { return loaded.image }
        return Covers.shared.remembered(name, side: pixels)
    }

    var body: some View {
        let pixels = Int(side * scale)
        ZStack {
            Color(palette.elevated)
            if let image = image(pixels) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").font(.system(size: side * 0.4)).foregroundStyle(Color(palette.textTertiary))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .accessibilityHidden(true)
        .task(id: name) {
            guard let name, Covers.shared.remembered(name, side: pixels) == nil else { return }
            let image = await Task.detached(priority: .userInitiated) { Covers.shared.load(name, side: pixels) }.value
            if let image, !Task.isCancelled { loaded = (name, image) }
        }
    }
}

/// A song's cover, wherever the song is: from this phone, or from the service it streams from.
struct SongCover: View {
    let track: Track?
    let side: CGFloat
    var corner: CGFloat = 8

    var body: some View {
        if let track, track.artName == nil, let url = track.stream?.artURL {
            RemoteCover(url: url, corner: corner, size: side).frame(width: side, height: side)
        } else { Cover(name: track?.artName, side: side, corner: corner) }
    }
}

extension Track {
    /// What a cover is known by, here or at its service.
    var art: String? { artName ?? stream?.artURL }

    /// Its cover, wherever that is, its longer side at most [side] pixels.
    func picture(side: Int) async -> UIImage? {
        let (name, url) = (artName, stream?.artURL)
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            if let name { return Covers.shared.load(name, side: side) }
            guard let url else { return nil }
            return await RemoteCovers.shared.load(url, side: side)
        }.value
    }

    /// The colours of its cover, wherever that is.
    func colours() async -> CoverPalette? {
        let (name, url) = (artName, stream?.artURL)
        return await Task.detached { () -> CoverPalette? in
            if let name { return Covers.shared.palette(name) }
            guard let url else { return nil }
            return await RemoteCovers.shared.load(url, side: 64).flatMap { Covers.palette(of: $0) }
        }.value
    }
}

// MARK: The album's colour, app-wide

struct AlbumLook: Equatable {
    var roles = AlbumRoles.idle(on: .dark)
    var isPlaying = false
    /// The playing song's cover, also where the app stays neutral; nil while nothing plays.
    var cover: CoverPalette?
    /// In the song's colours, whatever the app wears: the player's own parts.
    func ofSong(on ground: ThemeGround) -> AlbumLook { AlbumLook(roles: cover?.roles(on: ground) ?? .idle(on: ground), isPlaying: isPlaying, cover: cover) }
    var accent: Color { Color(roles.accent) }
    var onAccent: Color { Color(roles.onAccent) }
    var ink: Color { Color(roles.ink) }
    /// The accent as a tint behind text.
    var wash: Color { accent.opacity(roles.washAlpha) }
}

private struct AlbumLookKey: EnvironmentKey { static let defaultValue = AlbumLook() }

extension EnvironmentValues {
    /// The playing song's colours, as Android's LocalAlbumChrome.
    var album: AlbumLook {
        get { self[AlbumLookKey.self] }
        set { self[AlbumLookKey.self] = newValue }
    }
}

/// Follows the current song's cover and fades from one album's colours to the next.
private struct FollowsAlbum: ViewModifier {
    let player: Player
    @Environment(ThemeChoice.self) private var theme: ThemeChoice?
    @Environment(\.ground) private var ground
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cover: CoverPalette?

    func body(content: Content) -> some View {
        let worn = theme?.followsSong == false ? nil : cover
        let look = AlbumLook(roles: worn?.roles(on: ground) ?? .idle(on: ground), isPlaying: player.isPlaying, cover: cover)
        content
            .environment(\.album, look)
            .animation(.easeInOut(duration: reduceMotion ? 0.2 : 0.8), value: look)
            .task(id: player.current?.art) {
                let read = await player.current?.colours()
                if !Task.isCancelled { cover = read }
            }
    }
}

/// The song's colours, also where the listener keeps the rest of the app neutral.
private struct WearsTheSong: ViewModifier {
    @Environment(\.ground) private var ground
    @Environment(\.album) private var album
    func body(content: Content) -> some View { content.environment(\.album, album.ofSong(on: ground)) }
}

extension View {
    func followsAlbum(of player: Player) -> some View { modifier(FollowsAlbum(player: player)) }
    func wearsTheSong() -> some View { modifier(WearsTheSong()) }
}
