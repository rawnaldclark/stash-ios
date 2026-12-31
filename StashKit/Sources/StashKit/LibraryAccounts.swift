import Foundation

/// Whose library is here: the account last connected to each service, and whether it still is.
///
/// Two accounts can have a playlist of the same name, and both have Liked Songs. So when another account is connected, what was the one
/// before's is put aside: it leaves the screens and the downloads, and its songs on this phone stay. The account's own lists come back when it does.
extension LibraryStore {
    static let accountsSchema = [
        // [account] is the service's own id for it, empty while that isn't known.
        "CREATE TABLE accounts (service TEXT PRIMARY KEY, account TEXT NOT NULL, is_in INTEGER NOT NULL)",
    ]

    /// The account whose lists are here; nil when none has been connected since Stash keeps note of it.
    func account(of service: String) throws -> String? {
        try db.query("SELECT account FROM accounts WHERE service = ?", [.text(service)]) { $0.text(0) ?? "" }.first.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// [account] is signed in to [service]: empty when the service hasn't said whose the sign-in is. True when it is another account than the
    /// one whose lists were here: those are put aside.
    @discardableResult
    func signedIn(_ account: String, to service: String) throws -> Bool {
        let account = AccountProfile.key(account)
        return try db.transaction {
            let before = try self.account(of: service)
            try db.run("""
                INSERT INTO accounts (service, account, is_in) VALUES (?, ?, 1)
                ON CONFLICT (service) DO UPDATE SET is_in = 1, account = CASE WHEN excluded.account = '' THEN account ELSE excluded.account END
                """, [.text(service), .text(account)])
            guard let before, !account.isEmpty, before != account else { return false }
            try db.run("UPDATE playlists SET is_gone = 2 WHERE service = ?", [.text(service)])
            // Every account's liked songs are called the same.
            try db.run("DELETE FROM playlists WHERE service = ? AND ref = ?", [.text(service), .text(Self.liked(of: before))])
            try db.run("UPDATE playlists SET ref = ? WHERE service = ? AND ref = 'liked'", [.text(Self.liked(of: before)), .text(service)])
            try db.run("UPDATE playlists SET ref = 'liked', is_gone = 0 WHERE service = ? AND ref = ?", [.text(service), .text(Self.liked(of: account))])
            // A like that Stash gave in the account before may be the listener's own in this one, and a heart that still waits was meant for the other.
            try db.run("DELETE FROM service_likes WHERE service = ?", [.text(service)])
            // Undoing a sync of the account before would bring its lists back.
            try forgetUndo()
            return true
        }
    }

    /// Nobody is signed in to [service] any more: its lists stay, and their songs aren't downloaded until somebody is.
    func signedOut(of service: String) throws {
        try db.run("INSERT INTO accounts (service, account, is_in) VALUES (?, '', 0) ON CONFLICT (service) DO UPDATE SET is_in = 0", [.text(service)])
    }

    private static func liked(of account: String) -> String { "liked@" + account }
}

extension Syncer {
    /// See `LibraryStore.signedIn`.
    @discardableResult
    public func signedIn(_ account: String, to service: String) throws -> Bool { try store.signedIn(account, to: service) }
    public func signedOut(of service: String) throws { try store.signedOut(of: service) }
}
