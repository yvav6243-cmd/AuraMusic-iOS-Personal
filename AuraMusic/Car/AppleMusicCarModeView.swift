import Foundation
import SwiftUI

// MARK: - Car Mode Tabs & Responsive Layout Metrics

public enum CarModeTab: String, CaseIterable, Identifiable, Sendable {
    case nowPlaying = "Сейчас"
    case listenNow = "Главная"
    case library = "Медиатека"
    case upNext = "Далее"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .nowPlaying: return "play.circle.fill"
        case .listenNow: return "house.fill"
        case .library: return "play.square.stack.fill"
        case .upNext: return "list.bullet"
        }
    }
}

public enum CarLibraryFilter: String, CaseIterable, Identifiable, Sendable {
    case playlists = "Плейлисты"
    case favorites = "Избранное"
    case downloaded = "Скачанные"
    case allSongs = "Все песни"

    public var id: String { rawValue }
}

public struct CarModeLayoutMetrics: Equatable, Sendable {
    public let isWidescreen: Bool
    public let artworkSize: CGFloat
    public let primaryPlayButtonSize: CGFloat
    public let skipButtonSize: CGFloat
    public let secondaryActionButtonHeight: CGFloat
    public let listRowMinHeight: CGFloat

    public static func compute(for size: CGSize) -> CarModeLayoutMetrics {
        let width = max(size.width, 320)
        let height = max(size.height, 320)
        let isWidescreen = width > height * 1.15

        if isWidescreen {
            let maxArt = min(height * 0.56, width * 0.34)
            return CarModeLayoutMetrics(
                isWidescreen: true,
                artworkSize: max(150, min(280, maxArt)),
                primaryPlayButtonSize: max(72, min(86, height * 0.19)),
                skipButtonSize: max(56, min(68, height * 0.15)),
                secondaryActionButtonHeight: 48,
                listRowMinHeight: 66
            )
        } else {
            let maxArt = min(width - 64, height * 0.36)
            return CarModeLayoutMetrics(
                isWidescreen: false,
                artworkSize: max(180, min(330, maxArt)),
                primaryPlayButtonSize: width < 385 ? 74 : 84,
                skipButtonSize: width < 385 ? 58 : 66,
                secondaryActionButtonHeight: 50,
                listRowMinHeight: 68
            )
        }
    }
}

// MARK: - Isolated 60 FPS Car Mode Progress Bar

private struct CarModeProgressBarView: View {
    @ObservedObject private var clock: PlaybackClock = .shared
    @ObservedObject private var player: UniversalAudioPlayerEngine = .shared
    let track: UniversalTrack

    var body: some View {
        let rawDuration = clock.duration > 0 ? clock.duration : max(track.duration, 1)
        let bounds = player.displayPlaybackBounds(for: rawDuration)
        let total = max(bounds.duration, 1)
        let elapsed = max(0, min(total, player.displayPlaybackTime(rawTime: clock.currentTime, rawDuration: rawDuration)))
        let fraction = total > 0 ? CGFloat(elapsed / total) : 0

        VStack(spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: 8)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(8, geo.size.width * fraction), height: 8)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onEnded { value in
                            let ratio = max(0, min(1, value.location.x / max(geo.size.width, 1)))
                            player.seek(to: bounds.start + Double(ratio) * total)
                        }
                )
            }
            .frame(height: 22)

            HStack {
                Text(track.provider == .radio ? "LIVE" : TrackTrimRange.formatClock(elapsed))
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.82))
                Spacer()
                if track.provider != .radio {
                    Text("-" + TrackTrimRange.formatClock(max(0, total - elapsed)))
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.82))
                }
            }
        }
    }
}

// MARK: - Apple Music-Style In-App Car Mode View

public struct AppleMusicCarModeView: View {
    @ObservedObject private var player: UniversalAudioPlayerEngine = .shared
    @ObservedObject private var persistence: PersistenceController = .shared
    @ObservedObject private var carMonitor: CarAudioConnectionMonitor = .shared
    @ObservedObject private var downloadManager: OfflineDownloadManager = .shared
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTab: CarModeTab
    @State private var libraryFilter: CarLibraryFilter = .playlists
    @State private var backdropImage: UIImage?

    public init(initialTab: CarModeTab = .nowPlaying) {
        self._selectedTab = State(initialValue: initialTab)
    }

    private var libraryTracks: [UniversalTrack] {
        persistence.libraryTracks.filter(\.isInLibrary).map { $0.toUniversalTrack() }
    }

    private var favoriteTracks: [UniversalTrack] {
        persistence.libraryTracks
            .filter(\.isFavorite)
            .sorted { $0.addedAt > $1.addedAt }
            .map { $0.toUniversalTrack() }
    }

    private var downloadedTracks: [UniversalTrack] {
        downloadManager.tasks.filter { $0.state == .completed }.map(\.track)
    }

    private var recentlyPlayedTracks: [UniversalTrack] {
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

    private var currentArtworkURL: URL? {
        guard let track = player.currentTrack else { return nil }
        return persistence.effectiveArtworkURL(for: track) ?? track.artworkURL
    }

    public var body: some View {
        GeometryReader { geo in
            let metrics = CarModeLayoutMetrics.compute(for: geo.size)

            ZStack {
                carBackdropLayer

                VStack(spacing: 0) {
                    topStatusBar

                    Group {
                        switch selectedTab {
                        case .nowPlaying:
                            nowPlayingContent(metrics: metrics)
                        case .listenNow:
                            listenNowContent(metrics: metrics)
                        case .library:
                            libraryContent(metrics: metrics)
                        case .upNext:
                            upNextContent(metrics: metrics)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    bottomCarTabBar
                }
                .padding(.horizontal, metrics.isWidescreen ? 24 : 18)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .preferredColorScheme(.dark)
        .task(id: currentArtworkURL) {
            guard let url = currentArtworkURL else {
                backdropImage = nil
                return
            }
            if let mem = ArtworkCacheManager.shared.cachedImageSynchronously(for: url) {
                backdropImage = mem
            } else {
                backdropImage = await ArtworkCacheManager.shared.image(for: url)
            }
        }
    }

    // MARK: - Backdrop

    private var carBackdropLayer: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.08, green: 0.08, blue: 0.12),
                    Color(red: 0.03, green: 0.03, blue: 0.05)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if let backdropImage {
                Image(uiImage: backdropImage)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 56)
                    .opacity(0.48)
                    .ignoresSafeArea()
            }

            Color.black.opacity(0.48)
                .ignoresSafeArea()
        }
    }

    // MARK: - Top Bar

    private var topStatusBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Circle()
                    .fill(carMonitor.isCarConnected ? Color.green : Color.white.opacity(0.45))
                    .frame(width: 9, height: 9)
                Image(systemName: "car.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(carMonitor.isCarConnected ? Color.green : .white)
                Text(carStatusTitle)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 42)
            .background(Capsule().fill(Color.white.opacity(0.14)))

            Spacer()

            AirPlayRoutePickerButton(tintColor: .white)
                .frame(width: 46, height: 46)
                .background(Circle().fill(Color.white.opacity(0.14)))

            Button {
                carMonitor.dismissCarMode()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(Color.white.opacity(0.18)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Закрыть режим авто")
        }
        .padding(.bottom, 10)
    }

    private var carStatusTitle: String {
        if let name = carMonitor.connectedDeviceName, carMonitor.isCarConnected {
            return name
        }
        if let bt = carMonitor.activeBluetoothDeviceName {
            return bt
        }
        return "Режим авто"
    }

    // MARK: - Tab 1: Now Playing

    private func nowPlayingContent(metrics: CarModeLayoutMetrics) -> some View {
        Group {
            if let track = player.currentTrack {
                if metrics.isWidescreen {
                    HStack(spacing: 28) {
                        AuraArtworkView(
                            url: currentArtworkURL,
                            size: metrics.artworkSize,
                            cornerRadius: 20,
                            isPlayingElevated: player.isPlaying
                        )
                        .equatable()

                        VStack(spacing: 14) {
                            nowPlayingMetadata(track: track, alignment: .leading)
                            CarModeProgressBarView(track: track)
                            primaryTransportControls(metrics: metrics)
                            secondaryActionRow(track: track, metrics: metrics)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .padding(.vertical, 6)
                } else {
                    VStack(spacing: 20) {
                        Spacer(minLength: 4)

                        AuraArtworkView(
                            url: currentArtworkURL,
                            size: metrics.artworkSize,
                            cornerRadius: 22,
                            isPlayingElevated: player.isPlaying
                        )
                        .equatable()

                        nowPlayingMetadata(track: track, alignment: .center)

                        CarModeProgressBarView(track: track)
                            .padding(.horizontal, 4)

                        primaryTransportControls(metrics: metrics)

                        secondaryActionRow(track: track, metrics: metrics)

                        Spacer(minLength: 4)
                    }
                }
            } else {
                emptyCarNowPlayingView(metrics: metrics)
            }
        }
    }

    private func nowPlayingMetadata(track: UniversalTrack, alignment: HorizontalAlignment) -> some View {
        let queueIndex = player.playbackHistory.count + 1
        let queueCount = player.playbackHistory.count + 1 + player.upNextQueue.count
        return VStack(alignment: alignment, spacing: 5) {
            Text(track.title)
                .font(.system(size: 27, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .multilineTextAlignment(alignment == .center ? .center : .leading)

            Text(track.artist)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Text("Трек \(queueIndex) из \(queueCount)")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(AuraTheme.accentPink)
        }
        .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
    }

    private func primaryTransportControls(metrics: CarModeLayoutMetrics) -> some View {
        HStack(spacing: metrics.isWidescreen ? 28 : 34) {
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.skipToPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: metrics.skipButtonSize * 0.44, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: metrics.skipButtonSize, height: metrics.skipButtonSize)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Предыдущий трек")

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: metrics.primaryPlayButtonSize * 0.44, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: metrics.primaryPlayButtonSize, height: metrics.primaryPlayButtonSize)
                    .background(Circle().fill(Color.white))
                    .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "Пауза" : "Воспроизвести")

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.skipToNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: metrics.skipButtonSize * 0.44, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: metrics.skipButtonSize, height: metrics.skipButtonSize)
                    .background(Circle().fill(Color.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Следующий трек")
        }
    }

    private func secondaryActionRow(track: UniversalTrack, metrics: CarModeLayoutMetrics) -> some View {
        let isFav = persistence.isTrackFavorite(track.id)
        return HStack(spacing: 12) {
            Button {
                persistence.toggleFavorite(track)
                player.syncRemoteCommandCenterStates()
            } label: {
                Label(isFav ? "В избранном" : "В избранное", systemImage: isFav ? "star.fill" : "star")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(isFav ? AuraTheme.accentPink : .white)
                    .frame(maxWidth: .infinity, minHeight: metrics.secondaryActionButtonHeight)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(isFav ? 0.22 : 0.12)))
            }
            .buttonStyle(.plain)

            Button {
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(player.isShuffled ? AuraTheme.accentPink : .white)
                    .frame(width: 62, height: metrics.secondaryActionButtonHeight)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(player.isShuffled ? 0.24 : 0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Перемешать")

            Button {
                player.cycleRepeatMode()
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(player.repeatMode != .off ? AuraTheme.accentPink : .white)
                    .frame(width: 62, height: metrics.secondaryActionButtonHeight)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(player.repeatMode != .off ? 0.24 : 0.12)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Повтор")
        }
    }

    private func emptyCarNowPlayingView(metrics: CarModeLayoutMetrics) -> some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "car.front.waves.up.fill")
                .font(.system(size: 64, weight: .semibold))
                .foregroundStyle(AuraTheme.accentPink)
            Text("Готово к поездке")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(.white)
            Text("Выберите плейлист или нажмите большую кнопку ниже")
                .font(.system(size: 16))
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)

            VStack(spacing: 12) {
                Button {
                    let list = libraryTracks.shuffled()
                    if let first = list.first {
                        player.play(first, queue: list)
                    } else {
                        selectedTab = .listenNow
                    }
                } label: {
                    Label("Перемешать медиатеку", systemImage: "shuffle")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(AuraTheme.accentPink))
                }
                .buttonStyle(.plain)

                Button {
                    if let first = favoriteTracks.first {
                        player.play(first, queue: favoriteTracks)
                    } else {
                        selectedTab = .library
                    }
                } label: {
                    Label("Избранные песни", systemImage: "star.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.16)))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            Spacer()
        }
    }

    // MARK: - Tab 2: Listen Now

    private func listenNowContent(metrics: CarModeLayoutMetrics) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    spacing: 12
                ) {
                    carQuickCard(title: "Избранное", subtitle: "\(favoriteTracks.count) треков", symbol: "star.fill", color: AuraTheme.accentPink) {
                        if let first = favoriteTracks.first {
                            player.play(first, queue: favoriteTracks)
                            selectedTab = .nowPlaying
                        } else {
                            libraryFilter = .favorites
                            selectedTab = .library
                        }
                    }
                    carQuickCard(title: "Скачанные", subtitle: "\(downloadedTracks.count) офлайн", symbol: "arrow.down.circle.fill", color: .blue) {
                        if let first = downloadedTracks.first {
                            player.play(first, queue: downloadedTracks)
                            selectedTab = .nowPlaying
                        } else {
                            libraryFilter = .downloaded
                            selectedTab = .library
                        }
                    }
                    carQuickCard(title: "Радио", subtitle: "Прямой эфир", symbol: "dot.radiowaves.left.and.right", color: .purple) {
                        let stations = LiveRadioProvider.featuredStations.map { $0.asUniversalTrack() }
                        if let first = stations.first {
                            player.play(first, queue: stations)
                            selectedTab = .nowPlaying
                        }
                    }
                    carQuickCard(title: "Перемешать всё", subtitle: "\(libraryTracks.count) треков", symbol: "shuffle", color: .orange) {
                        let shuffled = libraryTracks.shuffled()
                        if let first = shuffled.first {
                            player.play(first, queue: shuffled)
                            selectedTab = .nowPlaying
                        }
                    }
                }

                if !recentlyPlayedTracks.isEmpty {
                    Text("Недавно прослушанные")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                    VStack(spacing: 10) {
                        ForEach(recentlyPlayedTracks.prefix(10)) { track in
                            carTrackRow(track: track, queue: recentlyPlayedTracks, metrics: metrics) {
                                player.play(track, queue: recentlyPlayedTracks)
                                selectedTab = .nowPlaying
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 8)
        }
    }

    private func carQuickCard(title: String, subtitle: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(color.opacity(0.9)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 3: Library

    private func libraryContent(metrics: CarModeLayoutMetrics) -> some View {
        VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(CarLibraryFilter.allCases) { filter in
                        let active = (libraryFilter == filter)
                        Button {
                            libraryFilter = filter
                        } label: {
                            Text(filter.rawValue)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18)
                                .frame(minHeight: 48)
                                .background(Capsule().fill(active ? AuraTheme.accentPink : Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            ScrollView {
                VStack(spacing: 10) {
                    switch libraryFilter {
                    case .playlists:
                        if persistence.playlists.isEmpty {
                            carEmptyListMessage("Нет плейлистов", subtitle: "Создайте плейлисты в AuraMusic")
                        } else {
                            ForEach(persistence.playlists, id: \.playlistID) { playlist in
                                let tracks = PlaylistManager.shared.resolveTracks(for: playlist)
                                Button {
                                    if let first = tracks.first {
                                        player.play(first, queue: tracks)
                                        selectedTab = .nowPlaying
                                    }
                                } label: {
                                    HStack(spacing: 14) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .fill(AuraTheme.accentPink.opacity(0.28))
                                                .frame(width: 56, height: 56)
                                            Image(systemName: playlist.isSmartPlaylist ? "sparkles" : "music.note.list")
                                                .font(.system(size: 22, weight: .bold))
                                                .foregroundStyle(.white)
                                        }
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(playlist.name)
                                                .font(.system(size: 18, weight: .bold))
                                                .foregroundStyle(.white)
                                                .lineLimit(1)
                                            Text("\(tracks.count) треков")
                                                .font(.system(size: 14))
                                                .foregroundStyle(.white.opacity(0.72))
                                        }
                                        Spacer()
                                        Image(systemName: "play.circle.fill")
                                            .font(.system(size: 28))
                                            .foregroundStyle(AuraTheme.accentPink)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(minHeight: metrics.listRowMinHeight)
                                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.10)))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                    case .favorites:
                        if favoriteTracks.isEmpty {
                            carEmptyListMessage("Нет избранных песен", subtitle: "Отметьте треки звёздочкой ★")
                        } else {
                            ForEach(favoriteTracks) { track in
                                carTrackRow(track: track, queue: favoriteTracks, metrics: metrics) {
                                    player.play(track, queue: favoriteTracks)
                                    selectedTab = .nowPlaying
                                }
                            }
                        }

                    case .downloaded:
                        if downloadedTracks.isEmpty {
                            carEmptyListMessage("Нет скачанных песен", subtitle: "Скачайте треки для дороги без интернета")
                        } else {
                            ForEach(downloadedTracks) { track in
                                carTrackRow(track: track, queue: downloadedTracks, metrics: metrics) {
                                    player.play(track, queue: downloadedTracks)
                                    selectedTab = .nowPlaying
                                }
                            }
                        }

                    case .allSongs:
                        if libraryTracks.isEmpty {
                            carEmptyListMessage("Медиатека пуста", subtitle: "Добавьте песни в AuraMusic")
                        } else {
                            ForEach(libraryTracks) { track in
                                carTrackRow(track: track, queue: libraryTracks, metrics: metrics) {
                                    player.play(track, queue: libraryTracks)
                                    selectedTab = .nowPlaying
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Tab 4: Up Next

    private func upNextContent(metrics: CarModeLayoutMetrics) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let current = player.currentTrack {
                    Text("Сейчас играет")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white.opacity(0.75))
                    carTrackRow(track: current, queue: [current] + player.upNextQueue, metrics: metrics) {
                        selectedTab = .nowPlaying
                    }
                }

                Text("Далее в очереди (\(player.upNextQueue.count))")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.top, 4)

                if player.upNextQueue.isEmpty {
                    carEmptyListMessage("Очередь пуста", subtitle: "Выберите плейлист на вкладке Главная или Медиатека")
                } else {
                    ForEach(Array(player.upNextQueue.enumerated()), id: \.offset) { index, track in
                        carTrackRow(track: track, queue: player.upNextQueue, metrics: metrics) {
                            player.jumpToQueueIndex(index)
                            selectedTab = .nowPlaying
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }

    private func carTrackRow(track: UniversalTrack, queue: [UniversalTrack], metrics: CarModeLayoutMetrics, action: @escaping () -> Void) -> some View {
        let isActive = (player.currentTrack?.id == track.id)
        return Button(action: action) {
            HStack(spacing: 14) {
                AuraArtworkView(
                    url: persistence.effectiveArtworkURL(for: track) ?? track.artworkURL,
                    size: 54,
                    cornerRadius: 10
                )
                .equatable()

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(isActive ? AuraTheme.accentPink : .white)
                        .lineLimit(1)
                    Text(track.artist)
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: isActive && player.isPlaying ? "waveform" : "play.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(isActive ? AuraTheme.accentPink : .white.opacity(0.75))
            }
            .padding(.horizontal, 12)
            .frame(minHeight: metrics.listRowMinHeight)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(isActive ? 0.18 : 0.09))
            )
        }
        .buttonStyle(.plain)
    }

    private func carEmptyListMessage(_ title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Text(title)
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(.white)
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.68))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 42)
    }

    // MARK: - Bottom Car Tab Bar

    private var bottomCarTabBar: some View {
        HStack(spacing: 8) {
            ForEach(CarModeTab.allCases) { tab in
                let active = (selectedTab == tab)
                Button {
                    selectedTab = tab
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 20, weight: .semibold))
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(active ? AuraTheme.accentPink : .white.opacity(0.72))
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(active ? Color.white.opacity(0.16) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.white.opacity(0.10))
        )
        .padding(.top, 8)
    }
}
