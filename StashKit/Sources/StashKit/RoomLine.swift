import Foundation

/// Why a connection to a room is over: the server's answer instead of a socket, a socket that was closed, or neither.
public enum RoomLoss: Error, Equatable, Sendable {
    case answered(Int), closed(Int, String), lost
}

/// An open socket. The app gives URLSession's; tests give their own.
@MainActor public protocol RoomSocket: AnyObject {
    func send(_ text: String)
    /// The next message. Throws `RoomLoss`.
    func next() async throws -> String
    func leave()
}

/// The clock and the pauses, so that tests needn't wait.
public struct RoomClock: Sendable {
    /// Milliseconds that only go up.
    public let now: @Sendable () -> Int
    public let wait: @Sendable (Int) async throws -> Void
    public init(now: @escaping @Sendable () -> Int, wait: @escaping @Sendable (Int) async throws -> Void) { (self.now, self.wait) = (now, wait) }
    public static let usual = RoomClock(now: { Int(ProcessInfo.processInfo.systemUptime * 1000) }, wait: { try await Task.sleep(nanoseconds: UInt64(max(0, $0)) * 1_000_000) })
}

/// One phone's connection to a room (Android's RoomClient). It says hello first each time, and when it drops it comes back by itself, a little later each time, for two minutes.
@MainActor
public final class RoomLine {
    public enum Event: Equatable, Sendable {
        case connected
        /// [at]: when it came, on this phone's clock.
        case news(RoomNews, at: Int)
        case dropped
        /// For good.
        case over(Reason)
    }
    /// [update], [key] and [booted] are how a public session turns a phone away.
    public enum Reason: Equatable, Sendable { case ended, full, gaveUp, replaced, update, key, booted }
    public typealias Dial = @MainActor (URL) async throws -> any RoomSocket

    public let events: AsyncStream<Event>
    private let tell: AsyncStream<Event>.Continuation
    private let dial: Dial
    private let path: String
    private let hello: @MainActor () -> RoomWord
    private let clock: RoomClock
    private let jitter: @Sendable () -> Double
    private var socket: (any RoomSocket)?
    private var work: Task<Void, Never>?
    /// The site that is asked: when one can't be reached at all, the other is tried.
    private var site = 0

    static let pauses = [1_000, 2_000, 4_000, 8_000, 15_000], patience = 120_000, healthy = 5_000

    /// [hello] is asked for on every connection, so that it can carry what the room gave last.
    public init(_ code: String, clock: RoomClock = .usual, jitter: @escaping @Sendable () -> Double = { .random(in: 0.8...1.2) }, dial: @escaping Dial, hello: @escaping @MainActor () -> RoomWord) {
        (path, self.clock, self.jitter, self.dial, self.hello) = ("/v1/rooms/\(code)/ws", clock, jitter, dial, hello)
        (events, tell) = AsyncStream.makeStream(of: Event.self)
        work = Task { [weak self] in await self?.run() }
    }

    /// False when there is no connection now.
    @discardableResult
    public func send(_ word: RoomWord) -> Bool {
        guard let socket else { return false }
        socket.send(word.text)
        return true
    }

    public func close() {
        socket?.leave()
        socket = nil
        work?.cancel()
        tell.finish()
    }

    private func run() async {
        var downSince: Int?, tries = 0
        while !Task.isCancelled {
            let (loss, wasHealthy, isBack) = await once()
            if Task.isCancelled { return }
            if let reason = Self.reason(loss, isBack: isBack) {
                tell.yield(.over(reason))
                return tell.finish()
            }
            if wasHealthy { (downSince, tries) = (nil, 0) }
            let since = downSince ?? clock.now()
            downSince = since
            if clock.now() - since >= Self.patience {
                tell.yield(.over(.gaveUp))
                return tell.finish()
            }
            tell.yield(.dropped)
            try? await clock.wait(Int(Double(Self.pauses[min(tries, Self.pauses.count - 1)]) * jitter()))
            tries += 1
        }
    }

    /// One connection from its start to its end.
    private func once() async -> (RoomLoss, wasHealthy: Bool, isBack: Bool) {
        let word = hello(), sites = [StashLinks.site, StashLinks.oldSite]
        var isBack = false
        if case .hello(_, _, let token, _, _) = word { isBack = token != nil }
        guard let url = URL(string: sites[site] + path + (isBack ? "?r=1" : "")) else { return (.lost, false, isBack) }
        var openedAt: Int?
        do {
            let socket = try await dial(url)
            if Task.isCancelled {
                socket.leave()
                return (.lost, false, isBack)
            }
            openedAt = clock.now()
            socket.send(word.text)
            self.socket = socket
            tell.yield(.connected)
            while true {
                let text = try await socket.next(), at = clock.now()
                if let news = RoomNews(text) { tell.yield(.news(news, at: at)) }
            }
        } catch {
            socket = nil
            let loss = error as? RoomLoss ?? .lost
            if openedAt == nil, loss == .lost { site = (site + 1) % sites.count }
            var isHealthy = openedAt.map { clock.now() - $0 >= Self.healthy } ?? false
            // Thrown out for saying too much: not something to come right back from.
            if case .closed(1008...1009, _) = loss { isHealthy = false }
            return (loss, isHealthy, isBack)
        }
    }

    /// Nil when it is worth another try.
    static func reason(_ loss: RoomLoss, isBack: Bool) -> Reason? {
        switch loss {
        case .answered(404), .closed(4000, _), .closed(4404, _): .ended
        case .closed(4409, _): .full
        // For one who comes back it is only that too many sockets are open now.
        case .answered(409): isBack ? nil : .full
        case .closed(4426, _): .update
        case .closed(4401, _): .key
        case .closed(4403, _): .booted
        case .closed(1000, "replaced"): .replaced
        default: nil
        }
    }
}

/// How far the room's clock is from this phone's: the ping with the shortest way there and back in the last five minutes says it (Android's ClockSync).
struct RoomOffset {
    private var samples: [(at: Int, trip: Int, offset: Int)] = []
    private static let window = 5 * 60_000

    mutating func add(sent: Int, room: Int, now: Int) {
        let trip = now - sent
        guard trip >= 0 else { return }
        samples.append((now, trip, room - (sent + trip / 2)))
        samples.removeAll { now - $0.at > Self.window }
    }
    var offset: Int? { samples.min { $0.trip < $1.trip }?.offset }
    func room(at now: Int) -> Int? { offset.map { now + $0 } }
}

/// Keeps a phone where the room is (Android's DriftController): a small gap is closed by playing a little faster or slower, a large one by a jump.
struct RoomDrift {
    enum Act: Equatable { case nothing, speed(Double), jump }
    private var isClosing = false
    private var farSince: Int?
    static let begins = 40, ends = 20, jumps = 1_000, far = 250, farFor = 10_000

    /// [gap]: how far this phone is ahead. [isFar]: it has been well off for ten seconds.
    mutating func look(_ gap: Int, now: Int) -> (act: Act, isFar: Bool) {
        let size = abs(gap)
        farSince = size > Self.far ? farSince ?? now : nil
        let isFar = farSince.map { now - $0 >= Self.farFor } ?? false
        if size > Self.jumps {
            isClosing = false
            return (.jump, isFar)
        }
        if size >= Self.begins || (isClosing && size >= Self.ends) {
            isClosing = true
            return (.speed(1 - min(0.03, max(-0.03, Double(gap) / 2000))), isFar)
        }
        defer { isClosing = false }
        return (isClosing ? .speed(1) : .nothing, isFar)
    }
}
