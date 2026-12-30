import Foundation
import StashKit

/// The app's player as a session sees it.
@MainActor
final class RoomSeat: RoomPlayer {
    private let player: Player
    /// Set once: the session is made with this.
    weak var session: RoomSession?
    init(_ player: Player) { self.player = player }

    var mine: (current: Track?, next: [Track]) { (player.current, player.queue.upNext.map(\.track)) }
    var position: Int { Int(player.roomHears * 1000) }
    var duration: Int? { player.duration > 0 ? Int(player.duration * 1000) : nil }
    var hasEnded: Bool { player.hasEnded }
    var delay: Int { Int(player.delay * 1000) }
    func enter(isHost: Bool) { player.follow(session) }
    func leave(restores: Bool) { player.follow(nil, restores: restores) }
    func load(_ track: Track, at position: Int) { player.take(track, at: Double(position) / 1000) }
    func seek(to position: Int) { player.roomSeeks(to: Double(position) / 1000) }
    func play() { player.roomPlays() }
    func pause() { player.roomPauses() }
    func setSpeed(_ speed: Double) { player.roomSpeeds(to: speed) }
    func mean(toPlay: Bool) { player.roomMeans(toPlay: toPlay) }
}

/// A room's songs as this phone has them.
@MainActor
final class RoomShelf: RoomCatalog {
    private let library: Library
    private let stations: Stations
    private var songs: RoomSongs?
    init(library: Library, stations: Stations) { (self.library, self.stations) = (library, stations) }

    private var shelf: RoomSongs? {
        if songs == nil { songs = try? RoomSongs(path: library.folder.appending(path: "library.db").path(percentEncoded: false)) }
        return songs
    }
    func track(for song: SharedSong) async -> Track? {
        guard let id = (try? shelf?.id(of: song)) ?? nil else { return nil }
        return library.songs([id])[id]
    }
    func song(for track: Track) async -> SharedSong? { try? shelf?.song(for: library.current(track)) }
    func radio(after song: SharedSong) async -> [SharedSong] {
        guard let track = await track(for: song) else { return [] }
        var all: [SharedSong] = []
        for next in await stations.songs(after: track) { if let song = await self.song(for: next) { all.append(song) } }
        return all
    }
}

/// A room's socket, over the system's.
@MainActor
final class WebRoomSocket: RoomSocket {
    private let task: URLSessionWebSocketTask, ear: Ear, session: URLSession

    private init(_ task: URLSessionWebSocketTask, _ ear: Ear, _ session: URLSession) { (self.task, self.ear, self.session) = (task, ear, session) }

    static func dial(_ url: URL) async throws -> any RoomSocket {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.scheme = url.scheme == "http" ? "ws" : "wss"
        guard let address = parts?.url else { throw RoomLoss.lost }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        // The room answers a ping every half minute: one that says nothing for longer is gone.
        configuration.timeoutIntervalForRequest = 45
        let ear = Ear(), session = URLSession(configuration: configuration, delegate: ear, delegateQueue: nil), task = session.webSocketTask(with: address)
        do {
            try await ear.open(task)
            return WebRoomSocket(task, ear, session)
        } catch {
            session.invalidateAndCancel()
            throw error
        }
    }

    func send(_ text: String) { task.send(.string(text)) { _ in } }
    func next() async throws -> String {
        while true {
            do {
                if case .string(let text) = try await task.receive() { return text }
            } catch {
                let loss = await ear.end(of: task)
                session.finishTasksAndInvalidate()
                throw loss
            }
        }
    }
    func leave() {
        task.cancel(with: .normalClosure, reason: Data("leave".utf8))
        session.finishTasksAndInvalidate()
    }

    /// Hears how the connection begins and ends, on a thread of the system's.
    private final class Ear: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var opening: CheckedContinuation<Void, any Error>?
        private var loss: RoomLoss?

        func open(_ task: URLSessionWebSocketTask) async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (wake: CheckedContinuation<Void, any Error>) in
                    lock.withLock { opening = wake }
                    task.resume()
                }
            } onCancel: { task.cancel() }
        }
        private func opened(_ result: Result<Void, any Error>) {
            let wake = lock.withLock { let wake = opening; opening = nil; return wake }
            wake?.resume(with: result)
        }

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) { opened(.success(())) }
        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
            lock.withLock { loss = .closed(closeCode.rawValue, reason.map { String(decoding: $0, as: UTF8.self) } ?? "") }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            // Turned away before it was one.
            let code = (task.response as? HTTPURLResponse)?.statusCode
            opened(.failure(code.map { $0 == 101 ? .lost : .answered($0) } ?? RoomLoss.lost))
            lock.withLock { if loss == nil { loss = .lost } }
        }
        /// What was heard last can come a moment before why.
        func end(of task: URLSessionWebSocketTask) async -> RoomLoss {
            for _ in 0..<20 {
                if let loss = lock.withLock({ loss }) { return loss }
                if task.closeCode != .invalid { return .closed(task.closeCode.rawValue, task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? "") }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return .lost
        }
    }
}
