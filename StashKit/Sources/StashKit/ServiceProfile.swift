import Foundation

/// One of an account's profiles on YouTube Music: the account's own, or a Brand Account's, each with a library of its own
/// (Android's YouTubeProfile).
public struct ServiceProfile: Equatable, Sendable, Identifiable {
    public let name: String
    /// "@handle", or how many follow it.
    public let handle: String?
    public let photo: String?
    /// Nil is the account's own.
    public let identity: ProfileIdentity?
    /// The browser session's pick.
    public let isSelected: Bool

    public init(name: String, handle: String? = nil, photo: String? = nil, identity: ProfileIdentity? = nil, isSelected: Bool = false) {
        self.name = name
        self.handle = handle
        self.photo = photo
        self.identity = identity
        self.isSelected = isSelected
    }

    public var id: String { identity?.page ?? "" }
}

/// Which of the account's other profiles the requests are made as.
public struct ProfileIdentity: Codable, Equatable, Sendable {
    /// The Brand Account's page.
    public let page: String
    /// Which of the session's Google accounts owns it: a page is only taken with its owner's.
    public let owner: Int

    public init(page: String, owner: Int = 0) {
        self.page = page
        self.owner = owner
    }

    /// From the number in a profile's address on myaccount.google.com: 21 digits, some have 20. Nil for anything else.
    public init?(typed: String) {
        let digits = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (15...25).contains(digits.count), digits.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        self.init(page: digits)
    }
}

extension ServiceProfile {
    /// What `account/accounts_list` says, each profile once.
    static func all(in answer: JSON) -> [ServiceProfile] {
        var known = Set<String>()
        return items(in: answer).filter { known.insert($0.profile.identity?.page ?? "own:\($0.owner)").inserted }.map(\.profile)
    }

    /// Its shape differs by client and over time, so every account anywhere in it counts. With each, which of the session's accounts it is.
    static func items(in answer: JSON) -> [(profile: ServiceProfile, owner: Int)] {
        answer.all(["accountItem", "accountItemRenderer"]).compactMap { item in
            guard let name = YouTubeMusicClient.text(item["accountName"]) else { return nil }
            let tokens = item["serviceEndpoint"]?["selectActiveIdentityEndpoint"]?["supportedTokens"]?.array ?? []
            let page = tokens.lazy.compactMap { $0["pageIdToken"]?["pageId"]?.text }.first { $0.allSatisfy { ("0"..."9").contains($0) } }
            let link = tokens.lazy.compactMap { $0["accountSigninToken"]?["signinUrl"]?.text }.first
            let owner = link?.firstMatch("[?&]authuser=([0-9]+)").flatMap { Int($0) } ?? 0
            let profile = ServiceProfile(name: name, handle: YouTubeMusicClient.text(item["channelHandle"]) ?? YouTubeMusicClient.text(item["accountByline"]),
                                         photo: item["accountPhoto"]?["thumbnails"]?.array?.last?["url"]?.text,
                                         identity: page.map { ProfileIdentity(page: $0, owner: owner) }, isSelected: item["isSelected"]?.isTrue ?? false)
            return (profile, owner)
        }
    }
}
