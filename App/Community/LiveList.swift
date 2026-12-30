import StashKit
import SwiftUI

/// Who is on the air, for Community's Live list (Android's LiveList): those the listener follows, everyone else, then the stations that rest and those that are on later today.
struct LiveList: View {
    let open: (CommunityPlace) -> Void
    @Environment(OnAir.self) fileprivate var onAir

    var body: some View {
        if onAir.isOn == false { card("icloud.slash", "Sessions isn't available right now", "Check back later.") } else if let live = onAir.live {
            let followed = live.filter(\.isFollowed), others = live.filter { !$0.isFollowed }
            if live.isEmpty {
                CommunityCard(icon: "dot.radiowaves.left.and.right", title: "Nobody's live right now", words: "Go live and be the first on the air.", action: onAir.isMineOn ? "On the air" : "Go live", act: { onAir.goLive() })
                    .padding(.horizontal, 20).padding(.top, 10)
            }
            rows(followed, "Stations you follow")
            // With none of those there is one list, of whoever is live.
            rows(others, followed.isEmpty ? "Live now" : "Everyone live")
            stations
        } else if onAir.hasFailed { CommunityCard.failed(retry: { Task { await onAir.load() } }).padding(.horizontal, 20).padding(.top, 10) } else {
            ForEach(0..<5, id: \.self) { _ in PostSkeleton().padding(.horizontal, 20).padding(.vertical, 8) }
        }
    }

    private func card(_ icon: String, _ title: LocalizedStringKey, _ words: LocalizedStringKey) -> some View {
        CommunityCard(icon: icon, title: title, words: words).padding(.horizontal, 20).padding(.top, 10)
    }

    @ViewBuilder private func rows(_ live: [Station], _ title: LocalizedStringKey) -> some View {
        if !live.isEmpty {
            LiveHeading(title: title)
            ForEach(live) { LiveRow(station: $0, open: open) }
        }
    }

    @ViewBuilder private var stations: some View {
        let resting = onAir.followed.filter { $0.live == nil && !$0.isMine }, known = Set(resting.map(\.id)), soon = onAir.soon.filter { !known.contains($0.id) }
        if onAir.mine != nil || !resting.isEmpty {
            LiveHeading(title: "Your stations")
            if let mine = onAir.mine { StationRow(station: mine, words: "Your station") { open(.mine) } }
            ForEach(resting) { station in
                StationRow(station: station, words: station.nextWords(now: onAir.now).map { "Next on the air: \($0)" } ?? "Off air") { open(.station(station.id)) }
            }
        }
        if !onAir.recaps.isEmpty { recent }
        if !soon.isEmpty {
            LiveHeading(title: "Upcoming")
            ForEach(soon) { station in StationRow(station: station, words: station.nextWords(now: onAir.now).map { "On at \($0)" } ?? "") { open(.station(station.id)) } }
        }
    }
}

extension LiveList {
    /// What was, for a week.
    fileprivate var recent: some View {
        VStack(spacing: 0) {
            LiveHeading(title: "Recent")
            ForEach(onAir.recaps) { recap in
                Button { onAir.recap = recap } label: {
                    SentenceLabel(pieces: [.init(text: recap.name, isName: true)], line: "\(counted(recap.songs, "song", "songs")) · \(CommunityAge.words(recap.endedAt, now: onAir.now))") { EmptyView() }
                        .padding(.leading, 20).padding(.trailing, 16).padding(.vertical, 8)
                }
                .buttonStyle(Pressed())
            }
        }
    }
}

private struct LiveHeading: View {
    let title: LocalizedStringKey
    var body: some View { Text(title).stashFont(.titleSmall).accessibilityAddTraits(.isHeader).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 6) }
}

/// One on the air: a tap tunes in. Its page is a long press away, as it is behind the name on the cover above.
private struct LiveRow: View {
    let station: Station
    let open: (CommunityPlace) -> Void
    @Environment(OnAir.self) private var onAir

    var body: some View {
        let isFull = station.live?.isFull == true, here = isFull ? "Full" : station.live?.hereWords ?? ""
        Button { onAir.tuneIn(station) } label: {
            HStack(spacing: 8) {
                SentenceLabel(pieces: station.sentence, line: "\(station.name) · \(here)", lines: 2, isLive: true) {
                    PostCover(covers: [station.live?.song?.picture].compactMap(\.self), side: 58, isMosaic: false)
                        .overlay {
                            if onAir.tuning == station.id { RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.5)).overlay { ProgressView().tint(.white) } }
                        }
                }
                StationScore(score: station.score)
            }
            .padding(.leading, 20).padding(.trailing, 16).padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .disabled(isFull)
        .opacity(isFull ? 0.6 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Tune in")
        .contextMenu { Button("Open station", systemImage: "dot.radiowaves.left.and.right") { open(.station(station.id)) } }
    }
}

private struct StationRow: View {
    let station: Station
    let words: String
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            SentenceLabel(pieces: [.init(text: station.name, isName: true)], line: words) { StationFace(station: station, side: 46).frame(width: 58) }
                .padding(.leading, 20).padding(.trailing, 16).padding(.vertical, 8)
        }
        .buttonStyle(Pressed())
        .accessibilityHint("Open station")
    }
}

/// "▲ 12".
struct StationScore: View {
    let score: Int
    @Environment(\.palette) private var palette
    var body: some View { Text(verbatim: "▲ \(score)").stashFont(.label).monospacedDigit().foregroundStyle(Color(palette.textSecondary)).lineLimit(1).fixedSize().accessibilityLabel(counted(score, "vote", "votes")) }
}

/// A station's own face: its colour and the first letter of its name.
struct StationFace: View {
    let station: Station
    let side: CGFloat
    var body: some View {
        Text(verbatim: station.letter).font(.custom("Inter-SemiBold", fixedSize: side * 0.4)).foregroundStyle(RoomInk.letters)
            .frame(width: side, height: side).background(RoomInk.of(station.id), in: Circle()).accessibilityHidden(true)
    }
}
