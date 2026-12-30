#if DEBUG
import Foundation
import StashKit

/// A made-up Community for the screenshots: what others posted, two of the listener's own, and votes that count.
enum PretendCommunity {
    static let send: Send = { request in try answer(request) }
    /// Where its covers are, as far as an address goes: `RemoteCovers` draws them.
    static let pictures = "https://i.scdn.co/image/pretend"

    private static let names = ["Maya", "Theo", "Ines", "Jo", "Priya", "Sam", "Rae", "Lena", "Otis", "Kit"]
    private static let titles = ["Late night drive", "Second Sun", "Songs that sound like October", "Ferry Lights", "Slow Sunday Morning", "Kitchen dancing", "Long Division", "Everything Halden Row", "Salt Flats", "Rain on the bus"]

    /// Pretend0 is gone; the last two are the listener's.
    private static func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let parts = url.path.split(separator: "/").map(String.init), last = parts.last ?? ""
        var fields: [String: Any] = [:], code = 200
        if last == "feed" { fields = ["posts": (1...10).map { post($0) }] }
        else if last == "mine" { fields = ["posts": [post(9), post(10)]] }
        else if last == "me" { fields = ["postsLeftToday": 2, "spotsFree": 18, "blocked": false] }
        else if last == "vote" {
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:], vote = body["value"] as? Int ?? 0
            fields = ["up": 12 + max(0, vote), "down": 2 + max(0, -vote), "myVote": vote]
        }
        else if last == "posts" { fields = ["id": "Pretend9"] }
        else if last != "heard", let n = Int(last.dropFirst(7)) {
            if n == 0 { (code, fields) = (404, ["error": "gone"]) } else { fields = ["post": post(n, isOpen: true)] }
        }
        return (try JSONSerialization.data(withJSONObject: fields), HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!)
    }

    private static func post(_ n: Int, isOpen: Bool = false) -> [String: Any] {
        let isSong = n % 2 == 0, isMine = n > 8, hours = [2, 9, 26, 50, 71, 98, 120, 300, 30, 1_000][(n - 1) % 10]
        let songs: [[String: Any]] = (0..<14).map { song($0 + n * 3) }
        var fields: [String: Any] = ["id": "Pretend\(n % 10)", "kind": isSong ? "song" : n % 3 == 0 ? "mix" : "playlist", "title": titles[n - 1], "name": names[n - 1], "count": isSong ? 1 : 14 + n]
        fields["createdAt"] = (Date().timeIntervalSince1970 - Double(hours) * 3600) * 1000
        fields["up"] = [31, 24, 18, 12, 9, 7, 5, 40, 6, 1][n - 1]
        fields["down"] = [2, 1, 3, 0, 2, 1, 0, 4, 1, 9][n - 1]
        fields["mine"] = isMine
        fields["heard"] = n % 3 == 1
        fields["myVote"] = n == 4 ? 1 : 0
        if isMine {
            fields["hidden"] = n == 10
            fields["expiresAt"] = (Date().timeIntervalSince1970 + 86_400 * Double(100 - n * 6) + 600) * 1000
        }
        if isSong {
            fields["artist"] = PretendRadio.artists[n]
            fields["art"] = "\(pictures)\(n * 4 + 1)"
            if isOpen { fields["track"] = ["t": titles[n - 1], "a": PretendRadio.artists[n], "d": 214_000, "yt": "pretend000\(n % 10)", "art": "\(pictures)\(n * 4 + 1)"] as [String: Any] }
        } else {
            fields["covers"] = (0..<4).map { "\(pictures)\(n * 6 + $0)" }
            if isOpen { fields["tracks"] = songs }
        }
        return fields
    }

    private static func song(_ n: Int) -> [String: Any] {
        let names = ["Paper Moon", "Low Tide", "Cold Harbor", "Tin Roof", "Sundial", "Clear Out", "Night Ferry"], ms = 171_000 + (n * 9_000) % 100_000
        return ["t": "\(names[n % 7]) \(n)", "a": PretendRadio.artists[n % PretendRadio.artists.count], "d": ms, "art": "\(pictures)\(n)", "sp": String(format: "%022d", n + 900)]
    }
}
#endif
