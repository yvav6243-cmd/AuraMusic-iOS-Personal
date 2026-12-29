import AVFoundation
import CarPlay
import MediaPlayer
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import AuraMusic

final class AuraMusicCarAndBluetoothTests: XCTestCase {

    // MARK: - Helper Factory

    private func makeTrack(
        id: String,
        title: String = "Track",
        artist: String = "Artist",
        album: String = "Album",
        genre: String? = "Pop",
        provider: MusicProviderType = .youtubeMusic,
        duration: TimeInterval = 210
    ) -> UniversalTrack {
        UniversalTrack(
            provider: provider,
            providerTrackID: id,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            genre: genre,
            isStreamable: true
        )
    }

    // MARK: - 1–5. Car Route Detection, Settings Persistence & Lifecycle

    func testHyundaiModelNamesRecognizedAsHyundaiBluetoothAcrossAllBluetoothPorts() {
        let models = [
            "Hyundai Elantra", "HYUNDAI SONATA 2024", "Tucson Bluetooth",
            "Santa Fe Audio", "Creta", "Solaris BT", "Palisade", "Kona",
            "IONIQ 5", "Accent", "Venue", "Bayon", "Staria", "Veloster",
            "Avante", "Grandeur", "Azera", "i20", "i30", "i40",
            "Genesis G80", "Kia Sportage", "Bluelink Audio", "ccNC Media"
        ]
        let ports: [AVAudioSession.Port] = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE]

        for (idx, model) in models.enumerated() {
            let port = ports[idx % ports.count]
            let result = CarAudioConnectionMonitor.classifyRoute(
                outputs: [CarAudioRouteDescriptor(portTypeRaw: port.rawValue, portName: model)]
            )
            XCTAssertTrue(result.isCarConnected, "Expected \(model) on \(port.rawValue) to be detected as car")
            XCTAssertEqual(result.kind, .hyundaiBluetooth, "Expected \(model) to classify as .hyundaiBluetooth")
            XCTAssertEqual(result.displayName, model)
        }
    }

    func testGenericCarHeadUnitsAndCarPlayPortRecognizedWhileHeadphonesAreIgnored() {
        let carPlay = CarAudioConnectionMonitor.classifyRoute(
            outputs: [CarAudioRouteDescriptor(portTypeRaw: AVAudioSession.Port.carAudio.rawValue, portName: "")]
        )
        XCTAssertTrue(carPlay.isCarConnected)
        XCTAssertEqual(carPlay.kind, .carPlay)
        XCTAssertEqual(carPlay.displayName, "CarPlay")

        for name in ["My Car", "BT Audio", "BMW iDrive", "Toyota Multimedia", "MBUX 1234", "VW Radio", "Chery Tiggo"] {
            let res = CarAudioConnectionMonitor.classifyRoute(
                outputs: [CarAudioRouteDescriptor(portTypeRaw: AVAudioSession.Port.bluetoothA2DP.rawValue, portName: name)]
            )
            XCTAssertTrue(res.isCarConnected, "Expected generic car unit '\(name)' to be recognized")
            XCTAssertEqual(res.kind, .carBluetooth)
        }

        // Ordinary headphones, speakers, and words containing "car" as substring must NOT trigger Car Mode
        for nonCar in ["AirPods Pro", "Sony WH-1000XM5", "JBL Charge 5", "Carpet Speaker", "Scarlett Headphones", "Automatic Speaker"] {
            let res = CarAudioConnectionMonitor.classifyRoute(
                outputs: [CarAudioRouteDescriptor(portTypeRaw: AVAudioSession.Port.bluetoothA2DP.rawValue, portName: nonCar)]
            )
            XCTAssertFalse(res.isCarConnected, "Non-car device '\(nonCar)' must NOT trigger Car Mode")
            XCTAssertEqual(res.kind, .bluetoothAudio)
        }

        let speaker = CarAudioConnectionMonitor.classifyRoute(
            outputs: [CarAudioRouteDescriptor(portTypeRaw: AVAudioSession.Port.builtInSpeaker.rawValue, portName: "Speaker")]
        )
        XCTAssertFalse(speaker.isCarConnected)
        XCTAssertEqual(speaker.kind, .none)
        XCTAssertNil(speaker.displayName)
    }

    @MainActor
    func testCustomRememberedBluetoothDeviceAndTreatAnyBluetoothSettingsPersistInUserDefaults() throws {
        let suiteName = "AuraMusic.CarMonitorTest.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        suite.removePersistentDomain(forName: suiteName)
        defer { suite.removePersistentDomain(forName: suiteName) }

        let monitor = CarAudioConnectionMonitor(userDefaults: suite, observeSystemRouteChanges: false)
        monitor.autoLaunchCarModeOnCarBluetooth = false
        monitor.autoResumeOnCarBluetooth = true
        monitor.keepScreenAwakeInCarMode = false
        monitor.treatAnyBluetoothAsCar = true
        monitor.rememberCurrentBluetoothDeviceAsCar("MY-CUSTOM-HEADUNIT-01")

        XCTAssertTrue(monitor.isDeviceRememberedAsCar("my-custom-headunit-01"))

        let customMatch = CarAudioConnectionMonitor.classifyRoute(
            outputs: [CarAudioRouteDescriptor(portTypeRaw: AVAudioSession.Port.bluetoothA2DP.rawValue, portName: "my-custom-headunit-01")],
            customCarDeviceNames: monitor.customCarDeviceNames
        )
        XCTAssertTrue(customMatch.isCarConnected)
        XCTAssertEqual(customMatch.kind, .carBluetooth)

        // Fresh monitor reading from same suite simulates cold launch after update
        let reloaded = CarAudioConnectionMonitor(userDefaults: suite, observeSystemRouteChanges: false)
        XCTAssertFalse(reloaded.autoLaunchCarModeOnCarBluetooth)
        XCTAssertTrue(reloaded.autoResumeOnCarBluetooth)
        XCTAssertFalse(reloaded.keepScreenAwakeInCarMode)
        XCTAssertTrue(reloaded.treatAnyBluetoothAsCar)
        XCTAssertTrue(reloaded.isDeviceRememberedAsCar("MY-CUSTOM-HEADUNIT-01"))

        reloaded.removeRememberedCarDevice("MY-CUSTOM-HEADUNIT-01")
        XCTAssertFalse(reloaded.isDeviceRememberedAsCar("MY-CUSTOM-HEADUNIT-01"))
    }

    @MainActor
    func testCarBluetoothAutoLaunchBannerAndAutoDismissLifecycle() throws {
        let suiteName = "AuraMusic.CarLifecycle.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        suite.removePersistentDomain(forName: suiteName)
        defer { suite.removePersistentDomain(forName: suiteName) }

        let monitor = CarAudioConnectionMonitor(userDefaults: suite, observeSystemRouteChanges: false)
        let hyundai = [CarAudioRouteDescriptor(portTypeRaw: AVAudioSession.Port.bluetoothA2DP.rawValue, portName: "Hyundai Tucson")]
        let speaker = [CarAudioRouteDescriptor(portTypeRaw: AVAudioSession.Port.builtInSpeaker.rawValue, portName: "Speaker")]

        // Foreground + auto-launch enabled -> opens Car Mode automatically and dismisses on disconnect
        monitor.autoLaunchCarModeOnCarBluetooth = true
        monitor.evaluateAudioRoute(outputs: hyundai, isAppActive: true, notifyPlayerEngine: false)
        XCTAssertTrue(monitor.isCarConnected)
        XCTAssertEqual(monitor.connectionKind, .hyundaiBluetooth)
        XCTAssertTrue(monitor.isCarModePresented)
        XCTAssertFalse(monitor.showCarConnectedBanner)

        monitor.evaluateAudioRoute(outputs: speaker, isAppActive: true, notifyPlayerEngine: false)
        XCTAssertFalse(monitor.isCarConnected)
        XCTAssertFalse(monitor.isCarModePresented, "Auto-opened Car Mode MUST close cleanly when car disconnects")

        // Auto-launch disabled -> shows banner instead of hijacking screen
        monitor.autoLaunchCarModeOnCarBluetooth = false
        monitor.evaluateAudioRoute(outputs: hyundai, isAppActive: true, notifyPlayerEngine: false)
        XCTAssertFalse(monitor.isCarModePresented)
        XCTAssertTrue(monitor.showCarConnectedBanner)

        monitor.dismissCarBanner()
        XCTAssertFalse(monitor.showCarConnectedBanner)

        // Disconnect resets cleanly
        monitor.evaluateAudioRoute(outputs: speaker, isAppActive: true, notifyPlayerEngine: false)
        XCTAssertFalse(monitor.isCarConnected)
        XCTAssertFalse(monitor.showCarConnectedBanner)
    }

    @MainActor
    func testCarBluetoothManualOpenDoesNotAutoDismissOnDisconnect() throws {
        let suiteName = "AuraMusic.CarManual.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        suite.removePersistentDomain(forName: suiteName)
        defer { suite.removePersistentDomain(forName: suiteName) }

        let monitor = CarAudioConnectionMonitor(userDefaults: suite, observeSystemRouteChanges: false)
        let hyundai = [CarAudioRouteDescriptor(portTypeRaw: AVAudioSession.Port.bluetoothA2DP.rawValue, portName: "Hyundai Sonata")]
        let speaker = [CarAudioRouteDescriptor(portTypeRaw: AVAudioSession.Port.builtInSpeaker.rawValue, portName: "Speaker")]

        monitor.autoLaunchCarModeOnCarBluetooth = false
        monitor.openCarModeManually()
        XCTAssertTrue(monitor.isCarModePresented)

        monitor.evaluateAudioRoute(outputs: hyundai, isAppActive: true, notifyPlayerEngine: false)
        XCTAssertTrue(monitor.isCarConnected)
        XCTAssertTrue(monitor.isCarModePresented)

        monitor.evaluateAudioRoute(outputs: speaker, isAppActive: true, notifyPlayerEngine: false)
        XCTAssertFalse(monitor.isCarConnected)
        XCTAssertTrue(monitor.isCarModePresented, "Manually opened Car Mode MUST stay open until user taps Close")

        monitor.dismissCarMode()
        XCTAssertFalse(monitor.isCarModePresented)
    }

    // MARK: - 6–11. Hyundai Bluetooth AVRCP 1.6 Metadata & Remote Commands

    func testHyundaiAVRCPNowPlayingDictionaryPopulatesAllMetadataQueueIndexCountAndPersistentID() throws {
        let track = makeTrack(id: "AVRCP_01", title: "Blinding Lights", artist: "The Weeknd", album: "After Hours", genre: "Synth-Pop", duration: 200)
        let id1 = UniversalAudioPlayerEngine.stablePersistentID(for: track.id)
        let id2 = UniversalAudioPlayerEngine.stablePersistentID(for: track.id)
        let idOther = UniversalAudioPlayerEngine.stablePersistentID(for: "youtubeMusic:OTHER")
        XCTAssertEqual(id1, id2)
        XCTAssertNotEqual(id1, 0)
        XCTAssertNotEqual(id1, idOther)

        let img = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let artwork = MPMediaItemArtwork(boundsSize: img.size) { _ in img }

        let dict = UniversalAudioPlayerEngine.buildNowPlayingMetadataDictionary(
            track: track,
            effectiveArtwork: artwork,
            displayElapsed: 42.5,
            displayDuration: 200,
            isPlaying: true,
            queueIndex: 2,
            queueCount: 15
        )

        XCTAssertEqual(dict[MPMediaItemPropertyTitle] as? String, "Blinding Lights")
        XCTAssertEqual(dict[MPMediaItemPropertyArtist] as? String, "The Weeknd")
        XCTAssertEqual(dict[MPMediaItemPropertyAlbumTitle] as? String, "After Hours")
        XCTAssertEqual(dict[MPMediaItemPropertyGenre] as? String, "Synth-Pop")
        XCTAssertEqual((dict[MPMediaItemPropertyPersistentID] as? NSNumber)?.uint64Value, id1)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String, track.id)
        XCTAssertEqual(dict[MPNowPlayingInfoCollectionIdentifier] as? String, "After Hours")
        XCTAssertEqual(dict[MPMediaItemPropertyPlaybackDuration] as? Double ?? -1, 200, accuracy: 0.01)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? -1, 42.5, accuracy: 0.01)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? -1, 1.0, accuracy: 0.01)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double ?? -1, 1.0, accuracy: 0.01)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyMediaType] as? UInt, MPNowPlayingInfoMediaType.audio.rawValue)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, false)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int, 2)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, 15)
        XCTAssertNotNil(dict[MPMediaItemPropertyArtwork])
    }

    func testHyundaiAVRCPMetadataSanitizesEmptyStringsAndNeverFlashesPlaceholderArtwork() {
        let blankTrack = makeTrack(id: "BLANK_01", title: "   ", artist: "", album: "\n", genre: "  ", provider: .radio, duration: -5)
        let dict = UniversalAudioPlayerEngine.buildNowPlayingMetadataDictionary(
            track: blankTrack,
            effectiveArtwork: nil,
            displayElapsed: -10,
            displayDuration: -5,
            isPlaying: false,
            queueIndex: -3,
            queueCount: 0
        )

        XCTAssertEqual(dict[MPMediaItemPropertyTitle] as? String, "AuraMusic")
        XCTAssertEqual(dict[MPMediaItemPropertyArtist] as? String, "AuraMusic")
        XCTAssertEqual(dict[MPMediaItemPropertyAlbumTitle] as? String, "AuraMusic")
        XCTAssertEqual(dict[MPMediaItemPropertyGenre] as? String, "Music")
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? -1, 0.0, accuracy: 0.01)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? -1, 0.0, accuracy: 0.01)
        XCTAssertEqual(dict[MPMediaItemPropertyPlaybackDuration] as? Double ?? -1, 0.0, accuracy: 0.01)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int, 0)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, 1)
        XCTAssertNil(dict[MPMediaItemPropertyArtwork], "Must NEVER attach a synthetic placeholder artwork")
    }

    @MainActor
    func testRemoteCommandCenterEnablesAllCarSteeringWheelCommandsAndDisablesPodcastSkips() {
        _ = UniversalAudioPlayerEngine.shared
        let cc = MPRemoteCommandCenter.shared()

        XCTAssertTrue(cc.playCommand.isEnabled)
        XCTAssertTrue(cc.pauseCommand.isEnabled)
        XCTAssertTrue(cc.togglePlayPauseCommand.isEnabled)
        XCTAssertTrue(cc.stopCommand.isEnabled)
        XCTAssertTrue(cc.nextTrackCommand.isEnabled)
        XCTAssertTrue(cc.previousTrackCommand.isEnabled)
        XCTAssertTrue(cc.changePlaybackPositionCommand.isEnabled)
        XCTAssertTrue(cc.changeShuffleModeCommand.isEnabled)
        XCTAssertTrue(cc.changeRepeatModeCommand.isEnabled)

        XCTAssertFalse(cc.skipForwardCommand.isEnabled)
        XCTAssertFalse(cc.skipBackwardCommand.isEnabled)
        XCTAssertFalse(cc.seekForwardCommand.isEnabled)
        XCTAssertFalse(cc.seekBackwardCommand.isEnabled)
        XCTAssertFalse(cc.changePlaybackRateCommand.isEnabled)
    }

    @MainActor
    func testRemoteShuffleRepeatLikeAndStopCommandsSyncEngineAndCommandCenter() {
        let engine = UniversalAudioPlayerEngine.shared
        let persistence = PersistenceController.shared
        let cc = MPRemoteCommandCenter.shared()

        let t1 = makeTrack(id: "CMD_TEST_1", title: "Car Song 1")
        let t2 = makeTrack(id: "CMD_TEST_2", title: "Car Song 2")
        let t3 = makeTrack(id: "CMD_TEST_3", title: "Car Song 3")

        let origShuffle = engine.isShuffled
        let origRepeat = engine.repeatMode
        defer {
            engine.pause()
            engine.clearQueue()
            engine.applyRemoteShuffleMode(origShuffle ? .items : .off)
            engine.applyRemoteRepeatMode(origRepeat == .one ? .one : (origRepeat == .all ? .all : .off))
            persistence.removeTrackFromLibrary(t1.id)
        }

        engine.play(t1, queue: [t1, t2, t3])
        XCTAssertTrue(cc.likeCommand.isEnabled)

        engine.applyRemoteShuffleMode(.items)
        XCTAssertTrue(engine.isShuffled)
        XCTAssertEqual(cc.changeShuffleModeCommand.currentShuffleType, .items)

        engine.applyRemoteShuffleMode(.off)
        XCTAssertFalse(engine.isShuffled)
        XCTAssertEqual(cc.changeShuffleModeCommand.currentShuffleType, .off)

        engine.applyRemoteRepeatMode(.all)
        XCTAssertEqual(engine.repeatMode, .all)
        XCTAssertEqual(cc.changeRepeatModeCommand.currentRepeatType, .all)

        engine.applyRemoteRepeatMode(.one)
        XCTAssertEqual(engine.repeatMode, .one)
        XCTAssertEqual(cc.changeRepeatModeCommand.currentRepeatType, .one)

        engine.applyRemoteRepeatMode(.off)
        XCTAssertEqual(engine.repeatMode, .off)
        XCTAssertEqual(cc.changeRepeatModeCommand.currentRepeatType, .off)

        let wasFav = persistence.isTrackFavorite(t1.id)
        let toggledFav = engine.handleRemoteLikeCommand()
        XCTAssertEqual(toggledFav, !wasFav)
        XCTAssertEqual(cc.likeCommand.isActive, toggledFav)

        engine.handleRemoteStopCommand()
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
    }

    @MainActor
    func testQueueProgressionUpdatesNowPlayingQueueIndexAndCountForCarDisplay() throws {
        let engine = UniversalAudioPlayerEngine.shared
        let t1 = makeTrack(id: "Q_CAR_1", title: "One")
        let t2 = makeTrack(id: "Q_CAR_2", title: "Two")
        let t3 = makeTrack(id: "Q_CAR_3", title: "Three")
        let t4 = makeTrack(id: "Q_CAR_4", title: "Four")
        let origShuffle = engine.isShuffled

        defer {
            engine.pause()
            engine.clearQueue()
            if origShuffle { engine.applyRemoteShuffleMode(.items) }
        }

        engine.applyRemoteShuffleMode(.off)
        engine.play(t1, queue: [t1, t2, t3])
        let baseHistory = engine.playbackHistory.count
        let info1 = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(info1[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int, baseHistory)
        XCTAssertEqual(info1[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, baseHistory + 3)

        engine.addToQueue(t4)
        let infoAfterAdd = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(infoAfterAdd[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, baseHistory + 4)

        // Jump straight to index 1 (t3)
        engine.jumpToQueueIndex(1)
        XCTAssertEqual(engine.currentTrack?.id, t3.id)
        XCTAssertEqual(engine.upNextQueue.map(\.id), [t4.id])
        let infoAfterJump = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(infoAfterJump[MPMediaItemPropertyTitle] as? String, "Three")
        XCTAssertEqual(infoAfterJump[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, engine.playbackHistory.count + 2)
    }

    @MainActor
    func testCarBluetoothConnectedReassertsNowPlayingAndRespectsAutoResumeSetting() throws {
        let engine = UniversalAudioPlayerEngine.shared
        let track = makeTrack(id: "BT_CONN_01", title: "Drive Song", artist: "Hyundai Artist")
        defer {
            engine.pause()
            engine.clearQueue()
        }

        engine.play(track, queue: [track])
        engine.pause()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil

        // autoResume = false -> metadata must be re-published without forcing playback
        engine.handleCarBluetoothConnected(deviceName: "Hyundai Elantra", shouldAutoResume: false)
        XCTAssertFalse(engine.isPlaying)
        let republished = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(republished[MPMediaItemPropertyTitle] as? String, "Drive Song")
        XCTAssertEqual(republished[MPMediaItemPropertyArtist] as? String, "Hyundai Artist")

        // autoResume = true -> resumes playback automatically
        engine.handleCarBluetoothConnected(deviceName: "Hyundai Elantra", shouldAutoResume: true)
        XCTAssertTrue(engine.isPlaying)
    }

    // MARK: - 12–16. Apple CarPlay Template Builder & Now Playing Template Tests

    @MainActor
    func testCarPlayRootTabBarTemplateMatchesAppleMusicFourTabsAndSystemLimits() {
        let t1 = makeTrack(id: "CP_1", title: "Track 1", artist: "Artist A")
        let t2 = makeTrack(id: "CP_2", title: "Track 2", artist: "Artist B")
        let pl = PersistedPlaylistEntity(name: "Road Trip", orderedTrackIDs: [t1.id, t2.id])

        let tabBar = AuraCarPlayTemplateBuilder.buildRootTabBarTemplate(
            recentTracks: [t1],
            favoriteTracks: [t2],
            libraryTracks: [t1, t2],
            playlists: [pl],
            playlistTrackCounts: [pl.playlistID: 2],
            downloadedCount: 1,
            radioStations: LiveRadioProvider.featuredStations,
            trendingTracks: [t1],
            currentTrackID: t1.id,
            isPlaying: true,
            onSelectTrack: { _, _ in },
            onShuffleAll: {},
            onSelectCategory: { _ in },
            onSelectPlaylist: { _ in }
        )

        XCTAssertEqual(tabBar.templates.count, min(4, AuraCarPlayTemplateBuilder.maxTabCount))
        XCTAssertLessThanOrEqual(tabBar.templates.count, CPTabBarTemplate.maximumTabCount)
        XCTAssertEqual(tabBar.templates.map { $0.tabTitle }, ["Listen Now", "Library", "Playlists", "Radio"])
    }

    @MainActor
    func testCarPlayLibraryCategoriesAndPlaylistDetailDrillDownAndSelectionHandler() {
        var selectedCategories: [AuraCarPlayLibraryCategory] = []
        let lib = AuraCarPlayTemplateBuilder.buildLibraryTemplate(
            playlistCount: 3,
            favoriteCount: 5,
            downloadedCount: 2,
            artistCount: 4,
            albumCount: 4,
            songCount: 12,
            onSelectCategory: { selectedCategories.append($0) }
        )
        XCTAssertEqual(lib.title, "Library")
        let libItems = (lib.sections.first?.items ?? []).compactMap { $0 as? CPListItem }
        XCTAssertEqual(libItems.count, 6)
        XCTAssertEqual(libItems.map(\.text), ["Playlists", "Favourite Songs", "Downloaded", "Artists", "Albums", "Songs"])

        var completionCount = 0
        for item in libItems {
            item.handler?(item) { completionCount += 1 }
        }
        XCTAssertEqual(completionCount, 6)
        XCTAssertEqual(selectedCategories, AuraCarPlayLibraryCategory.allCases)

        let tracks = [makeTrack(id: "PL_1", title: "Highway"), makeTrack(id: "PL_2", title: "Night Drive")]
        var playedTrackID: String? = nil
        var shuffledCount = 0
        let detail = AuraCarPlayTemplateBuilder.buildPlaylistDetailTemplate(
            playlistName: "Road Trip",
            tracks: tracks,
            currentTrackID: tracks[0].id,
            isPlaying: true,
            onSelectTrack: { track, _ in playedTrackID = track.id },
            onShufflePlaylist: { _ in shuffledCount += 1 }
        )
        XCTAssertEqual(detail.title, "Road Trip")
        XCTAssertEqual(detail.sections.count, 2)
        let actionItems = detail.sections[0].items.compactMap { $0 as? CPListItem }
        XCTAssertEqual(actionItems.map(\.text), ["Play All", "Shuffle"])
        var actionCompleted = 0
        actionItems[0].handler?(actionItems[0]) { actionCompleted += 1 }
        actionItems[1].handler?(actionItems[1]) { actionCompleted += 1 }
        XCTAssertEqual(actionCompleted, 2)
        XCTAssertEqual(playedTrackID, tracks[0].id)
        XCTAssertEqual(shuffledCount, 1)

        let songItems = detail.sections[1].items.compactMap { $0 as? CPListItem }
        XCTAssertEqual(songItems.first?.isPlaying, true)
    }

    @MainActor
    func testCarPlayUpNextAndArtistTemplatesAndLargeLibrarySafetyClamping() {
        let manyTracks = (0..<250).map { i in
            makeTrack(id: "MANY_\(i)", title: "Song \(i)", artist: i % 2 == 0 ? "Target Artist" : "Other Artist")
        }

        let clampedList = AuraCarPlayTemplateBuilder.buildTracksListTemplate(
            title: "Songs",
            tracks: manyTracks,
            currentTrackID: nil,
            isPlaying: false,
            emptyTitle: "Empty",
            emptySubtitle: "None",
            onSelectTrack: { _, _ in }
        )
        let totalClampedItems = clampedList.sections.reduce(0) { $0 + $1.items.count }
        XCTAssertLessThanOrEqual(totalClampedItems, AuraCarPlayTemplateBuilder.maxListItemCount)

        let artistTemplate = AuraCarPlayTemplateBuilder.buildArtistTracksTemplate(
            artistName: "Target Artist",
            libraryTracks: manyTracks,
            currentTrackID: nil,
            isPlaying: false,
            onSelectTrack: { _, _ in }
        )
        XCTAssertEqual(artistTemplate.title, "Target Artist")
        let artistItems = (artistTemplate.sections.first?.items ?? []).compactMap { $0 as? CPListItem }
        XCTAssertTrue(artistItems.allSatisfy { $0.detailText == "Target Artist" })
        XCTAssertLessThanOrEqual(artistItems.count, AuraCarPlayTemplateBuilder.maxListItemCount)

        var jumpedIndex: Int? = nil
        let upNext = AuraCarPlayTemplateBuilder.buildUpNextTemplate(
            currentTrack: manyTracks[0],
            upNextTracks: Array(manyTracks[1...3]),
            isPlaying: true,
            onSelectQueueIndex: { jumpedIndex = $0 }
        )
        XCTAssertEqual(upNext.sections.count, 2)
        let nextItems = upNext.sections[1].items.compactMap { $0 as? CPListItem }
        XCTAssertEqual(nextItems.count, 3)
        var done = false
        nextItems[2].handler?(nextItems[2]) { done = true }
        XCTAssertTrue(done)
        XCTAssertEqual(jumpedIndex, 2)
    }

    @MainActor
    func testCarPlayRadioTemplateIncludesLiveStationsAndPlayableTracks() {
        var selectedTrack: UniversalTrack? = nil
        let trending = [makeTrack(id: "TREND_1", title: "Top Hit", artist: "Star")]
        let radio = AuraCarPlayTemplateBuilder.buildRadioTemplate(
            stations: LiveRadioProvider.featuredStations,
            trendingTracks: trending,
            currentTrackID: nil,
            isPlaying: false,
            onSelectTrack: { track, _ in selectedTrack = track }
        )

        XCTAssertEqual(radio.title, "Radio")
        XCTAssertEqual(radio.tabTitle, "Radio")
        XCTAssertEqual(radio.sections.count, 2)
        let firstStationItem = radio.sections[0].items.first as? CPListItem
        XCTAssertNotNil(firstStationItem)
        XCTAssertTrue(firstStationItem?.detailText?.hasPrefix("LIVE • ") == true)
        var completed = false
        firstStationItem?.handler?(firstStationItem!) { completed = true }
        XCTAssertTrue(completed)
        XCTAssertEqual(selectedTrack?.provider, .radio)
    }

    @MainActor
    func testCarPlayNowPlayingTemplateButtonsAndObserverConfiguration() {
        let buttons = AuraCarPlayTemplateBuilder.buildNowPlayingButtons(
            isShuffled: true,
            repeatMode: .all,
            isFavorite: true,
            onShuffle: {},
            onRepeat: {},
            onFavorite: {}
        )
        XCTAssertEqual(buttons.count, 3)
        XCTAssertTrue(buttons[0] is CPNowPlayingShuffleButton)
        XCTAssertTrue(buttons[0].isEnabled)
        XCTAssertTrue(buttons[1] is CPNowPlayingRepeatButton)
        XCTAssertTrue(buttons[1].isEnabled)
        XCTAssertTrue(buttons[2] is CPNowPlayingImageButton)
        XCTAssertTrue(buttons[2].isSelected)

        let inactiveButtons = AuraCarPlayTemplateBuilder.buildNowPlayingButtons(
            isShuffled: false,
            repeatMode: .off,
            isFavorite: false,
            onShuffle: {},
            onRepeat: {},
            onFavorite: {}
        )
        XCTAssertFalse(inactiveButtons[2].isSelected)

        AuraCarPlayTemplateBuilder.configureSharedNowPlayingTemplate(
            observer: nil,
            isShuffled: false,
            repeatMode: .off,
            isFavorite: false,
            onShuffle: {},
            onRepeat: {},
            onFavorite: {}
        )
        let shared = CPNowPlayingTemplate.shared
        XCTAssertTrue(shared.isUpNextButtonEnabled)
        XCTAssertEqual(shared.upNextTitle, "Up Next")
        XCTAssertTrue(shared.isAlbumArtistButtonEnabled)
        XCTAssertEqual(shared.nowPlayingButtons.count, 3)
    }

    // MARK: - 17–18. Info.plist Scene Manifest, Entitlements & Car Mode UI Tests

    func testCarPlayInfoPlistSceneManifestAndEntitlementsFileAreValidAndSwiftUISafe() throws {
        let manifest = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any])
        XCTAssertEqual(manifest["UIApplicationSupportsMultipleScenes"] as? Bool, true)

        let configs = try XCTUnwrap(manifest["UISceneConfigurations"] as? [String: Any])
        XCTAssertNil(
            configs["UIWindowSceneSessionRoleApplication"],
            "SwiftUI @main WindowGroup must manage the iPhone scene natively without UIWindowSceneSessionRoleApplication"
        )

        let carPlayConfigs = try XCTUnwrap(configs["CPTemplateApplicationSceneSessionRoleApplication"] as? [[String: Any]])
        let first = try XCTUnwrap(carPlayConfigs.first)
        XCTAssertEqual(first["UISceneClassName"] as? String, "CPTemplateApplicationScene")
        XCTAssertEqual(first["UISceneConfigurationName"] as? String, "CarPlayConfiguration")
        let delegateName = try XCTUnwrap(first["UISceneDelegateClassName"] as? String)
        XCTAssertTrue(delegateName.hasSuffix("AuraCarPlaySceneDelegate"), "Unexpected CarPlay delegate name: \(delegateName)")
        XCTAssertNotNil(NSClassFromString(delegateName), "Runtime class \(delegateName) MUST exist in AuraMusic binary")

        let bgModes = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])
        XCTAssertTrue(bgModes.contains("audio"))
    }

    @MainActor
    func testAppleMusicCarModeLayoutMetricsIdleTimerAndLiveHostingRenderAcrossPortraitAndLandscape() {
        // 1. Touch-target ergonomics across SE portrait, Pro portrait, and Hyundai widescreen landscape
        let se = CarModeLayoutMetrics.compute(for: CGSize(width: 375, height: 667))
        XCTAssertFalse(se.isWidescreen)
        XCTAssertGreaterThanOrEqual(se.primaryPlayButtonSize, 72)
        XCTAssertGreaterThanOrEqual(se.skipButtonSize, 56)
        XCTAssertGreaterThanOrEqual(se.listRowMinHeight, 66)

        let pro = CarModeLayoutMetrics.compute(for: CGSize(width: 393, height: 852))
        XCTAssertFalse(pro.isWidescreen)
        XCTAssertGreaterThanOrEqual(pro.primaryPlayButtonSize, 80)

        let wide = CarModeLayoutMetrics.compute(for: CGSize(width: 852, height: 393))
        XCTAssertTrue(wide.isWidescreen)
        XCTAssertGreaterThanOrEqual(wide.primaryPlayButtonSize, 72)
        XCTAssertGreaterThanOrEqual(wide.skipButtonSize, 56)
        XCTAssertGreaterThanOrEqual(wide.artworkSize, 150)

        // 2. Idle timer coordination: Car Mode awake in foreground, auto-lock restored in background or closed
        XCTAssertTrue(
            AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(
                isPlayerExpanded: false,
                activeOverlayTab: .none,
                hasCurrentTrack: false,
                isAppActive: true,
                isCarModePresented: true,
                keepScreenAwakeInCarMode: true
            )
        )
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(
                isPlayerExpanded: false,
                activeOverlayTab: .none,
                hasCurrentTrack: false,
                isAppActive: true,
                isCarModePresented: true,
                keepScreenAwakeInCarMode: false
            )
        )
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(
                isPlayerExpanded: false,
                activeOverlayTab: .none,
                hasCurrentTrack: false,
                isAppActive: false,
                isCarModePresented: true,
                keepScreenAwakeInCarMode: true
            )
        )

        // 3. Live UIHostingController layout pass for all 4 Car Mode tabs in portrait and landscape
        for tab in CarModeTab.allCases {
            for size in [CGSize(width: 393, height: 852), CGSize(width: 852, height: 393)] {
                let host = UIHostingController(rootView: AppleMusicCarModeView(initialTab: tab))
                host.view.frame = CGRect(origin: .zero, size: size)
                host.view.setNeedsLayout()
                host.view.layoutIfNeeded()
                XCTAssertEqual(host.view.bounds.size.width, size.width, accuracy: 0.5)
                XCTAssertEqual(host.view.bounds.size.height, size.height, accuracy: 0.5)
            }
        }
    }
}
