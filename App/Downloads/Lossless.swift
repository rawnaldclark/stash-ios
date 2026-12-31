import CryptoKit
import Foundation
import Observation
import StashKit

extension Lossless {
    /// The one this build was given: where Stash's signed config is and the key that checks it are put in when the app is built. A build
    /// without them has no Tidal, and downloads from YouTube alone.
    static func built(send: @escaping Send, info: [String: Any] = Bundle.main.infoDictionary ?? [:]) -> Lossless? {
        guard let address = (info["StashConfigURL"] as? String).flatMap({ URL(string: $0) }), address.scheme == "https",
              let key = info["StashConfigKey"] as? String, !key.isEmpty else { return nil }
        // In the Keychain, which outlives the app: taking Stash off the phone and putting it back gives no new allowance.
        let store = Keychain(service: "app.stashfm.ios.stash")
        let new = StashTidal.newInstall(), install: @Sendable () -> String = { Self.install(in: store, new: new) }
        let version = info["CFBundleShortVersionString"] as? String ?? "0"
        let tools = StashTidal.Tools(send: send, verify: verify, kept: { try? store.read("config") }, keep: { data in _ = try? store.save(data, as: "config") },
                                     keptPass: { try? store.read("pass") },
                                     keepPass: { data in if let data { _ = try? store.save(data, as: "pass") } else { _ = try? store.remove("pass") } })
        let tidal = StashTidal(config: address, key: key, install: install, agent: "Stash/\(version) (iPhone)", tools: tools)
        return Lossless(find: { try await tidal.find($0) }, sound: { try await tidal.sound(of: $0, $1) }, pieces: { url in
            let (data, response) = try await send(URLRequest(url: url, timeoutInterval: 20))
            guard response.statusCode == 200 else { throw ServiceProblem.refused(response.statusCode) }
            return String(decoding: data, as: UTF8.self)
        }, allowance: { asking in
            if asking { _ = try? await tidal.askAllowance() }
            return await tidal.allowance
        }, checkPage: { Included.tidalCheck ? await tidal.checkPage() : nil }, register: { try await tidal.register(solved: $0) })
    }

    /// This install's id: the one in [store], or [new] where there is none. One that can't be read yet, as before the first unlock after a
    /// restart of the phone, isn't written over: it is read again the next time it is needed.
    static func install(in store: SignInStore, new: String) -> String {
        do {
            if let kept = try store.read("install") { return String(decoding: kept, as: UTF8.self) }
            try store.save(Data(new.utf8), as: "install")
        } catch {}
        return new
    }

    /// Whether [signature] is the key's own over [bytes] (ECDSA, P-256, SHA-256).
    static let verify: StashConfig.Verify = { bytes, signature, point in
        guard let key = try? P256.Signing.PublicKey(x963Representation: point),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: signature) else { return false }
        return key.isValidSignature(signature, for: bytes)
    }
}

/// What the listener wants downloads to be (Settings › Audio & Quality), and how much of the day's Tidal allowance is used.
@MainActor @Observable
final class DownloadSettings {
    var choice: DownloadChoice { didSet { if choice != oldValue { save() } } }
    private(set) var allowance: Allowance?
    /// The quick check of Stash's Tidal, while this phone should pass it; why the last try gave nothing; and whether it is being handed in.
    private(set) var checkPage: URL?
    private(set) var checkProblem: String?
    private(set) var isChecking = false
    /// Nil in a build without Stash's Tidal: every download is from YouTube, and there is nothing to choose.
    @ObservationIgnored let source: Lossless?
    @ObservationIgnored private let defaults: UserDefaults

    init(source: Lossless?, defaults: UserDefaults = .standard) {
        self.source = source
        self.defaults = defaults
        choice = Self.kept(in: defaults)
    }

    /// Reads the choices again: see `StashApp.openAgain`.
    func read() { choice = Self.kept(in: defaults) }

    private static func kept(in defaults: UserDefaults) -> DownloadChoice {
        var choice = DownloadChoice()
        if let quality = defaults.string(forKey: "downloadQuality").flatMap(DownloadChoice.Quality.init) { choice.quality = quality }
        for (key, part) in switches where defaults.object(forKey: key) != nil { choice[keyPath: part] = defaults.bool(forKey: key) }
        return choice
    }

    private static let switches: [(String, WritableKeyPath<DownloadChoice, Bool>)] =
        [("downloadHiRes", \.hiRes), ("downloadTidalAac", \.aacWhenNoFlac), ("downloadYouTubeFallback", \.youtubeFallback)]

    private func save() {
        defaults.set(choice.quality.rawValue, forKey: "downloadQuality")
        for (key, part) in Self.switches { defaults.set(choice[keyPath: part], forKey: key) }
    }

    /// What a download asks for now.
    var asked: DownloadChoice { source == nil ? DownloadChoice(quality: .youtube) : choice }

    func heard(_ allowance: Allowance?) { if let allowance { self.allowance = allowance } }

    /// Asks the source, for the page that shows it.
    func askAllowance() async { heard(await source?.allowance(true)) }

    /// Asks whether there is a check to pass. Not while one is being handed in.
    func lookForCheck() async {
        guard !isChecking else { return }
        let page = await source?.checkPage()
        if !isChecking { checkPage = page }
    }

    /// The listener has solved the check.
    func pass(_ token: String) async {
        guard let source, !isChecking else { return }
        (isChecking, checkProblem) = (true, nil)
        do {
            try await source.register(token)
            checkPage = nil
        } catch { checkProblem = (error as? StashPass.Problem)?.words ?? "Something went wrong. Try again." }
        isChecking = false
    }

    /// Settings' own row: "Lossless · Hi-Res".
    var summary: String {
        switch asked.quality {
        case .lossless: "Lossless · \(choice.hiRes ? "Hi-Res" : "CD")"
        case .aac: "AAC 320"
        case .youtube: "From YouTube"
        }
    }

    /// "Tidal today: 212 / 300 · resets 8:00 PM", as Android says it; nil while nothing is known.
    func today(at now: Date = Date()) -> String? {
        guard let allowance else { return nil }
        guard let limit = allowance.limit else { return "Tidal today: Unlimited (supporter)" }
        // A day that has ended since reads nothing used, and ends at the same hour.
        var (used, resets) = (allowance.used, allowance.resetsAt)
        if resets <= now { (used, resets) = (0, resets.addingTimeInterval((now.timeIntervalSince(resets) / 86_400).rounded(.down) * 86_400 + 86_400)) }
        return "Tidal today: \(used) / \(limit) · resets \(resets.formatted(date: .omitted, time: .shortened))"
    }
}
