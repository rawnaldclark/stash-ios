import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A song's sound, as a file to download.
public struct SoundFile: Equatable, Sendable {
    public let url: URL
    public let length: Int?
    /// The video it is from.
    public var video: String?
    /// How loud YouTube says it is.
    public var loudness: Loudness?
    public init(url: URL, length: Int?, video: String? = nil, loudness: Loudness? = nil) { self.url = url; self.length = length; self.video = video; self.loudness = loudness }
    /// YouTube's servers slow down a request for a whole file that doesn't say which bytes it wants.
    public var request: URLRequest {
        var r = URLRequest(url: url, timeoutInterval: 60)
        if let length { r.setValue("bytes=0-\(length - 1)", forHTTPHeaderField: "Range") }
        return r
    }
}

/// Why a song has no file to download. Only the last two pass by themselves.
public enum SoundProblem: Error, Equatable, Sendable {
    /// Nothing on YouTube Music is surely this song.
    case noMatch
    /// YouTube won't play it, in its own words.
    case refused(String)
    /// YouTube asks whether Stash is a bot. It asks that of some songs, on some networks, while others play there.
    case botCheck
    /// YouTube asked Stash to slow down, and is left alone for now.
    case busy
}

/// Finds songs on YouTube Music and where their sound is, signed out: nothing searched for lands in the listener's history. It asks as
/// YouTube's own apps, whose answers carry plain addresses (the desktop's `player.rs`).
public actor YouTubeSound {
    private let send: Send
    private let now: @Sendable () -> Date
    private var visitor: String?
    /// The app that last gave a file goes first.
    private var first = 0
    private var quietUntil = Date.distantPast
    /// The apps whose files of a video were given out since it was last asked for afresh.
    private var gave: [String: [Int]] = [:]
    /// How many songs in a row every app was asked whether it is a bot.
    private var botChecks = 0

    public init(send: @escaping Send, now: @escaping @Sendable () -> Date = { Date() }) {
        self.send = send
        self.now = now
    }

    /// The video that is [song]. One from YouTube Music already is a video.
    public func video(of song: SyncedSong) async throws -> String {
        if song.service == "youtubeMusic", Self.isVideo(song.song.id) { return song.song.id }
        let query = SongMatch.query(song.song)
        // YouTube Music's own "Songs" filter; then everything but listeners' uploads, for a song that is only there as a video.
        for filter in ["EgWKAQIIAWoKEAoQAxAJEAQQBQ%3D%3D", nil] {
            var fields: [String: Any] = ["query": query]
            fields["params"] = filter
            if let found = SongMatch.pick(song.song, from: Self.songs(try await ask(Self.web, "search", fields))) { return found.id }
        }
        throw SoundProblem.noMatch
    }

    /// The best AAC file of a video: the kind iOS plays. [again]: the one it gave before stopped working, or never had all of the song. The
    /// apps that gave nothing yet are asked first then.
    public func file(of video: String, again: Bool = false) async throws -> SoundFile {
        var refusal: String?, asBot = 0, failure: (any Error)?
        let before = again ? gave[video] ?? [] : []
        if !again { gave[video] = nil }
        for n in ([first] + Self.apps.indices.filter({ $0 != first })).filter({ !before.contains($0) }) + before {
            let answer: JSON
            do {
                answer = try await ask(Self.apps[n], "player", ["videoId": video, "contentCheckOk": true, "racyCheckOk": true])
            } catch let error as ServiceProblem { failure = error; continue }
            let status = answer["playabilityStatus"], why = status?["reason"]?.text ?? ""
            if status?["status"]?.text != "OK" {
                if why.lowercased().contains("not a bot") { asBot += 1; continue }
                // The video is gone: the next app would hear the same.
                if status?["status"]?.text == "ERROR" { throw SoundProblem.refused(why) }
                refusal = refusal ?? why
                continue
            }
            guard let file = Self.best(answer), try await givesItsEnd(file) else { continue }
            first = n
            botChecks = 0
            if gave.count > 100 { gave = [:] }
            gave[video] = before.filter { $0 != n } + [n]
            return file
        }
        if asBot == Self.apps.count {
            // The next song may well play. After three in a row YouTube is left alone for four minutes.
            botChecks += 1
            if botChecks == 3 { (botChecks, quietUntil) = (0, now().addingTimeInterval(240)) }
            throw SoundProblem.botCheck
        }
        if let refusal { throw SoundProblem.refused(refusal) }
        throw failure ?? SoundProblem.refused("")
    }

    // MARK: Answers

    static func isVideo(_ id: String) -> Bool { id.count == 11 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }

    static func best(_ answer: JSON) -> SoundFile? {
        // One of its apps hears of each file how loud it is, another of the song.
        let song = answer["playerConfig"]?["audioConfig"]?["loudnessDb"]?.number
        let files = (answer["streamingData"]?["adaptiveFormats"]?.array ?? []).compactMap { f -> (Double, SoundFile)? in
            // A scrambled address has no plain `url`. A levelled-out or dubbed version isn't the song as it was made.
            guard f["mimeType"]?.text?.hasPrefix("audio/mp4; codecs=\"mp4a.40") == true, let url = f["url"]?.text.flatMap({ URL(string: $0) }), url.scheme == "https",
                  f["isDrc"]?.isTrue != true, f["audioTrack"]?["audioIsDefault"] != .bool(false) else { return nil }
            let length = f["contentLength"]?.text.flatMap { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
            return (f["bitrate"]?.number ?? 0, SoundFile(url: url, length: length, loudness: .youTube(f["loudnessDb"]?.number ?? song)))
        }
        return files.max { $0.0 < $1.0 }?.1
    }

    /// An address can give a first megabyte and then refuse; only asking for the last byte tells. Anything but a plain no passes.
    private func givesItsEnd(_ file: SoundFile) async throws -> Bool {
        guard let length = file.length else { return true }
        var r = URLRequest(url: file.url, timeoutInterval: 6)
        r.setValue("bytes=\(length - 1)-", forHTTPHeaderField: "Range")
        do { return ![401, 403, 410].contains(try await send(r).1.statusCode) } catch {
            if Task.isCancelled { throw CancellationError() }
            return true
        }
    }

    /// The songs of a search, in YouTube's order. Signed out, each row is a section of its own.
    static func songs(_ answer: JSON, uploads: Bool = false) -> [RemoteTrack] {
        let tab = answer["contents"]?["tabbedSearchResultsRenderer"]?["tabs"]?.array?.first
        let shelves = tab?["tabRenderer"]?["content"]?["sectionListRenderer"]?["contents"]?.array ?? []
        return shelves.flatMap { ($0["musicShelfRenderer"] ?? $0["itemSectionRenderer"])?["contents"]?.array ?? [] }.compactMap { song($0, uploads: uploads) }
    }

    /// [uploads]: a listener's own upload counts too.
    static func song(_ item: JSON, uploads: Bool = false) -> RemoteTrack? {
        guard var song = YouTubeMusicClient.track(item), isVideo(song.id), let row = item["musicResponsiveListItemRenderer"] else { return nil }
        let kinds = row.all(["musicVideoType"]).compactMap(\.text)
        if kinds.contains(where: { !uploads && $0.hasSuffix("_UGC") || $0.hasSuffix("_PODCAST_EPISODE") }) { return nil }
        // Its second line: what it is, artists, album and length, with dots between.
        let runs = row["flexColumns"]?.array?.dropFirst().first?["musicResponsiveListItemFlexColumnRenderer"]?["text"]?["runs"]?.array ?? []
        var groups: [[JSON]] = [[]]
        for run in runs { if run["text"]?.string == " • " { groups.append([]) } else { groups[groups.count - 1].append(run) } }
        func page(_ run: JSON) -> String { run["navigationEndpoint"]?["browseEndpoint"]?["browseId"]?.text ?? "" }
        func words(_ group: [JSON]) -> String { group.compactMap { $0["text"]?.string }.joined() }
        // Not every row carries its kind: a podcast says so in words, a listener's upload links to their channel.
        if words(groups[0]) == "Episode" || !uploads && runs.contains(where: { !$0.all(["pageType"]).filter { $0.text == "MUSIC_PAGE_TYPE_USER_CHANNEL" }.isEmpty }) { return nil }
        if groups[0].count == 1, ["Song", "Video", "Music video"].contains(words(groups[0])) { groups.removeFirst() }
        let named = groups.first { $0.contains { page($0).hasPrefix("UC") || page($0).hasPrefix("MPLAUC") } } ?? groups.first ?? []
        song.artists = named.compactMap { $0["text"]?.text }.filter { !["&", ",", "x"].contains($0) }
        song.album = groups.joined().first { page($0).hasPrefix("MPREb_") }?["text"]?.text ?? ""
        // A linked "4:44" is an album.
        if song.durationMs == 0 {
            song.durationMs = groups.lazy.filter { $0.allSatisfy { page($0).isEmpty } }.compactMap { YouTubeMusicClient.milliseconds(words($0)) }.first ?? 0
        }
        return song
    }

    // MARK: Asking

    /// One of YouTube's apps, as a request names it.
    struct App {
        let name, version, number, agent: String
        var device: [String: String] = [:]
    }

    static let web = App(name: "WEB_REMIX", version: "", number: "67",
                                 agent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")
    /// The apps asked where a song's sound is, by what each gave on 2026-12-22, signed out: the first whole files (AAC, the kind iOS plays) to
    /// every visitor and for every video tried, the second to most visitors and no videos "made for kids" (both ask as yt-dlp does); the
    /// third asks most label music's listeners whether they are a bot, the fourth's files stop after a megabyte. YouTube changes this one
    /// app at a time, and each of the last two was once the one that served.
    private static let apps = [
        App(name: "IOS_PRODUCER", version: "0.147.945", number: "92",
            agent: "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            device: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"]),
        App(name: "VISIONOS", version: "1.02", number: "101",
            agent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            device: ["deviceMake": "Apple", "deviceModel": "RealityDevice17,1", "osName": "visionOS", "osVersion": "26.5.23O471"]),
        App(name: "ANDROID_VR", version: "1.60.19", number: "28",
            agent: "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220705.001.B1) gzip",
            device: ["deviceMake": "Oculus", "deviceModel": "Quest 3", "osName": "Android", "osVersion": "12L", "androidSdkVersion": "32"]),
        App(name: "IOS", version: "21.02.3", number: "5", agent: "com.google.ios.youtube/21.02.3 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            device: ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"]),
    ]

    func ask(_ app: App, _ action: String, _ fields: [String: Any]) async throws -> JSON {
        guard now() >= quietUntil else { throw SoundProblem.busy }
        let isWeb = app.number == "67"
        guard let url = URL(string: "https://\(isWeb ? "music" : "www").youtube.com/youtubei/v1/\(action)?prettyPrint=false") else { throw ServiceProblem.unreadable }
        let version = isWeb ? YouTubeMusicClient.webVersion(at: now()) : app.version
        var client: [String: Any] = app.device
        for (key, value) in ["clientName": app.name, "clientVersion": version, "hl": "en", "gl": "US"] { client[key] = value }
        client["visitorData"] = visitor
        var body = fields
        body["context"] = ["client": client, "user": [String: Any]()] as [String: Any]

        var r = URLRequest(url: url, timeoutInterval: 12)
        r.httpMethod = "POST"
        r.httpShouldHandleCookies = false
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        for (name, value) in ["Content-Type": "application/json", "User-Agent": app.agent, "X-YouTube-Client-Name": app.number, "X-YouTube-Client-Version": version] {
            r.setValue(value, forHTTPHeaderField: name)
        }
        if let visitor { r.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id") }
        let (data, response) = try await send(r)
        if response.statusCode == 429 {
            quietUntil = now().addingTimeInterval(60)
            throw SoundProblem.busy
        }
        guard (200..<300).contains(response.statusCode) else { throw ServiceProblem.refused(response.statusCode) }
        guard let json = JSON(data) else { throw ServiceProblem.unreadable }
        // The same visitor each time, not a new one for every request.
        if visitor == nil { visitor = json["responseContext"]?["visitorData"]?.text }
        return json
    }
}
