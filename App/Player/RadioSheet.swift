import StashKit
import SwiftUI

/// Android's Start a radio sheet: what a station starts from, how far it goes, and its first songs before it plays.
struct RadioSheet: View {
    let opening: Stations.Opening
    @Environment(Stations.self) private var stations
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @State private var picks: [Stations.Pick] = []
    @State private var ahead = Ahead.finding
    @State private var isAdding = UserDefaults.standard.string(forKey: "ask") == "adding"
    @State private var isStarting = false
    @State private var problem: Stations.Problem?
    /// For the tiles' pictures.
    @State private var recent: [Track] = []

    private enum Ahead: Equatable { case finding, unknown, ready(Radio.Preview) }
    /// What the shown station was built for.
    private struct Asked: Equatable { let picks: [String], reach: RadioReach }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Start a radio").stashFont(.title).accessibilityAddTraits(.isHeader)
                            Text("From one song, or a few things together").stashFont(.body).foregroundStyle(Color(palette.textSecondary))
                        }
                        Spacer()
                        IconButton("xmark", "Close", size: 16) { dismiss() }.padding(.trailing, -12).padding(.top, -8)
                    }
                    title("From").padding(.top, 18)
                    Flow {
                        ForEach(picks) { pick in PickChip(pick: pick, remove: pick == picks.first ? nil : { toggle(pick) }) }
                        AddChip(isAdding: isAdding) { withAnimation(.easeOut(duration: 0.2)) { isAdding.toggle() } }
                    }
                    if isAdding { RadioPicker(picked: Set(picks.map(\.id)), isFull: picks.count >= Stations.most, toggle: toggle).padding(.top, 14) }
                    title("How far from it").padding(.top, 20)
                    reaches
                    firstUp
                }
                .padding(.horizontal, 20)
                .padding(.top, 20)
                .padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.immediately)
            if let problem {
                Text(problem.words).stashFont(.bodySmall).foregroundStyle(Color(Palette.error)).multilineTextAlignment(.center).padding(.horizontal, 24).padding(.bottom, 8)
            }
            startButton
        }
        .foregroundStyle(Color(palette.text))
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.surface))
        .onAppear { if picks.isEmpty { (picks, recent) = ([opening.pick], library.lastPlayed(9)) } }
        .task(id: Asked(picks: picks.map(\.id), reach: stations.reach)) {
            guard !picks.isEmpty else { return }
            ahead = .finding
            // Three quick taps make one station and not three.
            if picks != [opening.pick] || stations.reach != .mixed { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let found = await stations.preview(picks)
            if !Task.isCancelled { ahead = found.map { Ahead.ready($0) } ?? .unknown }
        }
    }

    private func title(_ text: LocalizedStringKey) -> some View {
        Text(text).textCase(.uppercase).stashFont(.label).kerning(1.4).foregroundStyle(Color(palette.textSecondary)).padding(.bottom, 10).accessibilityAddTraits(.isHeader)
    }

    /// The first one stays: it is what the sheet was opened on.
    private func toggle(_ pick: Stations.Pick) {
        problem = nil
        if let at = picks.firstIndex(where: { $0.id == pick.id }) {
            if at > 0 { picks.remove(at: at) }
        } else if picks.count < Stations.most { picks.append(pick) }
    }

    // MARK: How far

    private var reaches: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(Array(RadioReach.allCases.enumerated()), id: \.element) { n, reach in
                let isOn = reach == stations.reach, shape = RoundedRectangle(cornerRadius: 16)
                Button { stations.reach = reach } label: {
                    VStack(spacing: 4) {
                        CoverFan(covers: covers(for: n), spread: Double(n))
                        Text(reach.name).stashFont(.titleSmall).padding(.top, 6)
                        Text(reach.note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 12)
                    .background(Color(palette.text).opacity(isOn ? 0.08 : 0.04), in: shape)
                    .overlay { shape.strokeBorder(isOn ? Color(palette.text) : Color(palette.text).opacity(0.12), lineWidth: isOn ? 2 : 1) }
                    .contentShape(shape)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    /// Each tile starts three covers on, so that no two show the same.
    private func covers(for tile: Int) -> [Art] {
        var all = picks.map(Art.init)
        if case .ready(let found) = ahead { all += found.firstUp.map { Art(track: nil, picture: $0.track.artURL) } }
        all += recent.map { Art(track: $0, picture: nil) }
        var seen = Set<String>()
        all = all.filter { $0.name.map { seen.insert($0).inserted } ?? false }
        return all.isEmpty ? [] : (0..<3).map { all[(tile * 3 + $0) % all.count] }
    }

    // MARK: First up

    @ViewBuilder private var firstUp: some View {
        switch ahead {
        case .unknown: EmptyView()
        case .finding:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Finding the first songs…").stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            }
            .padding(.top, 16)
        case .ready(let found):
            if !found.leans.isEmpty { Text("Leans on \(Self.names(found.leans)), and more like them").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.top, 12) }
            title("First up").padding(.top, 20)
            let known = Set(library.songs.map { $0.artist.lowercased() })
            ForEach(found.firstUp, id: \.track.id) { song in
                let artist = song.track.artists.joined(separator: ", "), isNew = !song.track.artists.contains { known.contains($0.lowercased()) }
                HStack(spacing: 12) {
                    RemoteCover(url: song.track.artURL, corner: 6, size: 44).frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.track.title).stashFont(.bodyStrong)
                        HStack(spacing: 6) {
                            if isNew { NewBadge() }
                            Text(song.near.isEmpty ? artist : "\(artist) · Near \(Self.near(song.near))").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 6)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// "A", "A and B", "A, B and C".
    static func names(_ all: [String]) -> String { all.count < 2 ? all.first ?? "" : all.dropLast().joined(separator: ", ") + " and " + all[all.count - 1] }
    /// One or two by name, more as "A and 2 more".
    static func near(_ all: [String]) -> String { all.count <= 2 ? names(all) : "\(all[0]) and \(all.count - 1) more" }

    // MARK: Start

    private var startButton: some View {
        Button {
            guard !isStarting else { return }
            (isStarting, problem) = (true, nil)
            Task {
                problem = await stations.start(picks, keepsPlaying: opening.keepsPlaying)
                isStarting = false
                if problem == nil { dismiss() }
            }
        } label: {
            ZStack {
                if isStarting { ProgressView().tint(Color(palette.surface)) } else { Text(picks.count > 1 ? "Start radio from \(picks.count)" : "Start radio").stashFont(.titleSmall) }
            }
            .foregroundStyle(Color(palette.surface))
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Color(palette.text), in: Capsule())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel(isStarting ? "Starting radio" : picks.count > 1 ? "Start radio from \(picks.count)" : "Start radio")
        .padding(.horizontal, 20)
        .padding(.top, 4)
        .padding(.bottom, 16)
    }
}

extension RadioReach {
    var name: String {
        switch self {
        case .close: "Close"
        case .mixed: "Mixed"
        case .far: "Far out"
        }
    }
    var note: String {
        switch self {
        case .close: "Who you'd expect"
        case .mixed: "Some known, most new"
        case .far: "Deep cuts"
        }
    }
}

/// A picture for a pick: a song's own cover, or one at an address.
private struct Art: Equatable {
    var track: Track?
    var picture: String?
    init(track: Track?, picture: String?) { self.track = track; self.picture = picture }
    init(_ pick: Stations.Pick) { self.init(track: pick.track, picture: pick.picture) }
    var name: String? { track?.art ?? picture }
}

private struct ArtCover: View {
    let art: Art?
    let side: CGFloat
    let corner: CGFloat

    var body: some View {
        if let picture = art?.picture { RemoteCover(url: picture, corner: corner, size: side).frame(width: side, height: side) } else { SongCover(track: art?.track, side: side, corner: corner) }
    }
}

/// Three covers, the middle one on top, thrown wider the further a station goes.
private struct CoverFan: View {
    let covers: [Art]
    let spread: Double

    var body: some View {
        ZStack {
            ForEach([0, 2, 1], id: \.self) { n in
                let side = Double(n - 1)
                ArtCover(art: covers.indices.contains(n) ? covers[n] : nil, side: 46, corner: 8)
                    .rotationEffect(.degrees((5 + spread * 6) * side))
                    .offset(x: (10 + spread * 7) * side)
            }
        }
        .frame(width: 96, height: 54)
        .accessibilityHidden(true)
    }
}

private struct NewBadge: View {
    @Environment(\.album) private var album
    var body: some View {
        Text("NEW").font(.custom("Inter-SemiBold", size: 10, relativeTo: .caption2)).kerning(0.6).foregroundStyle(album.ink)
            .padding(.horizontal, 6).padding(.vertical, 2).background(album.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 4)).fixedSize()
    }
}

private struct PickChip: View {
    let pick: Stations.Pick
    let remove: (() -> Void)?
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 10) {
            ArtCover(art: Art(pick), side: 32, corner: 16)
            Text(pick.name).stashFont(.bodyStrong).lineLimit(1).frame(maxWidth: 170).fixedSize(horizontal: true, vertical: false)
            if let remove {
                Button(action: remove) { Image(systemName: "xmark").font(.system(size: 12)).foregroundStyle(Color(palette.textSecondary)).frame(width: 36, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(pick.name)")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, remove == nil ? 14 : 2)
        .frame(height: 44)
        .background(Color(palette.text).opacity(0.06), in: Capsule())
        .overlay { Capsule().strokeBorder(Color(palette.text).opacity(0.14)) }
    }
}

private struct AddChip: View {
    let isAdding: Bool
    let toggle: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: toggle) {
            Label(isAdding ? "Done adding" : "Add songs, artists, playlists", systemImage: isAdding ? "checkmark" : "plus")
                .stashFont(.bodyStrong)
                .padding(.horizontal, 16)
                .frame(height: 44)
                .overlay { Capsule().strokeBorder(Color(palette.text).opacity(0.32), style: StrokeStyle(lineWidth: 1, dash: [4, 4])) }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// What else a station can start from: what was played lately, the playlists, the artists, and what Search finds.
private struct RadioPicker: View {
    let picked: Set<String>
    let isFull: Bool
    let toggle: (Stations.Pick) -> Void
    @Environment(Library.self) private var library
    @Environment(SyncModel.self) private var sync
    @Environment(Search.self) private var search
    @Environment(\.palette) private var palette
    @State private var shelf = Shelf.recent
    @State private var query = ""
    @State private var found = Results.none
    @State private var recent: [Stations.Pick] = []

    private enum Shelf: String, CaseIterable { case recent = "Recent", playlists = "Playlists", artists = "Artists" }
    private enum Results { case none, looking, failed, ready(songs: [Stations.Pick], artists: [Stations.Pick]) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            field
            if query.trimmingCharacters(in: .whitespaces).isEmpty { shelves } else { results }
            if isFull { Text("A station starts from up to \(Stations.most) things.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
        }
        .task(id: query) {
            let words = query.trimmingCharacters(in: .whitespaces)
            guard !words.isEmpty else { return found = .none }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            found = .looking
            let answer = try? await search.catalog.search(words)
            guard !Task.isCancelled else { return }
            guard let answer else { return found = .failed }
            var songs = answer.songs, artists = answer.artists
            switch answer.top {
            case .song(let song): songs.insert(song, at: 0)
            case .artist(let artist): artists.insert(artist, at: 0)
            default: break
            }
            found = .ready(songs: songs.prefix(6).map { .song($0) }, artists: artists.prefix(6).map { .artist($0.name, picture: $0.picture) })
        }
        .task {
            recent = library.lastPlayed(30).map { .song($0) }
            await sync.load()
        }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 16)).foregroundStyle(Color(palette.textSecondary)).accessibilityHidden(true)
            TextField("", text: $query, prompt: Text("Search songs and artists").foregroundStyle(Color(palette.textSecondary))).stashFont(.body).autocorrectionDisabled().submitLabel(.search)
                .accessibilityLabel("Search songs and artists")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark").font(.system(size: 13)).frame(width: 44, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Color(palette.textSecondary)).accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 14)
        .frame(minHeight: 48)
        .background(Color(palette.text).opacity(0.06), in: Capsule())
        .overlay { Capsule().strokeBorder(Color(palette.text).opacity(0.14)) }
    }

    @ViewBuilder private var results: some View {
        switch found {
        case .none: EmptyView()
        case .looking: ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.vertical, 12)
        case .failed: note("Search didn't answer. Try again in a moment.")
        case .ready(let songs, let artists):
            if songs.isEmpty, artists.isEmpty { note("Nothing found for that.") }
            if !songs.isEmpty { label("Songs"); grid(songs) }
            if !artists.isEmpty { label("Artists"); grid(artists) }
        }
    }

    @ViewBuilder private var shelves: some View {
        HStack(spacing: 8) {
            ForEach(Shelf.allCases, id: \.self) { s in
                let isOn = s == shelf
                Button { shelf = s } label: {
                    Text(s.rawValue).stashFont(.bodyStrong).foregroundStyle(Color(isOn ? palette.surface : palette.text)).padding(.horizontal, 16).frame(height: 40)
                        .background(isOn ? Color(palette.text) : .clear, in: Capsule())
                        .overlay { if !isOn { Capsule().strokeBorder(Color(palette.text).opacity(0.2)) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        switch shelf {
        case .recent:
            if recent.isEmpty { note("Songs you play show up here.") } else { grid(recent) }
        case .playlists:
            let playlists = sync.shown.filter { $0.count > 0 }
            if playlists.isEmpty { note("No playlists yet.") } else {
                Rows(items: playlists) { playlist in
                    let id = "playlist:\(playlist.id)"
                    Tile(name: playlist.name, artist: nil, isIn: picked.contains(id), isOff: isFull && !picked.contains(id), corner: 10) { PlaylistCover(playlist: playlist, side: $0, corner: 10) } tap: {
                        Task { toggle(await library.pick(playlist, sync)) }
                    }
                }
            }
        case .artists:
            let artists = library.songs.byArtist().sorted { $0.tracks.count > $1.tracks.count }.prefix(60).map { Stations.Pick.artist($0.name, track: $0.tracks.first { $0.art != nil }) }
            if artists.isEmpty { note("No artists in your library yet.") } else { grid(artists) }
        }
    }

    private func grid(_ picks: [Stations.Pick]) -> some View {
        Rows(items: picks) { pick in
            let isIn = picked.contains(pick.id)
            Tile(name: pick.name, artist: pick.artist, isIn: isIn, isOff: isFull && !isIn, corner: pick.isArtist ? 60 : 10) { side in
                ArtCover(art: Art(pick), side: side, corner: pick.isArtist ? side / 2 : 10)
            } tap: { toggle(pick) }
        }
    }

    private func label(_ text: LocalizedStringKey) -> some View { Text(text).textCase(.uppercase).stashFont(.label).kerning(1.4).foregroundStyle(Color(palette.textSecondary)).accessibilityAddTraits(.isHeader) }
    private func note(_ text: LocalizedStringKey) -> some View { Text(text).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.vertical, 12) }

    /// Three across.
    private struct Rows<Item: Identifiable, Cell: View>: View {
        let items: [Item]
        @ViewBuilder let cell: (Item) -> Cell
        var body: some View { LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3), alignment: .leading, spacing: 12) { ForEach(items) { cell($0) } } }
    }

    private struct Tile<Cover: View>: View {
        let name: String
        let artist: String?
        let isIn, isOff: Bool
        let corner: CGFloat
        @ViewBuilder let cover: (CGFloat) -> Cover
        let tap: () -> Void
        @Environment(\.palette) private var palette

        var body: some View {
            Button(action: tap) {
                VStack(alignment: .leading, spacing: 2) {
                    Color.clear.aspectRatio(1, contentMode: .fit)
                        .overlay { GeometryReader { g in cover(g.size.width) } }
                        .overlay { if isIn { RoundedRectangle(cornerRadius: corner).strokeBorder(Color(palette.text), lineWidth: 2) } }
                        .overlay(alignment: .topTrailing) {
                            if isIn {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Color(palette.surface)).frame(width: 22, height: 22).background(Color(palette.text), in: Circle()).padding(6)
                            }
                        }
                    Text(name).stashFont(.bodyStrong).padding(.top, 4)
                    if let artist { Text(artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
                }
                .lineLimit(1)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isOff)
            .opacity(isOff ? 0.4 : 1)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isIn ? [.isButton, .isSelected] : .isButton)
        }
    }
}

extension Library {
    /// A playlist as something a station starts from.
    func pick(_ playlist: Playlist, _ sync: SyncModel) async -> Stations.Pick {
        let known = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let tracks = await sync.songs(in: playlist.id).map { song in song.trackID.flatMap { known[$0] } ?? known[-song.id] ?? Track(streaming: song) }
        return .playlist("\(playlist.id)", playlist.name, tracks, track: playlist.artURL == nil ? tracks.first { $0.art != nil } : nil, picture: playlist.artURL)
    }
}

/// Android's radio button: lit while a station plays, when it ends the station; otherwise it starts one from the song.
struct RadioButton: View {
    let track: Track
    @Environment(Stations.self) private var stations
    @Environment(\.album) private var album
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if stations.isPossible {
            let isOn = stations.onAir != nil
            IconButton("dot.radiowaves.left.and.right", stations.isTuning ? "Tuning radio" : isOn ? "Stop radio" : "Start radio", size: 19) {
                if stations.isTuning { return }
                if isOn { stations.stop() } else { stations.ask(.song(track), keepsPlaying: true) }
            }
            .foregroundStyle(isOn || stations.isTuning ? AnyShapeStyle(album.accent) : AnyShapeStyle(.primary))
            .symbolEffect(.variableColor.iterative, isActive: stations.isTuning && !reduceMotion)
        }
    }
}

/// A row of a menu.
struct StartRadioButton: View {
    let pick: () -> Stations.Pick
    @Environment(Stations.self) private var stations

    var body: some View {
        if stations.isPossible { Button("Start radio", systemImage: "dot.radiowaves.left.and.right") { stations.ask(pick()) } }
    }
}
