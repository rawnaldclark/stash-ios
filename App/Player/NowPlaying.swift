import StashKit
import SwiftUI

/// Android's NowPlayingScreen, with its spacing (NpSpacing.kt). Pulling down closes it.
struct NowPlaying: View {
    let close: () -> Void
    let openQueue: () -> Void
    @State private var art = FullArtState()
    nonisolated static let space = "player"

    var body: some View { PlayerFace(close: close, openQueue: openQueue, art: art).modifier(FullArtTheme(isOn: art.isDark)) }
}

private struct PlayerFace: View {
    let close: () -> Void
    let openQueue: () -> Void
    let art: FullArtState
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(LyricsModel.self) private var lyrics
    @Environment(SyncModel.self) private var sync
    @Environment(Downloads.self) private var downloads
    @Environment(Stations.self) private var stations
    @Environment(Pages.self) private var pages
    @Environment(CommunityModel.self) private var community
    @Environment(HomeLayout.self) private var layout
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var scale
    @Environment(FullArtChoice.self) private var fullArt
    @Environment(AlbumPages.self) private var albumPages
    @Environment(PlayerButtons.self) private var buttons
    @Environment(Streams.self) private var streams
    @Environment(Tuner.self) private var tuner
    @Environment(BetterMatch.self) private var match
    @Environment(Sessions.self) private var sessions
    @Environment(\.dynamicTypeSize) private var size
    /// Where the square cover is: Full art grows from there, and back into it.
    @State private var square = CGRect.zero
    @State private var pull: CGFloat = 0
    /// The square cover, under a finger.
    @State private var hand = CoverInHand()
    /// The words stand where the cover was.
    @State private var isReading = PlayerFace.opensReading
    /// `-ask speed`: for the screenshots.
    @State private var isSettingSpeed = UserDefaults.standard.string(forKey: "ask") == "speed"
    @State private var isShapingSound = UserDefaults.standard.string(forKey: "ask") == "sound"
    @State private var isChoosingQuality = UserDefaults.standard.string(forKey: "ask") == "quality"
    @State private var isMatching = UserDefaults.standard.string(forKey: "ask") == "match"
    /// The song that is on is a download, so it can be the wrong one.
    @State private var isDownload = false
    @State private var asksWhatIsWrong = false
    @State private var isPinning = UserDefaults.standard.string(forKey: "ask") == "buttons"
    /// The top bar's: how many buttons it has room for.
    @State private var width: CGFloat = 360
    @State private var height: CGFloat = 760

    var body: some View {
        let room = sessions.now
        Group { if let queued = player.current { face(queued, room) } else if let room { empty(room) } }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            // The room stands at the player's foot, and is drawn over all of it.
            .overlay { if let room { SessionLayer(room: room, peek: peek, cover: isReading || player.current == nil ? nil : square, close: close) } }
            .coordinateSpace(.named(NowPlaying.space))
            .contentShape(Rectangle())
            .offset(y: pull)
            .gesture(pullDown)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { if sessions.isUp { sessions.isUp = false } else if isReading { read(false) } else { close() } }
            .alert("Leave the session?", isPresented: asks(.leave), presenting: room) { _ in
                Button("Leave") { sessions.session.leave() }
                Button("Cancel", role: .cancel) {}
            } message: { Text(verbatim: "It carries on without you, and \($0.nextHost) hosts it next. Your own queue comes back as you left it.") }
            .alert("End the session for everyone?", isPresented: asks(.end), presenting: room) {
                Button("End now", role: .destructive) { sessions.session.end() }
                if let air = $0.air, $0.song != nil { Button(air.isLastSong ? "Don't end after this song" : "End after this song") { sessions.session.setLastSong(!air.isLastSong) } }
                Button("Cancel", role: .cancel) {}
            } message: { room in
                let others = room.air?.listeners ?? room.members.count - 1
                Text(verbatim: (others < 1 ? (room.isPrivate ? "Nobody else is here." : "Your station goes off the air.") : others == 1 ? "1 person is listening." : "\(others) people are listening.") + " Your own queue comes back as you left it.")
            }
    }
    private func asks(_ what: Sessions.Ask) -> Binding<Bool> { Binding { sessions.asks == what } set: { if !$0, sessions.asks == what { sessions.asks = nil } } }
    private var peek: CGFloat { SessionLayer.peek(height: height, size: size) }

    /// A room that hasn't played a song yet.
    private func empty(_ room: RoomNow) -> some View {
        VStack(spacing: 0) {
            SessionBar(room: room, isReading: false, fullArt: nil, down: close, toggleArt: {}) { EmptyView() }.padding(.horizontal, 8)
            Spacer()
            Image(systemName: "music.note").font(.system(size: 44)).foregroundStyle(Color(palette.textSecondary)).frame(width: 180, height: 180).glassCard().accessibilityHidden(true)
            Text(verbatim: room.longWords(.nothingPlays) ?? "").stashFont(.titleSmall).multilineTextAlignment(.center).padding(.top, 20).padding(.horizontal, 32)
            Spacer()
            Color.clear.frame(height: peek)
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(Color(palette.text))
        .background { Ambient().ignoresSafeArea() }
    }

    private func face(_ queued: Track, _ room: RoomNow?) -> some View {
            let track = library.current(queued), now = now(track), bar = PlayerBar(buttons.pins, now, width: width, others: track.art == nil ? 0 : 1)
            let isComing = !bar.buttons.contains(.download) && downloads.isFetching(track)
            return VStack(spacing: 0) {
                if let room {
                    SessionBar(room: room, isReading: isReading, fullArt: track.art == nil ? nil : fullArt.isOn, down: { isReading ? read(false) : close() }, toggleArt: { fullArt.isOn.toggle() }) { songRows(track, PlayerBar([], now, width: width).menu) }
                        .padding(.horizontal, 8)
                } else {
                HStack(spacing: 0) {
                    IconButton("chevron.down", isReading ? "Back to the cover" : "Close", size: 18) { isReading ? read(false) : close() }.frame(width: bar.slot)
                    Spacer(minLength: 0)
                    ForEach(bar.buttons) { PlayerActionButton(action: $0, track: track, isReading: isReading) { act($0, on: track) }.frame(width: bar.slot) }
                    if track.art != nil {
                        let isOn = fullArt.isOn
                        IconButton(isOn ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", isOn ? "Standard art" : "Full art", size: 16) { fullArt.isOn = !isOn }.frame(width: bar.slot)
                    }
                    Menu { menu(track, bar.menu) } label: {
                        // A download that no button of its own shows.
                        Group { if isComing { ProgressView().controlSize(.small) } else { Image(systemName: "ellipsis").rotationEffect(.degrees(90)).font(.system(size: 18, weight: .medium)) } }
                            .frame(width: 48, height: 48).contentShape(Rectangle())
                    }
                    .accessibilityLabel(isComing ? "More options, downloading" : "More options")
                    .frame(width: bar.slot)
                    if bar.hasQueue { PlayerActionButton(action: .queue, track: track, isReading: isReading) { act($0, on: track) }.frame(width: bar.slot) }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                .padding(.horizontal, 8)
                }
                if isReading { words(track).transition(.opacity) } else { cover(track).transition(.opacity) }
                if room != nil { Color.clear.frame(height: peek) }
            }
            .foregroundStyle(Color(palette.text))
            .background {
                ZStack {
                    if !art.isFull { Ambient().ignoresSafeArea() }
                    FullArtLayer(state: art, square: square, isReading: isReading)
                }
            }
            .overlay { if art.isOut, !isReading { PagesPace() } }
            .task(id: WidePage(art: track.art, page: fullArt.isOn ? albumPages.page : 0)) {
                guard track.art != nil else { return art.show(nil, still: true) }
                let number = fullArt.isOn ? albumPages.page : 0
                if number > 0, let scan = await albumPages.picture(number), let page = await FullArtState.Page.of(scan, name: "\(track.art ?? "")#\(number)") {
                    if !Task.isCancelled { art.show(page, still: reduceMotion, isSlow: true) }
                    return
                }
                let isBack = art.page?.art.hasPrefix((track.art ?? "") + "#") == true
                let page = await FullArtState.Page.load(track, side: Int(440 * scale * fullArt.zoom))
                if !Task.isCancelled { art.show(page, still: reduceMotion, isSlow: isBack) }
            }
            .task {
                // As the player comes up, the square comes first.
                if !reduceMotion { try? await Task.sleep(for: .milliseconds(350)) }
                if !Task.isCancelled { art.want(fullArt.isOn, still: reduceMotion) }
            }
            .onChange(of: fullArt.isOn) { _, now in art.want(now, still: reduceMotion) }
            .onChange(of: player.isPlaying, initial: true) { _, now in art.plays(now) }
            .sheet(isPresented: $isSettingSpeed) { SpeedSheet().followsAlbum(of: player).stashTheme() }
            .sheet(isPresented: $isShapingSound) { SoundSheet().followsAlbum(of: player).stashTheme() }
            .sheet(isPresented: $isChoosingQuality) { QualitySheet().followsAlbum(of: player).stashTheme() }
            .sheet(isPresented: $isMatching) { BetterMatchSheet().followsAlbum(of: player).stashTheme() }
            .asksWhatIsWrong(player.current, isPresented: $asksWhatIsWrong)
            .task(id: player.current?.id) { isDownload = player.current.map(library.isDownload) ?? false }
            .sheet(isPresented: $isPinning) { PlayerButtonsSheet(now: now, noRoom: bar.noRoom).followsAlbum(of: player).stashTheme() }
    }

    /// What this song and this app can do now.
    private func now(_ track: Track) -> PlayerBar.Now {
        let song = PageSong(track.title, by: track.artist, album: track.album)
        var now = PlayerBar.Now(hasRadio: stations.isPossible, streams: streams.isOnline, hasAlbum: song.hasAlbum(looksUp: streams.isOnline), hasArtist: !song.act.isEmpty, isHere: track.isHere, hasCommunity: layout.hasCommunity)
        now.isInSession = sessions.now != nil
        return now
    }

    /// What isn't pinned, as far as the iPhone can do it.
    @ViewBuilder private func menu(_ track: Track, _ rows: [PlayerAction]) -> some View {
        songRows(track, rows)
        Divider()
        Button("Customize top bar", systemImage: "pin") { isPinning = true }
    }

    @ViewBuilder private func songRows(_ track: Track, _ rows: [PlayerAction]) -> some View {
        // Never a pinned button: it is for a song that is wrong, not for every one.
        if match.isPossible(for: track) { Button("Find a better match", systemImage: "waveform.badge.magnifyingglass") { isMatching = true } }
        ForEach(rows) { action in
            switch action {
            case .radio: Button(stations.isTuning ? "Tuning radio" : stations.onAir != nil ? "Stop radio" : "Start radio", systemImage: action.icon) { act(.radio, on: track) }
            case .lyrics: Button(isReading ? "Hide lyrics" : "Lyrics", systemImage: action.icon) { act(.lyrics, on: track) }
            case .speed: Button(PlayerAction.speed(player.speed, tuner.hz), systemImage: action.icon) { act(.speed, on: track) }
            default: Button(action.name, systemImage: action.icon) { act(action, on: track) }
            }
            if action == .radio { radioOptions(track) }
        }
        if !rows.contains(.radio), sessions.now == nil { radioOptions(track) }
        if isDownload { Button("Flag as Wrong Match", systemImage: "flag") { asksWhatIsWrong = true } }
    }

    /// The radio's button skips the sheet then: this is the way to it.
    @ViewBuilder private func radioOptions(_ track: Track) -> some View {
        if stations.isPossible, stations.startsAtOnce { Button("Radio options", systemImage: "dot.radiowaves.left.and.right") { stations.show(.song(track), keepsPlaying: true) } }
    }

    private func act(_ action: PlayerAction, on track: Track) {
        switch action {
        case .radio:
            if stations.isTuning { return }
            if stations.onAir != nil { stations.stop() } else { stations.ask(.song(track), keepsPlaying: true) }
        case .lyrics: read(!isReading)
        case .queue: openQueue()
        case .session: sessions.offerStart()
        case .save: sync.saving = Saving(track)
        case .share: pages.sharing = track
        case .post: community.offering = .song(track)
        case .album: pages.view(.album, of: track)
        case .artist: pages.view(.artist, of: track)
        case .speed: isSettingSpeed = true
        case .sound: isShapingSound = true
        case .quality: isChoosingQuality = true
        // Pinned, it stays where it is once the song is here, and only says so.
        case .download: if let song = track.stream?.id { downloads.want(song) } else { library.message = "Downloaded" }
        }
    }

    private func read(_ on: Bool) { withAnimation(.easeInOut(duration: reduceMotion ? 0.15 : 0.3)) { isReading = on } }

    @ViewBuilder private func cover(_ track: Track) -> some View {
        // With the live line over the cover, that is the way in.
        let live = lyrics.isOnCover && lyrics.isTimed ? lyrics.body?.rows : nil, hasWords = lyrics.text != nil
        let room = sessions.now, pick = room?.pick, rest: CGFloat = room == nil ? 382 : pick == nil ? 340 : 368
        GeometryReader { g in
            let side = max(0, min(g.size.width - 48, g.size.height - rest))
            VStack(spacing: 0) {
                Spacer(minLength: 8).frame(maxHeight: 20)
                TurningCover(track: track, side: side, hand: hand, seeks: isMine, isLive: !art.isOut && !fullArt.isOn)
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
                    .modifier(HeldCloser())
                    .offset(x: hand.x).opacity(faded(side))
                    // Where it belongs, also while a finger has it.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(NowPlaying.space)) } action: { square = $0 }
                    // Full art draws it while it is out.
                    .opacity(art.isOut ? 0 : 1)
                    .allowsHitTesting(!art.isOut)
                    .modifier(CoverActions(isOn: isMine))
                    .overlay(alignment: .bottom) { if let live { CoverLine(rows: live, side: side, isOnFullArt: art.isOut) { read(true) }.transition(.opacity) } }
                Spacer(minLength: 16).frame(maxHeight: 36)
                VStack(alignment: .leading, spacing: 0) {
                    info(track)
                    if let pick { WhoseSong(member: pick.member, name: room?.name(of: pick.member), words: pick.words).padding(.top, 6) }
                    SeekBar().padding(.top, 16)
                    controls.padding(.top, 12)
                    // In a session it is in the room.
                    if room == nil { UpNextLine(open: openQueue).padding(.top, 2) }
                }
                .lineLimit(1)
                .padding(.horizontal, 24)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
        .animation(.easeOut(duration: 0.4), value: live == nil)
        if hasWords, live == nil { ViewLyricsBar { read(true) }.transition(.opacity) }
    }

    /// A guest has their own pause and a way to add songs where the others have the player's buttons.
    @ViewBuilder private var controls: some View { if let room = sessions.now, !room.isHost { GuestControls(room: room) } else { Controls() } }

    @ViewBuilder private func words(_ track: Track) -> some View {
        LyricsHeader(track: track) { read(false) }
        LyricsPane().padding(.top, 4)
        VStack(spacing: 0) {
            SeekBar()
            controls.padding(.top, 12)
        }
        .lineLimit(1)
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    /// `-lyrics words -reading YES` opens on them: for the screenshots.
    private static var opensReading: Bool { UserDefaults.standard.bool(forKey: "reading") }

    @ViewBuilder private func info(_ track: Track) -> some View {
        HStack(spacing: 12) {
            Text(track.title).font(.custom("Inter-SemiBold", size: 22, relativeTo: .title2)).accessibilityAddTraits(.isHeader).onTapGesture { viewArtist(track) }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                switch buttons.title {
                case .sleep: SleepButton()
                case .nothing: EmptyView()
                case .action(let action): if now(track).allows(action) { PlayerActionButton(action: action, track: track, isReading: isReading, size: 19) { act($0, on: track) }.frame(width: 40, height: 44) }
                }
                LikeButton(track: track)
            }
        }
        Text(track.album.isEmpty ? track.artist : "\(track.artist) • \(track.album)")
            .font(.custom("Inter-Regular", size: 15, relativeTo: .body))
            .foregroundStyle(Color(palette.text).opacity(0.7))
            .contentShape(Rectangle())
            .onTapGesture { viewArtist(track) }
        Text(track.isHere ? track.format : player.about?.line ?? "")
            .stashFont(.bodySmall)
            .foregroundStyle(Color(palette.text).opacity(0.5))
            .padding(.top, 6)
    }

    /// A tap on the title or the names under it, as on Android. VoiceOver has the same in the menu.
    private func viewArtist(_ track: Track) { if !PageSong(track.title, by: track.artist).act.isEmpty { pages.view(.artist, of: track) } }

    private struct WidePage: Equatable { let art: String?, page: Int }

    /// Who only listens to a session can't skip or seek its song.
    private var isMine: Bool { sessions.now.map(\.isHost) ?? true }
    private var hasNext: Bool { sessions.now != nil || player.queue.hasNext }
    private var hasPrevious: Bool { sessions.now != nil || player.queue.hasPrevious }
    /// How much of the cover shows while it is on its way off.
    private func faded(_ side: CGFloat) -> Double { Double(max(0, 1 - abs(hand.x) / max(1, side))) }
    private func swipes(from start: CGPoint) -> Bool { isMine && !isReading && !art.isOut && !albumPages.isTurned && player.current != nil && square.contains(start) }

    private var pullDown: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { move in
                // Sideways on the cover, it goes to another song.
                if hand.isHeld || (pull == 0 && swipes(from: move.startLocation) && abs(move.translation.width) > abs(move.translation.height)) {
                    return hand.move(move.translation.width, hasNext: hasNext, hasPrevious: hasPrevious)
                }
                if pull > 0 || move.translation.height > abs(move.translation.width) { pull = max(0, move.translation.height) }
            }
            .onEnded { end in
                // With the wide cover, sideways is the album's next page.
                if art.isOut, !isReading, pull == 0, square.contains(end.startLocation), abs(end.translation.width) > 20, abs(end.translation.width) > abs(end.translation.height) {
                    return albumPages.turn(end.translation.width < 0 ? 1 : -1, from: PagesPace.wanted(player, albumPages))
                }
                if hand.isHeld {
                    let skip = CoverHand.skip(end.translation.width, speed: end.velocity.width, width: square.width, hasNext: hasNext, hasPrevious: hasPrevious)
                    return hand.drop(skip, width: square.width, song: { player.queue.current?.id }, isStill: reduceMotion) { $0 == .next ? player.next() : player.songBefore() }
                }
                if pull > 0, end.predictedEndTranslation.height > 240 { close() } else { withAnimation(.spring(duration: 0.3)) { pull = 0 } }
            }
    }
}

extension SoundAbout {
    /// "FLAC · 24-bit/96.0 kHz", "AAC · via YT": Android's quality line. Only YouTube is named.
    var line: String {
        var parts = [codec]
        if codec == "FLAC", let bitDepth, let sampleRate { parts.append("\(bitDepth)-bit/\(String(format: "%.1f", Double(sampleRate) / 1000)) kHz") }
        if source == "youtube" { parts.append("via YT") }
        return parts.joined(separator: " · ")
    }
}

private struct Controls: View {
    @Environment(Player.self) private var player
    @Environment(Sessions.self) private var sessions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        let quiet = Color(palette.text).opacity(0.6), shuffled = player.queue.isShuffled, mode = player.queue.repeatMode
        let isHosting = sessions.now != nil
        HStack(spacing: 0) {
            // Neither of the two is a session's: its host has React there, which pulls up the room.
            if isHosting { Color.clear.frame(width: 48, height: 48) } else {
                IconButton("shuffle", "Shuffle", size: 19) { player.setShuffled(!shuffled) }
                    .foregroundStyle(shuffled ? album.accent : quiet)
                    .accessibilityAddTraits(shuffled ? .isSelected : [])
            }
            Spacer()
            IconButton("backward.end.fill", "Previous", size: 25) { player.previous() }
            Spacer()
            PlayButton(side: 64, glyph: 27)
            Spacer()
            IconButton("forward.end.fill", "Next", size: 25) { player.next() }
            Spacer()
            if isHosting { IconButton("face.smiling", "React", size: 21) { withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.35, bounce: 0)) { sessions.isUp = true } } } else {
                IconButton(mode == .one ? "repeat.1" : "repeat", "Repeat", size: 19) { player.cycleRepeat() }
                    .foregroundStyle(mode == .off ? quiet : album.accent)
                    .accessibilityValue(mode == .off ? "Off" : mode == .all ? "All" : "One song")
            }
        }
    }
}

/// "Up next · Title — Artist". Keeps its height when nothing follows, so the last song doesn't move the page.
private struct UpNextLine: View {
    let open: () -> Void
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            if let next = player.queue.following()?.track {
                Button(action: open) {
                    (Text("Up next").font(.custom("Inter-SemiBold", size: 12, relativeTo: .caption))
                        + Text(verbatim: " · \(next.title) — \(next.artist)").font(StashFont.label.font))
                        .foregroundStyle(Color(palette.text).opacity(0.6))
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the queue")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 40)
    }
}

/// Android's add button: a plus, then a tick in the album's colour.
struct LikeButton: View {
    let track: Track
    @Environment(Library.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        Button { library.toggleLike(track) } label: {
            Image(systemName: track.isLiked ? "checkmark.circle.fill" : "plus.circle")
                .font(.system(size: 23))
                .foregroundStyle(track.isLiked ? album.accent : Color(palette.text))
                .frame(width: 40, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel(track.isLiked ? "Remove from Liked Songs" : "Add to Liked Songs")
    }
}

/// Android's GlowingProgressBar: the song only moves when the finger lifts.
private struct SeekBar: View {
    @Environment(Player.self) private var player
    @Environment(Sessions.self) private var sessions
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @State private var dragged: Double?

    var body: some View {
        let length = player.duration
        let shown = dragged.map { $0 * length } ?? player.position
        let room = sessions.now, isGuest = room.map { !$0.isHost } ?? false
        VStack(spacing: 0) {
            GeometryReader { g in bar(width: g.size.width, at: length > 0 ? min(1, shown / length) : 0) }
                .frame(height: 28)
                // A guest follows the room.
                .allowsHitTesting(!isGuest)
                .accessibilityElement()
                .accessibilityLabel("Playback position")
                .accessibilityValue("\(clock(shown)) of \(clock(length))")
                .accessibilityAdjustableAction { if !isGuest { player.seek(to: player.position + ($0 == .increment ? 10 : -10)) } }
            HStack {
                Text(verbatim: clock(shown)).accessibilityHidden(true)
                Spacer()
                Text(verbatim: "-" + clock(length - shown)).accessibilityHidden(true)
            }
            .font(StashFont.bodySmall.font.monospacedDigit())
            .foregroundStyle(Color(palette.text).opacity(0.7))
            .overlay { if let isLive = room?.isLive(isPlaying: player.isPlaying) { LivePill(isLive: isLive) } }
        }
    }

    private func bar(width: CGFloat, at fraction: Double) -> some View {
        let x = width * fraction
        return ZStack(alignment: .leading) {
            Capsule().fill(Color(palette.text).opacity(0.15)).frame(height: 4)
            Capsule()
                .fill(LinearGradient(colors: [album.accent.opacity(0.6), album.accent], startPoint: .leading, endPoint: .trailing))
                .frame(width: x, height: 4)
            Circle().fill(album.accent.opacity(dragged == nil ? 0.5 : 1)).frame(width: 14, height: 14).offset(x: x - 7)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { dragged = min(1, max(0, $0.location.x / max(1, width))) }
                .onEnded { _ in
                    if let dragged { player.seek(to: dragged * player.duration) }
                    dragged = nil
                }
        )
    }
}

/// Android's AmbientBackground: three soft lights in the album's colours turning slowly about the middle.
private struct Ambient: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.ground) private var ground
    @Environment(\.album) private var album
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

    private struct Orb { let size, start, period, dark, light: Double }
    private static let orbs = [
        Orb(size: 1.3, start: 0, period: 12, dark: 0.525, light: 0.33),
        Orb(size: 1.105, start: 120, period: 16, dark: 0.375, light: 0.225),
        Orb(size: 0.91, start: 240, period: 20, dark: 0.3, light: 0.165),
    ]

    var body: some View {
        GeometryReader { g in
            ZStack {
                Color(ground == .light ? ARGB(0xFFF4F1FA) : ground.palette.background)
                light(Self.orbs[0], album.roles.dom, unit: min(g.size.width, g.size.height))
                light(Self.orbs[1], album.roles.vib, unit: min(g.size.width, g.size.height))
                light(Self.orbs[2], album.roles.mut, unit: min(g.size.width, g.size.height))
            }
            .frame(width: g.size.width, height: g.size.height)
            .clipped()
        }
        .onAppear { turning = !reduceMotion }
        .accessibilityHidden(true)
    }

    private func light(_ orb: Orb, _ colour: ARGB, unit: CGFloat) -> some View {
        let side = unit * orb.size
        let c = Color(colour).opacity(scheme == .light ? orb.light : orb.dark)
        return Circle()
            .fill(RadialGradient(stops: [.init(color: c, location: 0.3), .init(color: c.opacity(0), location: 1)],
                                 center: .center, startRadius: 0, endRadius: side / 2))
            .frame(width: side, height: side)
            .offset(x: unit * 0.18)
            .rotationEffect(.degrees(orb.start + (turning ? 360 : 0)))
            .animation(turning ? .linear(duration: orb.period).repeatForever(autoreverses: false) : nil, value: turning)
    }
}
