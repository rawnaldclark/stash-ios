import Foundation
import Observation
import Security
import StashKit

/// The services Stash signs in to.
enum Service: String, CaseIterable, Identifiable {
    case spotify, youtubeMusic
    var id: Self { self }
    var name: String { self == .spotify ? "Spotify" : "YouTube Music" }
}

/// Where the sign-ins are kept: the Keychain, or memory in tests.
protocol SignInStore {
    /// Nil when nothing is kept under [name]. Throws when that can't be told, as before the first unlock after a restart of the phone.
    func read(_ name: String) throws -> Data?
    func save(_ data: Data, as name: String) throws
    func remove(_ name: String) throws
}

/// The phone's Keychain. Sign-ins stay on this phone (no iCloud, not in backups restored elsewhere), and can be read while it
/// is locked, for syncs in the background.
struct Keychain: SignInStore {
    struct Failure: Error { let status: OSStatus }
    var service = "app.stashfm.ios.accounts"

    private func item(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: name]
    }

    func read(_ name: String) throws -> Data? {
        var query = item(name), found: CFTypeRef?
        query[kSecReturnData] = true
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
        return found as? Data
    }

    func save(_ data: Data, as name: String) throws {
        let values: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(item(name) as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item(name).merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove(_ name: String) throws {
        let status = SecItemDelete(item(name) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

/// The connected accounts, as the screens see them.
@MainActor @Observable
final class Accounts {
    enum State: Equatable { case signedOut, connecting, connected(AccountProfile), expired(AccountProfile) }
    struct Problem: Equatable { let title, message: String }

    /// A service, signed in with a secret. Throws when it can't be one of that service's.
    typealias Make = @Sendable (Service, String) throws -> any MusicService

    private struct SignIn: Codable, Equatable {
        var secret: String
        var profile: AccountProfile
        var expired = false
        /// The account that was connected before, for as long as it isn't known whose this sign-in is.
        var before: AccountProfile?
        /// The profile of the account that is in use, where that isn't its own, and what it is called.
        var identity: ProfileIdentity?
        var identityName: String?

        /// As the screens name it.
        var shown: AccountProfile { AccountProfile(id: identity?.page ?? profile.id, name: identityName ?? profile.name) }
    }

    private(set) var states: [Service: State] = [:]
    /// Told when another account or profile is in use for a service, or none is any more.
    @ObservationIgnored var onChange: (Service) -> Void = { _ in }
    /// Why the last sign-in or sign-out didn't work, for an alert.
    var problem: Problem?

    @ObservationIgnored private var signIns: [Service: SignIn] = [:]
    /// Those not read from the Keychain yet.
    @ObservationIgnored private var unread = Set(Service.allCases)
    /// One for each sign-in, for as long as it lasts: Spotify turns away one that asks for a new token too often, and this one still has its own.
    @ObservationIgnored private var clients: [Service: any MusicService] = [:]
    @ObservationIgnored private let store: SignInStore
    @ObservationIgnored private let isFresh: Bool
    @ObservationIgnored private let make: Make

    /// [isFresh]: Stash has just been put on this phone.
    init(store: SignInStore = Keychain(), isFresh: Bool, make: @escaping Make = { try Accounts.make($0, $1) }) {
        self.store = store
        self.isFresh = isFresh
        self.make = make
        open()
    }

    /// Reads the sign-ins that couldn't be read before: see `StashApp.openAgain`.
    func open() {
        for s in unread {
            do {
                // The Keychain outlives a deleted app: a fresh install starts signed out.
                if isFresh { try store.remove(s.rawValue) }
                signIns[s] = try store.read(s.rawValue).flatMap { try? JSONDecoder().decode(SignIn.self, from: $0) }
                unread.remove(s)
                show(s)
            } catch {}
        }
    }

    func state(_ service: Service) -> State { states[service] ?? .signedOut }

    /// Signs in with Spotify's `sp_dc` cookie, or YouTube's whole cookie header. Nothing is saved until the service has taken it,
    /// and another account never silently replaces the one that's there.
    func connect(_ service: Service, with secret: String) async {
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !secret.isEmpty, state(service) != .connecting else { return }
        states[service] = .connecting
        defer { show(service) }
        do {
            let client = try make(service, secret)
            var who = AccountProfile(id: "", name: "")
            do { who = try await Self.found { try await client.profile() } } catch {
                // Spotify took the sign-in and only couldn't say whose it is: it is kept, as on Android, and `check` asks again.
                guard await client.isSignedIn else { throw error }
            }
            let old = signIns[service].map { $0.before ?? $0.profile }
            if isAnother(who, than: old, service) { return }
            // The same account again goes on with the profile it had.
            let had = signIns[service]
            try keep(SignIn(secret: secret, profile: who, before: who.name.isEmpty ? old : nil, identity: had?.identity, identityName: had?.identityName), for: service)
            clients[service] = client.acting(as: had?.identity)
            Journal.shared.note("accounts", "\(service.name) connected\(who.name.isEmpty ? ", without a name" : "")")
            onChange(service)
        } catch {
            Journal.shared.note("accounts", "\(service.name) didn't connect: \(Journal.words(error))")
            problem = Problem(title: "\(service.name) isn't connected", message: Self.explain(error, service))
        }
    }

    func disconnect(_ service: Service) {
        do {
            try store.remove(service.rawValue)
            signIns[service] = nil
            clients[service] = nil
            unread.remove(service)
            Journal.shared.note("accounts", "\(service.name) disconnected")
            onChange(service)
        } catch { problem = Problem(title: "\(service.name) is still connected", message: "The sign-in couldn't be removed from this phone. Try again.") }
        show(service)
    }

    // MARK: Profiles

    /// The profiles of the account on [service], each with a library of its own. Nil when they couldn't be read.
    func profiles(of service: Service) async -> [ServiceProfile]? {
        guard let found = try? await client(service)?.profiles() else { return nil }
        // An account that is connected has at least its own.
        return found.isEmpty && service == .youtubeMusic ? nil : found
    }

    /// The profile in use where that isn't the account's own.
    func identity(_ service: Service) -> ProfileIdentity? { signIns[service]?.identity }

    /// What the account or profile in use is called.
    func name(_ service: Service) -> String { signIns[service]?.shown.name ?? "" }

    /// Uses another of the account's profiles from now on; nil is its own.
    func use(_ identity: ProfileIdentity?, named name: String?, of service: Service) {
        guard var signIn = signIns[service], signIn.identity != identity else { return }
        signIn.identity = identity
        signIn.identityName = identity == nil ? nil : name
        do { try keep(signIn, for: service) } catch {
            problem = Problem(title: "That couldn't be saved", message: "The profile couldn't be saved on this phone. Try again.")
            return
        }
        clients[service] = clients[service]?.acting(as: identity)
        Journal.shared.note("accounts", "\(service.name): \(identity == nil ? "the account's own profile" : "another of its profiles") is in use")
        show(service)
        onChange(service)
    }

    /// Who is signed in to [service], as one name for the same account each time: empty while that isn't known, and nil when nobody is.
    func account(_ service: Service) -> String? {
        guard let signIn = signIns[service] else { return nil }
        // Another account's playlists would be taken for those of the one that was here before.
        if signIn.before != nil { return "" }
        return signIn.identity?.page ?? (signIn.profile.id.isEmpty ? signIn.profile.name : signIn.profile.id)
    }

    /// Whether [who] is another account than [old], as far as both are known. Says so then.
    private func isAnother(_ who: AccountProfile, than old: AccountProfile?, _ service: Service) -> Bool {
        guard let old, !old.id.isEmpty, !who.id.isEmpty, !old.isSameAccount(as: who) else { return false }
        Journal.shared.note("accounts", "\(service.name): that was another account's sign-in")
        problem = Problem(title: "That's a different account", message: "Stash is connected to \(service.name) as \(old.name), but you signed in as \(who.name). Nothing was changed. To switch, disconnect \(old.name) first.")
        return true
    }

    /// Asks each connected service whether the sign-in still works. Only a clear no makes it expired: being offline doesn't.
    func check(_ services: [Service] = Service.allCases) async {
        for service in services {
            guard let asked = signIns[service], !asked.expired, state(service) != .connecting else { continue }
            var signIn = asked
            do {
                guard let client = client(service) else { throw ServiceProblem.signedOut }
                let who = try await client.profile()
                // Only a name that was missing is new.
                guard signIn.profile.name.isEmpty else { continue }
                (signIn.profile, signIn.before) = (who, nil)
            } catch ServiceProblem.signedOut { signIn.expired = true } catch { continue }
            // Unless it was disconnected or signed in again meanwhile.
            guard signIns[service] == asked, state(service) != .connecting else { continue }
            // Turned away now, as it would have been when it was made: the account that was here still needs a sign-in of its own.
            if let old = asked.before, isAnother(signIn.profile, than: old, service) { signIn = SignIn(secret: "", profile: old, expired: true) }
            if signIn.expired {
                Journal.shared.note("accounts", "\(service.name): the sign-in no longer works")
                clients[service] = nil
            }
            try? keep(signIn, for: service)
            show(service)
            if signIn.profile != asked.profile { onChange(service) }
        }
    }

    /// Asks whose a sign-in is before a sync uses it, where that isn't known yet: another account's sync would take this one's playlists
    /// away. False when it can't be used.
    func isReady(_ service: Service) async -> Bool {
        guard signIns[service]?.before != nil else { return true }
        await check([service])
        return client(service) != nil
    }

    /// The service, signed in: the same one each time. Nil when it isn't connected, or its sign-in no longer works.
    func client(_ service: Service) -> (any MusicService)? {
        guard let signIn = signIns[service], !signIn.expired else { return nil }
        if clients[service] == nil { clients[service] = try? make(service, signIn.secret).acting(as: signIn.identity) }
        return clients[service]
    }

    private func keep(_ signIn: SignIn, for service: Service) throws {
        try store.save(JSONEncoder().encode(signIn), as: service.rawValue)
        signIns[service] = signIn
        unread.remove(service)
    }

    private func show(_ service: Service) {
        states[service] = signIns[service].map { $0.expired ? .expired($0.shown) : .connected($0.shown) } ?? .signedOut
    }

    /// Asks again a few times when the network can't find or keep the service: giving up at once costs the user another password and another bot check.
    private static func found<T>(_ ask: () async throws -> T) async throws -> T {
        for wait in [1, 2, 4] {
            do { return try await ask() } catch let problem as URLError where [.cannotFindHost, .dnsLookupFailed, .cannotConnectToHost, .networkConnectionLost].contains(problem.code) {
                try await Task.sleep(for: .seconds(wait))
            }
        }
        return try await ask()
    }

    private static func explain(_ error: Error, _ service: Service) -> String {
        switch error {
        case ServiceProblem.signedOut: "\(service.name) didn't accept the sign-in. Try signing in again."
        case ServiceProblem.refused(let code): "\(service.name) refused the request (error \(code)). Try again in a while."
        case ServiceProblem.unreadable: "\(service.name) answered in a way Stash doesn't understand. Try again in a while."
        case is URLError: "\(service.name) couldn't be reached. Check your connection and try again."
        default: "The sign-in couldn't be saved on this phone. Try again."
        }
    }

    /// Keeps no cookies and no cache: each request carries only what it was given.
    nonisolated private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    nonisolated static func make(_ service: Service, _ secret: String) throws -> any MusicService {
        let send = Journal.shared.noting(service.name) { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ServiceProblem.unreadable }
            return (data, http)
        }
        switch service {
        case .spotify:
            // Pasted with its name, or with a line break inside: not a cookie value.
            let value = secret.hasPrefix("sp_dc=") ? String(secret.dropFirst(6)) : secret
            guard !value.contains(where: { $0.isWhitespace || $0 == ";" }) else { throw ServiceProblem.signedOut }
            return SpotifyClient(cookie: value, send: send)
        case .youtubeMusic:
            guard let cookies = YouTubeCookies(secret) else { throw ServiceProblem.signedOut }
            return YouTubeMusicClient(cookies: cookies, send: send)
        }
    }
}
