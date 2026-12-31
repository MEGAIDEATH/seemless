import Foundation

/// Large groups of genres. Genres of one family go together unless the table says otherwise.
public enum GenreFamily: String, Codable, Sendable, CaseIterable {
    case ambient, electronic, dance, hipHop, rnb, pop, rock, metal, punk, jazz, blues, classical, soundtrack, folk, country, latin, reggae, african, arabic, southAsian, eastAsian, gospel, spoken, holiday, other
}

/// One genre under its normal name. "Dark-Ambient", "dark ambient" and "Ambient/Dark" are the same one.
public struct Genre: Hashable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let family: GenreFamily
    /// Says little about how the music sounds ("Electronic", "Alternative", "Soundtrack"): a more exact
    /// genre of the same song, album or artist counts for more.
    public let broad: Bool
    public static func == (a: Genre, b: Genre) -> Bool { a.id == b.id }
    public func hash(into h: inout Hasher) { h.combine(id) }
}

/// How well two genres go together.
public enum GenreRelation: Int, Comparable, Sendable {
    case unrelated, related, same
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Seemless's genre table: spellings, families, and which genres lie next to each other. It is written by
/// hand and works offline; genres that are not in it keep their own name and only match themselves.
public enum GenreTaxonomy {
    private struct Row { let id: String; let name: String; let family: GenreFamily; let broad: Bool; let aliases: [String]; let near: [String] }
    private static func r(_ name: String, _ f: GenreFamily, broad: Bool = false, _ aliases: [String] = [], near: [String] = []) -> Row {
        Row(id: TextKey.fold(name), name: name, family: f, broad: broad, aliases: aliases.map(TextKey.fold), near: near.map(TextKey.fold))
    }
    /// `near` names genres of other families; inside a family everything is near.
    private static let rows: [Row] = ambientAndElectronic + songs + instrumental + regional

    private static let ambientAndElectronic: [Row] = [
        r("Ambient", .ambient, ["ambient music", "space ambient", "space music", "ambient drone", "atmospheric", "chillout ambient", "sleep", "psybient", "ambient techno"], near: ["New Age", "Modern Classical", "Post-Rock"]),
        r("Dark Ambient", .ambient, ["ambient dark", "black ambient", "ritual ambient", "isolationism", "dungeon synth"], near: ["Industrial"]),
        r("Drone", .ambient, ["drone music", "drone ambient"], near: ["Modern Classical", "Experimental"]),
        r("Ambient Electronic", .ambient, ["electronic ambient", "ambient house", "electronica ambient", "ambient idm"], near: ["Downtempo", "IDM"]),
        r("New Age", .ambient, ["meditation", "healing", "relaxation", "nature", "yoga"], near: ["Modern Classical"]),
        r("Electronic", .electronic, broad: true, ["electronica", "electronic music", "electro acoustic"], near: ["Synth-Pop"]),
        r("Downtempo", .electronic, ["chillout", "chill out", "trip hop", "triphop", "lounge", "chill", "chillwave", "balearic"], near: ["Ambient Electronic", "Lo-Fi"]),
        r("Lo-Fi", .electronic, ["lofi", "lo fi beats", "lofi hip hop", "lo fi hip hop", "chillhop"], near: ["Downtempo", "Instrumental Hip-Hop"]),
        r("IDM", .electronic, ["intelligent dance music", "glitch", "braindance", "leftfield"], near: ["Ambient Electronic", "Experimental"]),
        r("Synthwave", .electronic, ["retrowave", "outrun", "darksynth", "vaporwave", "synth wave", "chiptune", "8 bit"], near: ["Synth-Pop"]),
        r("Industrial", .other, ["ebm", "electro industrial", "industrial electronic", "aggrotech"], near: ["Dark Ambient", "Industrial Metal", "Electronic"]),
        r("Experimental", .other, broad: true, ["avant garde", "noise", "musique concrete", "avantgarde", "sound art"], near: ["Drone", "IDM"]),
        r("Dance", .dance, ["edm", "electronic dance music", "dance and edm", "club", "eurodance", "big room", "future bass", "electro house", "dance electronic", "hardstyle", "hardcore techno", "gabber", "electro"], near: ["Dance-Pop", "Electronic"]),
        r("House", .dance, ["deep house", "tech house", "progressive house", "afro house", "french house", "acid house", "chicago house", "amapiano", "organic house"], near: ["Disco", "Electronic"]),
        r("Techno", .dance, ["minimal techno", "detroit techno", "melodic techno", "minimal", "acid techno"], near: ["Electronic"]),
        r("Trance", .dance, ["psytrance", "goa", "psychedelic trance", "progressive trance", "uplifting trance", "vocal trance"], near: ["Electronic"]),
        r("Drum & Bass", .dance, ["drum n bass", "dnb", "d and b", "jungle", "liquid funk", "jungle drum n bass", "neurofunk"], near: ["Electronic"]),
        r("Dubstep", .dance, ["brostep", "uk garage", "garage", "2 step", "bass", "bass music", "breakbeat", "breaks"], near: ["Electronic"]),
        r("Disco", .dance, ["nu disco", "italo disco", "post disco"], near: ["House", "Funk", "Dance-Pop"]),
    ]
    private static let songs: [Row] = [
        r("Hip-Hop", .hipHop, ["rap", "hip hop rap", "rap and hip hop", "hiphop", "rap hip hop", "hip hop and rap", "gangsta rap", "conscious hip hop", "east coast rap", "west coast rap", "southern hip hop", "alternative rap", "underground rap", "uk hip hop", "boom bap", "old school rap", "arabic rap", "latin rap", "arabic hip hop", "rap francais"], near: ["Contemporary R&B"]),
        r("Trap", .hipHop, ["trap music", "drill", "uk drill", "phonk", "cloud rap", "emo rap", "grime", "dirty south"]),
        r("Instrumental Hip-Hop", .hipHop, ["beats", "abstract hip hop", "turntablism"], near: ["Lo-Fi", "Downtempo"]),
        r("R&B", .rnb, ["rnb", "r and b soul", "rhythm and blues", "soul and r and b", "rnb soul", "r b"], near: []),
        r("Contemporary R&B", .rnb, ["alternative r and b", "alternative rnb", "contemporary rnb", "pbr and b", "new jack swing", "quiet storm"], near: ["Hip-Hop"]),
        r("Soul", .rnb, ["neo soul", "northern soul", "motown", "southern soul"], near: ["Blues", "Gospel"]),
        r("Funk", .rnb, ["p funk", "funk soul", "boogie", "go go"], near: ["Disco", "Jazz Fusion"]),
        r("Pop", .pop, ["pop music", "teen pop", "adult contemporary", "soft pop", "chart", "top 40", "french pop", "german pop", "schlager", "chanson", "vocal", "vocal pop", "easy listening", "bedroom pop", "art pop", "pop vocal"]),
        r("Dance-Pop", .pop, ["electropop", "pop dance", "hyperpop", "electro pop"], near: ["Dance", "Disco", "Synth-Pop"]),
        r("Synth-Pop", .pop, ["synthpop", "new wave", "new romantic", "darkwave", "dark wave", "coldwave"], near: ["Synthwave", "Electronic", "Post-Punk"]),
        r("Indie Pop", .pop, ["dream pop", "chamber pop", "twee", "jangle pop"], near: ["Indie Rock", "Shoegaze", "Indie Folk"]),
        r("Pop Rock", .rock, ["pop rock music", "soft rock", "power pop", "britpop", "aor", "pop punk"], near: ["Pop"]),
        r("Rock", .rock, ["classic rock", "rock music", "rock and roll", "rock n roll", "arena rock", "blues rock", "southern rock", "psychedelic rock", "garage rock", "roots rock", "rockabilly", "surf rock", "arabic rock"]),
        r("Alternative", .rock, broad: true, ["alternative rock", "alt rock", "alternative and punk", "alternrock", "grunge", "college rock", "alternative and indie"], near: ["Post-Punk"]),
        r("Indie Rock", .rock, ["indie", "indie alternative", "math rock"], near: ["Indie Pop", "Post-Punk", "Indie Folk"]),
        r("Progressive Rock", .rock, ["prog rock", "prog", "art rock", "krautrock", "prog rock art rock", "space rock"], near: ["Progressive Metal"]),
        r("Hard Rock", .rock, ["glam rock", "hair metal", "stoner rock"], near: ["Metal"]),
        r("Post-Rock", .rock, ["postrock", "instrumental rock"], near: ["Ambient", "Shoegaze"]),
        r("Shoegaze", .rock, ["slowcore", "nu gaze"], near: ["Indie Pop", "Post-Rock"]),
        r("Metal", .metal, ["heavy metal", "thrash metal", "power metal", "speed metal", "metal music", "nwobhm", "folk metal", "gothic metal", "symphonic metal"], near: ["Hard Rock"]),
        r("Death Metal", .metal, ["black metal", "death metal black metal", "melodic death metal", "grindcore", "blackgaze", "extreme metal"]),
        r("Doom Metal", .metal, ["sludge metal", "stoner metal", "drone metal", "post metal"]),
        r("Metalcore", .metal, ["deathcore", "nu metal", "alternative metal", "djent", "rap metal", "rapcore"], near: ["Hardcore Punk"]),
        r("Progressive Metal", .metal, ["prog metal"], near: ["Progressive Rock"]),
        r("Industrial Metal", .metal, ["neue deutsche harte"], near: ["Industrial"]),
        r("Punk", .punk, ["punk rock", "ska punk", "skate punk", "proto punk"], near: ["Pop Rock"]),
        r("Hardcore Punk", .punk, ["hardcore", "post hardcore", "screamo"], near: ["Metalcore"]),
        r("Emo", .punk, ["emo pop", "midwest emo"], near: ["Indie Rock", "Pop Rock"]),
        r("Post-Punk", .punk, ["gothic rock", "goth", "goth rock", "no wave"], near: ["Synth-Pop", "Indie Rock", "Alternative"]),
        r("Folk", .folk, ["folk music", "traditional folk", "celtic", "world folk", "contemporary folk", "folk rock"], near: ["Country"]),
        r("Singer/Songwriter", .folk, ["singer songwriter", "acoustic", "songwriter"], near: ["Indie Pop"]),
        r("Indie Folk", .folk, ["freak folk", "alternative folk"], near: ["Indie Rock", "Indie Pop"]),
        r("Country", .country, ["country music", "country pop", "contemporary country", "outlaw country", "country and western", "honky tonk"], near: ["Folk"]),
        r("Americana", .country, ["alt country", "bluegrass", "alternative country", "roots"], near: ["Folk", "Indie Folk", "Singer/Songwriter"]),
    ]
    private static let instrumental: [Row] = [
        r("Jazz", .jazz, ["vocal jazz", "cool jazz", "bebop", "hard bop", "swing", "big band", "smooth jazz", "contemporary jazz", "free jazz", "dixieland", "mainstream jazz"], near: ["Blues"]),
        r("Jazz Fusion", .jazz, ["fusion", "acid jazz", "nu jazz", "jazz funk", "jazz rap"], near: ["Funk"]),
        r("Blues", .blues, ["electric blues", "delta blues", "chicago blues", "acoustic blues"], near: ["Jazz", "Soul"]),
        r("Classical", .classical, ["classical music", "baroque", "romantic", "opera", "chamber music", "symphony", "orchestral", "choral", "early music", "concerto", "classical crossover", "renaissance"]),
        r("Modern Classical", .classical, ["neoclassical", "neo classical", "contemporary classical", "minimalism", "minimalist", "piano", "solo piano", "instrumental piano", "modern composition"], near: ["Ambient", "Drone", "New Age", "Score"]),
        r("Soundtrack", .soundtrack, broad: true, ["soundtracks", "ost", "original soundtrack", "tv soundtrack", "stage and screen"]),
        r("Score", .soundtrack, ["original score", "film score", "cinematic", "film music", "movie score", "orchestral score", "epic", "trailer music"], near: ["Modern Classical"]),
        r("Video Game", .soundtrack, ["video game music", "game", "games", "vgm", "game soundtrack", "video games"]),
        r("Musicals", .other, ["musical", "broadway", "show tunes", "cabaret"]),
        r("Instrumental", .other, broad: true, ["instrumentals"]),
        r("Gospel", .gospel, ["christian", "christian and gospel", "worship", "ccm", "praise and worship"], near: ["Soul"]),
        r("Spoken Word", .spoken, ["audiobook", "podcast", "comedy", "speech", "poetry", "stand up comedy", "audiobooks"]),
        r("Holiday", .holiday, ["christmas", "xmas", "christmas music"]),
        r("Children’s Music", .other, ["childrens music", "children s music", "kids", "lullabies"]),
    ]
    private static let regional: [Row] = [
        r("Latin", .latin, ["latin music", "salsa", "bachata", "merengue", "cumbia", "regional mexican", "musica mexicana", "tango", "mariachi", "corridos", "bolero"]),
        r("Latin Pop", .latin, ["pop latino", "latin pop rock"], near: ["Pop"]),
        r("Reggaeton", .latin, ["urbano latino", "latin urban", "dembow", "urbano"], near: ["Dancehall"]),
        r("Brazilian", .latin, ["mpb", "bossa nova", "samba", "sertanejo", "baile funk", "funk carioca"]),
        r("Reggae", .reggae, ["roots reggae", "dub", "ska", "rocksteady", "lovers rock"]),
        r("Dancehall", .reggae, ["ragga", "soca"], near: ["Reggaeton", "Afrobeats"]),
        r("Afrobeats", .african, ["afro pop", "afropop", "afrobeat", "highlife", "african", "afro fusion", "african music", "soukous"], near: ["Dancehall"]),
        r("Arabic", .arabic, ["arabic pop", "arab pop", "arabic music", "khaleeji", "levant", "egyptian", "maghreb", "rai", "shaabi", "arabesque", "arabic classical", "tarab", "middle eastern"]),
        r("Turkish", .arabic, ["turkish pop", "turkish folk", "halk", "ozgun"]),
        r("Persian", .arabic, ["persian pop", "iranian"]),
        r("Indian", .southAsian, ["bollywood", "indian pop", "hindustani", "bhangra", "tamil", "telugu", "punjabi", "indian classical", "carnatic", "desi", "ghazals", "sufi"]),
        r("K-Pop", .eastAsian, ["kpop", "korean pop", "korean"], near: ["Pop", "Dance-Pop"]),
        r("J-Pop", .eastAsian, ["jpop", "japanese pop", "anime", "city pop", "j rock", "jrock", "vocaloid"], near: ["Pop"]),
        r("Chinese Pop", .eastAsian, ["c pop", "cpop", "mandopop", "cantopop", "cantopop hk pop"], near: ["Pop"]),
        r("Worldwide", .other, broad: true, ["world", "world music", "international"]),
    ]

    private static let byId: [String: Row] = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    private static let byAlias: [String: Row] = {
        var m: [String: Row] = [:]
        for r in rows { for a in r.aliases where m[a] == nil { m[a] = r } }
        for r in rows { m[r.id] = r }
        return m
    }()
    /// Names of several words that may be part of a longer, unknown name ("Norwegian Black Metal"), longest first.
    private static let endings: [(key: String, row: Row)] = byAlias.filter { $0.key.count >= 4 }.map { ($0.key, $0.value) }.sorted { $0.0.count != $1.0.count ? $0.0.count > $1.0.count : $0.0 < $1.0 }

    /// The normal form of a genre name; nil for empty names and placeholders ("Music", "Other", "Unknown").
    public static func genre(_ raw: String?) -> Genre? {
        guard let raw else { return nil }
        return known.value(raw) { find(raw) }
    }
    private static let known = Memo<String, Genre?>(limit: 5_000)
    private static func find(_ raw: String) -> Genre? {
        guard let k = TextKey.genre(raw), k != "music", k != "misc", k != "general" else { return nil }
        if let r = byAlias[k] { return make(r) }
        // "Norwegian Black Metal" is black metal: the longest known name at its end, then at its start
        if let hit = endings.first(where: { k.hasSuffix(" " + $0.key) }) ?? endings.first(where: { k.hasPrefix($0.key + " ") }) { return make(hit.row) }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return Genre(id: k, name: name, family: .other, broad: false)
    }
    /// The genre with an identifier made by this table (kept in Rotation's state).
    public static func genre(id: String) -> Genre? { byId[id].map(make) ?? genre(id) }
    private static func make(_ r: Row) -> Genre { Genre(id: r.id, name: r.name, family: r.family, broad: r.broad) }

    public static func relation(_ a: Genre, _ b: Genre) -> GenreRelation {
        if a.id == b.id { return .same }
        if let x = byId[a.id], let y = byId[b.id] {
            if x.near.contains(y.id) || y.near.contains(x.id) { return .related }
            if x.family == y.family, x.family != .other { return .related }
        }
        return .unrelated
    }

    /// 1 for the same genre, 0.8 inside a family, 0.65 for neighbours in different families, 0 otherwise.
    public static func compatibility(_ a: Genre, _ b: Genre) -> Double {
        switch relation(a, b) {
        case .same: return 1
        case .related: return a.family == b.family ? 0.8 : 0.65
        case .unrelated: return 0
        }
    }
}

/// What is known about a song's genre: from the file, the catalogue, its album and its artist, in that order.
public struct GenreProfile: Equatable, Sendable {
    public let primary: Genre
    public let secondary: [Genre]
    public var family: GenreFamily { primary.family }
    public var all: [Genre] { [primary] + secondary }

    /// `own`: the song's tags and catalogue genre. `around`: its album's and its artist's genres. The first
    /// exact genre of the song itself is the primary one; a broad one ("Electronic") only when there is no other.
    /// What the album or the artist is known for never replaces the song's own genre.
    public init?(own: [String], around: [String] = []) {
        func list(_ l: [String]) -> [Genre] { var s = Set<String>(); return l.compactMap(GenreTaxonomy.genre).filter { s.insert($0.id).inserted } }
        let a = list(own), b = list(around)
        guard let p = a.first(where: { !$0.broad }) ?? a.first ?? b.first(where: { !$0.broad }) ?? b.first else { return nil }
        primary = p
        var seen: Set<String> = [p.id]
        secondary = (a + b).filter { seen.insert($0.id).inserted }
    }

    /// Profiles with the same mark have the same relation to every direction.
    var mark: String { primary.broad ? ([primary.id] + secondary.filter { !$0.broad }.map(\.id)).joined(separator: "\u{1}") : primary.id }

    /// How well the song fits a direction. The primary genre decides. Only a broad primary genre
    /// ("Electronic") lets a more exact secondary one speak for the song, a little weaker.
    public func fit(_ direction: Genre) -> (relation: GenreRelation, score: Double) {
        let p = GenreTaxonomy.compatibility(primary, direction)
        if primary.broad, let s = secondary.filter({ !$0.broad }).map({ GenreTaxonomy.compatibility($0, direction) }).max() {
            // "Electronic" by an artist of house is house, whatever "Electronic" may be near to
            return s > 0 ? (.related, s * 0.9) : (primary == direction ? (.same, 1) : (.unrelated, 0))
        }
        guard p > 0 else { return (.unrelated, 0) }
        let same = primary == direction
        // further genres that fit too make the match a little safer
        let more = secondary.contains { GenreTaxonomy.relation($0, direction) != .unrelated }
        return (same ? .same : .related, min(1, p + (more && !same ? 0.05 : 0)))
    }
}

/// Genre profiles of a library, with what each album and artist is mostly tagged with filling the gaps.
public struct LibraryGenres: Sendable {
    public private(set) var profiles: [UUID: GenreProfile] = [:]

    /// `artistGenres`: from downloaded artist information, by `PrimaryArtist.key`.
    public init(tracks: [Track], artistOf: [UUID: String], albumOf: [UUID: String], artistGenres: [String: [String]] = [:]) {
        func names(_ t: Track) -> [String] { t.allGenres + [t.catalogue?.genre].compactMap { $0 } }
        var byArtist: [String: [String: Int]] = [:], byAlbum: [String: [String: Int]] = [:]
        for t in tracks {
            for g in Set(names(t)) {
                if let a = artistOf[t.id], !a.isEmpty { byArtist[a, default: [:]][g, default: 0] += 1 }
                if let b = albumOf[t.id] { byAlbum[b, default: [:]][g, default: 0] += 1 }
            }
        }
        func top(_ m: [String: Int]?) -> [String] { (m ?? [:]).sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map(\.key) }
        let artists = byArtist.mapValues(top), albums = byAlbum.mapValues(top)
        for t in tracks {
            let a = artistOf[t.id] ?? ""
            let around = (albumOf[t.id].flatMap { albums[$0] } ?? []) + (artists[a] ?? []) + (artistGenres[a] ?? []).prefix(4)
            if let p = GenreProfile(own: names(t), around: around) { profiles[t.id] = p }
        }
    }
    public subscript(_ id: UUID) -> GenreProfile? { profiles[id] }
}
