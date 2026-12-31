import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A playlist that ListenBrainz makes for a listener from what they play (Android's ListenBrainzPlaylists).
public struct WeeklyPlaylist: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        /// Songs they already love; songs that are new to them; and for those who follow ListenBrainz's own account, one each day.
        case jams = "weekly-jams", exploration = "weekly-exploration", daily = "daily-jams"
        public var title: String {
            switch self {
            case .jams: "Weekly Jams"
            case .exploration: "Weekly Exploration"
            case .daily: "Daily Jams"
            }
        }
    }
    public let kind: Kind
    let playlist: String
    let date: String
    public var id: Kind { kind }
    public var link: MusicLink { .listenBrainz(playlist) }
}

extension ListenBrainz {
    struct Listed: Equatable, Sendable {
        var name: String, by: String?
        var songs: [RemoteTrack]
    }
    private static let about = "https://musicbrainz.org/doc/jspf#playlist", aboutSong = "https://musicbrainz.org/doc/jspf#track"

    /// The newest of each kind, for the listener whose [token] it is: none in their first week. Nil when ListenBrainz couldn't be asked, or doesn't take the token any more.
    public func weekly(_ token: String) async -> [WeeklyPlaylist]? {
        guard let who = try? await get(["validate-token"], token), who["valid"] == .bool(true), let user = who["user_name"]?.text else { return nil }
        do { return Self.newest(try await get(["user", user, "playlists", "createdfor"], nil, "count=25")) } catch LinkReader.Answer.missing { return [] } catch { return nil }
    }

    /// Anyone's public playlist, or the listener's own.
    func playlist(_ id: String, with token: String?) async throws -> Listed {
        guard let list = Self.listed(try await get(["playlist", id], token)) else { throw LinkReader.Answer.missing }
        return list
    }

    /// Something other than an object, like the page of a browser check, says nothing about what was asked.
    private func get(_ path: [String], _ token: String?, _ query: String? = nil) async throws -> JSON {
        var url = URL(string: "https://api.listenbrainz.org/1")!
        for part in path { url.appendPathComponent(part) }
        if let query { url = URL(string: url.absoluteString + "?" + query) ?? url }
        var request = URLRequest(url: url, timeoutInterval: 20)
        if let token { request.setValue("Token \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await send(request) else { throw LinkReader.Answer.away }
        if (400..<500).contains(response.statusCode), ![408, 429].contains(response.statusCode) { throw LinkReader.Answer.missing }
        guard (200..<300).contains(response.statusCode), let answer = JSON(data), case .object = answer else { throw LinkReader.Answer.away }
        return answer
    }

    static func newest(_ answer: JSON) -> [WeeklyPlaylist] {
        let all = (answer["playlists"]?.array ?? []).compactMap { $0["playlist"] }.compactMap { list in
            kind(list).flatMap { kind in id(list["identifier"]).map { WeeklyPlaylist(kind: kind, playlist: $0, date: list["date"]?.text ?? "") } }
        }
        return WeeklyPlaylist.Kind.allCases.compactMap { kind in all.filter { $0.kind == kind }.reduce(nil) { best, next in best.map { $0.date >= next.date ? $0 : next } ?? next } }
    }

    /// By the name of what made it. Only where that isn't told, by its title.
    private static func kind(_ list: JSON) -> WeeklyPlaylist.Kind? {
        let more = list["extension"]?[about]?["additional_metadata"]
        if let made = more?["algorithm_metadata"]?["source_patch"]?.text ?? more?["source_patch"]?.text { return WeeklyPlaylist.Kind(rawValue: made.lowercased()) }
        let title = list["title"]?.text?.lowercased() ?? ""
        return WeeklyPlaylist.Kind.allCases.first { title.hasPrefix($0.title.lowercased()) }
    }

    static func listed(_ answer: JSON) -> Listed? {
        guard let list = answer["playlist"], id(list["identifier"]) != nil else { return nil }
        let songs = (list["track"]?.array ?? []).lazy.compactMap { track -> RemoteTrack? in
            guard let title = track["title"]?.text, let artist = track["creator"]?.text else { return nil }
            let release = id(track["extension"]?[aboutSong]?["additional_metadata"]?["caa_release_mbid"])
            return RemoteTrack(id: id(track["identifier"]) ?? LinkReader.words(title, [artist]), title: title, artists: [artist], album: track["album"]?.text ?? "",
                               artURL: release.map { "https://coverartarchive.org/release/\($0)/front-250" }, durationMs: Int(track["duration"]?.number ?? 0))
        }
        return Listed(name: list["title"]?.text ?? "ListenBrainz playlist", by: list["creator"]?.text, songs: Array(songs.prefix(2_000)))
    }

    /// The last id in an address, or in the first of several.
    private static func id(_ value: JSON?) -> String? {
        (value?.text ?? value?.array?.first?.text)?.split(whereSeparator: { "/?#".contains($0) }).last { UUID(uuidString: String($0)) != nil }?.lowercased()
    }
}
