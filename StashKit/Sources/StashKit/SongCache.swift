import Foundation

/// The songs that streamed lately, part by part, so they play again without data (Android's Song cache). It lives where iOS may clear it
/// when the phone is full, and Stash keeps it under the listener's own limit.
public actor SongCache {
    private let folder: URL
    /// The most it holds, in bytes. The songs that weren't played for longest go first.
    public private(set) var limit: Int
    /// What each song takes, once it has been counted.
    private var sizes: [String: Int]?
    /// The songs being played or got ready: they stay, whatever they take.
    private var inUse: [String: Int] = [:]

    public init(folder: URL, limit: Int) {
        self.folder = folder
        self.limit = limit
    }

    /// A song's sound as it is kept: how it is laid out, and what it is.
    struct Kept: Codable, Equatable, Sendable {
        var plan: SoundPlan
        var about: SoundAbout
        /// The best that was asked for when it was found.
        var settles = 0
    }

    /// How good a sound is, or one that is asked for, to compare the two.
    static func rank(_ about: SoundAbout) -> Int { about.source == "youtube" ? 0 : about.codec != "FLAC" ? 1 : about.bitDepth ?? 16 > 16 ? 3 : 2 }
    static func rank(_ choice: DownloadChoice) -> Int { choice.quality == .youtube ? 0 : choice.quality == .aac ? 1 : choice.hiRes ? 3 : 2 }

    /// The best sound of a song that is here whole: [song] is what its keys begin with. [least]: one that has to be at least that good, or the
    /// best there was when that was asked for; nil: whatever is here.
    func whole(_ song: String, least: Int?) -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(song + ".") }.compactMap { name in sound(name).map { (name, max(Self.rank($0.about), least == nil ? 0 : $0.settles), Self.rank($0.about)) } }
            .filter { least == nil || $0.1 >= least! }.sorted { $0.2 > $1.2 }.first { isWhole($0.0) }?.0
    }

    private func home(_ key: String) -> URL { folder.appendingPathComponent(key, isDirectory: true) }
    private func file(_ key: String, _ part: Int) -> URL { home(key).appendingPathComponent(String(part)) }
    private func planFile(_ key: String) -> URL { home(key).appendingPathComponent("plan.json") }

    func sound(_ key: String) -> Kept? { (try? Data(contentsOf: planFile(key))).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } }

    /// Whether the whole song is here.
    public func isWhole(_ key: String) -> Bool {
        guard let kept = sound(key), let here = try? FileManager.default.contentsOfDirectory(atPath: home(key).path) else { return false }
        let names = Set(here)
        return kept.plan.parts.indices.allSatisfy { names.contains(String($0)) }
    }

    func part(_ key: String, _ n: Int) -> Data? { try? Data(contentsOf: file(key, n)) }

    /// Keeps a new layout. Parts of another one don't fit it.
    func keep(_ sound: Kept, as key: String) {
        let known = self.sound(key)
        guard known != sound else { return }
        if known?.plan != sound.plan { remove(key) }
        guard limit > 0, let data = try? JSONEncoder().encode(sound) else { return }
        try? FileManager.default.createDirectory(at: home(key), withIntermediateDirectories: true)
        write(data, to: planFile(key), of: key)
    }

    /// False when it isn't kept: then whoever fetched it has the only copy.
    func keep(_ data: Data, as part: Int, of key: String) -> Bool {
        guard limit > 0, FileManager.default.fileExists(atPath: planFile(key).path) else { return false }
        defer { trim() }
        return write(data, to: file(key, part), of: key)
    }

    @discardableResult
    private func write(_ data: Data, to file: URL, of key: String) -> Bool {
        count()
        // One that can't be written, on a full phone, is only fetched again.
        guard (try? data.write(to: file, options: .atomic)) != nil else { return false }
        sizes?[key, default: 0] += data.count
        return true
    }

    // MARK: Room

    /// A song is played from here on: it is the newest, and stays as long as it plays.
    func hold(_ key: String) {
        inUse[key, default: 0] += 1
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: planFile(key).path)
    }

    func letGo(_ key: String) {
        inUse[key] = inUse[key].flatMap { $0 > 1 ? $0 - 1 : nil }
        trim()
    }

    /// How many bytes the songs take.
    public func size() -> Int {
        count()
        return sizes?.values.reduce(0, +) ?? 0
    }

    public func setLimit(_ bytes: Int) {
        limit = bytes
        trim()
    }

    /// Forgets every song but the one that plays.
    public func clear() {
        count()
        for key in (sizes ?? [:]).keys where inUse[key] == nil { remove(key) }
    }

    private func count() {
        guard sizes == nil else { return }
        var found: [String: Int] = [:]
        for home in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            let files = (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            found[home.lastPathComponent] = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        sizes = found
    }

    private func remove(_ key: String) {
        try? FileManager.default.removeItem(at: home(key))
        sizes?[key] = nil
    }

    private func trim() {
        guard size() > limit else { return }
        func played(_ key: String) -> Date { ((try? FileManager.default.attributesOfItem(atPath: planFile(key).path))?[.modificationDate] as? Date) ?? .distantPast }
        for (key, _) in (sizes ?? [:]).keys.filter({ inUse[$0] == nil }).map({ ($0, played($0)) }).sorted(by: { $0.1 < $1.1 }) {
            guard size() > limit else { return }
            remove(key)
        }
    }
}
