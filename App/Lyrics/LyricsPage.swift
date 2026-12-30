import StashKit
import SwiftUI

/// The top of the lyrics page: the cover, small, which goes back to the big one, and the song (Android's LyricsModeHeader).
struct LyricsHeader: View {
    let track: Track
    let close: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            Button(action: close) { SongCover(track: track, side: 64, corner: 8) }.buttonStyle(Pressed()).accessibilityLabel("Album art, back to the cover")
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).font(.custom("SpaceGrotesk-Bold", size: 20, relativeTo: .title2)).accessibilityAddTraits(.isHeader)
                Text(track.artist).font(.custom("Inter-Regular", size: 14, relativeTo: .body)).foregroundStyle(Color(palette.text).opacity(0.7))
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                SleepButton()
                LikeButton(track: track)
                LyricsMenu()
            }
        }
        .padding(.leading, 24)
        .padding(.trailing, 12)
        .padding(.top, 8)
    }
}

/// What can be done with the words.
private struct LyricsMenu: View {
    @Environment(LyricsModel.self) private var lyrics
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    // `-ask offset`: for the screenshots.
    @State private var adjusts = UserDefaults.standard.string(forKey: "ask") == "offset"

    var body: some View {
        @Bindable var lyrics = lyrics
        let held = lyrics.offset + lyrics.outputOffset
        Menu {
            if lyrics.isTimed {
                Button { adjusts = true } label: {
                    Label("Sync offset", systemImage: "arrow.left.and.right")
                    if held != 0 { Text(verbatim: LyricsOffset.said(held)) }
                }
            }
            Toggle(isOn: $lyrics.isOnCover) { Label("Live line on cover", systemImage: "captions.bubble") }
            switch lyrics.body {
            case .lines, .plain:
                Button { getWords() } label: { Label(lyrics.isLookingForWords ? "Looking…" : "Get word-synced lyrics", systemImage: "sparkles") }.disabled(lyrics.isLookingForWords)
            default: EmptyView()
            }
            if let text = lyrics.text {
                Button {
                    UIPasteboard.general.string = text
                    library.message = "Lyrics copied"
                } label: { Label("Copy lyrics", systemImage: "doc.on.doc") }
            }
        } label: {
            Image(systemName: "slider.horizontal.3").font(.system(size: 19, weight: .medium)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("Lyrics options")
        .sheet(isPresented: $adjusts) { OffsetSheet().followsAlbum(of: player).stashTheme() }
    }

    private func getWords() {
        library.message = "Looking for word-synced lyrics…"
        Task { if let said = await lyrics.getWordTimes() { library.message = said } }
    }
}

/// Moves the words against the song, for this song or for everything on what is playing now (Android's OffsetAdjustDialog).
private struct OffsetSheet: View {
    @Environment(LyricsModel.self) private var lyrics
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var isForAll = false
    @State private var seconds = 0.0
    @State private var typed = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Adjust sync").stashFont(.title).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { dismiss() }.font(.custom("Inter-SemiBold", size: 14, relativeTo: .body)).foregroundStyle(album.ink).frame(minHeight: 44)
                }
                Text("Positive delays lyrics, negative shows them earlier.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                if let output = lyrics.output {
                    Toggle(isOn: $isForAll) { Text("Apply to all songs on \(output.name)").stashFont(.body) }.tint(album.accent)
                }
                Text(verbatim: LyricsOffset.said(Int((seconds * 1000).rounded()))).stashFont(.titleSmall).padding(.top, 4)
                Slider(value: $seconds, in: -5...5, step: 0.1, onEditingChanged: { isMoving in if !isMoving { set(seconds) } }).tint(album.accent).accessibilityLabel("Seconds")
                    .accessibilityValue(LyricsOffset.said(Int((seconds * 1000).rounded())))
                if let other { Text(other).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
                Text("Further out:").stashFont(.label).foregroundStyle(Color(palette.textSecondary)).padding(.top, 4)
                HStack(spacing: 12) {
                    TextField("Seconds", text: $typed).keyboardType(.numbersAndPunctuation).focused($isTyping).onSubmit(setTyped)
                        .padding(12).background(Color(palette.elevated), in: RoundedRectangle(cornerRadius: 12))
                        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorder)) }
                    Button("Set", action: setTyped).font(.custom("Inter-SemiBold", size: 14, relativeTo: .body)).foregroundStyle(album.ink).frame(minWidth: 44, minHeight: 44)
                }
                Button("Reset to 0") { set(0) }.font(.custom("Inter-SemiBold", size: 14, relativeTo: .body)).foregroundStyle(album.ink).frame(minHeight: 44)
            }
            .padding(24)
        }
        .background(Color(palette.background).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .onAppear(perform: read)
        .onChange(of: isForAll) { read() }
    }

    /// The other of the two, when it moves these words as well, so that the sum never surprises.
    private var other: String? {
        guard let output = lyrics.output else { return nil }
        if isForAll { return lyrics.offset == 0 ? nil : "This song adds \(LyricsOffset.said(lyrics.offset)) of its own." }
        return lyrics.outputOffset == 0 ? nil : "\(output.name) adds \(LyricsOffset.said(lyrics.outputOffset)) to every song."
    }

    private func read() {
        let now = Double(isForAll ? lyrics.outputOffset : lyrics.offset) / 1000
        (seconds, typed) = (min(max(now, -5), 5), String(format: "%.1f", now))
    }

    private func set(_ to: Double) {
        let ms = Int((to * 1000).rounded())
        if isForAll { lyrics.setOutputOffset(ms) } else { lyrics.setOffset(ms) }
        read()
    }

    private func setTyped() {
        isTyping = false
        if let to = LyricsOffset.read(typed) { set(to) } else { read() }
    }
}

enum LyricsOffset {
    /// "+0.3 s"
    static func said(_ ms: Int) -> String { String(format: "%+.1f s", locale: Locale(identifier: "en_US_POSIX"), Double(ms) / 1000) }
    /// What was typed, in seconds. A comma counts as a point.
    static func read(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")).flatMap { $0.isFinite ? min(max($0, -60), 60) : nil }
    }
}

// MARK: On the cover's side

/// "View lyrics ♪", at the foot of the player when the song has words.
struct ViewLyricsBar: View {
    let open: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: open) {
            Text("View lyrics ♪").font(.custom("SpaceGrotesk-Medium", size: 14, relativeTo: .subheadline)).foregroundStyle(Color(palette.text).opacity(0.45))
                .frame(maxWidth: .infinity, minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel("View lyrics")
    }
}

/// The line that is being sung, large, over the bottom of the cover (Android's CoverLyricsLine). It keeps two lines' height whatever its length, and a tap opens all of them.
struct CoverLine: View {
    let rows: [LyricsRow]
    let side: CGFloat
    /// It stands on Full art, which brings a shade of its own.
    var isOnFullArt = false
    let open: () -> Void
    @Environment(Player.self) private var player
    @Environment(LyricsModel.self) private var lyrics
    @Environment(PlayerLook.self) private var look
    @Environment(\.palette) private var palette
    @Environment(\.ground) private var ground
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let size: CGFloat = 28

    var body: some View {
        // Behind the words the cover fades into the page, so that no picture swallows them.
        let page = Color(ground == .light ? ARGB(0xFFF4F1FA) : ground.palette.background)
        ZStack(alignment: .bottomLeading) {
            LinearGradient(stops: [.init(color: page.opacity(0), location: 0), .init(color: page.opacity(0.72), location: 0.55), .init(color: page.opacity(0.88), location: 1)], startPoint: .top, endPoint: .bottom).opacity(isOnFullArt ? 0 : 1)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !player.isPlaying)) { Line(date: $0.date, rows: rows, isCentered: look.isCentered, reduceMotion: reduceMotion) }.padding(16)
        }
        .frame(width: side, height: 2 * Self.size * 1.25 + 72)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 12, bottomTrailingRadius: 12))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Open lyrics")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
    }

    private struct Line: View {
        let date: Date
        let rows: [LyricsRow]
        /// Under the title's own alignment.
        let isCentered: Bool
        let reduceMotion: Bool
        @Environment(Player.self) private var player
        @Environment(LyricsModel.self) private var lyrics
        @Environment(\.palette) private var palette

        var body: some View {
            let ms = lyrics.clock(player.isPlaying ? player.heard : player.position), row = rows[min(LyricsRow.current(in: rows, at: ms), rows.count - 1)]
            ZStack(alignment: isCentered ? .bottom : .bottomLeading) {
                Group {
                    if row.isRest { RestNotes(row: row, size: CoverLine.size, isLive: true) } else {
                        LitText(words: row.lit(at: ms), ink: Color(palette.text)).font(.custom("SpaceGrotesk-Bold", fixedSize: CoverLine.size)).lineLimit(2).minimumScaleFactor(0.8)
                            .multilineTextAlignment(isCentered ? .center : .leading)
                    }
                }
                .foregroundStyle(Color(palette.text))
                .id(row.id)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)), removal: .opacity.combined(with: .offset(y: -8))))
            }
            .frame(maxWidth: .infinity, alignment: isCentered ? .center : .leading)
            .animation(.easeOut(duration: 0.26), value: row.id)
        }
    }
}
