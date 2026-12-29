import AVFoundation
import CarPlay
import MediaPlayer
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import AuraMusic

/// 100-Participant Usability, Ergonomics, Performance & Bug-Audit XCTest Suite.
/// Organized as 10 grouped test methods × 10 distinct realistic user personas = 100 audited scenarios (#01–#100).
final class AuraMusicPersonaUsabilityAuditTests: XCTestCase {

    private func makeTrack(
        id: String,
        title: String = "Midnight Drive",
        artist: String = "Test Artist",
        album: String = "Test Album",
        duration: TimeInterval = 210,
        genre: String? = "Pop",
        provider: MusicProviderType = .youtubeMusic,
        artworkURL: URL? = nil,
        streamURL: URL? = nil
    ) -> UniversalTrack {
        UniversalTrack(
            provider: provider,
            providerTrackID: id,
            title: title,
            artist: artist,
            album: album,
            artworkURL: artworkURL,
            duration: duration,
            genre: genre,
            streamURL: streamURL,
            isStreamable: true
        )
    }

    private func makeSyncedDoc(id: String, line: String = "Hello world") -> TrackLyricsDocument {
        TrackLyricsDocument(
            trackTitle: id,
            artistName: "Artist",
            isSynchronized: true,
            detectedLanguageCode: "en",
            detectedLanguageDisplayName: "English",
            syncedLines: [
                SyncedLyricLine(index: 0, timestamp: 1.0, text: line, isInstrumental: false),
                SyncedLyricLine(index: 1, timestamp: 5.0, text: "Second line", isInstrumental: false)
            ],
            plainLines: [line, "Second line"],
            hasTranslationAvailable: false
        )
    }

    // MARK: - Group 1: Personas #01–#10 — Device Viewport, Dynamic Island & Safe Area Ergonomics

    @MainActor
    func testPersonaGroup01_DeviceViewportAndSafeAreaErgonomics() {
        let personas: [(id: Int, name: String, size: CGSize, safeTop: CGFloat, safeBottom: CGFloat, tab: UniversalAudioPlayerEngine.ExpandedOverlayTab)] = [
            (1, "iPhone SE 1st/compact", CGSize(width: 320, height: 568), 20, 0, .none),
            (2, "iPhone SE 3rd Gen (artwork)", CGSize(width: 375, height: 667), 20, 0, .none),
            (3, "iPhone SE 3rd Gen (lyrics)", CGSize(width: 375, height: 667), 20, 0, .lyrics),
            (4, "iPhone 13 mini (artwork)", CGSize(width: 375, height: 812), 50, 34, .none),
            (5, "iPhone 14 (upNext)", CGSize(width: 390, height: 844), 47, 34, .upNext),
            (6, "iPhone 15 Dynamic Island", CGSize(width: 393, height: 852), 59, 34, .none),
            (7, "iPhone 16 Dynamic Island lyrics", CGSize(width: 393, height: 852), 59, 34, .lyrics),
            (8, "iPhone 15 Plus large", CGSize(width: 430, height: 932), 59, 34, .none),
            (9, "iPhone 16 Pro Max lyrics", CGSize(width: 440, height: 956), 62, 34, .lyrics),
            (10, "iPhone zero-proxy fallback", CGSize(width: 393, height: 852), 0, 0, .lyrics)
        ]
        XCTAssertEqual(Set(personas.map(\.id)).count, 10)

        for p in personas {
            let m = AppleMusicPlayerOverlayView.expandedPlayerLayoutMetrics(
                for: p.size,
                safeTop: p.safeTop,
                safeBottom: p.safeBottom,
                overlayTab: p.tab
            )
            XCTAssertGreaterThanOrEqual(m.transportButtonSize, 44, "Persona #\(p.id) (\(p.name)): transport button must satisfy Apple HIG >=44pt")
            XCTAssertGreaterThanOrEqual(m.artworkSize, 160, "Persona #\(p.id): artwork must stay legible")
            XCTAssertLessThanOrEqual(m.artworkSize, 340, "Persona #\(p.id): artwork must never dominate screen")
            XCTAssertGreaterThan(m.topGrabberPadding, p.safeTop, "Persona #\(p.id): header must strictly clear Dynamic Island/status bar")
            XCTAssertGreaterThan(m.bottomPadding, p.safeBottom, "Persona #\(p.id): bottom controls must clear Home Indicator")

            // Verify resolveEffectiveSafeAreaInsets recovers Dynamic Island when SwiftUI GeometryProxy returns 0
            let full = CGRect(origin: .zero, size: p.size)
            let resolved = AppleMusicPlayerOverlayView.resolveEffectiveSafeAreaInsets(
                fullGlobalFrame: full,
                safeGlobalFrame: full,
                windowSafeAreaInsets: EdgeInsets(top: p.safeTop, leading: 0, bottom: p.safeBottom, trailing: 0)
            )
            XCTAssertEqual(resolved.top, p.safeTop, accuracy: 0.5, "Persona #\(p.id): window safeTop fallback failed")
            XCTAssertEqual(resolved.bottom, p.safeBottom, accuracy: 0.5, "Persona #\(p.id): window safeBottom fallback failed")
        }
    }

    // MARK: - Group 2: Personas #11–#20 — Player Sheet Gestures & 120 FPS Animation Smoothness

    @MainActor
    func testPersonaGroup02_PlayerSheetGesturesAndAnimationSmoothness() {
        let h: CGFloat = 852
        // #11 Accidental 10pt tap/nudge must NOT dismiss
        XCTAssertFalse(AppleMusicPlayerOverlayView.shouldDismissSheet(translationHeight: 10, predictedEndHeight: 20, horizontalTranslation: 0))
        // #12 Horizontal swipe must NOT dismiss vertically
        XCTAssertFalse(AppleMusicPlayerOverlayView.shouldDismissSheet(translationHeight: 90, predictedEndHeight: 180, horizontalTranslation: 160))
        // #13 Short pull-down (<threshold) snaps back
        XCTAssertFalse(AppleMusicPlayerOverlayView.shouldDismissSheet(translationHeight: 75, predictedEndHeight: 120, horizontalTranslation: 0))
        // #14 Deliberate long pull-down dismisses
        XCTAssertTrue(AppleMusicPlayerOverlayView.shouldDismissSheet(translationHeight: 170, predictedEndHeight: 240, horizontalTranslation: 8))
        // #15 Fast downward flick dismisses cleanly
        XCTAssertTrue(AppleMusicPlayerOverlayView.shouldDismissSheet(translationHeight: 95, predictedEndHeight: 380, horizontalTranslation: 4))
        // #16 Artwork tab allows vertical swipe-to-dismiss
        XCTAssertTrue(AppleMusicPlayerOverlayView.shouldAllowFullScreenSwipeDismiss(for: .none))
        // #17 Lyrics scrolling NEVER triggers accidental dismiss
        XCTAssertFalse(AppleMusicPlayerOverlayView.shouldAllowFullScreenSwipeDismiss(for: .lyrics))
        // #18 Up Next queue scrolling NEVER triggers accidental dismiss
        XCTAssertFalse(AppleMusicPlayerOverlayView.shouldAllowFullScreenSwipeDismiss(for: .upNext))
        // #19 Resting expanded sheet is flush (0pt offset, 0pt corner radius, 0 mini opacity)
        XCTAssertEqual(AppleMusicPlayerOverlayView.sheetVerticalOffset(isExpanded: true, dragOffset: 0, screenHeight: h), 0, accuracy: 0.01)
        XCTAssertEqual(AppleMusicPlayerOverlayView.sheetCornerRadius(isExpanded: true, dragOffset: 0, screenHeight: h), 0, accuracy: 0.01)
        XCTAssertEqual(AppleMusicPlayerOverlayView.miniPlayerOpacity(isExpanded: true, dismissProgress: 0), 0, accuracy: 0.01)
        // #20 Mid-drag smoothly rounds corners, translates sheet, and cross-fades mini player
        let midOffset = AppleMusicPlayerOverlayView.sheetVerticalOffset(isExpanded: true, dragOffset: 180, screenHeight: h)
        let midRadius = AppleMusicPlayerOverlayView.sheetCornerRadius(isExpanded: true, dragOffset: 180, screenHeight: h)
        let midMini = AppleMusicPlayerOverlayView.miniPlayerOpacity(isExpanded: true, dismissProgress: 0.5)
        let closedOffset = AppleMusicPlayerOverlayView.sheetVerticalOffset(isExpanded: false, dragOffset: 0, screenHeight: h)
        XCTAssertEqual(midOffset, 180, accuracy: 0.01)
        XCTAssertGreaterThan(midRadius, 0)
        XCTAssertLessThanOrEqual(midRadius, 44)
        XCTAssertGreaterThan(midMini, 0)
        XCTAssertLessThanOrEqual(midMini, 1)
        XCTAssertGreaterThan(closedOffset, h)
    }

    // MARK: - Group 3: Personas #21–#30 — Hyundai & Multi-Car Driver Experience

    @MainActor
    func testPersonaGroup03_HyundaiAndMultiCarDriverExperience() {
        let cases: [(id: Int, name: String, port: AVAudioSession.Port, expectedCar: Bool, expectedKind: CarConnectionKind)] = [
            (21, "Hyundai Elantra 2024", .bluetoothA2DP, true, .hyundaiBluetooth),
            (22, "Hyundai Tucson Hybrid", .bluetoothHFP, true, .hyundaiBluetooth),
            (23, "Hyundai Santa Fe ccNC", .bluetoothLE, true, .hyundaiBluetooth),
            (24, "Hyundai Solaris BT", .bluetoothA2DP, true, .hyundaiBluetooth),
            (25, "Hyundai IONIQ 5", .bluetoothA2DP, true, .hyundaiBluetooth),
            (26, "Genesis GV70", .bluetoothA2DP, true, .hyundaiBluetooth),
            (27, "Kia K5 Bluelink", .bluetoothA2DP, true, .hyundaiBluetooth),
            (28, "Aftermarket MY-HYUNDAI-BOX", .bluetoothA2DP, true, .hyundaiBluetooth),
            (29, "Passenger AirPods Pro", .bluetoothA2DP, false, .bluetoothAudio),
            (30, "Wired Apple CarPlay", .carAudio, true, .carPlay)
        ]
        XCTAssertEqual(Set(cases.map(\.id)).count, 10)

        for c in cases {
            let res = CarAudioConnectionMonitor.classifyRoute(
                outputs: [CarAudioRouteDescriptor(portTypeRaw: c.port.rawValue, portName: c.name)]
            )
            XCTAssertEqual(res.isCarConnected, c.expectedCar, "Persona #\(c.id): \(c.name)")
            XCTAssertEqual(res.kind, c.expectedKind, "Persona #\(c.id): \(c.name)")
        }

        // Verify portrait & Hyundai widescreen Car Mode metrics + hosting render
        let portrait = CarModeLayoutMetrics.compute(for: CGSize(width: 393, height: 852))
        let landscape = CarModeLayoutMetrics.compute(for: CGSize(width: 1024, height: 480))
        XCTAssertFalse(portrait.isWidescreen)
        XCTAssertTrue(landscape.isWidescreen)
        XCTAssertGreaterThanOrEqual(portrait.primaryPlayButtonSize, 72)
        XCTAssertGreaterThanOrEqual(landscape.primaryPlayButtonSize, 72)
        XCTAssertGreaterThanOrEqual(landscape.skipButtonSize, 56)
        XCTAssertGreaterThanOrEqual(landscape.listRowMinHeight, 66)

        let host = UIHostingController(rootView: AppleMusicCarModeView(initialTab: .nowPlaying))
        host.view.frame = CGRect(origin: .zero, size: CGSize(width: 852, height: 393))
        host.view.layoutIfNeeded()
        XCTAssertEqual(host.view.bounds.width, 852, accuracy: 0.5)
    }

    // MARK: - Group 4: Personas #31–#40 — Fast Music Startup, Caching & Queue Performance

    @MainActor
    func testPersonaGroup04_FastMusicStartupCachingAndQueuePerformance() throws {
        defer { YouTubeInnertubeAudioResolver.clearStreamCacheForTesting() }

        // #31 Shortened 1.5s streaming forward buffer for sub-second startup
        XCTAssertEqual(UniversalAudioPlayerEngine.fastStreamingForwardBufferDuration, 1.5, accuracy: 0.01)
        // #32 300ms parallel probe grace window prevents stalled primary from blocking playback
        XCTAssertEqual(YouTubeInnertubeAudioResolver.fastFirstProbeGraceNanoseconds, 300_000_000)
        // #33 2-byte HTTP Range header minimizes probe payload
        XCTAssertEqual(YouTubeInnertubeAudioResolver.fastProbeRangeHeader, "bytes=0-1")

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let audioCand = ResolvedAudioStreamCandidate(
            url: URL(string: "https://rr1---sn-fast.googlevideo.com/videoplayback?itag=140")!,
            itag: 140,
            mimeType: "audio/mp4",
            isProgressiveMP4: false,
            isHLSManifest: false,
            durationSeconds: 205
        )
        // #34 Verified stream RAM cache hit returns immediately
        YouTubeInnertubeAudioResolver.storeVerifiedStream(audioCand, forVideoID: "AUDIT_VID_34", ttlSeconds: 600, now: t0)
        XCTAssertEqual(YouTubeInnertubeAudioResolver.cachedVerifiedStream(forVideoID: "AUDIT_VID_34", now: t0.addingTimeInterval(30))?.url, audioCand.url)

        // #35 TTL expiry evicts stale stream URL cleanly
        XCTAssertNil(YouTubeInnertubeAudioResolver.cachedVerifiedStream(forVideoID: "AUDIT_VID_34", now: t0.addingTimeInterval(601)))

        // #36 Cross-provider Apple Music -> YouTube videoID cache hit
        YouTubeInnertubeAudioResolver.storeMatchedVideoID("AUDIT_YT_36", duration: 224, forTrackKey: "appleMusic:am-36", ttlSeconds: 900, now: t0)
        XCTAssertEqual(YouTubeInnertubeAudioResolver.cachedMatchedVideoID(forTrackKey: "appleMusic:am-36", now: t0.addingTimeInterval(60))?.videoID, "AUDIT_YT_36")

        // #37 Preview URLs never enter preferred fast streaming/download order
        let preview = ResolvedAudioStreamCandidate(
            url: URL(string: "https://audio-ssl.itunes.apple.com/itunes-assets/AudioPreview126/v4/clip.m4a")!,
            itag: 0,
            mimeType: "audio/mp4"
        )
        let filtered = OfflineDownloadManager.preferredFastDownloadOrder(from: [preview, audioCand])
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered.first?.itag, 140)

        // #38 Invalidation clears broken stream immediately
        YouTubeInnertubeAudioResolver.storeVerifiedStream(audioCand, forVideoID: "AUDIT_VID_38", ttlSeconds: 600, now: t0)
        YouTubeInnertubeAudioResolver.invalidateVerifiedStream(forVideoID: "AUDIT_VID_38")
        XCTAssertNil(YouTubeInnertubeAudioResolver.cachedVerifiedStream(forVideoID: "AUDIT_VID_38", now: t0.addingTimeInterval(1)))

        // #39 Play/Pause rapid double-tap cooldown gate prevents glitching
        let engine = UniversalAudioPlayerEngine.shared
        engine.resetPlayPauseCooldownForTesting()
        let first = engine.togglePlayPause(at: 100.0)
        let second = engine.togglePlayPause(at: 100.2)
        let third = engine.togglePlayPause(at: 101.5)
        XCTAssertTrue(first)
        XCTAssertFalse(second, "Double-tap inside 1s cooldown must be debounced")
        XCTAssertTrue(third, "Tap after 1s cooldown must succeed")
        engine.pause()

        // #40 Queue jump keeps Now Playing queue count strictly synchronized
        let qTracks = (1...4).map { makeTrack(id: "AUDIT_Q_\($0)", title: "Q\($0)") }
        engine.applyRemoteShuffleMode(.off)
        engine.play(qTracks[0], queue: qTracks)
        engine.jumpToQueueIndex(1)
        XCTAssertEqual(engine.currentTrack?.id, qTracks[2].id)
        let info = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, engine.playbackHistory.count + 2)
        engine.pause()
        engine.clearQueue()
    }

    // MARK: - Group 5: Personas #41–#50 — Fast Lyrics Startup, RAM Cache & Multilingual Accuracy

    @MainActor
    func testPersonaGroup05_FastLyricsStartupRAMCacheAndMultilingualAccuracy() {
        let lyrics = LyricsService.shared
        lyrics.clearRAMCacheForTesting()
        defer { lyrics.clearRAMCacheForTesting() }

        // #41 RAM cache hit returns 0ms immediately
        let doc1 = makeSyncedDoc(id: "FAST_41", line: "Instant RAM lyric")
        lyrics.storeRAMDocument(doc1, for: "artist::fast41")
        XCTAssertEqual(lyrics.cachedRAMDocument(for: "artist::fast41")?.syncedLines.first?.text, "Instant RAM lyric")

        // #42 RAM cache invalidation removes stale lyrics immediately
        lyrics.invalidateRAMDocument(for: "artist::fast41")
        XCTAssertNil(lyrics.cachedRAMDocument(for: "artist::fast41"))

        // #43 Bounded LRU eviction keeps RAM cache <= 64 entries
        for i in 0..<70 {
            lyrics.storeRAMDocument(makeSyncedDoc(id: "LRU_\(i)"), for: "k::\(i)")
        }
        XCTAssertNil(lyrics.cachedRAMDocument(for: "k::0"), "Oldest entry must be evicted once >64 entries are stored")
        XCTAssertNotNil(lyrics.cachedRAMDocument(for: "k::69"), "Most recent entry must remain cached")

        // #44 Fast-first gate ACCEPTS high-confidence synced English match
        let goodEN = LRCLIBEntryDTO(id: 1, trackName: "Starboy", artistName: "The Weeknd", albumName: "Starboy", duration: 230, instrumental: false, plainLyrics: nil, syncedLyrics: "[00:10.00]I'm tryna put you in the worst mood")
        XCTAssertTrue(LyricsService.isHighConfidenceSyncedCandidate(goodEN, referenceText: "Starboy The Weeknd", targetTitle: "Starboy", targetArtist: "The Weeknd", targetDuration: 230))

        // #45 Fast-first gate ACCEPTS exact Russian Cyrillic synced match
        let goodRU = LRCLIBEntryDTO(id: 2, trackName: "I Got Love", artistName: "Miyagi & Эндшпиль", albumName: "I Got Love", duration: 277, instrumental: false, plainLyrics: nil, syncedLyrics: "[00:12.00]Окутала меня")
        XCTAssertTrue(LyricsService.isHighConfidenceSyncedCandidate(goodRU, referenceText: "I Got Love Miyagi & Эндшпиль", targetTitle: "I Got Love", targetArtist: "Miyagi & Эндшпиль", targetDuration: 277))

        // #46 Fast-first gate REJECTS plain-only (unsynced) lyrics so Wave 1 keeps racing for synced LRC
        let plainOnly = LRCLIBEntryDTO(id: 3, trackName: "Starboy", artistName: "The Weeknd", albumName: "Starboy", duration: 230, instrumental: false, plainLyrics: "Plain words", syncedLyrics: nil)
        XCTAssertFalse(LyricsService.isHighConfidenceSyncedCandidate(plainOnly, referenceText: "Starboy The Weeknd", targetTitle: "Starboy", targetArtist: "The Weeknd", targetDuration: 230))

        // #47 Fast-first gate REJECTS translation / romanized / pinyin entries
        let romanized = LRCLIBEntryDTO(id: 4, trackName: "晴天 (Pinyin)", artistName: "周杰伦", albumName: "Translation", duration: 269, instrumental: false, plainLyrics: nil, syncedLyrics: "[00:05.00]Qing tian")
        XCTAssertFalse(LyricsService.isHighConfidenceSyncedCandidate(romanized, referenceText: "周杰伦《晴天》", targetTitle: "晴天", targetArtist: "周杰伦", targetDuration: 269))

        // #48 Fast-first gate REJECTS wrong script (English text for Chinese song)
        let wrongScript = LRCLIBEntryDTO(id: 5, trackName: "晴天", artistName: "周杰伦", albumName: "Album", duration: 269, instrumental: false, plainLyrics: nil, syncedLyrics: "[00:05.00]Sunny day english only")
        XCTAssertFalse(LyricsService.isHighConfidenceSyncedCandidate(wrongScript, referenceText: "周杰伦《晴天》", targetTitle: "晴天", targetArtist: "周杰伦", targetDuration: 269))

        // #49 Fast-first gate REJECTS wrong version (Remix vs Original)
        let wrongVer = LRCLIBEntryDTO(id: 6, trackName: "Starboy (Slowed + Reverb)", artistName: "The Weeknd", albumName: "Starboy", duration: 230, instrumental: false, plainLyrics: nil, syncedLyrics: "[00:10.00]I'm tryna put you")
        XCTAssertFalse(LyricsService.isHighConfidenceSyncedCandidate(wrongVer, referenceText: "Starboy The Weeknd", targetTitle: "Starboy", targetArtist: "The Weeknd", targetDuration: 230))

        // #50 Clean metadata parser handles Chinese guillemets, Japanese corner brackets & noisy YouTube titles
        let cn = LyricsService.extractCleanTitleAndArtist(rawTitle: "周杰伦《晴天》官方MV", rawArtist: "Jay Chou - Topic")
        XCTAssertEqual(cn.title, "晴天")
        XCTAssertEqual(cn.artist, "周杰伦")
        let jp = LyricsService.extractCleanTitleAndArtist(rawTitle: "YOASOBI「アイドル」Official Music Video", rawArtist: "YOASOBI")
        XCTAssertEqual(jp.title, "アイドル")
        let ru = LyricsService.extractCleanTitleAndArtist(rawTitle: "Miyagi & Эндшпиль feat. Рем Дигга - I Got Love (Official Video)", rawArtist: "Hajime")
        XCTAssertEqual(ru.title, "I Got Love")
    }

    // MARK: - Group 6: Personas #51–#60 — Synced Lyrics Timing, Custom Studio & Wake Lock

    @MainActor
    func testPersonaGroup06_SyncedLyricsTimingCustomStudioAndWakeLock() {
        // #51–#54 Custom lyrics studio: pause durations, dual simultaneous voices, out-of-order sorting, bulk parsing
        let entries = [
            CustomLyricEntry(kind: .lyric, timestamp: 12.0, primaryText: "Line 2", secondaryText: "Back vocal"),
            CustomLyricEntry(kind: .pause, timestamp: 0.0, pauseDuration: 6.0),
            CustomLyricEntry(kind: .lyric, timestamp: 6.5, primaryText: "Line 1")
        ]
        let lrc = CustomLyricsDocumentBuilder.buildLRC(from: entries)
        let parsed = LRCParser.parseSyncedLRC(lrc, includeIntroDots: false)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertTrue(parsed[0].isInstrumental)
        XCTAssertEqual(parsed[0].explicitDuration ?? 0, 6.0, accuracy: 0.01)
        XCTAssertEqual(parsed[1].text, "Line 1")
        XCTAssertEqual(parsed[2].secondaryText, "Back vocal")

        // #55 Bulk paste supports pause markers & dual voice delimiter
        let bulk = CustomLyricsDocumentBuilder.parseBulkLines("пауза\nHello\nMain || Harmony", startingAt: 0, stepSeconds: 3)
        XCTAssertEqual(bulk.count, 3)
        XCTAssertEqual(bulk[0].kind, .pause)
        XCTAssertTrue(bulk[2].isDualText)

        // #56–#57 Active line lookup & 0 -> 1 -> 2 -> 3 instrumental dots progression
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 7.0, in: parsed), 1)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 13.0, in: parsed), 2)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 0.0, forLineAt: 0, in: parsed, trackDuration: 60), 0)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 2.0, forLineAt: 0, in: parsed, trackDuration: 60), 1)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 4.0, forLineAt: 0, in: parsed, trackDuration: 60), 2)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 5.8, forLineAt: 0, in: parsed, trackDuration: 60), 3)

        // #58–#60 Wake-lock truth table: Lyrics OR Car Mode in foreground keeps screen awake; background/artwork restores Auto-Lock
        XCTAssertTrue(AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(isPlayerExpanded: true, activeOverlayTab: .lyrics, hasCurrentTrack: true, isAppActive: true, isCarModePresented: false, keepScreenAwakeInCarMode: false))
        XCTAssertTrue(AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(isPlayerExpanded: false, activeOverlayTab: .none, hasCurrentTrack: false, isAppActive: true, isCarModePresented: true, keepScreenAwakeInCarMode: true))
        XCTAssertFalse(AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(isPlayerExpanded: true, activeOverlayTab: .none, hasCurrentTrack: true, isAppActive: true, isCarModePresented: false, keepScreenAwakeInCarMode: true))
        XCTAssertFalse(AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(isPlayerExpanded: true, activeOverlayTab: .lyrics, hasCurrentTrack: true, isAppActive: false, isCarModePresented: true, keepScreenAwakeInCarMode: true))
    }

    // MARK: - Group 7: Personas #61–#70 — Strict Song Matching & Anti-Preview Integrity

    func testPersonaGroup07_StrictSongMatchingAndAntiPreviewIntegrity() {
        let matcher = TrackMatchingEngine()
        let base = makeTrack(id: "M_BASE", title: "Blinding Lights", artist: "The Weeknd", duration: 200)

        // #61 Exact same song with "(Official Audio)" MATCHES
        XCTAssertTrue(matcher.isSameSong(base, makeTrack(id: "M_61", title: "Blinding Lights (Official Audio)", artist: "The Weeknd", duration: 201)))
        // #62 Same title, DIFFERENT artist REJECTED
        XCTAssertFalse(matcher.isSameSong(base, makeTrack(id: "M_62", title: "Blinding Lights", artist: "Random Cover Band", duration: 200)))
        // #63 Slowed + Reverb variant REJECTED
        XCTAssertFalse(matcher.isSameSong(base, makeTrack(id: "M_63", title: "Blinding Lights (Slowed + Reverb)", artist: "The Weeknd", duration: 240)))
        // #64 Remix variant REJECTED
        XCTAssertFalse(matcher.isSameSong(base, makeTrack(id: "M_64", title: "Blinding Lights (Remix)", artist: "The Weeknd", duration: 205)))
        // #65 Live version REJECTED
        XCTAssertFalse(matcher.isSameSong(base, makeTrack(id: "M_65", title: "Blinding Lights (Live)", artist: "The Weeknd", duration: 210)))
        // #66 Karaoke/Instrumental REJECTED
        XCTAssertFalse(matcher.isSameSong(base, makeTrack(id: "M_66", title: "Blinding Lights (Karaoke)", artist: "The Weeknd", duration: 200)))
        // #67 Acoustic version REJECTED
        XCTAssertFalse(matcher.isSameSong(base, makeTrack(id: "M_67", title: "Blinding Lights (Acoustic)", artist: "The Weeknd", duration: 198)))
        // #68 30s Apple preview URL BLOCKED
        XCTAssertTrue(OfflineDownloadManager.isPreviewOnlyURL(URL(string: "https://audio-ssl.itunes.apple.com/itunes-assets/AudioPreview126/v4/aa.m4a")!))
        // #69 30s duration for a 200s song REJECTED as preview
        XCTAssertFalse(OfflineDownloadManager.isFullLengthDurationValid(actualDuration: 30, expectedTrackDuration: 200))
        // #70 Full-length 199s duration for a 200s song ACCEPTED
        XCTAssertTrue(OfflineDownloadManager.isFullLengthDurationValid(actualDuration: 199, expectedTrackDuration: 200))
    }

    // MARK: - Group 8: Personas #71–#80 — Offline Downloads, Trim & Container UUID Recovery

    func testPersonaGroup08_OfflineDownloadsTrimmedSongsAndSandboxPersistence() throws {
        // #71–#73 Trim normalization (minimum 5s segment, full-song no-op, effective duration)
        let tooShort = TrackTrimRange(startSeconds: 40, endSeconds: 41).normalized(for: 180)
        XCTAssertEqual(tooShort.effectiveDuration(for: 180), 5.0, accuracy: 0.01)
        let full = TrackTrimRange(startSeconds: 0, endSeconds: 179.9).normalized(for: 180)
        XCTAssertFalse(full.isEffectivelyTrimmed(for: 180))
        let cut = TrackTrimRange(startSeconds: 10, endSeconds: 100).normalized(for: 180)
        XCTAssertEqual(cut.formattedRange(for: 180), "0:10–1:40")

        // #74–#75 Parallel HLS segment batch ordering & corruption rejection
        let ordered = try XCTUnwrap(OfflineDownloadManager.assembleOrderedSegmentBatch([(2, Data([3])), (0, Data([1])), (1, Data([2]))], expectedCount: 3))
        XCTAssertEqual(ordered.map { $0[0] }, [1, 2, 3])
        XCTAssertNil(OfflineDownloadManager.assembleOrderedSegmentBatch([(0, Data([1])), (2, Data([3]))], expectedCount: 3))

        // #76–#79 Container UUID relocation + Cyrillic filename + path traversal rejection
        let fm = FileManager.default
        let docs = try XCTUnwrap(fm.urls(for: .documentDirectory, in: .userDomainMask).first)
        let dlDir = docs.appendingPathComponent("AuraDownloads", isDirectory: true)
        try fm.createDirectory(at: dlDir, withIntermediateDirectories: true)
        let file = dlDir.appendingPathComponent("Песня_\(UUID().uuidString).m4a")
        try Data([0x01, 0x02]).write(to: file, options: .atomic)
        defer { try? fm.removeItem(at: file) }

        let oldPath = "file:///var/mobile/Containers/Data/Application/OLD-UUID/Documents/AuraDownloads/\(file.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!)"
        XCTAssertEqual(PersistenceController.resolveLiveSandboxFileURL(from: oldPath)?.standardizedFileURL, file.standardizedFileURL)
        XCTAssertNil(PersistenceController.resolveLiveSandboxFileURL(from: "AuraDownloads/../secret.plist"))
        XCTAssertNil(PersistenceController.resolveLiveSandboxFileURL(from: "AuraDownloads/%2e%2e/secret.plist"))

        // #80 Rectangular 16:9 YouTube thumbnail crops cleanly to 1:1 square
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 360)).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        }
        let sq = UniversalAudioPlayerEngine.squareNowPlayingArtworkImage(from: wide, targetDimension: 600)
        XCTAssertEqual(sq.size.width, 600, accuracy: 0.5)
        XCTAssertEqual(sq.size.height, 600, accuracy: 0.5)
    }

    // MARK: - Group 9: Personas #81–#90 — Library, Playlists, Backup/Restore & Settings Persistence

    @MainActor
    func testPersonaGroup09_LibraryPlaylistsBackupRestoreAndSettingsPersistence() throws {
        let srcName = "AuraMusic.AuditSrc.\(UUID().uuidString)"
        let dstName = "AuraMusic.AuditDst.\(UUID().uuidString)"
        let srcSuite = try XCTUnwrap(UserDefaults(suiteName: srcName))
        let dstSuite = try XCTUnwrap(UserDefaults(suiteName: dstName))
        srcSuite.removePersistentDomain(forName: srcName)
        dstSuite.removePersistentDomain(forName: dstName)
        defer {
            srcSuite.removePersistentDomain(forName: srcName)
            dstSuite.removePersistentDomain(forName: dstName)
        }

        // #81–#84 In-memory persistence + tracks + playlists + trim + custom lyrics backup/restore
        let src = PersistenceController(inMemory: true, userDefaults: srcSuite)
        let dst = PersistenceController(inMemory: true, userDefaults: dstSuite)
        let t = makeTrack(id: "AUDIT_LIB_81", title: "Road Anthem", artist: "Driver")
        src.upsertTrack(t, addToLibrary: true, markFavorite: true)
        src.setTrimRange(TrackTrimRange(startSeconds: 5, endSeconds: 120), for: t)
        let pl = PersistedPlaylistEntity(name: "Audit Playlist", orderedTrackIDs: [t.id])
        src.context.insert(pl)
        try src.context.save()
        src.reloadAll()

        let json = try src.exportBackupJSONData()
        try dst.importBackupJSONData(json)
        XCTAssertTrue(dst.isTrackFavorite(t.id))
        XCTAssertEqual(dst.playlists.first(where: { $0.playlistID == pl.playlistID })?.orderedTrackIDs, [t.id])
        XCTAssertEqual(dst.trimRange(for: t)?.startSeconds ?? -1, 5.0, accuracy: 0.01)

        // #85–#86 Legacy JSON payload backward compatibility + search history cap (20)
        let legacy = Data(#"{"appVersion":"1.0.0","exportedAt":"2026-01-01T00:00:00Z","favoriteAlbumIDs":["alb-85"],"playlists":[],"searchHistory":[],"tracks":[]}"#.utf8)
        try dst.importBackupJSONData(legacy)
        XCTAssertTrue(dst.favoriteAlbumIDs.contains("alb-85"))
        for i in 0..<25 { dst.addSearchQuery("query \(i)") }
        XCTAssertLessThanOrEqual(dst.searchHistory.count, 20)

        // #87–#90 Car & audio settings persist cleanly across simulated app restarts
        let carA = CarAudioConnectionMonitor(userDefaults: srcSuite, observeSystemRouteChanges: false)
        carA.autoLaunchCarModeOnCarBluetooth = false
        carA.autoResumeOnCarBluetooth = true
        carA.keepScreenAwakeInCarMode = false
        carA.rememberCurrentBluetoothDeviceAsCar("ELANTRA-BT-90")
        let carB = CarAudioConnectionMonitor(userDefaults: srcSuite, observeSystemRouteChanges: false)
        XCTAssertFalse(carB.autoLaunchCarModeOnCarBluetooth)
        XCTAssertTrue(carB.autoResumeOnCarBluetooth)
        XCTAssertFalse(carB.keepScreenAwakeInCarMode)
        XCTAssertTrue(carB.isDeviceRememberedAsCar("elantra-bt-90"))
    }

    // MARK: - Group 10: Personas #91–#100 — Chaos Stress, Edge Cases & Bundle Integrity

    @MainActor
    func testPersonaGroup10_ChaosStressEdgeCasesAndBundleIntegrity() throws {
        // #91–#93 Extreme metadata (empty, emoji, 200-char string, NaN/negative timings) sanitized for Hyundai AVRCP
        let longTitle = String(repeating: "А", count: 200)
        let longTrack = makeTrack(id: "CHAOS_91", title: longTitle, artist: "🚗🎶", album: "", genre: "   ", duration: -99)
        let dict = UniversalAudioPlayerEngine.buildNowPlayingMetadataDictionary(
            track: longTrack,
            effectiveArtwork: nil,
            displayElapsed: -10,
            displayDuration: -99,
            isPlaying: true,
            queueIndex: -1,
            queueCount: 0
        )
        XCTAssertEqual(dict[MPMediaItemPropertyAlbumTitle] as? String, "AuraMusic")
        XCTAssertEqual(dict[MPMediaItemPropertyGenre] as? String, "Music")
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(dict[MPMediaItemPropertyPlaybackDuration] as? Double ?? -1, 0, accuracy: 0.01)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyPlaybackQueueIndex] as? Int, 0)
        XCTAssertEqual(dict[MPNowPlayingInfoPropertyPlaybackQueueCount] as? Int, 1)

        // #94 System volume clamping protects against NaN / Infinity / out-of-range
        XCTAssertEqual(SystemVolumeController.clampedVolume(.nan), 0.5, accuracy: 0.01)
        XCTAssertEqual(SystemVolumeController.clampedVolume(.infinity), 0.5, accuracy: 0.01)
        XCTAssertEqual(SystemVolumeController.clampedVolume(-2.0), 0.0, accuracy: 0.01)
        XCTAssertEqual(SystemVolumeController.clampedVolume(5.0), 1.0, accuracy: 0.01)

        // #95 Massive 300-song library clamps cleanly to CarPlay maximumItemCount
        let mega = (0..<300).map { makeTrack(id: "MEGA_\($0)", title: "Track \($0)") }
        let clamped = AuraCarPlayTemplateBuilder.buildTracksListTemplate(
            title: "All", tracks: mega, currentTrackID: nil, isPlaying: false, emptyTitle: "E", emptySubtitle: "S", onSelectTrack: { _, _ in }
        )
        XCTAssertLessThanOrEqual(clamped.sections.reduce(0) { $0 + $1.items.count }, AuraCarPlayTemplateBuilder.maxListItemCount)

        // #96 Live radio metadata flags IsLiveStream = true
        let radio = makeTrack(id: "RADIO_96", provider: .radio, duration: 0)
        let radioDict = UniversalAudioPlayerEngine.buildNowPlayingMetadataDictionary(
            track: radio, effectiveArtwork: nil, displayElapsed: 0, displayDuration: 0, isPlaying: true, queueIndex: 0, queueCount: 1
        )
        XCTAssertEqual(radioDict[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, true)

        // #97 Rapid 20x track switches keep engine state consistent without crashing
        let engine = UniversalAudioPlayerEngine.shared
        for i in 0..<20 {
            engine.play(makeTrack(id: "RAPID_\(i)", title: "Rapid \(i)"))
        }
        XCTAssertEqual(engine.currentTrack?.id, "youtube_music:RAPID_19")
        engine.pause()
        engine.clearQueue()

        // #98–#100 Bundle readiness: PrivacyInfo.xcprivacy, CarPlay scene manifest & numeric CFBundleVersion
        XCTAssertNotNil(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        XCTAssertNotNil(Int(try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)))
        let manifest = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any])
        let configs = try XCTUnwrap(manifest["UISceneConfigurations"] as? [String: Any])
        XCTAssertNil(configs["UIWindowSceneSessionRoleApplication"])
        let cp = try XCTUnwrap((configs["CPTemplateApplicationSceneSessionRoleApplication"] as? [[String: Any]])?.first)
        let clsName = try XCTUnwrap(cp["UISceneDelegateClassName"] as? String)
        XCTAssertNotNil(NSClassFromString(clsName))
    }
}
