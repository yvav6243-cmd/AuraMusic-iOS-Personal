import Foundation
import NaturalLanguage
import SwiftData
import SwiftUI

// MARK: - Lyric Line & Payload Models

public struct SyncedLyricLine: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let index: Int
    public let timestamp: TimeInterval
    public let text: String
    /// Optional second simultaneous lyric line (duet, backing vocals, ad-lib, or dual language)
    public var secondaryText: String?
    public let isInstrumental: Bool
    /// Optional user-defined duration for an instrumental pause (`•••{dur=6.5}`) controlling exact dot fill speed
    public var explicitDuration: TimeInterval?
    public var translatedText: String?

    public init(
        id: UUID = UUID(),
        index: Int,
        timestamp: TimeInterval,
        text: String,
        secondaryText: String? = nil,
        isInstrumental: Bool? = nil,
        explicitDuration: TimeInterval? = nil,
        translatedText: String? = nil
    ) {
        self.id = id
        self.index = index
        self.timestamp = timestamp
        self.text = text
        let cleanSec = secondaryText?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.secondaryText = (cleanSec?.isEmpty == false) ? cleanSec : nil
        self.isInstrumental = isInstrumental ?? (text == "•••")
        self.explicitDuration = explicitDuration
        self.translatedText = translatedText
    }
}

public struct TrackLyricsDocument: Sendable {
    public let id: UUID
    public let trackTitle: String
    public let artistName: String
    public let isSynchronized: Bool
    public let detectedLanguageCode: String
    public let detectedLanguageDisplayName: String
    public let syncedLines: [SyncedLyricLine]
    public let plainLines: [String]
    public let hasTranslationAvailable: Bool

    public init(
        id: UUID = UUID(),
        trackTitle: String,
        artistName: String,
        isSynchronized: Bool,
        detectedLanguageCode: String,
        detectedLanguageDisplayName: String,
        syncedLines: [SyncedLyricLine],
        plainLines: [String],
        hasTranslationAvailable: Bool
    ) {
        self.id = id
        self.trackTitle = trackTitle
        self.artistName = artistName
        self.isSynchronized = isSynchronized
        self.detectedLanguageCode = detectedLanguageCode
        self.detectedLanguageDisplayName = detectedLanguageDisplayName
        self.syncedLines = syncedLines
        self.plainLines = plainLines
        self.hasTranslationAvailable = hasTranslationAvailable
    }
}

// MARK: - Millisecond-Accurate LRC Parser & Normalization Engine

public enum LRCParser {
    private static let minimumPauseDuration: TimeInterval = 2.2
    private static let minimumIntroDotsDuration: TimeInterval = 3.0
    private static let collisionWindowSeconds: TimeInterval = 0.50
    private static let simultaneousLyricWindowSeconds: TimeInterval = 0.05

    private static let instrumentalTokens: Set<String> = [
        "", "•••", "...", "…", "♪", "♫", "♬", "🎵", "🎶",
        "instrumental", "(instrumental)", "[instrumental]",
        "---", "—", "–", "-", "•", "·"
    ]

    public static func isInstrumentalMarker(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let normalized = trimmed.lowercased()
        if instrumentalTokens.contains(normalized) { return true }
        // Lines consisting purely of dots, music notes, dashes, or spaces
        let allowedInstrumentScalars = CharacterSet(charactersIn: "•·.…♪♫♬🎵🎶—–- \t")
        return trimmed.unicodeScalars.allSatisfy { allowedInstrumentScalars.contains($0) }
    }

    /// Parses standard and extended LRC timestamps: `[mm:ss.xx]`, `[mm:ss.xxx]`, or `[mm:ss]`.
    /// Also handles `[offset:±ms]`, inline Enhanced LRC tags `<mm:ss.xx>`, duplicate/colliding timestamps,
    /// consecutive/micro pause markers, trailing empty lines, and optional clean intro dots at `t = 0.0`.
    public static func parseSyncedLRC(_ rawLRC: String, includeIntroDots: Bool = false) -> [SyncedLyricLine] {
        let lines = rawLRC.components(separatedBy: .newlines)
        let timestampPattern = "\\[(\\d{1,3}):(\\d{2})(?:[\\.:](\\d{1,3}))?\\]"
        let offsetPattern = "\\[offset:\\s*([+-]?\\d+)\\s*\\]"
        let inlineWordTagPattern = "<\\d{1,3}:\\d{2}(?:[\\.:]\\d{1,3})?>"
        let pauseDurPattern = "\\{dur=([0-9]+(?:\\.[0-9]+)?)\\}"

        guard let tsRegex = try? NSRegularExpression(pattern: timestampPattern, options: []) else {
            return []
        }
        let offsetRegex = try? NSRegularExpression(pattern: offsetPattern, options: [.caseInsensitive])
        let inlineTagRegex = try? NSRegularExpression(pattern: inlineWordTagPattern, options: [])
        let pauseDurRegex = try? NSRegularExpression(pattern: pauseDurPattern, options: [.caseInsensitive])

        // 1. Extract optional [offset:±ms] header (positive offset shifts timestamps earlier per LRC spec)
        var offsetSeconds: TimeInterval = 0
        if let offsetRegex {
            for rawLine in lines {
                let nsRange = NSRange(rawLine.startIndex..<rawLine.endIndex, in: rawLine)
                if let match = offsetRegex.firstMatch(in: rawLine, options: [], range: nsRange),
                   let valRange = Range(match.range(at: 1), in: rawLine),
                   let ms = Double(rawLine[valRange]) {
                    offsetSeconds = ms / 1000.0
                    break
                }
            }
        }

        // 2. Parse every timestamped entry safely using UTF-16 -> Swift Range conversion
        struct RawEntry {
            let timestamp: TimeInterval
            let text: String
            let secondaryText: String?
            let translation: String?
            let isInstrumental: Bool
            let explicitDuration: TimeInterval?
            let originalOrder: Int
        }

        var rawEntries: [RawEntry] = []
        var orderCounter = 0

        for rawLine in lines {
            let nsRange = NSRange(rawLine.startIndex..<rawLine.endIndex, in: rawLine)
            let matches = tsRegex.matches(in: rawLine, options: [], range: nsRange)
            guard !matches.isEmpty,
                  let lastMatch = matches.last,
                  let lastSwiftRange = Range(lastMatch.range, in: rawLine) else {
                continue
            }

            var lyricContent = String(rawLine[lastSwiftRange.upperBound...])
            if let inlineTagRegex {
                let cRange = NSRange(lyricContent.startIndex..<lyricContent.endIndex, in: lyricContent)
                lyricContent = inlineTagRegex.stringByReplacingMatches(in: lyricContent, range: cRange, withTemplate: "")
            }

            // Extract optional explicit pause duration tag `{dur=6.5}` written by CustomLyricsDocumentBuilder
            var explicitDur: TimeInterval? = nil
            if let pauseDurRegex {
                let cRange = NSRange(lyricContent.startIndex..<lyricContent.endIndex, in: lyricContent)
                if let durMatch = pauseDurRegex.firstMatch(in: lyricContent, options: [], range: cRange),
                   let valRange = Range(durMatch.range(at: 1), in: lyricContent),
                   let parsedDur = Double(lyricContent[valRange]),
                   parsedDur > 0 {
                    explicitDur = parsedDur
                    lyricContent = pauseDurRegex.stringByReplacingMatches(in: lyricContent, range: cRange, withTemplate: "")
                }
            }

            lyricContent = lyricContent.trimmingCharacters(in: .whitespacesAndNewlines)

            let parts = lyricContent.components(separatedBy: " // ")
            let originalRaw = (parts.first ?? lyricContent).trimmingCharacters(in: .whitespacesAndNewlines)
            let translation = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : nil

            // Support dual simultaneous texts (`Primary || Secondary`) on a single timestamp!
            let primaryText: String
            let secondaryText: String?
            if originalRaw.contains(" || ") {
                let dualParts = originalRaw.components(separatedBy: " || ")
                primaryText = (dualParts.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let sec = dualParts.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                secondaryText = sec.isEmpty ? nil : sec
            } else {
                primaryText = originalRaw
                secondaryText = nil
            }

            let instrumental = (secondaryText == nil) && (explicitDur != nil || isInstrumentalMarker(primaryText))

            for match in matches {
                guard let minRange = Range(match.range(at: 1), in: rawLine),
                      let secRange = Range(match.range(at: 2), in: rawLine),
                      let minutes = Double(rawLine[minRange]),
                      let seconds = Double(rawLine[secRange]) else {
                    continue
                }
                var fraction: Double = 0
                if match.numberOfRanges > 3,
                   let fracRange = Range(match.range(at: 3), in: rawLine) {
                    let fracStr = String(rawLine[fracRange])
                    if let rawVal = Double(fracStr) {
                        if fracStr.count == 1 {
                            fraction = rawVal / 10.0
                        } else if fracStr.count == 2 {
                            fraction = rawVal / 100.0
                        } else {
                            fraction = rawVal / 1000.0
                        }
                    }
                }
                let adjustedTime = max(0, (minutes * 60.0) + seconds + fraction - offsetSeconds)
                rawEntries.append(
                    RawEntry(
                        timestamp: adjustedTime,
                        text: instrumental ? "•••" : primaryText,
                        secondaryText: instrumental ? nil : secondaryText,
                        translation: instrumental ? nil : translation,
                        isInstrumental: instrumental,
                        explicitDuration: instrumental ? explicitDur : nil,
                        originalOrder: orderCounter
                    )
                )
                orderCounter += 1
            }
        }

        guard !rawEntries.isEmpty else { return [] }

        // 3. Stable sort by timestamp; on equal timestamps, place instrumental markers before real lyrics so real lyrics always win
        let sorted = rawEntries.sorted { lhs, rhs in
            if abs(lhs.timestamp - rhs.timestamp) > 0.0001 {
                return lhs.timestamp < rhs.timestamp
            }
            if lhs.isInstrumental != rhs.isInstrumental {
                return lhs.isInstrumental && !rhs.isInstrumental
            }
            return lhs.originalOrder < rhs.originalOrder
        }

        // 4. Separate & clean:
        //    - Merge simultaneous real lyric lines (within 0.05s) into `primary + secondaryText` so BOTH display simultaneously!
        //    - Drop implicit instrumental markers colliding within 0.50s of a real lyric line
        //    - Collapse consecutive instrumental markers into one (keeping explicit duration if present)
        var cleaned: [RawEntry] = []

        for entry in sorted {
            if entry.isInstrumental {
                // Skip implicit pause markers colliding right with a real lyric
                if entry.explicitDuration == nil,
                   let prev = cleaned.last, !prev.isInstrumental,
                   abs(entry.timestamp - prev.timestamp) < collisionWindowSeconds {
                    continue
                }
                // Collapse consecutive implicit instrumental markers
                if entry.explicitDuration == nil,
                   let prev = cleaned.last, prev.isInstrumental {
                    continue
                }
                cleaned.append(entry)
            } else {
                // If previous entry was an implicit instrumental marker colliding right on/before this real lyric, drop the marker!
                if let prev = cleaned.last,
                   prev.isInstrumental,
                   prev.explicitDuration == nil,
                   abs(entry.timestamp - prev.timestamp) < collisionWindowSeconds {
                    cleaned.removeLast()
                }
                // Merge simultaneous real lyrics (e.g. duet / overlapping lead + backing vocal at exact same timestamp)
                if let prev = cleaned.last, !prev.isInstrumental, abs(entry.timestamp - prev.timestamp) <= simultaneousLyricWindowSeconds {
                    if prev.text.caseInsensitiveCompare(entry.text) != .orderedSame {
                        let mergedSecondary: String
                        if let existingSec = prev.secondaryText, !existingSec.isEmpty {
                            mergedSecondary = "\(existingSec)\n\(entry.text)"
                        } else {
                            mergedSecondary = entry.text
                        }
                        let mergedTranslation: String?
                        if let t1 = prev.translation, let t2 = entry.translation {
                            mergedTranslation = "\(t1)\n\(t2)"
                        } else {
                            mergedTranslation = prev.translation ?? entry.translation
                        }
                        cleaned[cleaned.count - 1] = RawEntry(
                            timestamp: prev.timestamp,
                            text: prev.text,
                            secondaryText: mergedSecondary,
                            translation: mergedTranslation,
                            isInstrumental: false,
                            explicitDuration: nil,
                            originalOrder: prev.originalOrder
                        )
                    }
                    continue
                }
                cleaned.append(entry)
            }
        }

        // 5. Drop trailing implicit instrumental markers after the final sung lyric (keep explicit user-defined pauses!)
        while let last = cleaned.last,
              last.isInstrumental,
              last.explicitDuration == nil,
              cleaned.contains(where: { !$0.isInstrumental }) {
            cleaned.removeLast()
        }

        // 6. Drop short implicit micro-pause markers (< 2.2s before next lyric); ALWAYS keep explicit user-defined pauses!
        var withoutMicroPauses: [RawEntry] = []
        for idx in cleaned.indices {
            let entry = cleaned[idx]
            if entry.isInstrumental && entry.explicitDuration == nil {
                if idx + 1 < cleaned.count {
                    let gap = cleaned[idx + 1].timestamp - entry.timestamp
                    if gap < minimumPauseDuration {
                        continue
                    }
                }
            }
            withoutMicroPauses.append(entry)
        }

        // 7. Handle leading intro dots cleanly (only when caller requests auto-intro dots AND no explicit user intro pause exists)
        let hasExplicitLeadingPause = withoutMicroPauses.first?.explicitDuration != nil
        if includeIntroDots, !hasExplicitLeadingPause, let firstRealIdx = withoutMicroPauses.firstIndex(where: { !$0.isInstrumental }) {
            let firstRealTimestamp = withoutMicroPauses[firstRealIdx].timestamp
            if firstRealIdx > 0 {
                withoutMicroPauses.removeFirst(firstRealIdx)
            }
            if firstRealTimestamp >= minimumIntroDotsDuration {
                withoutMicroPauses.insert(
                    RawEntry(
                        timestamp: 0.0,
                        text: "•••",
                        secondaryText: nil,
                        translation: nil,
                        isInstrumental: true,
                        explicitDuration: nil,
                        originalOrder: -1
                    ),
                    at: 0
                )
            }
        }

        // 8. Finalize strictly indexed lines with guaranteed strictly increasing timestamps
        var result: [SyncedLyricLine] = []
        result.reserveCapacity(withoutMicroPauses.count)
        for (idx, item) in withoutMicroPauses.enumerated() {
            var safeTimestamp = item.timestamp
            if let prev = result.last, safeTimestamp <= prev.timestamp {
                safeTimestamp = prev.timestamp + 0.01
            }
            result.append(
                SyncedLyricLine(
                    index: idx,
                    timestamp: safeTimestamp,
                    text: item.text,
                    secondaryText: item.secondaryText,
                    isInstrumental: item.isInstrumental,
                    explicitDuration: item.explicitDuration,
                    translatedText: item.translation
                )
            )
        }
        return result
    }

    public static func detectScriptLanguage(for text: String) -> (code: String, displayName: String) {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let lang = recognizer.dominantLanguage {
            let code = lang.rawValue
            let name = Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code.uppercased()
            return (code, name)
        }
        return ("und", "Original Script")
    }
}

// MARK: - Deterministic Lyric Synchronization State Machine

public struct LyricRowVisualState: Equatable, Sendable {
    public let isCurrent: Bool
    public let isPast: Bool
    public let litDotsCount: Int

    public init(isCurrent: Bool, isPast: Bool, litDotsCount: Int) {
        self.isCurrent = isCurrent
        self.isPast = isPast
        self.litDotsCount = litDotsCount
    }
}

public enum LyricSynchronizationEngine {
    /// Small visual anticipation lead so lyrics illuminate right as the vocalist begins each line
    public static let leadTimeSeconds: TimeInterval = 0.25

    /// Deterministically resolves the active line index for any playback time using binary search.
    /// Guarantees seamless transitions out of intro dots and mid-song pause dots ("•••") onto the exact next sung line.
    public static func activeLineIndex(at currentTime: TimeInterval, in lines: [SyncedLyricLine]) -> Int? {
        guard !lines.isEmpty else { return nil }
        let clampedTime = max(0, currentTime)
        let effectiveTime = clampedTime + leadTimeSeconds

        if effectiveTime < lines[0].timestamp {
            // If the first sung line starts almost immediately (<= 1.0s), pre-light it so the start never appears unlit
            if !lines[0].isInstrumental && lines[0].timestamp <= 1.0 {
                return 0
            }
            return nil
        }

        var low = 0
        var high = lines.count - 1
        var matched = 0

        while low <= high {
            let mid = low + (high - low) / 2
            if lines[mid].timestamp <= effectiveTime {
                matched = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return matched
    }

    /// Computes how many progress dots (0...3) should be lit for an instrumental pause line.
    /// Uses the EXACT same `effectiveTime` (`currentTime + leadTimeSeconds`) as `activeLineIndex`,
    /// so all 3 dots finish illuminating smoothly right before the next sung line lights up.
    public static func litDotsCount(
        at currentTime: TimeInterval,
        forLineAt index: Int,
        in lines: [SyncedLyricLine],
        trackDuration: TimeInterval
    ) -> Int {
        guard index >= 0, index < lines.count, lines[index].isInstrumental else {
            return 0
        }
        let start = lines[index].timestamp
        let nextBoundary: TimeInterval = (index + 1 < lines.count)
            ? lines[index + 1].timestamp
            : max(trackDuration, start + (lines[index].explicitDuration ?? 6.0))
        let end: TimeInterval
        if let explicit = lines[index].explicitDuration, explicit > 0.2 {
            let explicitEnd = start + explicit
            end = (index + 1 < lines.count && nextBoundary > start + 0.2)
                ? min(nextBoundary, explicitEnd)
                : explicitEnd
        } else {
            end = nextBoundary
        }
        let effectiveTime = max(0, currentTime) + leadTimeSeconds
        return AppleMusicInstrumentalDotsView.calculateLitDots(
            currentTime: effectiveTime,
            startTime: start,
            endTime: end
        )
    }

    /// Computes complete deterministic visual state (`isCurrent`, `isPast`, `litDotsCount`) for any row.
    public static func rowVisualState(
        forLineAt lineIndex: Int,
        activeIndex: Int?,
        currentTime: TimeInterval,
        in lines: [SyncedLyricLine],
        trackDuration: TimeInterval
    ) -> LyricRowVisualState {
        let isCurrent = (activeIndex == lineIndex)
        let isPast: Bool
        if let activeIndex {
            isPast = lineIndex < activeIndex
        } else {
            isPast = false
        }
        let dots = isCurrent
            ? litDotsCount(at: currentTime, forLineAt: lineIndex, in: lines, trackDuration: trackDuration)
            : 0
        return LyricRowVisualState(isCurrent: isCurrent, isPast: isPast, litDotsCount: dots)
    }
}

// MARK: - Official LRCLIB Lyrics Client + Multi-Stage Smart Resolver + SwiftData Cache

@MainActor
public final class LyricsService: ObservableObject {
    public static let shared = LyricsService()

    @Published public private(set) var currentDocument: TrackLyricsDocument?
    @Published public private(set) var customDocument: TrackLyricsDocument?
    @Published public var lyricsMode: LyricsDisplayMode = .standard
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var errorMessage: String?

    public var activeDocument: TrackLyricsDocument? {
        lyricsMode == .custom ? customDocument : currentDocument
    }

    private let session: URLSession
    private var loadedTrackID: String?
    private var activeRequestID = UUID()
    private var ramDocumentCache: [String: TrackLyricsDocument] = [:]
    private var ramDocumentOrder: [String] = []
    private let maxRAMCacheEntries = 64

    private static let fastLyricsSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 8
        config.timeoutIntervalForRequest = 3.5
        config.timeoutIntervalForResource = 7.0
        return URLSession(configuration: config)
    }()

    private init(session: URLSession? = nil) {
        self.session = session ?? Self.fastLyricsSession
    }

    // MARK: - Bounded In-Memory RAM Lyrics Cache (0ms Instant Switching)

    public func cachedRAMDocument(for cacheKey: String) -> TrackLyricsDocument? {
        guard let doc = ramDocumentCache[cacheKey] else { return nil }
        if let idx = ramDocumentOrder.firstIndex(of: cacheKey) {
            ramDocumentOrder.remove(at: idx)
            ramDocumentOrder.append(cacheKey)
        }
        return doc
    }

    public func storeRAMDocument(_ doc: TrackLyricsDocument, for cacheKey: String) {
        guard !cacheKey.isEmpty else { return }
        ramDocumentCache[cacheKey] = doc
        if let idx = ramDocumentOrder.firstIndex(of: cacheKey) {
            ramDocumentOrder.remove(at: idx)
        }
        ramDocumentOrder.append(cacheKey)
        while ramDocumentOrder.count > maxRAMCacheEntries {
            let evicted = ramDocumentOrder.removeFirst()
            ramDocumentCache.removeValue(forKey: evicted)
        }
    }

    public func invalidateRAMDocument(for cacheKey: String) {
        ramDocumentCache.removeValue(forKey: cacheKey)
        ramDocumentOrder.removeAll { $0 == cacheKey }
    }

    public func clearRAMCacheForTesting() {
        ramDocumentCache.removeAll()
        ramDocumentOrder.removeAll()
    }

    /// Returns the currently active synchronized lyric line for live preview on the Apple Music player card
    public func activeLyricLineText(at currentTime: TimeInterval) -> String? {
        guard let doc = activeDocument else { return nil }
        if doc.isSynchronized {
            if let activeIdx = LyricSynchronizationEngine.activeLineIndex(at: currentTime, in: doc.syncedLines) {
                let line = doc.syncedLines[activeIdx]
                if !line.isInstrumental {
                    if let sec = line.secondaryText, !sec.isEmpty {
                        return "\(line.text) / \(sec)"
                    }
                    return line.text
                }
                // During a pause, preview the most recent sung line or upcoming first sung line
                for idx in stride(from: activeIdx - 1, through: 0, by: -1) {
                    if !doc.syncedLines[idx].isInstrumental {
                        return doc.syncedLines[idx].text
                    }
                }
            }
            return doc.syncedLines.first(where: { !$0.isInstrumental })?.text
        } else {
            return doc.plainLines.first(where: { !$0.isEmpty })
        }
    }

    nonisolated public static func lyricsCacheKey(for track: UniversalTrack) -> String {
        let (parsedTitle, parsedArtist) = extractCleanTitleAndArtist(rawTitle: track.title, rawArtist: track.artist)
        return "\(parsedArtist.lowercased())::\(parsedTitle.lowercased())"
    }

    nonisolated public static func customLyricsCacheKey(for track: UniversalTrack) -> String {
        "custom::\(lyricsCacheKey(for: track))"
    }

    private static let preferredModeDefaultsKey = "AuraMusic.PreferredLyricsModeByTrackKey"

    public func setActiveCustomDocument(_ document: TrackLyricsDocument?) {
        self.customDocument = document
    }

    /// Returns the last-used lyrics mode for THIS specific song:
    /// `.custom` ONLY if the user previously enabled their own custom lyrics for this song; otherwise `.standard` (original lyrics).
    public func preferredLyricsMode(for track: UniversalTrack) -> LyricsDisplayMode {
        let key = Self.lyricsCacheKey(for: track)
        let map = UserDefaults.standard.dictionary(forKey: Self.preferredModeDefaultsKey) as? [String: String]
        return (map?[key] == "custom") ? .custom : .standard
    }

    /// Persists the user's chosen lyrics mode (`.custom` vs `.standard`) strictly for THIS song across app restarts.
    public func setPreferredLyricsMode(_ mode: LyricsDisplayMode, for track: UniversalTrack) {
        let key = Self.lyricsCacheKey(for: track)
        var map = (UserDefaults.standard.dictionary(forKey: Self.preferredModeDefaultsKey) as? [String: String]) ?? [:]
        if mode == .custom {
            map[key] = "custom"
        } else {
            map.removeValue(forKey: key)
        }
        UserDefaults.standard.set(map, forKey: Self.preferredModeDefaultsKey)
        self.lyricsMode = mode
        OfflineDownloadManager.shared.notifyLyricsChanged(for: track)
    }

    /// Computes a stable content fingerprint for the track's currently active lyrics (custom or standard)
    /// so `OfflineDownloadManager` knows immediately when lyrics changed and offers "Докачать / Обновить лирику".
    public func activeLyricsFingerprint(for track: UniversalTrack) -> String? {
        let mode = preferredLyricsMode(for: track)
        let key = (mode == .custom) ? Self.customLyricsCacheKey(for: track) : Self.lyricsCacheKey(for: track)
        let context = PersistenceController.shared.context
        let descriptor = FetchDescriptor<PersistedCachedLyricsEntity>(
            predicate: #Predicate { $0.cacheKey == key }
        )
        if let entity = try? context.fetch(descriptor).first {
            let content = (entity.syncedLRC ?? "") + "|" + (entity.plainLyrics ?? "")
            if !content.replacingOccurrences(of: "|", with: "").isEmpty {
                return "\(mode.rawValue)::\(content.count)::\(content.prefix(64))::\(content.suffix(32))"
            }
        }
        if mode == .custom {
            let stdKey = Self.lyricsCacheKey(for: track)
            let stdDesc = FetchDescriptor<PersistedCachedLyricsEntity>(
                predicate: #Predicate { $0.cacheKey == stdKey }
            )
            if let entity = try? context.fetch(stdDesc).first {
                let content = (entity.syncedLRC ?? "") + "|" + (entity.plainLyrics ?? "")
                if !content.replacingOccurrences(of: "|", with: "").isEmpty {
                    return "std::\(content.count)::\(content.prefix(64))::\(content.suffix(32))"
                }
            }
        }
        return nil
    }

    public func loadCachedCustomLyrics(for track: UniversalTrack) -> TrackLyricsDocument? {
        let key = Self.customLyricsCacheKey(for: track)
        let context = PersistenceController.shared.context
        let descriptor = FetchDescriptor<PersistedCachedLyricsEntity>(
            predicate: #Predicate { $0.cacheKey == key }
        )
        guard let cached = try? context.fetch(descriptor).first,
              !(cached.syncedLRC ?? "").isEmpty else {
            return nil
        }
        return buildDocument(
            title: track.title,
            artist: track.artist,
            syncedLRC: cached.syncedLRC,
            plainLyrics: cached.plainLyrics,
            trackDuration: track.duration,
            includeIntroDots: false
        )
    }

    @discardableResult
    public func saveCustomLyrics(syncedLRC: String, for track: UniversalTrack) -> TrackLyricsDocument? {
        let key = Self.customLyricsCacheKey(for: track)
        let parsed = LRCParser.parseSyncedLRC(syncedLRC, includeIntroDots: false)
        let plain = parsed.filter { !$0.isInstrumental }.map { line -> String in
            if let sec = line.secondaryText, !sec.isEmpty {
                return "\(line.text) || \(sec)"
            }
            return line.text
        }.joined(separator: "\n")
        cacheLyrics(
            cacheKey: key,
            title: track.title,
            artist: track.artist,
            syncedLRC: syncedLRC,
            plainLyrics: plain.isEmpty ? nil : plain
        )
        if let doc = buildDocument(
            title: track.title,
            artist: track.artist,
            syncedLRC: syncedLRC,
            plainLyrics: plain.isEmpty ? nil : plain,
            trackDuration: track.duration,
            includeIntroDots: false
        ) {
            storeRAMDocument(doc, for: key)
            if loadedTrackID == track.id {
                self.customDocument = doc
            }
            return doc
        }
        invalidateRAMDocument(for: key)
        if loadedTrackID == track.id {
            self.customDocument = nil
        }
        return nil
    }

    public func deleteCustomLyrics(for track: UniversalTrack) {
        let key = Self.customLyricsCacheKey(for: track)
        let context = PersistenceController.shared.context
        let descriptor = FetchDescriptor<PersistedCachedLyricsEntity>(
            predicate: #Predicate { $0.cacheKey == key }
        )
        if let entities = try? context.fetch(descriptor) {
            for entity in entities {
                context.delete(entity)
            }
            try? context.save()
        }
        invalidateRAMDocument(for: key)
        if loadedTrackID == track.id {
            self.customDocument = nil
        }
        setPreferredLyricsMode(.standard, for: track)
    }

    public func hasCachedLyrics(for track: UniversalTrack) -> Bool {
        let key = Self.lyricsCacheKey(for: track)
        let context = PersistenceController.shared.context
        let descriptor = FetchDescriptor<PersistedCachedLyricsEntity>(
            predicate: #Predicate { $0.cacheKey == key }
        )
        guard let cached = try? context.fetch(descriptor).first else { return false }
        return !(cached.syncedLRC ?? "").isEmpty || !(cached.plainLyrics ?? "").isEmpty
    }

    /// Silently warms the in-memory RAM lyrics cache (and SwiftData offline cache if needed)
    /// for upcoming queue tracks so tapping Next shows lyrics on frame 0 with zero loading spinner.
    public func prewarmLyricsIfNeeded(for track: UniversalTrack) async {
        let cacheKey = Self.lyricsCacheKey(for: track)
        if cachedRAMDocument(for: cacheKey) != nil {
            return
        }
        let context = PersistenceController.shared.context
        let descriptor = FetchDescriptor<PersistedCachedLyricsEntity>(
            predicate: #Predicate { $0.cacheKey == cacheKey }
        )
        if let existing = try? context.fetch(descriptor).first,
           !(existing.syncedLRC ?? "").isEmpty,
           let doc = buildDocument(
               title: track.title,
               artist: track.artist,
               syncedLRC: existing.syncedLRC,
               plainLyrics: existing.plainLyrics,
               trackDuration: track.duration
           ) {
            storeRAMDocument(doc, for: cacheKey)
            return
        }
        _ = await prefetchAndCacheLyrics(for: track)
    }

    /// Downloads & persists synchronized lyrics alongside offline audio tracks / playlists WITHOUT disturbing the currently playing lyrics view!
    @discardableResult
    public func prefetchAndCacheLyrics(for track: UniversalTrack) async -> Bool {
        let cacheKey = Self.lyricsCacheKey(for: track)
        let context = PersistenceController.shared.context
        let descriptor = FetchDescriptor<PersistedCachedLyricsEntity>(
            predicate: #Predicate { $0.cacheKey == cacheKey }
        )
        if let existing = try? context.fetch(descriptor).first,
           !(existing.syncedLRC ?? "").isEmpty {
            if let doc = buildDocument(
                title: track.title,
                artist: track.artist,
                syncedLRC: existing.syncedLRC,
                plainLyrics: existing.plainLyrics,
                trackDuration: track.duration
            ) {
                storeRAMDocument(doc, for: cacheKey)
            }
            return true
        }

        if let bestDTO = await fetchBestRemoteLyricsCandidate(for: track) {
            cacheLyrics(
                cacheKey: cacheKey,
                title: track.title,
                artist: track.artist,
                syncedLRC: bestDTO.syncedLyrics,
                plainLyrics: bestDTO.plainLyrics
            )
            if let builtDoc = buildDocument(
                title: track.title,
                artist: track.artist,
                syncedLRC: bestDTO.syncedLyrics,
                plainLyrics: bestDTO.plainLyrics,
                trackDuration: track.duration
            ) {
                storeRAMDocument(builtDoc, for: cacheKey)
                // If this track is currently active on screen and had no lyrics yet, display them immediately
                if loadedTrackID == track.id && currentDocument == nil {
                    self.currentDocument = builtDoc
                    self.errorMessage = nil
                }
            }
            return true
        }
        return hasCachedLyrics(for: track)
    }

    public func loadLyrics(for track: UniversalTrack, forceReload: Bool = false) async {
        // Restore per-track persistent mode and clear stale lyrics from the previous track immediately
        // so the previous song's text NEVER flashes on the newly opened song!
        if loadedTrackID != track.id || forceReload {
            if loadedTrackID != track.id {
                self.currentDocument = nil
                self.errorMessage = nil
            }
            let savedCustom = loadCachedCustomLyrics(for: track)
            self.customDocument = savedCustom
            let preferred = preferredLyricsMode(for: track)
            self.lyricsMode = (preferred == .custom && savedCustom != nil) ? .custom : .standard
        }

        // Avoid wiping and reloading already-loaded lyrics when re-opening the Lyrics panel for the same track
        if !forceReload, loadedTrackID == track.id, (currentDocument != nil || (lyricsMode == .custom && customDocument != nil)) {
            isLoading = false
            return
        }

        let (parsedTitle, _) = Self.extractCleanTitleAndArtist(rawTitle: track.title, rawArtist: track.artist)
        let cacheKey = Self.lyricsCacheKey(for: track)

        // 0ms Instant RAM Cache Hit — bypass SwiftData fetch & loading spinner completely!
        if !forceReload, let ramDoc = cachedRAMDocument(for: cacheKey) {
            activeRequestID = UUID()
            self.currentDocument = ramDoc
            self.loadedTrackID = track.id
            self.errorMessage = nil
            self.isLoading = false
            return
        }

        let requestID = UUID()
        activeRequestID = requestID

        isLoading = true
        errorMessage = nil

        // 1. Check SwiftData local offline lyrics cache first
        let context = PersistenceController.shared.context
        let descriptor = FetchDescriptor<PersistedCachedLyricsEntity>(
            predicate: #Predicate { $0.cacheKey == cacheKey }
        )
        let cachedEntity = try? context.fetch(descriptor).first
        if let cached = cachedEntity,
           !(cached.syncedLRC ?? "").isEmpty {
            guard activeRequestID == requestID else { return }
            if let doc = buildDocument(
                title: track.title,
                artist: track.artist,
                syncedLRC: cached.syncedLRC,
                plainLyrics: cached.plainLyrics,
                trackDuration: track.duration
            ) {
                storeRAMDocument(doc, for: cacheKey)
                self.currentDocument = doc
            }
            self.loadedTrackID = track.id
            self.isLoading = false
            return
        }

        // 2. Fast-first parallel 6-provider remote lookup
        if let bestDTO = await fetchBestRemoteLyricsCandidate(for: track) {
            guard activeRequestID == requestID else { return }
            cacheLyrics(
                cacheKey: cacheKey,
                title: track.title,
                artist: track.artist,
                syncedLRC: bestDTO.syncedLyrics,
                plainLyrics: bestDTO.plainLyrics
            )
            if let doc = buildDocument(
                title: track.title,
                artist: track.artist,
                syncedLRC: bestDTO.syncedLyrics,
                plainLyrics: bestDTO.plainLyrics,
                trackDuration: track.duration
            ) {
                storeRAMDocument(doc, for: cacheKey)
                self.currentDocument = doc
            }
            self.loadedTrackID = track.id
            self.isLoading = false
            return
        }

        // 3. Offline Airplane Mode fallback: if plain lyrics were cached locally with the downloaded song, display them cleanly!
        if let cached = cachedEntity, !(cached.plainLyrics ?? "").isEmpty {
            guard activeRequestID == requestID else { return }
            if let doc = buildDocument(
                title: track.title,
                artist: track.artist,
                syncedLRC: nil,
                plainLyrics: cached.plainLyrics,
                trackDuration: track.duration
            ) {
                storeRAMDocument(doc, for: cacheKey)
                self.currentDocument = doc
            }
            self.loadedTrackID = track.id
            self.isLoading = false
            return
        }

        guard activeRequestID == requestID else { return }
        self.currentDocument = nil
        self.loadedTrackID = track.id
        self.errorMessage = "No licensed lyrics found for \"\(parsedTitle)\". Tap the magnifying glass to search manually."
        self.isLoading = false
    }

    private func fetchBestRemoteLyricsCandidate(for track: UniversalTrack) async -> LRCLIBEntryDTO? {
        let (parsedTitle, parsedArtist) = Self.extractCleanTitleAndArtist(rawTitle: track.title, rawArtist: track.artist)
        let referenceScriptText = "\(track.title) \(track.artist) \(parsedTitle) \(parsedArtist)"
        let youtubeVideoID: String? = (track.provider == .youtubeMusic || track.provider == .youtube)
            ? track.providerTrackID
            : nil

        var allCandidates: [LRCLIBEntryDTO] = []

        // Wave 1: Race YouTube Music (exact videoId), LRCLIB (exact + search in parallel), QQ Music, and NetEase!
        // As soon as ANY provider returns a high-confidence original-language synced LRC, cancel stalled peers immediately!
        let primaryQuery = "\(parsedTitle) \(parsedArtist)".trimmingCharacters(in: .whitespacesAndNewlines)
        let wave1Results: [LRCLIBEntryDTO] = await withTaskGroup(of: [LRCLIBEntryDTO].self) { group in
            if let vid = youtubeVideoID, !vid.isEmpty {
                group.addTask {
                    if let ytDTO = await self.fetchYouTubeMusicOfficialLyrics(
                        videoID: vid,
                        fallbackTitle: parsedTitle,
                        fallbackArtist: parsedArtist,
                        duration: track.duration
                    ) {
                        return [ytDTO]
                    }
                    return []
                }
            }

            group.addTask {
                async let exactTask = try? self.fetchExactLRCLIB(title: parsedTitle, artist: parsedArtist, album: track.album, duration: track.duration)
                async let searchTask = try? self.searchLRCLIB(title: parsedTitle, artist: parsedArtist)
                let (exact, search1) = await (exactTask, searchTask)
                var list: [LRCLIBEntryDTO] = []
                if let exact { list.append(exact) }
                if let search1 { list.append(contentsOf: search1) }
                if !list.contains(where: { !($0.syncedLyrics ?? "").isEmpty }) && !Task.isCancelled {
                    if let search2 = try? await self.searchLRCLIB(title: parsedTitle, artist: "") {
                        list.append(contentsOf: search2)
                    }
                }
                return list
            }

            group.addTask {
                var qqList = await self.fetchQQMusicLyrics(query: primaryQuery, targetDuration: track.duration)
                if qqList.isEmpty && !parsedTitle.isEmpty && primaryQuery != parsedTitle && !Task.isCancelled {
                    qqList = await self.fetchQQMusicLyrics(query: parsedTitle, targetDuration: track.duration)
                }
                return qqList
            }

            group.addTask {
                var neList = await self.fetchNetEaseLyrics(query: primaryQuery, targetDuration: track.duration)
                if neList.isEmpty && !parsedTitle.isEmpty && primaryQuery != parsedTitle && !Task.isCancelled {
                    neList = await self.fetchNetEaseLyrics(query: parsedTitle, targetDuration: track.duration)
                }
                return neList
            }

            var merged: [LRCLIBEntryDTO] = []
            for await batch in group {
                guard !batch.isEmpty else { continue }
                merged.append(contentsOf: batch)
                if let earlyBest = Self.selectBestOriginalLanguageCandidate(
                    from: merged,
                    referenceText: referenceScriptText,
                    targetTitle: parsedTitle,
                    targetArtist: parsedArtist,
                    targetDuration: track.duration
                ), Self.isHighConfidenceSyncedCandidate(
                    earlyBest,
                    referenceText: referenceScriptText,
                    targetTitle: parsedTitle,
                    targetArtist: parsedArtist,
                    targetDuration: track.duration
                ) {
                    group.cancelAll()
                    return merged
                }
            }
            return merged
        }
        allCandidates.append(contentsOf: wave1Results)

        let hasGoodSyncedAlready = Self.selectBestOriginalLanguageCandidate(
            from: allCandidates,
            referenceText: referenceScriptText,
            targetTitle: parsedTitle,
            targetArtist: parsedArtist,
            targetDuration: track.duration
        ).map { !($0.syncedLyrics ?? "").isEmpty } ?? false

        // Wave 2: Smart fallbacks (Kugou Music + localized iTunes CN/RU/US canonical lookup + reversed "Song - Artist" + Lyrics.ovh)
        if !hasGoodSyncedAlready {
            let wave2Results: [LRCLIBEntryDTO] = await withTaskGroup(of: [LRCLIBEntryDTO].self) { group in
                group.addTask {
                    await self.fetchKugouLyrics(query: primaryQuery, targetDuration: track.duration)
                }

                if parsedTitle != parsedArtist, !parsedArtist.isEmpty {
                    group.addTask {
                        var rev: [LRCLIBEntryDTO] = []
                        if let reversedSearch = try? await self.searchLRCLIB(title: parsedArtist, artist: parsedTitle) {
                            rev.append(contentsOf: reversedSearch)
                        }
                        let reversedQuery = "\(parsedArtist) \(parsedTitle)"
                        rev.append(contentsOf: await self.fetchQQMusicLyrics(query: reversedQuery, targetDuration: track.duration))
                        return rev
                    }
                }

                group.addTask {
                    var canonicalHits: [LRCLIBEntryDTO] = []
                    let countryCode: String
                    if Self.containsScript(referenceScriptText, pattern: "\\p{Han}") && !Self.containsScript(referenceScriptText, pattern: "[\\p{Hiragana}\\p{Katakana}]") {
                        countryCode = "cn"
                    } else if Self.containsScript(referenceScriptText, pattern: "\\p{Cyrillic}") {
                        countryCode = "ru"
                    } else {
                        countryCode = "us"
                    }
                    if let canonical = await self.resolveCanonicalMetadataFromCatalog(query: primaryQuery, country: countryCode) {
                        let canonicalQuery = "\(canonical.title) \(canonical.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
                        if let s3 = try? await self.searchLRCLIB(title: canonical.title, artist: canonical.artist) {
                            canonicalHits.append(contentsOf: s3)
                        }
                        canonicalHits.append(contentsOf: await self.fetchQQMusicLyrics(query: canonicalQuery, targetDuration: track.duration))
                        canonicalHits.append(contentsOf: await self.fetchNetEaseLyrics(query: canonicalQuery, targetDuration: track.duration))
                    }
                    return canonicalHits
                }

                var merged: [LRCLIBEntryDTO] = []
                for await batch in group {
                    merged.append(contentsOf: batch)
                }
                return merged
            }
            allCandidates.append(contentsOf: wave2Results)
        }

        // Stage 3: Backup public Lyrics.ovh lookup if all 5 synced catalogs returned nothing
        if allCandidates.isEmpty {
            if let ovhPlain = await fetchBackupLyricsOvh(artist: parsedArtist, title: parsedTitle) {
                allCandidates.append(
                    LRCLIBEntryDTO(
                        id: 999999,
                        trackName: parsedTitle,
                        artistName: parsedArtist,
                        albumName: track.album,
                        duration: track.duration,
                        instrumental: false,
                        plainLyrics: ovhPlain,
                        syncedLyrics: nil
                    )
                )
            }
        }

        return Self.selectBestOriginalLanguageCandidate(
            from: allCandidates,
            referenceText: referenceScriptText,
            targetTitle: parsedTitle,
            targetArtist: parsedArtist,
            targetDuration: track.duration
        )
    }

    /// Splits composite titles like "Miyagi & Эндшпиль feat. Рем Дигга - I Got Love (Official Video)" into ("I Got Love", "Miyagi & Эндшпиль")
    nonisolated public static func extractCleanTitleAndArtist(rawTitle: String, rawArtist: String) -> (title: String, artist: String) {
        var workingTitle = rawTitle
        var workingArtist = rawArtist
            .replacingOccurrences(of: " - Topic", with: "")
            .replacingOccurrences(of: "VEVO", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Handle Chinese guillemets 《...》 and Japanese corner brackets 「...」 / 『...』
        //    e.g. 周杰伦《晴天》官方MV, 鄧紫棋《光年之外》【動態歌詞】, YOASOBI「アイドル」Official Music Video
        let quotePairs: [(Character, Character)] = [("《", "》"), ("「", "」"), ("『", "』")]
        for (openChar, closeChar) in quotePairs {
            if let openBracket = workingTitle.firstIndex(of: openChar),
               let closeBracket = workingTitle.firstIndex(of: closeChar),
               openBracket < closeBracket {
                let prefixArtist = String(workingTitle[..<openBracket])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:：")))
                let insideTitle = String(workingTitle[workingTitle.index(after: openBracket)..<closeBracket])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !insideTitle.isEmpty {
                    workingTitle = insideTitle
                    if !prefixArtist.isEmpty {
                        workingArtist = prefixArtist
                    }
                    break
                }
            }
        }

        // 2. Strip hashtags, pipes, and parenthetical/bracketed video/audio/remix/slowed noise in Chinese, Russian, and English FIRST
        let noiseWords = "official|audio|video|lyric|remaster|visualizer|live|hd|4k|mv|slowed|reverb|speed|sped|nightcore|remix|tiktok|bass|ost|prod|клип|видео|аудио|премьера|официальн|текст|музыка|сниппет|полная версия|лирик|минус|лайв|живой|官方|動態歌詞|动态歌词|完整版|高清|纯享|純享|现场|現場|翻唱|歌词|歌詞|高音質|高音质|无损|無損|伴奏|纯音乐|抖音|热歌|動態"
        let bracketPatterns = [
            "#\\S+",
            "\\|.*$",
            "\\([^)]*(?:\(noiseWords))[^)]*\\)",
            "\\[[^\\]]*(?:\(noiseWords))[^\\]]*\\]",
            "【[^】]*(?:\(noiseWords))[^】]*】",
            "（[^）]*(?:\(noiseWords))[^）]*）"
        ]
        for pattern in bracketPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                let range = NSRange(workingTitle.startIndex..<workingTitle.endIndex, in: workingTitle)
                workingTitle = regex.stringByReplacingMatches(in: workingTitle, range: range, withTemplate: "")
            }
        }

        // 3. Split "Artist - Song" BEFORE stripping feat./ft. so "Artist feat. Guest - Song" keeps "Song"!
        let separators = [" - ", " – ", " — ", " ~ "]
        for sep in separators {
            if workingTitle.contains(sep) {
                let parts = workingTitle.components(separatedBy: sep)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if parts.count >= 2 {
                    workingArtist = parts[0]
                    workingTitle = parts[1]
                    break
                }
            }
        }

        // 4. Now strip trailing feat./ft./prod./slowed/reverb from both title and artist
        let featPatterns = [
            "\\([^)]*(?:feat\\.?|ft\\.?|prod\\.?)[^)]*\\)",
            "\\[[^\\]]*(?:feat\\.?|ft\\.?|prod\\.?)[^\\]]*\\]",
            "(?i)\\b(?:feat\\.?|ft\\.?|prod\\.?)\\s+.+$",
            "(?i)\\b(?:official\\s+music\\s+video|official\\s+video|official\\s+audio|lyric\\s+video|slowed\\s*\\+?\\s*reverb|slowed|speed\\s+up|sped\\s+up|премьера\\s+клипа|официальный\\s+клип).*$"
        ]
        for pattern in featPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                let titleRange = NSRange(workingTitle.startIndex..<workingTitle.endIndex, in: workingTitle)
                workingTitle = regex.stringByReplacingMatches(in: workingTitle, range: titleRange, withTemplate: "")
                let artistRange = NSRange(workingArtist.startIndex..<workingArtist.endIndex, in: workingArtist)
                workingArtist = regex.stringByReplacingMatches(in: workingArtist, range: artistRange, withTemplate: "")
            }
        }

        if let artistComma = workingArtist.components(separatedBy: ",").first {
            workingArtist = artistComma.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let artistAmp = workingArtist.components(separatedBy: "&").first {
            let trimmedAmp = artistAmp.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedAmp.isEmpty {
                workingArtist = trimmedAmp
            }
        }

        let finalTitle = workingTitle
            .replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let finalArtist = workingArtist
            .replacingOccurrences(of: "\"", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return (finalTitle.isEmpty ? rawTitle : finalTitle, finalArtist.isEmpty ? rawArtist : finalArtist)
    }

    /// Fast-first early-exit gate for Wave 1 lyrics racing: returns `true` ONLY when a candidate is
    /// time-synchronized, matches the song's original language/script, is NOT a translation/romanization,
    /// and strongly matches the target title, version qualifiers, artist, and duration.
    nonisolated public static func isHighConfidenceSyncedCandidate(
        _ candidate: LRCLIBEntryDTO,
        referenceText: String,
        targetTitle: String,
        targetArtist: String,
        targetDuration: TimeInterval
    ) -> Bool {
        guard let synced = candidate.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
              !synced.isEmpty else {
            return false
        }
        if synced.count < 80 && (synced.contains("纯音乐，请欣赏") || synced.contains("此歌曲为没有填词的纯音乐")) {
            return false
        }
        let metaSample = "\(candidate.trackName) \(candidate.albumName ?? "")"
        if metaSample.range(of: "translation|translated|romanized|romaji|pinyin|перевод|english ver", options: [.regularExpression, .caseInsensitive]) != nil {
            return false
        }

        let expectsCyrillic = containsScript(referenceText, pattern: "\\p{Cyrillic}")
        let expectsJapanese = containsScript(referenceText, pattern: "[\\p{Hiragana}\\p{Katakana}]")
        let expectsKorean = containsScript(referenceText, pattern: "\\p{Hangul}")
        let expectsChinese = !expectsJapanese && containsScript(referenceText, pattern: "\\p{Han}")

        if expectsCyrillic && !containsScript(synced, pattern: "\\p{Cyrillic}") { return false }
        if expectsJapanese && !containsScript(synced, pattern: "[\\p{Hiragana}\\p{Katakana}]") { return false }
        if expectsKorean && !containsScript(synced, pattern: "\\p{Hangul}") { return false }
        if expectsChinese && !containsScript(synced, pattern: "\\p{Han}") { return false }

        if candidate.albumName == "YouTube Music Synced" {
            return true
        }

        let normTargetTitle = TrackMatchingEngine.normalizeTitle(targetTitle, strippingArtist: targetArtist)
        let normCandidateTitle = TrackMatchingEngine.normalizeTitle(candidate.trackName, strippingArtist: candidate.artistName)
        guard !normTargetTitle.isEmpty, normCandidateTitle == normTargetTitle else {
            return false
        }
        guard TrackMatchingEngine.versionQualifiers(of: candidate.trackName) == TrackMatchingEngine.versionQualifiers(of: targetTitle) else {
            return false
        }

        let normTargetArtist = targetArtist.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if !normTargetArtist.isEmpty && !normTargetArtist.contains("youtube") && !normTargetArtist.contains("music") {
            let sim = TrackMatchingEngine.artistSimilarity(candidate.artistName, targetArtist)
            guard sim >= 0.45 else { return false }
        }

        if targetDuration > 20, let candDur = candidate.duration, candDur > 20 {
            guard abs(targetDuration - candDur) <= 15 else { return false }
        }

        return true
    }

    /// Selects the best lyric entry while strictly preserving the song's original language (including Chinese, Russian, Japanese, Korean)
    /// and prioritizing synchronized LRC + exact title/artist/duration matches.
    nonisolated public static func selectBestOriginalLanguageCandidate(
        from candidates: [LRCLIBEntryDTO],
        referenceText: String,
        targetTitle: String = "",
        targetArtist: String = "",
        targetDuration: TimeInterval
    ) -> LRCLIBEntryDTO? {
        let valid = candidates.filter { item in
            let sample = (item.syncedLyrics ?? item.plainLyrics ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sample.isEmpty else { return false }
            // Filter out QQ/NetEase "pure instrumental, please enjoy" placeholders when real lyrics may exist
            if sample.count < 80 && (sample.contains("纯音乐，请欣赏") || sample.contains("此歌曲为没有填词的纯音乐")) {
                return false
            }
            return true
        }
        guard !valid.isEmpty else { return nil }

        let expectsCyrillic = containsScript(referenceText, pattern: "\\p{Cyrillic}")
        let expectsJapanese = containsScript(referenceText, pattern: "[\\p{Hiragana}\\p{Katakana}]")
        let expectsKorean = containsScript(referenceText, pattern: "\\p{Hangul}")
        let expectsChinese = !expectsJapanese && containsScript(referenceText, pattern: "\\p{Han}")

        let normTargetTitle = TrackMatchingEngine.normalizeTitle(targetTitle, strippingArtist: targetArtist)
        let normTargetArtist = targetArtist.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let targetQualifiers = TrackMatchingEngine.versionQualifiers(of: targetTitle)

        let scored = valid.map { item -> (dto: LRCLIBEntryDTO, score: Int) in
            let textSample = (item.syncedLyrics ?? item.plainLyrics ?? "")
            let metaSample = "\(item.trackName) \(item.albumName ?? "")"
            let isExactVideoIDMatch = (item.albumName == "YouTube Music Synced")
            var score = 0

            // Strongly prefer time-synchronized LRC lyrics
            if !(item.syncedLyrics ?? "").isEmpty {
                score += 120
                // Exact YouTube Music videoId timed lyrics match bonus
                if isExactVideoIDMatch {
                    score += 55
                }
            }

            // Penalize any entry marked as a translation or romanization
            if metaSample.range(of: "translation|translated|romanized|romaji|pinyin|перевод|english ver", options: [.regularExpression, .caseInsensitive]) != nil {
                score -= 250
            }

            // Enforce original script preservation (Russian/Cyrillic, Chinese/Han, Japanese, Korean)
            let hasCyrillic = containsScript(textSample, pattern: "\\p{Cyrillic}")
            let hasJapanese = containsScript(textSample, pattern: "[\\p{Hiragana}\\p{Katakana}]")
            let hasKorean = containsScript(textSample, pattern: "\\p{Hangul}")
            let hasHan = containsScript(textSample, pattern: "\\p{Han}")

            if expectsCyrillic {
                score += hasCyrillic ? 160 : -130
            } else if expectsJapanese {
                score += hasJapanese ? 160 : -150
            } else if expectsKorean {
                score += hasKorean ? 160 : -150
            } else if expectsChinese {
                score += hasHan ? 160 : -140
            }

            // Strict normalized title & artist relevance scoring so similar-name songs never hijack lyrics
            if !isExactVideoIDMatch {
                let itemNormTitle = TrackMatchingEngine.normalizeTitle(item.trackName, strippingArtist: item.artistName)
                if !normTargetTitle.isEmpty {
                    if itemNormTitle == normTargetTitle {
                        score += 90
                    } else {
                        score -= 90
                    }
                    if TrackMatchingEngine.versionQualifiers(of: item.trackName) != targetQualifiers {
                        score -= 100
                    }
                }
                if !normTargetArtist.isEmpty && !normTargetArtist.contains("youtube") && !normTargetArtist.contains("music") {
                    let artistSim = TrackMatchingEngine.artistSimilarity(item.artistName, targetArtist)
                    if artistSim >= 0.65 {
                        score += 60
                    } else if artistSim < 0.35 {
                        score -= 90
                    }
                }
            }

            // Duration proximity bonus
            if targetDuration > 20, let itemDur = item.duration, itemDur > 20 {
                let delta = abs(targetDuration - itemDur)
                if delta <= 3 {
                    score += 40
                } else if delta <= 10 {
                    score += 20
                } else if delta > 45 {
                    score -= 30
                }
            }

            return (item, score)
        }

        return scored.max(by: { $0.score < $1.score })?.dto
    }

    nonisolated private static func containsScript(_ text: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    nonisolated public static func decodeLyricsHTMLEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#58;", with: ":")
            .replacingOccurrences(of: "&#32;", with: " ")
            .replacingOccurrences(of: "&#10;", with: "\n")
            .replacingOccurrences(of: "&#13;", with: "")
    }

    // MARK: - Provider 1: YouTube Music Official InnerTube Timed Lyrics (Exact videoId -> Russian, Chinese, Global!)

    nonisolated public static func parseYouTubeMusicTimedLyricsJSON(
        _ data: Data,
        title: String,
        artist: String,
        duration: TimeInterval
    ) -> LRCLIBEntryDTO? {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return nil }

        // 1. Search recursively for `timedLyricsData` array (ANDROID_MUSIC timed/plain lyrics)
        if let timedEntries = findNestedArray(named: "timedLyricsData", in: root), !timedEntries.isEmpty {
            var syncedLines: [String] = []
            var plainLines: [String] = []
            var hasTimestamps = false

            for item in timedEntries {
                guard let dict = item as? [String: Any],
                      let rawLine = dict["lyricLine"] as? String else { continue }
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty {
                    plainLines.append(line)
                }
                if let cue = dict["cueRange"] as? [String: Any],
                   let startStr = cue["startTimeMilliseconds"] as? String,
                   let startMs = Double(startStr) {
                    hasTimestamps = true
                    let totalSec = max(0, startMs / 1000.0)
                    let mins = Int(totalSec) / 60
                    let secs = totalSec - Double(mins * 60)
                    let ts = String(format: "[%02d:%06.3f]", mins, secs)
                    syncedLines.append("\(ts)\(line)")
                }
            }

            if hasTimestamps && syncedLines.count >= 3 {
                return LRCLIBEntryDTO(
                    id: abs("\(title)\(artist)yt".hashValue) % 800_000 + 200_000,
                    trackName: title,
                    artistName: artist,
                    albumName: "YouTube Music Synced",
                    duration: duration,
                    instrumental: false,
                    plainLyrics: plainLines.joined(separator: "\n"),
                    syncedLyrics: syncedLines.joined(separator: "\n")
                )
            } else if plainLines.count >= 3 {
                return LRCLIBEntryDTO(
                    id: abs("\(title)\(artist)ytp".hashValue) % 800_000 + 200_000,
                    trackName: title,
                    artistName: artist,
                    albumName: "YouTube Music",
                    duration: duration,
                    instrumental: false,
                    plainLyrics: plainLines.joined(separator: "\n"),
                    syncedLyrics: nil
                )
            }
        }

        // 2. Fallback: WEB_REMIX `musicDescriptionShelfRenderer.description.runs`
        if let shelf = findNestedDict(named: "musicDescriptionShelfRenderer", in: root),
           let desc = shelf["description"] as? [String: Any],
           let runs = desc["runs"] as? [[String: Any]] {
            let plain = runs.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if plain.count >= 20 {
                return LRCLIBEntryDTO(
                    id: abs("\(title)\(artist)ytw".hashValue) % 800_000 + 200_000,
                    trackName: title,
                    artistName: artist,
                    albumName: "YouTube Music",
                    duration: duration,
                    instrumental: false,
                    plainLyrics: plain,
                    syncedLyrics: nil
                )
            }
        }
        return nil
    }

    nonisolated private static func findNestedArray(named key: String, in node: Any) -> [Any]? {
        if let dict = node as? [String: Any] {
            if let arr = dict[key] as? [Any] { return arr }
            for value in dict.values {
                if let found = findNestedArray(named: key, in: value) { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findNestedArray(named: key, in: item) { return found }
            }
        }
        return nil
    }

    nonisolated private static func findNestedDict(named key: String, in node: Any) -> [String: Any]? {
        if let dict = node as? [String: Any] {
            if let target = dict[key] as? [String: Any] { return target }
            for value in dict.values {
                if let found = findNestedDict(named: key, in: value) { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findNestedDict(named: key, in: item) { return found }
            }
        }
        return nil
    }

    private func fetchYouTubeMusicOfficialLyrics(
        videoID: String,
        fallbackTitle: String,
        fallbackArtist: String,
        duration: TimeInterval
    ) async -> LRCLIBEntryDTO? {
        guard let nextURL = URL(string: "https://music.youtube.com/youtubei/v1/next?prettyPrint=false"),
              let browseURL = URL(string: "https://music.youtube.com/youtubei/v1/browse?prettyPrint=false") else {
            return nil
        }

        let contextObj: [String: Any] = [
            "client": [
                "clientName": "ANDROID_MUSIC",
                "clientVersion": "7.11.50",
                "androidSdkVersion": 34,
                "hl": "ru",
                "gl": "RU"
            ]
        ]

        var nextReq = URLRequest(url: nextURL)
        nextReq.httpMethod = "POST"
        nextReq.timeoutInterval = 6
        nextReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        nextReq.setValue("com.google.android.apps.youtube.music/7.11.50 (Linux; U; Android 14)", forHTTPHeaderField: "User-Agent")
        nextReq.httpBody = try? JSONSerialization.data(withJSONObject: ["context": contextObj, "videoId": videoID])

        guard let (nextData, nextResp) = try? await session.data(for: nextReq),
              let httpNext = nextResp as? HTTPURLResponse, (200..<300).contains(httpNext.statusCode),
              let nextStr = String(data: nextData, encoding: .utf8),
              let browseRegex = try? NSRegularExpression(pattern: "\"browseId\"\\s*:\\s*\"(MPLYt_[^\"]+)\""),
              let match = browseRegex.firstMatch(in: nextStr, range: NSRange(nextStr.startIndex..<nextStr.endIndex, in: nextStr)),
              let idRange = Range(match.range(at: 1), in: nextStr) else {
            return nil
        }

        let browseID = String(nextStr[idRange])
        var browseReq = URLRequest(url: browseURL)
        browseReq.httpMethod = "POST"
        browseReq.timeoutInterval = 6
        browseReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        browseReq.setValue("com.google.android.apps.youtube.music/7.11.50 (Linux; U; Android 14)", forHTTPHeaderField: "User-Agent")
        browseReq.httpBody = try? JSONSerialization.data(withJSONObject: ["context": contextObj, "browseId": browseID])

        guard let (browseData, browseResp) = try? await session.data(for: browseReq),
              let httpBrowse = browseResp as? HTTPURLResponse, (200..<300).contains(httpBrowse.statusCode) else {
            return nil
        }
        return Self.parseYouTubeMusicTimedLyricsJSON(
            browseData,
            title: fallbackTitle,
            artist: fallbackArtist,
            duration: duration
        )
    }

    // MARK: - Provider 2: QQ Music Synced LRC (Massive Chinese Mandopop/Cantopop + Russian Catalog!)

    private func fetchQQMusicLyrics(query: String, targetDuration: TimeInterval) async -> [LRCLIBEntryDTO] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var searchComp = URLComponents(string: "https://c.y.qq.com/soso/fcgi-bin/client_search_cp") else {
            return []
        }
        searchComp.queryItems = [
            URLQueryItem(name: "w", value: trimmed),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "n", value: "3")
        ]
        guard let searchURL = searchComp.url else { return [] }
        var searchReq = URLRequest(url: searchURL)
        searchReq.timeoutInterval = 3.0
        searchReq.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        searchReq.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

        guard let (sData, sResp) = try? await session.data(for: searchReq),
              let sHttp = sResp as? HTTPURLResponse, (200..<300).contains(sHttp.statusCode),
              let sJson = try? JSONSerialization.jsonObject(with: sData) as? [String: Any],
              let dataDict = sJson["data"] as? [String: Any],
              let songDict = dataDict["song"] as? [String: Any],
              let list = songDict["list"] as? [[String: Any]], !list.isEmpty else {
            return []
        }

        let topSongs = Array(list.prefix(2))
        let sessionRef = session
        return await withTaskGroup(of: LRCLIBEntryDTO?.self) { group in
            for song in topSongs {
                group.addTask {
                    guard let mid = song["songmid"] as? String, !mid.isEmpty else { return nil }
                    let songName = Self.decodeLyricsHTMLEntities((song["songname"] as? String) ?? trimmed)
                    let singers = (song["singer"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: ", ") ?? ""
                    let albumName = Self.decodeLyricsHTMLEntities((song["albumname"] as? String) ?? "QQ Music")
                    let interval = (song["interval"] as? Double) ?? Double((song["interval"] as? Int) ?? 0)

                    var lrcComp = URLComponents(string: "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg")!
                    lrcComp.queryItems = [
                        URLQueryItem(name: "songmid", value: mid),
                        URLQueryItem(name: "format", value: "json"),
                        URLQueryItem(name: "nobase64", value: "1")
                    ]
                    guard let lrcURL = lrcComp.url else { return nil }
                    var lrcReq = URLRequest(url: lrcURL)
                    lrcReq.timeoutInterval = 3.0
                    lrcReq.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
                    lrcReq.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

                    guard let (lData, lResp) = try? await sessionRef.data(for: lrcReq),
                          let lHttp = lResp as? HTTPURLResponse, (200..<300).contains(lHttp.statusCode),
                          let lJson = try? JSONSerialization.jsonObject(with: lData) as? [String: Any],
                          let rawLyric = lJson["lyric"] as? String, !rawLyric.isEmpty else {
                        return nil
                    }
                    let decodedLRC = Self.decodeLyricsHTMLEntities(rawLyric)
                    let isSynced = decodedLRC.range(of: "\\[\\d{1,3}:\\d{2}", options: .regularExpression) != nil
                    return LRCLIBEntryDTO(
                        id: abs("qq_\(mid)".hashValue) % 800_000 + 1_100_000,
                        trackName: songName,
                        artistName: singers,
                        albumName: albumName.isEmpty ? "QQ Music" : albumName,
                        duration: interval > 10 ? interval : targetDuration,
                        instrumental: false,
                        plainLyrics: isSynced ? nil : decodedLRC,
                        syncedLyrics: isSynced ? decodedLRC : nil
                    )
                }
            }
            var results: [LRCLIBEntryDTO] = []
            for await item in group {
                if let item { results.append(item) }
            }
            return results
        }
    }

    // MARK: - Provider 3: NetEase Cloud Music Synced LRC (Huge Chinese, Douyin, J-Pop, K-Pop & Russian Catalog!)

    private func fetchNetEaseLyrics(query: String, targetDuration: TimeInterval) async -> [LRCLIBEntryDTO] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let searchURL = URL(string: "https://music.163.com/api/cloudsearch/pc") else {
            return []
        }

        var searchReq = URLRequest(url: searchURL)
        searchReq.httpMethod = "POST"
        searchReq.timeoutInterval = 3.0
        searchReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        searchReq.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        searchReq.setValue("appver=2.0.2;", forHTTPHeaderField: "Cookie")
        searchReq.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

        let formAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: formAllowed) ?? trimmed
        searchReq.httpBody = "s=\(encoded)&type=1&limit=3&offset=0".data(using: .utf8)

        guard let (sData, sResp) = try? await session.data(for: searchReq),
              let sHttp = sResp as? HTTPURLResponse, (200..<300).contains(sHttp.statusCode),
              let sJson = try? JSONSerialization.jsonObject(with: sData) as? [String: Any],
              let resultDict = sJson["result"] as? [String: Any],
              let songs = resultDict["songs"] as? [[String: Any]], !songs.isEmpty else {
            return []
        }

        let topSongs = Array(songs.prefix(2))
        let sessionRef = session
        return await withTaskGroup(of: LRCLIBEntryDTO?.self) { group in
            for song in topSongs {
                group.addTask {
                    guard let songID = song["id"] as? Int else { return nil }
                    let songName = (song["name"] as? String) ?? trimmed
                    let artists = (song["ar"] as? [[String: Any]])?.compactMap { $0["name"] as? String }.joined(separator: ", ") ?? ""
                    let albumName = ((song["al"] as? [String: Any])?["name"] as? String) ?? "NetEase Music"
                    let dtMs = (song["dt"] as? Double) ?? Double((song["dt"] as? Int) ?? 0)
                    let songDur = dtMs > 10_000 ? (dtMs / 1000.0) : targetDuration

                    guard let lrcURL = URL(string: "https://music.163.com/api/song/lyric?id=\(songID)&lv=1&kv=1&tv=-1") else {
                        return nil
                    }
                    var lrcReq = URLRequest(url: lrcURL)
                    lrcReq.timeoutInterval = 3.0
                    lrcReq.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
                    lrcReq.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

                    guard let (lData, lResp) = try? await sessionRef.data(for: lrcReq),
                          let lHttp = lResp as? HTTPURLResponse, (200..<300).contains(lHttp.statusCode),
                          let lJson = try? JSONSerialization.jsonObject(with: lData) as? [String: Any],
                          let lrcDict = lJson["lrc"] as? [String: Any],
                          let rawLyric = lrcDict["lyric"] as? String,
                          !rawLyric.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        return nil
                    }
                    let isSynced = rawLyric.range(of: "\\[\\d{1,3}:\\d{2}", options: .regularExpression) != nil
                    return LRCLIBEntryDTO(
                        id: abs("ne_\(songID)".hashValue) % 800_000 + 2_100_000,
                        trackName: songName,
                        artistName: artists,
                        albumName: albumName,
                        duration: songDur,
                        instrumental: false,
                        plainLyrics: isSynced ? nil : rawLyric,
                        syncedLyrics: isSynced ? rawLyric : nil
                    )
                }
            }
            var results: [LRCLIBEntryDTO] = []
            for await item in group {
                if let item { results.append(item) }
            }
            return results
        }
    }

    // MARK: - Provider 4: Kugou Music Synced LRC (Douyin / Viral Chinese & Indie Backup)

    private func fetchKugouLyrics(query: String, targetDuration: TimeInterval) async -> [LRCLIBEntryDTO] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var searchComp = URLComponents(string: "https://lyrics.kugou.com/search") else {
            return []
        }
        searchComp.queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "man", value: "yes"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "keyword", value: trimmed)
        ]
        guard let searchURL = searchComp.url else { return [] }
        var searchReq = URLRequest(url: searchURL)
        searchReq.timeoutInterval = 5
        searchReq.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

        guard let (sData, sResp) = try? await session.data(for: searchReq),
              let sHttp = sResp as? HTTPURLResponse, (200..<300).contains(sHttp.statusCode),
              let sJson = try? JSONSerialization.jsonObject(with: sData) as? [String: Any],
              let candidates = sJson["candidates"] as? [[String: Any]],
              let best = candidates.first,
              let cid = best["id"] as? String,
              let accessKey = best["accesskey"] as? String else {
            return []
        }

        var dlComp = URLComponents(string: "https://lyrics.kugou.com/download")!
        dlComp.queryItems = [
            URLQueryItem(name: "ver", value: "1"),
            URLQueryItem(name: "client", value: "pc"),
            URLQueryItem(name: "id", value: cid),
            URLQueryItem(name: "accesskey", value: accessKey),
            URLQueryItem(name: "fmt", value: "lrc"),
            URLQueryItem(name: "charset", value: "utf8")
        ]
        guard let dlURL = dlComp.url else { return [] }
        var dlReq = URLRequest(url: dlURL)
        dlReq.timeoutInterval = 5

        guard let (lData, lResp) = try? await session.data(for: dlReq),
              let lHttp = lResp as? HTTPURLResponse, (200..<300).contains(lHttp.statusCode),
              let lJson = try? JSONSerialization.jsonObject(with: lData) as? [String: Any],
              let base64 = lJson["content"] as? String,
              let decodedData = Data(base64Encoded: base64),
              let lrcText = String(data: decodedData, encoding: .utf8),
              !lrcText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let songName = (best["song"] as? String) ?? trimmed
        let singer = (best["singer"] as? String) ?? ""
        let durMs = (best["duration"] as? Double) ?? Double((best["duration"] as? Int) ?? 0)
        let isSynced = lrcText.range(of: "\\[\\d{1,3}:\\d{2}", options: .regularExpression) != nil

        return [
            LRCLIBEntryDTO(
                id: abs("kg_\(cid)".hashValue) % 800_000 + 3_100_000,
                trackName: songName,
                artistName: singer,
                albumName: "Kugou Music",
                duration: durMs > 10_000 ? (durMs / 1000.0) : targetDuration,
                instrumental: false,
                plainLyrics: isSynced ? nil : lrcText,
                syncedLyrics: isSynced ? lrcText : nil
            )
        ]
    }

    private func fetchBackupLyricsOvh(artist: String, title: String) async -> String? {
        guard !artist.isEmpty && !title.isEmpty else { return nil }
        let encArtist = artist.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? artist
        let encTitle = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
        guard let url = URL(string: "https://api.lyrics.ovh/v1/\(encArtist)/\(encTitle)") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let lyrics = json["lyrics"] as? String,
              !lyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return lyrics
    }

    private func resolveCanonicalMetadataFromCatalog(query: String, country: String = "us") async -> (title: String, artist: String)? {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "1")
        ]
        guard let url = components.url,
              let (data, _) = try? await session.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let first = results.first,
              let trackName = first["trackName"] as? String,
              let artistName = first["artistName"] as? String else {
            return nil
        }
        return Self.extractCleanTitleAndArtist(rawTitle: trackName, rawArtist: artistName)
    }

    public func manualLyricsSearch(songTitle: String, artistName: String) async throws -> [LRCLIBEntryDTO] {
        let combinedQuery = "\(songTitle) \(artistName)".trimmingCharacters(in: .whitespacesAndNewlines)
        return await withTaskGroup(of: [LRCLIBEntryDTO].self) { group in
            group.addTask {
                (try? await self.searchLRCLIB(title: songTitle, artist: artistName)) ?? []
            }
            group.addTask {
                await self.fetchQQMusicLyrics(query: combinedQuery, targetDuration: 210)
            }
            group.addTask {
                await self.fetchNetEaseLyrics(query: combinedQuery, targetDuration: 210)
            }
            var all: [LRCLIBEntryDTO] = []
            for await batch in group {
                all.append(contentsOf: batch)
            }
            // Show synchronized LRC results first!
            return all.sorted { lhs, rhs in
                let lSynced = !(lhs.syncedLyrics ?? "").isEmpty
                let rSynced = !(rhs.syncedLyrics ?? "").isEmpty
                if lSynced != rSynced { return lSynced }
                return lhs.trackName < rhs.trackName
            }
        }
    }

    public func applyManualLyricSelection(_ dto: LRCLIBEntryDTO, for track: UniversalTrack) {
        activeRequestID = UUID()
        let (parsedTitle, parsedArtist) = Self.extractCleanTitleAndArtist(rawTitle: track.title, rawArtist: track.artist)
        let cacheKey = "\(parsedArtist.lowercased())::\(parsedTitle.lowercased())"
        cacheLyrics(
            cacheKey: cacheKey,
            title: track.title,
            artist: track.artist,
            syncedLRC: dto.syncedLyrics,
            plainLyrics: dto.plainLyrics
        )
        if let doc = buildDocument(
            title: track.title,
            artist: track.artist,
            syncedLRC: dto.syncedLyrics,
            plainLyrics: dto.plainLyrics,
            trackDuration: track.duration
        ) {
            storeRAMDocument(doc, for: cacheKey)
            self.currentDocument = doc
        } else {
            self.currentDocument = nil
        }
        self.loadedTrackID = track.id
        self.errorMessage = nil
        setPreferredLyricsMode(.standard, for: track)
    }

    private func fetchExactLRCLIB(title: String, artist: String, album: String, duration: TimeInterval) async throws -> LRCLIBEntryDTO? {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        var items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        if !album.isEmpty && album != "Single" && !album.contains("YouTube") && !album.contains("Audius") {
            items.append(URLQueryItem(name: "album_name", value: album))
        }
        if duration > 20 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        components.queryItems = items
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.0
        request.setValue("AuraMusic iOS/1.1 (https://auramusic.local)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            return nil
        }
        return try JSONDecoder().decode(LRCLIBEntryDTO.self, from: data)
    }

    private func searchLRCLIB(title: String, artist: String) async throws -> [LRCLIBEntryDTO] {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        let query = "\(title) \(artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3.0
        request.setValue("AuraMusic iOS/1.1 (https://auramusic.local)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return []
        }
        return try JSONDecoder().decode([LRCLIBEntryDTO].self, from: data)
    }

    private func cacheLyrics(cacheKey: String, title: String, artist: String, syncedLRC: String?, plainLyrics: String?) {
        let sample = syncedLRC ?? plainLyrics ?? ""
        let lang = LRCParser.detectScriptLanguage(for: sample)
        let context = PersistenceController.shared.context
        let descriptor = FetchDescriptor<PersistedCachedLyricsEntity>(
            predicate: #Predicate { $0.cacheKey == cacheKey }
        )
        if let existing = try? context.fetch(descriptor).first {
            existing.syncedLRC = syncedLRC
            existing.plainLyrics = plainLyrics
            existing.languageCode = lang.code
            existing.cachedAt = .now
        } else {
            let entity = PersistedCachedLyricsEntity(
                cacheKey: cacheKey,
                trackTitle: title,
                artistName: artist,
                syncedLRC: syncedLRC,
                plainLyrics: plainLyrics,
                languageCode: lang.code
            )
            context.insert(entity)
        }
        try? context.save()
    }

    private func buildDocument(
        title: String,
        artist: String,
        syncedLRC: String?,
        plainLyrics: String?,
        trackDuration: TimeInterval = 200,
        includeIntroDots: Bool = true
    ) -> TrackLyricsDocument? {
        if let syncedLRC, !syncedLRC.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsedLines = LRCParser.parseSyncedLRC(syncedLRC, includeIntroDots: includeIntroDots)
            if !parsedLines.isEmpty {
                let fullSample = parsedLines.filter { !$0.isInstrumental }.map(\.text).joined(separator: "\n")
                let lang = LRCParser.detectScriptLanguage(for: fullSample.isEmpty ? title : fullSample)
                return TrackLyricsDocument(
                    trackTitle: title,
                    artistName: artist,
                    isSynchronized: true,
                    detectedLanguageCode: lang.code,
                    detectedLanguageDisplayName: lang.displayName,
                    syncedLines: parsedLines,
                    plainLines: parsedLines.filter { !$0.isInstrumental }.map(\.text),
                    hasTranslationAvailable: false
                )
            }
        }

        if let plainLyrics, !plainLyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rawLines = plainLyrics
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !LRCParser.isInstrumentalMarker($0) }
            guard !rawLines.isEmpty else { return nil }

            // Automatically distribute timestamps proportionally across the track duration
            // so even plain lyrics in any language highlight line-by-line and auto-scroll smoothly!
            let totalDur = trackDuration > 30 ? trackDuration : 200.0
            let introOffset = min(6.0, totalDur * 0.05)
            let activeSpan = max(totalDur - introOffset - 6.0, Double(rawLines.count) * 2.5)
            let step = activeSpan / Double(max(rawLines.count, 1))

            var autoSyncedLines: [SyncedLyricLine] = []
            if introOffset >= 3.0 {
                autoSyncedLines.append(
                    SyncedLyricLine(
                        index: 0,
                        timestamp: 0.0,
                        text: "•••",
                        isInstrumental: true,
                        translatedText: nil
                    )
                )
            }

            for (rawIdx, text) in rawLines.enumerated() {
                let parts = text.components(separatedBy: " // ")
                let cleanOriginal = (parts.first ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanOriginal.isEmpty else { continue }
                autoSyncedLines.append(
                    SyncedLyricLine(
                        index: autoSyncedLines.count,
                        timestamp: introOffset + (Double(rawIdx) * step),
                        text: cleanOriginal,
                        isInstrumental: false,
                        translatedText: nil
                    )
                )
            }

            let lang = LRCParser.detectScriptLanguage(for: plainLyrics)
            return TrackLyricsDocument(
                trackTitle: title,
                artistName: artist,
                isSynchronized: true,
                detectedLanguageCode: lang.code,
                detectedLanguageDisplayName: lang.displayName,
                syncedLines: autoSyncedLines,
                plainLines: rawLines,
                hasTranslationAvailable: false
            )
        }

        return nil
    }
}

public struct LRCLIBEntryDTO: Codable, Identifiable, Sendable {
    public var id: Int
    public var trackName: String
    public var artistName: String
    public var albumName: String?
    public var duration: Double?
    public var instrumental: Bool?
    public var plainLyrics: String?
    public var syncedLyrics: String?
}

// MARK: - Apple Music Stationary Instrumental Progress Dots (0 -> 1 -> 2 -> 3 dots)

public struct AppleMusicInstrumentalDotsView: View, Equatable {
    public let litDotsCount: Int

    public init(litDotsCount: Int) {
        self.litDotsCount = litDotsCount
    }

    public var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<3, id: \.self) { index in
                let isLit = index < litDotsCount
                Circle()
                    .fill(Color.white.opacity(isLit ? 1.0 : 0.25))
                    .frame(width: 10, height: 10)
                    .scaleEffect(isLit ? 1.14 : 0.90)
            }
        }
        .padding(.vertical, 6)
        .animation(AuraTheme.springBouncy, value: litDotsCount)
    }

    /// Computes how many dots (0...3) should be lit based on elapsed fraction of the pause
    public static func calculateLitDots(currentTime: TimeInterval, startTime: TimeInterval, endTime: TimeInterval) -> Int {
        let duration = endTime - startTime
        guard duration > 0.2 else { return 3 }
        let elapsed = currentTime - startTime
        guard elapsed >= 0 else { return 0 }
        let progress = elapsed / duration
        if progress >= 0.85 {
            return 3
        } else if progress >= 0.55 {
            return 2
        } else if progress >= 0.25 {
            return 1
        } else {
            return 0
        }
    }
}

// MARK: - Dedicated Equatable Lyric & Instrumental Row Views (120 FPS + Guaranteed Crisp Illumination)

private struct SyncedLyricTextRowView: View, Equatable {
    let text: String
    let secondaryText: String?
    let isCurrent: Bool
    let isPast: Bool

    static func == (lhs: SyncedLyricTextRowView, rhs: SyncedLyricTextRowView) -> Bool {
        lhs.isCurrent == rhs.isCurrent &&
        lhs.isPast == rhs.isPast &&
        lhs.text == rhs.text &&
        lhs.secondaryText == rhs.secondaryText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(text)
                .font(.system(size: 25, weight: .bold))
                .foregroundStyle(.white.opacity(isCurrent ? 1.0 : (isPast ? 0.24 : 0.45)))

            if let secondaryText, !secondaryText.isEmpty {
                Text(secondaryText)
                    .font(.system(size: 19, weight: .semibold))
                    .italic()
                    .foregroundStyle(
                        Color(red: 0.95, green: 0.86, blue: 1.0)
                            .opacity(isCurrent ? 0.92 : (isPast ? 0.20 : 0.38))
                    )
            }
        }
        .scaleEffect(isCurrent ? 1.0 : 0.94, anchor: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isCurrent ? Color.white.opacity(0.14) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(isCurrent ? Color.white.opacity(0.12) : Color.clear, lineWidth: 0.5)
                )
        )
        .contentShape(Rectangle())
        .animation(AuraTheme.springInteractive, value: isCurrent)
        .animation(.easeOut(duration: 0.24), value: isPast)
    }
}

private struct SyncedInstrumentalDotsRowView: View, Equatable {
    let isCurrent: Bool
    let litDotsCount: Int

    static func == (lhs: SyncedInstrumentalDotsRowView, rhs: SyncedInstrumentalDotsRowView) -> Bool {
        lhs.isCurrent == rhs.isCurrent && lhs.litDotsCount == rhs.litDotsCount
    }

    var body: some View {
        HStack {
            AppleMusicInstrumentalDotsView(litDotsCount: isCurrent ? litDotsCount : 0)
                .equatable()
            Spacer()
        }
        .opacity(isCurrent ? 1.0 : 0.28)
        .padding(.vertical, 6)
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isCurrent ? Color.white.opacity(0.08) : Color.clear)
        )
        .contentShape(Rectangle())
        .animation(AuraTheme.springInteractive, value: isCurrent)
    }
}

// MARK: - Apple Music Full-Screen Synchronized Lyrics View

public struct SynchronizedLyricsView: View {
    @ObservedObject var player: UniversalAudioPlayerEngine
    @ObservedObject var lyricsService: LyricsService = .shared

    @State private var activeLineIndex: Int? = nil
    @State private var activeDotStage: Int = 0
    @State private var isUserManualScrolling: Bool = false
    @State private var manualScrollResumeTask: Task<Void, Never>? = nil
    @State private var showTranslationOverlay: Bool = false
    @State private var showManualSearchSheet: Bool = false
    @State private var showCustomLyricsStudio: Bool = false
    @State private var pendingOpenCustomStudio: Bool = false
    @State private var manualSongQuery: String = ""
    @State private var manualArtistQuery: String = ""
    @State private var manualSearchResults: [LRCLIBEntryDTO] = []
    @State private var isSearchingManually: Bool = false

    public init(player: UniversalAudioPlayerEngine) {
        self.player = player
    }

    public var body: some View {
        VStack(spacing: 0) {
            lyricsHeaderBar

            if lyricsService.lyricsMode == .custom {
                if let customDoc = lyricsService.customDocument {
                    synchronizedLyricsScroll(doc: customDoc)
                } else {
                    customLyricsEmptyView
                }
            } else if lyricsService.isLoading {
                Spacer()
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.2)
                Text("Loading Apple Music Synchronized Lyrics…")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.top, 12)
                Spacer()
            } else if let doc = lyricsService.currentDocument {
                if doc.isSynchronized {
                    synchronizedLyricsScroll(doc: doc)
                } else {
                    unsynchronizedLyricsScroll(doc: doc)
                }
            } else {
                Spacer()
                VStack(spacing: 14) {
                    Image(systemName: "quote.bubble.fill")
                        .font(.system(size: 40, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                    Text(lyricsService.errorMessage ?? "Lyrics Unavailable")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)

                    Button {
                        showCustomLyricsStudio = true
                    } label: {
                        Label("Создать свою лирику", systemImage: "pencil.and.outline")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 11)
                            .background(
                                Capsule().fill(
                                    LinearGradient(
                                        colors: [AuraTheme.accentPink, Color.purple],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                            )
                    }
                    .disabled(player.currentTrack == nil)

                    Button {
                        let cleaned = LyricsService.extractCleanTitleAndArtist(
                            rawTitle: player.currentTrack?.title ?? "",
                            rawArtist: player.currentTrack?.artist ?? ""
                        )
                        manualSongQuery = cleaned.title
                        manualArtistQuery = cleaned.artist
                        showManualSearchSheet = true
                    } label: {
                        Label("Search Lyrics by Song & Artist", systemImage: "magnifyingglass")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(.white.opacity(0.2)))
                    }
                }
                Spacer()
            }
        }
        .task(id: player.currentTrack?.id) {
            if let track = player.currentTrack {
                await lyricsService.loadLyrics(for: track)
            }
        }
        .sheet(
            isPresented: $showManualSearchSheet,
            onDismiss: {
                if pendingOpenCustomStudio {
                    pendingOpenCustomStudio = false
                    showCustomLyricsStudio = true
                }
            }
        ) {
            manualLyricsSearchSheet
        }
        .sheet(isPresented: $showCustomLyricsStudio) {
            if let track = player.currentTrack {
                CustomLyricsStudioSheet(track: track)
            }
        }
    }

    private var customLyricsEmptyView: some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: "pencil.and.outline")
                .font(.system(size: 42, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))

            Text("Своя лирика")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(.white)

            Text("Создайте собственный синхронизированный текст: добавляйте строки с точным таймингом, паузы ••• любой длительности и два текста одновременно.")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.82))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 30)

            Button {
                showCustomLyricsStudio = true
            } label: {
                Label("Открыть редактор лирики", systemImage: "pencil.and.outline")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(
                        Capsule().fill(
                            LinearGradient(
                                colors: [AuraTheme.accentPink, Color.purple],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                    )
                    .shadow(color: AuraTheme.accentPink.opacity(0.45), radius: 10, x: 0, y: 4)
            }
            .disabled(player.currentTrack == nil)

            Spacer()
        }
    }

    private var lyricsHeaderBar: some View {
        HStack(spacing: 6) {
            if let doc = lyricsService.activeDocument,
               doc.hasTranslationAvailable && lyricsService.lyricsMode == .standard {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        showTranslationOverlay.toggle()
                    }
                } label: {
                    Image(systemName: "character.bubble.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(showTranslationOverlay ? Color.black : Color.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(showTranslationOverlay ? Color.white : Color.white.opacity(0.18)))
                        .frame(width: 42, height: 42)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            // 1-Tap Quick Open Custom Lyrics Studio
            if player.currentTrack != nil {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showCustomLyricsStudio = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(.white.opacity(0.16)))
                        .frame(width: 42, height: 42)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Редактор своей лирики")
            }

            // Magnifying glass (лупа): opens Custom Lyrics controls, offline lyrics sync & manual LRCLIB search!
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                let cleaned = LyricsService.extractCleanTitleAndArtist(
                    rawTitle: player.currentTrack?.title ?? "",
                    rawArtist: player.currentTrack?.artist ?? ""
                )
                manualSongQuery = cleaned.title
                manualArtistQuery = cleaned.artist
                showManualSearchSheet = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(.white.opacity(0.16)))
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Поиск и настройка лирики")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 2)
    }

    private func syncActiveLineAndDots(at time: TimeInterval, in doc: TrackLyricsDocument) -> Int? {
        let nextIdx = LyricSynchronizationEngine.activeLineIndex(at: time, in: doc.syncedLines)
        let nextDots: Int
        if let idx = nextIdx, doc.syncedLines[idx].isInstrumental {
            nextDots = LyricSynchronizationEngine.litDotsCount(
                at: time,
                forLineAt: idx,
                in: doc.syncedLines,
                trackDuration: PlaybackClock.shared.duration
            )
        } else {
            nextDots = 0
        }
        if activeLineIndex != nextIdx {
            activeLineIndex = nextIdx
        }
        if activeDotStage != nextDots {
            activeDotStage = nextDots
        }
        return nextIdx
    }

    private func synchronizedLyricsScroll(doc: TrackLyricsDocument) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                // VStack guarantees exact row frames for scrollTo; .equatable() rows ensure ONLY the 2 transitioning rows redraw!
                VStack(alignment: .leading, spacing: 20) {
                    Spacer().frame(height: 24)

                    ForEach(doc.syncedLines) { line in
                        let isCurrent = (activeLineIndex == line.index)
                        let isPast = (activeLineIndex != nil) ? (line.index < activeLineIndex!) : false

                        Group {
                            if line.isInstrumental {
                                SyncedInstrumentalDotsRowView(
                                    isCurrent: isCurrent,
                                    litDotsCount: isCurrent ? activeDotStage : 0
                                )
                                .equatable()
                            } else {
                                SyncedLyricTextRowView(
                                    text: line.text,
                                    secondaryText: line.secondaryText,
                                    isCurrent: isCurrent,
                                    isPast: isPast
                                )
                                .equatable()
                            }
                        }
                        .id(line.index)
                        .onTapGesture {
                            manualScrollResumeTask?.cancel()
                            isUserManualScrolling = false
                            activeLineIndex = line.index
                            activeDotStage = 0
                            player.seek(to: line.timestamp)
                            if !player.isPlaying {
                                player.resume()
                            }
                            withAnimation(.spring(response: 0.46, dampingFraction: 0.88)) {
                                proxy.scrollTo(line.index, anchor: UnitPoint(x: 0.5, y: 0.38))
                            }
                        }
                    }

                    Spacer().frame(height: 180)
                }
                .id(doc.id)
                .padding(.horizontal, 20)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.06),
                        .init(color: .black, location: 0.90),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { _ in
                        manualScrollResumeTask?.cancel()
                        if !isUserManualScrolling {
                            isUserManualScrolling = true
                        }
                    }
                    .onEnded { _ in
                        manualScrollResumeTask?.cancel()
                        manualScrollResumeTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 5_000_000_000)
                            guard !Task.isCancelled else { return }
                            isUserManualScrolling = false
                        }
                    }
            )
            .onDisappear {
                manualScrollResumeTask?.cancel()
            }
            .onAppear {
                let initial = syncActiveLineAndDots(at: PlaybackClock.shared.currentTime, in: doc)
                if !doc.syncedLines.isEmpty {
                    proxy.scrollTo(initial ?? 0, anchor: UnitPoint(x: 0.5, y: 0.38))
                }
            }
            .onChange(of: doc.id) { _, _ in
                manualScrollResumeTask?.cancel()
                isUserManualScrolling = false
                let initial = syncActiveLineAndDots(at: PlaybackClock.shared.currentTime, in: doc)
                if !doc.syncedLines.isEmpty {
                    proxy.scrollTo(initial ?? 0, anchor: UnitPoint(x: 0.5, y: 0.38))
                }
            }
            .onReceive(PlaybackClock.shared.$currentTime) { newTime in
                let previousIdx = activeLineIndex
                let nextIdx = syncActiveLineAndDots(at: newTime, in: doc)
                if nextIdx != previousIdx, !isUserManualScrolling, let target = nextIdx {
                    withAnimation(.spring(response: 0.46, dampingFraction: 0.88)) {
                        proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.38))
                    }
                }
            }
        }
    }

    private func unsynchronizedLyricsScroll(doc: TrackLyricsDocument) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(doc.plainLines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Spacer().frame(height: 120)
            }
            .padding(.horizontal, 26)
            .padding(.top, 16)
        }
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .black, location: 0.05),
                    .init(color: .black, location: 0.90),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var manualLyricsSearchSheet: some View {
        NavigationStack {
            List {
                if let track = player.currentTrack {
                    Section {
                        // Option 1: Open Full Interactive Manual Lyrics Creator Studio
                        Button {
                            pendingOpenCustomStudio = true
                            showManualSearchSheet = false
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(
                                            LinearGradient(
                                                colors: [AuraTheme.accentPink, Color.purple],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                        .frame(width: 36, height: 36)
                                    Image(systemName: "pencil.and.outline")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(.white)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(
                                        lyricsService.customDocument != nil
                                            ? "Редактировать свою лирику"
                                            : "Создать свою лирику"
                                    )
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    Text("Паузы ••• с выбором секунд, два текста сразу и Tap-Sync")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 3)
                        }

                        if lyricsService.customDocument != nil {
                            Button {
                                withAnimation(AuraTheme.springInteractive) {
                                    lyricsService.setPreferredLyricsMode(.custom, for: track)
                                }
                                showManualSearchSheet = false
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(AuraTheme.accentPink.opacity(0.14))
                                            .frame(width: 36, height: 36)
                                        Image(systemName: "text.badge.checkmark")
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundStyle(AuraTheme.accentPink)
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Моя лирика")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(.primary)
                                        Text("Использовать ваш созданный текст для этой песни")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    if lyricsService.lyricsMode == .custom {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 20))
                                            .foregroundStyle(AuraTheme.accentPink)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }

                        // Option 2: Original Database Lyrics
                        Button {
                            withAnimation(AuraTheme.springInteractive) {
                                lyricsService.setPreferredLyricsMode(.standard, for: track)
                            }
                            showManualSearchSheet = false
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.secondary.opacity(0.16))
                                        .frame(width: 36, height: 36)
                                    Image(systemName: "waveform")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(.primary)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Оригинальная лирика")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(.primary)
                                    Text("Стандартный синхронизированный текст из базы")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if lyricsService.lyricsMode == .standard {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 20))
                                        .foregroundStyle(AuraTheme.accentPink)
                                }
                            }
                            .padding(.vertical, 3)
                        }

                        if lyricsService.customDocument != nil {
                            Button(role: .destructive) {
                                lyricsService.deleteCustomLyrics(for: track)
                                showManualSearchSheet = false
                            } label: {
                                Label("Удалить свою лирику", systemImage: "trash")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                        }

                        // Option 3: Update / Download Changed Lyrics for Offline Song
                        if OfflineDownloadManager.shared.isDownloaded(track) {
                            let needsSync = OfflineDownloadManager.shared.hasLyricsUpdateAvailable(for: track)
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                Task {
                                    await OfflineDownloadManager.shared.syncOfflineLyricsForTrack(track)
                                }
                                showManualSearchSheet = false
                            } label: {
                                Label(
                                    needsSync
                                        ? "Докачать обновлённую лирику офлайн"
                                        : "Обновить офлайн-лирику и обложку",
                                    systemImage: needsSync ? "arrow.down.circle.fill" : "arrow.triangle.2.circlepath"
                                )
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(needsSync ? Color.green : AuraTheme.accentPink)
                            }
                        }
                    } header: {
                        Text("Своя лирика и режим отображения")
                    } footer: {
                        Text("Создавайте собственный текст песни с точными секундами, паузами ••• и двумя строками одновременно. Выбор (моя или оригинальная лирика) запоминается отдельно для каждой песни.")
                    }
                }

                Section("Search by Song & Artist (Original Language Preserved)") {
                    TextField("Song Title (e.g. 夜に駆ける, Dynamite, Starboy)", text: $manualSongQuery)
                    TextField("Artist Name", text: $manualArtistQuery)
                    Button {
                        Task {
                            isSearchingManually = true
                            manualSearchResults = (try? await lyricsService.manualLyricsSearch(
                                songTitle: manualSongQuery,
                                artistName: manualArtistQuery
                            )) ?? []
                            isSearchingManually = false
                        }
                    } label: {
                        HStack {
                            Text("Search LRCLIB Database")
                                .fontWeight(.semibold)
                            Spacer()
                            if isSearchingManually {
                                ProgressView()
                            }
                        }
                    }
                    .foregroundStyle(AuraTheme.accentPink)
                }

                Section("Matching Lyrics") {
                    if manualSearchResults.isEmpty && !isSearchingManually {
                        Text("Enter a song and artist above to search synchronized and plain lyrics.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(manualSearchResults) { item in
                        Button {
                            if let track = player.currentTrack {
                                lyricsService.applyManualLyricSelection(item, for: track)
                            }
                            showManualSearchSheet = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.trackName)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if item.syncedLyrics != nil {
                                        Text("SYNCED LRC")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(AuraTheme.accentPink)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(AuraTheme.accentPink.opacity(0.15)))
                                    } else {
                                        Text("PLAIN")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text("\(item.artistName) • \(item.albumName ?? "Single")")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Lyrics Search")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showManualSearchSheet = false }
                }
            }
        }
    }
}
