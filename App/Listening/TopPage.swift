import StashKit
import SwiftUI

/// The most played songs, artists, albums or genres of a span, up to 100 (Android's TopScreen).
struct TopPage: View {
    enum Kind: String, CaseIterable { case songs = "Songs", artists = "Artists", albums = "Albums", genres = "Genres" }

    @State var kind: Kind
    @State var span: Span
    @Environment(Listening.self) private var listening
    @Environment(Player.self) private var player
    @Environment(Streams.self) private var streams
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @ScaledMetric(relativeTo: .title2) private var rank = 34.0
    @State private var found: (span: Span, all: Listened, genres: Genres.Top, hasGenres: Bool, songs: [Int64: Track])?
    @State private var place: Listening.Place?

    private struct Asked: Equatable { let span: Span, changes: Int }

    init(kind: Kind, span: Span) { _kind = State(initialValue: kind); _span = State(initialValue: span) }

    var body: some View {
        let rows = found.map { found -> [Heard] in
            switch kind {
            case .songs: Array(found.all.songs.prefix(100))
            case .artists: Array(found.all.artists.prefix(100))
            case .albums: Array(found.all.albums.prefix(100))
            case .genres: []
            }
        } ?? []
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title: "Top \(kind.rawValue.lowercased())")
            ChipRow(choices: Kind.allCases.map { ($0, $0.rawValue) }, picked: $kind)
            ChipRow(choices: Span.allCases.map { ($0, $0.name) }, picked: $span).padding(.top, 8)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if let found, found.span == span, kind == .genres, found.all.plays > 0 { genres(found.genres, found.hasGenres) } else if let found, rows.isEmpty, found.span == span {
                        Text("Nothing heard in this period yet.").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.vertical, 48).padding(.horizontal, 20)
                    }
                    if kind == .songs, !rows.isEmpty { actions(rows) }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { n, row in line(n, row, rows) }
                    if found?.all.isAbout == true, !rows.isEmpty || found?.genres.isShown == true { AboutNote().padding(.top, 12) }
                }
                .padding(.top, 8)
            }
            // A new list starts at its top.
            .id("\(kind)\(span)")
            .clearsChrome()
        }
        .background(Color(palette.background).ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .listeningPlaces($place)
        .task(id: kind == .genres) { if kind == .genres { await listening.findGenres() } }
        .task(id: Asked(span: span, changes: listening.changes)) {
            let read = await listening.listened(span), all = read?.all ?? Listened()
            guard !Task.isCancelled else { return }
            let ids = all.songs.prefix(100) + all.artists.prefix(100) + all.albums.prefix(100)
            found = (span, all, read?.genres ?? Genres.Top(), read?.hasGenres ?? false, listening.library.songs(ids.compactMap(\.track)))
        }
    }

    private func track(_ heard: Heard) -> Track? { heard.track.flatMap { found?.songs[$0] } }

    /// The songs of the list that are still there, and where [row] is among them.
    private func queue(_ rows: [Heard], from row: Heard? = nil) -> (songs: [Track], at: Int?) {
        let there = rows.compactMap { r in track(r).map { (r.id, $0) } }
        return (there.map(\.1), row.flatMap { r in there.firstIndex { $0.0 == r.id } })
    }

    private func actions(_ rows: [Heard]) -> some View {
        HStack(spacing: 12) {
            WideButton(title: "Play", icon: "play.fill", isFilled: true) { listening.play(queue(rows).songs, isOnline: streams.isOnline, on: player) }
            WideButton(title: "Shuffle", icon: "shuffle", isFilled: false) { listening.play(queue(rows).songs, isOnline: streams.isOnline, isShuffled: true, on: player) }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    /// Each with the artists that give it the most time. There is no page of one to open yet.
    @ViewBuilder private func genres(_ top: Genres.Top, _ any: Bool) -> some View {
        if top.isShown {
            ForEach(Array(top.all.enumerated()), id: \.element.id) { n, one in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(n + 1)").font(.custom("SpaceGrotesk-Medium", size: 20, relativeTo: .title2)).foregroundStyle(n == 0 ? album.ink : Color(palette.textTertiary)).lineLimit(1).frame(width: rank)
                    VStack(alignment: .leading, spacing: 6) {
                        GenreBar(genre: one, of: top.all[0].share, isFirst: n == 0)
                        if !one.artists.isEmpty { Text(one.artists.joined(separator: " · ")).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).lineLimit(1) }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .accessibilityElement(children: .combine)
            }
            Text(top.credit).stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 8)
        } else {
            Text(top.thin(any: any)).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center).padding(.vertical, 48).padding(.horizontal, 28)
        }
    }

    private func line(_ n: Int, _ row: Heard, _ rows: [Heard]) -> some View {
        let song = track(row)
        return RankedRow(rank: n + 1, title: row.title, subtitle: row.artist, heard: row, isPlaying: kind == .songs && song != nil && player.current?.id == song?.id) {
            SongCover(track: song, side: 48, corner: kind == .artists ? 24 : 8)
        } tap: {
            switch kind {
            case .songs:
                let (songs, at) = queue(rows, from: row)
                if let at { listening.play(songs, tapped: at, isOnline: streams.isOnline, on: player) } else { listening.library.message = "\(row.title) isn't in your library any more" }
            case .genres: break
            case .artists, .albums:
                if let group = listening.group(of: row, isAlbum: kind == .albums) { place = .group(group) } else { listening.library.message = "\(row.title) isn't in your library any more" }
            }
        }
    }
}

/// A button as wide as there is room.
struct WideButton: View {
    let title, icon: String
    let isFilled: Bool
    let action: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon).stashFont(.bodyStrong).foregroundStyle(isFilled ? album.onAccent : Color(palette.text)).frame(maxWidth: .infinity, minHeight: 44)
                .background(isFilled ? album.accent : Color(palette.glass), in: Capsule())
                .overlay { if !isFilled { Capsule().strokeBorder(Color(palette.glassBorderBright)) } }
        }
        .buttonStyle(Pressed())
    }
}

/// The line under numbers that are partly a guess.
struct AboutNote: View {
    @Environment(\.palette) private var palette
    var body: some View { Text("Some listening time is estimated from song length.").stashFont(.bodySmall).foregroundStyle(Color(palette.textTertiary)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20) }
}
