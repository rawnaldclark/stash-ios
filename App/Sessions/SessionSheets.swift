import CoreImage.CIFilterBuiltins
import StashKit
import SwiftUI

/// What a session opens over the app, one at a time.
enum SessionSheet: String, Identifiable {
    case start, invite, add, guests, everyone, upNext, song, about
    var id: Self { self }
}

struct SessionSheets: View {
    let sheet: SessionSheet
    @Environment(Sessions.self) private var sessions
    @Environment(OnAir.self) private var onAir
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            if sheet == .start { StartSheet() } else if let room = sessions.now {
                switch sheet {
                case .start: EmptyView()
                case .invite: InviteSheet(room: room)
                case .add: AddSongSheet(room: room)
                case .guests: GuestSongsSheet(room: room)
                case .everyone: EveryoneSheet(room: room)
                case .upNext: RoomQueueSheet(room: room)
                case .song: SongCard()
                case .about: if let station = onAir.here { AboutStation(station: station) }
                }
            } else { Color.clear }
        }
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.elevated).ignoresSafeArea())
        .presentationDragIndicator(.visible)
    }
}

/// The wide button at a sheet's foot.
private struct SessionButton: View {
    let title: String
    var icon: String?
    var isStrong = true
    var isBusy = false
    let action: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        Button(action: action) { SessionButtonLabel(title: title, icon: icon, isStrong: isStrong, isBusy: isBusy) }.buttonStyle(Pressed()).disabled(isBusy)
    }
}
private struct SessionButtonLabel: View {
    let title: String
    var icon: String?
    var isStrong = true
    var isBusy = false
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        HStack(spacing: 8) {
            if isBusy { ProgressView().tint(album.onAccent) } else {
                if let icon { Image(systemName: icon).font(.system(size: 15, weight: .medium)) }
                Text(verbatim: title).font(.custom("Inter-SemiBold", size: 15, relativeTo: .body)).lineLimit(1)
            }
        }
        .foregroundStyle(isStrong ? album.onAccent : Color(palette.text))
        .frame(maxWidth: .infinity, minHeight: 52)
        .background(isStrong ? album.accent : .clear, in: Capsule())
        .overlay { if !isStrong { Capsule().strokeBorder(Color(palette.text).opacity(0.16)) } }
        .contentShape(Capsule())
    }
}

private struct SessionField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    var most = 40
    @Environment(\.palette) private var palette

    var body: some View {
        TextField(title, text: $text).stashFont(.body)
            .padding(.horizontal, 14).frame(minHeight: 52).background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(palette.glassBorderBright)) }
            .onChange(of: text) { if text.count > most { text = String(text.prefix(most)) } }
    }
}

/// "Start a session" (Android's StartSessionSheet): private or public, or someone else's by its code.
private struct StartSheet: View {
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var name = ""
    @State private var isCoding = UserDefaults.standard.string(forKey: "ask") == "code"
    @State private var code = ""
    @State private var isWrong = false
    @FocusState private var isTyping: Bool

    var body: some View {
        let isBusy = sessions.isConnecting
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Start a session").stashFont(.title).accessibilityAddTraits(.isHeader)
                Text("Everyone in it hears the same song at the same moment.").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.top, 4)
                VStack(spacing: 10) {
                    choice("Private", "Friends with your invite, up to 10 people.", "lock.fill", isPicked: true)
                    choice("Public", "Not available right now.", "dot.radiowaves.left.and.right", isPicked: false)
                }
                .padding(.top, 16)
                SessionField(title: "Show my name as", text: $name).textInputAutocapitalization(.words).autocorrectionDisabled().submitLabel(.done).disabled(isBusy).padding(.top, 14)
                if let trouble = sessions.trouble { Text(verbatim: trouble).stashFont(.body).foregroundStyle(Color(Palette.error)).padding(.top, 10) }
                SessionButton(title: "Start", isBusy: isBusy) {
                    sessions.name = name
                    sessions.start()
                }
                .padding(.top, 18)
                if isCoding { join.padding(.top, 16) } else {
                    Button("Join with a code") { (isCoding, isTyping) = (true, true) }.stashFont(.bodyStrong).foregroundStyle(album.ink).frame(maxWidth: .infinity, minHeight: 48).buttonStyle(Pressed()).padding(.top, 6)
                }
            }
            .disabled(isBusy)
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(isCoding ? 560 : 500), .large])
        .interactiveDismissDisabled(isBusy)
        .onAppear { name = sessions.name }
    }

    private func choice(_ title: LocalizedStringKey, _ body: LocalizedStringKey, _ icon: String, isPicked: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 24).opacity(isPicked ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).stashFont(.titleSmall).opacity(isPicked ? 1 : 0.55)
                Text(body).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            Spacer(minLength: 0)
            Image(systemName: isPicked ? "largecircle.fill.circle" : "circle").font(.system(size: 20)).foregroundStyle(isPicked ? album.accent : Color(palette.textTertiary))
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .glassCard()
        .overlay { if isPicked { RoundedRectangle(cornerRadius: 16).strokeBorder(album.accent, lineWidth: 2) } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }

    private var join: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                SessionField(title: "Session code, like R2YH-WS55", text: $code, most: 80)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled().submitLabel(.go).focused($isTyping).onSubmit(go)
                    .overlay { if isWrong { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(Palette.error)) } }
                    .onChange(of: code) { isWrong = false }
                Button(action: go) {
                    Text("Join").stashFont(.bodyStrong).padding(.horizontal, 22).frame(minHeight: 52).overlay { Capsule().strokeBorder(Color(palette.text).opacity(0.16)) }.contentShape(Capsule())
                }
                .buttonStyle(Pressed())
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if isWrong { Text("A code is 8 letters and numbers.").stashFont(.bodySmall).foregroundStyle(Color(Palette.error)) }
        }
    }
    private func go() {
        guard StashLinks.roomCode(code) != nil else { return isWrong = true }
        sessions.sheet = nil
        Task {
            // The page comes after the sheet is gone.
            try? await Task.sleep(for: .milliseconds(600))
            _ = sessions.open(code)
        }
    }
}

/// The invite (Android's InviteSheet): to scan, to read out, to copy or to send.
private struct InviteSheet: View {
    let room: RoomNow
    @Environment(OnAir.self) private var onAir
    @Environment(\.palette) private var palette
    @State private var isCopied = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Text("Invite").stashFont(.title).accessibilityAddTraits(.isHeader)
                Text(room.isPrivate ? "Anyone with this can join, up to 10 people." : "Anyone with this can tune in to \(station).").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.top, 4)
                if let picture = Self.picture(room.link) {
                    Image(decorative: picture, scale: 1).interpolation(.none).resizable().scaledToFit().padding(16).frame(width: 216, height: 216)
                        .background(.white, in: RoundedRectangle(cornerRadius: 20)).padding(.top, 20)
                        .accessibilityElement().accessibilityLabel("QR code with the invite link").accessibilityAddTraits(.isImage)
                }
                Text(verbatim: StashLinks.words(code: room.code)).font(.system(size: 24, weight: .semibold, design: .monospaced)).kerning(2).lineLimit(1).minimumScaleFactor(0.6).padding(.top, 16).textSelection(.enabled)
                    .accessibilityLabel(room.code.map(String.init).joined(separator: " "))
                Text("Scan it with a camera, or type the code in Stash.").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).padding(.top, 2)
                HStack(spacing: 10) {
                    SessionButton(title: isCopied ? "Link copied" : "Copy link", icon: isCopied ? "checkmark" : "doc.on.doc", isStrong: false) {
                        UIPasteboard.general.string = room.link
                        isCopied = true
                    }
                    ShareLink(item: room.isPrivate ? "Listen with me on Stash: \(room.link)" : "Tune in to \(station) on Stash: \(room.link)") { SessionButtonLabel(title: "Share", icon: "square.and.arrow.up") }.buttonStyle(Pressed())
                }
                .padding(.top, 20)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(500), .large])
    }

    private var station: String { onAir.here?.name ?? room.hostName ?? "this station" }

    static func picture(_ link: String) -> CGImage? {
        let code = CIFilter.qrCodeGenerator()
        (code.message, code.correctionLevel) = (Data(link.utf8), "M")
        guard let image = code.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
}

/// One of the room's songs, over a tile in its own colour until its picture is there.
private struct RoomSongRow<End: View>: View {
    let song: SharedSong
    var detail: String?
    var ink: Color?
    @ViewBuilder let end: End
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            RemoteCover(url: song.picture, corner: 8, size: 40).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: song.title).stashFont(.body)
                (Text(verbatim: song.artist) + Text(verbatim: detail.map { " · \($0)" } ?? "").foregroundStyle(ink ?? Color(palette.textSecondary))).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            end
        }
    }
}
private struct SmallButton: View {
    let title: LocalizedStringKey
    var isStrong = true
    let action: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        Button(action: action) {
            Text(title).font(.custom("Inter-SemiBold", size: 13, relativeTo: .body)).foregroundStyle(isStrong ? album.onAccent : Color(palette.text)).lineLimit(1)
                .padding(.horizontal, 14).frame(minHeight: 36).background(isStrong ? AnyShapeStyle(album.accent) : AnyShapeStyle(Color(palette.text).opacity(0.1)), in: Capsule())
                .padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
    }
}

/// The host's (Android's GuestSongsSheet): whether guests' songs go straight in, and what they suggested.
private struct GuestSongsSheet: View {
    let room: RoomNow
    @Environment(Sessions.self) private var sessions
    @Environment(Streams.self) private var streams
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        @Bindable var sessions = sessions
        let quiet = Color(palette.textSecondary)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Guests' songs").stashFont(.title).accessibilityAddTraits(.isHeader)
                if room.isHost, room.knowsAdds {
                    Toggle(isOn: $sessions.guestsAdd) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Let guests add songs").stashFont(.bodyStrong)
                            Text(sessions.guestsAdd ? "Their Play next and Add to queue go straight in" : "You approve each song first").stashFont(.bodySmall).foregroundStyle(quiet)
                        }
                    }
                    .tint(album.accent).padding(.horizontal, 14).padding(.vertical, 10).glassCard().padding(.top, 4)
                    if !streams.isOnline { Text("You're Offline: songs you haven't downloaded will be skipped").stashFont(.bodySmall).foregroundStyle(quiet).padding(.horizontal, 14) }
                }
                if room.suggestions.isEmpty {
                    Text(sessions.guestsAdd && room.knowsAdds ? "Songs your guests add show up in Up next." : "Nobody has suggested a song yet.").stashFont(.body).foregroundStyle(quiet).padding(.top, 4)
                }
                ForEach(room.suggestions) { wish in
                    VStack(alignment: .leading, spacing: 4) {
                        RoomSongRow(song: wish.song, detail: "from \(room.name(of: wish.from) ?? "Someone")", ink: RoomInk.of(wish.from)) { EmptyView() }
                        HStack(spacing: 8) {
                            SmallButton(title: "Play next") { sessions.session.answer(suggestion: wish.id, isTaken: true) }
                            SmallButton(title: "Dismiss", isStrong: false) { sessions.session.answer(suggestion: wish.id, isTaken: false) }
                        }
                        .padding(.leading, 52)
                    }
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
    }
}

/// A guest's own songs, and their library to add from (Android's RequestSheet).
private struct AddSongSheet: View {
    let room: RoomNow
    @Environment(Sessions.self) private var sessions
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var query = ""

    var body: some View {
        let quiet = Color(palette.textSecondary), wanted = query.trimmingCharacters(in: .whitespacesAndNewlines), ask = room.ask
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: ask.title).stashFont(.title).accessibilityAddTraits(.isHeader)
                    if let words = ask.line { Text(verbatim: words).stashFont(.body).foregroundStyle(quiet) }
                }
                if !room.mine.isEmpty {
                    HStack {
                        Text(verbatim: ask.own).font(.custom("Inter-SemiBold", size: 11, relativeTo: .caption2)).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if !ask.isDirect { Text(verbatim: "\(room.waitingCount) of \(RoomNow.mostWaiting) waiting").stashFont(.bodySmall) }
                    }
                    .foregroundStyle(quiet).padding(.top, 6)
                    ForEach(room.mine) { mine in
                        RoomSongRow(song: mine.song) {
                            Text(mine.place == nil ? "Waiting" : "Up next").font(.custom("Inter-SemiBold", size: 12, relativeTo: .caption)).foregroundStyle(mine.place == nil ? quiet : album.ink)
                            if let place = mine.place, room.queue.indices.contains(place) { SmallButton(title: "Take back", isStrong: false) { sessions.session.remove(room.queue[place], at: place) } } else if mine.place == nil, !room.isPrivate {
                                SmallButton(title: "Take back", isStrong: false) { sessions.session.takeBack(request: mine.id) }
                            }
                        }
                    }
                }
                if room.isFull {
                    Text(verbatim: ask.full).stashFont(.body).foregroundStyle(quiet).padding(.vertical, 6)
                } else {
                    SessionField(title: "Search your library", text: $query, most: 80).autocorrectionDisabled().submitLabel(.search).padding(.top, 6)
                    let found = songs(wanted)
                    if found.isEmpty, !wanted.isEmpty { Text(verbatim: ask.none).stashFont(.body).foregroundStyle(quiet) }
                    ForEach(found) { track in
                        HStack(spacing: 12) {
                            SongText(track: track, isCurrent: false)
                            SmallButton(title: LocalizedStringKey(ask.verb)) { sessions.session.add([track], isNext: false) }.accessibilityLabel("\(ask.verb) \(track.title)")
                        }
                    }
                }
                Text(verbatim: ask.foot).stashFont(.bodySmall).foregroundStyle(quiet).padding(.top, 4)
            }
            .padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 20)
        }
        .scrollDismissesKeyboard(.immediately)
        .presentationDetents([.large])
    }

    /// What was played last, until something is looked for.
    private func songs(_ wanted: String) -> [Track] {
        if wanted.isEmpty { return Array(library.lastPlayed(12)) }
        return Array(library.songs.lazy.filter { $0.title.localizedStandardContains(wanted) || $0.artist.localizedStandardContains(wanted) }.prefix(30))
    }
}

/// Everyone here, by name. In a private session the host can hand it to one of them.
private struct EveryoneSheet: View {
    let room: RoomNow
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    /// Whose row is open.
    @State private var opened: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(verbatim: room.members.count == 1 ? "1 person here" : "\(room.members.count) people here").stashFont(.title).accessibilityAddTraits(.isHeader).padding(.horizontal, 20).padding(.bottom, 8)
                ForEach(room.everyone) { member in
                    let canHost = room.isPrivate && room.isHost && member.id != room.me
                    VStack(alignment: .leading, spacing: 0) {
                        Button { if canHost { opened = opened == member.id ? nil : member.id } } label: { row(member) }.buttonStyle(.plain).allowsHitTesting(canHost)
                        if canHost, opened == member.id {
                            SmallButton(title: "Make host") {
                                sessions.session.makeHost(member.id)
                                opened = nil
                            }
                            .padding(.leading, 68).padding(.bottom, 8)
                        }
                    }
                }
            }
            .padding(.top, 24).padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.medium, .large])
    }

    private func row(_ member: RoomMember) -> some View {
        HStack(spacing: 12) {
            PersonFace(id: member.id, name: member.name, side: 36)
            Text(verbatim: member.id == room.me ? "You" : member.name.flatMap { $0.isEmpty ? nil : $0 } ?? "Someone").font(.custom("Inter-Regular", size: 16, relativeTo: .body)).lineLimit(1)
            Spacer(minLength: 0)
            // Among friends: who doesn't hear the song, and why.
            if room.isPrivate, let trouble = member.trouble { Text(verbatim: trouble).stashFont(.label).foregroundStyle(Color(Palette.warning)) }
            if member.id == room.host { Text("host").stashFont(.label).foregroundStyle(Color(palette.textSecondary)) }
        }
        .padding(.horizontal, 20).padding(.vertical, 8).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// What comes next, each with who added it. The host moves and removes them; a guest takes back their own.
private struct RoomQueueSheet: View {
    let room: RoomNow
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette

    var body: some View {
        let songs = Array(room.queue.enumerated())
        VStack(alignment: .leading, spacing: 0) {
            Text("Up next").stashFont(.title).accessibilityAddTraits(.isHeader).padding(.horizontal, 20).padding(.top, 24).padding(.bottom, 4)
            if songs.isEmpty { Text("Nothing queued yet").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(20) }
            List {
                ForEach(songs, id: \.offset) { place, song in
                    let isMine = song.by == room.me
                    RoomSongRow(song: song.song, detail: song.by.map { isMine ? "you" : room.name(of: $0) ?? "Someone" }, ink: song.by.map(RoomInk.of)) { EmptyView() }
                        .songRow()
                        .swipeActions { if room.isHost || isMine { Button("Remove", role: .destructive) { remove(song, at: place) } } }
                }
                .onMove(perform: room.isHost ? move : nil)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .presentationDetents([.medium, .large])
    }

    private func move(from: IndexSet, to: Int) {
        var queue = room.queue
        queue.move(fromOffsets: from, toOffset: to)
        sessions.session.setQueue(queue, number: room.queueNumber)
    }
    private func remove(_ song: RoomSong, at place: Int) {
        guard room.isHost else { return sessions.session.remove(song, at: place) }
        var queue = room.queue
        queue.remove(at: place)
        sessions.session.setQueue(queue, number: room.queueNumber)
    }
}

/// "Who is this?" (Android's SongCardSheet): the song that is on, to keep or to find more of.
private struct SongCard: View {
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Pages.self) private var pages
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let queued = player.current {
                let track = library.current(queued)
                HStack(spacing: 14) {
                    SongCover(track: track, side: 72, corner: 12)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: track.title).stashFont(.title).lineLimit(2).accessibilityAddTraits(.isHeader)
                        Text(verbatim: track.artist).font(.custom("Inter-Regular", size: 16, relativeTo: .body)).foregroundStyle(Color(palette.textSecondary)).lineLimit(1)
                        if !track.album.isEmpty, track.album.caseInsensitiveCompare(track.title) != .orderedSame { Text(verbatim: track.album).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).lineLimit(1) }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    row(track.isLiked ? "In your Liked Songs" : "Save to Liked Songs", track.isLiked ? "checkmark.circle.fill" : "plus.circle", isDone: track.isLiked) { library.toggleLike(track) }
                    if !PageSong(track.title, by: track.artist).act.isEmpty {
                        row("Go to artist", "person") {
                            sessions.sheet = nil
                            pages.view(.artist, of: track)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20).padding(.top, 28)
        .presentationDetents([.height(250)])
    }

    private func row(_ title: LocalizedStringKey, _ icon: String, isDone: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(title).font(.custom("Inter-Regular", size: 16, relativeTo: .body)) } icon: { Image(systemName: icon).foregroundStyle(isDone ? album.accent : Color(palette.text)) }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDone)
    }
}
