import Foundation
import Observation
import StashKit

/// Where the Search tab looks things up: YouTube Music's catalogue, or the tests' own.
struct Catalog: Sendable {
    var search: @Sendable (String) async throws -> Found
    /// An album's page, or a playlist's ("VL…").
    var album: @Sendable (String) async throws -> AlbumPage
    var artist: @Sendable (String) async throws -> ArtistPage
    /// Whose song it is, and what album it is on; nil when that isn't sure.
    var artistOf: @Sendable (PageSong) async -> FoundArtist? = { _ in nil }
    var albumOf: @Sendable (PageSong) async -> FoundAlbum? = { _ in nil }

    static func youTube(send: @escaping Send) -> Catalog {
        let youtube = YouTubeSound(send: send)
        return Catalog(search: { try await youtube.search($0) }, album: { try await $0.hasPrefix("VL") ? youtube.playlist($0) : youtube.album($0) }, artist: { try await youtube.artist($0) },
                       artistOf: { await youtube.artist(of: $0) }, albumOf: { await youtube.album(of: $0) })
    }
}

/// The Search tab: what is typed, what it found, and what was searched for before (Android's SearchViewModel).
@MainActor @Observable
final class Search {
    enum Status: Equatable {
        case idle, loading, empty
        case results(Found)
        case failed(String)
    }

    private(set) var query = ""
    private(set) var status = Status.idle
    private(set) var recents: [String]

    @ObservationIgnored let catalog: Catalog
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var looking: Task<Void, Never>?
    /// How long typing must rest before a search goes out, in seconds.
    @ObservationIgnored private let rest: Double
    private static let recentsKey = "recentSearches"

    init(catalog: Catalog, defaults: UserDefaults = .standard, rest: Double = 0.4) {
        self.catalog = catalog
        self.defaults = defaults
        self.rest = rest
        recents = defaults.stringArray(forKey: Self.recentsKey) ?? []
    }

    /// Reads what was searched for again: see `StashApp.openAgain`.
    func read() { recents = defaults.stringArray(forKey: Self.recentsKey) ?? [] }

    private var asked: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Each keystroke starts the wait again; an emptied field goes back to the start.
    func typed(_ text: String) {
        guard text != query else { return }
        query = text
        looking?.cancel()
        guard !asked.isEmpty else { status = .idle; return }
        look(after: rest)
    }

    /// The keyboard's Search key, or Retry: at once, and remembered.
    func submit() {
        looking?.cancel()
        guard !asked.isEmpty else { return }
        remember(asked)
        look(after: 0)
    }

    /// One of the searches from before.
    func again(_ recent: String) {
        query = recent
        submit()
    }

    private func look(after wait: Double) {
        let words = asked
        // What is on the page stays until the new answer is in, unless nothing is.
        if case .results = status {} else { status = .loading }
        looking = Task { [catalog] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled else { return }
            if case .results = status {} else { status = .loading }
            do {
                let found = try await catalog.search(words)
                guard !Task.isCancelled else { return }
                status = found.isEmpty ? .empty : .results(found)
            } catch {
                guard !Task.isCancelled else { return }
                status = .failed(Self.words(for: error))
            }
        }
    }

    /// Waits for the search under way: the tests use it.
    func settle() async { await looking?.value }

    /// Android's SearchErrorCopy.
    static func words(for error: any Error) -> String {
        if let error = error as? URLError {
            return error.code == .timedOut ? "YouTube Music took too long to answer. Try again." : "No internet connection, or YouTube Music can't be reached."
        }
        if error as? SoundProblem == .busy { return "YouTube Music is busy right now. Try again in a minute." }
        return "YouTube Music didn't answer. Try again."
    }

    // MARK: Searched for before

    /// The newest first, each once, the last ten.
    func remember(_ words: String) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        recents = Array(([words] + recents.filter { $0.caseInsensitiveCompare(words) != .orderedSame }).prefix(10))
        defaults.set(recents, forKey: Self.recentsKey)
    }

    func forget(_ recent: String?) {
        recents = recent.map { gone in recents.filter { $0 != gone } } ?? []
        defaults.set(recents, forKey: Self.recentsKey)
    }
}
