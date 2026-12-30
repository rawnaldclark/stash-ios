import Foundation
import Observation
import StashKit
import UserNotifications

/// Puts the listener's station on the air by itself, by `AutoLive`'s rules (Android's SessionAutoLive). It looks when the music, the room, the switches or the station change, and twice a minute while the station wants this: for its hours, and for a network that comes back.
@MainActor
final class SelfLive {
    private let onAir: OnAir, sessions: Sessions, streams: Streams, layout: HomeLayout, defaults: UserDefaults
    private let isPlaying: () -> Bool, tell: (Station?) -> Void
    private var auto = AutoLive()
    private var readAt = Date.distantPast, wasPlaying = false, isReading = false, isTold = false
    private var ticker: Task<Void, Never>?
    static let tick = 30.0, fresh = 300.0
    private static let day = "selfLiveTold"

    /// [tell] gets the station the first time in a day that it went on the air by itself, and nil once it is off again.
    init(onAir: OnAir, sessions: Sessions, streams: Streams, layout: HomeLayout, defaults: UserDefaults = .standard, isPlaying: @escaping () -> Bool, tell: @escaping (Station?) -> Void) {
        (self.onAir, self.sessions, self.streams, self.layout, self.defaults, self.isPlaying, self.tell) = (onAir, sessions, streams, layout, defaults, isPlaying, tell)
        watch()
    }

    /// Follows all of it for as long as Stash runs.
    private func watch() {
        withObservationTracking { _ = (isPlaying(), sessions.stage, streams.isOnline, streams.hasNetwork, layout.hasCommunity, onAir.isOn, onAir.mine) } onChange: { [weak self] in Task { @MainActor in self?.watch() } }
        turn()
    }

    private func turn() {
        let now = isPlaying()
        // The station is read when the music starts.
        if now, !wasPlaying, layout.hasCommunity, onAir.isOn != false, Date().timeIntervalSince(readAt) >= Self.fresh {
            (readAt, isReading) = (Date(), true)
            Task {
                await onAir.loadMine()
                isReading = false
                look()
            }
        }
        wasPlaying = now
        if let mine = onAir.mine, mine.mode != .off {
            if ticker == nil {
                ticker = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(Self.tick))
                        if !Task.isCancelled { self?.look() }
                    }
                }
            }
        } else {
            ticker?.cancel()
            ticker = nil
        }
        if isTold, sessions.stage == .idle {
            isTold = false
            tell(nil)
        }
        look()
    }

    private var room: AutoLive.Room {
        if let now = sessions.now { return now.isHost && now.air != nil && now.air?.station == onAir.mine?.id ? .hosting : .elsewhere }
        return sessions.stage == .idle ? .none : .elsewhere
    }
    private func look() {
        guard !isReading else { return }
        let facts = AutoLive.Facts(station: onAir.mine, isPlaying: isPlaying(), room: room, isPossible: onAir.isPossible && streams.isOnline && streams.hasNetwork)
        switch auto.look(facts, at: Date()) {
        case .nothing: break
        case .goLive(let station): Task { if await onAir.goesLive(station) { went(station) } }
        case .endAfterSong: sessions.session.setLastSong(true)
        }
    }
    /// So nobody is on the air without knowing; the rest of the day the pill in the player says it.
    private func went(_ station: Station) {
        let today = Calendar.current.startOfDay(for: Date())
        guard defaults.object(forKey: Self.day) as? Date != today else { return }
        defaults.set(today, forKey: Self.day)
        isTold = true
        tell(station)
    }
}

/// The quiet notice of it, with a way to end it (Android's AutoLiveNotifications). iOS puts such a one in the list without asking first, and without a sound.
@MainActor
final class OnAirNotice: NSObject, UNUserNotificationCenterDelegate {
    private let end: () -> Void
    private static let id = "onAir", ends = "end"

    init(end: @escaping () -> Void) {
        self.end = end
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.id, actions: [UNNotificationAction(identifier: Self.ends, title: "End session")], intentIdentifiers: [])])
    }

    func show(_ station: Station?) {
        let center = UNUserNotificationCenter.current()
        guard let station else { return center.removeDeliveredNotifications(withIdentifiers: [Self.id]) }
        let words = UNMutableNotificationContent()
        words.title = "\(station.name) is on the air"
        words.body = "Your station went live by itself. People can tune in to what you play."
        words.categoryIdentifier = Self.id
        words.interruptionLevel = .passive
        let request = UNNotificationRequest(identifier: Self.id, content: words, trigger: nil)
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .provisional])) == true else { return }
            try? await center.add(request)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let isEnd = response.actionIdentifier == "end"
        DispatchQueue.main.async {
            if isEnd { MainActor.assumeIsolated { self.end() } }
            done()
        }
    }
}
