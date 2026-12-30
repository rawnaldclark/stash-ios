import StashKit
import SwiftUI

/// A station (Android's StationScreen): what it plays now or when it is on again, tuning in, and following it. A link to one leads here.
struct StationPage: View {
    let id: String
    @Environment(OnAir.self) private var onAir
    @Environment(HomeLayout.self) private var layout
    @Environment(\.palette) private var palette
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var trouble: CommunityTrouble?
    /// Goes up to look again.
    @State private var tries = 0
    @State private var clock = 0.0
    @State private var width = 0.0
    @State private var isMineOpen = false

    var body: some View {
        Group {
            if let station = onAir.opened[id] { page(station) } else {
                VStack(spacing: 0) {
                    HStack { IconButton("chevron.left", "Back", size: 19) { dismiss() }; Spacer() }.padding(.horizontal, 8)
                    if let trouble {
                        if trouble.isNoStation { CommunityCard(icon: "icloud.slash", title: "This station isn't available", words: "It may have been deleted, or Sessions isn't available right now.").padding(20) } else {
                            CommunityCard.failed(retry: { tries += 1 }).padding(20)
                        }
                        Spacer()
                    } else {
                        Spacer()
                        ProgressView().accessibilityLabel("Opening")
                        Spacer()
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .foregroundStyle(Color(palette.text))
        .background { GeometryReader { Color(palette.background).ignoresSafeArea().preference(key: Clock.self, value: $0.safeAreaInsets.top) } }
        .onPreferenceChange(Clock.self) { clock = $0 }
        .stashPage()
        .navigationDestination(isPresented: $isMineOpen) { YourStationPage() }
        .onChange(of: layout.hasCommunity) { if !layout.hasCommunity { dismiss() } }
        .onChange(of: phase) { _, now in if now == .active { tries += 1 } }
        .task(id: tries) {
            trouble = nil
            do { try await onAir.open(id) } catch { if !Task.isCancelled { trouble = error as? CommunityTrouble ?? .away } }
        }
    }

    private struct Clock: PreferenceKey {
        static let defaultValue = 0.0
        static func reduce(value: inout Double, nextValue: () -> Double) { value = max(value, nextValue()) }
    }

    private func page(_ station: Station) -> some View {
        let height = CoverStage.height(width, .back) + clock, text = height * 0.68, cover = station.live?.song?.picture
        return ScrollView {
            CoverLook(url: cover) { roles in
                VStack(alignment: .leading, spacing: 0) {
                    words(station)
                    go(station, roles).padding(.top, 16)
                    more(station)
                }
                .padding(.horizontal, 20)
                .padding(.top, max(0, text - clock))
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .top) {
                    CoverStage(url: cover, height: height, text: text, top: .back, fallback: RoomInk.of(station.id))
                        // Without a song's cover its own face stands there.
                        .overlay(alignment: .top) { if cover == nil { StationFace(station: station, side: 112).padding(.top, height * 0.26) } }
                        .offset(y: -clock)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .clearsChrome()
        .overlay(alignment: .top) { HStack { StageButton(icon: "chevron.left", label: "Back") { dismiss() }; Spacer() }.padding(.horizontal, 8) }
    }

    @ViewBuilder private func words(_ station: Station) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let live = station.live { LiveWords("Live now · \(live.hereWords)") } else { Text("Off the air").stashFont(.label).onCover() }
            LitSentence(pieces: station.sentence, size: 32, lines: 4).accessibilityAddTraits(.isHeader)
            Text(verbatim: under(station)).stashFont(.body).foregroundStyle(Color(palette.textSecondary)).onCover()
        }
    }
    private func under(_ station: Station) -> String {
        if let live = station.live { return [live.song?.artist, station.name].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ") }
        return station.nextWords(now: onAir.now).map { "Next on the air: \($0)" } ?? "Follow it to see it on Home when it's live."
    }

    private func go(_ station: Station, _ roles: AlbumRoles) -> some View {
        HStack(spacing: 10) {
            if let live = station.live, !station.isMine {
                Button { onAir.tuneIn(station) } label: {
                    HStack(spacing: 8) {
                        if onAir.tuning == station.id { ProgressView().tint(Color(roles.onAccent)) } else { Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 17, weight: .medium)) }
                        Text(live.isFull ? "Full" : "Tune in").stashFont(.bodyStrong)
                    }
                    .foregroundStyle(Color(roles.onAccent)).padding(.horizontal, 20).frame(minHeight: 48).background(Color(roles.accent), in: Capsule())
                }
                .disabled(live.isFull || onAir.tuning != nil)
                .opacity(live.isFull ? 0.6 : 1)
            }
            if station.isMine {
                Button { isMineOpen = true } label: {
                    Text("Your station").stashFont(.bodyStrong).foregroundStyle(Color(palette.text)).padding(.horizontal, 20).frame(minHeight: 48).overlay { Capsule().strokeBorder(Color(palette.text).opacity(0.28)) }
                }
            } else { FollowButton(station: station) }
            Spacer(minLength: 0)
            StationScore(score: station.score)
        }
        .buttonStyle(Pressed())
    }

    @ViewBuilder private func more(_ station: Station) -> some View {
        if let crowd = station.live?.crowd, !crowd.isEmpty {
            // How many there are is said over the sentence.
            HStack(spacing: -7) { ForEach(crowd, id: \.id) { PersonFace(id: $0.id, name: $0.letter, side: 34, ring: Color(palette.background)) } }.padding(.top, 20)
        }
        if let vibe = station.vibe { Text(verbatim: "“\(vibe)”").font(.custom("Inter-Regular", size: 16, relativeTo: .body)).padding(.top, 20) }
        Text(verbatim: [station.host.map { "Hosted by \($0)" }, counted(station.followers, "follower", "followers")].compactMap(\.self).joined(separator: " · "))
            .stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.top, 14)
    }
}

/// Follow, or Following: it changes at once.
struct FollowButton: View {
    let station: Station
    var isSmall = false
    var words = "Follow"
    @Environment(OnAir.self) private var onAir
    @Environment(\.palette) private var palette
    var body: some View {
        Button { onAir.follow(station) } label: {
            Text(station.isFollowed ? "Following" : words).stashFont(.bodyStrong).foregroundStyle(Color(palette.text)).padding(.horizontal, isSmall ? 14 : 20).frame(minHeight: isSmall ? 34 : 48)
                .overlay { Capsule().strokeBorder(Color(palette.text).opacity(station.isFollowed ? 0.14 : 0.28)) }
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(Pressed())
        .accessibilityAddTraits(station.isFollowed ? .isSelected : [])
    }
}

/// A station's votes: the arrows are dim until two minutes of it were heard. One's own takes no taps.
struct StationVotes: View {
    let station: Station
    @Environment(OnAir.self) private var onAir
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        let isLit = station.myVote != 0
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                arrow("chevron.up", "Vote up", 1)
                Text(verbatim: "\(station.score)").stashFont(.bodyStrong).monospacedDigit().foregroundStyle(isLit ? album.ink : Color(palette.text)).contentTransition(.numericText(value: Double(station.score)))
                    .frame(minWidth: 18).accessibilityLabel(counted(station.score, "vote", "votes"))
                arrow("chevron.down", "Vote down", -1)
            }
            .frame(height: 40)
            .background(isLit ? album.accent.opacity(0.18) : Color(palette.glass), in: Capsule())
            .overlay { Capsule().strokeBorder(isLit ? album.accent.opacity(0.55) : Color(palette.glassBorder)) }
            .animation(.easeInOut(duration: 0.2), value: station.myVote)
            if !station.isMine, !station.isHeard { Text("Listen 2 minutes to vote").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
        }
    }

    private func arrow(_ icon: String, _ label: LocalizedStringKey, _ way: Int) -> some View {
        let isLit = station.myVote == way, isDim = !station.isHeard && !isLit
        return Button { onAir.vote(station, way) } label: {
            Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundStyle(isLit ? album.accent : Color(palette.textSecondary).opacity(isDim ? 0.38 : 1)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(station.isMine)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isLit ? .isSelected : [])
    }
}

/// After leaving a station's session, for whoever was there for two minutes (Android's LeaveSheet). Nothing in it has to be answered.
struct PartingSheet: View {
    let leaving: OnAir.Leaving
    @Environment(OnAir.self) private var onAir
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text(verbatim: "How was \(leaving.name)?").stashFont(.title).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            if let station = onAir.opened[leaving.id] {
                StationVotes(station: station)
                FollowButton(station: station, words: "Follow this station")
            }
            Button("Done") { dismiss() }.stashFont(.bodyStrong).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minHeight: 44)
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundStyle(Color(palette.text))
        .background(Color(palette.elevated).ignoresSafeArea())
        .presentationDetents([.height(290), .medium])
        .presentationDragIndicator(.visible)
    }
}

/// The station that the room belongs to (Android's StationRow): its name, what it says of itself, and Follow; a tap opens the rest.
struct RoomStation: View {
    let station: Station
    let open: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 8) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: station.name).stashFont(.bodyStrong).lineLimit(1)
                    if let line = station.vibe.map({ "“\($0)”" }) ?? station.host.map({ "Hosted by \($0)" }) { Text(verbatim: line).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).lineLimit(2) }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(Pressed())
            .accessibilityElement(children: .combine)
            .accessibilityHint("About this station")
            if !station.isMine { FollowButton(station: station, isSmall: true) }
        }
        .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
        .glassCard()
    }
}

/// About this station: whose it is, its line, and how it stands.
struct AboutStation: View {
    let station: Station
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 8) {
            Text(verbatim: station.name).stashFont(.title).accessibilityAddTraits(.isHeader)
            if let host = station.host { Text(verbatim: "Hosted by \(host)").stashFont(.body) }
            if let vibe = station.vibe { Text(verbatim: "“\(vibe)”").stashFont(.body) }
            Text(verbatim: counted(station.followers, "follower", "followers")).stashFont(.body).foregroundStyle(Color(palette.textSecondary))
            StationVotes(station: station).padding(.top, 10)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationDetents([.height(320), .medium])
    }
}
