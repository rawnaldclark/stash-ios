import StashKit
import SwiftUI

/// Pictures from the services: kept on disk once seen, so they're there offline.
final class RemoteCovers: @unchecked Sendable {
    static let shared = RemoteCovers()
    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession

    init() {
        memory.totalCostLimit = 32 << 20
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = URLCache(memoryCapacity: 0, diskCapacity: 200 << 20, directory: .cachesDirectory.appending(path: "Covers"))
        c.requestCachePolicy = .returnCacheDataElseLoad
        session = URLSession(configuration: c)
    }

    func remembered(_ url: String, side: Int) -> UIImage? { memory.object(forKey: "\(url)@\(side)" as NSString) }

    func load(_ url: String, side: Int) async -> UIImage? {
        if let known = remembered(url, side: side) { return known }
        #if DEBUG
        // One of the made-up Community's, at an address that a real one could have.
        let url = url.hasPrefix(PretendCommunity.pictures) ? PretendService.art(Int(url.dropFirst(PretendCommunity.pictures.count)) ?? 0) : url
        #endif
        guard let address = URL(string: url), let (data, response) = try? await session.data(from: address) else { return nil }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: small)
        memory.setObject(image, forKey: "\(url)@\(side)" as NSString, cost: small.bytesPerRow * small.height)
        return image
    }
}

/// A service's picture, filling whatever square it's given; a quiet tile until it's there, or without one (Android's CoverTile).
struct RemoteCover: View {
    let url: String?
    var corner: CGFloat = 8
    /// The side to load it at, in points.
    var size: CGFloat = 120
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    @State private var loaded: (url: String, image: UIImage)?

    var body: some View {
        let pixels = Int(size * scale)
        Color(palette.elevated)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = image(pixels) { Image(uiImage: image).resizable().scaledToFill() }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner))
            .accessibilityHidden(true)
            .task(id: url) {
                guard let url, let image = await RemoteCovers.shared.load(url, side: pixels), !Task.isCancelled else { return }
                loaded = (url, image)
            }
    }

    private func image(_ pixels: Int) -> UIImage? {
        guard let url else { return nil }
        if let loaded, loaded.url == url { return loaded.image }
        return RemoteCovers.shared.remembered(url, side: pixels)
    }
}

/// Up to two of the listener's covers, blurred into colour behind the top of a page (Android's SyncAmbientBackdrop).
struct AmbientBackdrop: View {
    let arts: [String]
    var height: CGFloat = 520
    @Environment(\.palette) private var palette

    var body: some View {
        let ground = Color(palette.background)
        let stops: [Gradient.Stop] = [.init(color: ground.opacity(0.15), location: 0), .init(color: ground.opacity(0.6), location: 0.45), .init(color: ground, location: 0.95)]
        ZStack {
            HStack(spacing: 0) {
                ForEach(Array(arts.prefix(2).enumerated()), id: \.offset) { _, art in
                    Color.clear.overlay { RemoteCover(url: art, corner: 0, size: 60).scaledToFill() }.clipped()
                }
            }
            .blur(radius: 50)
            .opacity(0.5)
            LinearGradient(gradient: Gradient(stops: stops), startPoint: .top, endPoint: .bottom)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
