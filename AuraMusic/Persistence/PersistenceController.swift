import Foundation
import SwiftData
import SwiftUI

// MARK: - SwiftData Entities

@Model
public final class PersistedTrackEntity {
    @Attribute(.unique) public var trackID: String
    public var providerRaw: String
    public var providerTrackID: String
    public var title: String
    public var artist: String
    public var album: String
    public var artworkURLString: String?
    public var duration: Double
    public var isrc: String?
    public var genre: String?
    public var streamURLString: String?
    public var previewURLString: String?
    public var externalDeepLinkString: String?
    public var localFileRelativePath: String?
    public var isFavorite: Bool
    public var isInLibrary: Bool
    public var playCount: Int
    public var lastPlayedAt: Date?
    public var addedAt: Date
    public var customArtworkData: Data?

    public init(
        trackID: String,
        providerRaw: String,
        providerTrackID: String,
        title: String,
        artist: String,
        album: String,
        artworkURLString: String? = nil,
        duration: Double = 0,
        isrc: String? = nil,
        genre: String? = nil,
        streamURLString: String? = nil,
        previewURLString: String? = nil,
        externalDeepLinkString: String? = nil,
        localFileRelativePath: String? = nil,
        isFavorite: Bool = false,
        isInLibrary: Bool = true,
        playCount: Int = 0,
        lastPlayedAt: Date? = nil,
        addedAt: Date = .now
    ) {
        self.trackID = trackID
        self.providerRaw = providerRaw
        self.providerTrackID = providerTrackID
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURLString = artworkURLString
        self.duration = duration
        self.isrc = isrc
        self.genre = genre
        self.streamURLString = streamURLString
        self.previewURLString = previewURLString
        self.externalDeepLinkString = externalDeepLinkString
        self.localFileRelativePath = localFileRelativePath
        self.isFavorite = isFavorite
        self.isInLibrary = isInLibrary
        self.playCount = playCount
        self.lastPlayedAt = lastPlayedAt
        self.addedAt = addedAt
    }

    public func toUniversalTrack() -> UniversalTrack {
        let provider = MusicProviderType(rawValue: providerRaw) ?? .audius
        let resolvedArtworkURL = artworkURLString.flatMap {
            PersistenceController.resolveLiveSandboxFileURL(from: $0) ?? URL(string: $0)
        }
        let resolvedStreamURL: URL?
        if provider == .localFile {
            resolvedStreamURL = localFileRelativePath.flatMap(PersistenceController.resolveLiveSandboxFileURL(from:))
                ?? streamURLString.flatMap { PersistenceController.resolveLiveSandboxFileURL(from: $0) ?? URL(string: $0) }
        } else {
            resolvedStreamURL = streamURLString.flatMap { PersistenceController.resolveLiveSandboxFileURL(from: $0) ?? URL(string: $0) }
                ?? localFileRelativePath.flatMap(PersistenceController.resolveLiveSandboxFileURL(from:))
        }
        return UniversalTrack(
            id: trackID,
            provider: provider,
            providerTrackID: providerTrackID,
            title: title,
            artist: artist,
            album: album,
            artworkURL: resolvedArtworkURL,
            duration: duration,
            isrc: isrc,
            genre: genre,
            streamURL: resolvedStreamURL,
            previewURL: previewURLString.flatMap(URL.init(string:)),
            externalDeepLink: externalDeepLinkString.flatMap(URL.init(string:)),
            localFileRelativePath: localFileRelativePath,
            isStreamable: true,
            isDownloadPermitted: provider.supportsLegalOfflineDownload
        )
    }
}

@Model
public final class PersistedPlaylistEntity {
    @Attribute(.unique) public var playlistID: String
    public var name: String
    public var playlistDescription: String
    public var coverArtworkURLString: String?
    public var customCoverImageData: Data?
    public var orderedTrackIDs: [String]
    public var isFavorite: Bool
    public var isSmartPlaylist: Bool
    public var smartRulesJSON: Data?
    public var sourceAppleMusicURL: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        playlistID: String = UUID().uuidString,
        name: String,
        playlistDescription: String = "",
        coverArtworkURLString: String? = nil,
        customCoverImageData: Data? = nil,
        orderedTrackIDs: [String] = [],
        isFavorite: Bool = false,
        isSmartPlaylist: Bool = false,
        smartRulesJSON: Data? = nil,
        sourceAppleMusicURL: String? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.playlistID = playlistID
        self.name = name
        self.playlistDescription = playlistDescription
        self.coverArtworkURLString = coverArtworkURLString
        self.customCoverImageData = customCoverImageData
        self.orderedTrackIDs = orderedTrackIDs
        self.isFavorite = isFavorite
        self.isSmartPlaylist = isSmartPlaylist
        self.smartRulesJSON = smartRulesJSON
        self.sourceAppleMusicURL = sourceAppleMusicURL
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var smartRules: [SmartPlaylistRule] {
        get {
            guard let data = smartRulesJSON else { return [] }
            return (try? JSONDecoder().decode([SmartPlaylistRule].self, from: data)) ?? []
        }
        set {
            smartRulesJSON = try? JSONEncoder().encode(newValue)
        }
    }
}

@Model
public final class PersistedListeningHistoryEntity {
    @Attribute(.unique) public var entryID: String
    public var trackID: String
    public var title: String
    public var artist: String
    public var album: String
    public var providerRaw: String
    public var artworkURLString: String?
    public var listenedSeconds: Double
    public var playedAt: Date

    public init(
        entryID: String = UUID().uuidString,
        trackID: String,
        title: String,
        artist: String,
        album: String,
        providerRaw: String,
        artworkURLString: String?,
        listenedSeconds: Double,
        playedAt: Date = .now
    ) {
        self.entryID = entryID
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.providerRaw = providerRaw
        self.artworkURLString = artworkURLString
        self.listenedSeconds = listenedSeconds
        self.playedAt = playedAt
    }
}

@Model
public final class PersistedCachedLyricsEntity {
    @Attribute(.unique) public var cacheKey: String
    public var trackTitle: String
    public var artistName: String
    public var syncedLRC: String?
    public var plainLyrics: String?
    public var languageCode: String?
    public var translatedLinesJSON: Data?
    public var cachedAt: Date

    public init(
        cacheKey: String,
        trackTitle: String,
        artistName: String,
        syncedLRC: String?,
        plainLyrics: String?,
        languageCode: String?,
        translatedLinesJSON: Data? = nil,
        cachedAt: Date = .now
    ) {
        self.cacheKey = cacheKey
        self.trackTitle = trackTitle
        self.artistName = artistName
        self.syncedLRC = syncedLRC
        self.plainLyrics = plainLyrics
        self.languageCode = languageCode
        self.translatedLinesJSON = translatedLinesJSON
        self.cachedAt = cachedAt
    }
}

// MARK: - Backup & Restore Payload

public struct LibraryBackupPayload: Codable {
    public struct PlaylistRecord: Codable {
        public var playlistID: String
        public var name: String
        public var playlistDescription: String
        public var coverArtworkURLString: String?
        public var orderedTrackIDs: [String]
        public var isFavorite: Bool
        public var isSmartPlaylist: Bool
        public var smartRules: [SmartPlaylistRule]
        public var sourceAppleMusicURL: String?
        public var createdAt: Date
    }

    public struct TrackRecord: Codable {
        public var track: UniversalTrack
        public var isFavorite: Bool
        public var isInLibrary: Bool
        public var playCount: Int
        public var lastPlayedAt: Date?
        public var addedAt: Date
    }

    public struct LyricsRecord: Codable, Equatable {
        public var cacheKey: String
        public var trackTitle: String
        public var artistName: String
        public var syncedLRC: String?
        public var plainLyrics: String?
        public var languageCode: String?
        public var translatedLinesJSON: Data?
        public var cachedAt: Date

        public init(
            cacheKey: String,
            trackTitle: String,
            artistName: String,
            syncedLRC: String?,
            plainLyrics: String?,
            languageCode: String?,
            translatedLinesJSON: Data? = nil,
            cachedAt: Date = .now
        ) {
            self.cacheKey = cacheKey
            self.trackTitle = trackTitle
            self.artistName = artistName
            self.syncedLRC = syncedLRC
            self.plainLyrics = plainLyrics
            self.languageCode = languageCode
            self.translatedLinesJSON = translatedLinesJSON
            self.cachedAt = cachedAt
        }
    }

    public var exportedAt: Date
    public var appVersion: String
    public var tracks: [TrackRecord]
    public var playlists: [PlaylistRecord]
    public var favoriteAlbumIDs: [String]
    public var searchHistory: [String]
    public var trimRanges: [String: TrackTrimRange]?
    public var cachedLyrics: [LyricsRecord]?
    public var preferredLyricsModes: [String: String]?
}

// MARK: - Persistence Controller

@MainActor
public final class PersistenceController: ObservableObject {
    public static let shared = PersistenceController()

    public let container: ModelContainer
    @Published public private(set) var libraryTracks: [PersistedTrackEntity] = []
    @Published public private(set) var playlists: [PersistedPlaylistEntity] = []
    @Published public private(set) var recentHistory: [PersistedListeningHistoryEntity] = []
    @Published public var favoriteAlbumIDs: Set<String> = []
    @Published public var searchHistory: [String] = []
    @Published public private(set) var trimRangesRevision: Int = 0

    private let defaults: UserDefaults
    private let favoriteAlbumsKey = "aura.favoriteAlbums.v1"
    private let searchHistoryKey = "aura.searchHistory.v1"
    private let trackTrimRangesKey = "aura.trackTrimRanges.v1"
    private let preferredLyricsModeKey = "AuraMusic.PreferredLyricsModeByTrackKey"
    private var trimRangeCache: [String: TrackTrimRange] = [:]

    // O(1) in-memory lookup caches rebuilt once per reloadAll() to eliminate O(N) SwiftData scans inside ScrollView cells
    private var favoriteTrackIDs: Set<String> = []
    private var artworkURLByTrackID: [String: URL] = [:]
    private var customArtworkURLByTrackID: [String: URL] = [:]
    private var customArtworkURLByProviderTrackID: [String: URL] = [:]
    private var customArtworkFlagTrackIDs: Set<String> = []
    private var customArtworkFlagProviderTrackIDs: Set<String> = []

    private nonisolated static let sandboxMarkers = ["AuraLocalFiles/", "AuraDownloads/"]

    /// Converts a local sandbox `file://` URL inside `AuraLocalFiles/` or `AuraDownloads/` into a
    /// container-independent relative path so stored paths survive iOS app updates and container UUID changes.
    nonisolated public static func portableSandboxPath(from url: URL) -> String {
        guard url.isFileURL else { return url.absoluteString }
        let path = url.path
        for marker in sandboxMarkers {
            if let range = path.range(of: marker) {
                let suffix = String(path[range.upperBound...])
                if !suffix.isEmpty && !suffix.contains("..") && !suffix.hasPrefix("/") {
                    return marker + suffix
                }
            }
        }
        return url.absoluteString
    }

    /// Resolves any persisted sandbox path (relative or legacy absolute `file://` URL with an old container UUID)
    /// inside `AuraLocalFiles/` or `AuraDownloads/` against the CURRENT app sandbox `Documents` directory.
    nonisolated public static func resolveLiveSandboxFileURL(from stored: String) -> URL? {
        let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return nil
        }
        for marker in sandboxMarkers {
            guard let range = trimmed.range(of: marker) else { continue }
            let rawSuffix = String(trimmed[range.upperBound...])
            let decodedSuffix = rawSuffix.removingPercentEncoding ?? rawSuffix
            guard !decodedSuffix.isEmpty,
                  !decodedSuffix.contains(".."),
                  !decodedSuffix.hasPrefix("/") else {
                return nil
            }
            guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                return nil
            }
            let baseDir = docs.appendingPathComponent(marker, isDirectory: true).standardizedFileURL
            let liveURL = baseDir.appendingPathComponent(decodedSuffix).standardizedFileURL
            guard liveURL.path.hasPrefix(baseDir.path + "/") else { return nil }
            return FileManager.default.fileExists(atPath: liveURL.path) ? liveURL : nil
        }
        return nil
    }

    /// Resolves any persisted custom cover path against the CURRENT app sandbox Documents directory
    /// so custom song photos survive app updates and iOS container UUID relocations.
    nonisolated public static func resolveLiveCustomCoverURL(from stored: String) -> URL? {
        guard stored.contains("AuraLocalFiles/CustomCovers/") else { return nil }
        return resolveLiveSandboxFileURL(from: stored)
    }

    public init(inMemory: Bool = false, userDefaults: UserDefaults = .standard) {
        self.defaults = userDefaults
        let schema = Schema([
            PersistedTrackEntity.self,
            PersistedPlaylistEntity.self,
            PersistedListeningHistoryEntity.self,
            PersistedCachedLyricsEntity.self
        ])
        let config = inMemory
            ? ModelConfiguration("AuraMusicInMemory-\(UUID().uuidString)", schema: schema, isStoredInMemoryOnly: true)
            : ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
        do {
            self.container = try ModelContainer(for: schema, configurations: [config])
        } catch {
            fatalError("Failed to initialize SwiftData ModelContainer: \(error)")
        }

        if let savedAlbums = defaults.stringArray(forKey: favoriteAlbumsKey) {
            self.favoriteAlbumIDs = Set(savedAlbums)
        }
        if let savedSearches = defaults.stringArray(forKey: searchHistoryKey) {
            self.searchHistory = savedSearches
        }
        if let trimData = defaults.data(forKey: trackTrimRangesKey),
           let decoded = try? JSONDecoder().decode([String: TrackTrimRange].self, from: trimData) {
            self.trimRangeCache = decoded
        }

        reloadAll()
        seedDefaultSmartPlaylistsIfNeeded()
    }

    public var context: ModelContext {
        container.mainContext
    }

    public func reloadAll() {
        let trackDescriptor = FetchDescriptor<PersistedTrackEntity>(
            sortBy: [SortDescriptor(\.addedAt, order: .reverse)]
        )
        let fetchedTracks = (try? context.fetch(trackDescriptor)) ?? []
        self.libraryTracks = fetchedTracks

        var favs = Set<String>()
        var allArtworkURLs: [String: URL] = [:]
        var customURLs: [String: URL] = [:]
        var customByProviderID: [String: URL] = [:]
        var customFlags = Set<String>()
        var customProviderFlags = Set<String>()
        for entity in fetchedTracks {
            if entity.isFavorite {
                favs.insert(entity.trackID)
            }
            if let artStr = entity.artworkURLString {
                let isCustomCover = artStr.contains("AuraLocalFiles/CustomCovers/")
                let isKnownSandbox = artStr.contains("AuraLocalFiles/") || artStr.contains("AuraDownloads/")
                if artStr.hasPrefix("file://") || isKnownSandbox {
                    let resolved = Self.resolveLiveSandboxFileURL(from: artStr)
                        ?? (artStr.hasPrefix("file://") ? URL(string: artStr) : nil)
                    if let url = resolved, FileManager.default.fileExists(atPath: url.path) {
                        allArtworkURLs[entity.trackID] = url
                        if isCustomCover || (artStr.hasPrefix("file://") && !isKnownSandbox) {
                            customURLs[entity.trackID] = url
                            if !entity.providerTrackID.isEmpty {
                                customByProviderID[entity.providerTrackID] = url
                            }
                            customFlags.insert(entity.trackID)
                            if !entity.providerTrackID.isEmpty {
                                customProviderFlags.insert(entity.providerTrackID)
                            }
                        }
                    }
                } else if let remoteURL = URL(string: artStr) {
                    allArtworkURLs[entity.trackID] = remoteURL
                }
            }
        }
        self.favoriteTrackIDs = favs
        self.artworkURLByTrackID = allArtworkURLs
        self.customArtworkURLByTrackID = customURLs
        self.customArtworkURLByProviderTrackID = customByProviderID
        self.customArtworkFlagTrackIDs = customFlags
        self.customArtworkFlagProviderTrackIDs = customProviderFlags

        let playlistDescriptor = FetchDescriptor<PersistedPlaylistEntity>(
            sortBy: [SortDescriptor(\.updatedAt, order: .reverse)]
        )
        self.playlists = (try? context.fetch(playlistDescriptor)) ?? []

        var historyDescriptor = FetchDescriptor<PersistedListeningHistoryEntity>(
            sortBy: [SortDescriptor(\.playedAt, order: .reverse)]
        )
        historyDescriptor.fetchLimit = 150
        self.recentHistory = (try? context.fetch(historyDescriptor)) ?? []
    }

    private func seedDefaultSmartPlaylistsIfNeeded() {
        guard playlists.isEmpty else { return }
        let favoritesSmart = PersistedPlaylistEntity(
            name: "Favourite Songs",
            playlistDescription: "Automatically collects every song you mark with a star (Favourite) across all providers.",
            isFavorite: true,
            isSmartPlaylist: true
        )
        favoritesSmart.smartRules = [SmartPlaylistRule(field: .isFavorite, stringValue: "true", intValue: 1)]

        let heavyRotationSmart = PersistedPlaylistEntity(
            name: "Heavy Rotation",
            playlistDescription: "Smart playlist of songs played 3 or more times.",
            isFavorite: false,
            isSmartPlaylist: true
        )
        heavyRotationSmart.smartRules = [SmartPlaylistRule(field: .minimumPlays, stringValue: "", intValue: 3)]

        context.insert(favoritesSmart)
        context.insert(heavyRotationSmart)
        try? context.save()
        reloadAll()
    }

    // MARK: - Track Library Operations

    @discardableResult
    public func upsertTrack(
        _ track: UniversalTrack,
        addToLibrary: Bool = true,
        markFavorite: Bool? = nil,
        reload: Bool = true
    ) -> PersistedTrackEntity {
        let id = track.id
        let descriptor = FetchDescriptor<PersistedTrackEntity>(
            predicate: #Predicate { $0.trackID == id }
        )
        if let existing = try? context.fetch(descriptor).first {
            if addToLibrary { existing.isInLibrary = true }
            if let fav = markFavorite { existing.isFavorite = fav }
            if let path = track.localFileRelativePath {
                existing.localFileRelativePath = path
            }
            if existing.artworkURLString == nil, let art = track.artworkURL?.absoluteString {
                existing.artworkURLString = art
            }
            try? context.save()
            if reload { reloadAll() }
            return existing
        } else {
            let entity = PersistedTrackEntity(
                trackID: track.id,
                providerRaw: track.provider.rawValue,
                providerTrackID: track.providerTrackID,
                title: track.title,
                artist: track.artist,
                album: track.album,
                artworkURLString: track.artworkURL?.absoluteString,
                duration: track.duration,
                isrc: track.isrc,
                genre: track.genre,
                streamURLString: track.streamURL?.absoluteString,
                previewURLString: track.previewURL?.absoluteString,
                externalDeepLinkString: track.externalDeepLink?.absoluteString,
                localFileRelativePath: track.localFileRelativePath,
                isFavorite: markFavorite ?? false,
                isInLibrary: addToLibrary
            )
            context.insert(entity)
            try? context.save()
            if reload { reloadAll() }
            return entity
        }
    }

    public func toggleFavorite(_ track: UniversalTrack) {
        let id = track.id
        let descriptor = FetchDescriptor<PersistedTrackEntity>(
            predicate: #Predicate { $0.trackID == id }
        )
        if let existing = try? context.fetch(descriptor).first {
            existing.isFavorite.toggle()
            try? context.save()
            reloadAll()
        } else {
            upsertTrack(track, addToLibrary: true, markFavorite: true)
        }
    }

    /// Sets a custom user photo as the song's cover artwork, or pass nil to restore the default album cover.
    /// Uses a unique versioned filename + invalidates ArtworkCacheManager so UI and Lock Screen update instantaneously!
    @discardableResult
    public func setCustomTrackArtwork(imageData: Data?, for track: UniversalTrack, defaultArtworkURL: URL? = nil) -> URL? {
        let entity = upsertTrack(track, addToLibrary: true)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let coversDir = docs.appendingPathComponent("AuraLocalFiles/CustomCovers", isDirectory: true)
        try? FileManager.default.createDirectory(at: coversDir, withIntermediateDirectories: true)

        let safeID = track.id
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "/", with: "_")

        // Invalidate & delete any previous custom cover file for this track (without removing imported album artwork)
        if let prevArt = entity.artworkURLString,
           let prevLive = Self.resolveLiveCustomCoverURL(from: prevArt) {
            ArtworkCacheManager.shared.invalidate(url: prevLive)
            try? FileManager.default.removeItem(at: prevLive)
        }
        let legacyURL = coversDir.appendingPathComponent("\(safeID)_custom.jpg")
        ArtworkCacheManager.shared.invalidate(url: legacyURL)
        try? FileManager.default.removeItem(at: legacyURL)

        if let imageData,
           let uiImg = ArtworkCacheManager.downsampleImage(from: imageData, maxPixelSize: 1200) ?? UIImage(data: imageData),
           let jpg = uiImg.jpegData(compressionQuality: 0.88) {
            // Preserve original remote URL in customArtworkData so user can reset to default album cover later
            if entity.customArtworkData == nil {
                let candidateOriginal = entity.artworkURLString ?? defaultArtworkURL?.absoluteString
                if let orig = candidateOriginal,
                   !orig.hasPrefix("file://"),
                   !orig.contains("AuraLocalFiles/CustomCovers/") {
                    entity.customArtworkData = Data(orig.utf8)
                }
            }
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            let versionedName = "\(safeID)_custom_\(stamp).jpg"
            let fileURL = coversDir.appendingPathComponent(versionedName)
            try? jpg.write(to: fileURL, options: .atomic)
            // Store container-independent relative marker so custom photo survives Sideloadly app updates!
            entity.artworkURLString = "AuraLocalFiles/CustomCovers/\(versionedName)"
            try? context.save()
            reloadAll()
            return fileURL
        } else {
            // Restore default album cover
            if let savedOriginalData = entity.customArtworkData,
               let originalURLString = String(data: savedOriginalData, encoding: .utf8),
               !originalURLString.isEmpty {
                entity.artworkURLString = originalURLString
            } else if let defaultArtworkURL, !defaultArtworkURL.isFileURL {
                entity.artworkURLString = defaultArtworkURL.absoluteString
            } else {
                entity.artworkURLString = nil
            }
            entity.customArtworkData = nil
            try? context.save()
            reloadAll()
            return entity.artworkURLString.flatMap { Self.resolveLiveSandboxFileURL(from: $0) ?? URL(string: $0) }
        }
    }

    public func hasCustomArtwork(for trackID: String) -> Bool {
        customArtworkFlagTrackIDs.contains(trackID)
    }

    public func hasCustomArtwork(for track: UniversalTrack) -> Bool {
        customArtworkFlagTrackIDs.contains(track.id)
            || (!track.providerTrackID.isEmpty && customArtworkFlagProviderTrackIDs.contains(track.providerTrackID))
    }

    public func effectiveArtworkURL(for track: UniversalTrack) -> URL? {
        if let byID = customArtworkURLByTrackID[track.id] {
            return byID
        }
        if !track.providerTrackID.isEmpty, let byProvider = customArtworkURLByProviderTrackID[track.providerTrackID] {
            return byProvider
        }
        return track.artworkURL
    }

    /// O(1) dictionary artwork lookup by trackID for playlist cover grids (avoids O(N) `libraryTracks.first(where:)` in ScrollView cells).
    public func effectiveArtworkURL(forTrackID trackID: String) -> URL? {
        customArtworkURLByTrackID[trackID] ?? artworkURLByTrackID[trackID]
    }

    public func isTrackFavorite(_ trackID: String) -> Bool {
        favoriteTrackIDs.contains(trackID)
    }

    public func removeTrackFromLibrary(_ trackID: String) {
        if let entity = libraryTracks.first(where: { $0.trackID == trackID }) {
            context.delete(entity)
            try? context.save()
            reloadAll()
        }
    }

    public func recordPlayback(of track: UniversalTrack, listenedSeconds: Double = 30) {
        let existedInCache = artworkURLByTrackID[track.id] != nil || libraryTracks.contains(where: { $0.trackID == track.id })
        let entity = upsertTrack(track, addToLibrary: false, reload: false)
        entity.playCount += 1
        entity.lastPlayedAt = .now

        let history = PersistedListeningHistoryEntity(
            trackID: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            providerRaw: track.provider.rawValue,
            artworkURLString: track.artworkURL?.absoluteString,
            listenedSeconds: max(listenedSeconds, track.duration > 0 ? min(track.duration, 180) : 120),
            playedAt: .now
        )
        context.insert(history)
        try? context.save()

        // Fast surgical refresh: avoids re-fetching all playlists & stat'ing every cover file on disk on every song tap!
        var historyDescriptor = FetchDescriptor<PersistedListeningHistoryEntity>(
            sortBy: [SortDescriptor(\.playedAt, order: .reverse)]
        )
        historyDescriptor.fetchLimit = 150
        self.recentHistory = (try? context.fetch(historyDescriptor)) ?? []
        if !existedInCache {
            let trackDescriptor = FetchDescriptor<PersistedTrackEntity>(
                sortBy: [SortDescriptor(\.addedAt, order: .reverse)]
            )
            self.libraryTracks = (try? context.fetch(trackDescriptor)) ?? []
            if let artURL = track.artworkURL {
                artworkURLByTrackID[track.id] = artURL
            }
        }
    }

    // MARK: - Search History

    public func addSearchQuery(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchHistory.removeAll { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        searchHistory.insert(trimmed, at: 0)
        if searchHistory.count > 20 {
            searchHistory = Array(searchHistory.prefix(20))
        }
        defaults.set(searchHistory, forKey: searchHistoryKey)
    }

    public func clearSearchHistory() {
        searchHistory.removeAll()
        defaults.removeObject(forKey: searchHistoryKey)
    }

    // MARK: - Album Favorites

    public func toggleFavoriteAlbum(_ albumID: String) {
        if favoriteAlbumIDs.contains(albumID) {
            favoriteAlbumIDs.remove(albumID)
        } else {
            favoriteAlbumIDs.insert(albumID)
        }
        defaults.set(Array(favoriteAlbumIDs), forKey: favoriteAlbumsKey)
    }

    // MARK: - Backup & Restore JSON

    public func exportBackupJSONData() throws -> Data {
        let trackRecords = libraryTracks.map { entity in
            LibraryBackupPayload.TrackRecord(
                track: entity.toUniversalTrack(),
                isFavorite: entity.isFavorite,
                isInLibrary: entity.isInLibrary,
                playCount: entity.playCount,
                lastPlayedAt: entity.lastPlayedAt,
                addedAt: entity.addedAt
            )
        }

        let playlistRecords = playlists.map { pl in
            LibraryBackupPayload.PlaylistRecord(
                playlistID: pl.playlistID,
                name: pl.name,
                playlistDescription: pl.playlistDescription,
                coverArtworkURLString: pl.coverArtworkURLString,
                orderedTrackIDs: pl.orderedTrackIDs,
                isFavorite: pl.isFavorite,
                isSmartPlaylist: pl.isSmartPlaylist,
                smartRules: pl.smartRules,
                sourceAppleMusicURL: pl.sourceAppleMusicURL,
                createdAt: pl.createdAt
            )
        }

        let lyricsDescriptor = FetchDescriptor<PersistedCachedLyricsEntity>(
            sortBy: [SortDescriptor(\.cacheKey, order: .forward)]
        )
        let lyricsRecords = ((try? context.fetch(lyricsDescriptor)) ?? []).map { entry in
            LibraryBackupPayload.LyricsRecord(
                cacheKey: entry.cacheKey,
                trackTitle: entry.trackTitle,
                artistName: entry.artistName,
                syncedLRC: entry.syncedLRC,
                plainLyrics: entry.plainLyrics,
                languageCode: entry.languageCode,
                translatedLinesJSON: entry.translatedLinesJSON,
                cachedAt: entry.cachedAt
            )
        }

        let shortVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let buildVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        let preferredModes = (defaults.dictionary(forKey: preferredLyricsModeKey) as? [String: String]) ?? [:]

        let payload = LibraryBackupPayload(
            exportedAt: .now,
            appVersion: "\(shortVersion) (\(buildVersion))",
            tracks: trackRecords,
            playlists: playlistRecords,
            favoriteAlbumIDs: Array(favoriteAlbumIDs),
            searchHistory: searchHistory,
            trimRanges: trimRangeCache,
            cachedLyrics: lyricsRecords,
            preferredLyricsModes: preferredModes
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    public func importBackupJSONData(_ data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload = try decoder.decode(LibraryBackupPayload.self, from: data)

        for record in payload.tracks {
            let entity = upsertTrack(record.track, addToLibrary: record.isInLibrary, markFavorite: record.isFavorite, reload: false)
            entity.playCount = max(entity.playCount, record.playCount)
            entity.lastPlayedAt = record.lastPlayedAt ?? entity.lastPlayedAt
        }

        for plRecord in payload.playlists {
            let id = plRecord.playlistID
            let descriptor = FetchDescriptor<PersistedPlaylistEntity>(
                predicate: #Predicate { $0.playlistID == id }
            )
            if let existing = try? context.fetch(descriptor).first {
                existing.name = plRecord.name
                existing.playlistDescription = plRecord.playlistDescription
                existing.orderedTrackIDs = plRecord.orderedTrackIDs
                existing.isFavorite = plRecord.isFavorite
            } else {
                let entity = PersistedPlaylistEntity(
                    playlistID: plRecord.playlistID,
                    name: plRecord.name,
                    playlistDescription: plRecord.playlistDescription,
                    coverArtworkURLString: plRecord.coverArtworkURLString,
                    orderedTrackIDs: plRecord.orderedTrackIDs,
                    isFavorite: plRecord.isFavorite,
                    isSmartPlaylist: plRecord.isSmartPlaylist,
                    sourceAppleMusicURL: plRecord.sourceAppleMusicURL,
                    createdAt: plRecord.createdAt
                )
                entity.smartRules = plRecord.smartRules
                context.insert(entity)
            }
        }

        if let importedLyrics = payload.cachedLyrics {
            for lyric in importedLyrics {
                let key = lyric.cacheKey
                let descriptor = FetchDescriptor<PersistedCachedLyricsEntity>(
                    predicate: #Predicate { $0.cacheKey == key }
                )
                if let existing = try? context.fetch(descriptor).first {
                    if key.hasPrefix("custom::") || lyric.cachedAt >= existing.cachedAt {
                        existing.trackTitle = lyric.trackTitle
                        existing.artistName = lyric.artistName
                        existing.syncedLRC = lyric.syncedLRC
                        existing.plainLyrics = lyric.plainLyrics
                        existing.languageCode = lyric.languageCode
                        existing.translatedLinesJSON = lyric.translatedLinesJSON
                        existing.cachedAt = lyric.cachedAt
                    }
                } else {
                    let entity = PersistedCachedLyricsEntity(
                        cacheKey: lyric.cacheKey,
                        trackTitle: lyric.trackTitle,
                        artistName: lyric.artistName,
                        syncedLRC: lyric.syncedLRC,
                        plainLyrics: lyric.plainLyrics,
                        languageCode: lyric.languageCode,
                        translatedLinesJSON: lyric.translatedLinesJSON,
                        cachedAt: lyric.cachedAt
                    )
                    context.insert(entity)
                }
            }
        }

        if let importedTrims = payload.trimRanges, !importedTrims.isEmpty {
            for (key, range) in importedTrims {
                trimRangeCache[key] = range
            }
            if let encoded = try? JSONEncoder().encode(trimRangeCache) {
                defaults.set(encoded, forKey: trackTrimRangesKey)
            }
            trimRangesRevision += 1
        }

        if let importedModes = payload.preferredLyricsModes, !importedModes.isEmpty {
            var mergedModes = (defaults.dictionary(forKey: preferredLyricsModeKey) as? [String: String]) ?? [:]
            for (key, mode) in importedModes {
                mergedModes[key] = mode
            }
            defaults.set(mergedModes, forKey: preferredLyricsModeKey)
        }

        favoriteAlbumIDs.formUnion(payload.favoriteAlbumIDs)
        defaults.set(Array(favoriteAlbumIDs), forKey: favoriteAlbumsKey)
        try? context.save()
        reloadAll()
    }

    // MARK: - Persistent Custom Track Length / Trim Settings (Start & End Cut)

    private func trimLookupKeys(for track: UniversalTrack) -> [String] {
        var keys = [track.id]
        if !track.providerTrackID.isEmpty {
            keys.append("pid::\(track.providerTrackID)")
        }
        let norm = "\(track.artist.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))::\(track.title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))"
        if !norm.isEmpty && norm != "::" {
            keys.append("meta::\(norm)")
        }
        return keys
    }

    public func trimRange(for track: UniversalTrack) -> TrackTrimRange? {
        for key in trimLookupKeys(for: track) {
            if let range = trimRangeCache[key] {
                return range
            }
        }
        return nil
    }

    public func hasCustomTrim(for track: UniversalTrack) -> Bool {
        guard let range = trimRange(for: track) else { return false }
        if track.duration > 0 {
            return range.isEffectivelyTrimmed(for: track.duration)
        }
        return range.startSeconds >= 0.5 || range.endSeconds != nil
    }

    /// Returns the song's effective playable duration (trimmed length if trimmed, otherwise original duration)
    /// so trimmed songs display their new length cleanly everywhere just like original songs.
    public func effectiveDuration(for track: UniversalTrack) -> TimeInterval {
        guard track.duration > 5,
              let range = trimRange(for: track),
              range.isEffectivelyTrimmed(for: track.duration) else {
            return track.duration
        }
        return range.effectiveDuration(for: track.duration)
    }

    public func effectiveFormattedDuration(for track: UniversalTrack) -> String {
        let dur = effectiveDuration(for: track)
        guard dur > 0 && dur.isFinite else {
            return track.provider == .radio ? "LIVE" : ""
        }
        return TrackTrimRange.formatClock(dur)
    }

    public func setTrimRange(_ range: TrackTrimRange?, for track: UniversalTrack) {
        let keys = trimLookupKeys(for: track)
        if let range {
            let effective = track.duration > 5 ? range.normalized(for: track.duration) : range
            if track.duration > 5 && !effective.isEffectivelyTrimmed(for: track.duration) {
                for key in keys { trimRangeCache.removeValue(forKey: key) }
            } else {
                for key in keys { trimRangeCache[key] = effective }
            }
        } else {
            for key in keys { trimRangeCache.removeValue(forKey: key) }
        }
        if let encoded = try? JSONEncoder().encode(trimRangeCache) {
            defaults.set(encoded, forKey: trackTrimRangesKey)
        }
        trimRangesRevision += 1
    }
}
