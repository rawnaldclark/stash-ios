import AVFoundation
import CryptoKit
import ImageIO
import StashKit
import UIKit

/// A song's sound as it came in: files in the temporary folder, which the one who downloaded them removes.
enum Came: Sendable {
    /// An MP4 file of AAC, whole or in fragments.
    case m4a(URL)
    /// A FLAC file, or an MP4 file that holds FLAC.
    case flac(URL)
    /// A stream as it was sent: its first piece, which says what it is, and the pieces of sound in the order they play.
    case pieces(first: URL, rest: [URL], isFlac: Bool)

    var files: [URL] {
        switch self {
        case .m4a(let file), .flac(let file): [file]
        case .pieces(let first, let rest, _): [first] + rest
        }
    }

    var isFlac: Bool {
        switch self {
        case .m4a: false
        case .flac: true
        case .pieces(_, _, let isFlac): isFlac
        }
    }

    func remove() { for file in files { try? FileManager.default.removeItem(at: file) } }
}

/// The file that came in is a sample of the song, not the song.
struct OnlyASample: Error {}

/// Where the songs and covers are kept, and how a file from outside becomes one of them.
struct MusicFiles: Sendable {
    let root: URL

    func create() throws {
        for folder in ["Music", "Covers"] {
            try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    func music(_ name: String) -> URL { root.appending(path: "Music").appending(path: name) }
    func cover(_ name: String) -> URL { root.appending(path: "Covers").appending(path: name) }
    func musicHere() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Music").path(percentEncoded: false))) }

    /// How many bytes each file has. Off the main thread: a library can have thousands.
    func sizes() async -> [String: Int] {
        await Task.detached(priority: .userInitiated) {
            let files = (try? FileManager.default.contentsOfDirectory(at: root.appending(path: "Music"), includingPropertiesForKeys: [.fileSizeKey])) ?? []
            return Dictionary(files.map { ($0.lastPathComponent, (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }, uniquingKeysWith: { a, _ in a })
        }.value
    }

    /// The samples a second of lossless files, by name. A file never changes, so [known] ones aren't read again; one that can't be read isn't in it.
    func rates(of names: [String], known: [String: Int]) async -> [String: Int] {
        let new = names.filter { known[$0] == nil }
        if new.isEmpty { return known }
        return await Task.detached(priority: .userInitiated) {
            var rates = known
            for name in new { if let rate = Self.rate(of: music(name)) { rates[name] = rate } }
            return rates
        }.value
    }
    private static func rate(of file: URL) -> Int? {
        if let handle = try? FileHandle(forReadingFrom: file) {
            defer { try? handle.close() }
            if let head = try? handle.read(upToCount: SoundRate.bytes), let rate = SoundRate.flac(head) { return rate }
        }
        return (try? AVAudioFile(forReading: file)).map { Int($0.fileFormat.sampleRate) }
    }

    /// Downloaded songs would fill the listener's iCloud, or their computer, and can come in again. New ones are marked as they come in
    /// (`keep`); this is for those from before.
    func leaveOutOfBackup(_ names: Set<String>) {
        Task.detached(priority: .utility) { for name in names { Self.leaveOutOfBackup(music(name)) } }
    }

    private static func leaveOutOfBackup(_ file: URL) {
        var file = file, values = URLResourceValues()
        guard (try? file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) != true else { return }
        values.isExcludedFromBackup = true
        try? file.setResourceValues(values)
    }

    func deleteMusic(_ name: String) { try? FileManager.default.removeItem(at: music(name)) }
    /// A picture of the listener's own among the covers, for a playlist or a song: cut to a square of [side], in a file of its own so that nothing shows an old one. Nil when it is no picture.
    func keepPicture(_ data: Data, for id: Int64, side: Int = 512, as kind: String = "playlist") -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let whole = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary) else { return nil }
        let cutout = min(whole.width, whole.height), square = CGSize(width: side, height: side), format = UIGraphicsImageRendererFormat()
        guard let cut = whole.cropping(to: CGRect(x: (whole.width - cutout) / 2, y: (whole.height - cutout) / 2, width: cutout, height: cutout)) else { return nil }
        (format.scale, format.opaque) = (1, true)
        let jpeg = UIGraphicsImageRenderer(size: square, format: format).jpegData(withCompressionQuality: 0.85) { _ in UIImage(cgImage: cut).draw(in: CGRect(origin: .zero, size: square)) }
        let name = "\(kind)-\(abs(id))-\(UUID().uuidString).jpg"
        do { try jpeg.write(to: cover(name), options: .atomic) } catch { return nil }
        return name
    }
    func deleteCover(_ name: String) { try? FileManager.default.removeItem(at: cover(name)) }

    /// Copies [url] in and reads its tags. Throws, leaving nothing behind, when the player couldn't play it.
    nonisolated func bringIn(_ url: URL) async throws -> Track {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        let name = "\(UUID().uuidString).\(url.pathExtension.lowercased())"
        let copy = music(name)
        try FileManager.default.copyItem(at: url, to: copy)
        do {
            let audio = try AVAudioFile(forReading: copy)
            let seconds = Double(audio.length) / audio.processingFormat.sampleRate
            guard seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let named = tagsFromFileName(url.lastPathComponent)
            let tags = await Self.tags(of: copy)
            let art = try tags.cover.map(keepCover)
            return Track(title: tags.title ?? named.title, artist: tags.artist ?? named.artist, album: tags.album ?? "",
                         durationMs: Int(seconds * 1000), fileName: name, artName: art, format: Self.format(audio))
        } catch {
            deleteMusic(name)
            throw error
        }
    }

    /// Makes what was downloaded a song of the library: named, tagged and with its cover, so it says what it is outside Stash too. The
    /// download itself is left where it was. Throws, leaving nothing behind, when the player couldn't play it, or when it is far
    /// shorter than the song is [listed] (in ms): a sample of it.
    nonisolated func keep(_ came: Came, as song: RemoteTrack, cover: Data?, listed: Int = 0) async throws -> Track {
        let name = "\(UUID().uuidString).\(came.isFlac ? "flac" : "m4a")", file = music(name)
        do {
            let tags = FlacTags(title: song.title, artist: song.artists.joined(separator: ", "), album: song.album.isEmpty ? nil : song.album, cover: cover)
            switch came {
            case .m4a(let download): try await Self.write(download, to: file, song, cover)
            case .flac(let download): try FlacFile.write(whole: download, tags: tags, to: file)
            case .pieces(let first, let rest, true): try FlacFile.write(first: first, pieces: rest, tags: tags, to: file)
            case .pieces:
                // End to end, AAC's pieces are a file in fragments, as YouTube's are.
                let whole = URL.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
                defer { try? FileManager.default.removeItem(at: whole) }
                try Self.join(came.files, to: whole)
                try await Self.write(whole, to: file, song, cover)
            }
            let audio = try AVAudioFile(forReading: file)
            let seconds = Double(audio.length) / audio.processingFormat.sampleRate
            guard seconds > 1 else { throw CocoaError(.fileReadCorruptFile) }
            if listed >= 60_000, seconds < 35 { throw OnlyASample() }
            Self.leaveOutOfBackup(file)
            return Track(title: song.title, artist: song.artists.joined(separator: ", "), album: song.album, durationMs: Int(seconds * 1000), fileName: name,
                         artName: try cover.map(keepCover), format: Self.format(audio))
        } catch {
            deleteMusic(name)
            throw error
        }
    }

    private static func join(_ parts: [URL], to whole: URL) throws {
        guard FileManager.default.createFile(atPath: whole.path(percentEncoded: false), contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let out = try FileHandle(forWritingTo: whole)
        defer { try? out.close() }
        for part in parts { try out.write(contentsOf: try Data(contentsOf: part, options: .mappedIfSafe)) }
    }

    /// Copies the sound as it is into an ordinary MP4 file: YouTube's come in fragments, which not every player can read or seek in.
    private static func write(_ download: URL, to file: URL, _ song: RemoteTrack, _ cover: Data?) async throws {
        guard let export = AVAssetExportSession(asset: AVURLAsset(url: download), presetName: AVAssetExportPresetPassthrough) else { throw CocoaError(.fileReadCorruptFile) }
        func item(_ id: AVMetadataIdentifier, _ value: any NSCopying & NSObjectProtocol) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = id
            item.value = value
            item.extendedLanguageTag = "und"
            return item
        }
        export.metadata = [item(.commonIdentifierTitle, song.title as NSString), item(.commonIdentifierArtist, song.artists.joined(separator: ", ") as NSString)]
        if !song.album.isEmpty { export.metadata?.append(item(.commonIdentifierAlbumName, song.album as NSString)) }
        if let cover { export.metadata?.append(item(.commonIdentifierArtwork, cover as NSData)) }
        export.outputURL = file
        export.outputFileType = .m4a
        await export.export()
        if export.status == .cancelled { throw CancellationError() }
        guard export.status == .completed else { throw export.error ?? CocoaError(.fileWriteUnknown) }
    }

    /// Named by what's in it, so an album's songs share one file.
    private func keepCover(_ data: Data) throws -> String {
        let file = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        if !FileManager.default.fileExists(atPath: cover(file).path(percentEncoded: false)) { try data.write(to: cover(file), options: .atomic) }
        return file
    }

    private static func tags(of url: URL) async -> (title: String?, artist: String?, album: String?, cover: Data?) {
        if url.pathExtension == "flac", let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            // The tags are at the front; 16 MB leaves room for a very large cover.
            if let start = try? handle.read(upToCount: 16 << 20), let t = FlacTags(start) {
                return (filled(t.title), filled(t.artist), filled(t.album), t.cover)
            }
        }
        let items = (try? await AVURLAsset(url: url).load(.commonMetadata)) ?? []
        func item(_ id: AVMetadataIdentifier) -> AVMetadataItem? { AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first }
        func text(_ id: AVMetadataIdentifier) async -> String? {
            guard let found = item(id) else { return nil }
            return filled(try? await found.load(.stringValue))
        }
        var cover: Data?
        if let found = item(.commonIdentifierArtwork) { cover = try? await found.load(.dataValue) }
        return (await text(.commonIdentifierTitle), await text(.commonIdentifierArtist), await text(.commonIdentifierAlbumName), cover)
    }

    private static func filled(_ s: String?) -> String? {
        s.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func format(_ file: AVAudioFile) -> String {
        switch file.fileFormat.streamDescription.pointee.mFormatID {
        case kAudioFormatFLAC: "FLAC"
        case kAudioFormatAppleLossless: "ALAC"
        case kAudioFormatMPEGLayer3: "MP3"
        case kAudioFormatLinearPCM: file.url.pathExtension.hasPrefix("aif") ? "AIFF" : "WAV"
        case kAudioFormatOpus: "OPUS"
        default: "AAC"
        }
    }
}
