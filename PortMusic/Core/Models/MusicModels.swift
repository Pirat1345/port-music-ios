import Foundation

// MARK: - Band-Aware Multi-Artist Parser
public enum PortArtistParser {
    private static let protectedArtistNames: [String] = [
        "Crosby, Stills, Nash & Young",
        "King Gizzard & The Lizard Wizard",
        "Nick Cave & The Bad Seeds",
        "Tom Petty & The Heartbreakers",
        "Bob Marley & The Wailers",
        "Daryl Hall & John Oates",
        "Dimitri Vegas & Like Mike",
        "Florence + The Machine",
        "Gladys Knight & The Pips",
        "Sly & The Family Stone",
        "Earth, Wind & Fire",
        "Blood, Sweat & Tears",
        "Crosby, Stills & Nash",
        "Hootie & The Blowfish",
        "Echo & The Bunnymen",
        "Katrina & The Waves",
        "Huey Lewis & The News",
        "Major Lazer & DJ Snake",
        "Macklemore & Ryan Lewis",
        "Mackelmore & Ryan Lewis",
        "Showtek & Justin Prime",
        "Of Monsters and Men",
        "Derek & The Dominos",
        "Simon & Garfunkel",
        "Kruder & Dorfmeister",
        "Kool & The Gang",
        "Mumford & Sons",
        "Ike & Tina Turner",
        "Tyler, The Creator",
        "Portugal. The Man",
        "Axwell & Ingrosso",
        "DVBBS & Borgeous",
        "Chaka Demus & Pliers",
        "Angus & Julia Stone",
        "Brooks & Dunn",
        "Chase & Status",
        "Tegan and Sara",
        "Above & Beyond",
        "Hall & Oates",
        "Sam & Dave",
        "Sonny & Cher",
        "Tears for Fears",
        "Guns N' Roses",
        "Panic! At The Disco",
        "Aly & AJ",
        "AC/DC",
        "W & W",
        "W&W"
    ]

    private static let knownSoloTheArtists: Set<String> = [
        "the weeknd", "the kid laroi", "the game", "the chainsmokers",
        "the alchemist", "the neighborhood", "the neighbourhood", "the killers",
        "the script", "the lumineers", "the 1975", "the verve", "the offspring",
        "the cranberries", "the doors", "the beatles", "the rolling stones",
        "the police", "the cure", "the smiths", "the xx", "the blaze",
        "the prodigy", "the chemical brothers", "the notorious b.i.g."
    ]

    private static let invalidTokens: Set<String> = [
        "und", "and", "feat", "ft", "feat.", "ft.", "featuring", "with",
        "&", "+", ",", ";", "/", "•", "-", "–", "—", "x", "×", "unbekannter interpret"
    ]

    private static let protectedArtistRegexes: [(needle: String, regex: NSRegularExpression)] = {
        protectedArtistNames.compactMap { band in
            let escaped = NSRegularExpression.escapedPattern(for: band)
            guard let regex = try? NSRegularExpression(
                pattern: "(?<![\\p{L}\\p{N}])\(escaped)(?![\\p{L}\\p{N}])",
                options: [.caseInsensitive]
            ) else { return nil }
            return (band.lowercased(), regex)
        }
    }()

    private static let compactDuoRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "\\b[A-Za-z0-9]{1,4}&[A-Za-z0-9]{1,4}\\b",
        options: []
    )

    private static let ampTheRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "^([^,&]+)\\s+&\\s+(The\\s+.+)$",
        options: [.caseInsensitive]
    )

    private static let splitDelimitersRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\s*(?:\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b|\band\b|\bund\b|&|,|;|\+|\s\/\s|\sx\s|×|•)\s*"#,
        options: [.caseInsensitive]
    )

    private static let delimiterCharacters = CharacterSet(charactersIn: "&,;+/×•")

    private static func mightContainMultiArtistDelimiter(_ text: String) -> Bool {
        if text.rangeOfCharacter(from: delimiterCharacters) != nil {
            return true
        }
        let lower = text.lowercased()
        return lower.contains("feat")
            || lower.contains("ft")
            || lower.contains("with")
            || lower.contains("and")
            || lower.contains("und")
            || lower.contains(" x ")
    }

    public static func sanitizeList(_ list: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.;:•|#+-–—"))
        for raw in list {
            let cleaned = raw
                .replacingOccurrences(of: "\u{00a0}", with: " ")
                .trimmingCharacters(in: trimSet)
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            let lower = cleaned.lowercased()
            guard !cleaned.isEmpty, !invalidTokens.contains(lower) else { continue }
            if seen.insert(lower).inserted {
                result.append(cleaned)
            }
        }
        return result
    }

    public static func resolve(displayArtist: String, explicitArtists: [String]?) -> [String] {
        if let explicit = explicitArtists {
            let cleaned = sanitizeList(explicit)
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return split(displayArtist)
    }

    public static func split(_ raw: String?) -> [String] {
        guard let raw else { return [] }
        var working = raw
            .replacingOccurrences(of: "\u{00a0}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else { return [] }

        // Fast path: most tracks have a single artist with no multi-artist delimiter.
        if !mightContainMultiArtistDelimiter(working) {
            return sanitizeList([working])
        }

        var protectedMap: [String] = []
        let workingLower = working.lowercased()

        // 1. Protect explicit band/duo names (pre-compiled regexes, filtered by substring)
        for entry in protectedArtistRegexes where workingLower.contains(entry.needle) {
            let ns = working as NSString
            let matches = entry.regex.matches(in: working, range: NSRange(location: 0, length: ns.length))
            for m in matches.reversed() {
                let original = (working as NSString).substring(with: m.range)
                let token = "__PMART_\(protectedMap.count)__"
                protectedMap.append(original)
                working = (working as NSString).replacingCharacters(in: m.range, with: token)
            }
        }

        let hadComma = working.contains(",")

        // 2. Protect compact "X&Y" duos (e.g. W&W, M&M)
        if working.contains("&"), let compactRe = compactDuoRegex {
            let matches = compactRe.matches(in: working, range: NSRange(location: 0, length: (working as NSString).length))
            for m in matches.reversed() {
                let original = (working as NSString).substring(with: m.range)
                let token = "__PMART_\(protectedMap.count)__"
                protectedMap.append(original)
                working = (working as NSString).replacingCharacters(in: m.range, with: token)
            }
        }

        // 3. Protect standalone "Artist & The Group" only if not a comma list and right side isn't a known solo "The ..." artist
        if !hadComma,
           working.contains("&"),
           let ampTheRe = ampTheRegex,
           let match = ampTheRe.firstMatch(in: working, range: NSRange(location: 0, length: (working as NSString).length)),
           match.numberOfRanges >= 3 {
            let rightPart = (working as NSString).substring(with: match.range(at: 2))
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if !knownSoloTheArtists.contains(rightPart) {
                let token = "__PMART_\(protectedMap.count)__"
                protectedMap.append(working)
                working = token
            }
        }

        // 4. Split by multi-artist delimiters (pre-compiled regex)
        var pieces: [String]
        if let splitRe = splitDelimitersRegex {
            let ns = working as NSString
            let range = NSRange(location: 0, length: ns.length)
            let matches = splitRe.matches(in: working, range: range)
            var temp: [String] = []
            var cursor = 0
            for m in matches {
                if m.range.location >= cursor {
                    temp.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
                }
                cursor = m.range.location + m.range.length
            }
            if cursor <= ns.length {
                temp.append(ns.substring(from: cursor))
            }
            pieces = temp
        } else {
            pieces = [working]
        }

        let restored = pieces.map { piece -> String in
            var s = piece
            for (idx, original) in protectedMap.enumerated() {
                s = s.replacingOccurrences(of: "__PMART_\(idx)__", with: original)
            }
            return s
        }

        return sanitizeList(restored)
    }
}

// MARK: - Unified App Track Model
public struct Track: Identifiable, Codable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let artist: String
    public let artists: [String]?
    public let album: String?
    public let duration: String
    public let durationSeconds: Double
    public let coverUrl: String?
    public let isLive: Bool // Invariante: Immer false fuer Musik-Tracks
    public let isExplicit: Bool
    public let sourceUrl: String?
    public let genre: String?
    public let releaseYear: Int?
    public let mediaType: String?

    public static let deviceLocalPrefix = "device_local:"

    public var isDeviceLocal: Bool {
        id.hasPrefix(Self.deviceLocalPrefix)
    }

    public var resolvedArtists: [String] {
        PortArtistParser.resolve(displayArtist: artist, explicitArtists: artists)
    }

    public init(
        id: String,
        title: String,
        artist: String,
        artists: [String]? = nil,
        album: String? = nil,
        duration: String = "0:00",
        durationSeconds: Double = 0,
        coverUrl: String? = nil,
        isLive: Bool = false,
        isExplicit: Bool = false,
        sourceUrl: String? = nil,
        genre: String? = nil,
        releaseYear: Int? = nil,
        mediaType: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artists = artists
        self.album = album
        self.duration = duration
        self.durationSeconds = durationSeconds
        self.coverUrl = coverUrl
        self.isLive = isLive
        self.isExplicit = isExplicit
        self.sourceUrl = sourceUrl
        self.genre = genre
        self.releaseYear = releaseYear
        self.mediaType = mediaType
    }

    public var cover: String? { coverUrl }

    enum CodingKeys: String, CodingKey {
        case id, title, name, artist, artists, album, duration, durationSeconds
        case duration_seconds, duration_secs, durationSecs
        case coverUrl = "cover_url"
        case coverUrlAlt = "coverUrl"
        case cover, artworkUrl
        case isLive = "is_live"
        case isExplicit = "is_explicit"
        case isExplicitAlt = "isExplicit"
        case explicitContent = "explicit_content"
        case sourceUrl
        case sourceUrlSnake = "source_url"
        case genre
        case releaseYear
        case releaseYearSnake = "release_year"
        case mediaType
        case mediaTypeSnake = "media_type"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.title = (try? container.decode(String.self, forKey: .title))
            ?? (try? container.decode(String.self, forKey: .name))
            ?? "Unbekannter Titel"
        self.artist = (try? container.decode(String.self, forKey: .artist)) ?? "Unbekannter Interpret"
        self.artists = try? container.decodeIfPresent([String].self, forKey: .artists)
        self.album = try? container.decodeIfPresent(String.self, forKey: .album)

        var durSec: Double = 0.0
        if let ds = try? container.decodeIfPresent(Double.self, forKey: .durationSeconds) {
            durSec = ds
        } else if let dsInt = try? container.decodeIfPresent(Int.self, forKey: .durationSeconds) {
            durSec = Double(dsInt)
        } else if let dsSnake = try? container.decodeIfPresent(Double.self, forKey: .duration_seconds) {
            durSec = dsSnake
        } else if let dsSnakeInt = try? container.decodeIfPresent(Int.self, forKey: .duration_seconds) {
            durSec = Double(dsSnakeInt)
        } else if let dsSecs = try? container.decodeIfPresent(Double.self, forKey: .duration_secs) {
            durSec = dsSecs
        } else if let dsSecsInt = try? container.decodeIfPresent(Int.self, forKey: .duration_secs) {
            durSec = Double(dsSecsInt)
        }

        var durStr: String = "0:00"
        if let dStr = try? container.decodeIfPresent(String.self, forKey: .duration) {
            durStr = dStr
            if durSec <= 0 {
                let clean = dStr.trimmingCharacters(in: .whitespacesAndNewlines)
                if let direct = Double(clean), direct > 0 {
                    durSec = direct
                } else {
                    let parts = clean.split(separator: ":").compactMap { Double($0) }
                    if parts.count == 2 {
                        durSec = parts[0] * 60.0 + parts[1]
                    } else if parts.count == 3 {
                        durSec = parts[0] * 3600.0 + parts[1] * 60.0 + parts[2]
                    }
                }
            }
        } else if let dNum = try? container.decodeIfPresent(Double.self, forKey: .duration) {
            durSec = durSec > 0 ? durSec : dNum
            let m = Int(durSec) / 60
            let s = Int(durSec) % 60
            durStr = String(format: "%d:%02d", m, s)
        } else if let dInt = try? container.decodeIfPresent(Int.self, forKey: .duration) {
            durSec = durSec > 0 ? durSec : Double(dInt)
            let m = Int(durSec) / 60
            let s = Int(durSec) % 60
            durStr = String(format: "%d:%02d", m, s)
        }

        if durStr == "0:00" && durSec > 0 {
            let m = Int(durSec) / 60
            let s = Int(durSec) % 60
            durStr = String(format: "%d:%02d", m, s)
        }

        self.duration = durStr
        self.durationSeconds = durSec

        var cov = try? container.decodeIfPresent(String.self, forKey: .coverUrl)
        if cov == nil {
            cov = try? container.decodeIfPresent(String.self, forKey: .coverUrlAlt)
        }
        if cov == nil {
            cov = try? container.decodeIfPresent(String.self, forKey: .cover)
        }
        if cov == nil {
            cov = try? container.decodeIfPresent(String.self, forKey: .artworkUrl)
        }
        self.coverUrl = cov

        self.isLive = false

        var exp = try? container.decodeIfPresent(Bool.self, forKey: .isExplicit)
        if exp == nil {
            exp = try? container.decodeIfPresent(Bool.self, forKey: .isExplicitAlt)
        }
        if exp == nil {
            exp = try? container.decodeIfPresent(Bool.self, forKey: .explicitContent)
        }
        self.isExplicit = exp ?? false
        self.sourceUrl = (try? container.decodeIfPresent(String.self, forKey: .sourceUrl))
            ?? (try? container.decodeIfPresent(String.self, forKey: .sourceUrlSnake))
        self.genre = try? container.decodeIfPresent(String.self, forKey: .genre)
        self.releaseYear = (try? container.decodeIfPresent(Int.self, forKey: .releaseYear))
            ?? (try? container.decodeIfPresent(Int.self, forKey: .releaseYearSnake))
        self.mediaType = (try? container.decodeIfPresent(String.self, forKey: .mediaType))
            ?? (try? container.decodeIfPresent(String.self, forKey: .mediaTypeSnake))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(artist, forKey: .artist)
        try container.encodeIfPresent(artists, forKey: .artists)
        try container.encodeIfPresent(album, forKey: .album)
        try container.encode(duration, forKey: .duration)
        try container.encode(durationSeconds, forKey: .durationSeconds)
        try container.encodeIfPresent(coverUrl, forKey: .coverUrl)
        try container.encode(isLive, forKey: .isLive)
        try container.encode(isExplicit, forKey: .isExplicit)
        try container.encodeIfPresent(sourceUrl, forKey: .sourceUrl)
        try container.encodeIfPresent(genre, forKey: .genre)
        try container.encodeIfPresent(releaseYear, forKey: .releaseYear)
        try container.encodeIfPresent(mediaType, forKey: .mediaType)
    }
}

// MARK: - Discovery API Models
public struct DiscoveryTrack: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let artist: String
    public let artists: [String]?
    public let album: String?
    public let duration: String?
    public let durationSeconds: Int?
    public let cover: String?
    public let sourceUrl: String?
    public let storageType: String?
    public let sourceType: String?
    public let isExplicit: Bool?
    public let genre: String?
    public let releaseYear: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, name, artist, artists, album, duration, durationSeconds
        case duration_seconds, duration_secs, durationSecs
        case durationStr = "duration_str"
        case cover, coverUrl = "cover_url"
        case sourceUrl = "source_url"
        case sourceUrlAlt = "sourceUrl"
        case storageType = "storage_type"
        case storageTypeAlt = "storageType"
        case sourceType = "source_type"
        case sourceTypeAlt = "sourceType"
        case isExplicit = "is_explicit"
        case isExplicitAlt = "isExplicit"
        case explicitContent = "explicit_content"
        case genre
        case releaseYear
        case releaseYearSnake = "release_year"
    }

    public init(
        id: String,
        title: String,
        artist: String,
        artists: [String]? = nil,
        album: String? = nil,
        duration: String? = nil,
        durationSeconds: Int? = nil,
        cover: String? = nil,
        sourceUrl: String? = nil,
        storageType: String? = nil,
        sourceType: String? = nil,
        isExplicit: Bool? = nil,
        genre: String? = nil,
        releaseYear: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artists = artists
        self.album = album
        self.duration = duration
        self.durationSeconds = durationSeconds
        self.cover = cover
        self.sourceUrl = sourceUrl
        self.storageType = storageType
        self.sourceType = sourceType
        self.isExplicit = isExplicit
        self.genre = genre
        self.releaseYear = releaseYear
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.title = (try? container.decode(String.self, forKey: .title))
            ?? (try? container.decode(String.self, forKey: .name))
            ?? "Unbekannter Titel"
        self.artist = (try? container.decode(String.self, forKey: .artist)) ?? "Unbekannter Interpret"
        self.artists = try? container.decodeIfPresent([String].self, forKey: .artists)
        self.album = try? container.decodeIfPresent(String.self, forKey: .album)

        var sec: Int? = nil
        if let ds = try? container.decodeIfPresent(Int.self, forKey: .durationSeconds) {
            sec = ds
        } else if let dsDouble = try? container.decodeIfPresent(Double.self, forKey: .durationSeconds) {
            sec = Int(dsDouble)
        } else if let dsSnake = try? container.decodeIfPresent(Int.self, forKey: .duration_seconds) {
            sec = dsSnake
        } else if let dsSnakeDbl = try? container.decodeIfPresent(Double.self, forKey: .duration_seconds) {
            sec = Int(dsSnakeDbl)
        } else if let dsSecs = try? container.decodeIfPresent(Int.self, forKey: .duration_secs) {
            sec = dsSecs
        } else if let dsSecsDbl = try? container.decodeIfPresent(Double.self, forKey: .duration_secs) {
            sec = Int(dsSecsDbl)
        }

        var dString: String? = (try? container.decodeIfPresent(String.self, forKey: .duration))
            ?? (try? container.decodeIfPresent(String.self, forKey: .durationStr))
        if dString == nil {
            if let dNum = try? container.decodeIfPresent(Double.self, forKey: .duration) {
                sec = sec ?? Int(dNum)
                dString = String(format: "%d:%02d", Int(dNum) / 60, Int(dNum) % 60)
            } else if let dInt = try? container.decodeIfPresent(Int.self, forKey: .duration) {
                sec = sec ?? dInt
                dString = String(format: "%d:%02d", dInt / 60, dInt % 60)
            }
        }

        if (sec == nil || sec == 0), let str = dString {
            let clean = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if let direct = Int(clean), direct > 0 {
                sec = direct
            } else {
                let parts = clean.split(separator: ":").compactMap { Int($0) }
                if parts.count == 2 {
                    sec = parts[0] * 60 + parts[1]
                } else if parts.count == 3 {
                    sec = parts[0] * 3600 + parts[1] * 60 + parts[2]
                }
            }
        }

        if (dString == nil || dString == "0:00"), let s = sec, s > 0 {
            dString = String(format: "%d:%02d", s / 60, s % 60)
        }

        self.duration = dString
        self.durationSeconds = sec

        self.cover = (try? container.decodeIfPresent(String.self, forKey: .cover))
            ?? (try? container.decodeIfPresent(String.self, forKey: .coverUrl))

        self.sourceUrl = (try? container.decodeIfPresent(String.self, forKey: .sourceUrl))
            ?? (try? container.decodeIfPresent(String.self, forKey: .sourceUrlAlt))

        self.storageType = (try? container.decodeIfPresent(String.self, forKey: .storageType))
            ?? (try? container.decodeIfPresent(String.self, forKey: .storageTypeAlt))

        self.sourceType = (try? container.decodeIfPresent(String.self, forKey: .sourceType))
            ?? (try? container.decodeIfPresent(String.self, forKey: .sourceTypeAlt))

        self.isExplicit = (try? container.decodeIfPresent(Bool.self, forKey: .isExplicit))
            ?? (try? container.decodeIfPresent(Bool.self, forKey: .isExplicitAlt))
            ?? (try? container.decodeIfPresent(Bool.self, forKey: .explicitContent))
        self.genre = try? container.decodeIfPresent(String.self, forKey: .genre)
        self.releaseYear = (try? container.decodeIfPresent(Int.self, forKey: .releaseYear))
            ?? (try? container.decodeIfPresent(Int.self, forKey: .releaseYearSnake))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(artist, forKey: .artist)
        try container.encodeIfPresent(artists, forKey: .artists)
        try container.encodeIfPresent(album, forKey: .album)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try container.encodeIfPresent(cover, forKey: .cover)
        try container.encodeIfPresent(sourceUrl, forKey: .sourceUrl)
        try container.encodeIfPresent(storageType, forKey: .storageType)
        try container.encodeIfPresent(sourceType, forKey: .sourceType)
        try container.encodeIfPresent(isExplicit, forKey: .isExplicit)
        try container.encodeIfPresent(genre, forKey: .genre)
        try container.encodeIfPresent(releaseYear, forKey: .releaseYear)
    }

    public func toTrack() -> Track {
        Track(
            id: id,
            title: title,
            artist: artist,
            artists: artists,
            album: album,
            duration: duration ?? "0:00",
            durationSeconds: Double(durationSeconds ?? 0),
            coverUrl: cover,
            isLive: false,
            isExplicit: isExplicit ?? false,
            sourceUrl: sourceUrl,
            genre: genre,
            releaseYear: releaseYear
        )
    }
}

public struct DiscoveryChartTrack: Codable, Identifiable {
    public let id: String
    public let title: String
    public let artist: String
    public let artists: [String]?
    public let album: String?
    public let duration: String?
    public let durationSeconds: Int?
    public let cover: String?
    public let rank: Int?
    public let isExplicit: Bool?
    public let genre: String?
    public let releaseYear: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, name, artist, artists, album, duration, durationSeconds
        case duration_seconds, duration_secs
        case cover, coverUrl = "cover_url"
        case rank
        case isExplicit = "is_explicit"
        case isExplicitAlt = "isExplicit"
        case genre
        case releaseYear
        case releaseYearSnake = "release_year"
    }

    public init(
        id: String,
        title: String,
        artist: String,
        artists: [String]? = nil,
        album: String? = nil,
        duration: String? = nil,
        durationSeconds: Int? = nil,
        cover: String? = nil,
        rank: Int? = nil,
        isExplicit: Bool? = nil,
        genre: String? = nil,
        releaseYear: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artists = artists
        self.album = album
        self.duration = duration
        self.durationSeconds = durationSeconds
        self.cover = cover
        self.rank = rank
        self.isExplicit = isExplicit
        self.genre = genre
        self.releaseYear = releaseYear
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decode(String.self, forKey: .id)) ?? UUID().uuidString
        self.title = (try? container.decode(String.self, forKey: .title))
            ?? (try? container.decode(String.self, forKey: .name))
            ?? "Unbekannter Titel"
        self.artist = (try? container.decode(String.self, forKey: .artist)) ?? "Unbekannter Interpret"
        self.artists = try? container.decodeIfPresent([String].self, forKey: .artists)
        self.album = try? container.decodeIfPresent(String.self, forKey: .album)

        var sec: Int? = nil
        if let ds = try? container.decodeIfPresent(Int.self, forKey: .durationSeconds) {
            sec = ds
        } else if let dsDouble = try? container.decodeIfPresent(Double.self, forKey: .durationSeconds) {
            sec = Int(dsDouble)
        } else if let dsSnake = try? container.decodeIfPresent(Int.self, forKey: .duration_seconds) {
            sec = dsSnake
        } else if let dsSecs = try? container.decodeIfPresent(Int.self, forKey: .duration_secs) {
            sec = dsSecs
        }

        var dString: String? = try? container.decodeIfPresent(String.self, forKey: .duration)
        if (sec == nil || sec == 0), let str = dString {
            let clean = str.trimmingCharacters(in: .whitespacesAndNewlines)
            if let direct = Int(clean), direct > 0 {
                sec = direct
            } else {
                let parts = clean.split(separator: ":").compactMap { Int($0) }
                if parts.count == 2 {
                    sec = parts[0] * 60 + parts[1]
                }
            }
        }
        if (dString == nil || dString == "0:00"), let s = sec, s > 0 {
            dString = String(format: "%d:%02d", s / 60, s % 60)
        }

        self.duration = dString
        self.durationSeconds = sec
        self.cover = (try? container.decodeIfPresent(String.self, forKey: .cover))
            ?? (try? container.decodeIfPresent(String.self, forKey: .coverUrl))
        self.rank = try? container.decodeIfPresent(Int.self, forKey: .rank)
        self.isExplicit = (try? container.decodeIfPresent(Bool.self, forKey: .isExplicit))
            ?? (try? container.decodeIfPresent(Bool.self, forKey: .isExplicitAlt))
        self.genre = try? container.decodeIfPresent(String.self, forKey: .genre)
        self.releaseYear = (try? container.decodeIfPresent(Int.self, forKey: .releaseYear))
            ?? (try? container.decodeIfPresent(Int.self, forKey: .releaseYearSnake))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(artist, forKey: .artist)
        try container.encodeIfPresent(artists, forKey: .artists)
        try container.encodeIfPresent(album, forKey: .album)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try container.encodeIfPresent(cover, forKey: .cover)
        try container.encodeIfPresent(rank, forKey: .rank)
        try container.encodeIfPresent(isExplicit, forKey: .isExplicit)
        try container.encodeIfPresent(genre, forKey: .genre)
        try container.encodeIfPresent(releaseYear, forKey: .releaseYear)
    }

    public func toTrack() -> Track {
        Track(
            id: id,
            title: title,
            artist: artist,
            artists: artists,
            album: album,
            duration: duration ?? "0:00",
            durationSeconds: Double(durationSeconds ?? 0),
            coverUrl: cover,
            isLive: false,
            isExplicit: isExplicit ?? false,
            genre: genre,
            releaseYear: releaseYear
        )
    }
}

public struct DiscoveryAlbum: Codable, Identifiable {
    public let id: String
    public let title: String
    public let artist: String
    public let cover: String?
    public let nbTracks: Int?
}

public struct DiscoveryArtist: Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let picture: String?
    public let nbFan: Int?

    public init(id: String, name: String, picture: String? = nil, nbFan: Int? = nil) {
        self.id = id
        self.name = name
        self.picture = picture
        self.nbFan = nbFan
    }
}

public struct DiscoveryPosterPick: Codable, Identifiable {
    public let id: String
    public let tag: String
    public let title: String
    public let subtitle: String
    public let cover: String
    public let kind: String
    public let targetUrl: String
    public let track: DiscoveryTrack?

    public init(
        id: String,
        tag: String,
        title: String,
        subtitle: String,
        cover: String,
        kind: String,
        targetUrl: String,
        track: DiscoveryTrack? = nil
    ) {
        self.id = id
        self.tag = tag
        self.title = title
        self.subtitle = subtitle
        self.cover = cover
        self.kind = kind
        self.targetUrl = targetUrl
        self.track = track
    }

    public func toTrack() -> Track {
        if let tr = track {
            return tr.toTrack()
        }
        return Track(
            id: id,
            title: title,
            artist: subtitle,
            album: nil,
            duration: "0:00",
            durationSeconds: 0,
            coverUrl: cover,
            isLive: false,
            isExplicit: false
        )
    }
}

public struct DiscoveryPlaylist: Codable, Identifiable {
    public let id: String
    public let title: String
    public let cover: String
    public let nbTracks: Int?
    public let user: String?
    public let folderId: String?
    public let trackCovers: [String]?

    public init(
        id: String,
        title: String,
        cover: String = "",
        nbTracks: Int? = nil,
        user: String? = nil,
        folderId: String? = nil,
        trackCovers: [String]? = nil
    ) {
        self.id = id
        self.title = title
        self.cover = cover
        self.nbTracks = nbTracks
        self.user = user
        self.folderId = folderId
        self.trackCovers = trackCovers
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case name
        case cover
        case coverUrl = "cover_url"
        case nbTracks
        case trackCount
        case user
        case owner = "owner_id"
        case folderId
        case folderIdSnake = "folder_id"
        case trackCovers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decode(String.self, forKey: .id)) ?? UUID().uuidString
        if let t = try? container.decode(String.self, forKey: .title) {
            self.title = t
        } else if let n = try? container.decode(String.self, forKey: .name) {
            self.title = n
        } else {
            self.title = "Playlist"
        }

        if let c = try? container.decode(String.self, forKey: .cover) {
            self.cover = c
        } else if let cu = try? container.decode(String.self, forKey: .coverUrl) {
            self.cover = cu
        } else {
            self.cover = ""
        }

        if let nb = try? container.decode(Int.self, forKey: .nbTracks) {
            self.nbTracks = nb
        } else if let tc = try? container.decode(Int.self, forKey: .trackCount) {
            self.nbTracks = tc
        } else {
            self.nbTracks = nil
        }

        if let u = try? container.decode(String.self, forKey: .user) {
            self.user = u
        } else if let o = try? container.decode(String.self, forKey: .owner) {
            self.user = o
        } else {
            self.user = nil
        }

        self.folderId = (try? container.decodeIfPresent(String.self, forKey: .folderId))
            ?? (try? container.decodeIfPresent(String.self, forKey: .folderIdSnake))
        self.trackCovers = try? container.decodeIfPresent([String].self, forKey: .trackCovers)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(cover, forKey: .cover)
        try container.encodeIfPresent(nbTracks, forKey: .nbTracks)
        try container.encodeIfPresent(user, forKey: .user)
        try container.encodeIfPresent(folderId, forKey: .folderId)
        try container.encodeIfPresent(trackCovers, forKey: .trackCovers)
    }
}

public struct DiscoveryMoodGenre: Codable, Identifiable {
    public let id: String
    public let title: String
    public let cover: String
    public let bgColor: String
}

public struct DiscoveryPersonalShelf: Codable, Identifiable {
    public let id: String
    public let kind: String
    public let title: String
    public let subtitle: String
    public let genre: String?
    public let tracks: [DiscoveryTrack]
}

public struct DiscoveryHomeResponse: Codable {
    public let topPicks: [DiscoveryPosterPick]?
    public let trendingEverywhere: [DiscoveryTrack]?
    public let newMusic: [DiscoveryAlbum]?
    public let todaysTopHits: [DiscoveryChartTrack]?
    public let top100Global: [DiscoveryChartTrack]?
    public let topAlbums: [DiscoveryAlbum]?
    public let topPlaylists: [DiscoveryPlaylist]?
    public let trendingArtists: [DiscoveryArtist]?
    public let trendingAlbums: [DiscoveryAlbum]?
    public let moodsAndGenres: [DiscoveryMoodGenre]?
    public let personalShelves: [DiscoveryPersonalShelf]?
}

public struct DiscoverySearchResponse: Codable {
    public let tracks: [DiscoveryTrack]?
    public let albums: [DiscoveryAlbum]?
    public let artists: [DiscoveryArtist]?
    public let playlists: [DiscoveryPlaylist]?
}

// MARK: - Artist Detail Models (/api/discovery/artist/:name)
public struct DiscoveryArtistTrackItem: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let artist: String
    public let artists: [String]?
    public let album: String?
    public let duration: String?
    public let durationSeconds: Double?
    public let cover: String?
    public let isExplicit: Bool?
    public let rank: Int?
    public let trackNumber: Int?
    public let sourceUrl: String?
    public let genre: String?
    public let releaseYear: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, artist, artists, album, duration, durationSeconds
        case duration_seconds, duration_secs
        case cover, isExplicit = "is_explicit", isExplicitAlt = "isExplicit", rank, trackNumber
        case sourceUrl, source_url
        case genre, releaseYear, releaseYearSnake = "release_year"
    }

    public init(
        id: String,
        title: String,
        artist: String,
        artists: [String]? = nil,
        album: String? = nil,
        duration: String? = "0:00",
        durationSeconds: Double? = 0,
        cover: String? = nil,
        isExplicit: Bool? = false,
        rank: Int? = nil,
        trackNumber: Int? = nil,
        sourceUrl: String? = nil,
        genre: String? = nil,
        releaseYear: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artists = artists
        self.album = album
        self.duration = duration
        self.durationSeconds = durationSeconds
        self.cover = cover
        self.isExplicit = isExplicit
        self.rank = rank
        self.trackNumber = trackNumber
        self.sourceUrl = sourceUrl
        self.genre = genre
        self.releaseYear = releaseYear
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        artist = (try? container.decodeIfPresent(String.self, forKey: .artist)) ?? ""
        artists = try? container.decodeIfPresent([String].self, forKey: .artists)
        album = try container.decodeIfPresent(String.self, forKey: .album)
        var durStr = try? container.decodeIfPresent(String.self, forKey: .duration)

        var ds: Double? = nil
        if let d = try? container.decodeIfPresent(Double.self, forKey: .durationSeconds) {
            ds = d
        } else if let dInt = try? container.decodeIfPresent(Int.self, forKey: .durationSeconds) {
            ds = Double(dInt)
        } else if let dSnake = try? container.decodeIfPresent(Double.self, forKey: .duration_seconds) {
            ds = dSnake
        } else if let dSnakeInt = try? container.decodeIfPresent(Int.self, forKey: .duration_seconds) {
            ds = Double(dSnakeInt)
        } else if let dSecs = try? container.decodeIfPresent(Double.self, forKey: .duration_secs) {
            ds = dSecs
        } else if let dSecsInt = try? container.decodeIfPresent(Int.self, forKey: .duration_secs) {
            ds = Double(dSecsInt)
        }

        if (ds == nil || ds == 0), let str = durStr {
            let parts = str.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2 {
                ds = parts[0] * 60.0 + parts[1]
            } else if parts.count == 3 {
                ds = parts[0] * 3600.0 + parts[1] * 60.0 + parts[2]
            }
        }

        if (durStr == nil || durStr == "0:00"), let s = ds, s > 0 {
            durStr = String(format: "%d:%02d", Int(s) / 60, Int(s) % 60)
        }

        duration = durStr
        durationSeconds = ds
        cover = try container.decodeIfPresent(String.self, forKey: .cover)
        isExplicit = (try? container.decodeIfPresent(Bool.self, forKey: .isExplicit))
            ?? (try? container.decodeIfPresent(Bool.self, forKey: .isExplicitAlt))
        rank = try container.decodeIfPresent(Int.self, forKey: .rank)
        trackNumber = try container.decodeIfPresent(Int.self, forKey: .trackNumber)
        sourceUrl = (try? container.decodeIfPresent(String.self, forKey: .sourceUrl))
            ?? (try? container.decodeIfPresent(String.self, forKey: .source_url))
        genre = try? container.decodeIfPresent(String.self, forKey: .genre)
        releaseYear = (try? container.decodeIfPresent(Int.self, forKey: .releaseYear))
            ?? (try? container.decodeIfPresent(Int.self, forKey: .releaseYearSnake))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(artist, forKey: .artist)
        try container.encodeIfPresent(artists, forKey: .artists)
        try container.encodeIfPresent(album, forKey: .album)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try container.encodeIfPresent(cover, forKey: .cover)
        try container.encodeIfPresent(isExplicit, forKey: .isExplicit)
        try container.encodeIfPresent(rank, forKey: .rank)
        try container.encodeIfPresent(trackNumber, forKey: .trackNumber)
        try container.encodeIfPresent(sourceUrl, forKey: .sourceUrl)
        try container.encodeIfPresent(genre, forKey: .genre)
        try container.encodeIfPresent(releaseYear, forKey: .releaseYear)
    }

    public func toTrack(fallbackCover: String? = nil, fallbackAlbum: String? = nil) -> Track {
        var calculatedSec: Double = durationSeconds ?? 0
        if calculatedSec <= 0, let d = duration {
            let parts = d.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2 {
                calculatedSec = parts[0] * 60.0 + parts[1]
            }
        }
        return Track(
            id: id,
            title: title,
            artist: artist,
            artists: artists,
            album: album ?? fallbackAlbum,
            duration: duration ?? "0:00",
            durationSeconds: calculatedSec,
            coverUrl: cover ?? fallbackCover,
            isLive: false,
            isExplicit: isExplicit ?? false,
            sourceUrl: sourceUrl,
            genre: genre,
            releaseYear: releaseYear
        )
    }
}

public struct DiscoveryArtistAlbumItem: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let artist: String?
    public let cover: String?
    public let year: Int?
    public let nbTracks: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, name, artist, cover, year, nbTracks
    }

    public init(
        id: String,
        title: String,
        artist: String? = nil,
        cover: String? = nil,
        year: Int? = nil,
        nbTracks: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.cover = cover
        self.year = year
        self.nbTracks = nbTracks
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        if let t = try container.decodeIfPresent(String.self, forKey: .title) {
            title = t
        } else if let n = try container.decodeIfPresent(String.self, forKey: .name) {
            title = n
        } else {
            title = "Album"
        }
        artist = try container.decodeIfPresent(String.self, forKey: .artist)
        cover = try container.decodeIfPresent(String.self, forKey: .cover)
        year = try container.decodeIfPresent(Int.self, forKey: .year)
        nbTracks = try container.decodeIfPresent(Int.self, forKey: .nbTracks)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(artist, forKey: .artist)
        try container.encodeIfPresent(cover, forKey: .cover)
        try container.encodeIfPresent(year, forKey: .year)
        try container.encodeIfPresent(nbTracks, forKey: .nbTracks)
    }
}

public struct DiscoveryRelatedArtistItem: Codable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let picture: String?
    public let nbFan: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, picture, cover, nbFan
    }

    public init(id: String, name: String, picture: String? = nil, nbFan: Int? = nil) {
        self.id = id
        self.name = name
        self.picture = picture
        self.nbFan = nbFan
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        if let pic = try container.decodeIfPresent(String.self, forKey: .picture) {
            picture = pic
        } else {
            picture = try container.decodeIfPresent(String.self, forKey: .cover)
        }
        nbFan = try container.decodeIfPresent(Int.self, forKey: .nbFan)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(picture, forKey: .picture)
        try container.encodeIfPresent(nbFan, forKey: .nbFan)
    }
}

public struct DiscoveryArtistPlaylistItem: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let cover: String?

    public init(id: String, title: String, cover: String? = nil) {
        self.id = id
        self.title = title
        self.cover = cover
    }
}

public struct DiscoveryArtistVideoItem: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let artist: String
    public let thumbnail: String?
    public let previewUrl: String?

    enum CodingKeys: String, CodingKey {
        case id, title, artist, thumbnail, previewUrl, preview_url
    }

    public init(
        id: String,
        title: String,
        artist: String,
        thumbnail: String? = nil,
        previewUrl: String? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.thumbnail = thumbnail
        self.previewUrl = previewUrl
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        artist = (try? container.decodeIfPresent(String.self, forKey: .artist)) ?? ""
        thumbnail = try container.decodeIfPresent(String.self, forKey: .thumbnail)
        previewUrl = (try? container.decodeIfPresent(String.self, forKey: .previewUrl))
            ?? (try? container.decodeIfPresent(String.self, forKey: .preview_url))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(artist, forKey: .artist)
        try container.encodeIfPresent(thumbnail, forKey: .thumbnail)
        try container.encodeIfPresent(previewUrl, forKey: .previewUrl)
    }
}

public struct DiscoveryArtistTracksResponse: Codable {
    public let success: Bool?
    public let tracks: [DiscoveryArtistTrackItem]?
    public let total: Int?
}

public struct DiscoveryArtistDetailData: Codable, Identifiable {
    public let id: String
    public let name: String
    public let picture: String?
    public let nbFan: Int?
    public let description: String?
    public let country: String?
    public let beginDate: String?
    public let artistType: String?
    public let mbid: String?
    public let wikiUrl: String?
    public let isCustomCover: Bool
    public let topTracks: [DiscoveryArtistTrackItem]
    public let albums: [DiscoveryArtistAlbumItem]
    public let singles: [DiscoveryArtistAlbumItem]
    public let related: [DiscoveryRelatedArtistItem]
    public let playlists: [DiscoveryArtistPlaylistItem]
    public let videos: [DiscoveryArtistVideoItem]

    enum CodingKeys: String, CodingKey {
        case id, name, picture, cover, nbFan, description
        case country, beginDate, artistType, mbid, wikiUrl, isCustomCover
        case topTracks, albums, singles, related, relatedArtists, playlists, videos
    }

    public init(
        id: String,
        name: String,
        picture: String? = nil,
        nbFan: Int? = nil,
        description: String? = nil,
        country: String? = nil,
        beginDate: String? = nil,
        artistType: String? = nil,
        mbid: String? = nil,
        wikiUrl: String? = nil,
        isCustomCover: Bool = false,
        topTracks: [DiscoveryArtistTrackItem] = [],
        albums: [DiscoveryArtistAlbumItem] = [],
        singles: [DiscoveryArtistAlbumItem] = [],
        related: [DiscoveryRelatedArtistItem] = [],
        playlists: [DiscoveryArtistPlaylistItem] = [],
        videos: [DiscoveryArtistVideoItem] = []
    ) {
        self.id = id
        self.name = name
        self.picture = picture
        self.nbFan = nbFan
        self.description = description
        self.country = country
        self.beginDate = beginDate
        self.artistType = artistType
        self.mbid = mbid
        self.wikiUrl = wikiUrl
        self.isCustomCover = isCustomCover
        self.topTracks = topTracks
        self.albums = albums
        self.singles = singles
        self.related = related
        self.playlists = playlists
        self.videos = videos
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        if let pic = try container.decodeIfPresent(String.self, forKey: .picture) {
            picture = pic
        } else {
            picture = try container.decodeIfPresent(String.self, forKey: .cover)
        }
        nbFan = try container.decodeIfPresent(Int.self, forKey: .nbFan)
        description = try container.decodeIfPresent(String.self, forKey: .description)
        country = try container.decodeIfPresent(String.self, forKey: .country)
        beginDate = try container.decodeIfPresent(String.self, forKey: .beginDate)
        artistType = try container.decodeIfPresent(String.self, forKey: .artistType)
        mbid = try container.decodeIfPresent(String.self, forKey: .mbid)
        wikiUrl = try container.decodeIfPresent(String.self, forKey: .wikiUrl)
        isCustomCover = (try? container.decodeIfPresent(Bool.self, forKey: .isCustomCover)) ?? false
        topTracks = (try? container.decodeIfPresent([DiscoveryArtistTrackItem].self, forKey: .topTracks)) ?? []
        albums = (try? container.decodeIfPresent([DiscoveryArtistAlbumItem].self, forKey: .albums)) ?? []
        singles = (try? container.decodeIfPresent([DiscoveryArtistAlbumItem].self, forKey: .singles)) ?? []
        if let rel = try? container.decodeIfPresent([DiscoveryRelatedArtistItem].self, forKey: .related) {
            related = rel
        } else if let relArtists = try? container.decodeIfPresent([DiscoveryRelatedArtistItem].self, forKey: .relatedArtists) {
            related = relArtists
        } else {
            related = []
        }
        playlists = (try? container.decodeIfPresent([DiscoveryArtistPlaylistItem].self, forKey: .playlists)) ?? []
        videos = (try? container.decodeIfPresent([DiscoveryArtistVideoItem].self, forKey: .videos)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(picture, forKey: .picture)
        try container.encodeIfPresent(nbFan, forKey: .nbFan)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(country, forKey: .country)
        try container.encodeIfPresent(beginDate, forKey: .beginDate)
        try container.encodeIfPresent(artistType, forKey: .artistType)
        try container.encodeIfPresent(mbid, forKey: .mbid)
        try container.encodeIfPresent(wikiUrl, forKey: .wikiUrl)
        try container.encode(isCustomCover, forKey: .isCustomCover)
        try container.encode(topTracks, forKey: .topTracks)
        try container.encode(albums, forKey: .albums)
        try container.encode(singles, forKey: .singles)
        try container.encode(related, forKey: .related)
        try container.encode(playlists, forKey: .playlists)
        try container.encode(videos, forKey: .videos)
    }
}

public struct DiscoveryArtistResponse: Codable {
    public let success: Bool?
    public let artist: DiscoveryArtistDetailData?
}

// MARK: - Album Detail Models (/api/discovery/album/:id)
public struct DiscoveryAlbumDetailData: Codable, Identifiable {
    public let id: String
    public let title: String
    public let artist: String
    public let cover: String?
    public let year: Int?
    public let trackCount: Int?
    public let duration: String?
    public let durationSeconds: Double?
    public let tracks: [DiscoveryArtistTrackItem]

    enum CodingKeys: String, CodingKey {
        case id, title, name, artist, cover, year, trackCount, duration, durationSeconds, tracks
    }

    public init(
        id: String,
        title: String,
        artist: String,
        cover: String? = nil,
        year: Int? = nil,
        trackCount: Int? = nil,
        duration: String? = nil,
        durationSeconds: Double? = nil,
        tracks: [DiscoveryArtistTrackItem] = []
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.cover = cover
        self.year = year
        self.trackCount = trackCount
        self.duration = duration
        self.durationSeconds = durationSeconds
        self.tracks = tracks
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        if let t = try container.decodeIfPresent(String.self, forKey: .title) {
            title = t
        } else if let n = try container.decodeIfPresent(String.self, forKey: .name) {
            title = n
        } else {
            title = "Album"
        }
        artist = (try? container.decodeIfPresent(String.self, forKey: .artist)) ?? "Unbekannt"
        cover = try container.decodeIfPresent(String.self, forKey: .cover)
        year = try container.decodeIfPresent(Int.self, forKey: .year)
        trackCount = try container.decodeIfPresent(Int.self, forKey: .trackCount)
        duration = try container.decodeIfPresent(String.self, forKey: .duration)
        if let ds = try? container.decodeIfPresent(Double.self, forKey: .durationSeconds) {
            durationSeconds = ds
        } else if let dsInt = try? container.decodeIfPresent(Int.self, forKey: .durationSeconds) {
            durationSeconds = Double(dsInt)
        } else {
            durationSeconds = nil
        }
        tracks = (try? container.decodeIfPresent([DiscoveryArtistTrackItem].self, forKey: .tracks)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(artist, forKey: .artist)
        try container.encodeIfPresent(cover, forKey: .cover)
        try container.encodeIfPresent(year, forKey: .year)
        try container.encodeIfPresent(trackCount, forKey: .trackCount)
        try container.encodeIfPresent(duration, forKey: .duration)
        try container.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try container.encode(tracks, forKey: .tracks)
    }
}

public struct DiscoveryAlbumResponse: Codable {
    public let success: Bool?
    public let album: DiscoveryAlbumDetailData?
}

// MARK: - Playlist Detail Models (/api/discovery/playlist/:id)
public struct DiscoveryPlaylistDetailData: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let description: String?
    public let cover: String?
    public let heroArtwork: String?
    public let motionVideo: String?
    public let user: String?
    public let nbTracks: Int?
    public let tracks: [DiscoveryTrack]

    enum CodingKeys: String, CodingKey {
        case id, title, name, description, cover, heroArtwork, motionVideo, user, nbTracks, tracks
    }

    public init(
        id: String,
        title: String,
        description: String? = nil,
        cover: String? = nil,
        heroArtwork: String? = nil,
        motionVideo: String? = nil,
        user: String? = nil,
        nbTracks: Int? = nil,
        tracks: [DiscoveryTrack] = []
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.cover = cover
        self.heroArtwork = heroArtwork
        self.motionVideo = motionVideo
        self.user = user
        self.nbTracks = nbTracks
        self.tracks = tracks
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        if let t = try container.decodeIfPresent(String.self, forKey: .title) {
            title = t
        } else if let n = try container.decodeIfPresent(String.self, forKey: .name) {
            title = n
        } else {
            title = "Playlist"
        }
        description = try container.decodeIfPresent(String.self, forKey: .description)
        cover = try container.decodeIfPresent(String.self, forKey: .cover)
        heroArtwork = try container.decodeIfPresent(String.self, forKey: .heroArtwork)
        motionVideo = try container.decodeIfPresent(String.self, forKey: .motionVideo)
        user = try container.decodeIfPresent(String.self, forKey: .user)
        nbTracks = try container.decodeIfPresent(Int.self, forKey: .nbTracks)
        tracks = (try? container.decodeIfPresent([DiscoveryTrack].self, forKey: .tracks)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(cover, forKey: .cover)
        try container.encodeIfPresent(heroArtwork, forKey: .heroArtwork)
        try container.encodeIfPresent(motionVideo, forKey: .motionVideo)
        try container.encodeIfPresent(user, forKey: .user)
        try container.encodeIfPresent(nbTracks, forKey: .nbTracks)
        try container.encode(tracks, forKey: .tracks)
    }

    public static func == (lhs: DiscoveryPlaylistDetailData, rhs: DiscoveryPlaylistDetailData) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.cover == rhs.cover && lhs.tracks == rhs.tracks
    }
}

public struct DiscoveryPlaylistResponse: Codable {
    public let success: Bool?
    public let id: String?
    public let title: String?
    public let description: String?
    public let cover: String?
    public let heroArtwork: String?
    public let motionVideo: String?
    public let tracks: [DiscoveryTrack]?

    public func toDetailData() -> DiscoveryPlaylistDetailData? {
        guard let id = id else { return nil }
        return DiscoveryPlaylistDetailData(
            id: id,
            title: title ?? "Playlist",
            description: description,
            cover: cover,
            heroArtwork: heroArtwork,
            motionVideo: motionVideo,
            user: nil,
            nbTracks: tracks?.count,
            tracks: tracks ?? []
        )
    }
}

// MARK: - Synchronized Lyrics Model (Feature #18)
public struct LyricWord: Identifiable, Equatable, Hashable {
    public let id: Int
    public let text: String
    public let start: Double
    public let end: Double
    public let joined: Bool

    public init(id: Int, text: String, start: Double, end: Double, joined: Bool = false) {
        self.id = id
        self.text = text
        self.start = start
        self.end = end
        self.joined = joined
    }
}

public struct LyricLine: Identifiable, Equatable, Hashable {
    public let id: String
    public let time: Double
    public let endTime: Double?
    public let text: String
    public let words: [LyricWord]
    public let isBackground: Bool
    public let isTimed: Bool

    public init(
        id: String = UUID().uuidString,
        time: Double,
        endTime: Double? = nil,
        text: String,
        words: [LyricWord] = [],
        isBackground: Bool = false,
        isTimed: Bool = true
    ) {
        self.id = id
        self.time = time
        self.endTime = endTime
        self.text = text
        self.words = words
        self.isBackground = isBackground
        self.isTimed = isTimed
    }
}

private func parseLyricTimestampFraction(_ str: Substring) -> Double {
    let digits = String(str)
    guard !digits.isEmpty, let val = Double("0." + digits) else { return 0.0 }
    return val
}

private func parseELRCWords(rawAfterTag: String, fallbackStart: Double?) -> (cleanText: String, words: [LyricWord]) {
    let wordPattern = "<(\\d{1,2}):(\\d{2})(?:\\.(\\d{1,3}))?>"
    guard let wordRegex = try? NSRegularExpression(pattern: wordPattern) else {
        let cleaned = rawAfterTag.replacingOccurrences(of: "\\s+([,\\.?\\!;:\\)\\]\\}%])", with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return (cleaned, [])
    }

    let ns = rawAfterTag as NSString
    let fullRange = NSRange(location: 0, length: ns.length)
    let matches = wordRegex.matches(in: rawAfterTag, options: [], range: fullRange)
    if matches.isEmpty {
        let cleaned = rawAfterTag.replacingOccurrences(of: "\\s+([,\\.?\\!;:\\)\\]\\}%])", with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return (cleaned, [])
    }

    struct RawWordToken {
        var text: String
        var start: Double
        var end: Double
        var joined: Bool = false
    }

    func matchSeconds(_ m: NSTextCheckingResult) -> Double {
        let minVal = Double(ns.substring(with: m.range(at: 1))) ?? 0
        let secVal = Double(ns.substring(with: m.range(at: 2))) ?? 0
        var frac = 0.0
        let fracRange = m.range(at: 3)
        if fracRange.location != NSNotFound {
            frac = parseLyricTimestampFraction(Substring(ns.substring(with: fracRange)))
        }
        return minVal * 60.0 + secVal + frac
    }

    var tokens: [RawWordToken] = []
    for i in 0..<matches.count {
        let m = matches[i]
        let nextM = (i + 1 < matches.count) ? matches[i + 1] : nil
        let start = matchSeconds(m)
        let contentStart = m.range.location + m.range.length
        let contentEnd = nextM?.range.location ?? ns.length
        let sliceRange = NSRange(location: contentStart, length: max(0, contentEnd - contentStart))
        let wordText = ns.substring(with: sliceRange)
        let nextStart = nextM.map { matchSeconds($0) } ?? (start + 0.35)

        if !wordText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            tokens.append(RawWordToken(text: wordText, start: start, end: max(start + 0.05, nextStart)))
        } else if !tokens.isEmpty {
            tokens[tokens.count - 1].end = max(tokens[tokens.count - 1].start + 0.05, start)
        }
    }

    if let firstStart = tokens.first?.start, let lineStart = fallbackStart, lineStart > 5.0, firstStart < 1.0 {
        let offset = lineStart - firstStart
        for i in tokens.indices {
            tokens[i].start += offset
            tokens[i].end += offset
        }
    }

    if tokens.count > 1 {
        let punctRegex = try? NSRegularExpression(pattern: "^[,\\.\\?!;:\\)\\]\\}%]")
        let standaloneUmlauts: Set<String> = ["ä", "ö", "ü", "ß", "Ä", "Ö", "Ü", "ẞ"]
        let stopWordsAfterEszett: Set<String> = [
            "am", "an", "da", "das", "der", "die", "du", "er", "es", "ich",
            "im", "in", "ist", "mit", "ob", "so", "um", "und", "uns", "von",
            "vor", "was", "wie", "wir", "zu"
        ]

        // 1. Basis-Joining anhand Original-Whitespace & Satzzeichen
        for i in 0..<(tokens.count - 1) {
            let nextTrimmed = tokens[i + 1].text.trimmingCharacters(in: .whitespaces)
            let nextIsPunct: Bool = {
                guard let punctRegex else { return false }
                let r = NSRange(location: 0, length: (nextTrimmed as NSString).length)
                return punctRegex.firstMatch(in: nextTrimmed, options: [], range: r) != nil
            }()
            if nextIsPunct {
                tokens[i].text = tokens[i].text.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
                tokens[i].joined = true
            } else {
                let endsWithSpace = tokens[i].text.hasSuffix(" ") || tokens[i].text.hasSuffix("\t")
                let nextStartsWithSpace = tokens[i + 1].text.hasPrefix(" ") || tokens[i + 1].text.hasPrefix("\t")
                if !endsWithSpace && !nextStartsWithSpace {
                    tokens[i].joined = true
                }
            }
        }

        // 2. Zerrissene Umlaute (z. B. "Tsch ü ss", "Drau ß en", "f ä llt") sauber wieder zusammenführen
        for i in 0..<tokens.count {
            let curTrimmed = tokens[i].text.trimmingCharacters(in: .whitespaces)
            guard standaloneUmlauts.contains(curTrimmed) else { continue }

            if i > 0 {
                let prevTrimmed = tokens[i - 1].text.trimmingCharacters(in: .whitespaces)
                if prevTrimmed.last?.isLetter == true {
                    tokens[i - 1].joined = true
                }
            }

            if i + 1 < tokens.count {
                let nextTrimmed = tokens[i + 1].text.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.first?.isLetter == true {
                    if curTrimmed == "ß" || curTrimmed == "ẞ" {
                        if !stopWordsAfterEszett.contains(nextTrimmed.lowercased()) {
                            tokens[i].joined = true
                        }
                    } else {
                        tokens[i].joined = true
                    }
                }
            }
        }

        // 3. Anführungszeichen (" Wort ") sauber an das eingeschlossene Wort binden
        var insideQuotes = false
        for i in 0..<tokens.count {
            let curTrimmed = tokens[i].text.trimmingCharacters(in: .whitespaces)
            if curTrimmed == "\"" || curTrimmed == "„" || curTrimmed == "“" {
                let isExplicitOpen = (curTrimmed == "„")
                let isExplicitClose = (curTrimmed == "“")
                let opening = isExplicitOpen ? true : (isExplicitClose ? false : !insideQuotes)
                if opening {
                    if i + 1 < tokens.count {
                        let nextTrimmed = tokens[i + 1].text.trimmingCharacters(in: .whitespaces)
                        if nextTrimmed.first?.isLetter == true || nextTrimmed.first?.isNumber == true {
                            tokens[i].joined = true
                        }
                    }
                    insideQuotes = true
                } else {
                    if i > 0 {
                        let prevTrimmed = tokens[i - 1].text.trimmingCharacters(in: .whitespaces)
                        if prevTrimmed.last?.isLetter == true || prevTrimmed.last?.isNumber == true || prevTrimmed.last == "." || prevTrimmed.last == "!" || prevTrimmed.last == "?" {
                            tokens[i - 1].joined = true
                        }
                    }
                    insideQuotes = false
                }
            }
        }
    }

    let builtWords = tokens.enumerated().map { idx, tok in
        LyricWord(
            id: idx,
            text: tok.text.trimmingCharacters(in: .whitespaces),
            start: tok.start,
            end: tok.end,
            joined: tok.joined
        )
    }.filter { !$0.text.isEmpty }

    let cleanText: String
    if !builtWords.isEmpty {
        var rebuilt = ""
        for (idx, w) in builtWords.enumerated() {
            rebuilt += w.text
            if idx + 1 < builtWords.count && !w.joined {
                rebuilt += " "
            }
        }
        cleanText = rebuilt.trimmingCharacters(in: .whitespaces)
    } else {
        let strippedTags = wordRegex.stringByReplacingMatches(in: rawAfterTag, options: [], range: fullRange, withTemplate: "")
        cleanText = strippedTags
            .replacingOccurrences(of: "\\s+([,\\.?\\!;:\\)\\]\\}%])", with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    return (cleanText, builtWords)
}

private func populateMissingEndTimes(_ lines: [LyricLine]) -> [LyricLine] {
    guard !lines.isEmpty else { return [] }
    let sorted = lines.sorted { $0.time < $1.time }
    return sorted.enumerated().map { idx, line in
        if let explicitEnd = line.endTime, explicitEnd > line.time {
            return line
        }
        let nextTime = (idx + 1 < sorted.count) ? sorted[idx + 1].time : nil
        let wordEnd = line.words.last.map { max(line.time + 0.3, $0.end) }
        let resolvedEnd = wordEnd ?? nextTime ?? (line.time + 4.5)
        return LyricLine(
            id: line.id,
            time: line.time,
            endTime: max(line.time + 0.25, resolvedEnd),
            text: line.text,
            words: line.words,
            isBackground: line.isBackground,
            isTimed: line.isTimed
        )
    }
}

public func parseLRC(_ lrc: String) -> [LyricLine] {
    let trimmedInput = lrc.trimmingCharacters(in: .whitespacesAndNewlines)
    let lowerInput = trimmedInput.lowercased()
    guard !trimmedInput.isEmpty,
          lowerInput != "null",
          lowerInput != "nil",
          lowerInput != "undefined",
          lowerInput != "(null)",
          trimmedInput != "{}",
          trimmedInput != "[]",
          lowerInput != "keine lyrics vorhanden",
          lowerInput != "keine lyrics",
          lowerInput != "no lyrics available",
          lowerInput != "no lyrics",
          lowerInput != "instrumental",
          lowerInput != "[00:00.00] keine lyrics vorhanden" else {
        return []
    }

    // 1. Wenn die Antwort JSON ist (z. B. {"lyrics":null} oder {"lines":[...]})
    if trimmedInput.first == Character(UnicodeScalar(123)),
       let data = trimmedInput.data(using: .utf8),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        if let rawLines = json["lines"] as? [[String: Any]] {
            var parsed: [LyricLine] = []
            for line in rawLines {
                let text = (line["text"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                let start = line["start"] as? Double ?? 0.0
                let end = line["end"] as? Double
                var parsedWords: [LyricWord] = []
                if let rawWords = line["words"] as? [[String: Any]] {
                    for (idx, w) in rawWords.enumerated() {
                        let wText = (w["text"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                        let wStart = w["start"] as? Double ?? start
                        let wEnd = w["end"] as? Double ?? (wStart + 0.3)
                        let joined = w["joined"] as? Bool ?? false
                        if !wText.isEmpty {
                            parsedWords.append(LyricWord(id: idx, text: wText, start: wStart, end: max(wStart + 0.05, wEnd), joined: joined))
                        }
                    }
                }
                if !text.isEmpty {
                    let isBg = (text.hasPrefix("(") && text.hasSuffix(")")) || text.hasPrefix("[bg]")
                    let cleanText = text.hasPrefix("[bg]")
                        ? String(text.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                        : text
                    parsed.append(LyricLine(time: start, endTime: end, text: cleanText, words: parsedWords, isBackground: isBg, isTimed: true))
                }
            }
            if !parsed.isEmpty {
                return populateMissingEndTimes(parsed)
            }
        }
        if let innerLrc = json["lyrics"] as? String {
            return parseLRC(innerLrc)
        }
        return []
    }

    var lines: [LyricLine] = []
    let rawLines = trimmedInput.components(separatedBy: .newlines)
    let lineTagPattern = "\\[(\\d{1,2}):(\\d{2})(?:\\.(\\d{1,3}))?\\]"
    let lineTagRegex = try? NSRegularExpression(pattern: lineTagPattern)

    for rawLine in rawLines {
        let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { continue }
        guard let lineTagRegex else { continue }
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)
        let tagMatches = lineTagRegex.matches(in: trimmed, options: [], range: range)

        var afterTag = lineTagRegex.stringByReplacingMatches(in: trimmed, options: [], range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespaces)
        afterTag = afterTag.replacingOccurrences(of: "^[*•\\-]\\s+", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)

        if !tagMatches.isEmpty {
            for m in tagMatches {
                let minVal = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let secVal = Double(ns.substring(with: m.range(at: 2))) ?? 0
                var frac = 0.0
                if m.range(at: 3).location != NSNotFound {
                    frac = parseLyricTimestampFraction(Substring(ns.substring(with: m.range(at: 3))))
                }
                let totalSec = minVal * 60.0 + secVal + frac
                let (cleanRaw, words) = parseELRCWords(rawAfterTag: afterTag, fallbackStart: totalSec)
                let isBg = (cleanRaw.hasPrefix("(") && cleanRaw.hasSuffix(")")) || cleanRaw.hasPrefix("[bg]")
                let cleanText = cleanRaw.hasPrefix("[bg]")
                    ? String(cleanRaw.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                    : cleanRaw
                if !cleanText.isEmpty {
                    lines.append(
                        LyricLine(
                            id: "\(lines.count)_\(Int((totalSec * 1000).rounded()))",
                            time: totalSec,
                            endTime: words.last.map { max(totalSec + 0.25, $0.end) },
                            text: cleanText,
                            words: words,
                            isBackground: isBg,
                            isTimed: true
                        )
                    )
                }
            }
        }
    }

    if !lines.isEmpty {
        return populateMissingEndTimes(lines)
    }

    // 2. Falls keine LRC-Zeitstempel vorhanden waren, aber Textzeilen existieren (reiner Text-Songtext)
    var plainLines: [LyricLine] = []
    var lineTime = 0.0
    for rawLine in rawLines {
        var trimmed = rawLine.trimmingCharacters(in: .whitespaces)
        trimmed = trimmed.replacingOccurrences(of: "^[*•\\-]\\s+", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty && !trimmed.hasPrefix("[ti:") && !trimmed.hasPrefix("[ar:") && !trimmed.hasPrefix("[al:") && !trimmed.hasPrefix("[by:") {
            let (cleanText, _) = parseELRCWords(rawAfterTag: trimmed, fallbackStart: nil)
            if !cleanText.isEmpty {
                plainLines.append(
                    LyricLine(
                        id: "plain_\(plainLines.count)",
                        time: lineTime,
                        endTime: nil,
                        text: cleanText,
                        words: [],
                        isBackground: false,
                        isTimed: false
                    )
                )
                lineTime += 4.0
            }
        }
    }

    return plainLines
}

// MARK: - Library & Radio Models (Web Library Parity)
public struct LibraryRadioStation: Identifiable, Codable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let url: String
    public let favicon: String?
    public let tags: [String]?
    public let country: String?
    public let codec: String?
    public let bitrate: Int?

    public init(
        id: String,
        name: String,
        url: String,
        favicon: String? = nil,
        tags: [String]? = nil,
        country: String? = nil,
        codec: String? = nil,
        bitrate: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.favicon = favicon
        self.tags = tags
        self.country = country
        self.codec = codec
        self.bitrate = bitrate
    }
}

public struct LibraryFolder: Identifiable, Codable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let parentId: String?
    public let color: String?

    public init(id: String, name: String, parentId: String? = nil, color: String? = nil) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.color = color
    }
}

public struct LibraryCollectionsData: Codable {
    public var playlists: [DiscoveryPlaylist]
    public var folders: [LibraryFolder]
    public var savedArtists: [String]
    public var savedAlbums: [String]
    public var albumCovers: [String: String]
    public var pinnedPlaylists: [String]
    public var pinnedFolders: [String]
    public var playlistTracksMap: [String: [Track]]
    public var favorites: [Track]
    public var globalTracks: [Track]

    public init(
        playlists: [DiscoveryPlaylist] = [],
        folders: [LibraryFolder] = [],
        savedArtists: [String] = [],
        savedAlbums: [String] = [],
        albumCovers: [String: String] = [:],
        pinnedPlaylists: [String] = [],
        pinnedFolders: [String] = [],
        playlistTracksMap: [String: [Track]] = [:],
        favorites: [Track] = [],
        globalTracks: [Track] = []
    ) {
        self.playlists = playlists
        self.folders = folders
        self.savedArtists = savedArtists
        self.savedAlbums = savedAlbums
        self.albumCovers = albumCovers
        self.pinnedPlaylists = pinnedPlaylists
        self.pinnedFolders = pinnedFolders
        self.playlistTracksMap = playlistTracksMap
        self.favorites = favorites
        self.globalTracks = globalTracks
    }
}

public struct PodcastChartsListResponse: Codable {
    public let country: String?
    public let genre: Int?
    public let results: [PodcastItem]?
}

// MARK: - Podcast Models (/api/podcasts/*)
public struct PodcastItem: Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let artist: String
    public let feedUrl: String
    public let cover: String
    public let genres: [String]
    public let trackCount: Int?

    enum CodingKeys: String, CodingKey {
        case id, title, artist, feedUrl, feed_url, cover, genres, trackCount, track_count
    }

    public init(
        id: String,
        title: String,
        artist: String = "",
        feedUrl: String = "",
        cover: String = "",
        genres: [String] = [],
        trackCount: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.feedUrl = feedUrl
        self.cover = cover
        self.genres = genres
        self.trackCount = trackCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = (try? c.decode(String.self, forKey: .title)) ?? "Podcast"
        self.artist = (try? c.decode(String.self, forKey: .artist)) ?? ""
        self.feedUrl = (try? c.decodeIfPresent(String.self, forKey: .feedUrl))
            ?? (try? c.decodeIfPresent(String.self, forKey: .feed_url))
            ?? ""
        self.cover = (try? c.decode(String.self, forKey: .cover)) ?? ""
        self.genres = (try? c.decodeIfPresent([String].self, forKey: .genres)) ?? []
        self.trackCount = (try? c.decodeIfPresent(Int.self, forKey: .trackCount))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .track_count))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(artist, forKey: .artist)
        try c.encode(feedUrl, forKey: .feedUrl)
        try c.encode(cover, forKey: .cover)
        try c.encode(genres, forKey: .genres)
        try c.encodeIfPresent(trackCount, forKey: .trackCount)
    }
}

public struct PodcastEpisodeItem: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let description: String
    public let publishedAt: String
    public let durationSeconds: Int
    public let audioUrl: String
    public let cover: String?

    enum CodingKeys: String, CodingKey {
        case id, title, description
        case publishedAt, published_at
        case durationSeconds, duration_seconds
        case audioUrl, audio_url
        case cover
    }

    public init(
        id: String,
        title: String,
        description: String = "",
        publishedAt: String = "",
        durationSeconds: Int = 0,
        audioUrl: String = "",
        cover: String? = nil
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.publishedAt = publishedAt
        self.durationSeconds = durationSeconds
        self.audioUrl = audioUrl
        self.cover = cover
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = (try? c.decode(String.self, forKey: .title)) ?? "Folge"
        self.description = (try? c.decode(String.self, forKey: .description)) ?? ""
        self.publishedAt = (try? c.decodeIfPresent(String.self, forKey: .publishedAt))
            ?? (try? c.decodeIfPresent(String.self, forKey: .published_at))
            ?? ""
        self.durationSeconds = (try? c.decodeIfPresent(Int.self, forKey: .durationSeconds))
            ?? (try? c.decodeIfPresent(Int.self, forKey: .duration_seconds))
            ?? 0
        self.audioUrl = (try? c.decodeIfPresent(String.self, forKey: .audioUrl))
            ?? (try? c.decodeIfPresent(String.self, forKey: .audio_url))
            ?? ""
        self.cover = try? c.decodeIfPresent(String.self, forKey: .cover)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(description, forKey: .description)
        try c.encode(publishedAt, forKey: .publishedAt)
        try c.encode(durationSeconds, forKey: .durationSeconds)
        try c.encode(audioUrl, forKey: .audioUrl)
        try c.encodeIfPresent(cover, forKey: .cover)
    }
}

public struct PodcastFeedDetail: Codable {
    public let id: String
    public let title: String
    public let author: String
    public let description: String
    public let cover: String
    public let feedUrl: String
    public let episodes: [PodcastEpisodeItem]

    enum CodingKeys: String, CodingKey {
        case id, title, author, description, cover
        case feedUrl, feed_url, episodes
    }

    public init(
        id: String,
        title: String,
        author: String = "",
        description: String = "",
        cover: String = "",
        feedUrl: String = "",
        episodes: [PodcastEpisodeItem] = []
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.description = description
        self.cover = cover
        self.feedUrl = feedUrl
        self.episodes = episodes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? c.decode(String.self, forKey: .id)) ?? ""
        self.title = (try? c.decode(String.self, forKey: .title)) ?? "Podcast"
        self.author = (try? c.decode(String.self, forKey: .author)) ?? ""
        self.description = (try? c.decode(String.self, forKey: .description)) ?? ""
        self.cover = (try? c.decode(String.self, forKey: .cover)) ?? ""
        self.feedUrl = (try? c.decodeIfPresent(String.self, forKey: .feedUrl))
            ?? (try? c.decodeIfPresent(String.self, forKey: .feed_url))
            ?? ""
        self.episodes = (try? c.decodeIfPresent([PodcastEpisodeItem].self, forKey: .episodes)) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(author, forKey: .author)
        try c.encode(description, forKey: .description)
        try c.encode(cover, forKey: .cover)
        try c.encode(feedUrl, forKey: .feedUrl)
        try c.encode(episodes, forKey: .episodes)
    }
}

public struct PodcastResolveResult: Codable {
    public let status: String?
    public let source: String?
    public let title: String?
    public let artist: String?
    public let feedUrl: String?
    public let cover: String?
    public let message: String?
}

public struct PodcastResumeInfo: Codable, Equatable {
    public let podcastId: String
    public let podcastTitle: String
    public let podcastFeedUrl: String?
    public let episodeId: String
    public let episodeTitle: String
    public let cover: String?
    public let audioUrl: String?
    public let positionSeconds: Double
    public let durationSeconds: Double
    public let progress: Double
    public let updatedAt: Double
}

public struct PodcastEpisodeProgress: Codable, Equatable {
    public let episodeId: String
    public let podcastId: String?
    public let positionSeconds: Double
    public let durationSeconds: Double
    public let progress: Double
    public let isCompleted: Bool
    public let updatedAt: Double
}

// MARK: - Curated & Directory Radio Models (/api/radio/*)
public struct RadioBrowserStation: Codable, Identifiable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let url: String?
    public let favicon: String?
    public let tags: [String]?
    public let country: String?
    public let codec: String?
    public let bitrate: Int?
    public let votes: Int?
    public let hls: Bool?
    public let description: String?
    public let time: String?
    public let badge: String?

    public func toLibraryStation() -> LibraryRadioStation {
        LibraryRadioStation(
            id: id,
            name: name,
            url: url ?? "",
            favicon: favicon,
            tags: tags,
            country: country,
            codec: codec,
            bitrate: bitrate
        )
    }
}

public struct RadioStationsListResponse: Codable {
    public let stations: [RadioBrowserStation]
    public let hasMore: Bool?

    enum CodingKeys: String, CodingKey {
        case stations
        case hasMore = "has_more"
    }
}

public struct RadioHeroStation: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let time: String
    public let badge: String
    public let cover: String
    public let streamUrl: String
    public let hls: Bool?
    public let scheduleUrl: String?
}

public struct RadioOnAirStation: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let time: String
    public let cover: String
    public let streamUrl: String
    public let hls: Bool?
}

public struct RadioShelfItem: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let cover: String
    public let streamUrl: String
    public let hls: Bool?
    public let radioField: String?
    public let artistCollages: [String]?
}

public struct RadioShelf: Codable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let items: [RadioShelfItem]
}

public struct RadioFeaturedMix: Codable, Identifiable, Equatable {
    public let id: String
    public let deezerRadioId: Int?
    public let title: String
    public let subtitle: String
    public let cover: String
    public let gradient: String?
}

public struct RadioExploreCategory: Codable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let tag: String
}

public struct CuratedRadioResponse: Codable {
    public let heroes: [RadioHeroStation]
    public let onAirNow: [RadioOnAirStation]
    public let stationsForYou: [RadioShelfItem]
    public let shelves: [RadioShelf]
    public let featuredMixes: [RadioFeaturedMix]
    public let explore: [RadioExploreCategory]
}

public struct PlaylistImportPreview: Codable {
    public let success: Bool
    public let type: String?
    public let playlistName: String
    public let playlistCover: String?
    public let playlistOwner: String?
    public let trackCount: Int
    public let tracks: [DiscoveryTrack]
}

// MARK: - Event-Ledger Analytics & Search Suggestions DTOs
public struct ListeningEventPayload: Codable, Equatable {
    public let clientEventId: String
    public var deviceId: String?
    public var deviceName: String?
    public var mediaType: String
    public var isLive: Bool
    public var trackId: String
    public var title: String
    public var artist: String
    public var artists: [String]?
    public var album: String?
    public var cover: String?
    public var genre: String?
    public var releaseYear: Int?
    public var source: String?
    public var startedAt: Int64
    public var endedAt: Int64?
    public var tzOffsetMin: Int?
    public var trackDurationSec: Double?
    public var listenedSec: Double
    public var outcome: String
    public var clientVersion: String?
}

public struct StatsSummaryKPIs: Codable {
    public let totalListenSec: Double
    public let qualifiedPlays: Int
    public let completePlays: Int
    public let skipCount: Int
    public let uniqueTracks: Int
    public let uniqueArtists: Int
    public let completionRate: Double
    public let skipRate: Double
    public let avgActiveDaySec: Double
    public let currentStreakDays: Int
    public let longestStreakDays: Int
    public let discoveryRatio: Double
    public let radioListenSec: Double
    public let podcastListenSec: Double
}

public struct StatsSummaryTopTrack: Codable, Identifiable {
    public var id: String { "\(canonicalKey)::\(trackId)" }
    public let canonicalKey: String
    public let trackId: String
    public let title: String
    public let artist: String
    public let artists: [String]?
    public let album: String?
    public let genre: String?
    public let cover: String
    public let durationSec: Double?
    public let qualifiedPlays: Int
    public let completePlays: Int
    public let skipCount: Int
    public let totalListenSec: Double
    public let lastPlayedAt: Int64

    public func toTrack() -> Track {
        let durSec = durationSec ?? 0
        let durStr = durSec > 0 ? String(format: "%d:%02d", Int(durSec) / 60, Int(durSec) % 60) : "0:00"
        return Track(
            id: trackId,
            title: title,
            artist: artist,
            artists: artists,
            album: album,
            duration: durStr,
            durationSeconds: durSec,
            coverUrl: cover,
            isLive: false,
            isExplicit: false,
            genre: genre
        )
    }
}

public struct StatsSummaryTopArtist: Codable, Identifiable {
    public var id: String { artistKey }
    public let artistKey: String
    public let artistName: String
    public let qualifiedPlays: Int
    public let completePlays: Int
    public let uniqueTracksPlayed: Int
    public let totalListenSec: Double
    public let lastPlayedAt: Int64
}

public struct StatsSummaryTopGenre: Codable, Identifiable {
    public var id: String { genreKey }
    public let genreKey: String
    public let genreLabel: String
    public let qualifiedPlays: Int
    public let totalListenSec: Double
    public let sharePercent: Double
}

public struct StatsSummaryHistoryItem: Codable, Identifiable {
    public let id: Int64
    public let trackId: String
    public let canonicalKey: String
    public let title: String
    public let artist: String
    public let artists: [String]?
    public let album: String?
    public let cover: String
    public let genre: String?
    public let releaseYear: Int?
    public let trackDurationSec: Double?
    public let listenedSec: Double
    public let outcome: String
    public let isQualifiedPlay: Bool
    public let deviceId: String
    public let deviceName: String
    public let startedAt: Int64

    public func toTrack() -> Track {
        let durSec = trackDurationSec ?? 0
        let durStr = durSec > 0 ? String(format: "%d:%02d", Int(durSec) / 60, Int(durSec) % 60) : "0:00"
        return Track(
            id: trackId,
            title: title,
            artist: artist,
            artists: artists,
            album: album,
            duration: durStr,
            durationSeconds: durSec,
            coverUrl: cover,
            isLive: false,
            isExplicit: false,
            genre: genre,
            releaseYear: releaseYear
        )
    }
}

public struct StatsSummaryTimeOfDay: Codable {
    public let morningSec: Double
    public let afternoonSec: Double
    public let eveningSec: Double
    public let nightSec: Double
    public let hourlySec: [Double]?
}

public struct StatsSummaryResponse: Codable {
    public let range: String
    public let currentDeviceId: String?
    public let kpis: StatsSummaryKPIs
    public let topTracks: [StatsSummaryTopTrack]
    public let topArtists: [StatsSummaryTopArtist]
    public let topGenres: [StatsSummaryTopGenre]
    public let timeOfDay: StatsSummaryTimeOfDay?
    public let recentHistory: [StatsSummaryHistoryItem]
}

public struct SearchSuggestionTopGenre: Codable, Identifiable {
    public var id: String { genreKey }
    public let genreKey: String
    public let genreLabel: String
    public let qualifiedPlays: Int
    public let totalListenSec: Double
}

public struct SearchSuggestionHistoryItem: Codable, Identifiable {
    public var id: String { "\(query.lowercased())::\(searchedAt)" }
    public let query: String
    public let clickedTrackId: String?
    public let clickedCanonicalKey: String?
    public let searchedAt: Int64
}

public struct SearchSuggestionsResponse: Codable {
    public let topGenres: [SearchSuggestionTopGenre]
    public let recentSearches: [SearchSuggestionHistoryItem]
}

// MARK: - Smart Mixes & Kaltstart-Onboarding (Daily Mixes, Discover, On Repeat, Starter-Mix)
public struct SmartPlaylistItem: Codable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let description: String
    public let category: String
    public let badge: String
    public let color: String
    public let gradient: String?
    public let covers: [String]
    public let cover: String
    public let trackCount: Int
    public let durationSeconds: Int
    public let durationFormatted: String
    public let tracks: [DiscoveryTrack]
    public let isSmart: Bool?
    public let artistsSubtitle: String?

    public func toPlaylistDetailData() -> DiscoveryPlaylistDetailData {
        DiscoveryPlaylistDetailData(
            id: id,
            title: name,
            description: description,
            cover: cover.isEmpty ? covers.first : cover,
            heroArtwork: covers.first,
            motionVideo: nil,
            user: artistsSubtitle ?? badge,
            nbTracks: tracks.isEmpty ? trackCount : tracks.count,
            tracks: tracks
        )
    }
}

public struct SmartPlaylistsResponse: Codable {
    public let success: Bool?
    public let enabled: Bool?
    public let playlists: [SmartPlaylistItem]?
}

public struct SmartPlaylistSingleResponse: Codable {
    public let success: Bool?
    public let playlist: SmartPlaylistItem?
}

public struct SaveSmartPlaylistResponse: Codable {
    public let success: Bool?
    public let playlistId: String?
    public let name: String?
}

public struct TasteSignalsStatusResponse: Codable {
    public let onboardingCompleted: Bool?
    public let hasPersonalSignals: Bool?
    public let needsOnboarding: Bool?
}

public struct OnboardingArtistsResponse: Codable {
    public let success: Bool?
    public let artists: [DiscoveryArtist]?
    public let selectedArtists: [DiscoveryArtist]?
}

public struct OnboardingCompleteResponse: Codable {
    public let success: Bool?
    public let skipped: Bool?
    public let savedArtists: Int?
    public let starterMix: SmartPlaylistItem?
}



