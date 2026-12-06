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

        let normTitleA = Self.normalizeTitle(lhs.title, strippingArtist: lhs.artist)
        let normTitleB = Self.normalizeTitle(rhs.title, strippingArtist: rhs.artist)
        let titleSim = Self.tokenSimilarity(normTitleA, normTitleB)
        let artistSim = Self.artistSimilarity(lhs.artist, rhs.artist)

        var score = (titleSim * 0.62) + (artistSim * 0.30)

        if lhs.duration > 0 && rhs.duration > 0 {
            let delta = abs(lhs.duration - rhs.duration)
            if delta <= 3.0 {
                score += 0.08
            } else if delta <= 8.0 {
                score += 0.04
            } else if delta > 15.0 {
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

        let normTitleA = Self.normalizeTitle(lhs.title, strippingArtist: lhs.artist)
        let normTitleB = Self.normalizeTitle(rhs.title, strippingArtist: rhs.artist)
        guard !normTitleA.isEmpty && normTitleA == normTitleB else {
            return false
        }

        let artistSim = Self.artistSimilarity(lhs.artist, rhs.artist)
        guard artistSim >= 0.65 else {
            return false
        }

        if lhs.duration > 0 && rhs.duration > 0 {
            guard abs(lhs.duration - rhs.duration) <= 15.0 else {
                return false
            }
        }

        return true
    }

    // MARK: - String Normalization & Version Qualifier Helpers

    private static let versionQualifierPatterns: [(tag: String, regex: NSRegularExpression)] = {
        let defs: [(String, String)] = [
            ("slowed", "\\b(slowed|reverb|chopped)\\b"),
            ("sped_up", "\\b(sped\\s*up|speed\\s*up|nightcore)\\b"),
            ("remix", "\\b(remix|rmx|vip|bootleg|mashup|rework)\\b"),
            ("live", "\\b(live|unplugged|concert|tiny\\s*desk)\\b"),
            ("acoustic", "\\b(acoustic|orchestral|symphonic)\\b"),
            ("instrumental", "\\b(instrumental|karaoke|minus|минус|type\\s*beat|acapella|a\\s*cappella)\\b"),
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

    public static func normalizeTitle(_ raw: String, strippingArtist artist: String? = nil) -> String {
        var text = raw.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "`", with: "")

        let noisePatterns = [
            "\\(official\\s*(music\\s*)?video\\)",
            "\\[official\\s*(music\\s*)?video\\]",
            "\\(official\\s*audio\\)",
            "\\[official\\s*audio\\]",
            "\\(official\\s*lyric\\s*video\\)",
            "\\[official\\s*lyric\\s*video\\]",
            "\\(lyric\\s*video\\)",
            "\\[lyric\\s*video\\]",
            "\\(lyrics?\\)",
            "\\[lyrics?\\]",
            "\\(official\\s*visualizer\\)",
            "\\[official\\s*visualizer\\]",
            "\\(visualizer\\)",
            "\\[visualizer\\]",
            "\\(remastered[^)]*\\)",
            "\\[remastered[^\\]]*\\]",
            "\\(feat\\.?[^)]*\\)",
            "\\[feat\\.?[^\\]]*\\]",
            "\\(ft\\.?[^)]*\\)",
            "\\[ft\\.?[^\\]]*\\]",
            "\\(featuring[^)]*\\)",
            "\\[featuring[^\\]]*\\]",
            "\\(explicit\\)",
            "\\[explicit\\]",
            "\\(clean\\)",
            "\\[clean\\]",
            "\\(hd\\)",
            "\\[hd\\]",
            "\\(4k\\)",
            "\\[4k\\]",
            "\\(audio\\)",
            "\\[audio\\]"
        ]
        for pattern in noisePatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
            }
        }

        if let artist, !artist.isEmpty {
            let primaryArtist = Self.primaryArtistName(artist)
            if !primaryArtist.isEmpty {
                for sep in [" - ", " — ", " – "] {
                    let prefix = "\(primaryArtist)\(sep)"
                    if text.hasPrefix(prefix) {
                        text = String(text.dropFirst(prefix.count))
                        break
                    }
                }
            }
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
        text = text.replacingOccurrences(of: "&", with: " ")
        return cleanAlphanumeric(text)
    }

    private static func primaryArtistName(_ raw: String) -> String {
        let lower = raw.lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "’", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: " - topic", with: "")
        let separators = [",", "&", " feat.", " feat ", " ft.", " ft ", " x ", " × "]
        var earliest = lower
        for sep in separators {
            if let range = earliest.range(of: sep) {
                earliest = String(earliest[..<range.lowerBound])
            }
        }
        return cleanAlphanumeric(earliest)
    }

    public static func artistSimilarity(_ rawA: String, _ rawB: String) -> Double {
        let normA = normalizeArtist(rawA)
        let normB = normalizeArtist(rawB)
        if normA.isEmpty || normB.isEmpty { return 0.0 }
        if normA == normB { return 1.0 }

        let primaryA = primaryArtistName(rawA)
        let primaryB = primaryArtistName(rawB)
        if !primaryA.isEmpty && primaryA == primaryB {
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

    private static func cleanAlphanumeric(_ input: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let filtered = input.unicodeScalars.map { allowed.contains($0) ? Character($0) : Character(" ") }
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
