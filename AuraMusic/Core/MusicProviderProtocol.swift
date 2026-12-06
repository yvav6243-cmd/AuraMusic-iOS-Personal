import Foundation

// MARK: - Provider Protocol

public protocol MusicProviderProtocol: Sendable {
    var providerType: MusicProviderType { get }
    var isConfigured: Bool { get }

    func searchTracks(query: String, limit: Int) async throws -> [UniversalTrack]
    func searchAlbums(query: String, limit: Int) async throws -> [UniversalAlbum]
    func searchArtists(query: String, limit: Int) async throws -> [UniversalArtist]
    func fetchTopCharts(limit: Int) async throws -> [UniversalTrack]
    func resolvePlayableStreamURL(for track: UniversalTrack) async throws -> URL?
}

// MARK: - Intelligent Cross-Provider Song Matcher

public struct TrackMatchingEngine: Sendable {
    public init() {}

    /// Groups tracks across multiple providers that represent the same song
    /// using ISRC, strict normalized title, version qualifiers, artist tokens, and duration proximity.
    public func groupMatchingTracks(_ tracks: [UniversalTrack]) -> [TrackVariantGroup] {
        var groups: [TrackVariantGroup] = []

        for track in tracks {
            if let matchIndex = groups.firstIndex(where: { existing in
                let primary = existing.primaryTrack
                // Never collapse two distinct tracks from the same provider with different IDs into one search card
                if track.provider == primary.provider &&
                    !track.providerTrackID.isEmpty &&
                    !primary.providerTrackID.isEmpty &&
                    track.providerTrackID != primary.providerTrackID {
                    return false
                }
                return isSameSong(track, primary)
            }) {
                var existing = groups[matchIndex]
                if !existing.variants.contains(where: { $0.id == track.id }) {
                    existing.variants.append(track)
                }
                // Upgrade primary track artwork/metadata if the new variant has higher completeness
                if existing.primaryTrack.artworkURL == nil, let art = track.artworkURL {
                    existing.primaryTrack.artworkURL = art
                }
                if existing.primaryTrack.isrc == nil, let isrc = track.isrc {
                    existing.primaryTrack.isrc = isrc
                }
                if existing.primaryTrack.duration <= 0 && track.duration > 0 {
                    existing.primaryTrack.duration = track.duration
                }
                groups[matchIndex] = existing
            } else {
                groups.append(TrackVariantGroup(primaryTrack: track, variants: [track]))
            }
        }

        return groups
    }

    /// Computes similarity score (0.0 ... 1.0) between a query track and a candidate track
    public func similarityScore(_ lhs: UniversalTrack, _ rhs: UniversalTrack) -> Double {
        if let isrcA = lhs.isrc?.uppercased(),
           let isrcB = rhs.isrc?.uppercased(),
           !isrcA.isEmpty,
           isrcA == isrcB {
            return 1.0
        }
        if let isrcA = lhs.isrc?.uppercased(),
           let isrcB = rhs.isrc?.uppercased(),
           !isrcA.isEmpty,
           !isrcB.isEmpty,
           isrcA != isrcB {
            return 0.0
        }

        if Self.versionQualifiers(of: lhs.title) != Self.versionQualifiers(of: rhs.title) {
            return 0.0
        }

        let pairsA = Self.extractNormalizedTitleArtistCandidates(rawTitle: lhs.title, rawArtist: lhs.artist)
        let pairsB = Self.extractNormalizedTitleArtistCandidates(rawTitle: rhs.title, rawArtist: rhs.artist)
        var bestCoreScore = 0.0
        for a in pairsA {
            for b in pairsB {
                let titleSim = Self.titleMatchScore(a.normTitle, b.normTitle)
                let artistSim = Self.artistSimilarity(a.artist, b.artist)
                let combined = (titleSim * 0.62) + (artistSim * 0.30)
                if combined > bestCoreScore {
                    bestCoreScore = combined
                }
            }
        }

        var score = bestCoreScore

        if lhs.duration > 0 && rhs.duration > 0 {
            let delta = abs(lhs.duration - rhs.duration)
            let maxDelta: TimeInterval = (lhs.duration >= 90.0 && rhs.duration >= 90.0) ? 35.0 : 15.0
            if delta <= 3.0 {
                score += 0.08
            } else if delta <= 10.0 {
                score += 0.05
            } else if delta <= maxDelta {
                score += 0.02
            } else {
                score -= 0.25
            }
        } else {
            score += 0.04
        }

        return min(max(score, 0.0), 1.0)
    }

    public func isSameSong(_ lhs: UniversalTrack, _ rhs: UniversalTrack) -> Bool {
        if let isrcA = lhs.isrc?.uppercased(),
           let isrcB = rhs.isrc?.uppercased(),
           !isrcA.isEmpty,
           !isrcB.isEmpty {
            return isrcA == isrcB
        }

        // Different musical editions (Slowed, Remix, Live, Acoustic, Cover, Instrumental, etc.) are distinct tracks
        guard Self.versionQualifiers(of: lhs.title) == Self.versionQualifiers(of: rhs.title) else {
            return false
        }

        // Duration guard: allow up to 35s difference for full-length songs (>= 90s, e.g. music video intro/outro),
        // while keeping strict 15s cap whenever either track is shorter than 90s (e.g. 65s interlude vs 210s full song)
        if lhs.duration > 0 && rhs.duration > 0 {
            let maxAllowedDelta: TimeInterval = (lhs.duration >= 90.0 && rhs.duration >= 90.0) ? 35.0 : 15.0
            guard abs(lhs.duration - rhs.duration) <= maxAllowedDelta else {
                return false
            }
        }

        // Evaluate both raw metadata and embedded "Artist - Title" / "Artist《Title》" YouTube channel uploads
        let pairsA = Self.extractNormalizedTitleArtistCandidates(rawTitle: lhs.title, rawArtist: lhs.artist)
        let pairsB = Self.extractNormalizedTitleArtistCandidates(rawTitle: rhs.title, rawArtist: rhs.artist)

        for a in pairsA {
            guard !a.normTitle.isEmpty else { continue }
            for b in pairsB {
                guard !b.normTitle.isEmpty else { continue }
                guard Self.areNormalizedTitlesEquivalent(a.normTitle, b.normTitle) else {
                    continue
                }
                if Self.artistSimilarity(a.artist, b.artist) >= 0.65 {
                    return true
                }
            }
        }

        return false
    }

    // MARK: - String Normalization & Version Qualifier Helpers

    private static let versionQualifierPatterns: [(tag: String, regex: NSRegularExpression)] = {
        let defs: [(String, String)] = [
            ("slowed", "\\b(slowed|reverb|chopped)\\b|замедлен"),
            ("sped_up", "\\b(sped\\s*up|speed\\s*up|nightcore)\\b|ускорен"),
            ("remix", "\\b(remix|rmx|vip|bootleg|mashup|rework)\\b|ремикс"),
            ("live", "\\b(live|unplugged|concert|tiny\\s*desk)\\b|лайв"),
            ("acoustic", "\\b(acoustic|orchestral|symphonic)\\b|акустик"),
            ("instrumental", "\\b(instrumental|karaoke|minus|минус|type\\s*beat|acapella|a\\s*cappella)\\b|инструментал"),
            ("cover", "\\b(cover|tribute|кавер)\\b"),
            ("8d", "\\b(8d|bass\\s*boosted|bassboosted)\\b"),
            ("demo", "\\b(demo|extended)\\b")
        ]
        return defs.compactMap { tag, pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
            return (tag, regex)
        }
    }()

    public static func versionQualifiers(of rawTitle: String) -> Set<String> {
        var found = Set<String>()
        let range = NSRange(rawTitle.startIndex..<rawTitle.endIndex, in: rawTitle)
        for item in versionQualifierPatterns {
            if item.regex.firstMatch(in: rawTitle, options: [], range: range) != nil {
                found.insert(item.tag)
            }
        }
        return found
    }

    /// Extracts candidate `(normalizedTitle, artist)` pairs from both raw metadata and composite YouTube upload titles
    /// such as `"Miyagi & Эндшпиль - I Got Love (Official Video)"` (channel `"Hajime Records"`) or `"周杰伦《晴天》官方MV"` (channel `"JVR Music"`).
    internal static func extractNormalizedTitleArtistCandidates(rawTitle: String, rawArtist: String) -> [(normTitle: String, artist: String)] {
        var pairs: [(normTitle: String, artist: String)] = []
        let primaryNorm = normalizeTitle(rawTitle, strippingArtist: rawArtist)
        if !primaryNorm.isEmpty {
            pairs.append((primaryNorm, rawArtist))
        }

        // 1. CJK guillemets / corner brackets: "周杰伦《晴天》官方MV", "YOASOBI「アイドル」Official Video"
        let quotePairs: [(Character, Character)] = [("《", "》"), ("「", "」"), ("『", "』")]
        for (openChar, closeChar) in quotePairs {
            if let openIdx = rawTitle.firstIndex(of: openChar),
               let closeIdx = rawTitle.firstIndex(of: closeChar),
               openIdx < closeIdx {
                let prefixArtist = String(rawTitle[..<openIdx])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:：")))
                let insideTitle = String(rawTitle[rawTitle.index(after: openIdx)..<closeIdx])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let normInside = normalizeTitle(insideTitle, strippingArtist: prefixArtist.isEmpty ? rawArtist : prefixArtist)
                if !normInside.isEmpty {
                    let effArtist = prefixArtist.isEmpty ? rawArtist : prefixArtist
                    if !pairs.contains(where: { $0.normTitle == normInside && $0.artist == effArtist }) {
                        pairs.append((normInside, effArtist))
                    }
                }
                break
            }
        }

        // 2. Composite "Artist - Song Title" YouTube channel uploads (strip brackets & trailing edition dashes FIRST
        //    so "Bohemian Rhapsody - Remastered 2011" is never split, while "Artist feat. Guest - Song" keeps "Song"!)
        let strippedBracketsAndDashes = stripBracketAndDashNoise(rawTitle)
        for sep in [" - ", " — ", " – "] {
            if strippedBracketsAndDashes.contains(sep) {
                let parts = strippedBracketsAndDashes
                    .components(separatedBy: sep)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if parts.count >= 2 {
                    let embeddedArtist = parts[0]
                    let embeddedTitle = parts.dropFirst().joined(separator: " - ")
                    let normEmbeddedTitle = normalizeTitle(embeddedTitle, strippingArtist: embeddedArtist)
                    if !embeddedArtist.isEmpty && !normEmbeddedTitle.isEmpty {
                        if !pairs.contains(where: { $0.normTitle == normEmbeddedTitle && $0.artist == embeddedArtist }) {
                            pairs.append((normEmbeddedTitle, embeddedArtist))
                        }
                    }
                }
                break
            }
        }

        return pairs
    }

    private static let bracketAndDashNoiseRegexes: [NSRegularExpression] = {
        let patterns = [
            "\\|.*$",
            "\\(official\\s*(music\\s*)?video\\)",
            "\\[official\\s*(music\\s*)?video\\]",
            "\\(official\\s*audio\\)",
            "\\[official\\s*audio\\]",
            "\\(official\\s*lyric\\s*video\\)",
            "\\[official\\s*lyric\\s*video\\]",
            "\\(lyric\\s*video\\)",
            "\\[lyric\\s*video\\]",
            "\\(lyrics?\\s*video\\)",
            "\\[lyrics?\\s*video\\]",
            "\\(lyrics?\\)",
            "\\[lyrics?\\]",
            "\\(official\\s*visualizer\\)",
            "\\[official\\s*visualizer\\]",
            "\\(visualizer\\)",
            "\\[visualizer\\]",
            "\\(music\\s*video\\)",
            "\\[music\\s*video\\]",
            "\\(video\\)",
            "\\[video\\]",
            "\\(official\\)",
            "\\[official\\]",
            "\\(mv\\)",
            "\\[mv\\]",
            "\\((?:\\d{4}\\s+)?remaster(?:ed)?[^)]*\\)",
            "\\[(?:\\d{4}\\s+)?remaster(?:ed)?[^\\]]*\\]",
            "\\(feat\\.?[^)]*\\)",
            "\\[feat\\.?[^\\]]*\\]",
            "\\(ft\\.?[^)]*\\)",
            "\\[ft\\.?[^\\]]*\\]",
            "\\(featuring[^)]*\\)",
            "\\[featuring[^\\]]*\\]",
            "\\(with\\s+[^)]+\\)",
            "\\[with\\s+[^\\]]+\\]",
            "\\(prod\\.?[^)]*\\)",
            "\\[prod\\.?[^\\]]*\\]",
            "\\(single\\s*version\\)",
            "\\[single\\s*version\\]",
            "\\(album\\s*version\\)",
            "\\[album\\s*version\\]",
            "\\(radio\\s*edit\\)",
            "\\[radio\\s*edit\\]",
            "\\(original\\s*(?:mix|version)\\)",
            "\\[original\\s*(?:mix|version)\\]",
            "\\(bonus\\s*track\\)",
            "\\[bonus\\s*track\\]",
            "\\(deluxe[^)]*\\)",
            "\\[deluxe[^\\]]*\\]",
            "\\(from\\s+[\"“][^\"”]+[\"”][^)]*\\)",
            "\\(from\\s+[^)]*(?:soundtrack|film|movie|series|motion\\s+picture|netflix|disney|anime|game)[^)]*\\)",
            "\\(original\\s+motion\\s+picture\\s+soundtrack[^)]*\\)",
            "\\(explicit\\)",
            "\\[explicit\\]",
            "\\(clean\\)",
            "\\[clean\\]",
            "\\(hd\\)",
            "\\[hd\\]",
            "\\(hq\\)",
            "\\[hq\\]",
            "\\(4k\\)",
            "\\[4k\\]",
            "\\(full\\s*audio\\)",
            "\\[full\\s*audio\\]",
            "\\(audio\\)",
            "\\[audio\\]",
            "\\(официальн[^)]*\\)",
            "\\[официальн[^\\]]*\\]",
            "\\(премьера[^)]*\\)",
            "\\[премьера[^\\]]*\\]",
            "\\(клип[^)]*\\)",
            "\\[клип[^\\]]*\\]",
            "\\(аудио\\)",
            "\\[аудио\\]",
            "【[^】]*】",
            "\\s*[-–—]\\s*(?:official\\s+(?:music\\s+)?video|official\\s+audio|official\\s+lyric\\s+video|official\\s+visualizer|lyric\\s+video|lyrics|full\\s+audio|audio|music\\s+video|video|single\\s+version|single|album\\s+version|radio\\s+edit|original\\s+mix|original\\s+version|bonus\\s+track|deluxe(?:\\s+edition)?|explicit|clean|(?:\\d{4}\\s+)?remaster(?:ed)?(?:\\s+\\d{4})?)\\s*$"
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) }
    }()

    private static let trailingUnparenthesizedFeatRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: "\\s+(?:feat\\.?|ft\\.?|featuring|prod\\.?\\s*by|prod\\.?)\\s+.*$", options: .caseInsensitive)
    }()

    private static func stripBracketAndDashNoise(_ raw: String) -> String {
        var text = raw
        for regex in bracketAndDashNoiseRegexes {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func normalizeTitle(_ raw: String, strippingArtist artist: String? = nil) -> String {
        var text = stripBracketAndDashNoise(raw)
            .lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "`", with: "")

        if let artist, !artist.isEmpty {
            let primaryArtist = Self.primaryArtistName(artist)
            if !primaryArtist.isEmpty {
                for sep in [" - ", " — ", " – "] {
                    if let sepRange = text.range(of: sep) {
                        let leftPart = cleanAlphanumeric(String(text[..<sepRange.lowerBound]))
                        if leftPart == primaryArtist || primaryArtistName(leftPart) == primaryArtist {
                            text = String(text[sepRange.upperBound...])
                            break
                        }
                    }
                }
            }
        }

        // Strip unparenthesized trailing "feat. ..." / "ft. ..." / "prod. ..." ONLY after stripping any "Artist - " prefix!
        if let featRegex = trailingUnparenthesizedFeatRegex {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = featRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
        }

        return cleanAlphanumeric(text)
    }

    public static func normalizeArtist(_ raw: String) -> String {
        var text = raw.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "`", with: "")
        text = text.replacingOccurrences(of: " - topic", with: "")
        text = text.replacingOccurrences(of: "vevo", with: "")
        text = text.replacingOccurrences(of: "official", with: "")
        text = text.replacingOccurrences(of: "feat.", with: " ")
        text = text.replacingOccurrences(of: "ft.", with: " ")
        text = text.replacingOccurrences(of: "featuring", with: " ")
        text = text.replacingOccurrences(of: "&", with: " ")
        return cleanAlphanumeric(text)
    }

    private static func primaryArtistName(_ raw: String) -> String {
        let lower = raw.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: " - topic", with: "")
            .replacingOccurrences(of: "vevo", with: "")
            .replacingOccurrences(of: "official", with: "")
        let separators = [",", "&", " feat.", " feat ", " ft.", " ft ", " x ", " × "]
        var earliest = lower
        for sep in separators {
            if let range = earliest.range(of: sep) {
                earliest = String(earliest[..<range.lowerBound])
            }
        }
        return cleanAlphanumeric(earliest)
    }

    private static func containsCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x0400...0x04FF).contains(scalar.value)
        }
    }

    private static func transliterateCyrillicToLatin(_ text: String) -> String {
        let map: [Character: String] = [
            "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e",
            "ж": "zh", "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m",
            "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u",
            "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch",
            "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya"
        ]
        var result = String()
        result.reserveCapacity(text.count + 4)
        for ch in text {
            if let mapped = map[ch] {
                result.append(mapped)
            } else {
                result.append(ch)
            }
        }
        return result.replacingOccurrences(of: "x", with: "ks")
    }

    private static func areNormalizedTitlesEquivalent(_ normA: String, _ normB: String) -> Bool {
        if normA == normB { return true }
        // Cross-script Cyrillic ↔ Latin exact equality (e.g. "Группа крови" vs "Gruppa krovi")
        let aCyr = containsCyrillic(normA)
        let bCyr = containsCyrillic(normB)
        if aCyr != bCyr {
            let latA = aCyr ? transliterateCyrillicToLatin(normA) : normA.replacingOccurrences(of: "x", with: "ks")
            let latB = bCyr ? transliterateCyrillicToLatin(normB) : normB.replacingOccurrences(of: "x", with: "ks")
            return !latA.isEmpty && latA == latB
        }
        return false
    }

    private static func titleMatchScore(_ normA: String, _ normB: String) -> Double {
        if areNormalizedTitlesEquivalent(normA, normB) { return 1.0 }
        return tokenSimilarity(normA, normB)
    }

    private static func normalizedArtistSimilarity(_ normA: String, _ normB: String, primaryA: String, primaryB: String) -> Double {
        if normA.isEmpty || normB.isEmpty { return 0.0 }
        if normA == normB { return 1.0 }
        if !primaryA.isEmpty && primaryA == primaryB {
            return 0.90
        }

        // Exact space-insensitive match for VEVO / CamelCase YouTube channels (e.g. "The Weeknd" <-> "TheWeekndVEVO")
        let compactNormA = normA.replacingOccurrences(of: " ", with: "")
        let compactNormB = normB.replacingOccurrences(of: " ", with: "")
        if compactNormA.count >= 2 && compactNormA == compactNormB {
            return 0.95
        }
        let compactPrimaryA = primaryA.replacingOccurrences(of: " ", with: "")
        let compactPrimaryB = primaryB.replacingOccurrences(of: " ", with: "")
        if compactPrimaryA.count >= 2 && compactPrimaryA == compactPrimaryB {
            return 0.90
        }

        let tokensA = Set(normA.split(separator: " ").map(String.init))
        let tokensB = Set(normB.split(separator: " ").map(String.init))
        guard !tokensA.isEmpty && !tokensB.isEmpty else { return 0.0 }
        let intersection = tokensA.intersection(tokensB).count
        let union = tokensA.union(tokensB).count
        let jaccard = Double(intersection) / Double(union)

        let smaller = tokensA.count <= tokensB.count ? tokensA : tokensB
        let larger = tokensA.count <= tokensB.count ? tokensB : tokensA
        let smallerJoinedLength = smaller.reduce(0) { $0 + $1.count }
        if (smaller.count >= 2 || smallerJoinedLength >= 2) && smaller.isSubset(of: larger) {
            return max(jaccard, 0.72)
        }
        return jaccard
    }

    public static func artistSimilarity(_ rawA: String, _ rawB: String) -> Double {
        let normA = normalizeArtist(rawA)
        let normB = normalizeArtist(rawB)
        let primaryA = primaryArtistName(rawA)
        let primaryB = primaryArtistName(rawB)
        let baseSim = normalizedArtistSimilarity(normA, normB, primaryA: primaryA, primaryB: primaryB)
        if baseSim >= 0.65 {
            return baseSim
        }

        // Cross-script Cyrillic ↔ Latin artist match (e.g. "Кино" ↔ "Kino", "Баста" ↔ "Basta", "Макс Корж" ↔ "Max Korzh")
        let aCyr = containsCyrillic(normA)
        let bCyr = containsCyrillic(normB)
        if aCyr != bCyr {
            let latNormA = aCyr ? transliterateCyrillicToLatin(normA) : normA.replacingOccurrences(of: "x", with: "ks")
            let latNormB = bCyr ? transliterateCyrillicToLatin(normB) : normB.replacingOccurrences(of: "x", with: "ks")
            let latPrimA = aCyr ? transliterateCyrillicToLatin(primaryA) : primaryA.replacingOccurrences(of: "x", with: "ks")
            let latPrimB = bCyr ? transliterateCyrillicToLatin(primaryB) : primaryB.replacingOccurrences(of: "x", with: "ks")
            return max(baseSim, normalizedArtistSimilarity(latNormA, latNormB, primaryA: latPrimA, primaryB: latPrimB))
        }
        return baseSim
    }

    private static func cleanAlphanumeric(_ input: String) -> String {
        // Preserve Cyrillic 'й' distinctly while folding Latin diacritics (Beyoncé -> beyonce, Déjà Vu -> deja vu) & Russian 'ё' -> 'е'
        let protectedY = input
            .lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .replacingOccurrences(of: "й", with: "\u{E001}")
            .replacingOccurrences(of: "ø", with: "o")
            .replacingOccurrences(of: "ł", with: "l")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "\u{E001}", with: "й")

        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let filtered = protectedY.unicodeScalars.map { allowed.contains($0) ? Character($0) : Character(" ") }
        return String(filtered)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func tokenSimilarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1.0 }
        if a.isEmpty || b.isEmpty { return 0.0 }
        let tokensA = Set(a.split(separator: " ").map(String.init))
        let tokensB = Set(b.split(separator: " ").map(String.init))
        guard !tokensA.isEmpty && !tokensB.isEmpty else { return 0.0 }
        let intersection = tokensA.intersection(tokensB).count
        let union = tokensA.union(tokensB).count
        return Double(intersection) / Double(union)
    }
}
