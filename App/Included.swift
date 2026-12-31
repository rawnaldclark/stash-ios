import Foundation

/// The parts that are built and wait for their first try on a real iPhone, with the real accounts and servers. Where one is false, this version shows no way into it.
enum Included {
    /// Share mix, Follow a shared mix, and Add to YouTube Music, which lives there.
    static let shareMix = all || false
    /// Community with its public sessions and stations.
    static let community = all || false
    /// Sessions with an invite.
    static let sessions = all || false
    /// Likes on Spotify and YouTube Music too: it writes to the listener's own account.
    static let likesElsewhere = all || false
    /// Stash's Tidal doesn't take an iPhone's quick check yet.
    static let tidalCheck = all || false
    /// Loudness normalization is on until the listener turns it off, as on Android.
    static let loudnessAtFirst = all || false

    /// The tests try everything, and so does a debug build that is started with `-everything YES`.
    private static let all: Bool = {
        #if DEBUG
        return NSClassFromString("XCTestCase") != nil || UserDefaults.standard.bool(forKey: "everything")
        #else
        return false
        #endif
    }()
}
