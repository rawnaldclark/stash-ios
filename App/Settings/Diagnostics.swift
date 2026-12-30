import MetricKit
import Network
import StashKit
import UIKit

/// Crashes of Stash as iOS tells them at the next start. They stay on this phone until the listener shares one (Android's CrashFileStore).
final class Crashes: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = Crashes(folder: .applicationSupportDirectory.appending(path: "Stash/crashes"))
    private static let kept = 5
    private let folder: URL

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: From iOS

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for crash in payload.crashDiagnostics ?? [] { keep(Self.text(crash, payload.timeStampEnd), at: payload.timeStampEnd) }
        }
    }

    private static func text(_ crash: MXCrashDiagnostic, _ time: Date) -> String {
        let about = crash.metaData, stacks = crash.callStackTree.jsonRepresentation()
        var lines = ["Told by iOS at \(time.ISO8601Format())", "Stash \(crash.applicationVersion) (\(about.applicationBuildVersion)), \(about.osVersion), \(about.deviceType)"]
        let numbers: [(String, NSNumber?)] = [("signal", crash.signal), ("exception", crash.exceptionType), ("code", crash.exceptionCode)]
        lines += numbers.compactMap { name, value in value.map { "\(name) \($0)" } }
        if let reason = crash.terminationReason { lines.append(reason) }
        if let message = crash.exceptionReason?.composedMessage { lines.append(message) }
        lines.append(Crash.calls(stacks) ?? String(decoding: stacks.prefix(20_000), as: UTF8.self))
        return lines.joined(separator: "\n")
    }

    // MARK: Kept here

    func keep(_ text: String, at time: Date) {
        let name = "crash-\(time.ISO8601Format().replacingOccurrences(of: ":", with: "-")).txt"
        try? Data(Report.clean(text).utf8).write(to: folder.appending(path: name), options: .atomic)
        for old in files.dropFirst(Self.kept) { try? FileManager.default.removeItem(at: old) }
        Journal.shared.note("app", "iOS told of a crash")
    }

    /// The newest first.
    var files: [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    // MARK: How the last run ended

    private var marker: URL { folder.appending(path: "on-screen") }

    /// Whether Stash is on the screen now. Left standing when it ends there: by a crash, or with the phone.
    var isOnScreen: Bool {
        get { FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) }
        set { if newValue { try? Data().write(to: marker) } else { try? FileManager.default.removeItem(at: marker) } }
    }
}

/// What "Share diagnostics" shows and shares (Android's DiagnosticsBundleBuilder): this phone's Stash, and what it did lately. An account is
/// connected or not, never named.
@MainActor
struct Diagnostics {
    let library: Library
    let accounts: Accounts
    let sync: SyncModel
    let downloads: Downloads
    let settings: DownloadSettings
    var journal = Journal.shared
    var crashes = Crashes.shared

    /// How much of the log the page shows. What is shared has all of it.
    static let shownLines = 200

    nonisolated static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    nonisolated static let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    /// "iPhone17,3"
    nonisolated static let model: String = {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    /// The report, as the page shows it and as it is shared.
    func report() async -> (shown: String, shared: String) {
        let parts = [
            Report.Part("Stash", await phone()), .init("Connection", await connection()), .init("Library", await songs()), .init("Recent sync history", await syncs()),
            .init("Downloads", queue()), .init("Settings", choices()), .init("Recent crash reports", crashReports()),
        ]
        let log = journal.text(), lines = Self.shownLines
        return await Task.detached {
            (shown: Report.text(parts + [.init("Recent log (last \(lines) lines; the shared file has all of it)", Report.tail(log, lines))]),
             shared: Report.text(parts + [.init("Log", log)]))
        }.value
    }

    private func phone() async -> String {
        let free = (try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        let refresh = switch UIApplication.shared.backgroundRefreshStatus {
        case .available: "on"
        case .denied: "off"
        default: "not allowed on this phone"
        }
        return """
        Time: \(Date().ISO8601Format())
        Stash: \(Self.version) (\(Self.build))
        Phone: \(Self.model), iOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        Free space: \(free?.formatted(.byteCount(style: .file)) ?? "?")
        Background App Refresh: \(refresh)
        Low Power Mode: \(Self.on(ProcessInfo.processInfo.isLowPowerModeEnabled))
        """
    }

    private func connection() async -> String {
        let services = Service.allCases.map { service in
            let state = switch accounts.state(service) {
            case .signedOut: "not connected"
            case .connecting: "connecting"
            case .connected: "connected"
            case .expired: "sign-in expired"
            }
            return "\(service.name): \(state)"
        }
        return (services + ["Tidal downloads: \(settings.source == nil ? "not in this build" : settings.today() ?? "in this build")", "Network: \(await Self.network())"]).joined(separator: "\n")
    }

    private func songs() async -> String {
        let tracks = library.tracks, files = library.musicFiles
        let missing = await Task.detached { tracks.filter { !FileManager.default.fileExists(atPath: files.music($0.fileName).path(percentEncoded: false)) }.count }.value
        let byKind: [String: [Playlist]] = Dictionary(grouping: sync.own + sync.followed + sync.playlists) { "\($0.service) \($0.kind.rawValue)" }
        var lines = ["Songs: \(tracks.count), liked \(tracks.filter(\.isLiked).count), file missing \(missing)"]
        for kind in byKind.keys.sorted() {
            let lists = byKind[kind] ?? [], isOn = lists.filter(\.isOn).count, unread = lists.filter { $0.syncedAt == nil }.count
            lines.append("\(kind): \(lists.count), on this phone \(isOn), not read yet \(unread)")
        }
        return lines.joined(separator: "\n")
    }

    private func syncs() async -> String {
        await sync.history().prefix(10).map { run in
            let line = "\(run.started.ISO8601Format()) \(run.outcome.rawValue), \(run.newSongs) new songs, \(run.playlists) playlists, \(Int(run.finished.timeIntervalSince(run.started))) s"
            return line + (run.detail.map { "\n    " + $0.replacingOccurrences(of: "\n", with: "\n    ") } ?? "")
        }.joined(separator: "\n")
    }

    private func queue() -> String {
        let failed = downloads.ended.compactMap { item -> String? in
            guard case .failed(let why) = item.state else { return nil }
            return "- \(item.song.song.artists.joined(separator: ", ")) - \(item.song.song.title) [\(why)]"
        }
        return ([downloads.summary] + failed.prefix(20)).joined(separator: "\n")
    }

    private func choices() -> String {
        let choice = settings.asked
        return """
        Downloads: \(settings.summary)
        Tidal AAC when no FLAC: \(Self.on(choice.aacWhenNoFlac))
        YouTube when Tidal hasn't got it: \(Self.on(choice.youtubeFallback))
        Auto-sync: \(sync.schedule.summary), \(sync.schedule.daysLine)
        """
    }

    private func crashReports() -> String {
        crashes.files.prefix(3).compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n\n")
    }

    private static func on(_ isOn: Bool) -> String { isOn ? "on" : "off" }

    private nonisolated static func network() async -> String {
        for await path in NWPathMonitor() {
            guard path.status == .satisfied else { return "none" }
            let kind = path.usesInterfaceType(.wifi) ? "Wi-Fi" : path.usesInterfaceType(.cellular) ? "mobile data" : "other"
            return kind + (path.isExpensive && kind == "Wi-Fi" ? " (a hotspot)" : "") + (path.isConstrained ? ", Low Data Mode" : "")
        }
        return "?"
    }
}
