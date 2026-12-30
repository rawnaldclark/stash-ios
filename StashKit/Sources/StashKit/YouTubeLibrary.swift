import Foundation

/// Reading a YouTube Music library, as Android's YTMusicApiClient does. Each read throws when nothing could be read at all.
extension YouTubeMusicClient {
    /// The playlists made or saved, without YouTube's own Liked Music and Episodes for Later.
    public func playlists() async throws -> Remote<RemotePlaylist> {
        let (pages, whole) = try await browse("FEmusic_liked_playlists", most: 200)
        var known = Set<String>()
        let found = pages.flatMap(\.items).compactMap(Self.playlist).filter { !["LM", "SE"].contains($0.id) && known.insert($0.id).inserted }
        return Remote(found, isComplete: whole && pages.allSatisfy { !$0.shelves.isEmpty })
    }

    /// The albums, singles and EPs that are saved in the library.
    public func albums() async throws -> Remote<RemotePlaylist> {
        let pages: [Page], whole: Bool
        // A library without albums has a message where the list would be: that is no trouble, and no proof that there are none.
        do { (pages, whole) = try await browse("FEmusic_liked_albums", most: 200) } catch ServiceProblem.unreadable { return Remote([], isComplete: false) }
        var known = Set<String>()
        let found = pages.flatMap(\.items).compactMap(YouTubeSound.album).filter { $0.id.hasPrefix("MPREb") && known.insert($0.id).inserted }
        // YouTube has no word for a change: an album that was read whole is read for good.
        return Remote(found.map { RemotePlaylist(id: $0.id, name: $0.title, artURL: $0.cover, revision: "album") }, isComplete: whole && pages.allSatisfy { !$0.shelves.isEmpty })
    }

    private func tracks(ofAlbum id: String) async throws -> Remote<RemoteTrack> {
        guard let page = YouTubeSound.albumPage(try await fetch(["browseId": id]), id: id), !page.songs.isEmpty else { throw ServiceProblem.unreadable }
        return Remote(page.songs, isComplete: true)
    }

    public func likedSongs() async throws -> Remote<RemoteTrack> { try await tracks(of: "LM") }
    public func likedSongs(from place: ReadPlace?, keep: KeepPlace) async throws -> Remote<RemoteTrack> { try await tracks(of: "LM", from: place, keep: keep) }
    public func tracks(of playlist: String) async throws -> Remote<RemoteTrack> { try await tracks(of: playlist, from: nil) { _ in } }

    /// A playlist's songs. A radio never ends: only its first page (about 100 songs) is read.
    public func tracks(of playlist: String, from place: ReadPlace?, keep: KeepPlace) async throws -> Remote<RemoteTrack> {
        if playlist.hasPrefix("MPREb") { return try await tracks(ofAlbum: playlist) }
        let isRadio = playlist.hasPrefix("RD")
        var (now, page) = try await open("VL" + playlist, from: isRadio ? nil : place), seen = Set<String>()
        while true {
            let rows = page.items
            now.songs += rows.compactMap(Self.track)
            now.raw += rows.count { $0["musicResponsiveListItemRenderer"] != nil }
            if page.shelves.isEmpty { now.isWhole = false }
            guard !isRadio, let token = page.next, seen.insert(token).inserted else { break }
            now.next = token
            guard seen.count < 200 else { now.isWhole = false; break }
            // Now and then too: an app that is closed on the screen is never told.
            if seen.count % 10 == 0 { await keep(now) }
            do {
                try Task.checkCancellation()
                page = Page(try await fetch(next: token))
            } catch {
                if Task.isCancelled { await keep(now) }
                try giveUp(on: error)
                now.isWhole = false
                break
            }
        }
        // Rows, but none a song Stash can read: YouTube has changed them, the playlist isn't empty.
        if now.songs.isEmpty, now.raw > 0 { throw ServiceProblem.unreadable }
        // The header counts videos that are gone too, so a few may be missing. Empty must be what it says.
        let enough = now.total.map { Double(now.songs.count) >= Double($0) * 0.95 } ?? !now.songs.isEmpty
        return Remote(now.songs, isComplete: now.isWhole && enough)
    }

    /// The first page to read: the one after [place], or the list's own when there is none or YouTube no longer knows the place.
    private func open(_ id: String, from place: ReadPlace?) async throws -> (ReadPlace, Page) {
        if let place {
            do {
                let page = Page(try await fetch(next: place.next))
                if !page.shelves.isEmpty { return (place, page) }
            } catch { try giveUp(on: error) }
        }
        let page = Page(try await fetch(["browseId": id]))
        guard !page.shelves.isEmpty else { throw ServiceProblem.unreadable }
        var start = ReadPlace(next: "")
        start.total = page.songCount
        return (start, page)
    }

    /// The mixes and radios on the home page, which YouTube makes for this listener. It is read a few pages deep: "Mixed for you"
    /// is often further down.
    public func mixes() async throws -> Remote<RemotePlaylist> {
        var page = Page(try await fetch(["browseId": "FEmusic_home"])), cards = page.cards, complete = !page.shelves.isEmpty || !page.cards.isEmpty, read = 1
        while let token = page.homeToken, read < 5 {
            do { page = Page(try await fetch(next: token)) } catch {
                try giveUp(on: error)
                complete = false
                break
            }
            cards += page.cards
            read += 1
        }
        var known = Set<String>()
        let found = cards.compactMap(Self.playlist).filter { $0.id.hasPrefix("RD") && known.insert($0.id).inserted }
        return Remote(found.map { var m = $0; m.isMix = true; return m }, isComplete: complete)
    }

    // MARK: Pages

    /// An answer's lists, wherever YouTube has put them: the first page and the ones after it are built differently.
    struct Page {
        let json: JSON
        init(_ json: JSON) { self.json = json }

        private var sections: [JSON] {
            let contents = json["contents"]
            let tabs = contents?["singleColumnBrowseResultsRenderer"]?["tabs"]?.array ?? []
            let inTabs = tabs.flatMap { $0["tabRenderer"]?["content"]?["sectionListRenderer"]?["contents"]?.array ?? [] }
            let beside = contents?["twoColumnBrowseResultsRenderer"]?["secondaryContents"]?["sectionListRenderer"]?["contents"]?.array ?? []
            let more = json["continuationContents"]?["sectionListContinuation"]?["contents"]?.array ?? []
            return inTabs + beside + more
        }

        var shelves: [JSON] {
            var found: [JSON] = []
            for section in sections {
                let grids = (section["itemSectionRenderer"]?["contents"]?.array ?? []).compactMap { $0["gridRenderer"] }
                found += [section["musicPlaylistShelfRenderer"], section["musicShelfRenderer"], section["gridRenderer"]].compactMap { $0 } + grids
            }
            if let next = json["continuationContents"] {
                found += ["musicPlaylistShelfContinuation", "musicShelfContinuation", "gridContinuation"].compactMap { next[$0] }
            }
            found += (json["onResponseReceivedActions"]?.array ?? []).compactMap { $0["appendContinuationItemsAction"] }
            return found
        }

        private static func rows(_ shelf: JSON) -> [JSON] { (shelf["contents"] ?? shelf["items"] ?? shelf["continuationItems"])?.array ?? [] }

        var items: [JSON] { shelves.flatMap(Self.rows) }
        var cards: [JSON] { sections.flatMap { $0["musicCarouselShelfRenderer"]?["contents"]?.array ?? [] } }

        private static func token(_ list: JSON, _ rows: [JSON]) -> String? {
            rows.last?["continuationItemRenderer"]?.all(["continuationCommand"]).compactMap { $0["token"]?.text }.last
                ?? list["continuations"]?.array?.first?["nextContinuationData"]?["continuation"]?.text
        }

        /// Where the next page is; nil at the end.
        var next: String? { shelves.lazy.compactMap { Self.token($0, Self.rows($0)) }.first }

        var homeToken: String? {
            let first = json["contents"]?["singleColumnBrowseResultsRenderer"]?["tabs"]?.array?.first
            let list = first?["tabRenderer"]?["content"]?["sectionListRenderer"] ?? json["continuationContents"]?["sectionListContinuation"]
            return list.flatMap { Self.token($0, $0["contents"]?.array ?? []) }
        }

        /// "1,234 songs" in the header.
        var songCount: Int? {
            for line in json.all(["secondSubtitle"]) {
                let count = YouTubeMusicClient.text(line)?.firstMatch("([0-9][0-9,]*) +(?:[sS]ong|[tT]rack|[vV]ideo)")
                if let count { return Int(count.replacingOccurrences(of: ",", with: "")) }
            }
            return nil
        }
    }

    /// Reads a list to its end, or [most] pages of it, and says whether the end was reached. The first page must work.
    private func browse(_ id: String, most: Int) async throws -> ([Page], Bool) {
        var pages = [Page(try await fetch(["browseId": id]))]
        guard !pages[0].shelves.isEmpty else { throw ServiceProblem.unreadable }
        var seen = Set<String>()
        while let token = pages.last?.next, seen.insert(token).inserted {
            guard pages.count < most else { return (pages, false) }
            do { pages.append(Page(try await fetch(next: token))) } catch {
                try giveUp(on: error)
                return (pages, false)
            }
        }
        return (pages, true)
    }

    private func giveUp(on error: Error) throws {
        if error as? ServiceProblem == .signedOut || error is CancellationError || Task.isCancelled { throw error }
    }

    /// One request, tried again after a moment when the trouble may pass.
    private func fetch(_ fields: [String: Any] = [:], next: String? = nil) async throws -> JSON {
        var waits = retryAfter
        while true {
            do {
                let answer = try await post("browse", fields, next: next)
                if Self.isForAVisitor(answer) { throw ServiceProblem.signedOut }
                return answer
            } catch {
                try giveUp(on: error)
                if case .refused(400..<500)? = error as? ServiceProblem { throw error }
                guard !waits.isEmpty else { throw error }
                try await Task.sleep(nanoseconds: UInt64(waits.removeFirst() * 1e9))
            }
        }
    }

    /// YouTube doesn't always refuse a dead sign-in: it may answer as it answers a visitor, with mixes and songs for nobody in
    /// particular. Those pages offer to sign in, and don't say that somebody is.
    private static func isForAVisitor(_ answer: JSON) -> Bool {
        let facts = (answer["responseContext"]?["serviceTrackingParams"]?.array ?? []).flatMap { $0["params"]?.array ?? [] }
        if facts.contains(where: { $0["key"]?.text == "logged_in" && $0["value"]?.text == "1" }) { return false }
        return !answer.all(["signInEndpoint"]).isEmpty
    }

    // MARK: Rows

    static func playlist(_ item: JSON) -> RemotePlaylist? {
        guard let row = item["musicTwoRowItemRenderer"] ?? item["musicResponsiveListItemRenderer"] else { return nil }
        let to = row["navigationEndpoint"]
        guard let id = to?["watchPlaylistEndpoint"]?["playlistId"]?.text ?? to?["browseEndpoint"]?["browseId"]?.text,
              id.hasPrefix("VL") || id.hasPrefix("RD"), let name = text(row["title"]) ?? column(row, 0) else { return nil }
        let count = text(row["subtitle"])?.firstMatch("([0-9][0-9,]*) +(?:song|track)")
        return RemotePlaylist(id: id.hasPrefix("VL") ? String(id.dropFirst(2)) : id, name: name, artURL: cover(row["thumbnailRenderer"] ?? row["thumbnail"]),
                              count: count.flatMap { Int($0.replacingOccurrences(of: ",", with: "")) } ?? 0)
    }

    /// Nil for anything that isn't a song that can be played: YouTube keeps removed videos in the list, without their id.
    static func track(_ item: JSON) -> RemoteTrack? {
        guard let row = item["musicResponsiveListItemRenderer"], let title = column(row, 0) else { return nil }
        let play = row["overlay"]?["musicItemThumbnailOverlayRenderer"]?["content"]?["musicPlayButtonRenderer"]?["playNavigationEndpoint"]?["watchEndpoint"]
        guard let id = row["playlistItemData"]?["videoId"]?.text ?? play?["videoId"]?.text else { return nil }
        let names = (runs(row, 1)?.array ?? []).compactMap { $0["text"]?.string }.filter { ![" & ", ", ", " x ", " • "].contains($0) }
        let length = text(row["fixedColumns"]?.array?.first?["musicResponsiveListItemFixedColumnRenderer"]?["text"])
        let badges = (row["badges"]?.array ?? []).compactMap { $0["musicInlineBadgeRenderer"]?["icon"]?["iconType"]?.text }
        // No badge may be a clean version, or a song that never had anything to flag.
        return RemoteTrack(id: id, title: title, artists: names, album: column(row, 2) ?? "", artURL: cover(row["thumbnail"]),
                           durationMs: length.flatMap(milliseconds) ?? 0, explicit: badges.contains("MUSIC_EXPLICIT_BADGE") ? true : nil)
    }

    static func runs(_ row: JSON, _ n: Int) -> JSON? {
        guard let columns = row["flexColumns"]?.array, n < columns.count else { return nil }
        return columns[n]["musicResponsiveListItemFlexColumnRenderer"]?["text"]?["runs"]
    }

    static func column(_ row: JSON, _ n: Int) -> String? { runs(row, n).flatMap { text(.object(["runs": $0])) } }

    /// The largest picture, asked for at a size that looks right full screen.
    static func cover(_ picture: JSON?) -> String? {
        let all = picture?["musicThumbnailRenderer"]?["thumbnail"]?["thumbnails"]?.array ?? []
        let best = all.max { ($0["width"]?.number ?? 0) < ($1["width"]?.number ?? 0) }
        return best?["url"]?.text?.replacingOccurrences(of: "=w[0-9]+-h[0-9]+", with: "=w544-h544", options: .regularExpression)
    }

    /// "3:45" or "1:02:30".
    static func milliseconds(_ length: String) -> Int? {
        let parts = length.split(separator: ":").map { Int($0) }
        guard (2...3).contains(parts.count), !parts.contains(nil) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1! } * 1000
    }
}
