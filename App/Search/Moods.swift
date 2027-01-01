import StashKit
import SwiftUI

/// "Moods & moments" and "Genres" in Search before anything is typed (Android's MoodBrowseViewModel). Offline, and with its switch in Settings off, there are none, and nothing is read
/// for them.
@MainActor @Observable
final class Moods {
    var isOn: Bool { didSet { if isOn != oldValue { defaults.set(isOn, forKey: "searchMoods") } } }
    private(set) var grids = MoodGrids()
    /// Two for each tile, by its params.
    private(set) var covers: [String: [String]] = [:]
    /// Nil: no screenshot and no test may ask the real YouTube.
    @ObservationIgnored let book: MoodBook?
    @ObservationIgnored private let streams: Streams
    @ObservationIgnored private let defaults: UserDefaults
    /// The tiles whose covers have been asked for since Search was opened.
    @ObservationIgnored private var asked: Set<String> = []

    init(book: MoodBook?, streams: Streams, defaults: UserDefaults = .standard) {
        self.book = book
        self.streams = streams
        self.defaults = defaults
        isOn = defaults.object(forKey: "searchMoods") as? Bool ?? true
    }

    static func built(_ streams: Streams) -> Moods {
        let youtube = YouTubeSound(send: Downloads.youTube), folder = URL.cachesDirectory.appending(path: "Moods")
        if UserDefaults.standard.bool(forKey: "moodFresh") { try? FileManager.default.removeItem(at: folder) }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return Moods(book: MoodBook(folder: folder, grids: { try await youtube.moods() }, page: { try await youtube.mood($0) }), streams: streams)
    }

    /// Reads it again: see `StashApp.openAgain`.
    func read() { isOn = defaults.object(forKey: "searchMoods") as? Bool ?? true }

    var isShown: Bool { isOn && streams.isOnline && !grids.isEmpty }

    /// Search is on the screen: yesterday's tiles at once, and today's as soon as they are read.
    func look() async {
        guard let book, isOn, streams.isOnline else { return }
        asked = []
        if grids.isEmpty { (grids, covers) = await book.saved() }
        guard streams.hasNetwork else { return }
        let now = await book.current()
        if now != grids { grids = now }
    }

    /// A tile has come on the screen. Its covers are asked for once it has stayed for a moment: a list that rushes past costs nothing. With Data saver, mobile data
    /// reads none.
    func show(_ tile: MoodTile) async {
        try? await Task.sleep(for: .milliseconds(250))
        guard let book, !Task.isCancelled, streams.hasNetwork, !streams.isSaving, asked.insert(tile.params).inserted else { return }
        if let found = await book.covers(of: tile) { if covers[tile.params] != found { covers[tile.params] = found } } else if Task.isCancelled { asked.remove(tile.params) }
    }

    /// Its page. The covers that came with it go on the tile.
    func page(of tile: MoodTile) async throws -> MoodPage {
        guard let book else { throw ServiceProblem.unreadable }
        let page = try await book.page(of: tile)
        if let found = await book.saved().covers[tile.params] { covers[tile.params] = found }
        return page
    }
}

/// The two sections of tiles, two in a row (Android's MoodBrowseGrid).
struct MoodGrid: View {
    let open: (MoodTile) -> Void
    @Environment(Moods.self) private var moods

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                section("Moods \(MoodTry.how) covers \(moods.covers.count) of these \(moods.grids.moods.filter { moods.covers[$0.params] != nil }.count)", moods.grids.moods)
                section("Genres", moods.grids.genres)
            }
            .padding(.horizontal, 20)
        }
        .clearsChrome()
        .task { if MoodTry.has("=notask") { for t in moods.grids.moods { await moods.show(t) } } }
    }

    @ViewBuilder private func card(_ tile: MoodTile, _ known: [String: [String]]?) -> some View {
        let covers = (known ?? moods.covers)[tile.params] ?? []
        if MoodTry.has("=env") { MoodEnvCard(tile: tile, open: open) }
        else if MoodTry.has("=nobutton") { MoodCard(tile: tile, covers: covers).task { await moods.show(tile) } }
        else if MoodTry.has("=bare") { Text("\(tile.title) \(covers.count)").frame(height: 76).task { await moods.show(tile) } }
        else if MoodTry.has("=notask") { Button { open(tile) } label: { MoodCard(tile: tile, covers: covers) }.buttonStyle(Pressed()) }
        else { Button { open(tile) } label: { MoodCard(tile: tile, covers: covers) }.buttonStyle(Pressed()).task { await moods.show(tile) } }
    }

    @ViewBuilder private func section(_ title: String, _ tiles: [MoodTile]) -> some View {
        if !tiles.isEmpty {
            Text(title).stashFont(.title).accessibilityAddTraits(.isHeader).padding(.top, 14).padding(.bottom, 10)
            Group { if MoodTry.has("grid") {
                Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                    ForEach(Array(stride(from: 0, to: tiles.count - 1, by: 2)), id: \.self) { n in GridRow { card(tiles[n], nil); card(tiles[n + 1], nil) } }
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) { let known = MoodTry.has("=before") ? moods.covers : nil; ForEach(tiles) { card($0, known) } }
            } }
            .padding(.bottom, 10)
        }
    }
}

/// Test only: a card that looks its covers up by itself.
private struct MoodEnvCard: View {
    let tile: MoodTile
    let open: (MoodTile) -> Void
    @Environment(Moods.self) private var moods
    var body: some View {
        Button { open(tile) } label: { MoodCard(tile: tile, covers: moods.covers[tile.params] ?? []) }.buttonStyle(Pressed()).task { await moods.show(tile) }
    }
}

/// One tile: YouTube's colour as a wash from the top left, the title in up to two lines, and two covers fanned at its right edge.
struct MoodCard: View {
    let tile: MoodTile
    let covers: [String]
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    static let height: CGFloat = 76
    /// The title keeps this far from the left, and from the right as far as the covers reach.
    private static let start: CGFloat = 14, clear: CGFloat = 70

    var body: some View { if MoodTry.has("flat") { flat } else { whole } }
    private var flat: some View {
        ZStack(alignment: .leading) { Color.gray; if !covers.isEmpty { fan(fades: false).frame(maxWidth: .infinity, alignment: .trailing) }; Text("\(tile.title) \(covers.count)") }.frame(height: Self.height)
    }
    private var whole: some View {
        GeometryReader { g in
            let lines = Self.lines(of: tile.title, in: g.size.width - Self.start - Self.clear)
            // A title that would cut a word, or lose its end, runs on over the covers, which fade under it.
            let runsOn = lines == nil
            ZStack(alignment: .leading) {
                LinearGradient(colors: [Color(tile.tint).opacity(0.55), Color(tile.tint).opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .background(Color(palette.elevated))
                if !covers.isEmpty, MoodTry.how != "C" { fan(fades: runsOn || lines == 2).frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 2).transition(MoodTry.how == "D" ? .identity : .opacity) }
                Text("\(tile.title) \(covers.count)")
                    .font(.custom(Self.face, size: Self.size, relativeTo: .headline))
                    .foregroundStyle(Color(palette.text))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .multilineTextAlignment(.leading)
                    .padding(.leading, Self.start)
                    .padding(.trailing, runsOn ? Self.start : Self.clear)
            }
        }
        .overlay(alignment: .trailing) { if !covers.isEmpty, MoodTry.how == "C" { fan(fades: false).padding(.trailing, 2) } }
        .frame(height: Self.height)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tile.title) \(covers.count)")
        .accessibilityAddTraits(.isButton)
    }

    private static let face = "Inter-SemiBold", size: CGFloat = 15

    /// How many lines the title takes beside the covers, one or two; nil when it doesn't fit there without cutting a word.
    static func lines(of title: String, in width: CGFloat) -> Int? {
        let font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: UIFont(name: face, size: size) ?? .systemFont(ofSize: size, weight: .semibold))
        func wide(_ words: some StringProtocol) -> CGFloat { (String(words) as NSString).size(withAttributes: [.font: font]).width }
        guard title.split(separator: " ").allSatisfy({ wide($0) <= width }) else { return nil }
        let high = (title as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, attributes: [.font: font], context: nil).height
        let lines = Int((high / font.lineHeight).rounded())
        return lines <= 2 ? max(1, lines) : nil
    }

    private func fan(fades: Bool) -> some View {
        ZStack(alignment: .leading) {
            Color.clear
            if covers.count > 1 { cover(covers[1], 44, -24).offset(x: -2, y: 2) }
            cover(covers[0], 48, -6).offset(x: 28, y: 13)
        }
        .frame(width: 84, height: Self.height)
        .modifier(MoodTry(fades: fades))
    }

    private func cover(_ url: String, _ side: CGFloat, _ turn: Double) -> some View {
        Group { if MoodTry.has("red") { Color.red } else { RemoteCover(url: url, corner: 8, size: 48) } }.frame(width: side, height: side).rotationEffect(.degrees(turn))
    }
}

/// A mood's or a genre's page: YouTube Music's own rows of songs, playlists and albums for it (Android's MoodScreen).
struct MoodView: View {
    let tile: MoodTile
    @Environment(Moods.self) private var moods
    @Environment(Streams.self) private var streams
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @State private var next: SearchPage.Place?

    var body: some View {
        Fetched(closed: streams.isOnline ? nil : "Offline plays only your downloads. Switch to Online to browse moods and genres.", fetch: { [moods, tile] in try await moods.page(of: tile) }) { page in
            List {
                Text(page.title).stashFont(.headline).accessibilityAddTraits(.isHeader)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16)).listRowBackground(Color.clear).listRowSeparator(.hidden)
                if page.shelves.isEmpty { Text("Nothing to play here right now.").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).searchItem() }
                ForEach(Array(page.shelves.enumerated()), id: \.offset) { _, shelf in
                    SectionTitle(shelf.title)
                    if shelf.songs.isEmpty {
                        Rail(items: shelf.cards) { a in Button { next = .album(a) } label: { AlbumCard(album: a) } }
                    } else {
                        Rail(items: shelf.songs.map { FoundAlbum(id: $0.id, title: $0.title, artist: $0.artists.joined(separator: ", "), cover: $0.artURL) }) { song in
                            Button { play(shelf.songs, song.id) } label: { AlbumCard(album: song) }.accessibilityLabel("\(song.title) by \(song.artist)")
                        }
                    }
                }
            }
            .stashList()
        }
        .navigationDestination(item: $next) { $0.page }
    }

    /// The row plays from that song.
    private func play(_ songs: [RemoteTrack], _ id: String) { player.play(library.file(songs), from: songs.firstIndex { $0.id == id } ?? 0) }
}

/// Test only: how the covers are masked, by `-moodTry`.
struct MoodTry: ViewModifier {
    static let how = UserDefaults.standard.string(forKey: "moodTry") ?? "now"
    static func has(_ part: String) -> Bool { how.contains(part) }
    let fades: Bool
    private var fade: LinearGradient { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.55), location: 0.42), .init(color: .black, location: 0.7)], startPoint: .leading, endPoint: .trailing) }
    func body(content: Content) -> some View {
        if true {
            content.mask { if fades { fade } else { Color.black.padding(-20) } }
        } else if fades { content.mask { fade } } else { content }
    }
}
