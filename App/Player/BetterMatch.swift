import StashKit
import SwiftUI

/// Where the versions of a song come from.
struct VersionSource: Sendable {
    var songs: @Sendable (String) async throws -> [SongVersion]
    var videos: @Sendable (String) async throws -> [SongVersion]
    /// The songs of the album that a song is on, where that is known: which tells two recordings of it apart.
    var album: @Sendable (PageSong) async -> [SongVersion] = { _ in [] }

    static func youTube(send: @escaping Send) -> VersionSource {
        let youtube = YouTubeSound(send: send)
        return VersionSource(songs: { try await youtube.songVersions($0) }, videos: { try await youtube.videoVersions($0) },
                             album: { await youtube.versions(onAlbumOf: $0) })
    }
}

/// A search for versions of a song: YouTube Music's songs first, then its videos.
@MainActor @Observable
final class VersionSearch {
    enum Looking { case no, music, youTube }

    private(set) var found: [SongVersion] = []
    private(set) var looking = Looking.no
    private(set) var hasFailed = false
    @ObservationIgnored let source: VersionSource
    @ObservationIgnored private var work: Task<Void, Never>?

    init(_ source: VersionSource) { self.source = source }

    /// [track]: only versions of that song; nil is whatever the words find.
    func look(_ words: String, only track: Track? = nil) {
        work?.cancel()
        (found, looking, hasFailed) = ([], .music, false)
        work = Task { [source] in
            var failures = 0
            for (step, ask) in [(Looking.music, source.songs), (.youTube, source.videos)] {
                looking = step
                do {
                    let more = try await ask(words)
                    guard !Task.isCancelled else { return }
                    found = track.map { SongVersion.only(found + more, of: $0.came.title, by: $0.came.artist) } ?? SongVersion.once(found + more)
                } catch {
                    guard !Task.isCancelled else { return }
                    failures += 1
                }
            }
            (looking, hasFailed) = (.no, failures > 0 && found.isEmpty)
        }
    }

    func stop() {
        work?.cancel()
        (found, looking, hasFailed) = ([], .no, false)
    }
}

/// The player's Find a better match (Android's BetterMatchViewModel): the other versions that YouTube has of the song that is on, a listen to each, and
/// the one that is picked playing in the song's place. What is picked lasts for this play: the library keeps its own match.
@MainActor @Observable
final class BetterMatch {
    /// The song that the sheet is about.
    private(set) var track: Track?
    /// The version that is being put in the song's place; an empty one is the song's own.
    private(set) var picking: String?

    let search: VersionSearch
    private let player: Player, library: Library, streams: Streams
    /// A listen before the pick.
    let preview: VersionPreview

    init(source: VersionSource, player: Player, library: Library, streams: Streams) {
        (self.player, self.library, self.streams) = (player, library, streams)
        search = VersionSearch(source)
        preview = VersionPreview(player: player, library: library, streams: streams)
    }

    /// Only a song that streams has other versions to choose from: one that is on this phone is what it is.
    func isPossible(for track: Track) -> Bool { !track.isHere && streams.isOnline && player.room == nil }

    var rows: VersionRows { VersionRows(search.found, length: track?.durationMs ?? 0, now: player.about?.video, nowLength: Int(player.duration * 1000)) }

    func open(_ track: Track) {
        guard track.id != self.track?.id else { return }
        close()
        self.track = track
        search.look(YouTubeSound.words(for: track.came.title, by: track.came.artist), only: track)
    }

    /// What was typed: whatever it finds, since the song may go by another name there.
    func look(for typed: String) {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, track != nil else { return }
        search.look(words)
    }

    /// The sheet is gone, or another song is on: what was playing goes on.
    func close() {
        search.stop()
        preview.stop()
        track = nil
    }

    // MARK: The pick

    /// Returns whether the version plays now: the sheet closes then.
    func pick(_ version: SongVersion) async -> Bool {
        guard picking == nil, let track else { return false }
        picking = version.id
        defer { picking = nil }
        let before = player.version
        // The song goes on underneath while the version is fetched, as it does without a listen before.
        preview.stop()
        do {
            guard let place = try await player.play(version: version.song, of: track.id) else { return false }
            let song = version.song.artists.isEmpty || !version.isSong ? "this video" : "the song"
            library.say("Now playing \(song) from \(clock(place))", undo: { [weak self] in Task { await self?.undo(track.id, before) } })
            return true
        } catch {
            library.message = "Couldn't play that version. Your song keeps playing."
            return false
        }
    }

    private func undo(_ track: Int64, _ before: RemoteTrack?) async {
        let went = try? await player.play(version: before, of: track)
        library.message = (went ?? nil) == nil ? "Couldn't go back: the song has changed." : "Back to the version you had"
    }

    /// What the song played before the first pick, however many picks ago.
    func restore() async -> Bool {
        guard picking == nil, let track else { return false }
        picking = ""
        defer { picking = nil }
        preview.stop()
        let went = try? await player.play(version: nil, of: track.id)
        guard (went ?? nil) != nil else {
            library.message = "Couldn't go back to the original: the song has changed."
            return false
        }
        library.message = "Back to the original version"
        return true
    }
}

/// A version that sounds before it is picked, on a player of its own: what Stash was playing pauses for it and goes on after it.
@MainActor @Observable
final class VersionPreview {
    private(set) var sounding: String?
    /// The one that is being found.
    private(set) var loading: String?

    private let player: Player, library: Library, streams: Streams
    @ObservationIgnored private var music: RecapMusic?
    @ObservationIgnored private var tried: Int64 = 0

    init(player: Player, library: Library, streams: Streams) { (self.player, self.library, self.streams) = (player, library, streams) }

    func play(_ version: SongVersion) {
        guard loading != version.id else { return }
        // After a call, or with the headphones pulled out, it stays silent: a new press is a new start.
        if music?.isSilenced == true { music?.end(); music = nil }
        let music = music ?? RecapMusic(library: library, streams: streams, player: player, from: { _ in 0 }, open: { [streams] in try await streams.preview($0) })
        self.music = music
        music.onBegin = { [weak self] worked in
            guard let self, loading == version.id else { return }
            (loading, sounding) = (nil, worked ? version.id : nil)
            if !worked {
                stop()
                library.message = "Couldn't load that preview. Try again."
            }
        }
        (loading, sounding) = (version.id, nil)
        music.begin()
        tried += 1
        music.play(Track(streaming: SyncedSong(id: tried, service: Service.youtubeMusic.rawValue, song: version.song, trackID: nil)))
    }

    /// What was playing goes on.
    func stop() {
        (loading, sounding) = (nil, nil)
        music?.end()
        music = nil
    }
}

/// ⋮ › Find a better match, in the player.
struct BetterMatchSheet: View {
    @Environment(BetterMatch.self) private var match
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""

    private var soft: Color { Color(palette.textSecondary) }

    var body: some View {
        let rows = match.rows
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Find a better match").stashFont(.titleSmall).accessibilityAddTraits(.isHeader).padding(.horizontal, 24)
                Text(verbatim: intro).stashFont(.bodySmall).foregroundStyle(soft).padding(.horizontal, 24).padding(.top, 4)
                if player.version != nil { original }
                caption("Playing now")
                now(rows)
                caption("Other versions")
                ForEach(rows.others) { row in line(row) }
                status(rows)
                field.padding(.horizontal, 16).padding(.top, 8)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "info.circle").font(.system(size: 14)).accessibilityHidden(true)
                    Text("Only this song changes. The rest of your queue is untouched.").stashFont(.bodySmall)
                }
                .foregroundStyle(soft)
                .padding(.horizontal, 24)
                .padding(.top, 12)
            }
            .padding(.vertical, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Color(palette.text))
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
        .task(id: player.current?.id) {
            guard let track = player.current else { return }
            guard match.isPossible(for: track) else { return dismiss() }
            typed = ""
            match.open(track)
        }
        .onDisappear { match.close() }
    }

    private var intro: String {
        let ms = match.track?.durationMs ?? 0
        return ms > 0 ? "Your song is \(clock(Double(ms) / 1000)) long. Pick the version that sounds right: it plays from where you are, and your queue stays as it is."
            : "Pick the version that sounds right: it plays from where you are, and your queue stays as it is."
    }

    private func caption(_ words: String) -> some View {
        Text(words.uppercased()).stashFont(.label).foregroundStyle(soft).accessibilityLabel(words).accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 6)
    }

    private var original: some View {
        Button { Task { if await match.restore() { dismiss() } } } label: {
            HStack(spacing: 14) {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 18)).foregroundStyle(album.ink).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Back to the original").stashFont(.body)
                    Text("What this song played before you picked a version").stashFont(.bodySmall).foregroundStyle(soft)
                }
                Spacer(minLength: 0)
                if match.picking == "" { ProgressView().tint(album.ink) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: 56)
            .background(album.ink.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .disabled(match.picking != nil)
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    // MARK: The versions

    @ViewBuilder private func now(_ rows: VersionRows) -> some View {
        Group {
            if let row = rows.playing {
                VersionLine(title: row.version.song.title, line: row.version.line, art: row.version.song.artURL, isVideo: !row.version.isSong, ms: row.version.song.durationMs, off: row.off)
            } else if let track = player.current {
                VersionLine(title: track.title, line: track.artist, art: track.stream?.artURL, isVideo: false, ms: Int(player.duration * 1000), off: rows.playingOff)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(album.ink.opacity(0.12))
        .accessibilityElement(children: .combine)
    }

    private func line(_ row: VersionRows.Row) -> some View {
        let song = row.version.song
        return HStack(spacing: 8) {
            Button { Task { if await match.pick(row.version) { dismiss() } } } label: {
                VersionLine(title: song.title, line: row.version.line, art: song.artURL, isVideo: !row.version.isSong, ms: song.durationMs, off: row.off, isClosest: row.isClosest)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(Pressed())
            .disabled(match.picking != nil)
            listen(row.version)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder private func listen(_ version: SongVersion) -> some View {
        if match.picking == version.id || match.preview.loading == version.id {
            ProgressView().tint(album.ink).frame(width: 44, height: 44)
        } else {
            let isOn = match.preview.sounding == version.id
            Button { if isOn { match.preview.stop() } else { match.preview.play(version) } } label: {
                Image(systemName: isOn ? "stop.fill" : "play.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(isOn ? album.ink : Color(palette.text))
                    .frame(width: 36, height: 36)
                    .background(isOn ? album.ink.opacity(0.16) : Color(palette.glass), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isOn ? "Stop preview" : "Preview")
            .accessibilityHint(version.song.title)
        }
    }

    @ViewBuilder private func status(_ rows: VersionRows) -> some View {
        switch match.search.looking {
        case .music: busy("Searching…")
        case .youTube: busy("Searching all of YouTube…")
        case .no:
            if match.search.hasFailed { note("Couldn't search right now. Check your connection, then try again.") }
            else if rows.others.isEmpty, match.track != nil { note("No other versions found. Try other words.") }
        }
    }

    private func busy(_ words: String) -> some View {
        HStack(spacing: 12) {
            ProgressView().tint(album.ink)
            Text(words).stashFont(.body).foregroundStyle(soft)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private func note(_ words: String) -> some View { Text(words).stashFont(.body).foregroundStyle(soft).padding(.horizontal, 24).padding(.vertical, 12) }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(soft).accessibilityHidden(true)
            TextField("", text: $typed, prompt: Text("Not here? Search YouTube").foregroundStyle(soft)).stashFont(.body).autocorrectionDisabled().submitLabel(.search)
                .accessibilityLabel("Not here? Search YouTube")
                .onSubmit { match.look(for: typed) }
            if !typed.isEmpty {
                Button { typed = "" } label: { Image(systemName: "xmark").font(.system(size: 13)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(soft).accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 14)
        .frame(minHeight: 48)
        .background(Color(palette.text).opacity(0.06), in: Capsule())
        .overlay { Capsule().strokeBorder(Color(palette.text).opacity(0.14)) }
    }
}

/// One version: its picture, its title, and "Song · channel · 4:50 · +3 s".
private struct VersionLine: View {
    let title: String, line: String
    let art: String?
    let isVideo: Bool
    let ms: Int
    let off: Int?
    var isClosest = false
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        HStack(spacing: 12) {
            // A video's picture is wide: it keeps its shape, on the same width as the others.
            RemoteCover(url: art, corner: 6, size: 52)
                .frame(width: 52, height: 52)
                .frame(width: 52, height: isVideo ? 30 : 52)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: title).stashFont(.body).lineLimit(2).multilineTextAlignment(.leading)
                    if isClosest {
                        Text("Closest").stashFont(.label).foregroundStyle(album.ink).padding(.horizontal, 6)
                            .background(album.ink.opacity(0.16), in: RoundedRectangle(cornerRadius: 4)).fixedSize()
                    }
                }
                HStack(spacing: 0) {
                    Text(verbatim: line).lineLimit(1)
                    if ms > 0 { Text(verbatim: " · " + clock(Double(ms) / 1000)).fixedSize() }
                    if let words = VersionRows.words(off) {
                        Text(verbatim: " · ").fixedSize()
                        Text(verbatim: words).foregroundStyle(words == "Same length" ? album.ink : Color(palette.textSecondary)).fixedSize()
                    }
                }
                .stashFont(.bodySmall)
                .foregroundStyle(Color(palette.textSecondary))
            }
        }
    }
}
