import Foundation

/// The genres Stash knows by name: the mix builder's menu (Android's GenreCatalog), and the wider list a typed word is read against
/// (its GenreNormalizer). The names are Last.fm's own tags.
public enum GenreNames {
    public struct Family: Equatable, Identifiable, Sendable {
        public let name: String
        public let genres: [String]
        public var id: String { name }
    }

    /// What the mix builder offers, by family.
    public static let menu: [Family] = [
        Family(name: "Electronic", genres: ["house", "techno", "ambient", "lo-fi", "drum and bass", "synthwave", "idm", "trance"]),
        Family(name: "Hip-Hop & R&B", genres: ["hip-hop", "rap", "trap", "r&b", "neo-soul", "boom bap"]),
        Family(name: "Rock", genres: ["rock", "indie rock", "classic rock", "punk", "post-rock", "garage rock", "shoegaze"]),
        Family(name: "Metal", genres: ["metal", "heavy metal", "death metal", "black metal", "doom metal"]),
        Family(name: "Pop", genres: ["pop", "indie pop", "synth pop", "dream pop", "k-pop", "art pop"]),
        Family(name: "Jazz & Soul", genres: ["jazz", "soul", "funk", "blues", "bossa nova", "fusion"]),
        Family(name: "Folk & Country", genres: ["folk", "country", "americana", "singer-songwriter", "bluegrass"]),
        Family(name: "Classical", genres: ["classical", "piano", "orchestral", "contemporary classical"]),
        Family(name: "Reggae & Dub", genres: ["reggae", "dub", "dancehall", "ska"]),
        Family(name: "Latin", genres: ["latin", "salsa", "reggaeton", "cumbia"]),
        Family(name: "World", genres: ["afrobeat", "world", "celtic", "flamenco"]),
        Family(name: "Experimental", genres: ["experimental", "noise", "drone", "avant-garde"]),
    ]

    /// Genres people type that the menu has no room for.
    static let more: Set<String> = [
        "electronic", "edm", "dance", "electropop", "electro", "electro house", "dubstep", "deep house", "tech house", "progressive house", "future bass", "uk garage", "breakbeat",
        "jungle", "hardstyle", "trip-hop", "downtempo", "chillout", "chillwave", "vaporwave", "eurodance", "disco", "nu disco", "big beat", "glitch", "hyperpop", "phonk", "industrial",
        "drill", "uk drill", "grime", "cloud rap", "emo rap", "gangsta rap", "conscious hip-hop", "underground hip-hop", "alternative hip-hop", "jazz rap", "pop rap", "southern hip-hop",
        "crunk", "alternative r&b", "soul", "gospel", "motown",
        "alternative", "alternative rock", "indie", "hard rock", "progressive rock", "psychedelic rock", "psychedelic", "grunge", "post-punk", "new wave", "britpop", "emo",
        "pop punk", "punk rock", "hardcore", "post-hardcore", "math rock", "stoner rock", "southern rock", "blues rock", "folk rock", "art rock", "soft rock", "glam rock",
        "rock and roll", "rockabilly", "krautrock", "noise rock", "pop rock", "j-rock", "slowcore", "midwest emo", "screamo",
        "metalcore", "deathcore", "nu metal", "thrash metal", "power metal", "progressive metal", "symphonic metal", "alternative metal", "industrial metal", "post-metal", "djent",
        "dance pop", "teen pop", "bedroom pop", "chamber pop", "baroque pop", "power pop", "j-pop", "c-pop", "latin pop", "city pop",
        "smooth jazz", "jazz fusion", "bebop", "swing", "big band", "vocal jazz", "acid jazz", "nu jazz",
        "indie folk", "alt-country", "country pop", "country rock",
        "opera", "baroque", "neoclassical", "soundtrack", "video game music",
        "roots reggae", "ska punk", "bachata", "samba", "mpb", "tango", "latin trap", "afrobeats", "amapiano", "highlife", "bollywood", "fado", "new age", "christian",
    ]

    /// Other words for the same genre.
    static let synonyms: [String: String] = [
        "rap/hip-hop": "hip-hop", "hip-hop/rap": "hip-hop", "hip-hop and rap": "hip-hop", "rnb": "r&b", "r'n'b": "r&b", "r n b": "r&b", "r and b": "r&b", "randb": "r&b",
        "rhythm and blues": "r&b", "contemporary r&b": "r&b", "electronica": "electronic", "electronic dance music": "edm", "lo-fi hip-hop": "lo-fi", "lofi hip-hop": "lo-fi",
        "chillhop": "lo-fi", "lo-fi beats": "lo-fi", "drum n bass": "drum and bass", "drum'n'bass": "drum and bass", "drum&bass": "drum and bass", "dnb": "drum and bass", "d&b": "drum and bass",
        "korean pop": "k-pop", "mandopop": "c-pop", "alt rock": "alternative rock", "alt-rock": "alternative rock", "alternative country": "alt-country", "rock n roll": "rock and roll",
        "rock 'n' roll": "rock and roll", "rock'n'roll": "rock and roll", "reggaetón": "reggaeton", "soundtracks": "soundtrack", "ost": "soundtrack", "original soundtrack": "soundtrack",
        "film score": "soundtrack", "film soundtrack": "soundtrack", "score": "soundtrack", "neo-classical": "neoclassical", "trap music": "trap",
    ]

    private static let capitals = ["edm": "EDM", "idm": "IDM", "uk": "UK", "mpb": "MPB", "r&b": "R&B"]

    /// "hip-hop" is shown as "Hip-Hop", "drum and bass" as "Drum and Bass".
    public static func shown(_ genre: String) -> String {
        genre.split(separator: " ").enumerated().map { n, word in
            if n > 0, ["and", "n", "of"].contains(word) { return String(word) }
            return word.split(separator: "-", omittingEmptySubsequences: false).map { capitals[String($0)] ?? $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-")
        }
        .joined(separator: " ")
    }
}

/// How a mix may feel: each feeling's own name, and the tags that say it (Android's MoodTagMap).
public enum Mood: String, CaseIterable, Codable, Identifiable, Sendable {
    case chill, energetic, focus, party, melancholy, romantic

    public var id: String { rawValue }
    public var shown: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var tags: [String] {
        switch self {
        case .chill: ["chill", "chillout", "mellow", "downtempo", "ambient"]
        case .energetic: ["energetic", "upbeat", "dance", "high energy"]
        case .focus: ["instrumental", "ambient", "post-rock", "study", "concentration"]
        case .party: ["party", "dance", "club", "feel good"]
        case .melancholy: ["melancholy", "sad", "moody", "atmospheric"]
        case .romantic: ["romantic", "love", "soul", "smooth"]
        }
    }
}
