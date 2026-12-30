import StashKit
import SwiftUI

/// The colours of a session: each person's own, and those that are the same for all.
enum RoomInk {
    private static let people: [Color] = ([0xFFA78BFA, 0xFFF472B6, 0xFF22D3EE, 0xFFFBBF24, 0xFF34D399, 0xFFFB923C, 0xFF60A5FA, 0xFFA3E635] as [UInt32]).map { Color(ARGB($0)) }
    static func of(_ id: String) -> Color { people[RoomPerson.colour(id)] }
    static let letters = Color(ARGB(0xFF10101A)), crown = Color(ARGB(0xFFFBBF24)), live = Color(ARGB(0xFFEF4444))
    static func liveWords(_ ground: ThemeGround) -> Color { Color(ground == .light ? ARGB(0xFFB91C1C) : ARGB(0xFFF4A3A3)) }
}

/// One person: their colour and first letters, with a ring in the ground's colour, so that faces that overlap read apart.
struct PersonFace: View {
    let id: String
    let name: String?
    let side: CGFloat
    var ring = Color.clear

    var body: some View {
        Text(verbatim: RoomPerson.initials(name)).font(.custom("Inter-SemiBold", fixedSize: side * 0.36)).foregroundStyle(RoomInk.letters)
            .lineLimit(1)
            .frame(width: side - 4, height: side - 4)
            .background(RoomInk.of(id), in: Circle())
            .padding(2)
            .background(ring, in: Circle())
            .accessibilityHidden(true)
    }
}

/// The player's top row in a session (Android's SessionTopBar): whose it is, what the room is doing, and the session's menu.
struct SessionBar<Songs: View>: View {
    let room: RoomNow
    let isReading: Bool
    /// Full art is out; nil for a song without a cover.
    let fullArt: Bool?
    let down: () -> Void
    let toggleArt: () -> Void
    @ViewBuilder let songs: Songs
    @Environment(Sessions.self) private var sessions
    @Environment(OnAir.self) private var onAir
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.ground) private var ground

    var body: some View {
        HStack(spacing: 0) {
            IconButton("chevron.down", isReading ? "Back to the cover" : "Collapse", size: 18, action: down)
            VStack(spacing: 1) {
                Text(verbatim: room.title).stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                line.accessibilityElement(children: .combine)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            Menu { menu } label: {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 18, weight: .medium)).frame(width: 48, height: 48).contentShape(Rectangle())
            }
            .accessibilityLabel("More")
        }
    }

    private var line: some View {
        let notice = room.notice(isPlaying: player.isPlaying), isOnAir = notice?.isOffAir != true, listeners = room.air?.listeners ?? 0
        let detail = notice.map(room.words) ?? (room.isPrivate ? room.countWords : listeners > 0 ? "\(listeners) listening" : "nobody yet")
        return HStack(spacing: 5) {
            if room.isPrivate { Image(systemName: "lock.fill").font(.system(size: 9)).foregroundStyle(Color(palette.text).opacity(0.66)).accessibilityHidden(true) } else {
                Circle().fill(isOnAir ? RoomInk.live : Color(palette.text).opacity(0.66)).frame(width: 7, height: 7)
            }
            if isOnAir { Text(room.isPrivate ? "PRIVATE" : "LIVE").font(.custom("Inter-SemiBold", size: 11, relativeTo: .caption2)).kerning(0.6).foregroundStyle(room.isPrivate ? Color(palette.text) : RoomInk.liveWords(ground)) }
            Text(verbatim: isOnAir ? "· \(detail)" : detail).font(.custom("Inter-Medium", size: 11, relativeTo: .caption2)).foregroundStyle(Color(palette.text).opacity(0.66))
        }
    }

    /// Leaving and ending stand last, where a thumb that slips from Invite doesn't reach them.
    @ViewBuilder private var menu: some View {
        Button("Invite", systemImage: "person.badge.plus") { sessions.sheet = .invite }
        if !room.isPrivate, let station = onAir.here {
            if !station.isMine { Button(station.isFollowed ? "Unfollow" : "Follow", systemImage: station.isFollowed ? "checkmark" : "plus") { onAir.follow(station) } }
            Button("About this station", systemImage: "info.circle") { sessions.sheet = .about }
        }
        if room.song != nil, player.current != nil { Menu("Song options", systemImage: "music.note") { songs } }
        if let fullArt { Button(fullArt ? "Standard art" : "Full art", systemImage: fullArt ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", action: toggleArt) }
        Divider()
        let hasOthers = room.isPrivate && room.members.count > 1
        if !room.isHost || hasOthers { Button("Leave", systemImage: "rectangle.portrait.and.arrow.right") { sessions.leave() } }
        if room.isHost { Button(hasOthers ? "End for everyone" : "End session", systemImage: "xmark.circle", role: .destructive) { sessions.end() } }
    }
}

/// "Lee's pick", in Lee's colour, under the song's title.
struct WhoseSong: View {
    let member: String
    let name: String?
    let words: String

    var body: some View {
        HStack(spacing: 6) {
            PersonFace(id: member, name: name, side: 22)
            Text(verbatim: words).font(.custom("Inter-SemiBold", size: 12, relativeTo: .caption)).foregroundStyle(RoomInk.of(member))
        }
        .padding(.leading, 1).padding(.trailing, 9)
        .background(RoomInk.of(member).opacity(0.14), in: Capsule())
    }
}

/// Between the song's two times: LIVE for whoever is with the room, BACK TO LIVE for a guest who paused here.
struct LivePill: View {
    let isLive: Bool
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        let words = Text(isLive ? "LIVE" : "BACK TO LIVE").font(.custom("Inter-SemiBold", size: 10.5, relativeTo: .caption2)).kerning(0.6).foregroundStyle(Color(palette.text))
        if isLive {
            HStack(spacing: 5) { Circle().fill(album.accent).frame(width: 6, height: 6); words }
                .padding(.horizontal, 10).padding(.vertical, 2).background(album.accent.opacity(0.18), in: Capsule())
        } else {
            Button { sessions.session.rejoin() } label: {
                HStack(spacing: 4) { Image(systemName: "arrow.clockwise").font(.system(size: 9, weight: .semibold)); words }
                    .padding(.horizontal, 10).padding(.vertical, 2).overlay { Capsule().strokeBorder(album.accent) }
                    .padding(.vertical, 8).contentShape(Rectangle()).padding(.vertical, -8)
            }
            .buttonStyle(Pressed())
            .accessibilityHint("Rejoins the room")
        }
    }
}

/// A guest's controls, where the host has the player's: their own pause, and the button that adds a song. Skipping and seeking are the host's.
struct GuestControls: View {
    let room: RoomNow
    @Environment(Sessions.self) private var sessions
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 10) {
            Button { player.toggle() } label: {
                ZStack { if player.isBuffering { ProgressView().tint(Color(palette.text)) } else { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 20)) } }
                    .frame(width: 52, height: 52).overlay { Circle().strokeBorder(Color(palette.text).opacity(0.35)) }.contentShape(Circle())
            }
            .buttonStyle(Pressed())
            .accessibilityLabel(player.isPlaying ? "Pause on this phone" : "Play")
            Button {
                switch room.way {
                case .ask: sessions.sheet = .add
                case .requests: sessions.sheet = .requests
                case .joinDecks, .pick: sessions.sheet = .deck
                }
            } label: {
                HStack(spacing: 8) {
                    if room.way != .requests { Image(systemName: "plus").font(.system(size: 15, weight: .semibold)) }
                    Text(verbatim: room.wayWords).stashFont(.titleSmall).lineLimit(1).minimumScaleFactor(0.8)
                }
                .foregroundStyle(Color(palette.background)).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 52).background(Color(palette.text), in: Capsule())
            }
            .buttonStyle(Pressed())
            // The host's phone does it.
            if room.role == .cohost {
                Button { sessions.session.next() } label: { Image(systemName: "forward.end.fill").font(.system(size: 18)).frame(width: 52, height: 52).overlay { Circle().strokeBorder(Color(palette.text).opacity(0.35)) }.contentShape(Circle()) }
                    .buttonStyle(Pressed()).accessibilityLabel("Skip this song")
            }
        }
        .frame(height: 64)
    }
}

/// The session over the player (Android's SessionLayer): the faces that rise over the cover, and the room as a panel at the foot that can be pulled up.
struct SessionLayer: View {
    /// What the closed room takes of the player's foot. A short screen, or large letters, get the smaller one.
    static func peek(height: CGFloat, size: DynamicTypeSize) -> CGFloat { isCompact(height, size) ? 76 : 136 }
    static func isCompact(_ height: CGFloat, _ size: DynamicTypeSize) -> Bool { height < 640 || size > .xxLarge }

    let room: RoomNow
    let peek: CGFloat
    /// The cover, in the player's own space; none while the words are read.
    let cover: CGRect?
    let close: () -> Void
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How far the finger pulls the room up now.
    @State private var pull: CGFloat = 0

    var body: some View {
        GeometryReader { g in
            let height = g.size.height, ceiling = height - 64, open = max(peek + 1, min(max(height * 0.71, min(ceiling, 440)), ceiling)), travel = open - peek
            let up = min(1, max(0, (sessions.isUp ? 1 : 0) + pull / travel)), top = height - peek - travel * up
            ZStack(alignment: .top) {
                Color.black.opacity(0.35 * up).ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { move(up: false) }
                    .gesture(drag(travel))
                    .allowsHitTesting(sessions.isUp)
                    .accessibilityHidden(!sessions.isUp)
                    .accessibilityLabel("Lower the room").accessibilityAddTraits(.isButton)
                ForEach(sessions.rising) { Riser(one: $0, area: cover ?? CGRect(x: 0, y: 0, width: g.size.width, height: height), hasCover: cover != nil, floor: top) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    RoomPeek(room: room, isUp: sessions.isUp, isCompact: peek < 136) { move(up: !sessions.isUp) }
                    if up > 0 { ScrollView { RoomBody(room: room).padding(.horizontal, 20).padding(.bottom, 20) }.scrollBounceBehavior(.basedOnSize) }
                    Spacer(minLength: 0)
                }
                .frame(height: open)
                .background {
                    let shape = UnevenRoundedRectangle(topLeadingRadius: 24, topTrailingRadius: 24)
                    shape.fill(Color(palette.elevated)).overlay { shape.strokeBorder(Color(palette.glassBorderBright)) }.padding(.horizontal, -1).padding(.bottom, -80)
                }
                .contentShape(Rectangle())
                .gesture(drag(travel))
                .offset(y: top)
            }
        }
        .accessibilityAction(.escape) { if sessions.isUp { move(up: false) } else { close() } }
    }

    private func move(up: Bool) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.35, bounce: 0)) { (sessions.isUp, pull) = (up, 0) }
    }
    private func drag(_ travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(NowPlaying.space))
            // The closed room is only pulled up; the way down is the player's own.
            .onChanged { pull = sessions.isUp ? min(0, -$0.translation.height) : max(0, -$0.translation.height) }
            .onEnded { end in
                let predicted = -end.predictedEndTranslation.height
                if !sessions.isUp, predicted < -240 { return close() }
                move(up: sessions.isUp ? predicted > -travel / 2 : predicted > travel / 2)
            }
    }
}

/// A face on its way up over the cover, in its sender's ring.
private struct Riser: View {
    let one: Sessions.Rising
    let area: CGRect
    let hasCover: Bool
    let floor: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBorn = false
    @State private var isAway = false
    @State private var isGone = false
    @State private var frame = 0

    var body: some View {
        let frames = RoomFace.frames(one.face) ?? [], isBig = frames.count > 1, moves = isBig && !reduceMotion
        // Never past the cover's own top edge: over that is the bar.
        let bottom = min(area.maxY, floor) - 20, rise = max(0, min(230, hasCover ? min(area.height * 0.6, bottom - 34 - area.minY) : 230)), lane = roomLane(one.id), width = max(0, area.width - 32)
        Text(verbatim: frames.isEmpty ? "" : moves ? frames[frame % frames.count] : frames[frames.count - 1])
            .font(.system(size: 13)).foregroundStyle(Color(ARGB(0xFFE8E8F0))).lineLimit(1).fixedSize()
            .padding(.horizontal, 10).frame(minHeight: 30)
            .background(Color(ARGB(0xE60B0B12)), in: Capsule())
            .overlay { Capsule().strokeBorder(RoomInk.of(one.from), lineWidth: 2) }
            .scaleEffect((isBorn ? 1 : 0.6) * (isBig ? 1.3 : 1))
            .rotationEffect(.degrees(moves ? (frame % 2 == 0 ? -4 : 4) : 0))
            .visualEffect { [width, lane] face, itself in face.offset(x: lane * max(0, width - itself.size.width)) }
            .offset(y: isAway && !reduceMotion ? -rise : 0)
            .opacity(isBorn ? 1 : 0)
            .opacity(isGone ? 0 : 1)
            .frame(width: width, height: 30, alignment: .leading)
            .offset(x: area.minX + 16, y: bottom - 30)
            .onAppear {
                let length = reduceMotion ? 1.2 : 2.6
                withAnimation(.easeOut(duration: length * 0.12)) { isBorn = true }
                withAnimation(.timingCurve(0, 0, 0.2, 1, duration: length)) { isAway = true }
                withAnimation(.linear(duration: length * 0.88).delay(length * 0.12)) { isGone = true }
            }
            .task {
                guard moves else { return }
                for _ in 0..<6 {
                    try? await Task.sleep(for: .milliseconds(430))
                    withAnimation(.easeInOut(duration: 0.2)) { frame += 1 }
                }
            }
    }
}

/// The room's head, which is all of it while it is closed: who is there beside the newest thing that happened, and the faces to send.
private struct RoomPeek: View {
    let room: RoomNow
    let isUp: Bool
    let isCompact: Bool
    let toggle: () -> Void
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let waiting = room.toAnswer.count
        VStack(spacing: 0) {
            Button(action: toggle) {
                VStack(spacing: 0) {
                    Capsule().fill(Color(palette.text).opacity(0.28)).frame(width: 36, height: 4).frame(height: 20)
                    HStack(spacing: 0) {
                        faces
                        // It is there for a minute.
                        TimelineView(.periodic(from: .now, by: 15)) { _ in
                            let newest = sessions.newest?.words(me: room.me)
                            Text(verbatim: newest ?? room.crowdWords).stashFont(.body).foregroundStyle(Color(newest == nil ? palette.textSecondary : palette.text)).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if waiting > 0 {
                            Text(verbatim: "\(waiting)").font(.custom("Inter-SemiBold", size: 12, relativeTo: .caption)).foregroundStyle(RoomInk.letters)
                                .padding(.horizontal, 8).padding(.vertical, 2).background(RoomInk.of("requests"), in: Capsule()).padding(.leading, 8)
                                .accessibilityLabel(room.toAnswerWords ?? "")
                        }
                        HStack(spacing: 2) {
                            if size <= .xxLarge { Text(isUp ? "Close" : "Room").font(.custom("Inter-SemiBold", size: 12, relativeTo: .caption)) }
                            Image(systemName: isUp ? "chevron.down" : "chevron.up").font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(Color(palette.textSecondary)).padding(.leading, 8).accessibilityHidden(true)
                    }
                    .frame(height: 48)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityValue(isUp ? "Open" : "Closed")
            .accessibilityHint(isUp ? "Lowers the room" : "Pulls up the room")
            .accessibilityAddTraits(.isButton)
            .padding(.horizontal, 20)
            if !isCompact || isUp { FaceStrip(room: room, isUp: isUp, more: toggle).padding(.top, 8).padding(.bottom, 12) } else { Color.clear.frame(height: 8) }
        }
    }

    private var faces: some View {
        let host = room.members.first { $0.id == room.host }, others = room.others.prefix(size > .xxLarge ? 1 : 2), ground = Color(palette.elevated)
        return HStack(spacing: 0) {
            if let host { PersonFace(id: host.id, name: host.name, side: 30, ring: ground).padding(1).overlay { Circle().strokeBorder(RoomInk.crown, lineWidth: 2).padding(-2) }.padding(2) }
            ForEach(others) { PersonFace(id: $0.id, name: $0.name, side: 30, ring: ground).padding(.leading, -6) }
        }
        .padding(.trailing, 10)
    }
}

/// The faces to send: closed the quick ones and a button for the rest, open all of them, each over its name.
private struct FaceStrip: View {
    let room: RoomNow
    let isUp: Bool
    let more: () -> Void
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    @State private var sent = 0

    var body: some View {
        let all = RoomFace.all(for: room)
        Group {
            if isUp {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(all.filter { !RoomFace.isBig($0) }, id: \.self) { pill($0, isNamed: true).frame(minWidth: 64) }
                        let big = all.filter(RoomFace.isBig)
                        if !big.isEmpty { Color(palette.text).opacity(0.14).frame(width: 1, height: 24) }
                        ForEach(big, id: \.self) { pill($0, isNamed: true) }
                    }
                    .padding(.horizontal, 20)
                }
            } else {
                HStack(spacing: 8) {
                    ForEach(all.prefix(4), id: \.self) { pill($0, isNamed: false).frame(maxWidth: .infinity) }
                    Button(action: more) {
                        Image(systemName: "face.smiling").font(.system(size: 18)).frame(width: 48, height: 48).overlay { Circle().strokeBorder(Color(palette.text).opacity(0.18)) }.contentShape(Circle())
                    }
                    .buttonStyle(Pressed())
                    .accessibilityLabel("All reactions")
                }
                .padding(.horizontal, 20)
            }
        }
        .frame(height: 48)
        .sensoryFeedback(.selection, trigger: sent)
    }

    private func pill(_ id: String, isNamed: Bool) -> some View {
        Button {
            sent += 1
            sessions.session.react(id)
        } label: {
            VStack(spacing: 0) {
                Text(verbatim: RoomFace.text(id) ?? "").font(.system(size: 14, weight: .medium)).minimumScaleFactor(0.6)
                if isNamed, let name = RoomFace.name(id) { Text(verbatim: name).font(.custom("Inter-Medium", fixedSize: 10)).foregroundStyle(Color(palette.textSecondary)) }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(maxWidth: isNamed ? nil : .infinity, minHeight: 48)
            .background(Color(palette.text).opacity(0.08), in: RoundedRectangle(cornerRadius: isNamed ? 12 : 24))
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel(RoomFace.isBig(id) ? "\(RoomFace.spoken(id)), plays big on everyone's screen" : RoomFace.spoken(id))
    }
}

/// The open room, from the top: what one should know now, what happened, something to say, Up next, the guests' songs, who is there, and the invite.
private struct RoomBody: View {
    let room: RoomNow
    @Environment(Sessions.self) private var sessions
    @Environment(OnAir.self) private var onAir
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var said = 0

    var body: some View {
        let quiet = Color(palette.textSecondary), isAlone = room.members.count <= 1
        VStack(alignment: .leading, spacing: 0) {
            if let words = room.notice(isPlaying: player.isPlaying).flatMap(room.longWords) {
                Label { Text(verbatim: words).stashFont(.body) } icon: { Image(systemName: "info.circle").foregroundStyle(quiet) }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 10).glassCard().padding(.top, 4)
            }
            if room.isPrivate, isAlone { InviteCard(code: room.code) { sessions.sheet = .invite }.padding(.top, 10) }
            label("IN THE ROOM")
            if sessions.feed.lines.isEmpty { Text("Quiet so far. Send a face or say hi.").stashFont(.body).foregroundStyle(quiet).padding(.vertical, 6) } else {
                TimelineView(.periodic(from: .now, by: 15)) { _ in VStack(spacing: 0) { ForEach(sessions.feed.lines, content: line) } }
            }
            // A face is gone after seconds and the lines above are few.
            if room.isHost, !sessions.log.lines.isEmpty {
                Button { sessions.sheet = .all } label: { Text(verbatim: "See all \(sessions.log.lines.count)").stashFont(.bodyStrong).frame(minHeight: 48).contentShape(Rectangle()) }.buttonStyle(Pressed())
            }
            if !room.isPrivate || room.isLively {
                label("SAY SOMETHING")
                Flow {
                    ForEach(Room.phrases, id: \.self) { id in
                        Button {
                            said += 1
                            sessions.session.say(phrase: id)
                            // It also answers the one who asked.
                            if id == "who", room.song != nil { sessions.sheet = .song }
                        } label: {
                            Text(verbatim: RoomFace.phrase(id) ?? "").font(.custom("Inter-SemiBold", size: 14, relativeTo: .body)).padding(.horizontal, 14).frame(minHeight: 40).background(Color(palette.text).opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(Pressed())
                    }
                }
                .sensoryFeedback(.selection, trigger: said)
            }
            if let crowd = room.crowd, crowd.song == room.number, crowd.isFavorite || crowd.keeps > 0 { said(of: crowd).padding(.top, 14) }
            upNext.padding(.top, 14)
            if !room.isPrivate, !room.isHost, let words = room.ask.line { Text(verbatim: words).stashFont(.bodySmall).foregroundStyle(quiet).padding(.top, 6).padding(.leading, 2) }
            if let words = room.guestSongs { Text(verbatim: words).stashFont(.bodySmall).foregroundStyle(quiet).padding(.top, 6).padding(.leading, 2) }
            if room.isPrivate ? room.isHost : room.role == .host || room.role == .cohost { guests.padding(.top, 4) }
            if let decks = room.decksLook { DecksCard(decks: decks).padding(.top, 10) }
            CrowdBand(room: room) { sessions.sheet = .everyone }.padding(.top, 10)
            if room.isPrivate, !isAlone { InviteCard(code: room.code) { sessions.sheet = .invite }.padding(.top, 10) }
            if !room.isPrivate, let station = onAir.here { RoomStation(station: station) { sessions.sheet = .about }.padding(.top, 10) }
        }
        .foregroundStyle(Color(palette.text))
    }

    /// What the room makes of the song.
    private func said(of crowd: RoomCrowd) -> some View {
        HStack(spacing: 8) {
            if crowd.isFavorite {
                Label("Crowd favourite", systemImage: "star.fill").font(.custom("Inter-SemiBold", size: 12, relativeTo: .caption)).foregroundStyle(album.accent).padding(.horizontal, 10).padding(.vertical, 4)
                    .overlay { Capsule().strokeBorder(album.accent.opacity(0.5)) }
            }
            if crowd.keeps > 0 { Text(verbatim: "\(crowd.keeps) saved this").stashFont(.label).foregroundStyle(Color(palette.textSecondary)) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ words: LocalizedStringKey) -> some View {
        Text(words).font(.custom("Inter-SemiBold", size: 11, relativeTo: .caption2)).kerning(1.2).foregroundStyle(Color(palette.textSecondary)).padding(.top, 14).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
    }

    private func line(_ line: RoomFeed.Line) -> some View {
        let minutes = sessions.minutes(since: line)
        return HStack(spacing: 10) {
            // What several people said is the room's.
            if let member = line.member, !line.isEveryones { PersonFace(id: member, name: line.name, side: 26) } else {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 11)).foregroundStyle(Color(palette.textSecondary)).frame(width: 26, height: 26).background(Color(palette.text).opacity(0.08), in: Circle())
            }
            Text(verbatim: line.words(me: room.me)).stashFont(.body).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: minutes < 1 ? "now" : minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(String(format: "%02d", minutes % 60))").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
        }
        .frame(minHeight: 34)
        .accessibilityElement(children: .combine)
    }

    private var upNext: some View {
        let next = room.queue.first
        return Button { sessions.sheet = .upNext } label: {
            HStack(spacing: 10) {
                RemoteCover(url: next?.song.picture, corner: 8, size: 38).frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text("UP NEXT").font(.custom("Inter-SemiBold", size: 10, relativeTo: .caption2)).kerning(1.2).foregroundStyle(Color(palette.textSecondary))
                    Text(verbatim: next.map { "\($0.song.title) · \($0.song.artist)" } ?? "Nothing queued yet").stashFont(.bodyStrong).foregroundStyle(Color(next == nil ? palette.textSecondary : palette.text)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if next != nil { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(palette.textSecondary)) }
            }
            .padding(.horizontal, 10).padding(.vertical, 8).glassCard().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(next == nil)
    }

    private var guests: some View {
        let words = room.toAnswerWords
        return Button { sessions.sheet = room.isPrivate ? .guests : .requests } label: {
            HStack(spacing: 10) {
                let quiet = room.isPrivate ? (room.guestsAdd ? "Guests' songs go straight in" : "You approve guests' songs first") : room.air?.takesAll == true ? "Requests play automatically" : "No requests waiting"
                Text(verbatim: words ?? quiet).font(words != nil ? StashFont.bodyStrong.font : StashFont.body.font).foregroundStyle(Color(words != nil ? palette.text : palette.textSecondary))
                Spacer(minLength: 0)
                if !room.isPrivate {
                    TimelineView(.periodic(from: .now, by: 10)) { _ in
                        let energy = sessions.energy
                        if energy > 0 { Text(verbatim: energy == 1 ? "1 reaction this minute" : "\(energy) reactions this minute").stashFont(.label).foregroundStyle(Color(palette.textSecondary)).lineLimit(1) }
                    }
                }
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(palette.textSecondary))
            }
            .padding(.horizontal, 10).frame(minHeight: 48).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Who is there: the host under the crown, then the others as they came. A tap shows them all.
private struct CrowdBand: View {
    private static let fits = 5
    let room: RoomNow
    let open: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        let host = room.members.first { $0.id == room.host }, others = room.others, rest = others.count - Self.fits, ground = Color(palette.elevated)
        Button(action: open) {
            HStack(spacing: 12) {
                if let host {
                    VStack(spacing: 3) {
                        PersonFace(id: host.id, name: host.name, side: 38, ring: ground).padding(1).overlay { Circle().strokeBorder(RoomInk.crown, lineWidth: 2).padding(-2) }.padding(2)
                            .overlay(alignment: .top) { Image(systemName: "crown.fill").font(.system(size: 10)).foregroundStyle(RoomInk.crown).offset(y: -8) }
                        Text("host").font(.custom("Inter-Medium", size: 10, relativeTo: .caption2)).foregroundStyle(Color(palette.textSecondary))
                    }
                    .padding(.top, 6)
                    Color(palette.text).opacity(0.1).frame(width: 1, height: 38)
                }
                VStack(alignment: .leading, spacing: 6) {
                    if !others.isEmpty {
                        HStack(spacing: -6) {
                            ForEach(others.prefix(Self.fits)) { PersonFace(id: $0.id, name: $0.name, side: 32, ring: ground) }
                            if rest > 0 { Text(verbatim: "+\(rest)").font(.custom("Inter-SemiBold", fixedSize: 11)).frame(width: 28, height: 28).background(Color(palette.text).opacity(0.14), in: Circle()).padding(2).background(ground, in: Circle()) }
                        }
                    }
                    Text(verbatim: room.crowdWords).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10).glassCard().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(room.crowdWords)
        .accessibilityHint("Everyone here")
        .accessibilityAddTraits(.isButton)
    }
}

/// "Invite friends", with the code.
struct InviteCard: View {
    let code: String
    let open: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Invite friends").stashFont(.bodyStrong)
                    Text(verbatim: StashLinks.words(code: code)).font(.system(size: 16, design: .monospaced)).kerning(1).foregroundStyle(Color(palette.textSecondary)).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "qrcode").font(.system(size: 26))
            }
            .padding(.horizontal, 14).padding(.vertical, 10).frame(minHeight: 60).glassCard().contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Invite friends. The code is \(code.map(String.init).joined(separator: " ")).")
        .accessibilityAddTraits(.isButton)
    }
}

/// The session on the mini player: who is there, and a dot while a suggestion waits for the host.
struct MiniFaces: View {
    let room: RoomNow
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        HStack(spacing: -6) { ForEach(room.everyone.prefix(3)) { PersonFace(id: $0.id, name: $0.name, side: 24, ring: Color(palette.surface)) } }
            .overlay(alignment: .topTrailing) {
                if room.isHost, !room.suggestions.isEmpty { Circle().fill(album.accent).frame(width: 9, height: 9).overlay { Circle().strokeBorder(Color(palette.surface), lineWidth: 1.5) } }
            }
            .padding(.trailing, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(room.listeningWords)
    }
}
