import Foundation

/// Backups that make themselves (Android's AutoBackups): how often, into which folder, and what has become of them. The newest seven stay. Only a file that this copy of Stash saved
/// itself is ever thrown away: not one that merely looks like a backup, not another phone's in the same folder, and not one that was saved by hand.
public struct AutoBackup: Codable, Equatable, Sendable {
    public enum Every: String, Codable, Sendable, CaseIterable {
        case day, week
        var days: Int { self == .day ? 1 : 7 }
    }

    /// Why the last one isn't there.
    public enum Problem: String, Codable, Sendable {
        /// The folder is gone, or Stash may not write to it any more: only picking one again helps.
        case folder
        /// No space, say: the next try may work.
        case notSaved
    }

    /// How many stay in the folder.
    public static let kept = 7

    /// Nil while they are off.
    public private(set) var every: Every?
    /// The folder, as iOS remembers one that was picked. Kept while they are off, so turning them on again asks for nothing.
    public private(set) var folder: Data?
    public private(set) var folderName: String?
    public private(set) var savedAt: Date?
    public private(set) var problem: Problem?
    /// Those Stash saved in this folder and still keeps, the oldest first.
    public private(set) var files: [String] = []
    private var triedAt: Date?

    public init() {}

    /// False, and nothing changes, while there is no folder to save to.
    public mutating func turn(_ every: Every?) -> Bool {
        if every != nil, folder == nil || problem == .folder { return false }
        self.every = every
        return true
    }

    /// Another folder starts anew: what is in the one before stays there, and is no longer Stash's to tidy up.
    public mutating func use(_ folder: Data, name: String, isSame: Bool, every: Every) {
        if !isSame { (files, savedAt) = ([], nil) }
        (self.folder, folderName, self.every, problem, triedAt) = (folder, name, every, nil, nil)
    }

    /// iOS wants to remember the same folder in new words.
    public mutating func remember(_ folder: Data) { self.folder = folder }

    /// Whether one is to be made now. It is made when the listener opens Stash, so days count and not hours: at 8 today and at half past 7 tomorrow makes two.
    public func isDue(at now: Date, _ calendar: Calendar = .current) -> Bool {
        guard let every, folder != nil else { return false }
        // What didn't work is tried again, but not each time that Stash is opened.
        if problem != nil, let triedAt, abs(now.timeIntervalSince(triedAt)) < 3600 { return false }
        guard let savedAt else { return true }
        // A clock that was put back a long way doesn't end them.
        return abs(calendar.dateComponents([.day], from: calendar.startOfDay(for: savedAt), to: calendar.startOfDay(for: now)).day ?? every.days) >= every.days
    }

    /// The new one is there. Returns those that are too many now.
    public mutating func saved(_ file: String, at now: Date) -> [String] {
        files.append(file)
        (savedAt, triedAt, problem) = (now, now, nil)
        let old = Array(files.dropLast(Self.kept))
        files = files.suffix(Self.kept)
        return old
    }

    public mutating func failed(_ problem: Problem, at now: Date) { (self.problem, triedAt) = (problem, now) }

    /// "stash-backup-2026-12-26-0312", in the phone's own time: sorted by name, they are sorted by age. One that is there already is never written over.
    public static func name(at now: Date, _ zone: TimeZone = .current, isTaken: (String) -> Bool = { _ in false }) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let t = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: now)
        let name = String(format: "stash-backup-%04d-%02d-%02d-%02d%02d", t.year ?? 0, t.month ?? 0, t.day ?? 0, t.hour ?? 0, t.minute ?? 0)
        return ([name] + (2...99).lazy.map { "\(name)-\($0)" }).map { "\($0).stashbackup" }.first { !isTaken($0) } ?? "\(name)-\(UUID().uuidString).stashbackup"
    }
}
