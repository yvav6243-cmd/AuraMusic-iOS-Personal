#if canImport(CarPlay)
import CarPlay
import Combine
import Foundation
import MediaPlayer
import UIKit

// MARK: - CarPlay Navigation Enums

public enum AuraCarPlayTabKind: String, CaseIterable, Sendable {
    case listenNow
    case library
    case playlists
    case radio
}

public enum AuraCarPlayLibraryCategory: String, CaseIterable, Sendable {
    case playlists
    case favorites
    case downloaded
    case artists
    case albums
    case songs
}

// MARK: - Apple Music-Style CarPlay Template Builder

@MainActor
public final class AuraCarPlayTemplateBuilder {
    private static let accentUIColor = UIColor(red: 0.98, green: 0.14, blue: 0.23, alpha: 1.0)

    public static var maxTabCount: Int {
        max(1, CPTabBarTemplate.maximumTabCount)
    }

    public static var maxListItemCount: Int {
        max(1, CPListTemplate.maximumItemCount)
    }

    public static var maxListSectionCount: Int {
        max(1, CPListTemplate.maximumSectionCount)
    }

    private static func makeSymbolImage(_ symbolName: String, tintColor: UIColor? = nil) -> UIImage {
        let effectiveTint = tintColor ?? accentUIColor
        let config = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        let raw = UIImage(systemName: symbolName, withConfiguration: config)
            ?? UIImage(systemName: "music.note", withConfiguration: config)
            ?? UIImage()
        return raw.withTintColor(effectiveTint, renderingMode: .alwaysOriginal)
    }

    private static func makeListArtwork(for url: URL?, fallbackSymbol: String) -> UIImage {
        if let url, let cached = ArtworkCacheManager.shared.cachedImageSynchronously(for: url) {
            return UniversalAudioPlayerEngine.squareNowPlayingArtworkImage(from: cached, targetDimension: 120)
        }
        return makeSymbolImage(fallbackSymbol)
    }

    public static func makeTrackListItem(
        track: UniversalTrack,
        queue: [UniversalTrack],
        isPlayingTrack: Bool,
        onSelectTrack: @escaping (UniversalTrack, [UniversalTrack]) -> Void
    ) -> CPListItem {
        let artworkURL = PersistenceController.shared.effectiveArtworkURL(for: track) ?? track.artworkURL
        let detail = track.provider == .radio ? "LIVE • \(track.artist)" : track.artist
        let item = CPListItem(
            text: track.title,
            detailText: detail,
            image: makeListArtwork(for: artworkURL, fallbackSymbol: track.provider == .radio ? "dot.radiowaves.left.and.right" : "music.note")
        )
        item.isPlaying = isPlayingTrack
        item.playingIndicatorLocation = .trailing
        item.handler = { _, completion in
            onSelectTrack(track, queue)
            completion()
        }

        if let artworkURL, ArtworkCacheManager.shared.cachedImageSynchronously(for: artworkURL) == nil {
            Task { @MainActor in
                if let loaded = await ArtworkCacheManager.shared.image(for: artworkURL) {
                    let squared = UniversalAudioPlayerEngine.squareNowPlayingArtworkImage(from: loaded, targetDimension: 120)
                    item.setImage(squared)
                }
            }
        }

        return item
    }

    // MARK: - Tab 1: Listen Now

    public static func buildListenNowTemplate(
        recentTracks: [UniversalTrack],
        favoriteTracks: [UniversalTrack],
        libraryTracks: [UniversalTrack],
        currentTrackID: String?,
        isPlaying: Bool,
        onSelectTrack: @escaping (UniversalTrack, [UniversalTrack]) -> Void,
        onShuffleAll: @escaping () -> Void
    ) -> CPListTemplate {
        let itemBudget = maxListItemCount
        let sectionBudget = maxListSectionCount
        var remaining = itemBudget
        var sections: [CPListSection] = []

        // Section 1: Quick Play
        var quickItems: [CPListItem] = []
        if !libraryTracks.isEmpty && remaining > 0 {
            let shuffleItem = CPListItem(
                text: "Shuffle All",
                detailText: "\(libraryTracks.count) songs in your library",
                image: makeSymbolImage("shuffle")
            )
            shuffleItem.handler = { _, completion in
                onShuffleAll()
                completion()
            }
            quickItems.append(shuffleItem)
            remaining -= 1
        }
        if !favoriteTracks.isEmpty && remaining > 0 {
            let favPlayItem = CPListItem(
                text: "Play Favourite Songs",
                detailText: "\(favoriteTracks.count) starred tracks",
                image: makeSymbolImage("star.fill")
            )
            favPlayItem.handler = { _, completion in
                if let first = favoriteTracks.first {
                    onSelectTrack(first, favoriteTracks)
                }
                completion()
            }
            quickItems.append(favPlayItem)
            remaining -= 1
        }
        if !quickItems.isEmpty && sections.count < sectionBudget {
            sections.append(CPListSection(items: quickItems, header: "Quick Play", sectionIndexTitle: nil))
        }

        // Section 2: Recently Played
        if !recentTracks.isEmpty && remaining > 0 && sections.count < sectionBudget {
            let slice = Array(recentTracks.prefix(min(remaining, 8)))
            let items = slice.map { track in
                makeTrackListItem(
                    track: track,
                    queue: recentTracks,
                    isPlayingTrack: isPlaying && track.id == currentTrackID,
                    onSelectTrack: onSelectTrack
                )
            }
            sections.append(CPListSection(items: items, header: "Recently Played", sectionIndexTitle: nil))
            remaining -= items.count
        }

        // Section 3: Favourite Songs
        if !favoriteTracks.isEmpty && remaining > 0 && sections.count < sectionBudget {
            let slice = Array(favoriteTracks.prefix(min(remaining, 10)))
            let items = slice.map { track in
                makeTrackListItem(
                    track: track,
                    queue: favoriteTracks,
                    isPlayingTrack: isPlaying && track.id == currentTrackID,
                    onSelectTrack: onSelectTrack
                )
            }
            sections.append(CPListSection(items: items, header: "Favourite Songs", sectionIndexTitle: nil))
        }

        let template = CPListTemplate(title: "Listen Now", sections: sections)
        template.tabTitle = "Listen Now"
        template.tabImage = UIImage(systemName: "house.fill")
        template.emptyViewTitleVariants = ["Welcome to AuraMusic"]
        template.emptyViewSubtitleVariants = ["Play music on iPhone to see your library here."]
        return template
    }

    // MARK: - Tab 2: Library

    public static func buildLibraryTemplate(
        playlistCount: Int,
        favoriteCount: Int,
        downloadedCount: Int,
        artistCount: Int,
        albumCount: Int,
        songCount: Int,
        onSelectCategory: @escaping (AuraCarPlayLibraryCategory) -> Void
    ) -> CPListTemplate {
        let descriptors: [(AuraCarPlayLibraryCategory, String, String, String)] = [
            (.playlists, "Playlists", "\(playlistCount) playlists", "music.note.list"),
            (.favorites, "Favourite Songs", "\(favoriteCount) songs", "star.fill"),
            (.downloaded, "Downloaded", "\(downloadedCount) offline songs", "arrow.down.circle.fill"),
            (.artists, "Artists", "\(artistCount) artists", "music.mic"),
            (.albums, "Albums", "\(albumCount) albums", "square.stack.fill"),
            (.songs, "Songs", "\(songCount) songs", "music.note")
        ]

        let items: [CPListItem] = descriptors.prefix(maxListItemCount).map { category, title, subtitle, symbol in
            let item = CPListItem(text: title, detailText: subtitle, image: makeSymbolImage(symbol))
            item.accessoryType = .disclosureIndicator
            item.handler = { _, completion in
                onSelectCategory(category)
                completion()
            }
            return item
        }

        let template = CPListTemplate(
            title: "Library",
            sections: [CPListSection(items: items)]
        )
        template.tabTitle = "Library"
        template.tabImage = UIImage(systemName: "play.square.stack.fill")
        return template
    }

    // MARK: - Tab 3: Playlists

    public static func buildPlaylistsTemplate(
        playlists: [PersistedPlaylistEntity],
        trackCounts: [String: Int],
        onSelectPlaylist: @escaping (PersistedPlaylistEntity) -> Void
    ) -> CPListTemplate {
        let cappedPlaylists = Array(playlists.prefix(maxListItemCount))
        let items: [CPListItem] = cappedPlaylists.map { playlist in
            let count = trackCounts[playlist.playlistID] ?? playlist.orderedTrackIDs.count
            let subtitle = playlist.isSmartPlaylist
                ? "Smart Playlist • \(count) songs"
                : "\(count) songs"
            let coverImage: UIImage
            if let data = playlist.customCoverImageData, let customImg = UIImage(data: data) {
                coverImage = UniversalAudioPlayerEngine.squareNowPlayingArtworkImage(from: customImg, targetDimension: 120)
            } else {
                let artURL = playlist.coverArtworkURLString.flatMap {
                    PersistenceController.resolveLiveSandboxFileURL(from: $0) ?? URL(string: $0)
                }
                coverImage = makeListArtwork(for: artURL, fallbackSymbol: playlist.isSmartPlaylist ? "sparkles" : "music.note.list")
            }

            let item = CPListItem(text: playlist.name, detailText: subtitle, image: coverImage)
            item.accessoryType = .disclosureIndicator
            item.handler = { _, completion in
                onSelectPlaylist(playlist)
                completion()
            }
            return item
        }

        let sections = items.isEmpty ? [] : [CPListSection(items: items)]
        let template = CPListTemplate(title: "Playlists", sections: sections)
        template.tabTitle = "Playlists"
        template.tabImage = UIImage(systemName: "music.note.list")
        template.emptyViewTitleVariants = ["No Playlists"]
        template.emptyViewSubtitleVariants = ["Create playlists in AuraMusic on iPhone."]
        return template
    }

    public static func buildPlaylistDetailTemplate(
        playlistName: String,
        tracks: [UniversalTrack],
        currentTrackID: String?,
        isPlaying: Bool,
        onSelectTrack: @escaping (UniversalTrack, [UniversalTrack]) -> Void,
        onShufflePlaylist: @escaping ([UniversalTrack]) -> Void
    ) -> CPListTemplate {
        var remaining = maxListItemCount
        var sections: [CPListSection] = []

        if !tracks.isEmpty && remaining >= 2 && maxListSectionCount >= 2 {
            let playAll = CPListItem(text: "Play All", detailText: "\(tracks.count) songs", image: makeSymbolImage("play.fill"))
            playAll.handler = { _, completion in
                if let first = tracks.first {
                    onSelectTrack(first, tracks)
                }
                completion()
            }
            let shuffle = CPListItem(text: "Shuffle", detailText: "Play in random order", image: makeSymbolImage("shuffle"))
            shuffle.handler = { _, completion in
                onShufflePlaylist(tracks)
                completion()
            }
            sections.append(CPListSection(items: [playAll, shuffle]))
            remaining -= 2
        }

        let slice = Array(tracks.prefix(max(0, remaining)))
        if !slice.isEmpty {
            let trackItems = slice.map { track in
                makeTrackListItem(
                    track: track,
                    queue: tracks,
                    isPlayingTrack: isPlaying && track.id == currentTrackID,
                    onSelectTrack: onSelectTrack
                )
            }
            sections.append(CPListSection(items: trackItems, header: "Songs", sectionIndexTitle: nil))
        }

        let template = CPListTemplate(title: playlistName, sections: sections)
        template.emptyViewTitleVariants = ["Empty Playlist"]
        template.emptyViewSubtitleVariants = ["Add songs to \(playlistName) on iPhone."]
        return template
    }

    // MARK: - Tab 4: Radio

    public static func buildRadioTemplate(
        stations: [RadioStation],
        trendingTracks: [UniversalTrack],
        currentTrackID: String?,
        isPlaying: Bool,
        onSelectTrack: @escaping (UniversalTrack, [UniversalTrack]) -> Void
    ) -> CPListTemplate {
        var remaining = maxListItemCount
        var sections: [CPListSection] = []

        let stationTracks = stations.map { $0.asUniversalTrack() }
        if !stationTracks.isEmpty && remaining > 0 && sections.count < maxListSectionCount {
            let slice = Array(stationTracks.prefix(remaining))
            let items = slice.map { track in
                makeTrackListItem(
                    track: track,
                    queue: stationTracks,
                    isPlayingTrack: isPlaying && track.id == currentTrackID,
                    onSelectTrack: onSelectTrack
                )
            }
            sections.append(CPListSection(items: items, header: "Live Radio", sectionIndexTitle: nil))
            remaining -= items.count
        }

        if !trendingTracks.isEmpty && remaining > 0 && sections.count < maxListSectionCount {
            let slice = Array(trendingTracks.prefix(remaining))
            let items = slice.map { track in
                makeTrackListItem(
                    track: track,
                    queue: trendingTracks,
                    isPlayingTrack: isPlaying && track.id == currentTrackID,
                    onSelectTrack: onSelectTrack
                )
            }
            sections.append(CPListSection(items: items, header: "Trending", sectionIndexTitle: nil))
        }

        let template = CPListTemplate(title: "Radio", sections: sections)
        template.tabTitle = "Radio"
        template.tabImage = UIImage(systemName: "dot.radiowaves.left.and.right")
        return template
    }

    // MARK: - Drill-Down Lists (Songs, Up Next, Artist, Artists/Albums)

    public static func buildTracksListTemplate(
        title: String,
        tracks: [UniversalTrack],
        currentTrackID: String?,
        isPlaying: Bool,
        emptyTitle: String,
        emptySubtitle: String,
        onSelectTrack: @escaping (UniversalTrack, [UniversalTrack]) -> Void
    ) -> CPListTemplate {
        let slice = Array(tracks.prefix(maxListItemCount))
        let items = slice.map { track in
            makeTrackListItem(
                track: track,
                queue: tracks,
                isPlayingTrack: isPlaying && track.id == currentTrackID,
                onSelectTrack: onSelectTrack
            )
        }
        let sections = items.isEmpty ? [] : [CPListSection(items: items)]
        let template = CPListTemplate(title: title, sections: sections)
        template.emptyViewTitleVariants = [emptyTitle]
        template.emptyViewSubtitleVariants = [emptySubtitle]
        return template
    }

    public static func buildUpNextTemplate(
        currentTrack: UniversalTrack?,
        upNextTracks: [UniversalTrack],
        isPlaying: Bool,
        onSelectQueueIndex: @escaping (Int) -> Void
    ) -> CPListTemplate {
        var remaining = maxListItemCount
        var sections: [CPListSection] = []

        if let currentTrack, remaining > 0 && sections.count < maxListSectionCount {
            let currentItem = makeTrackListItem(
                track: currentTrack,
                queue: [currentTrack] + upNextTracks,
                isPlayingTrack: isPlaying,
                onSelectTrack: { _, _ in }
            )
            sections.append(CPListSection(items: [currentItem], header: "Now Playing", sectionIndexTitle: nil))
            remaining -= 1
        }

        if !upNextTracks.isEmpty && remaining > 0 && sections.count < maxListSectionCount {
            let slice = Array(upNextTracks.prefix(remaining))
            let items: [CPListItem] = slice.enumerated().map { index, track in
                let artURL = PersistenceController.shared.effectiveArtworkURL(for: track) ?? track.artworkURL
                let item = CPListItem(
                    text: track.title,
                    detailText: track.artist,
                    image: makeListArtwork(for: artURL, fallbackSymbol: "music.note")
                )
                item.handler = { _, completion in
                    onSelectQueueIndex(index)
                    completion()
                }
                return item
            }
            sections.append(CPListSection(items: items, header: "Up Next", sectionIndexTitle: nil))
        }

        let template = CPListTemplate(title: "Up Next", sections: sections)
        template.emptyViewTitleVariants = ["Queue is Empty"]
        template.emptyViewSubtitleVariants = ["Choose a song to build your Up Next queue."]
        return template
    }

    public static func buildArtistTracksTemplate(
        artistName: String,
        libraryTracks: [UniversalTrack],
        currentTrackID: String?,
        isPlaying: Bool,
        onSelectTrack: @escaping (UniversalTrack, [UniversalTrack]) -> Void
    ) -> CPListTemplate {
        let normalized = artistName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = libraryTracks.filter {
            let a = $0.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return a == normalized || (!normalized.isEmpty && a.contains(normalized))
        }
        return buildTracksListTemplate(
            title: artistName.isEmpty ? "Artist" : artistName,
            tracks: filtered,
            currentTrackID: currentTrackID,
            isPlaying: isPlaying,
            emptyTitle: "No Songs Found",
            emptySubtitle: "No tracks by this artist in your library.",
            onSelectTrack: onSelectTrack
        )
    }

    // MARK: - Root Tab Bar (4 Apple Music CarPlay Tabs)

    public static func buildRootTabBarTemplate(
        recentTracks: [UniversalTrack],
        favoriteTracks: [UniversalTrack],
        libraryTracks: [UniversalTrack],
        playlists: [PersistedPlaylistEntity],
        playlistTrackCounts: [String: Int],
        downloadedCount: Int,
        radioStations: [RadioStation],
        trendingTracks: [UniversalTrack],
        currentTrackID: String?,
        isPlaying: Bool,
        onSelectTrack: @escaping (UniversalTrack, [UniversalTrack]) -> Void,
        onShuffleAll: @escaping () -> Void,
        onSelectCategory: @escaping (AuraCarPlayLibraryCategory) -> Void,
        onSelectPlaylist: @escaping (PersistedPlaylistEntity) -> Void
    ) -> CPTabBarTemplate {
        let uniqueArtists = Set(libraryTracks.map { $0.artist.lowercased() }).count
        let uniqueAlbums = Set(libraryTracks.map { $0.album.lowercased() }).count

        let listenNowTab = buildListenNowTemplate(
            recentTracks: recentTracks,
            favoriteTracks: favoriteTracks,
            libraryTracks: libraryTracks,
            currentTrackID: currentTrackID,
            isPlaying: isPlaying,
            onSelectTrack: onSelectTrack,
            onShuffleAll: onShuffleAll
        )

        let libraryTab = buildLibraryTemplate(
            playlistCount: playlists.count,
            favoriteCount: favoriteTracks.count,
            downloadedCount: downloadedCount,
            artistCount: uniqueArtists,
            albumCount: uniqueAlbums,
            songCount: libraryTracks.count,
            onSelectCategory: onSelectCategory
        )

        let playlistsTab = buildPlaylistsTemplate(
            playlists: playlists,
            trackCounts: playlistTrackCounts,
            onSelectPlaylist: onSelectPlaylist
        )

        let radioTab = buildRadioTemplate(
            stations: radioStations,
            trendingTracks: trendingTracks,
            currentTrackID: currentTrackID,
            isPlaying: isPlaying,
            onSelectTrack: onSelectTrack
        )

        let tabs = Array([listenNowTab, libraryTab, playlistsTab, radioTab].prefix(maxTabCount))
        return CPTabBarTemplate(templates: tabs)
    }

    // MARK: - Now Playing Template & Action Buttons

    public static func buildNowPlayingButtons(
        isShuffled: Bool,
        repeatMode: RepeatMode,
        isFavorite: Bool,
        onShuffle: @escaping () -> Void,
        onRepeat: @escaping () -> Void,
        onFavorite: @escaping () -> Void
    ) -> [CPNowPlayingButton] {
        // CarPlay derives Shuffle and Repeat visual state automatically from MPRemoteCommandCenter.shared()
        // and ignores manual `isSelected` assignments on these two system button subclasses.
        let shuffleButton = CPNowPlayingShuffleButton { _ in
            onShuffle()
        }

        let repeatButton = CPNowPlayingRepeatButton { _ in
            onRepeat()
        }

        let starSymbol = isFavorite ? "star.fill" : "star"
        let starTint = isFavorite ? accentUIColor : UIColor.white
        let favoriteButton = CPNowPlayingImageButton(image: makeSymbolImage(starSymbol, tintColor: starTint)) { _ in
            onFavorite()
        }
        favoriteButton.isSelected = isFavorite

        return [shuffleButton, repeatButton, favoriteButton]
    }

    public static func configureSharedNowPlayingTemplate(
        observer: (any CPNowPlayingTemplateObserver)?,
        isShuffled: Bool,
        repeatMode: RepeatMode,
        isFavorite: Bool,
        onShuffle: @escaping () -> Void,
        onRepeat: @escaping () -> Void,
        onFavorite: @escaping () -> Void
    ) {
        let template = CPNowPlayingTemplate.shared
        template.isUpNextButtonEnabled = true
        template.upNextTitle = "Up Next"
        template.isAlbumArtistButtonEnabled = true
        template.updateNowPlayingButtons(
            buildNowPlayingButtons(
                isShuffled: isShuffled,
                repeatMode: repeatMode,
                isFavorite: isFavorite,
                onShuffle: onShuffle,
                onRepeat: onRepeat,
                onFavorite: onFavorite
            )
        )
        if let observer {
            template.add(observer)
        }
    }

    nonisolated public static func shouldAutoPushNowPlayingOnConnect(
        currentTrack: UniversalTrack?,
        isPlaying: Bool
    ) -> Bool {
        currentTrack != nil && isPlaying
    }
}

// MARK: - CarPlay Scene Delegate

public final class AuraCarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate, CPNowPlayingTemplateObserver {
    public var interfaceController: CPInterfaceController?
    private var cancellables = Set<AnyCancellable>()
    private var refreshWorkItem: DispatchWorkItem?

    public func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController
    ) {
        self.interfaceController = interfaceController
        Task { @MainActor in
            CarAudioConnectionMonitor.shared.setCarPlayConnected(true)
            self.configureNowPlayingAndRootTemplate()
            self.subscribeToStateUpdates()
        }
    }

    public func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnectInterfaceController interfaceController: CPInterfaceController
    ) {
        cancellables.removeAll()
        refreshWorkItem?.cancel()
        refreshWorkItem = nil
        CPNowPlayingTemplate.shared.remove(self)
        self.interfaceController = nil
        Task { @MainActor in
            CarAudioConnectionMonitor.shared.setCarPlayConnected(false)
        }
    }

    // MARK: - CPNowPlayingTemplateObserver

    public func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor in
            guard let interfaceController = self.interfaceController else { return }
            let player = UniversalAudioPlayerEngine.shared
            let upNextTemplate = AuraCarPlayTemplateBuilder.buildUpNextTemplate(
                currentTrack: player.currentTrack,
                upNextTracks: player.upNextQueue,
                isPlaying: player.isPlaying,
                onSelectQueueIndex: { index in
                    player.jumpToQueueIndex(index)
                }
            )
            interfaceController.pushTemplate(upNextTemplate, animated: true, completion: nil)
        }
    }

    public func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        Task { @MainActor in
            guard let interfaceController = self.interfaceController,
                  let artist = UniversalAudioPlayerEngine.shared.currentTrack?.artist else { return }
            let libraryTracks = PersistenceController.shared.libraryTracks.map { $0.toUniversalTrack() }
            let artistTemplate = AuraCarPlayTemplateBuilder.buildArtistTracksTemplate(
                artistName: artist,
                libraryTracks: libraryTracks,
                currentTrackID: UniversalAudioPlayerEngine.shared.currentTrack?.id,
                isPlaying: UniversalAudioPlayerEngine.shared.isPlaying,
                onSelectTrack: { [weak self] track, queue in
                    self?.playAndShowNowPlaying(track, queue: queue)
                }
            )
            interfaceController.pushTemplate(artistTemplate, animated: true, completion: nil)
        }
    }

    // MARK: - Private Coordination

    @MainActor
    private func configureNowPlayingAndRootTemplate() {
        refreshNowPlayingButtons(attachObserver: true)
        let rootTemplate = makeCurrentRootTabBarTemplate()
        let player = UniversalAudioPlayerEngine.shared
        let shouldPushNowPlaying = AuraCarPlayTemplateBuilder.shouldAutoPushNowPlayingOnConnect(
            currentTrack: player.currentTrack,
            isPlaying: player.isPlaying
        )
        interfaceController?.setRootTemplate(rootTemplate, animated: false) { [weak self] success, _ in
            guard success, shouldPushNowPlaying else { return }
            Task { @MainActor [weak self] in
                guard let ic = self?.interfaceController,
                      ic.topTemplate !== CPNowPlayingTemplate.shared else { return }
                ic.pushTemplate(CPNowPlayingTemplate.shared, animated: false, completion: nil)
            }
        }
    }

    @MainActor
    private func refreshNowPlayingButtons(attachObserver: Bool = false) {
        let player = UniversalAudioPlayerEngine.shared
        let isFav = player.currentTrack.map { PersistenceController.shared.isTrackFavorite($0.id) } ?? false
        AuraCarPlayTemplateBuilder.configureSharedNowPlayingTemplate(
            observer: attachObserver ? self : nil,
            isShuffled: player.isShuffled,
            repeatMode: player.repeatMode,
            isFavorite: isFav,
            onShuffle: {
                player.toggleShuffle()
            },
            onRepeat: {
                player.cycleRepeatMode()
            },
            onFavorite: { [weak self] in
                _ = player.handleRemoteLikeCommand()
                self?.refreshNowPlayingButtons()
            }
        )
    }

    @MainActor
    private func makeCurrentRootTabBarTemplate() -> CPTabBarTemplate {
        let persistence = PersistenceController.shared
        let player = UniversalAudioPlayerEngine.shared
        let libraryTracks = persistence.libraryTracks.filter(\.isInLibrary).map { $0.toUniversalTrack() }
        let favoriteTracks = persistence.libraryTracks
            .filter(\.isFavorite)
            .sorted { $0.addedAt > $1.addedAt }
            .map { $0.toUniversalTrack() }
        let recentTracks = resolveRecentTracks(persistence: persistence)
        let playlists = persistence.playlists
        var trackCounts: [String: Int] = [:]
        for pl in playlists {
            trackCounts[pl.playlistID] = PlaylistManager.shared.resolveTracks(for: pl).count
        }
        let downloadedCount = OfflineDownloadManager.shared.tasks.filter { $0.state == .completed }.count

        return AuraCarPlayTemplateBuilder.buildRootTabBarTemplate(
            recentTracks: recentTracks,
            favoriteTracks: favoriteTracks,
            libraryTracks: libraryTracks,
            playlists: playlists,
            playlistTrackCounts: trackCounts,
            downloadedCount: downloadedCount,
            radioStations: LiveRadioProvider.featuredStations,
            trendingTracks: MusicDiscoveryViewModel.shared.trendingFullStreamTracks,
            currentTrackID: player.currentTrack?.id,
            isPlaying: player.isPlaying,
            onSelectTrack: { [weak self] track, queue in
                self?.playAndShowNowPlaying(track, queue: queue)
            },
            onShuffleAll: { [weak self] in
                guard !libraryTracks.isEmpty else { return }
                let shuffled = libraryTracks.shuffled()
                if let first = shuffled.first {
                    self?.playAndShowNowPlaying(first, queue: shuffled)
                }
            },
            onSelectCategory: { [weak self] category in
                self?.pushLibraryCategory(category)
            },
            onSelectPlaylist: { [weak self] playlist in
                self?.pushPlaylistDetail(playlist)
            }
        )
    }

    @MainActor
    private func resolveRecentTracks(persistence: PersistenceController) -> [UniversalTrack] {
        var seen = Set<String>()
        var result: [UniversalTrack] = []
        let map = Dictionary(uniqueKeysWithValues: persistence.libraryTracks.map { ($0.trackID, $0.toUniversalTrack()) })
        for entry in persistence.recentHistory {
            if !seen.contains(entry.trackID), let found = map[entry.trackID] {
                seen.insert(entry.trackID)
                result.append(found)
            }
        }
        return result
    }

    @MainActor
    private func playAndShowNowPlaying(_ track: UniversalTrack, queue: [UniversalTrack]) {
        UniversalAudioPlayerEngine.shared.play(track, queue: queue)
        refreshNowPlayingButtons()
        if let ic = interfaceController, ic.topTemplate !== CPNowPlayingTemplate.shared {
            ic.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
        }
    }

    @MainActor
    private func pushPlaylistDetail(_ playlist: PersistedPlaylistEntity) {
        guard let ic = interfaceController else { return }
        let tracks = PlaylistManager.shared.resolveTracks(for: playlist)
        let player = UniversalAudioPlayerEngine.shared
        let template = AuraCarPlayTemplateBuilder.buildPlaylistDetailTemplate(
            playlistName: playlist.name,
            tracks: tracks,
            currentTrackID: player.currentTrack?.id,
            isPlaying: player.isPlaying,
            onSelectTrack: { [weak self] track, queue in
                self?.playAndShowNowPlaying(track, queue: queue)
            },
            onShufflePlaylist: { [weak self] list in
                let shuffled = list.shuffled()
                if let first = shuffled.first {
                    self?.playAndShowNowPlaying(first, queue: shuffled)
                }
            }
        )
        ic.pushTemplate(template, animated: true, completion: nil)
    }

    @MainActor
    private func pushLibraryCategory(_ category: AuraCarPlayLibraryCategory) {
        guard let ic = interfaceController else { return }
        let persistence = PersistenceController.shared
        let player = UniversalAudioPlayerEngine.shared
        let allTracks = persistence.libraryTracks.filter(\.isInLibrary).map { $0.toUniversalTrack() }

        switch category {
        case .playlists:
            var counts: [String: Int] = [:]
            for pl in persistence.playlists {
                counts[pl.playlistID] = PlaylistManager.shared.resolveTracks(for: pl).count
            }
            let template = AuraCarPlayTemplateBuilder.buildPlaylistsTemplate(
                playlists: persistence.playlists,
                trackCounts: counts,
                onSelectPlaylist: { [weak self] pl in self?.pushPlaylistDetail(pl) }
            )
            ic.pushTemplate(template, animated: true, completion: nil)

        case .favorites:
            let favs = persistence.libraryTracks.filter(\.isFavorite).sorted { $0.addedAt > $1.addedAt }.map { $0.toUniversalTrack() }
            let template = AuraCarPlayTemplateBuilder.buildTracksListTemplate(
                title: "Favourite Songs",
                tracks: favs,
                currentTrackID: player.currentTrack?.id,
                isPlaying: player.isPlaying,
                emptyTitle: "No Favourite Songs",
                emptySubtitle: "Star songs in AuraMusic to listen here.",
                onSelectTrack: { [weak self] track, queue in self?.playAndShowNowPlaying(track, queue: queue) }
            )
            ic.pushTemplate(template, animated: true, completion: nil)

        case .downloaded:
            let offlineTracks = OfflineDownloadManager.shared.tasks
                .filter { $0.state == .completed }
                .map(\.track)
            let template = AuraCarPlayTemplateBuilder.buildTracksListTemplate(
                title: "Downloaded",
                tracks: offlineTracks,
                currentTrackID: player.currentTrack?.id,
                isPlaying: player.isPlaying,
                emptyTitle: "No Downloads",
                emptySubtitle: "Download songs on iPhone for offline driving.",
                onSelectTrack: { [weak self] track, queue in self?.playAndShowNowPlaying(track, queue: queue) }
            )
            ic.pushTemplate(template, animated: true, completion: nil)

        case .artists:
            let grouped = Dictionary(grouping: allTracks, by: { $0.artist })
            let names = grouped.keys.sorted()
            let items: [CPListItem] = names.prefix(AuraCarPlayTemplateBuilder.maxListItemCount).map { artistName in
                let count = grouped[artistName]?.count ?? 0
                let item = CPListItem(text: artistName, detailText: "\(count) songs")
                item.accessoryType = .disclosureIndicator
                item.handler = { [weak self] _, completion in
                    let artistTemplate = AuraCarPlayTemplateBuilder.buildArtistTracksTemplate(
                        artistName: artistName,
                        libraryTracks: allTracks,
                        currentTrackID: player.currentTrack?.id,
                        isPlaying: player.isPlaying,
                        onSelectTrack: { [weak self] track, queue in self?.playAndShowNowPlaying(track, queue: queue) }
                    )
                    self?.interfaceController?.pushTemplate(artistTemplate, animated: true, completion: nil)
                    completion()
                }
                return item
            }
            let template = CPListTemplate(title: "Artists", sections: items.isEmpty ? [] : [CPListSection(items: items)])
            template.emptyViewTitleVariants = ["No Artists"]
            template.emptyViewSubtitleVariants = ["Add songs to your library on iPhone."]
            ic.pushTemplate(template, animated: true, completion: nil)

        case .albums:
            let grouped = Dictionary(grouping: allTracks, by: { $0.album })
            let names = grouped.keys.sorted()
            let items: [CPListItem] = names.prefix(AuraCarPlayTemplateBuilder.maxListItemCount).map { albumName in
                let albumTracks = grouped[albumName] ?? []
                let subtitle = albumTracks.first?.artist ?? "\(albumTracks.count) songs"
                let item = CPListItem(text: albumName, detailText: subtitle)
                item.accessoryType = .disclosureIndicator
                item.handler = { [weak self] _, completion in
                    let albumTemplate = AuraCarPlayTemplateBuilder.buildTracksListTemplate(
                        title: albumName,
                        tracks: albumTracks,
                        currentTrackID: player.currentTrack?.id,
                        isPlaying: player.isPlaying,
                        emptyTitle: "No Songs",
                        emptySubtitle: "This album has no songs.",
                        onSelectTrack: { [weak self] track, queue in self?.playAndShowNowPlaying(track, queue: queue) }
                    )
                    self?.interfaceController?.pushTemplate(albumTemplate, animated: true, completion: nil)
                    completion()
                }
                return item
            }
            let template = CPListTemplate(title: "Albums", sections: items.isEmpty ? [] : [CPListSection(items: items)])
            template.emptyViewTitleVariants = ["No Albums"]
            template.emptyViewSubtitleVariants = ["Add songs to your library on iPhone."]
            ic.pushTemplate(template, animated: true, completion: nil)

        case .songs:
            let template = AuraCarPlayTemplateBuilder.buildTracksListTemplate(
                title: "Songs",
                tracks: allTracks,
                currentTrackID: player.currentTrack?.id,
                isPlaying: player.isPlaying,
                emptyTitle: "No Songs",
                emptySubtitle: "Add songs to your library on iPhone.",
                onSelectTrack: { [weak self] track, queue in self?.playAndShowNowPlaying(track, queue: queue) }
            )
            ic.pushTemplate(template, animated: true, completion: nil)
        }
    }

    @MainActor
    private func subscribeToStateUpdates() {
        cancellables.removeAll()
        let player = UniversalAudioPlayerEngine.shared

        // Immediate Now Playing button state sync
        Publishers.CombineLatest3(player.$isShuffled, player.$repeatMode, player.$currentTrack)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _ in
                self?.refreshNowPlayingButtons()
            }
            .store(in: &cancellables)

        // Debounced root list refresh so CarPlay stays responsive and never floods template updates
        Publishers.Merge3(
            PersistenceController.shared.$libraryTracks.map { _ in () }.eraseToAnyPublisher(),
            PersistenceController.shared.$playlists.map { _ in () }.eraseToAnyPublisher(),
            player.$isPlaying.map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in
            self?.scheduleRootRefresh()
        }
        .store(in: &cancellables)
    }

    @MainActor
    private func scheduleRootRefresh() {
        refreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let ic = self.interfaceController, ic.rootTemplate is CPTabBarTemplate else { return }
            guard ic.topTemplate === ic.rootTemplate else { return }
            let updatedRoot = self.makeCurrentRootTabBarTemplate()
            ic.setRootTemplate(updatedRoot, animated: false, completion: nil)
        }
        refreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}
#endif
