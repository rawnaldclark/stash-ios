import StashKit
import SwiftUI

/// Who is on the decks, in the order of their turns (Android's DecksCard).
struct DecksCard: View {
    let decks: DecksLook
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("ON THE DECKS").font(.custom("Inter-SemiBold", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textSecondary)).accessibilityAddTraits(.isHeader)
            Flow { ForEach(decks.seats, content: seat) }
            Text(verbatim: decks.spots).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12).padding(.vertical, 10).glassCard()
    }

    private func seat(_ seat: DecksLook.Seat) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: seat.isMe ? "You" : seat.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Someone").stashFont(.bodyStrong).opacity(seat.isReady ? 1 : 0.55)
            if seat.isHost { Text("host").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
            if seat.isNow || seat.isNext { Text(seat.isNow ? "NOW" : "NEXT").font(.custom("Inter-SemiBold", size: 11, relativeTo: .caption2)).foregroundStyle(RoomInk.of(seat.id)) }
        }
        .lineLimit(1)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .overlay { Capsule().strokeBorder(seat.isNow ? RoomInk.of(seat.id) : Color(palette.text).opacity(0.18)) }
        .accessibilityElement(children: .combine)
    }
}

/// A listener's turn (Android's DeckSheet): the song that sits down with them, or the next one they'll play.
struct DeckSheet: View {
    let decks: DecksLook
    @Environment(Sessions.self) private var sessions
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var query = ""

    var body: some View {
        let quiet = Color(palette.textSecondary), wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(decks.isSeated ? "Your pick" : "Join the decks").stashFont(.title).accessibilityAddTraits(.isHeader)
                    Text(verbatim: decks.standing ?? (decks.open > 0 ? "Pick a song and take a spot. You play one song each turn." : "The spots are taken. Pick a song and wait in line for the next one.")).stashFont(.body).foregroundStyle(quiet)
                }
                TextField("Search your library", text: $query).stashFont(.body).autocorrectionDisabled().submitLabel(.search)
                    .padding(.horizontal, 14).frame(minHeight: 52).background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }
                ForEach(songs(wanted)) { track in
                    HStack(spacing: 12) {
                        SongText(track: track, isCurrent: false)
                        Button { pick(track) } label: {
                            Text(decks.isSeated ? "Pick this" : "Join with this").font(.custom("Inter-SemiBold", size: 13, relativeTo: .body)).foregroundStyle(album.onAccent).lineLimit(1)
                                .padding(.horizontal, 14).frame(minHeight: 36).background(album.accent, in: Capsule()).padding(.vertical, 4).contentShape(Rectangle())
                        }
                        .buttonStyle(Pressed())
                    }
                }
                Text("On the decks you keep one song ready. Miss two turns in a row and you're off them.").stashFont(.bodySmall).foregroundStyle(quiet).padding(.top, 4)
                if decks.isSeated {
                    Button(isWaiting ? "Leave the line" : "Leave the decks") {
                        sessions.session.leaveDecks()
                        sessions.sheet = nil
                    }
                    .stashFont(.bodyStrong).foregroundStyle(Color(Palette.error)).buttonStyle(Pressed()).frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.immediately)
        .presentationDetents([.large])
    }
    private var isWaiting: Bool { if case .inLine = decks.place { true } else { false } }

    private func pick(_ track: Track) {
        sessions.sheet = nil
        Task { await sessions.pick(track) }
    }
    private func songs(_ wanted: String) -> [Track] {
        if wanted.isEmpty { return Array(library.lastPlayed(12)) }
        return Array(library.songs.lazy.filter { $0.title.localizedStandardContains(wanted) || $0.artist.localizedStandardContains(wanted) }.prefix(30))
    }
}

/// Everything that people did in the session (Android's ActivitySheet).
struct AllSheet: View {
    let room: RoomNow
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(verbatim: "Everything so far · \(sessions.log.lines.count)").stashFont(.title).accessibilityAddTraits(.isHeader).padding(.bottom, 8)
                ForEach(sessions.log.lines, content: line)
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 16)
        }
        .presentationDetents([.medium, .large])
    }

    private func line(_ line: RoomLog.Line) -> some View {
        let said = line.words(isPrivate: room.isPrivate), quiet = Color(palette.textSecondary)
        return HStack(spacing: 12) {
            PersonFace(id: line.member, name: line.name, side: 30)
            (Text(verbatim: line.name ?? "Someone").foregroundColor(RoomInk.of(line.member)) + Text(verbatim: " \(said.verb)").foregroundColor(quiet) + Text(verbatim: said.what.map { " \($0)" } ?? ""))
                .stashFont(.body).frame(maxWidth: .infinity, alignment: .leading)
            TimelineView(.periodic(from: .now, by: 15)) { _ in
                let minutes = sessions.minutes(since: line)
                Text(verbatim: minutes < 1 ? "now" : minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(String(format: "%02d", minutes % 60))").stashFont(.bodySmall).foregroundStyle(quiet)
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }
}

/// What a public session was (Android's SessionRecapSheet).
struct RecapSheet: View {
    let recap: SessionRecap
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: recap.title).stashFont(.title).accessibilityAddTraits(.isHeader)
                Text(verbatim: recap.under).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.top, 2)
                HStack(alignment: .top, spacing: 12) {
                    fact(recap.length, recap.wasHost ? "on the air" : "listened")
                    fact("\(recap.songs)", recap.songs == 1 ? "song" : "songs")
                    fact("\(recap.people)", recap.people == 1 ? "person came by" : "people came by")
                }
                .padding(.top, 16)
                if recap.wasHost {
                    HStack(alignment: .top, spacing: 12) {
                        fact("\(recap.peak)", "most at once")
                        fact("\(recap.requests)", recap.requests == 1 ? "request played" : "requests played")
                        fact("\(recap.regulars)", recap.regulars == 1 ? "regular" : "regulars")
                    }
                    .padding(.top, 12)
                    if let news = recap.news { Text(verbatim: news).stashFont(.bodyStrong).foregroundStyle(album.ink).padding(.top, 14) }
                    if let song = recap.mostKept { list("MOST SAVED", [song]) { "\($0.keeps) saved this" } }
                } else { list("YOUR PICKS THAT PLAYED", recap.picks) { $0.reactions > 0 ? "\($0.reactions) reacted" : nil } }
                list("CROWD FAVOURITES", recap.favorites) { _ in nil }
                if !recap.wasHost { list("SONGS YOU SAVED", recap.kept) { _ in nil } }
                // One that was looked at days later says nothing of the past.
                if !recap.wasHost, let next = recap.nextOn, next > Date() {
                    Text(verbatim: "Next on the air: \(next.formatted(.dateTime.weekday(.abbreviated).hour().minute()))").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.top, 14)
                }
                Button("Done") { dismiss() }.stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minHeight: 44).padding(.top, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.top, 28).padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.elevated).ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func fact(_ number: String, _ words: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: number).stashFont(.title).lineLimit(1).minimumScaleFactor(0.7)
            Text(words).stashFont(.label).foregroundStyle(Color(palette.textSecondary)).lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func list(_ title: LocalizedStringKey, _ songs: [SessionRecap.Song], detail: @escaping (SessionRecap.Song) -> String?) -> some View {
        if !songs.isEmpty {
            Text(title).font(.custom("Inter-SemiBold", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.textSecondary)).padding(.top, 16).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
            ForEach(Array(songs.enumerated()), id: \.offset) { _, song in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: song.title).stashFont(.body)
                        Text(verbatim: song.artist).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    if let words = detail(song) { Text(verbatim: words).stashFont(.label).foregroundStyle(album.ink).lineLimit(1) }
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
        }
    }
}
