import StashKit
import SwiftUI

/// The square cover under a finger (Android's SwipeToSkip): it follows sideways, goes off to that side for another song, and the new one comes in from the other.
@MainActor @Observable
final class CoverInHand {
    private(set) var x: CGFloat = 0
    private(set) var isHeld = false
    @ObservationIgnored private var going: Task<Void, Never>?
    private static let back = Animation.spring(response: 0.4, dampingFraction: 0.8)
    /// How long it waits for the new song, and where that one starts from.
    private static let patience = 0.9, enters = 0.35

    func move(_ travel: CGFloat, hasNext: Bool, hasPrevious: Bool) {
        going?.cancel()
        isHeld = true
        x = CoverHand.place(travel, hasNext: hasNext, hasPrevious: hasPrevious)
    }

    /// The finger lifts. [song] says which one plays.
    func drop(_ skip: CoverHand.Skip?, width: CGFloat, song: @escaping () -> UUID?, isStill: Bool, go: @escaping (CoverHand.Skip) -> Void) {
        isHeld = false
        guard let skip else { return withAnimation(isStill ? nil : Self.back) { x = 0 } }
        if isStill {
            x = 0
            return go(skip)
        }
        let out: CGFloat = skip == .next ? -width : width, before = song()
        withAnimation(.easeIn(duration: 0.16)) { x = out }
        going = Task {
            try? await Task.sleep(for: .milliseconds(160))
            go(skip)
            for _ in 0..<Int(Self.patience / 0.03) where song() == before && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(30)) }
            if Task.isCancelled { return }
            if song() != before { x = -out * Self.enters }
            withAnimation(Self.back) { x = 0 }
        }
    }

    /// Two taps on a side, or a run of them.
    private(set) var seek: CoverHand.Seek?
    private(set) var isSeeking = false
    @ObservationIgnored private var hides: Task<Void, Never>?

    func tapTwice(_ side: Int, _ player: Player) {
        guard player.duration > 0 else { return }
        let seek = CoverHand.Seek(side, after: seek, at: ProcessInfo.processInfo.systemUptime, position: player.position, duration: player.duration)
        player.seek(to: seek.target)
        (self.seek, isSeeking) = (seek, true)
        hides?.cancel()
        hides = Task {
            try? await Task.sleep(for: .milliseconds(650))
            if !Task.isCancelled { isSeeking = false }
        }
    }
}

/// The cover's two sides, where two taps seek ten seconds, and what they say. One tap turns the cover over: at once in the middle, and on a side once no second one came.
struct CoverSides: View {
    let hand: CoverInHand
    var seeks = true
    /// Nil: this album has no back, or none that is here.
    var turn: (() -> Void)?
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            if seeks { side(-1) }
            Color.clear.contentShape(Rectangle()).onTapGesture { turn?() }.allowsHitTesting(turn != nil)
            if seeks { side(1) }
        }
        .accessibilityHidden(true)
    }

    private func side(_ side: Int) -> some View {
        Color.clear.contentShape(Rectangle())
            .onTapGesture(count: 2) { hand.tapTwice(side, player) }
            .onTapGesture { if CoverHand.turns(after: hand.seek, at: ProcessInfo.processInfo.systemUptime) { turn?() } }
            .overlay {
                if let seek = hand.seek, seek.side == side {
                    Text(verbatim: seek.words).stashFont(.titleSmall).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 8).background(.black.opacity(0.5), in: Capsule())
                        .opacity(hand.isSeeking ? 1 : 0).animation(reduceMotion ? nil : .easeOut(duration: hand.isSeeking ? 0.12 : 0.22), value: hand.isSeeking)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// VoiceOver has all of it on the cover.
struct CoverActions: ViewModifier {
    let isOn: Bool
    @Environment(Player.self) private var player

    func body(content: Content) -> some View {
        if isOn {
            content
                .accessibilityAction(named: "Previous song") { player.songBefore() }
                .accessibilityAction(named: "Next song") { player.next() }
                .accessibilityAction(named: "Back 10 seconds") { step(-1) }
                .accessibilityAction(named: "Forward 10 seconds") { step(1) }
        } else { content }
    }
    private func step(_ side: Int) { player.seek(to: CoverHand.Seek(side, after: nil, at: 0, position: player.position, duration: player.duration).target) }
}
