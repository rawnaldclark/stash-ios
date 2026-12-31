import Foundation
import Observation
import StashKit
import SwiftUI

/// "Like on Spotify too", and the same for YouTube Music (Android's LikeMirrorSection): what is hearted in Stash is liked there as well, from when it is switched on.
@MainActor @Observable
final class HeartsElsewhere {
    private(set) var isOn: Set<Service> = []
    private(set) var states: [Service: LikesElsewhere.State] = [:]
    /// The listener reads what it does before it is switched on.
    var asks: Service?
    @ObservationIgnored private let path: String
    @ObservationIgnored private var likes: LikesElsewhere?
    @ObservationIgnored private let taker: @MainActor (Service) -> (any LikeTaker)?
    @ObservationIgnored private let known: @MainActor (Track) -> [String: String]
    @ObservationIgnored private let find: [Service: @Sendable (RemoteTrack) async throws -> String?]
    @ObservationIgnored private let defaults: UserDefaults

    /// [known]: a song's ids by service, where the listener or its file says so. [find]: looks for one where the service's own search isn't the way.
    init(path: String, defaults: UserDefaults = .standard, taker: @escaping @MainActor (Service) -> (any LikeTaker)?, known: @escaping @MainActor (Track) -> [String: String] = { _ in [:] },
         find: [Service: @Sendable (RemoteTrack) async throws -> String?] = [:]) {
        self.path = path
        self.defaults = defaults
        self.taker = taker
        self.known = known
        self.find = find
        likes = try? LikesElsewhere(path: path)
        isOn = Set(Service.allCases.filter { defaults.bool(forKey: Self.key($0)) })
        Task { await count() }
    }

    static func built(_ accounts: Accounts, _ library: Library) -> HeartsElsewhere {
        let youTube = YouTubeSound(send: Downloads.youTube)
        let look: @Sendable (RemoteTrack) async throws -> String? = { song in
            // None that is surely the song: it is let go, as on Android.
            do { return try await youTube.video(of: SyncedSong(id: 0, service: "", song: song, trackID: nil)) } catch SoundProblem.noMatch { return nil }
        }
        return HeartsElsewhere(path: library.folder.appending(path: "library.db").path(percentEncoded: false), taker: { accounts.client($0) as? any LikeTaker }, known: { [weak library] track in
            let video = track.stream.flatMap { library?.picked(for: $0.id) } ?? library?.video(of: track)
            return video.map { [Service.youtubeMusic.rawValue: $0] } ?? [:]
        }, find: [.youtubeMusic: look])
    }

    private static func key(_ service: Service) -> String { "likesToo.\(service.rawValue)" }

    /// Opens the library when that didn't work before, and sends what waits: see `StashApp.openAgain`.
    func open() {
        if likes == nil { likes = try? LikesElsewhere(path: path) }
        guard !isOn.isEmpty else { return }
        Task { await send() }
    }

    func set(_ service: Service, _ on: Bool) {
        guard on != isOn.contains(service) else { return }
        defaults.set(on, forKey: Self.key(service))
        if on { isOn.insert(service) } else { isOn.remove(service) }
        Task {
            if !on { await likes?.forget(service.rawValue) }
            await count()
        }
    }

    func hearted(_ track: Track, _ isLiked: Bool) {
        guard !isOn.isEmpty else { return }
        let services = isOn.map(\.rawValue), known = known(track)
        Task {
            await likes?.want(isLiked, track, on: services, known: known)
            await count()
            await send()
        }
    }

    /// [byHand]: "tap to retry".
    func send(byHand: Bool = false) async {
        for service in Service.allCases where isOn.contains(service) {
            guard let likes, let taker = taker(service) else { continue }
            _ = await likes.send(to: service.rawValue, taker, byHand: byHand, find: find[service])
        }
        await count()
    }

    private func count() async {
        guard let likes else { return }
        var now: [Service: LikesElsewhere.State] = [:]
        for service in Service.allCases { now[service] = await likes.state(service.rawValue) }
        if now != states { states = now }
    }
}

/// The switch in a service's card, with how the likes are getting there.
struct HeartsRow: View {
    let service: Service
    @Environment(HeartsElsewhere.self) private var hearts
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album

    var body: some View {
        SettingsLine()
        SettingsToggleRow("Like on \(service.name) too", "Songs you heart in Stash from now on", Binding { hearts.isOn.contains(service) } set: { on in
            if on { hearts.asks = service } else { hearts.set(service, false) }
        })
        if hearts.isOn.contains(service) { line }
    }

    private var line: some View {
        let state = hearts.states[service] ?? .init(), needsYou = state.why == .needsYou || state.why == .signedOut
        return Button { Task { await hearts.send(byHand: true) } } label: {
            Text(verbatim: Self.words(state, on: service)).stashFont(.bodySmall)
                .foregroundStyle(needsYou ? Color(Palette.error) : state.why == .upToDate && state.missing == nil ? album.ink : Color(palette.textSecondary))
                .multilineTextAlignment(.leading).padding(.horizontal, 15).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!needsYou)
    }

    static func words(_ state: LikesElsewhere.State, on service: Service) -> String {
        switch state.why {
        case .upToDate: state.missing.map { "Not found on \(service.name): \($0)" } ?? "Up to date"
        case .waiting: "\(state.waiting) waiting"
        case .offline: "\(state.waiting) waiting for a connection"
        case .retrying: "\(state.waiting) waiting · retrying"
        case .signedOut: "Last error: sign-in expired · tap to retry"
        case .needsYou: "Last error: not accepted · tap to retry"
        }
    }
}

struct AsksAboutHearts: ViewModifier {
    @Environment(HeartsElsewhere.self) private var hearts

    func body(content: Content) -> some View {
        content.alert("Mirror likes to \(hearts.asks?.name ?? "")?", isPresented: Binding { hearts.asks != nil } set: { if !$0 { hearts.asks = nil } }, presenting: hearts.asks) { service in
            Button("Cancel", role: .cancel) {}
            Button("I understand") { hearts.set(service, true) }
        } message: { service in
            Text(verbatim: "Hearting a song in Stash will also Like it on \(service.name). Removing the heart takes that Like away again when Stash is sure that you hadn't liked the song there yourself. Otherwise the Like stays. Only likes you add from now on are mirrored.\n\nThis uses the private endpoint the \(service.name) web player uses, not an official API. It can stop working at any time, and in rare cases unofficial access can get an account flagged.")
        }
    }
}
