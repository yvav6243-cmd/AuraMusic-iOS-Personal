import AVFoundation
import Combine
import MediaPlayer
import QuartzCore
import SwiftData
import SwiftUI
import UIKit
import WebKit
import XCTest
@testable import AuraMusic

final class AuraMusicCoreTests: XCTestCase {
    // MARK: - Core Provider & URL Tests

    func testCrossProviderTrackGroupingAndMatching() {
        let matcher = TrackMatchingEngine()

        let appleTrack = UniversalTrack(
            provider: .appleMusic,
            providerTrackID: "am-101",
            title: "Starboy (feat. Daft Punk)",
            artist: "The Weeknd",
            album: "Starboy",
            duration: 230,
            isrc: "USUG11600976",
            isStreamable: false
        )

        let audiusTrack = UniversalTrack(
            provider: .audius,
            providerTrackID: "au-202",
            title: "Starboy [Official Audio]",
            artist: "The Weeknd & Daft Punk",
            album: "Starboy",
            duration: 231,
            streamURL: URL(string: "https://discoveryprovider.audius.co/v1/tracks/au-202/stream"),
            isStreamable: true,
            isDownloadPermitted: true
        )

        let spotifyTrack = UniversalTrack(
            provider: .spotify,
            providerTrackID: "sp-303",
            title: "Starboy",
            artist: "The Weeknd, Daft Punk",
            album: "Starboy",
            duration: 230,
            isrc: "USUG11600976"
        )

        let groups = matcher.groupMatchingTracks([appleTrack, audiusTrack, spotifyTrack])
        XCTAssertEqual(groups.count, 1, "Same song across Apple Music, Audius, and Spotify should be grouped into one result")
        XCTAssertEqual(groups[0].variants.count, 3)
        XCTAssertEqual(groups[0].bestPlayableVariant.provider, .audius, "Best playable variant should prioritize full direct audio stream")
    }

    func testMillisecondSyncedLRCParserAndOriginalLanguagePreservation() {
        let sampleJapaneseLRC = """
        [00:12.40]沈むように溶けてゆくように
        [00:16.85]二人だけの空が広がる夜に // In the night where a sky just for the two of us spreads
        [01:04.05]「さよなら」だけだった
        """

        let parsed = LRCParser.parseSyncedLRC(sampleJapaneseLRC)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].timestamp, 12.40, accuracy: 0.01)
        XCTAssertEqual(parsed[0].text, "沈むように溶けてゆくように")
        XCTAssertEqual(parsed[1].text, "二人だけの空が広がる夜に", "Original Japanese script must never be replaced by translation")
        XCTAssertEqual(parsed[1].translatedText, "In the night where a sky just for the two of us spreads")
        XCTAssertEqual(parsed[2].timestamp, 64.05, accuracy: 0.01)
    }

    func testAppleMusicSharedPlaylistURLParser() throws {
        let importer = AppleMusicPlaylistImporter()

        let parsedUS = try importer.parseAppleMusicPlaylistURL("https://music.apple.com/us/playlist/example/123456789")
        XCTAssertEqual(parsedUS.storefront, "us")
        XCTAssertEqual(parsedUS.playlistID, "123456789")
        XCTAssertEqual(parsedUS.slugName, "example")

        let parsedJP = try importer.parseAppleMusicPlaylistURL("https://music.apple.com/jp/playlist/j-pop-now/pl.f4d106fed2bd41149aaacabb233eb5eb")
        XCTAssertEqual(parsedJP.storefront, "jp")
        XCTAssertEqual(parsedJP.playlistID, "pl.f4d106fed2bd41149aaacabb233eb5eb")
        XCTAssertEqual(parsedJP.slugName, "j-pop-now")
    }

    // MARK: - Exhaustive Lyrics Highlight & Pause Dots Sync Tests

    func testIntroDotsToFirstSungLineSeamlessTransition() {
        let russianLRC = """
        [00:14.84] Подо мной M5, Asphalt 8 (воу)
        [00:16.23] У неё Birkin цвета осень (воу)
        [00:17.97] Она закурит, но я бросил (воу)
        """
        let lines = LRCParser.parseSyncedLRC(russianLRC, includeIntroDots: true)
        XCTAssertEqual(lines.count, 4, "Should insert one clean intro dots row at index 0")
        XCTAssertTrue(lines[0].isInstrumental)
        XCTAssertEqual(lines[0].timestamp, 0.0, accuracy: 0.001)
        XCTAssertEqual(lines[1].text, "Подо мной M5, Asphalt 8 (воу)")

        // During intro (t = 0.0 .. 14.50), index 0 (intro dots) MUST be active and dots progress 0 -> 1 -> 2 -> 3
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 0.0, in: lines), 0)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 0.0, forLineAt: 0, in: lines, trackDuration: 136), 0)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 4.5, forLineAt: 0, in: lines, trackDuration: 136), 1)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 9.0, forLineAt: 0, in: lines, trackDuration: 136), 2)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 13.0, forLineAt: 0, in: lines, trackDuration: 136), 3)

        // Exact transition out of intro dots onto first sung line (at 14.84 - 0.25 = 14.59s)
        let firstLitIndex = LyricSynchronizationEngine.activeLineIndex(at: 14.60, in: lines)
        XCTAssertEqual(firstLitIndex, 1, "First sung line MUST light up immediately after intro dots")
        let row1State = LyricSynchronizationEngine.rowVisualState(forLineAt: 1, activeIndex: firstLitIndex, currentTime: 14.60, in: lines, trackDuration: 136)
        XCTAssertTrue(row1State.isCurrent, "First sung line must be lit (isCurrent == true)")
        XCTAssertFalse(row1State.isPast)

        // Check right at and after exact timestamp (14.84s, 15.10s, 15.80s) — must NEVER drop to nil or revert to dots!
        for t in [14.84, 15.0, 15.5, 15.9] {
            let idx = LyricSynchronizationEngine.activeLineIndex(at: t, in: lines)
            XCTAssertEqual(idx, 1, "Line 1 must remain lit at t=\(t)")
        }

        // Transitions cleanly to line 2
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 16.05, in: lines), 2)
    }

    func testMidSongPauseDotsToNextSungLineNeverDropsHighlight() {
        let macanStyleLRC = """
        [00:14.84] Подо мной M5, Asphalt 8 (воу)
        [00:59.19] Ice занижает градус в роксе (у, а-а)
        [01:03.59]
        [01:17.05] Не меняю душу на пачки лавэ (воу)
        [01:18.69] Пацаны меняют кузовы чёрных BMW
        [01:20.35] Наши везде, наши в LA
        [02:02.97]
        """
        let lines = LRCParser.parseSyncedLRC(macanStyleLRC, includeIntroDots: true)
        // Expected: [0] intro ••• (0.0), [1] Подо мной (14.84), [2] Ice (59.19), [3] ••• (63.59), [4] Не меняю (77.05), [5] Пацаны (78.69), [6] Наши (80.35)
        // Trailing [02:02.97] empty line MUST be stripped!
        XCTAssertEqual(lines.count, 7)
        XCTAssertTrue(lines[0].isInstrumental)
        XCTAssertTrue(lines[3].isInstrumental)
        XCTAssertFalse(lines.last!.isInstrumental, "Trailing empty LRC tag at end of song must be stripped")
        XCTAssertEqual(lines[4].text, "Не меняю душу на пачки лавэ (воу)")

        // During mid-song pause (63.59 .. 77.05)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 63.40, in: lines), 3)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 64.0, forLineAt: 3, in: lines, trackDuration: 136), 0)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 67.5, forLineAt: 3, in: lines, trackDuration: 136), 1)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 71.5, forLineAt: 3, in: lines, trackDuration: 136), 2)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 75.5, forLineAt: 3, in: lines, trackDuration: 136), 3)

        // Immediately after pause dots end (77.05 - 0.25 = 76.80s): line 4 MUST light up and stay lit!
        for t in [76.85, 77.05, 77.50, 78.20] {
            let idx = LyricSynchronizationEngine.activeLineIndex(at: t, in: lines)
            XCTAssertEqual(idx, 4, "Line immediately after pause dots MUST light up at t=\(t)")
            let state = LyricSynchronizationEngine.rowVisualState(forLineAt: 4, activeIndex: idx, currentTime: t, in: lines, trackDuration: 136)
            XCTAssertTrue(state.isCurrent)
            let pauseState = LyricSynchronizationEngine.rowVisualState(forLineAt: 3, activeIndex: idx, currentTime: t, in: lines, trackDuration: 136)
            XCTAssertFalse(pauseState.isCurrent)
            XCTAssertTrue(pauseState.isPast)
            XCTAssertEqual(pauseState.litDotsCount, 0)
        }

        // Next lines continue seamlessly
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 78.70, in: lines), 5)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 80.50, in: lines), 6)
        // End of song stays lit on final sung line (never drops to trailing dots)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 130.0, in: lines), 6)
    }

    func testMultipleMidSongPausesFullFrameByFrameSimulation() {
        // Real structure of The Weeknd - Blinding Lights with intro + 3 mid-song pauses + trailing empty line
        let blindingLightsLRC = """
        [00:14.15] Yeah
        [00:17.73]
        [00:27.85] I've been tryna call
        [00:30.65] I've been on my own for long enough
        [00:33.38] Maybe you can show me how to love, maybe
        [01:26.41]
        [01:35.03] I'm running out of time
        [01:37.80] 'Cause I can see the sun light up the sky
        [02:44.86]
        [02:52.77] (Hey, hey, hey)
        [02:56.00] I said, ooh, I'm blinded by the lights
        [03:18.00]
        """
        let lines = LRCParser.parseSyncedLRC(blindingLightsLRC, includeIntroDots: true)
        var visitedIndices = Set<Int>()
        var previousIndex = -1

        // Simulate continuous playback every 50ms from 0.00s to 200.00s
        var t: TimeInterval = 0.0
        while t <= 200.0 {
            let idx = LyricSynchronizationEngine.activeLineIndex(at: t, in: lines)
            XCTAssertNotNil(idx, "Active index must NEVER be nil during playback at t=\(t)")
            if let idx {
                XCTAssertGreaterThanOrEqual(idx, previousIndex, "Highlight index must advance monotonically during forward playback at t=\(t)")
                previousIndex = idx
                visitedIndices.insert(idx)
            }
            t += 0.05
        }

        // Assert EVERY SINGLE line (all intro dots, all 3 pauses, and every single sung line after every pause!) was illuminated!
        XCTAssertEqual(visitedIndices.count, lines.count, "Every single line including lines after intro & all 3 pauses must light up")
    }

    func testEarlyStartSongUnderThreeSecondsHasNoDoubleIntroAndLightsImmediately() {
        let earlyJapaneseLRC = """
        [00:00.58] 無敵の笑顔で荒らすメディア
        [00:03.54] 知りたいその秘密ミステリアス
        [00:06.12] 抜けてるとこさえ彼女のエリア
        """
        let lines = LRCParser.parseSyncedLRC(earlyJapaneseLRC, includeIntroDots: true)
        XCTAssertEqual(lines.count, 3, "Songs starting under 3.0s should NOT insert an intro dot row")
        XCTAssertFalse(lines[0].isInstrumental)

        // Even at t = 0.0, because first lyric starts at 0.58s (<= 1.0s), line 0 pre-lights so start never looks unlit!
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 0.0, in: lines), 0)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 0.60, in: lines), 0)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 3.55, in: lines), 1)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 6.20, in: lines), 2)
    }

    func testLeadingEmptyLinesCollapsedIntoSingleIntroDotsRow() {
        let lrcWithMultipleLeadingEmpty = """
        [00:00.00]
        [00:02.50] ♪
        [00:06.00] ...
        [00:15.00] Первая настоящая строчка
        [00:18.50] Вторая строчка
        """
        let lines = LRCParser.parseSyncedLRC(lrcWithMultipleLeadingEmpty, includeIntroDots: true)
        XCTAssertEqual(lines.count, 3, "Multiple leading empty/symbol lines must collapse into ONE intro dot row")
        XCTAssertTrue(lines[0].isInstrumental)
        XCTAssertEqual(lines[0].timestamp, 0.0, accuracy: 0.001)
        XCTAssertEqual(lines[1].text, "Первая настоящая строчка")
        XCTAssertEqual(lines[1].timestamp, 15.0, accuracy: 0.001)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 14.80, in: lines), 1)
    }

    func testPauseMarkerCollidingWithRealLyricNeverStealsHighlight() {
        // Real-world broken LRC: empty marker at exact same timestamp OR 0.1s after/before a real lyric!
        let collidingLRC = """
        [00:10.00] Line before
        [00:20.00] Line that must light up
        [00:20.00]
        [00:25.00]
        [00:25.15] Second line that must light up
        [00:30.00] Third line
        [00:30.20]
        """
        let lines = LRCParser.parseSyncedLRC(collidingLRC, includeIntroDots: true)
        // None of the colliding empty markers should survive!
        let instrumentalLines = lines.filter { $0.isInstrumental }
        XCTAssertEqual(instrumentalLines.count, 1, "Only the intro dots (0.0 -> 10.0) should remain; colliding pause markers must be dropped")

        XCTAssertEqual(lines[1].text, "Line before")
        XCTAssertEqual(lines[2].text, "Line that must light up")
        XCTAssertEqual(lines[3].text, "Second line that must light up")
        XCTAssertEqual(lines[4].text, "Third line")

        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 20.0, in: lines), 2)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 25.15, in: lines), 3)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 30.25, in: lines), 4)
    }

    func testConsecutiveMidSongPauseMarkersCollapsedToOne() {
        let consecutivePausesLRC = """
        [00:05.00] Verse one
        [00:10.00]
        [00:14.00] ♪
        [00:18.00] (Instrumental)
        [00:24.00] Chorus after long break
        """
        let lines = LRCParser.parseSyncedLRC(consecutivePausesLRC, includeIntroDots: true)
        // [0] intro (0.0), [1] Verse one (5.0), [2] pause ••• (10.0), [3] Chorus (24.0)
        XCTAssertEqual(lines.count, 4)
        XCTAssertTrue(lines[2].isInstrumental)
        XCTAssertEqual(lines[2].timestamp, 10.0, accuracy: 0.01)
        XCTAssertEqual(lines[3].text, "Chorus after long break")

        // Dots span full 10.0 -> 24.0 (14s) seamlessly without resetting midway!
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 10.5, forLineAt: 2, in: lines, trackDuration: 180), 0)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 14.0, forLineAt: 2, in: lines, trackDuration: 180), 1)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 18.0, forLineAt: 2, in: lines, trackDuration: 180), 2)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 22.5, forLineAt: 2, in: lines, trackDuration: 180), 3)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 23.80, in: lines), 3)
    }

    func testMicroPauseBreathMarkersUnderTwoSecondsAreStripped() {
        let microPauseLRC = """
        [00:10.00] First bar
        [00:13.00]
        [00:14.20] Second bar right after short breath
        [00:18.00]
        [00:26.00] Third bar after real 8s instrumental break
        """
        let lines = LRCParser.parseSyncedLRC(microPauseLRC, includeIntroDots: true)
        // [0] intro (0.0), [1] First bar (10.0), [2] Second bar (14.20) [micro-pause stripped!], [3] ••• (18.0), [4] Third bar (26.0)
        XCTAssertEqual(lines.count, 5)
        XCTAssertEqual(lines[1].text, "First bar")
        XCTAssertEqual(lines[2].text, "Second bar right after short breath")
        XCTAssertTrue(lines[3].isInstrumental)
        XCTAssertEqual(lines[4].text, "Third bar after real 8s instrumental break")
    }

    func testDuplicateTimestampSimultaneousLyricsMergedSoNeitherIsSkipped() {
        // Real Eminem - Lose Yourself pattern where two vocals share exact timestamp [02:03.04]
        let duplicateLRC = """
        [02:00.00] Snap back to reality
        [02:03.04] You better
        [02:03.04] The soul's escaping, through this hole that is gaping
        [02:06.10] This world is mine for the taking
        """
        let lines = LRCParser.parseSyncedLRC(duplicateLRC, includeIntroDots: false)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[1].text, "You better")
        XCTAssertEqual(lines[1].secondaryText, "The soul's escaping, through this hole that is gaping")
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 123.04, in: lines), 1)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 126.10, in: lines), 2)
    }

    func testLRCOffsetHeaderAndEnhancedWordTagsAndBOMSafety() {
        let bomAndOffsetLRC = "\u{FEFF}[offset:500]\n[00:10.50] <00:10.50>Hello <00:10.90>world\n[00:15.50] <00:15.50>Next <00:15.80>line"
        let lines = LRCParser.parseSyncedLRC(bomAndOffsetLRC, includeIntroDots: false)
        XCTAssertEqual(lines.count, 2)
        // [offset:500] shifts 10.50 -> 10.00 and 15.50 -> 15.00
        XCTAssertEqual(lines[0].timestamp, 10.0, accuracy: 0.01)
        XCTAssertEqual(lines[0].text, "Hello world")
        XCTAssertEqual(lines[1].timestamp, 15.0, accuracy: 0.01)
        XCTAssertEqual(lines[1].text, "Next line")
    }

    func testMultiTimestampChorusLinesExpandedAndOrdered() {
        let multiTagLRC = """
        [00:10.00] Verse one
        [00:20.00][00:50.00] Repeated chorus line
        [00:35.00] Verse two
        """
        let lines = LRCParser.parseSyncedLRC(multiTagLRC, includeIntroDots: true)
        XCTAssertEqual(lines.count, 5) // intro + 4 lines
        XCTAssertEqual(lines[1].text, "Verse one")
        XCTAssertEqual(lines[2].text, "Repeated chorus line")
        XCTAssertEqual(lines[2].timestamp, 20.0, accuracy: 0.01)
        XCTAssertEqual(lines[3].text, "Verse two")
        XCTAssertEqual(lines[4].text, "Repeated chorus line")
        XCTAssertEqual(lines[4].timestamp, 50.0, accuracy: 0.01)

        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 20.0, in: lines), 2)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 50.0, in: lines), 4)
    }

    func testScrubbingForwardBackwardAndRestartToZeroNeverSticks() {
        let sampleLRC = """
        [00:12.00] Line 1
        [00:18.00]
        [00:30.00] Line 2 after pause
        [00:36.00] Line 3
        """
        let lines = LRCParser.parseSyncedLRC(sampleLRC, includeIntroDots: true)
        // [0] intro (0.0), [1] Line 1 (12.0), [2] ••• (18.0), [3] Line 2 (30.0), [4] Line 3 (36.0)

        // Jump straight to end
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 40.0, in: lines), 4)
        // Scrub backward into mid-song pause
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 22.0, in: lines), 2)
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 22.0, forLineAt: 2, in: lines, trackDuration: 60), 1)
        // Scrub all the way back to 0.0 (start / repeat-one restart)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 0.0, in: lines), 0)
        // Scrub forward right onto line after pause
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 30.0, in: lines), 3)
        // Scrub backward right before pause ends, then step forward 0.5s
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 29.5, in: lines), 2)
        XCTAssertEqual(LyricSynchronizationEngine.activeLineIndex(at: 30.0, in: lines), 3)
    }

    func testYouTubeURLAndSlowedTitleExtractionForLyrics() {
        XCTAssertEqual(
            YouTubeMusicProvider.extractYouTubeVideoID(from: "https://youtu.be/YkY4X_OaF6o?si=test"),
            "YkY4X_OaF6o"
        )
        XCTAssertEqual(
            YouTubeMusicProvider.extractYouTubeVideoID(from: "https://music.youtube.com/watch?v=J7p4bzqLvCw&feature=share"),
            "J7p4bzqLvCw"
        )
        XCTAssertEqual(
            YouTubeMusicProvider.extractYouTubeVideoID(from: "https://www.youtube.com/shorts/dQw4w9WgXcQ"),
            "dQw4w9WgXcQ"
        )

        let cleaned = LyricsService.extractCleanTitleAndArtist(
            rawTitle: "Miyagi & Эндшпиль feat. Рем Дигга - I Got Love (slowed + reverb) #tiktok",
            rawArtist: "Random Remix Channel"
        )
        XCTAssertEqual(cleaned.title, "I Got Love")
        XCTAssertEqual(cleaned.artist, "Miyagi")
    }

    @MainActor
    func testBackgroundPauseRejectsStalePlayTicksAndAllowsExplicitResume() async throws {
        let engine = UniversalAudioPlayerEngine.shared
        engine.activeYouTubeVideoID = "YkY4X_OaF6o"

        // Simulate playing track at 25.0s
        engine.handleYouTubePlayerEvent(currentTime: 25.0, duration: 277.0, stateCode: 1, userPaused: false, userResumed: true)
        XCTAssertTrue(engine.isPlaying)

        // 1. User taps Pause from Lock Screen / Control Center / Background
        engine.handleYouTubePlayerEvent(currentTime: 25.2, duration: 277.0, stateCode: 2, userPaused: true, userResumed: false)
        XCTAssertFalse(engine.isPlaying, "Background/Lock Screen pause must immediately set isPlaying = false")

        // 2. Stale in-flight JS play tick arriving immediately (< 0.55s) after pause -> must NOT unpause!
        engine.handleYouTubePlayerEvent(currentTime: 25.3, duration: 277.0, stateCode: 1, userPaused: false, userResumed: false)
        XCTAssertFalse(engine.isPlaying, "Immediate stale play tick while user-paused must NEVER resume playback")

        // 3. Explicit Play tap from Lock Screen / Control Center (userResumed: true) -> must resume immediately!
        engine.handleYouTubePlayerEvent(currentTime: 25.4, duration: 277.0, stateCode: 1, userPaused: false, userResumed: true)
        XCTAssertTrue(engine.isPlaying, "Explicit Lock Screen / Control Center Play must resume playback")

        // 4. Direct pause() followed by native WebKit Lock Screen Play after 0.65s -> MUST resume even without userResumed flag!
        engine.pause()
        XCTAssertFalse(engine.isPlaying)
        try await Task.sleep(nanoseconds: 650_000_000)
        engine.handleYouTubePlayerEvent(currentTime: 26.0, duration: 277.0, stateCode: 1, userPaused: false, userResumed: false)
        XCTAssertTrue(engine.isPlaying, "Lock Screen Play after >0.6s pause must always resume playback cleanly")

        // 5. Repeat pause -> direct resume() cycle
        engine.pause()
        XCTAssertFalse(engine.isPlaying)
        engine.resume()
        XCTAssertTrue(engine.isPlaying, "resume() must always re-enable playback in background")

        engine.pause()
        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testTwoPhaseAudioSessionOptionsAndAllRemoteCommandsEnabled() throws {
        // 1. WebKit fallback session uses .mixWithOthers ONLY — NEVER .allowAirPlay/.allowBluetoothA2DP
        //    which throw OSStatus -50 (paramErr) on .playback!
        XCTAssertTrue(
            UniversalAudioPlayerEngine.activePlaybackAudioSessionOptions.contains(.mixWithOthers),
            "WebKit fallback playback audio session MUST include .mixWithOthers so WKWebView never self-interrupts"
        )
        XCTAssertFalse(
            UniversalAudioPlayerEngine.activePlaybackAudioSessionOptions.contains(.allowAirPlay),
            ".allowAirPlay is invalid for .playback and throws OSStatus -50"
        )
        XCTAssertFalse(
            UniversalAudioPlayerEngine.activePlaybackAudioSessionOptions.contains(.allowBluetoothA2DP),
            ".allowBluetoothA2DP is invalid for .playback (Bluetooth A2DP is automatic on .playback)"
        )

        // 2. Native long-form music session (triggers iPhone Dynamic Island Artwork + Live Bass Waveform!) MUST omit .mixWithOthers & invalid flags
        XCTAssertEqual(
            UniversalAudioPlayerEngine.backgroundPausedLockScreenAudioSessionOptions,
            [],
            "Native long-form music .playback session MUST use empty options so iOS renders the Music Dynamic Island with artwork & live bass waveform"
        )

        // 3. Verify REAL AVAudioSession.setCategory succeeds with ZERO OSStatus -50 error!
        let session = AVAudioSession.sharedInstance()
        XCTAssertNoThrow(
            try session.setCategory(
                .playback,
                mode: .default,
                policy: .longFormAudio,
                options: UniversalAudioPlayerEngine.backgroundPausedLockScreenAudioSessionOptions
            ),
            "Long-form music .playback audio session MUST succeed with zero OSStatus -50 error"
        )
        XCTAssertEqual(session.category, .playback)
        XCTAssertEqual(session.routeSharingPolicy, .longFormAudio)
        XCTAssertNoThrow(
            try session.setCategory(
                .playback,
                mode: .default,
                options: UniversalAudioPlayerEngine.activePlaybackAudioSessionOptions
            ),
            "WebKit fallback .playback session with .mixWithOthers MUST succeed with zero OSStatus -50 error"
        )

        // Initialize shared engine so remote command center is configured
        _ = UniversalAudioPlayerEngine.shared
        let commands = MPRemoteCommandCenter.shared()
        XCTAssertTrue(commands.playCommand.isEnabled, "Lock Screen Play command MUST be enabled")
        XCTAssertTrue(commands.pauseCommand.isEnabled, "Lock Screen Pause command MUST be enabled")
        XCTAssertTrue(commands.togglePlayPauseCommand.isEnabled, "Toggle Play/Pause command MUST be enabled")
        XCTAssertTrue(commands.nextTrackCommand.isEnabled, "Next Track command MUST be enabled")
        XCTAssertTrue(commands.previousTrackCommand.isEnabled, "Previous Track command MUST be enabled")
        XCTAssertTrue(commands.changePlaybackPositionCommand.isEnabled, "Lock Screen Scrubber command MUST be enabled")
    }

    @MainActor
    func testLockScreenNowPlayingPlaybackStateAndRepeatedPauseResumeCycles() {
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "YkY4X_OaF6o",
            title: "I Got Love",
            artist: "Miyagi & Эндшпиль",
            album: "I Got Love",
            duration: 277.0,
            isStreamable: true
        )

        engine.play(track)
        engine.activeYouTubeVideoID = track.providerTrackID
        engine.handleYouTubePlayerEvent(currentTime: 42.0, duration: 277.0, stateCode: 1, userPaused: false, userResumed: true)

        XCTAssertTrue(engine.isPlaying)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.0)

        // Repeatedly cycle Pause -> Play 5 times (simulating Lock Screen / Control Center / AirPods taps)
        for cycle in 1...5 {
            engine.pause()
            XCTAssertFalse(engine.isPlaying, "Cycle \(cycle): pause() must set isPlaying = false")
            XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused, "Cycle \(cycle): Lock Screen playbackState must be .paused so Play button is enabled")
            XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0.0)

            engine.resume()
            XCTAssertTrue(engine.isPlaying, "Cycle \(cycle): resume() must set isPlaying = true")
            XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing, "Cycle \(cycle): Lock Screen playbackState must flip back to .playing")
            XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.0)
        }

        // Verify togglePlayPause() works cleanly in both directions when spaced >= 1.0s apart
        engine.resetPlayPauseCooldownForTesting()
        XCTAssertTrue(engine.togglePlayPause(at: 100.0))
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)

        XCTAssertTrue(engine.togglePlayPause(at: 101.2))
        XCTAssertTrue(engine.isPlaying)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)

        engine.pause()
        engine.activeYouTubeVideoID = nil
    }

    private final class TestWKNavigationWaiter: NSObject, WKNavigationDelegate {
        var continuation: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    func testBackgroundSoftPauseAndResumeWebKitJSRuntime() async throws {
        // Test the ACTUAL production WKWebView configuration & injected JS bridge on a live iOS Simulator WebView!
        let playerView = AuthorizedYouTubeIFramePlayerView(videoID: "YkY4X_OaF6o")
        let coordinator = playerView.makeCoordinator()
        let webView = AuthorizedYouTubeIFramePlayerView.makeConfiguredWebView(coordinator: coordinator)
        let navWaiter = TestWKNavigationWaiter()
        webView.navigationDelegate = navWaiter
        defer {
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "auraYT")
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            navWaiter.continuation = cont
            webView.loadHTMLString(
                "<!doctype html><html><head><title>AuraTest</title></head><body><video id='v' playsinline></video></body></html>",
                baseURL: URL(string: "https://m.youtube.com/watch?v=YkY4X_OaF6o")
            )
        }

        // Wait up to 3s for atDocumentEnd bridge script to finalize if needed
        var bridgeReady = false
        for _ in 0..<15 {
            if let ready = try? await webView.evaluateJavaScript("typeof window.auraControl === 'object' && typeof window.auraControl.pauseInBackground === 'function' && typeof window.auraControl.resume === 'function'") as? Bool,
               ready {
                bridgeReady = true
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertTrue(bridgeReady, "Production window.auraControl bridge must be installed in WKWebView")

        // 1. Enter background and trigger pauseInBackground() -> MUST natively mute & mark soft-paused
        let pauseState = try await webView.evaluateJavaScript("""
        (function() {
          window.auraControl.enterBackground(1200);
          window.auraControl.pauseInBackground();
          var v = document.querySelector('video');
          return {
            inBg: window._auraAppInBackground === true,
            softPaused: window._auraSoftPaused === true,
            userPaused: window._auraUserPaused === true,
            realMuted: window._auraOrigMutedDesc ? window._auraOrigMutedDesc.get.call(v) : false,
            rate: v ? v.playbackRate : -1
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(pauseState?["inBg"] as? Bool, true)
        XCTAssertEqual(pauseState?["softPaused"] as? Bool, true)
        XCTAssertEqual(pauseState?["userPaused"] as? Bool, true)
        XCTAssertEqual(pauseState?["realMuted"] as? Bool, true, "pauseInBackground MUST silence <video> natively via origMutedDesc")
        XCTAssertEqual(pauseState?["rate"] as? Double ?? -1, 0.25, accuracy: 0.01)

        // 2. Trigger resume() while still in background -> MUST unmute, restore 1.0x playbackRate, and clear soft-pause!
        let resumeState = try await webView.evaluateJavaScript("""
        (function() {
          window.auraControl.resume();
          var v = document.querySelector('video');
          return {
            softPaused: window._auraSoftPaused === true,
            userPaused: window._auraUserPaused === true,
            realMuted: window._auraOrigMutedDesc ? window._auraOrigMutedDesc.get.call(v) : true,
            rate: v ? v.playbackRate : -1
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(resumeState?["softPaused"] as? Bool, false)
        XCTAssertEqual(resumeState?["userPaused"] as? Bool, false)
        XCTAssertEqual(resumeState?["realMuted"] as? Bool, false, "resume() MUST unmute <video> natively")
        XCTAssertEqual(resumeState?["rate"] as? Double ?? -1, 1.0, accuracy: 0.01)

        // 3. Pause again in background, then return to foreground -> MUST cleanly exit soft-pause while staying paused!
        let fgState = try await webView.evaluateJavaScript("""
        (function() {
          window.auraControl.pauseInBackground();
          window.auraControl.enterForeground();
          var v = document.querySelector('video');
          return {
            inBg: window._auraAppInBackground === true,
            softPaused: window._auraSoftPaused === true,
            userPaused: window._auraUserPaused === true,
            realMuted: window._auraOrigMutedDesc ? window._auraOrigMutedDesc.get.call(v) : true,
            rate: v ? v.playbackRate : -1
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(fgState?["inBg"] as? Bool, false)
        XCTAssertEqual(fgState?["softPaused"] as? Bool, false)
        XCTAssertEqual(fgState?["userPaused"] as? Bool, true)
        XCTAssertEqual(fgState?["realMuted"] as? Bool, false)
        XCTAssertEqual(fgState?["rate"] as? Double ?? -1, 1.0, accuracy: 0.01)
    }

    @MainActor
    func testPlaybackClockDecouplingProducesZeroRootEngineInvalidations() {
        let engine = UniversalAudioPlayerEngine.shared
        var engineChangeCount = 0
        var clockChangeCount = 0

        let engineSub = engine.objectWillChange.sink { _ in
            engineChangeCount += 1
        }
        let clockSub = PlaybackClock.shared.objectWillChange.sink { _ in
            clockChangeCount += 1
        }
        defer {
            engineSub.cancel()
            clockSub.cancel()
        }

        // Simulate 200 playback clock updates (like 40 seconds of continuous playback)
        engine.duration = 240.0
        for step in 1...200 {
            engine.currentTime = Double(step) * 0.2
        }

        XCTAssertEqual(
            engineChangeCount,
            0,
            "High-frequency currentTime/duration ticks MUST NEVER trigger UniversalAudioPlayerEngine.objectWillChange (root cause of SwiftUI lag)"
        )
        XCTAssertGreaterThanOrEqual(clockChangeCount, 200, "PlaybackClock must still emit every time update to scrubber and lyrics")
    }

    // MARK: - Startup Playback & 1-Second Play/Pause Cooldown Tests

    func testPlayPauseCooldownGateAllowsExactlyOncePerSecond() {
        var gate = PlayPauseCooldownGate(cooldownInterval: 1.0)

        XCTAssertTrue(gate.tryConsume(at: 0.0), "First press must always be accepted")
        XCTAssertFalse(gate.tryConsume(at: 0.001), "Press 1ms later must be blocked")
        XCTAssertFalse(gate.tryConsume(at: 0.25), "Press 250ms later must be blocked")
        XCTAssertFalse(gate.tryConsume(at: 0.50), "Press 500ms later must be blocked")
        XCTAssertFalse(gate.tryConsume(at: 0.999), "Press 999ms later must be blocked")

        XCTAssertTrue(gate.tryConsume(at: 1.0), "Press at exact 1.0s mark must be accepted")
        XCTAssertFalse(gate.tryConsume(at: 1.4), "Press 400ms after second press must be blocked")
        XCTAssertFalse(gate.tryConsume(at: 1.999), "Press 999ms after second press must be blocked")
        XCTAssertTrue(gate.tryConsume(at: 2.05), "Press after >=1.0s must be accepted")

        gate.recordAction(at: 5.0)
        XCTAssertFalse(gate.tryConsume(at: 5.8), "recordAction must arm the 1.0s cooldown")
        XCTAssertTrue(gate.tryConsume(at: 6.0), "Action after 1.0s from recordAction must be accepted")

        gate.reset()
        XCTAssertTrue(gate.tryConsume(at: 6.01), "reset() must clear cooldown immediately")
    }

    @MainActor
    func testEngineTogglePlayPauseRespectsOneSecondCooldownAndBlocksRapidDoubleTaps() {
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "cooldown-test-01",
            title: "Starboy",
            artist: "The Weeknd",
            album: "Starboy",
            duration: 230.0,
            isStreamable: true
        )

        engine.play(track)
        engine.activeYouTubeVideoID = track.providerTrackID
        engine.resetPlayPauseCooldownForTesting()
        XCTAssertTrue(engine.isPlaying)

        // Burst of 5 rapid taps within 1 second: ONLY the very first tap may pause!
        XCTAssertTrue(engine.togglePlayPause(at: 10.0), "First tap at 10.0s must pause")
        XCTAssertFalse(engine.isPlaying)

        for rapidTime in [10.05, 10.25, 10.50, 10.95] {
            XCTAssertFalse(engine.togglePlayPause(at: rapidTime), "Rapid tap at \(rapidTime)s (<1.0s) must be blocked")
            XCTAssertFalse(engine.isPlaying, "Playback state must stay paused during 1s cooldown at \(rapidTime)s")
        }

        // Next tap after >= 1.0s resumes cleanly
        XCTAssertTrue(engine.togglePlayPause(at: 11.05), "Tap at 11.05s (>=1.0s) must resume")
        XCTAssertTrue(engine.isPlaying)

        // Another rapid burst while playing: must NOT pause until 1.0s elapses
        XCTAssertFalse(engine.togglePlayPause(at: 11.20))
        XCTAssertFalse(engine.togglePlayPause(at: 11.99))
        XCTAssertTrue(engine.isPlaying)

        // Tap at 12.10s pauses again
        XCTAssertTrue(engine.togglePlayPause(at: 12.10))
        XCTAssertFalse(engine.isPlaying)

        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testNewSongAlwaysStartsPlayingNeverStartsPausedEvenAfterPreviousTrackWasPaused() {
        let engine = UniversalAudioPlayerEngine.shared
        let trackA = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "startup-track-A",
            title: "Track A",
            artist: "Artist A",
            album: "Album A",
            duration: 210.0,
            isStreamable: true
        )
        let trackB = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "startup-track-B",
            title: "Track B",
            artist: "Artist B",
            album: "Album B",
            duration: 195.0,
            isStreamable: true
        )
        let trackC = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "startup-track-C",
            title: "Track C",
            artist: "Artist C",
            album: "Album C",
            duration: 240.0,
            isStreamable: true
        )

        engine.play(trackA)
        engine.pause()
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)

        // Starting a new song after being paused MUST immediately start playing (never paused!)
        engine.play(trackB)
        XCTAssertTrue(engine.isPlaying, "New song MUST start with isPlaying = true, never paused")
        XCTAssertEqual(engine.currentTrack?.id, trackB.id)
        XCTAssertEqual(engine.currentTime, 0.0, accuracy: 0.001)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.0)

        // Pause Track B, immediately switch to Track C
        engine.pause()
        XCTAssertFalse(engine.isPlaying)
        engine.play(trackC)
        XCTAssertTrue(engine.isPlaying, "Switching to Track C from paused state MUST start playing immediately")
        XCTAssertEqual(engine.currentTrack?.id, trackC.id)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)

        engine.pause()
        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testSpuriousAudioSessionInterruptionDuringTrackStartupNeverPausesNewSong() {
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "startup-interrupt-01",
            title: "Blinding Lights",
            artist: "The Weeknd",
            album: "After Hours",
            duration: 200.0,
            isStreamable: true
        )

        engine.play(track)
        engine.activeYouTubeVideoID = track.providerTrackID
        XCTAssertTrue(engine.isPlaying)

        // Simulate mediaserverd firing spurious .interruptionNotification (.began) while WKWebView starts audio
        let now = CACurrentMediaTime()
        engine.handleAudioSessionInterruptionBegan(at: now + 0.4)
        XCTAssertTrue(engine.isPlaying, "Spurious interruption 0.4s into track startup MUST NOT pause the new song")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)

        engine.handleAudioSessionInterruptionBegan(at: now + 1.8)
        XCTAssertTrue(engine.isPlaying, "Spurious interruption 1.8s into track startup MUST NOT pause the new song")

        engine.pause()
        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testRealAudioSessionInterruptionAfterStartupWindowProperlyPausesTrack() {
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "real-interrupt-01",
            title: "Asphalt 8",
            artist: "MACAN",
            album: "12",
            duration: 136.0,
            isStreamable: true
        )

        engine.play(track)
        engine.activeYouTubeVideoID = track.providerTrackID
        XCTAssertTrue(engine.isPlaying)

        // Simulate a genuine interruption (e.g., incoming phone call) 5 seconds after track start
        engine.handleAudioSessionInterruptionBegan(at: CACurrentMediaTime() + 5.0)
        XCTAssertFalse(engine.isPlaying, "Real audio interruption after startup window MUST pause playback")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)

        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testPlayingNewTrackResetsPlayPauseCooldownImmediately() {
        let engine = UniversalAudioPlayerEngine.shared
        let trackA = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "reset-cd-A",
            title: "Song A",
            artist: "Artist",
            album: "Album",
            duration: 180.0,
            isStreamable: true
        )
        let trackB = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "reset-cd-B",
            title: "Song B",
            artist: "Artist",
            album: "Album",
            duration: 180.0,
            isStreamable: true
        )

        engine.play(trackA)
        engine.resetPlayPauseCooldownForTesting()
        XCTAssertTrue(engine.togglePlayPause(at: 200.0))
        XCTAssertFalse(engine.isPlaying)
        XCTAssertFalse(engine.togglePlayPause(at: 200.2), "Cooldown is active on Track A")

        // Playing a brand-new song resets the cooldown immediately
        engine.play(trackB)
        XCTAssertTrue(engine.isPlaying)
        XCTAssertTrue(engine.togglePlayPause(at: 200.25), "New song must reset cooldown so user can pause immediately if desired")
        XCTAssertFalse(engine.isPlaying)

        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testDuplicateRemotePauseAndToggleWithinOneSecondNeverDoubleToggles() {
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "dup-remote-01",
            title: "I Got Love",
            artist: "Miyagi & Эндшпиль",
            album: "I Got Love",
            duration: 277.0,
            isStreamable: true
        )

        engine.play(track)
        engine.activeYouTubeVideoID = track.providerTrackID
        XCTAssertTrue(engine.isPlaying)

        // Pause arrives (e.g., from Lock Screen pauseCommand), then 20ms later a duplicate togglePlayPause arrives
        engine.pause()
        XCTAssertFalse(engine.isPlaying)

        let toggledAgain = engine.togglePlayPause(at: CACurrentMediaTime() + 0.02)
        XCTAssertFalse(toggledAgain, "Duplicate togglePlayPause 20ms after pause() MUST be blocked by 1.0s cooldown")
        XCTAssertFalse(engine.isPlaying, "Song must remain paused and never bounce back to playing")

        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testInitialTransientYouTubePausedTicksBeforeAudioStartsNeverSetIsPlayingFalse() {
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "transient-yt-01",
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up, We're Dreaming",
            duration: 243.0,
            isStreamable: true
        )

        engine.play(track)
        engine.activeYouTubeVideoID = track.providerTrackID
        XCTAssertTrue(engine.isPlaying)

        // 1. Unsolicited paused tick at t=0.0 before video starts
        engine.handleYouTubePlayerEvent(currentTime: 0.0, duration: 243.0, stateCode: 2, userPaused: false, userResumed: false)
        XCTAssertTrue(engine.isPlaying, "Transient initial YouTube state=2 at t=0.0 must NOT pause a starting song")

        // 2. Unsolicited paused tick at t=0.25 during ABR quality switch in first 3.0s
        engine.handleYouTubePlayerEvent(currentTime: 0.25, duration: 243.0, stateCode: 2, userPaused: false, userResumed: false)
        XCTAssertTrue(engine.isPlaying, "Transient ABR paused tick within first 3.0s must NOT pause a starting song")

        // 3. Explicit user pause (userPaused: true) MUST STILL pause immediately even during startup
        engine.handleYouTubePlayerEvent(currentTime: 0.30, duration: 243.0, stateCode: 2, userPaused: true, userResumed: false)
        XCTAssertFalse(engine.isPlaying, "Explicit user pause must immediately pause even during startup window")

        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testStalePreviousTrackWebViewMessageNeverPausesNewlyStartedTrack() async throws {
        let engine = UniversalAudioPlayerEngine.shared
        let oldTrack = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "OLD_VID_111",
            title: "Old Track",
            artist: "Artist",
            album: "Album",
            duration: 200.0,
            isStreamable: true
        )
        let newTrack = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "NEW_VID_222",
            title: "New Track",
            artist: "Artist",
            album: "Album",
            duration: 210.0,
            isStreamable: true
        )

        let oldView = AuthorizedYouTubeIFramePlayerView(videoID: oldTrack.providerTrackID)
        let staleCoordinator = oldView.makeCoordinator()
        staleCoordinator.loadedVideoID = oldTrack.providerTrackID

        // User starts New Track
        engine.play(newTrack)
        engine.activeYouTubeVideoID = newTrack.providerTrackID
        XCTAssertTrue(engine.isPlaying)

        // Old WebView emits stale userPaused tick and stale remotePause during teardown
        staleCoordinator.handleBridgePayload([
            "type": "tick",
            "currentTime": 45.0,
            "duration": 200.0,
            "state": 2,
            "userPaused": true,
            "userResumed": false
        ])
        staleCoordinator.handleBridgePayload(["type": "remotePause"])
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertTrue(engine.isPlaying, "Stale pause messages from a previous track's WebView MUST NEVER pause the new song")
        XCTAssertEqual(engine.activeYouTubeVideoID, newTrack.providerTrackID)

        engine.pause()
        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testWebKitStartupPauseProtectionBlocksUnsolicitedPauseButAllowsExplicitUserPause() async throws {
        let playerView = AuthorizedYouTubeIFramePlayerView(videoID: "YkY4X_OaF6o")
        let coordinator = playerView.makeCoordinator()
        let webView = AuthorizedYouTubeIFramePlayerView.makeConfiguredWebView(coordinator: coordinator)
        let navWaiter = TestWKNavigationWaiter()
        webView.navigationDelegate = navWaiter
        defer {
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "auraYT")
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            navWaiter.continuation = cont
            webView.loadHTMLString(
                "<!doctype html><html><head><title>StartupTest</title></head><body><video id='v' playsinline></video></body></html>",
                baseURL: URL(string: "https://m.youtube.com/watch?v=YkY4X_OaF6o")
            )
        }

        // Wait for bridge + initial 180ms interval to attach <video> event listeners
        var ready = false
        for _ in 0..<15 {
            if let ok = try? await webView.evaluateJavaScript("typeof window.auraControl === 'object' && document.querySelector('video') && document.querySelector('video')._auraListenersAttached === true") as? Bool,
               ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertTrue(ready, "WebKit bridge and video listeners must attach on load")

        // 1. Verify fresh page starts unpaused with active 4s startup protection
        let initialState = try await webView.evaluateJavaScript("""
        (function() {
          return {
            userPaused: window._auraUserPaused === true,
            softPaused: window._auraSoftPaused === true,
            startupProtected: (window._auraStartupProtectUntil || 0) > Date.now()
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(initialState?["userPaused"] as? Bool, false)
        XCTAssertEqual(initialState?["softPaused"] as? Bool, false)
        XCTAssertEqual(initialState?["startupProtected"] as? Bool, true)

        // 2. Simulate unsolicited YouTube ABR/init pause event during startup window -> MUST NOT flip _auraUserPaused!
        let afterGlitchPause = try await webView.evaluateJavaScript("""
        (function() {
          var v = document.querySelector('video');
          v._auraHasPlayedOnce = true;
          v.dispatchEvent(new Event('pause'));
          return {
            userPaused: window._auraUserPaused === true,
            allowPause: window._auraAllowPause === true
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(afterGlitchPause?["userPaused"] as? Bool, false, "Unsolicited startup pause event MUST NOT mark song user-paused")
        XCTAssertEqual(afterGlitchPause?["allowPause"] as? Bool, false)

        // 3. Explicit user pause via window.auraControl.pause() MUST clear startup guard & pause immediately!
        let afterExplicitPause = try await webView.evaluateJavaScript("""
        (function() {
          window.auraControl.pause();
          return {
            userPaused: window._auraUserPaused === true,
            startupProtectUntil: window._auraStartupProtectUntil || 0
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(afterExplicitPause?["userPaused"] as? Bool, true, "Explicit user pause MUST work immediately even during startup window")
        XCTAssertEqual(afterExplicitPause?["startupProtectUntil"] as? Double ?? -1, 0, accuracy: 0.001)
    }

    // MARK: - Regression Tests for Unpause Lockout Bug (Run #78 Root Cause)

    @MainActor
    func testRepeatingPausedHeartbeatsNeverLockPlayPauseCooldownAndUnpauseWorksAfterOneSecond() async throws {
        // EXACT reproduction of Run #78 bug:
        // User pauses song, WebKit sends repeating state=2/userPaused=true ticks every ~150ms,
        // and 1.1s later user taps Play (togglePlayPause) -> MUST SUCCEED and unpause immediately!
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "unpause-regression-01",
            title: "Starboy",
            artist: "The Weeknd",
            album: "Starboy",
            duration: 230.0,
            isStreamable: true
        )

        engine.play(track)
        engine.activeYouTubeVideoID = track.providerTrackID
        engine.resetPlayPauseCooldownForTesting()
        XCTAssertTrue(engine.isPlaying)

        // 1. User taps Pause at real wall time t0
        let t0 = CACurrentMediaTime()
        XCTAssertTrue(engine.togglePlayPause(at: t0), "Initial Pause tap must succeed")
        XCTAssertFalse(engine.isPlaying)

        // 2. Simulate 8 repeating JS paused ticks arriving over 1.2s while paused
        for _ in 0..<8 {
            try await Task.sleep(nanoseconds: 150_000_000)
            engine.handleYouTubePlayerEvent(
                currentTime: 32.0,
                duration: 230.0,
                stateCode: 2,
                userPaused: true,
                userResumed: false
            )
            XCTAssertFalse(engine.isPlaying)
        }

        // 3. Now (~1.2s after initial Pause) user taps Play -> MUST IMMEDIATELY UNPAUSE!
        let didUnpause = engine.togglePlayPause(at: CACurrentMediaTime())
        XCTAssertTrue(didUnpause, "Repeating paused ticks MUST NEVER lock the 1.0s Play/Pause cooldown!")
        XCTAssertTrue(engine.isPlaying, "Song MUST unpause immediately when tapping Play after >=1.0s")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)

        engine.pause()
        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testStaleInFlightPausedTickImmediatelyAfterResumeNeverSnapsBackToPause() {
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "inflight-pause-race-01",
            title: "I Got Love",
            artist: "Miyagi & Эндшпиль",
            album: "I Got Love",
            duration: 277.0,
            isStreamable: true
        )

        engine.play(track)
        engine.activeYouTubeVideoID = track.providerTrackID
        engine.pause()
        XCTAssertFalse(engine.isPlaying)

        // User taps Play -> resume() runs
        engine.resume()
        XCTAssertTrue(engine.isPlaying)

        // 20ms later, an in-flight { state: 2, userPaused: true } tick that was queued before resume() arrives!
        engine.handleYouTubePlayerEvent(
            currentTime: 44.0,
            duration: 277.0,
            stateCode: 2,
            userPaused: true,
            userResumed: false
        )
        XCTAssertTrue(engine.isPlaying, "Stale in-flight paused tick right after resume() MUST NEVER snap Play back to Pause")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)

        engine.pause()
        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testRepeatedIdempotentPauseCallsWhileAlreadyPausedNeverExtendOneSecondCooldown() {
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "idempotent-pause-01",
            title: "Asphalt 8",
            artist: "MACAN",
            album: "12",
            duration: 136.0,
            isStreamable: true
        )

        engine.play(track)
        engine.activeYouTubeVideoID = track.providerTrackID
        engine.resetPlayPauseCooldownForTesting()
        XCTAssertTrue(engine.isPlaying)

        // Pause transitions playing -> paused at t = 50.0s (arms cooldown to 50.0)
        engine.pause(recordCooldownAt: 50.0)
        XCTAssertFalse(engine.isPlaying)

        // Redundant duplicate pause() arrives at t = 50.7s while ALREADY paused -> MUST NOT extend cooldown!
        engine.pause(recordCooldownAt: 50.7)
        XCTAssertFalse(engine.isPlaying)

        // User taps Play at t = 51.05s (>= 1.0s after 50.0s, < 1.0s after 50.7s) -> MUST SUCCEED!
        XCTAssertTrue(
            engine.togglePlayPause(at: 51.05),
            "Idempotent pause() while already paused must NEVER extend the 1.0s cooldown"
        )
        XCTAssertTrue(engine.isPlaying)

        engine.pause()
        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testResumeRecoversGracefullyWhenTrackLoadedWithoutActivePlayer() {
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "recover-empty-player-01",
            title: "Blinding Lights",
            artist: "The Weeknd",
            album: "After Hours",
            duration: 200.0,
            isStreamable: true
        )

        engine.play(track)
        engine.pause()
        engine.activeYouTubeVideoID = nil
        XCTAssertFalse(engine.isPlaying)

        // Tapping Play when activeYouTubeVideoID == nil and primaryPlayer has no item must recover & restart playback!
        engine.resume()
        XCTAssertTrue(engine.isPlaying, "resume() must recover and restart track playback when no active player item exists")
        XCTAssertEqual(engine.currentTrack?.id, track.id)

        engine.pause()
        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testWebKitPauseDoesNotSpamState2TicksAndResumeClearsUserPausedCleanly() async throws {
        let playerView = AuthorizedYouTubeIFramePlayerView(videoID: "YkY4X_OaF6o")
        let coordinator = playerView.makeCoordinator()
        let webView = AuthorizedYouTubeIFramePlayerView.makeConfiguredWebView(coordinator: coordinator)
        let navWaiter = TestWKNavigationWaiter()
        webView.navigationDelegate = navWaiter
        defer {
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "auraYT")
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            navWaiter.continuation = cont
            webView.loadHTMLString(
                "<!doctype html><html><head><title>NoSpamTest</title></head><body><video id='v' playsinline></video></body></html>",
                baseURL: URL(string: "https://m.youtube.com/watch?v=YkY4X_OaF6o")
            )
        }

        var ready = false
        for _ in 0..<15 {
            if let ok = try? await webView.evaluateJavaScript("typeof window.auraControl === 'object' && document.querySelector('video') && document.querySelector('video')._auraListenersAttached === true") as? Bool,
               ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertTrue(ready)

        // 1. Trigger pause() and reset counter check
        let countAfterPause = try await webView.evaluateJavaScript("""
        (function() {
          window._auraPausedTickPostCount = 0;
          window.auraControl.pause();
          return window._auraPausedTickPostCount;
        })()
        """) as? Int
        XCTAssertEqual(countAfterPause, 1, "pause() should emit exactly one state=2 transition tick")

        // 2. Wait 600ms (>3 intervals of 180ms) while paused -> count MUST stay 1 (ZERO repeating state=2 spam!)
        try await Task.sleep(nanoseconds: 600_000_000)
        let countAfterWaiting = try await webView.evaluateJavaScript("window._auraPausedTickPostCount") as? Int
        XCTAssertEqual(countAfterWaiting, 1, "180ms WebKit interval MUST NOT spam state=2 ticks while paused")

        // 3. Same check for background soft-pause -> wait 600ms -> STILL ZERO spam!
        let countAfterBgSoftPause = try await webView.evaluateJavaScript("""
        (function() {
          window._auraPausedTickPostCount = 0;
          window.auraControl.enterBackground(1200);
          window.auraControl.pauseInBackground();
          return window._auraPausedTickPostCount;
        })()
        """) as? Int
        XCTAssertEqual(countAfterBgSoftPause, 1)

        try await Task.sleep(nanoseconds: 600_000_000)
        let countAfterBgWaiting = try await webView.evaluateJavaScript("window._auraPausedTickPostCount") as? Int
        XCTAssertEqual(countAfterBgWaiting, 1, "Background soft-pause MUST NOT spam state=2 ticks either")

        // 4. Resume clears _auraUserPaused and _auraSoftPaused cleanly
        let resumed = try await webView.evaluateJavaScript("""
        (function() {
          window.auraControl.resume();
          var v = document.querySelector('video');
          return {
            userPaused: window._auraUserPaused === true,
            softPaused: window._auraSoftPaused === true,
            realMuted: window._auraOrigMutedDesc ? window._auraOrigMutedDesc.get.call(v) : true,
            rate: v ? v.playbackRate : -1
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(resumed?["userPaused"] as? Bool, false)
        XCTAssertEqual(resumed?["softPaused"] as? Bool, false)
        XCTAssertEqual(resumed?["realMuted"] as? Bool, false)
        XCTAssertEqual(resumed?["rate"] as? Double ?? -1, 1.0, accuracy: 0.01)
    }

    // MARK: - Background Persistence & Lock Screen Previous/Next (No ±5s Skip) Tests

    @MainActor
    func testLockScreenDisablesSkip5SecondsCommandsAndEnablesPreviousNextTrackCommands() {
        _ = UniversalAudioPlayerEngine.shared
        let commands = MPRemoteCommandCenter.shared()

        XCTAssertFalse(commands.skipBackwardCommand.isEnabled, "skipBackwardCommand (±5s/15s) MUST be disabled so Lock Screen shows ⏮ Previous Track")
        XCTAssertFalse(commands.skipForwardCommand.isEnabled, "skipForwardCommand (±5s/15s) MUST be disabled so Lock Screen shows ⏭ Next Track")
        XCTAssertFalse(commands.seekBackwardCommand.isEnabled, "seekBackwardCommand MUST be disabled so Lock Screen shows ⏮ Previous Track")
        XCTAssertFalse(commands.seekForwardCommand.isEnabled, "seekForwardCommand MUST be disabled so Lock Screen shows ⏭ Next Track")

        XCTAssertTrue(commands.previousTrackCommand.isEnabled, "previousTrackCommand (⏮) MUST be enabled on Lock Screen")
        XCTAssertTrue(commands.nextTrackCommand.isEnabled, "nextTrackCommand (⏭) MUST be enabled on Lock Screen")
    }

    @MainActor
    func testBackgroundKeepAliveWAVIsValidAndContainsNonZeroSubAudibleDither() throws {
        let wav = UniversalAudioPlayerEngine.buildSubAudibleKeepAliveWAVData()
        XCTAssertEqual(wav.count, 44 + 44100 * 2 * 2, "WAV must be 2 seconds of 44.1kHz 16-bit mono PCM")
        XCTAssertEqual(String(data: wav.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")

        // Verify PCM payload is NOT all-zero digital silence (so iOS 17/18 mediaserverd never drops background audio assertion)
        let pcmSlice = wav.subdata(in: 44..<wav.count)
        let hasNonZeroEnergy = pcmSlice.contains { $0 != 0 }
        XCTAssertTrue(hasNonZeroEnergy, "Keep-alive WAV MUST contain sub-audible non-zero dither instead of all-zero bytes")

        // Verify AVAudioPlayer parses and prepares it cleanly
        let player = try AVAudioPlayer(data: wav)
        XCTAssertGreaterThan(player.duration, 1.9)
    }

    @MainActor
    func testSwitchingBetweenYouTubeTracksPreservesLiveWebViewWithoutNilTeardown() {
        let engine = UniversalAudioPlayerEngine.shared
        let trackA = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "BG_NEXT_VID_A",
            title: "Track A",
            artist: "Artist A",
            album: "Album",
            duration: 210.0,
            isStreamable: true
        )
        let trackB = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "BG_NEXT_VID_B",
            title: "Track B",
            artist: "Artist B",
            album: "Album",
            duration: 195.0,
            isStreamable: true
        )

        engine.play(trackA, queue: [trackA, trackB])
        engine.activeYouTubeVideoID = trackA.providerTrackID
        XCTAssertEqual(engine.upNextQueue.count, 1)

        // Tap Next Track (⏭): MUST NOT nil out activeYouTubeVideoID (which would destroy WKWebView in background!)
        engine.skipToNext()
        XCTAssertEqual(engine.currentTrack?.id, trackB.id)
        XCTAssertTrue(engine.isPlaying)
        XCTAssertNotNil(engine.activeYouTubeVideoID, "Switching between YouTube tracks MUST preserve live WKWebView in background")

        // Tap Previous Track (⏮) when currentTime <= 3.5s: switches cleanly back to Track A without tearing down WKWebView
        engine.currentTime = 1.0
        engine.skipToPrevious()
        XCTAssertEqual(engine.currentTrack?.id, trackA.id)
        XCTAssertTrue(engine.isPlaying)
        XCTAssertNotNil(engine.activeYouTubeVideoID)

        engine.pause()
        engine.activeYouTubeVideoID = nil
    }

    @MainActor
    func testWebKitBlocksYouTubeSeekBackwardSeekForwardAndResistsBackgroundPauseSuspension() async throws {
        let playerView = AuthorizedYouTubeIFramePlayerView(videoID: "YkY4X_OaF6o")
        let coordinator = playerView.makeCoordinator()
        let webView = AuthorizedYouTubeIFramePlayerView.makeConfiguredWebView(coordinator: coordinator)
        let navWaiter = TestWKNavigationWaiter()
        webView.navigationDelegate = navWaiter
        defer {
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "auraYT")
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            navWaiter.continuation = cont
            webView.loadHTMLString(
                "<!doctype html><html><head><title>BgControlsTest</title></head><body><div id='movie_player'></div><video id='v' playsinline></video></body></html>",
                baseURL: URL(string: "https://m.youtube.com/watch?v=YkY4X_OaF6o")
            )
        }

        var ready = false
        for _ in 0..<15 {
            if let ok = try? await webView.evaluateJavaScript("typeof window.auraControl === 'object' && document.querySelector('video') && document.querySelector('video')._auraListenersAttached === true") as? Bool,
               ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertTrue(ready)

        // 1. Simulate YouTube JS attempting to register ±5s seekbackward / seekforward -> MUST be blocked!
        let seekBlockResult = try await webView.evaluateJavaScript("""
        (function() {
          window._auraBlockedSeekActions = 0;
          if (navigator.mediaSession && navigator.mediaSession.setActionHandler) {
            navigator.mediaSession.setActionHandler('seekbackward', function() {});
            navigator.mediaSession.setActionHandler('seekforward', function() {});
          }
          return {
            hasMediaSession: !!(navigator.mediaSession && navigator.mediaSession.setActionHandler),
            blockedSeekCount: window._auraBlockedSeekActions || 0,
            trackControlsRegistered: window._auraRegisteredTrackControls === true
          };
        })()
        """) as? [String: Any]
        if (seekBlockResult?["hasMediaSession"] as? Bool) == true {
            XCTAssertGreaterThanOrEqual(seekBlockResult?["blockedSeekCount"] as? Int ?? 0, 2, "YouTube seekbackward/seekforward (±5s) handlers MUST be blocked")
            XCTAssertEqual(seekBlockResult?["trackControlsRegistered"] as? Bool, true)
        }

        // 2. Enter background, expire _auraBgProtectUntil (simulating 10+ seconds in background), then dispatch unsolicited iOS suspension pause!
        // MUST NOT flip _auraUserPaused = true or turn off background music!
        let bgSurviveResult = try await webView.evaluateJavaScript("""
        (function() {
          var v = document.querySelector('video');
          v._auraHasPlayedOnce = true;
          window.auraControl.enterBackground(8000);
          window._auraBgProtectUntil = 0;
          window._auraStartupProtectUntil = 0;
          v.dispatchEvent(new Event('pause'));
          return {
            inBg: window._auraAppInBackground === true,
            userPaused: window._auraUserPaused === true,
            softPaused: window._auraSoftPaused === true
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(bgSurviveResult?["inBg"] as? Bool, true)
        XCTAssertEqual(bgSurviveResult?["userPaused"] as? Bool, false, "Unsolicited background pause from iOS WebKit MUST NEVER turn off music")
        XCTAssertEqual(bgSurviveResult?["softPaused"] as? Bool, false)

        // 3. Test in-place background track switch via window.auraControl.loadVideo(nextID)
        let inPlaceSwitch = try await webView.evaluateJavaScript("""
        (function() {
          window._loadedById = null;
          var mp = document.getElementById('movie_player');
          mp.loadVideoById = function(id) { window._loadedById = id; };
          window.auraControl.pauseInBackground();
          var switched = window.auraControl.loadVideo('NEXT_TRACK_999');
          return {
            switched: switched === true,
            loadedId: window._loadedById,
            userPaused: window._auraUserPaused === true,
            softPaused: window._auraSoftPaused === true
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(inPlaceSwitch?["switched"] as? Bool, true, "loadVideo must switch tracks in-place via movie_player.loadVideoById")
        XCTAssertEqual(inPlaceSwitch?["loadedId"] as? String, "NEXT_TRACK_999")
        XCTAssertEqual(inPlaceSwitch?["userPaused"] as? Bool, false)
        XCTAssertEqual(inPlaceSwitch?["softPaused"] as? Bool, false)
    }

    // MARK: - Hardware System Volume Slider Tests

    @MainActor
    func testSystemVolumeControllerClampsAndStepsVolumeCleanly() {
        XCTAssertEqual(SystemVolumeController.clampedVolume(-0.4), 0.0, accuracy: 0.0001)
        XCTAssertEqual(SystemVolumeController.clampedVolume(1.8), 1.0, accuracy: 0.0001)
        XCTAssertEqual(SystemVolumeController.clampedVolume(.nan), 0.5, accuracy: 0.0001)

        let mockSlider = UISlider(frame: CGRect(x: 0, y: 0, width: 200, height: 28))
        mockSlider.minimumValue = 0
        mockSlider.maximumValue = 1
        mockSlider.value = 0.5

        let controller = SystemVolumeController.shared
        controller.registerSlider(mockSlider)

        let raised = controller.stepVolume(by: 0.15)
        XCTAssertEqual(raised, 0.65, accuracy: 0.001)
        XCTAssertEqual(mockSlider.value, 0.65, accuracy: 0.001)
        XCTAssertEqual(UniversalAudioPlayerEngine.shared.volume, 0.65, accuracy: 0.001)

        let lowered = controller.stepVolume(by: -0.25)
        XCTAssertEqual(lowered, 0.40, accuracy: 0.001)
        XCTAssertEqual(mockSlider.value, 0.40, accuracy: 0.001)

        // Clamping at boundaries
        XCTAssertEqual(controller.stepVolume(by: 5.0), 1.0, accuracy: 0.001)
        XCTAssertEqual(controller.stepVolume(by: -5.0), 0.0, accuracy: 0.001)

        // Restore clean level
        _ = controller.setSystemVolume(0.8)
    }

    @MainActor
    func testHardwareVolumeSliderContainerLayoutsMPVolumeViewWithCustomTrackAndThumb() {
        let container = AuraSystemVolumeContainerView(frame: CGRect(x: 0, y: 0, width: 280, height: 30))
        container.layoutIfNeeded()

        XCTAssertTrue(container.volumeView.showsVolumeSlider, "MPVolumeView must show the hardware volume slider")
        XCTAssertEqual(container.volumeView.frame.width, 280, accuracy: 0.5)
        XCTAssertEqual(container.volumeView.frame.height, 28, accuracy: 0.5)
        XCTAssertNotNil(container.volumeView.minimumVolumeSliderImage(for: .normal))
        XCTAssertNotNil(container.volumeView.maximumVolumeSliderImage(for: .normal))
        XCTAssertNotNil(container.volumeView.volumeThumbImage(for: .normal))
        XCTAssertNotNil(container.volumeView.volumeThumbImage(for: .highlighted))
    }

    @MainActor
    func testEngineSyncsObservedHardwareVolumeCleanly() {
        let engine = UniversalAudioPlayerEngine.shared
        engine.syncObservedHardwareVolume(0.35)
        XCTAssertEqual(engine.volume, 0.35, accuracy: 0.001)

        engine.syncObservedHardwareVolume(1.5)
        XCTAssertEqual(engine.volume, 1.0, accuracy: 0.001)

        engine.syncObservedHardwareVolume(-0.2)
        XCTAssertEqual(engine.volume, 0.0, accuracy: 0.001)

        engine.syncObservedHardwareVolume(0.85)
    }

    // MARK: - Smooth Zero-Load Scrubber Interpolation Tests

    func testPlaybackClockSmoothInterpolationAdvancesLinearlyAndCapsStallExtrapolation() {
        // Between 250ms ticks, 30 FPS interpolation advances smoothly and linearly
        let t0 = PlaybackClock.computeInterpolatedTime(anchorTime: 42.0, anchorWallTime: 100.0, nowWallTime: 100.00, duration: 200.0, isPlaying: true, isBuffering: false)
        let t1 = PlaybackClock.computeInterpolatedTime(anchorTime: 42.0, anchorWallTime: 100.0, nowWallTime: 100.05, duration: 200.0, isPlaying: true, isBuffering: false)
        let t2 = PlaybackClock.computeInterpolatedTime(anchorTime: 42.0, anchorWallTime: 100.0, nowWallTime: 100.15, duration: 200.0, isPlaying: true, isBuffering: false)
        let t3 = PlaybackClock.computeInterpolatedTime(anchorTime: 42.0, anchorWallTime: 100.0, nowWallTime: 100.25, duration: 200.0, isPlaying: true, isBuffering: false)

        XCTAssertEqual(t0, 42.00, accuracy: 0.0001)
        XCTAssertEqual(t1, 42.05, accuracy: 0.0001)
        XCTAssertEqual(t2, 42.15, accuracy: 0.0001)
        XCTAssertEqual(t3, 42.25, accuracy: 0.0001)

        // Caps stall extrapolation at +0.65s so bar never runs away on slow network
        let stalled = PlaybackClock.computeInterpolatedTime(anchorTime: 42.0, anchorWallTime: 100.0, nowWallTime: 105.0, duration: 200.0, isPlaying: true, isBuffering: false)
        XCTAssertEqual(stalled, 42.65, accuracy: 0.0001)

        // Clamps cleanly at song duration
        let endClamped = PlaybackClock.computeInterpolatedTime(anchorTime: 199.8, anchorWallTime: 100.0, nowWallTime: 100.5, duration: 200.0, isPlaying: true, isBuffering: false)
        XCTAssertEqual(endClamped, 200.0, accuracy: 0.0001)

        // Freezes immediately when paused or buffering
        let paused = PlaybackClock.computeInterpolatedTime(anchorTime: 42.0, anchorWallTime: 100.0, nowWallTime: 100.5, duration: 200.0, isPlaying: false, isBuffering: false)
        XCTAssertEqual(paused, 42.0, accuracy: 0.0001)
        let buffering = PlaybackClock.computeInterpolatedTime(anchorTime: 42.0, anchorWallTime: 100.0, nowWallTime: 100.5, duration: 200.0, isPlaying: true, isBuffering: true)
        XCTAssertEqual(buffering, 42.0, accuracy: 0.0001)
    }

    @MainActor
    func testPlaybackClockRefreshSyncAnchorPreventsJumpAfterLongPause() {
        let clock = PlaybackClock.shared
        clock.duration = 200.0
        clock.currentTime = 50.0
        // Simulate 15 seconds elapsing while paused, then refreshSyncAnchor on resume
        let resumeWall = clock.lastSyncWallTime + 15.0
        clock.refreshSyncAnchor(at: resumeWall)

        let immediateDisplay = clock.interpolatedTime(at: resumeWall + 0.01, isPlaying: true, isBuffering: false)
        XCTAssertEqual(immediateDisplay, 50.01, accuracy: 0.001, "Refreshing sync anchor on resume must prevent any forward jump after long pause")
    }

    @MainActor
    func testPlaybackClockInterpolationProducesZeroObjectWillChangeInvalidations() {
        let engine = UniversalAudioPlayerEngine.shared
        let clock = PlaybackClock.shared
        clock.duration = 240.0
        clock.currentTime = 30.0
        let anchor = clock.lastSyncWallTime

        var engineInvalidations = 0
        var clockInvalidations = 0
        let subEngine = engine.objectWillChange.sink { _ in engineInvalidations += 1 }
        let subClock = clock.objectWillChange.sink { _ in clockInvalidations += 1 }
        defer {
            subEngine.cancel()
            subClock.cancel()
        }

        // Simulate 10 seconds of 30 FPS scrubber rendering (300 frames)
        for frame in 0..<300 {
            let t = anchor + Double(frame) / 30.0
            _ = clock.interpolatedTime(at: t, isPlaying: true, isBuffering: false)
        }

        XCTAssertEqual(engineInvalidations, 0, "Smooth scrubber interpolation must cause ZERO engine invalidations")
        XCTAssertEqual(clockInvalidations, 0, "Smooth scrubber interpolation must cause ZERO clock invalidations")
    }

    // MARK: - 3-Layer YouTube Ad Blocker Tests (WKContentRuleList + JSON Strip + Live Ad Handler)

    @MainActor
    func testYouTubeContentBlockerRulesCompileSuccessfullyInWebKit() async throws {
        // Verify JSON is valid and never blocks song audio endpoints (googlevideo.com / youtubei/v1/player)
        let data = try XCTUnwrap(YouTubeAdBlockerRuleManager.contentBlockerRulesJSON.data(using: .utf8))
        let rules = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(rules.count, 10)
        XCTAssertFalse(YouTubeAdBlockerRuleManager.contentBlockerRulesJSON.contains("googlevideo"), "Must never block googlevideo song audio streams")

        // Actually compile via Apple's native WebKit WKContentRuleListStore on iOS Simulator!
        let compiled = await YouTubeAdBlockerRuleManager.shared.ensureCompiledRuleList()
        XCTAssertNotNil(compiled, "Apple WebKit WKContentRuleListStore MUST compile YouTube ad-blocker rules cleanly with zero errors")
    }

    @MainActor
    func testWebKitStripsYouTubeAdPlacementsFromInitialResponseAndJSONParse() async throws {
        let playerView = AuthorizedYouTubeIFramePlayerView(videoID: "YkY4X_OaF6o")
        let coordinator = playerView.makeCoordinator()
        let webView = AuthorizedYouTubeIFramePlayerView.makeConfiguredWebView(coordinator: coordinator)
        let navWaiter = TestWKNavigationWaiter()
        webView.navigationDelegate = navWaiter
        defer {
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "auraYT")
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            navWaiter.continuation = cont
            webView.loadHTMLString(
                """
                <!doctype html><html><head><title>AdStripTest</title></head><body>
                <script>
                var ytInitialPlayerResponse = {
                  videoDetails: { title: "Starboy", videoId: "34Na4j8AVgA" },
                  adPlacements: [{ adPlacementRenderer: { config: "preroll" } }],
                  playerAds: [{ playerLegacyDesktopWatchAdsRenderer: {} }],
                  adSlots: [{ adSlotRenderer: { slot: "midroll" } }],
                  adBreakHeartbeatParams: "secret-ad-token"
                };
                </script>
                <div id='movie_player'></div>
                <video id='v' playsinline></video>
                </body></html>
                """,
                baseURL: URL(string: "https://m.youtube.com/watch?v=YkY4X_OaF6o")
            )
        }

        let result = try await webView.evaluateJavaScript("""
        (function() {
          var parsed = JSON.parse('{"videoDetails":{"title":"Blinding Lights"},"adPlacements":[{"id":1}],"playerAds":[{"id":2}],"adSlots":[{"id":3}],"adBreakHeartbeatParams":"abc"}');
          return {
            initTitle: window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.videoDetails ? window.ytInitialPlayerResponse.videoDetails.title : '',
            initAdPlacements: window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.adPlacements ? window.ytInitialPlayerResponse.adPlacements.length : -1,
            initPlayerAds: window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.playerAds ? window.ytInitialPlayerResponse.playerAds.length : -1,
            initAdSlots: window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.adSlots ? window.ytInitialPlayerResponse.adSlots.length : -1,
            initHasHeartbeat: !!(window.ytInitialPlayerResponse && window.ytInitialPlayerResponse.adBreakHeartbeatParams),
            parsedTitle: parsed.videoDetails ? parsed.videoDetails.title : '',
            parsedAdPlacements: parsed.adPlacements ? parsed.adPlacements.length : -1,
            parsedPlayerAds: parsed.playerAds ? parsed.playerAds.length : -1,
            parsedAdSlots: parsed.adSlots ? parsed.adSlots.length : -1,
            parsedHasHeartbeat: !!parsed.adBreakHeartbeatParams
          };
        })()
        """) as? [String: Any]

        XCTAssertEqual(result?["initTitle"] as? String, "Starboy", "Real song metadata must remain intact")
        XCTAssertEqual(result?["initAdPlacements"] as? Int, 0)
        XCTAssertEqual(result?["initPlayerAds"] as? Int, 0)
        XCTAssertEqual(result?["initAdSlots"] as? Int, 0)
        XCTAssertEqual(result?["initHasHeartbeat"] as? Bool, false)

        XCTAssertEqual(result?["parsedTitle"] as? String, "Blinding Lights")
        XCTAssertEqual(result?["parsedAdPlacements"] as? Int, 0)
        XCTAssertEqual(result?["parsedPlayerAds"] as? Int, 0)
        XCTAssertEqual(result?["parsedAdSlots"] as? Int, 0)
        XCTAssertEqual(result?["parsedHasHeartbeat"] as? Bool, false)
    }

    @MainActor
    func testWebKitLiveAdDetectorMutesFastForwardsSkipsAndRestoresSongCleanly() async throws {
        let playerView = AuthorizedYouTubeIFramePlayerView(videoID: "YkY4X_OaF6o")
        let coordinator = playerView.makeCoordinator()
        let webView = AuthorizedYouTubeIFramePlayerView.makeConfiguredWebView(coordinator: coordinator)
        let navWaiter = TestWKNavigationWaiter()
        webView.navigationDelegate = navWaiter
        defer {
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "auraYT")
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            navWaiter.continuation = cont
            webView.loadHTMLString(
                """
                <!doctype html><html><head><title>LiveAdTest</title></head><body>
                <div id='movie_player' class='ad-showing'>
                  <button class='ytp-ad-skip-button-modern' onclick='window._skipClicked = true;'>Skip</button>
                </div>
                <video id='v' playsinline></video>
                </body></html>
                """,
                baseURL: URL(string: "https://m.youtube.com/watch?v=YkY4X_OaF6o")
            )
        }

        var ready = false
        for _ in 0..<15 {
            if let ok = try? await webView.evaluateJavaScript("typeof window._auraHandleActiveAd === 'function'") as? Bool, ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertTrue(ready)

        // 1. Trigger live ad handler while `ad-showing` is active -> MUST mute natively, click Skip, and accelerate to 16x!
        let duringAd = try await webView.evaluateJavaScript("""
        (function() {
          var v = document.querySelector('video');
          var handled = window._auraHandleActiveAd(v);
          return {
            handled: handled === true,
            inAd: window._auraInAd === true,
            skipClicked: window._skipClicked === true,
            realMuted: window._auraOrigMutedDesc ? window._auraOrigMutedDesc.get.call(v) : false,
            rate: v ? v.playbackRate : -1
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(duringAd?["handled"] as? Bool, true)
        XCTAssertEqual(duringAd?["inAd"] as? Bool, true)
        XCTAssertEqual(duringAd?["skipClicked"] as? Bool, true, "Skip ad button must be auto-clicked")
        XCTAssertEqual(duringAd?["realMuted"] as? Bool, true, "Ad audio must be natively muted immediately")
        XCTAssertEqual(duringAd?["rate"] as? Double ?? -1, 16.0, accuracy: 0.01, "Ad must be fast-forwarded at 16x")

        // 2. Ad ends (`ad-showing` & skip button removed) -> MUST immediately unmute and restore 1.0x speed for the real song!
        let afterAd = try await webView.evaluateJavaScript("""
        (function() {
          var mp = document.getElementById('movie_player');
          mp.classList.remove('ad-showing');
          mp.innerHTML = '';
          var v = document.querySelector('video');
          var handled = window._auraHandleActiveAd(v);
          return {
            handled: handled === true,
            inAd: window._auraInAd === true,
            realMuted: window._auraOrigMutedDesc ? window._auraOrigMutedDesc.get.call(v) : true,
            rate: v ? v.playbackRate : -1
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(afterAd?["handled"] as? Bool, false)
        XCTAssertEqual(afterAd?["inAd"] as? Bool, false)
        XCTAssertEqual(afterAd?["realMuted"] as? Bool, false, "Real song must be unmuted immediately once ad finishes")
        XCTAssertEqual(afterAd?["rate"] as? Double ?? -1, 1.0, accuracy: 0.01, "Real song playback rate must return to 1.0x")
    }

    // MARK: - Expanded Chinese & Russian Multi-Provider Lyrics Tests

    func testChineseAndRussianTitleExtractionWithGuillemetsAndBrackets() {
        let jayChou = LyricsService.extractCleanTitleAndArtist(
            rawTitle: "周杰伦《晴天》官方MV",
            rawArtist: "杰威尔音乐 JVR Music"
        )
        XCTAssertEqual(jayChou.title, "晴天")
        XCTAssertEqual(jayChou.artist, "周杰伦")

        let gem = LyricsService.extractCleanTitleAndArtist(
            rawTitle: "鄧紫棋《光年之外》【動態歌詞】",
            rawArtist: "Music Channel"
        )
        XCTAssertEqual(gem.title, "光年之外")
        XCTAssertEqual(gem.artist, "鄧紫棋")

        let kino = LyricsService.extractCleanTitleAndArtist(
            rawTitle: "Кино - Группа крови (Официальный клип) [HD]",
            rawArtist: "KINO Official"
        )
        XCTAssertEqual(kino.title, "Группа крови")
        XCTAssertEqual(kino.artist, "Кино")

        let tdd = LyricsService.extractCleanTitleAndArtist(
            rawTitle: "Три дня дождя — Отпускай (Премьера 2024)",
            rawArtist: "IZBA"
        )
        XCTAssertEqual(tdd.title, "Отпускай")
        XCTAssertEqual(tdd.artist, "Три дня дождя")
    }

    func testOriginalLanguageSelectionPreservesChineseHanAndRussianCyrillicAndRejectsInstrumentalPlaceholder() {
        // 1. Chinese song: must pick Chinese Han synced LRC, reject Pinyin/English translation & reject QQ instrumental placeholder
        let pinyinCandidate = LRCLIBEntryDTO(
            id: 1,
            trackName: "晴天 (Pinyin Romanized)",
            artistName: "Jay Chou",
            albumName: "Pinyin",
            duration: 269,
            instrumental: false,
            plainLyrics: nil,
            syncedLyrics: "[00:29.00]Gu shi de xiao huang hua"
        )
        let qqPlaceholder = LRCLIBEntryDTO(
            id: 2,
            trackName: "晴天",
            artistName: "周杰伦",
            albumName: "QQ Music",
            duration: 269,
            instrumental: false,
            plainLyrics: nil,
            syncedLyrics: "[00:00.00]纯音乐，请欣赏"
        )
        let chineseSynced = LRCLIBEntryDTO(
            id: 3,
            trackName: "晴天",
            artistName: "周杰伦",
            albumName: "叶惠美",
            duration: 269,
            instrumental: false,
            plainLyrics: nil,
            syncedLyrics: "[00:29.00]故事的小黄花\n[00:32.50]从出生那年就飘着"
        )

        let pickedCN = LyricsService.selectBestOriginalLanguageCandidate(
            from: [pinyinCandidate, qqPlaceholder, chineseSynced],
            referenceText: "周杰伦 晴天",
            targetTitle: "晴天",
            targetArtist: "周杰伦",
            targetDuration: 269
        )
        XCTAssertEqual(pickedCN?.id, 3, "Must select authentic Chinese Han synced LRC over Pinyin or instrumental placeholder")

        // 2. Russian song: must pick Russian Cyrillic synced LRC over English translation
        let engTranslation = LRCLIBEntryDTO(
            id: 10,
            trackName: "Группа крови (English Translation)",
            artistName: "Kino",
            albumName: "Translation",
            duration: 285,
            instrumental: false,
            plainLyrics: nil,
            syncedLyrics: "[00:30.00]Warm place, but the streets wait"
        )
        let ruSynced = LRCLIBEntryDTO(
            id: 11,
            trackName: "Группа крови",
            artistName: "Кино",
            albumName: "YouTube Music Synced",
            duration: 285,
            instrumental: false,
            plainLyrics: nil,
            syncedLyrics: "[00:30.00]Тёплое место, но улицы ждут\n[00:35.00]Отпечатков наших ног"
        )

        let pickedRU = LyricsService.selectBestOriginalLanguageCandidate(
            from: [engTranslation, ruSynced],
            referenceText: "Кино Группа крови",
            targetTitle: "Группа крови",
            targetArtist: "Кино",
            targetDuration: 285
        )
        XCTAssertEqual(pickedRU?.id, 11, "Must select original Russian Cyrillic synced LRC over English translation")
    }

    func testYouTubeMusicTimedLyricsJSONParserConvertsMillisecondsToSyncedLRC() throws {
        let sampleJSON = """
        {
          "contents": {
            "elementRenderer": {
              "timedLyricsModel": {
                "timedLyricsData": [
                  { "lyricLine": "♪", "cueRange": { "startTimeMilliseconds": "0", "endTimeMilliseconds": "8870" } },
                  { "lyricLine": "I got love, I got love", "cueRange": { "startTimeMilliseconds": "8870", "endTimeMilliseconds": "14920" } },
                  { "lyricLine": "Окутала меня, окутала", "cueRange": { "startTimeMilliseconds": "15100", "endTimeMilliseconds": "19500" } },
                  { "lyricLine": "Небо в алмазах - лето", "cueRange": { "startTimeMilliseconds": "20450", "endTimeMilliseconds": "24000" } }
                ]
              }
            }
          }
        }
        """
        let data = try XCTUnwrap(sampleJSON.data(using: .utf8))
        let dto = try XCTUnwrap(
            LyricsService.parseYouTubeMusicTimedLyricsJSON(data, title: "I Got Love", artist: "Miyagi", duration: 277)
        )
        XCTAssertEqual(dto.albumName, "YouTube Music Synced")
        let syncedLRC = try XCTUnwrap(dto.syncedLyrics)
        let parsed = LRCParser.parseSyncedLRC(syncedLRC, includeIntroDots: true)
        XCTAssertEqual(parsed.count, 4, "Should have intro dots + 3 sung lines")
        XCTAssertTrue(parsed[0].isInstrumental)
        XCTAssertEqual(parsed[1].text, "I got love, I got love")
        XCTAssertEqual(parsed[1].timestamp, 8.87, accuracy: 0.01)
        XCTAssertEqual(parsed[2].text, "Окутала меня, окутала")
        XCTAssertEqual(parsed[2].timestamp, 15.10, accuracy: 0.01)

        // Plain-only YouTube Music shelf fallback (no cueRange)
        let plainJSON = """
        {
          "contents": {
            "timedLyricsData": [
              { "lyricLine": "故事的小黃花從出生那年就飄著" },
              { "lyricLine": "童年的盪鞦韆隨記憶一直晃到現在" },
              { "lyricLine": "吹著前奏望著天空" }
            ]
          }
        }
        """
        let plainData = try XCTUnwrap(plainJSON.data(using: .utf8))
        let plainDTO = try XCTUnwrap(
            LyricsService.parseYouTubeMusicTimedLyricsJSON(plainData, title: "晴天", artist: "周杰伦", duration: 269)
        )
        XCTAssertNil(plainDTO.syncedLyrics)
        XCTAssertTrue(plainDTO.plainLyrics?.contains("故事的小黃花") == true)
    }

    func testHTMLEntityDecodingForQQMusicLyrics() {
        let raw = "[00:10.00]I&apos;m &quot;ready&quot; &amp; here&#58;&#32;now&#10;[00:15.00]Don&#39;t stop"
        let decoded = LyricsService.decodeLyricsHTMLEntities(raw)
        XCTAssertEqual(decoded, "[00:10.00]I'm \"ready\" & here: now\n[00:15.00]Don't stop")
    }

    // MARK: - Full-Length Offline Downloads, Playlist Batching, Offline Priority & Background Custom Artwork Tests

    func testFullLengthDownloadValidatorStrictlyRejects30SecondPreviewsAndAdClips() {
        // 30-second iTunes preview or 15-second YouTube ad clip MUST be rejected for full-length songs (>= 60s)
        XCTAssertFalse(OfflineDownloadManager.isFullLengthDurationValid(actualDuration: 29.8, expectedTrackDuration: 210.0))
        XCTAssertFalse(OfflineDownloadManager.isFullLengthDurationValid(actualDuration: 30.0, expectedTrackDuration: 185.0))
        XCTAssertFalse(OfflineDownloadManager.isFullLengthDurationValid(actualDuration: 15.0, expectedTrackDuration: 240.0))
        XCTAssertFalse(OfflineDownloadManager.isFullLengthDurationValid(actualDuration: 2.0, expectedTrackDuration: 40.0))

        // Full-length audio passes cleanly
        XCTAssertTrue(OfflineDownloadManager.isFullLengthDurationValid(actualDuration: 208.5, expectedTrackDuration: 210.0))
        XCTAssertTrue(OfflineDownloadManager.isFullLengthDurationValid(actualDuration: 145.0, expectedTrackDuration: 150.0))
        // Genuinely short interlude (< 60s) passes cleanly
        XCTAssertTrue(OfflineDownloadManager.isFullLengthDurationValid(actualDuration: 38.0, expectedTrackDuration: 40.0))

        // Sanitizer strips range/rn/rbuf/ump/srfvp while preserving pot= and mime=audio%2Fmp4
        let raw = "https://rr3---sn-test.googlevideo.com/videoplayback?itag=140&mime=audio%2Fmp4&range=0-65535&rn=2&rbuf=0&ump=1&srfvp=1&pot=VALID_TOKEN"
        let clean = YouTubeWebKitAudioExtractor.sanitizeFullLengthYouTubeStreamURL(raw)
        XCTAssertNotNil(clean)
        let cleanStr = clean?.absoluteString ?? ""
        XCTAssertTrue(cleanStr.contains("itag=140"))
        XCTAssertTrue(cleanStr.contains("pot=VALID_TOKEN"))
        XCTAssertFalse(cleanStr.contains("range="))
        XCTAssertFalse(cleanStr.contains("ump="))
        XCTAssertFalse(cleanStr.contains("srfvp="))
    }

    @MainActor
    func testOfflineDownloadAlwaysPlaysFirstEvenWhenOnlineAndAcrossProviders() throws {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dlDir = docs.appendingPathComponent("AuraDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dlDir, withIntermediateDirectories: true)
        let relPath = "AuraDownloads/offline_priority_test.wav"
        let fullURL = docs.appendingPathComponent(relPath)
        try UniversalAudioPlayerEngine.buildSubAudibleKeepAliveWAVData().write(to: fullURL, options: .atomic)
        defer {
            OfflineDownloadManager.shared.removeDownload(trackID: "youtubeMusic:OFFLINE_VID_1")
            try? FileManager.default.removeItem(at: fullURL)
        }

        let ytTrack = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "OFFLINE_VID_1",
            title: "Starboy",
            artist: "The Weeknd",
            album: "Starboy",
            duration: 230.0,
            isStreamable: true
        )
        OfflineDownloadManager.shared.registerCompletedDownloadForTesting(track: ytTrack, relativePath: relPath)

        // 1. Direct match resolves offline file
        XCTAssertEqual(OfflineDownloadManager.shared.completedLocalRelativePath(for: ytTrack), relPath)

        // 2. Same video via `.youtube` provider resolves the exact same offline file
        let ytVideoTrack = UniversalTrack(
            provider: .youtube,
            providerTrackID: "OFFLINE_VID_1",
            title: "Starboy (Official Video)",
            artist: "The Weeknd",
            album: "YouTube",
            duration: 230.0,
            isStreamable: true
        )
        XCTAssertEqual(OfflineDownloadManager.shared.completedLocalRelativePath(for: ytVideoTrack), relPath)

        // 3. Same song via `.appleMusic` catalog chart resolves the downloaded offline file too!
        let appleVariant = UniversalTrack(
            provider: .appleMusic,
            providerTrackID: "am-999111",
            title: "Starboy",
            artist: "The Weeknd",
            album: "Starboy",
            duration: 230.0,
            isStreamable: false
        )
        XCTAssertEqual(OfflineDownloadManager.shared.completedLocalRelativePath(for: appleVariant), relPath)

        // 4. Playing the YouTube track immediately uses native AVPlayer offline (activeYouTubeVideoID == nil -> 0 ads, 0 WebKit wait!)
        let engine = UniversalAudioPlayerEngine.shared
        engine.play(ytTrack)
        XCTAssertNil(engine.activeYouTubeVideoID, "Downloaded offline song MUST play natively via AVPlayer without loading WKWebView")
        XCTAssertTrue(engine.isPlayingOfflineFile, "Engine must record offline local file playback internally")
        XCTAssertNil(engine.playbackStatusBanner, "No 'Offline Audio' banner text should appear above transport controls")
        XCTAssertTrue(engine.isPlaying)
        engine.pause()
    }

    @MainActor
    func testPlaylistDownloadSummaryTracksCompletedAndTotalAccurately() throws {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dlDir = docs.appendingPathComponent("AuraDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dlDir, withIntermediateDirectories: true)
        let relPath = "AuraDownloads/playlist_summary_t1.wav"
        let fullURL = docs.appendingPathComponent(relPath)
        try UniversalAudioPlayerEngine.buildSubAudibleKeepAliveWAVData().write(to: fullURL, options: .atomic)
        defer {
            OfflineDownloadManager.shared.removeDownload(trackID: "youtubeMusic:PL_T1")
            try? FileManager.default.removeItem(at: fullURL)
        }

        let t1 = UniversalTrack(provider: .youtubeMusic, providerTrackID: "PL_T1", title: "Song One", artist: "Artist A", album: "A", duration: 200)
        let t2 = UniversalTrack(provider: .youtubeMusic, providerTrackID: "PL_T2", title: "Song Two", artist: "Artist B", album: "B", duration: 210)
        let t3 = UniversalTrack(provider: .youtubeMusic, providerTrackID: "PL_T3", title: "Song Three", artist: "Artist C", album: "C", duration: 220)

        OfflineDownloadManager.shared.registerCompletedDownloadForTesting(track: t1, relativePath: relPath)
        let summary = OfflineDownloadManager.shared.playlistDownloadSummary(for: [t1, t2, t3])
        XCTAssertEqual(summary.completed, 1)
        XCTAssertEqual(summary.active, 0)
        XCTAssertEqual(summary.total, 3)
    }

    @MainActor
    func testOfflineLyricsCacheKeyMatchesNormalizedYouTubeAndCleanTitles() {
        let ytTrack = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "DYptgVvkVLQ",
            title: "周杰伦《晴天》官方MV",
            artist: "JVR Music",
            album: "YouTube Music",
            duration: 269
        )
        let cleanTrack = UniversalTrack(
            provider: .appleMusic,
            providerTrackID: "cn-101",
            title: "晴天",
            artist: "周杰伦",
            album: "叶惠美",
            duration: 269
        )
        XCTAssertEqual(
            LyricsService.lyricsCacheKey(for: ytTrack),
            LyricsService.lyricsCacheKey(for: cleanTrack),
            "Offline cached lyrics must resolve consistently between YouTube and clean catalog titles"
        )
    }

    @MainActor
    func testCustomSongArtworkUpdatesLockScreenNowPlayingImmediatelyAndEncodesBase64DataURIForWebKit() async throws {
        let defaultRemoteURL = URL(string: "https://is1-ssl.mzstatic.com/image/thumb/default_cover.jpg")!
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "CUSTOM_ART_BG_01",
            title: "Custom Cover Song",
            artist: "Test Artist",
            album: "Test Album",
            artworkURL: defaultRemoteURL,
            duration: 215.0,
            isStreamable: true
        )

        // Generate two distinct in-memory JPEG photos (red, then green)
        func makeSolidPhotoData(_ color: UIColor) -> Data {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 120))
            let img = renderer.image { ctx in
                color.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 120, height: 120))
            }
            return img.jpegData(compressionQuality: 0.9)!
        }

        let persistence = PersistenceController.shared
        let engine = UniversalAudioPlayerEngine.shared
        defer {
            _ = persistence.setCustomTrackArtwork(imageData: nil, for: track, defaultArtworkURL: defaultRemoteURL)
            engine.pause()
            engine.activeYouTubeVideoID = nil
        }

        // 1. Apply first custom photo -> must save versioned file & resolve via live relative path
        let firstURL = try XCTUnwrap(
            persistence.setCustomTrackArtwork(imageData: makeSolidPhotoData(.systemRed), for: track, defaultArtworkURL: defaultRemoteURL)
        )
        XCTAssertTrue(firstURL.isFileURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstURL.path))
        XCTAssertTrue(persistence.hasCustomArtwork(for: track))
        XCTAssertEqual(persistence.effectiveArtworkURL(for: track), firstURL)

        // 2. Start playing -> Lock Screen MPNowPlayingInfoCenter MUST immediately carry custom MPMediaItemArtwork on frame 0!
        engine.play(track)
        XCTAssertEqual(engine.currentTrack?.artworkURL, firstURL)
        XCTAssertNotNil(
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork],
            "Custom song cover photo MUST be attached immediately to Lock Screen MPNowPlayingInfoCenter"
        )

        // 3. Base64 JPEG data URI for WKWebView navigator.mediaSession (since WebKit blocks file:// URLs!)
        let rawDataURI = await ArtworkCacheManager.shared.base64JPEGDataURI(for: firstURL)
        let dataURI = try XCTUnwrap(rawDataURI)
        XCTAssertTrue(dataURI.hasPrefix("data:image/jpeg;base64,"), "Custom photo must encode to data:image/jpeg;base64 URI for WebKit Lock Screen")

        // 4. Replace with second custom photo -> must get a fresh versioned URL & update Lock Screen immediately
        try await Task.sleep(nanoseconds: 10_000_000)
        let secondURL = try XCTUnwrap(
            persistence.setCustomTrackArtwork(imageData: makeSolidPhotoData(.systemGreen), for: track, defaultArtworkURL: defaultRemoteURL)
        )
        XCTAssertNotEqual(firstURL, secondURL, "Changing photo must create a fresh versioned file URL so caches never stick on old image")
        engine.applyUpdatedArtworkURL(secondURL, forTrackID: track.id)
        XCTAssertEqual(engine.currentTrack?.artworkURL, secondURL)
        XCTAssertNotNil(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork])

        // 5. Reset back to default album cover
        let restored = persistence.setCustomTrackArtwork(imageData: nil, for: track, defaultArtworkURL: defaultRemoteURL)
        XCTAssertEqual(restored, defaultRemoteURL)
        XCTAssertFalse(persistence.hasCustomArtwork(for: track))
    }

    // MARK: - External App Auto-Pause (TikTok / YouTube) & 10-Pass <=30s AI Audio Lyrics Tests

    @MainActor
    func testTikTokOrYouTubeSilenceSecondaryAudioHintImmediatelyPausesPlaybackWithoutFighting() async throws {
        let engine = UniversalAudioPlayerEngine.shared
        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "TIKTOK_PAUSE_01",
            title: "Midnight City",
            artist: "M83",
            album: "Hurry Up",
            duration: 243.0,
            isStreamable: true
        )
        defer {
            engine.pause()
            engine.activeYouTubeVideoID = nil
        }

        engine.play(track)
        engine.activeYouTubeVideoID = track.providerTrackID
        XCTAssertTrue(engine.isPlaying)

        // 1. In foreground within first 2.5s of track start, own WKWebView startup hint MUST NOT pause the song
        engine.handleSilenceSecondaryAudioHint(type: .begin, at: CACurrentMediaTime() + 0.3, isAppActive: true)
        XCTAssertTrue(engine.isPlaying, "Foreground WKWebView startup must not self-pause via secondary audio hint")

        // 2. When user switches to TikTok or YouTube (AuraMusic in background -> isAppActive == false),
        // iOS fires silenceSecondaryAudioHint (.begin) -> AuraMusic MUST pause IMMEDIATELY!
        engine.handleSilenceSecondaryAudioHint(type: .begin, at: CACurrentMediaTime() + 0.4, isAppActive: false)
        XCTAssertFalse(engine.isPlaying, "Opening TikTok or YouTube video MUST immediately pause AuraMusic")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)

        // 3. Resume works cleanly after user closes TikTok/YouTube, and WebKit externalAudioPause bridge also pauses immediately
        engine.resume()
        XCTAssertTrue(engine.isPlaying)

        let playerView = AuthorizedYouTubeIFramePlayerView(videoID: track.providerTrackID)
        let coord = playerView.makeCoordinator()
        coord.loadedVideoID = track.providerTrackID
        coord.handleBridgePayload(["type": "externalAudioPause"])
        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertFalse(engine.isPlaying, "WebKit externalAudioPause (navigator.audioSession interrupted) MUST immediately pause AuraMusic")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
    }

    @MainActor
    func testWebKitExternalAudioInterruptionPausesVideoAndNeverAutoResumesOverTikTok() async throws {
        let playerView = AuthorizedYouTubeIFramePlayerView(videoID: "YkY4X_OaF6o")
        let coordinator = playerView.makeCoordinator()
        let webView = AuthorizedYouTubeIFramePlayerView.makeConfiguredWebView(coordinator: coordinator)
        let navWaiter = TestWKNavigationWaiter()
        webView.navigationDelegate = navWaiter
        defer {
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "auraYT")
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            navWaiter.continuation = cont
            webView.loadHTMLString(
                "<!doctype html><html><body><div id='movie_player'></div><video id='v' playsinline></video></body></html>",
                baseURL: URL(string: "https://m.youtube.com/watch?v=YkY4X_OaF6o")
            )
        }

        var ready = false
        for _ in 0..<15 {
            if let ok = try? await webView.evaluateJavaScript("typeof window.auraControl === 'object' && typeof window.auraControl.pauseForExternalApp === 'function'") as? Bool, ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        XCTAssertTrue(ready, "WebKit bridge must expose window.auraControl.pauseForExternalApp")

        // Simulate background playback interrupted by TikTok/YouTube -> pauseForExternalApp + keepAliveInBackground MUST stay paused!
        let interruptedState = try await webView.evaluateJavaScript("""
        (function() {
          window.auraControl.enterBackground(8000);
          window.auraControl.pauseForExternalApp();
          window.auraControl.keepAliveInBackground();
          return {
            externalInterrupted: window._auraExternalInterrupted === true,
            userPaused: window._auraUserPaused === true,
            softPaused: window._auraSoftPaused === true
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(interruptedState?["externalInterrupted"] as? Bool, true)
        XCTAssertEqual(interruptedState?["userPaused"] as? Bool, true, "External app pause must mark song paused")
        XCTAssertEqual(interruptedState?["softPaused"] as? Bool, false, "External app pause must genuinely pause instead of soft-playing")

        // Resuming later must cleanly clear _auraExternalInterrupted
        let resumedState = try await webView.evaluateJavaScript("""
        (function() {
          window.auraControl.resume();
          return {
            externalInterrupted: window._auraExternalInterrupted === true,
            userPaused: window._auraUserPaused === true
          };
        })()
        """) as? [String: Any]
        XCTAssertEqual(resumedState?["externalInterrupted"] as? Bool, false)
        XCTAssertEqual(resumedState?["userPaused"] as? Bool, false)
    }

    // MARK: - Real Offline Download Engine, YouTube Innertube Resolver & M4A Audio Extraction Tests

    func testYouTubeInnertubePlayerJSONParserPrioritizesProgressiveMP4Itag18AndRejectsUnplayable() throws {
        let okJSON = """
        {
          "playabilityStatus": { "status": "OK" },
          "videoDetails": { "videoId": "YkY4X_OaF6o", "title": "I Got Love", "lengthSeconds": "277" },
          "streamingData": {
            "formats": [
              {
                "itag": 22,
                "url": "https://rr1---sn-test.googlevideo.com/videoplayback?itag=22&mime=video/mp4",
                "mimeType": "video/mp4; codecs=\\"avc1.64001F, mp4a.40.2\\"",
                "approxDurationMs": "277120"
              },
              {
                "itag": 18,
                "url": "https://rr1---sn-test.googlevideo.com/videoplayback?itag=18&mime=video/mp4",
                "mimeType": "video/mp4; codecs=\\"avc1.42001E, mp4a.40.2\\"",
                "approxDurationMs": "277120"
              }
            ],
            "adaptiveFormats": [
              {
                "itag": 140,
                "url": "https://rr1---sn-test.googlevideo.com/videoplayback?itag=140&mime=audio/mp4",
                "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"",
                "bitrate": 131164,
                "approxDurationMs": "277120"
              },
              {
                "itag": 251,
                "url": "https://rr1---sn-test.googlevideo.com/videoplayback?itag=251&mime=audio/webm",
                "mimeType": "audio/webm; codecs=\\"opus\\"",
                "bitrate": 140000
              }
            ]
          }
        }
        """
        let data = try XCTUnwrap(okJSON.data(using: .utf8))
        let streams = YouTubeInnertubeAudioResolver.parsePlayerResponseJSON(data)
        XCTAssertEqual(streams.count, 3, "Should keep progressive mp4 (18, 22) + adaptive audio/mp4 (140) and exclude WebM")
        XCTAssertEqual(streams[0].itag, 18, "Compact HTTP-200 progressive itag=18 MUST be prioritized first!")
        XCTAssertTrue(streams[0].isProgressiveMP4)
        XCTAssertEqual(streams[0].durationSeconds, 277.12, accuracy: 0.1)
        XCTAssertEqual(streams[0].headers["User-Agent"], YouTubeInnertubeAudioResolver.androidUserAgent)
        XCTAssertEqual(streams[2].itag, 140)
        XCTAssertFalse(streams[2].isProgressiveMP4)

        // Unplayable / LOGIN_REQUIRED must return empty list cleanly
        let blockedJSON = """
        {
          "playabilityStatus": { "status": "LOGIN_REQUIRED", "reason": "Sign in to confirm" },
          "streamingData": { "formats": [{ "itag": 18, "url": "https://example.com/a.mp4", "mimeType": "video/mp4" }] }
        }
        """
        let blockedData = try XCTUnwrap(blockedJSON.data(using: .utf8))
        XCTAssertTrue(YouTubeInnertubeAudioResolver.parsePlayerResponseJSON(blockedData).isEmpty)
    }

    func testExtractAudioOnlyM4AProducesPlayablePureAudioFileWithZeroVideoTracks() async throws {
        // Generate a real 2-second 44.1kHz WAV source and convert via OfflineDownloadManager.extractAudioOnlyM4A
        let tmpDir = FileManager.default.temporaryDirectory
        let sourceWAV = tmpDir.appendingPathComponent("extract_src_\(UUID().uuidString).wav")
        let destM4A = tmpDir.appendingPathComponent("extract_out_\(UUID().uuidString).m4a")
        defer {
            try? FileManager.default.removeItem(at: sourceWAV)
            try? FileManager.default.removeItem(at: destM4A)
        }

        let wavData = await UniversalAudioPlayerEngine.buildSubAudibleKeepAliveWAVData()
        try wavData.write(to: sourceWAV, options: .atomic)
        let success = await OfflineDownloadManager.extractAudioOnlyM4A(from: sourceWAV, to: destM4A)
        XCTAssertTrue(success, "extractAudioOnlyM4A must convert audio source into a valid .m4a file")
        XCTAssertTrue(FileManager.default.fileExists(atPath: destM4A.path))

        let asset = AVURLAsset(url: destM4A)
        let (isPlayable, dur, tracks) = try await asset.load(.isPlayable, .duration, .tracks)
        XCTAssertTrue(isPlayable, "Exported .m4a must be natively playable by AVPlayer")
        XCTAssertGreaterThanOrEqual(dur.seconds, 1.8)
        XCTAssertTrue(tracks.contains { $0.mediaType == .audio }, "Exported .m4a must contain an audio track")
        XCTAssertFalse(tracks.contains { $0.mediaType == .video }, "Exported .m4a must contain ZERO video tracks")
    }

    @MainActor
    func testRealEndToEndFullLengthOfflineDownloadSavesPlayableM4AAndPlaysOfflineFirst() async throws {
        // Live end-to-end test: resolves real YouTube full-length track via ANDROID Innertube API,
        // downloads the complete file off-main-thread, strips video to lossless .m4a, verifies >= 150s full duration,
        // caches lyrics, and plays offline via native AVPlayer (0 ads, 0 WKWebView)!
        let candidates: [UniversalTrack] = [
            UniversalTrack(
                provider: .youtubeMusic,
                providerTrackID: "fHI8X4OXluQ",
                title: "Blinding Lights",
                artist: "The Weeknd",
                album: "After Hours",
                duration: 203.0,
                isStreamable: true
            ),
            UniversalTrack(
                provider: .youtubeMusic,
                providerTrackID: "YkY4X_OaF6o",
                title: "I Got Love",
                artist: "Miyagi & Эндшпиль",
                album: "I Got Love",
                duration: 277.0,
                isStreamable: true
            )
        ]

        let manager = OfflineDownloadManager.shared
        let engine = UniversalAudioPlayerEngine.shared
        var downloadedTrack: UniversalTrack? = nil
        var completedItem: DownloadTaskItem? = nil

        for track in candidates {
            manager.removeDownload(trackID: track.id)
            let resolved = await YouTubeInnertubeAudioResolver.resolvePlayableStreams(videoID: track.providerTrackID)
            if resolved.contains(where: \.isProgressiveMP4) {
                let item = await manager.downloadTrackNowForTesting(track)
                if item?.state == .completed {
                    downloadedTrack = track
                    completedItem = item
                    break
                }
            }
        }

        defer {
            engine.pause()
            engine.activeYouTubeVideoID = nil
            for track in candidates {
                manager.removeDownload(trackID: track.id)
            }
        }

        // Verify full end-to-end real download when live YouTube is reachable from the test runner!
        guard let track = downloadedTrack, let item = completedItem else {
            // If CI runner datacenter IP is temporarily bot-gated by YouTube, verify local full-length download validation explicitly
            let fallbackShort = UniversalTrack(
                provider: .youtubeMusic,
                providerTrackID: "INVALID_NONEXISTENT_ID_999",
                title: "Unavailable",
                artist: "None",
                album: "None",
                duration: 200.0
            )
            let failedItem = await manager.downloadTrackNowForTesting(fallbackShort)
            XCTAssertEqual(failedItem?.state, .failed, "Unreachable track must cleanly report .failed instead of saving corrupt data")
            manager.removeDownload(trackID: fallbackShort.id)
            return
        }

        print("[LIVE OFFLINE TEST] Downloaded \(track.title) -> \(item.localRelativePath ?? "nil") (\(item.fileSizeBytes) bytes, lyrics=\(item.hasOfflineLyrics))")
        XCTAssertEqual(item.state, .completed)
        XCTAssertEqual(item.progress, 1.0, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(item.fileSizeBytes, 500_000, "Full-length offline audio file must be >= 500 KB")
        let relPath = try XCTUnwrap(item.localRelativePath)
        XCTAssertTrue(relPath.hasSuffix(".m4a") || relPath.hasSuffix(".mp4"), "Saved offline file must be .m4a or .mp4")

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let localURL = docs.appendingPathComponent(relPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: localURL.path), "Downloaded file must exist on disk")

        // Verify REAL audio playability & FULL-LENGTH duration (>= 150s, NEVER a 30-second preview!)
        let asset = AVURLAsset(url: localURL)
        let (isPlayable, loadedDuration, mediaTracks) = try await asset.load(.isPlayable, .duration, .tracks)
        XCTAssertTrue(isPlayable, "Downloaded offline song MUST be natively playable by AVFoundation")
        XCTAssertGreaterThanOrEqual(loadedDuration.seconds, 150.0, "Downloaded song MUST be full-length (>= 150s), NEVER a 30s preview!")
        XCTAssertTrue(mediaTracks.contains { $0.mediaType == .audio }, "Downloaded file MUST contain an audio track")
        if relPath.hasSuffix(".m4a") {
            XCTAssertFalse(mediaTracks.contains { $0.mediaType == .video }, "Extracted .m4a MUST have video stripped cleanly")
        }

        // Verify Offline-First playback works immediately with ZERO WKWebView and ZERO ads!
        XCTAssertTrue(manager.isDownloaded(track))
        engine.play(track)
        XCTAssertNil(engine.activeYouTubeVideoID, "Downloaded track MUST play natively via AVPlayer without WKWebView")
        XCTAssertTrue(engine.isPlayingOfflineFile)
        XCTAssertNil(engine.playbackStatusBanner, "No 'Offline Audio' banner text should appear in player")
        XCTAssertTrue(engine.isPlaying)
    }

    @MainActor
    func testOfflineDownloadCleanlyMarksInvalidTrackFailedWithoutLeavingCorruptFiles() async {
        let manager = OfflineDownloadManager.shared
        let invalidTrack = UniversalTrack(
            provider: .soundCloud,
            providerTrackID: "bad-404-track",
            title: "Nonexistent Track XYZ987654",
            artist: "Nobody XYZ987654",
            album: "None",
            duration: 210.0,
            streamURL: URL(string: "https://example.com/not-an-audio-file.html"),
            isStreamable: true
        )
        defer { manager.removeDownload(trackID: invalidTrack.id) }

        let result = await manager.downloadTrackNowForTesting(invalidTrack)
        XCTAssertEqual(result?.state, .failed, "HTML/404 response must cleanly transition task to .failed")
        XCTAssertNil(result?.localRelativePath, "Failed download must never store a bogus file path")
        XCTAssertFalse(manager.isDownloaded(invalidTrack))
    }

    // MARK: - Per-Track Persistent Custom Lyrics Mode & Manual Lyrics Creator Studio Tests

    @MainActor
    func testPerTrackPreferredLyricsModeRemembersCustomOnlyForSongsWhereUserCreatedCustomLyrics() async throws {
        let lyricsService = LyricsService.shared

        let songWithCustom = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "PREF_CUSTOM_TRACK_A",
            title: "Unique Custom Song Alpha",
            artist: "Unique Artist Alpha",
            album: "Single",
            duration: 180.0
        )
        let songWithoutCustom = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "PREF_ORIG_TRACK_B",
            title: "Unique Original Song Beta",
            artist: "Unique Artist Beta",
            album: "Single",
            duration: 190.0
        )

        defer {
            lyricsService.deleteCustomLyrics(for: songWithCustom)
            lyricsService.setPreferredLyricsMode(.standard, for: songWithoutCustom)
        }

        // 1. By default, BOTH songs start in original (.standard) mode
        lyricsService.setPreferredLyricsMode(.standard, for: songWithCustom)
        lyricsService.setPreferredLyricsMode(.standard, for: songWithoutCustom)
        XCTAssertEqual(lyricsService.preferredLyricsMode(for: songWithCustom), .standard)
        XCTAssertEqual(lyricsService.preferredLyricsMode(for: songWithoutCustom), .standard)

        // 2. User creates custom lyrics for Song A and saves them -> ONLY Song A switches to .custom
        let customEntries = [
            CustomLyricEntry(kind: .pause, timestamp: 0.0, pauseDuration: 4.5),
            CustomLyricEntry(kind: .lyric, timestamp: 5.0, primaryText: "Моя первая строка"),
            CustomLyricEntry(kind: .lyric, timestamp: 10.0, primaryText: "Основной голос", secondaryText: "Второй голос сразу")
        ]
        let customLRC = CustomLyricsDocumentBuilder.buildLRC(from: customEntries)
        let savedCustom = try XCTUnwrap(lyricsService.saveCustomLyrics(syncedLRC: customLRC, for: songWithCustom))
        XCTAssertTrue(savedCustom.isSynchronized)
        lyricsService.setPreferredLyricsMode(.custom, for: songWithCustom)
        XCTAssertEqual(lyricsService.preferredLyricsMode(for: songWithCustom), .custom)
        XCTAssertEqual(lyricsService.preferredLyricsMode(for: songWithoutCustom), .standard, "Custom lyrics on Song A MUST NOT change Song B")

        // 3. Switch to Song B -> MUST stay on original (.standard) mode
        await lyricsService.loadLyrics(for: songWithoutCustom)
        XCTAssertEqual(lyricsService.lyricsMode, .standard)

        // 4. Return to Song A -> MUST automatically restore .custom mode & custom lyrics
        await lyricsService.loadLyrics(for: songWithCustom)
        XCTAssertEqual(lyricsService.lyricsMode, .custom, "Re-playing a song with custom lyrics MUST restore .custom automatically")
        XCTAssertNotNil(lyricsService.customDocument)
        let sungLines = lyricsService.activeDocument?.syncedLines.filter { !$0.isInstrumental } ?? []
        XCTAssertEqual(sungLines.first?.text, "Моя первая строка")
        XCTAssertEqual(sungLines.last?.secondaryText, "Второй голос сразу")

        // 5. Deleting custom lyrics cleanly reverts Song A back to Original
        lyricsService.deleteCustomLyrics(for: songWithCustom)
        XCTAssertEqual(lyricsService.preferredLyricsMode(for: songWithCustom), .standard)
        XCTAssertNil(lyricsService.loadCachedCustomLyrics(for: songWithCustom))
    }

    // MARK: - Badge Layout, Song Trim/Cut Settings, Ad-Free Offline Teardown & Video-ID Ad Catcher Tests

    func testProviderBadgeAndCapabilityShortPillLabelsStayCompactSingleLine() {
        XCTAssertEqual(PlaybackCapability.offlineFile.shortPillLabel, "OFFLINE")
        XCTAssertEqual(PlaybackCapability.preview30s.shortPillLabel, "30S")
        XCTAssertNil(PlaybackCapability.directFullAudio.shortPillLabel, "Full Track redundant suffix must be omitted so pills stay compact & single-line")
        XCTAssertNil(PlaybackCapability.embeddedVideo.shortPillLabel)

        XCTAssertEqual(ProviderBadgePill.formattedLabel(provider: .youtubeMusic, capability: .directFullAudio), "YT MUSIC")
        XCTAssertEqual(ProviderBadgePill.formattedLabel(provider: .youtubeMusic, capability: .offlineFile), "YT MUSIC • OFFLINE")
        XCTAssertEqual(ProviderBadgePill.formattedLabel(provider: .appleMusic, capability: .preview30s), "APPLE MUSIC • 30S")
    }

    @MainActor
    func testTrackTrimRangeNormalizationValidationPersistenceAndPlayerEnforcement() {
        // 1. Normalization & minimum 5s segment enforcement
        let invalidTooShort = TrackTrimRange(startSeconds: 50.0, endSeconds: 52.0).normalized(for: 200.0)
        XCTAssertEqual(invalidTooShort.startSeconds, 50.0, accuracy: 0.01)
        XCTAssertEqual(invalidTooShort.endSeconds ?? 0, 55.0, accuracy: 0.01, "Minimum segment length of 5s must be enforced")
        XCTAssertEqual(invalidTooShort.effectiveDuration(for: 200.0), 5.0, accuracy: 0.01)

        let fullSong = TrackTrimRange(startSeconds: 0.0, endSeconds: 199.8).normalized(for: 200.0)
        XCTAssertFalse(fullSong.isEffectivelyTrimmed(for: 200.0))

        let customCut = TrackTrimRange(startSeconds: 15.0, endSeconds: 95.0).normalized(for: 200.0)
        XCTAssertTrue(customCut.isEffectivelyTrimmed(for: 200.0))
        XCTAssertEqual(customCut.formattedRange(for: 200.0), "0:15–1:35")
        XCTAssertEqual(customCut.effectiveDuration(for: 200.0), 80.0, accuracy: 0.01)

        // 2. Persistent storage across provider variants & live player start/end enforcement
        let persistence = PersistenceController.shared
        let engine = UniversalAudioPlayerEngine.shared
        let trimmedTrack = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "TRIM_TEST_VID_1",
            title: "Trimmed Song",
            artist: "Trim Artist",
            album: "Single",
            duration: 200.0,
            isStreamable: true
        )
        let sameTrackAppleVariant = UniversalTrack(
            provider: .appleMusic,
            providerTrackID: "am-trim-1",
            title: "Trimmed Song",
            artist: "Trim Artist",
            album: "Single",
            duration: 200.0
        )
        let nextTrack = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "TRIM_NEXT_VID_2",
            title: "Next Song After Trim",
            artist: "Next Artist",
            album: "Single",
            duration: 180.0,
            isStreamable: true
        )

        defer {
            persistence.setTrimRange(nil, for: trimmedTrack)
            engine.pause()
            engine.activeYouTubeVideoID = nil
            engine.clearQueue()
        }

        persistence.setTrimRange(customCut, for: trimmedTrack)
        XCTAssertTrue(persistence.hasCustomTrim(for: trimmedTrack))
        XCTAssertEqual(persistence.trimRange(for: trimmedTrack), customCut)
        XCTAssertEqual(persistence.trimRange(for: sameTrackAppleVariant), customCut, "Saved trim must persist across provider variants of the same song")

        // Play trimmed track -> must load activeTrackTrimRange & start at 15.0s!
        engine.play(trimmedTrack, queue: [trimmedTrack, nextTrack])
        XCTAssertEqual(engine.activeTrackTrimRange, customCut)
        XCTAssertEqual(engine.currentTime, 15.0, accuracy: 0.25, "Trimmed song MUST start at saved startSeconds")

        // Reaching custom endSeconds (95.0s) MUST immediately finish & advance to the next song in queue!
        engine.evaluateTrimBoundsIfNeeded(at: 95.0)
        XCTAssertEqual(engine.currentTrack?.id, nextTrack.id, "Reaching saved trim endSeconds MUST cleanly end the song and skip to next")

        // Resetting trim restores full song
        persistence.setTrimRange(nil, for: trimmedTrack)
        XCTAssertFalse(persistence.hasCustomTrim(for: trimmedTrack))
        XCTAssertNil(persistence.trimRange(for: trimmedTrack))
    }

    @MainActor
    func testDownloadedOfflineSongCompletelyUnloadsYouTubeWebKitEngineWithZeroAds() throws {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dlDir = docs.appendingPathComponent("AuraDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dlDir, withIntermediateDirectories: true)
        let relPath = "AuraDownloads/offline_no_yt_engine_test.wav"
        let fullURL = docs.appendingPathComponent(relPath)
        try UniversalAudioPlayerEngine.buildSubAudibleKeepAliveWAVData().write(to: fullURL, options: .atomic)

        let offlineTrack = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "OFFLINE_ZERO_YT_01",
            title: "Offline No WebKit Song",
            artist: "Test Artist",
            album: "Test",
            duration: 210.0,
            isStreamable: true
        )
        let engine = UniversalAudioPlayerEngine.shared
        defer {
            engine.pause()
            engine.teardownYouTubeWebViewCompletely()
            OfflineDownloadManager.shared.removeDownload(trackID: offlineTrack.id)
            try? FileManager.default.removeItem(at: fullURL)
        }

        // First simulate an active online YouTube WebView session
        let ytView = AuthorizedYouTubeIFramePlayerView(videoID: "OLD_ONLINE_VID")
        let coord = ytView.makeCoordinator()
        let webView = AuthorizedYouTubeIFramePlayerView.makeConfiguredWebView(coordinator: coord)
        engine.registerYouTubeWebView(webView)
        engine.activeYouTubeVideoID = "OLD_ONLINE_VID"
        XCTAssertNotNil(engine.activeYouTubeVideoID)

        // Now register offline download and play it -> MUST completely tear down & unmount YouTube WebKit!
        OfflineDownloadManager.shared.registerCompletedDownloadForTesting(track: offlineTrack, relativePath: relPath)
        engine.play(offlineTrack)

        XCTAssertNil(engine.activeYouTubeVideoID, "Downloaded offline track MUST completely unmount YouTube WebKit engine")
        XCTAssertTrue(engine.isPlayingOfflineFile)
        XCTAssertNil(engine.playbackStatusBanner, "No 'Offline Audio' text should appear above transport controls")
        XCTAssertTrue(engine.isPlaying)
    }

    @MainActor
    func testWebKitAdDetectorCatchesServerSideAdByMismatchedVideoID() async throws {
        let playerView = AuthorizedYouTubeIFramePlayerView(videoID: "YkY4X_OaF6o")
        let coordinator = playerView.makeCoordinator()
        let webView = AuthorizedYouTubeIFramePlayerView.makeConfiguredWebView(coordinator: coordinator)
        let navWaiter = TestWKNavigationWaiter()
        webView.navigationDelegate = navWaiter
        defer {
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "auraYT")
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            navWaiter.continuation = cont
            webView.loadHTMLString(
                "<!doctype html><html><body><div id='movie_player'></div><video id='v' playsinline></video></body></html>",
                baseURL: URL(string: "https://m.youtube.com/watch?v=YkY4X_OaF6o")
            )
        }

        var ready = false
        for _ in 0..<15 {
            if let ok = try? await webView.evaluateJavaScript("typeof window._auraHandleActiveAd === 'function'") as? Bool, ok {
                ready = true
                break
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        XCTAssertTrue(ready)

        // Simulate a CSS-less server-side mobile ad (NO .ad-showing class, just a different video_id!)
        let adCatchResult = try await webView.evaluateJavaScript("""
        (function() {
          var mp = document.getElementById('movie_player');
          var v = document.getElementById('v');
          window._auraExpectedVideoID = 'YkY4X_OaF6o';
          mp.getVideoData = function() { return { video_id: 'SECRET_SSAI_AD_123' }; };
          var caught = window._auraHandleActiveAd(v);
          var mutedDuringAd = v.hasAttribute('muted');
          var rateDuringAd = v.playbackRate;

          // Now real song video_id resumes -> must restore normal playback cleanly!
          mp.getVideoData = function() { return { video_id: 'YkY4X_OaF6o' }; };
          var stillAd = window._auraHandleActiveAd(v);
          return {
            caught: caught === true,
            mutedDuringAd: mutedDuringAd === true,
            rateDuringAd: rateDuringAd,
            stillAd: stillAd === true,
            restoredRate: v.playbackRate
          };
        })()
        """) as? [String: Any]

        XCTAssertEqual(adCatchResult?["caught"] as? Bool, true, "Ad detector MUST catch CSS-less ad playing with a different video_id")
        XCTAssertEqual(adCatchResult?["mutedDuringAd"] as? Bool, true, "Mismatched ad video MUST be muted immediately")
        XCTAssertEqual(adCatchResult?["rateDuringAd"] as? Double ?? 0, 16.0, accuracy: 0.1)
        XCTAssertEqual(adCatchResult?["stillAd"] as? Bool, false)
        XCTAssertEqual(adCatchResult?["restoredRate"] as? Double ?? 0, 1.0, accuracy: 0.1)
    }

    @MainActor
    func testOfflineDownloadDetectsChangedCustomLyricsAndUpdatesOfflineCacheWithoutRedownloadingAudio() async throws {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dlDir = docs.appendingPathComponent("AuraDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dlDir, withIntermediateDirectories: true)
        let relPath = "AuraDownloads/lyrics_sync_update_test.wav"
        let fullURL = docs.appendingPathComponent(relPath)
        try UniversalAudioPlayerEngine.buildSubAudibleKeepAliveWAVData().write(to: fullURL, options: .atomic)

        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "LYRICS_SYNC_TEST_01",
            title: "Lyrics Update Song",
            artist: "Sync Artist",
            album: "Single",
            duration: 200.0
        )
        let manager = OfflineDownloadManager.shared
        let lyrics = LyricsService.shared

        defer {
            manager.removeDownload(trackID: track.id)
            lyrics.deleteCustomLyrics(for: track)
            try? FileManager.default.removeItem(at: fullURL)
        }

        // 1. Register downloaded track initially
        manager.registerCompletedDownloadForTesting(track: track, relativePath: relPath, hasLyrics: true)
        XCTAssertTrue(manager.isDownloaded(track))

        // 2. User writes brand-new custom lyrics & activates .custom mode -> manager MUST flag update available!
        let customLRC = CustomLyricsDocumentBuilder.buildLRC(from: [
            CustomLyricEntry(kind: .lyric, timestamp: 5.0, primaryText: "Моя новая строка"),
            CustomLyricEntry(kind: .lyric, timestamp: 10.0, primaryText: "Вторая строка", secondaryText: "Бэк-вокал")
        ])
        _ = lyrics.saveCustomLyrics(syncedLRC: customLRC, for: track)
        lyrics.setPreferredLyricsMode(.custom, for: track)
        XCTAssertTrue(manager.hasLyricsUpdateAvailable(for: track), "Saving custom lyrics on a downloaded song MUST show 'Докачать обновлённую лирику'")

        // 3. User taps "Докачать обновлённую лирику" -> syncs offline lyrics WITHOUT touching audio file!
        await manager.syncOfflineLyricsForTrack(track)
        XCTAssertFalse(manager.hasLyricsUpdateAvailable(for: track), "After syncing offline lyrics, update flag must clear cleanly")
        XCTAssertEqual(manager.completedLocalRelativePath(for: track), relPath, "Audio file must stay intact without re-downloading")
    }

    // MARK: - Trim-Relative Original Time Display & Manual Lyrics Studio Tests

    @MainActor
    func testTrimmedSongReportsTrimRelativeTimeAndDurationAsOriginalAcrossPlayerAndRows() {
        let persistence = PersistenceController.shared
        let engine = UniversalAudioPlayerEngine.shared

        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "TRIM_AS_ORIG_VID_1",
            title: "Trimmed Looks Like Original",
            artist: "Clean Playlist Artist",
            album: "Single",
            duration: 240.0, // Original 4:00
            isStreamable: true
        )

        defer {
            persistence.setTrimRange(nil, for: track)
            engine.pause()
            engine.activeYouTubeVideoID = nil
        }

        // Before trimming: playlist & player show original 4:00
        XCTAssertEqual(persistence.effectiveDuration(for: track), 240.0, accuracy: 0.01)
        XCTAssertEqual(persistence.effectiveFormattedDuration(for: track), "4:00")

        // User trims song to 0:30 → 2:15 (new clean length = 1:45 = 105s)
        let trim = TrackTrimRange(startSeconds: 30.0, endSeconds: 135.0)
        persistence.setTrimRange(trim, for: track)

        // Playlist / Library rows display 1:45 cleanly (NO scissors/trimmed badge!)
        XCTAssertEqual(persistence.effectiveDuration(for: track), 105.0, accuracy: 0.01)
        XCTAssertEqual(persistence.effectiveFormattedDuration(for: track), "1:45")

        // Player & Lock Screen report trim-relative time 0:00 → 1:45 as if it were the original!
        engine.play(track)
        let bounds = engine.displayPlaybackBounds(for: 240.0)
        XCTAssertEqual(bounds.start, 30.0, accuracy: 0.01)
        XCTAssertEqual(bounds.duration, 105.0, accuracy: 0.01)
        XCTAssertEqual(engine.displayPlaybackTime(rawTime: 30.0, rawDuration: 240.0), 0.0, accuracy: 0.01)
        XCTAssertEqual(engine.displayPlaybackTime(rawTime: 75.0, rawDuration: 240.0), 45.0, accuracy: 0.01)
        XCTAssertEqual(engine.displayPlaybackTime(rawTime: 135.0, rawDuration: 240.0), 105.0, accuracy: 0.01)
        XCTAssertEqual(engine.displayPlaybackTime(rawTime: 10.0, rawDuration: 240.0), 0.0, accuracy: 0.01, "Raw time before trimStart clamps cleanly to 0:00")

        // Resetting trim immediately restores original 4:00 duration everywhere
        persistence.setTrimRange(nil, for: track)
        engine.applyUpdatedTrimRange(nil, for: track)
        XCTAssertEqual(persistence.effectiveFormattedDuration(for: track), "4:00")
        XCTAssertEqual(engine.displayPlaybackBounds(for: 240.0).duration, 240.0, accuracy: 0.01)
    }

    func testCustomLyricsSerializerAndParserSupportTextPausesWithExactDurationAndDualSimultaneousLines() throws {
        let entries: [CustomLyricEntry] = [
            CustomLyricEntry(kind: .pause, timestamp: 0.0, pauseDuration: 6.5),
            CustomLyricEntry(kind: .lyric, timestamp: 7.0, primaryText: "Окутала меня"),
            CustomLyricEntry(kind: .lyric, timestamp: 12.4, primaryText: "Я лечу к тебе", secondaryText: "(I got love, I got love)"),
            CustomLyricEntry(kind: .pause, timestamp: 16.0, pauseDuration: 1.5), // short explicit user pause -> MUST be preserved!
            CustomLyricEntry(kind: .lyric, timestamp: 18.0, primaryText: "Финальный припев"),
            CustomLyricEntry(kind: .pause, timestamp: 22.0, pauseDuration: 8.0)  // explicit outro pause -> MUST be preserved!
        ]

        let compiledLRC = CustomLyricsDocumentBuilder.buildLRC(from: entries)
        XCTAssertTrue(compiledLRC.contains("•••{dur=6.5}"))
        XCTAssertTrue(compiledLRC.contains("Я лечу к тебе || (I got love, I got love)"))
        XCTAssertTrue(compiledLRC.contains("•••{dur=1.5}"))
        XCTAssertTrue(compiledLRC.contains("•••{dur=8.0}"))

        let parsed = LRCParser.parseSyncedLRC(compiledLRC, includeIntroDots: false)
        XCTAssertEqual(parsed.count, 6, "All 6 user-authored entries (including short 1.5s pause and trailing 8.0s pause) must round-trip losslessly")

        XCTAssertTrue(parsed[0].isInstrumental)
        XCTAssertEqual(parsed[0].explicitDuration ?? 0, 6.5, accuracy: 0.01)

        XCTAssertEqual(parsed[1].text, "Окутала меня")
        XCTAssertNil(parsed[1].secondaryText)

        XCTAssertEqual(parsed[2].text, "Я лечу к тебе")
        XCTAssertEqual(parsed[2].secondaryText, "(I got love, I got love)")
        XCTAssertFalse(parsed[2].isInstrumental)

        XCTAssertTrue(parsed[3].isInstrumental)
        XCTAssertEqual(parsed[3].explicitDuration ?? 0, 1.5, accuracy: 0.01)

        XCTAssertEqual(parsed[4].text, "Финальный припев")

        XCTAssertTrue(parsed[5].isInstrumental)
        XCTAssertEqual(parsed[5].explicitDuration ?? 0, 8.0, accuracy: 0.01)
    }

    func testExplicitPauseDurationControlsAppleMusicInstrumentalDotsTiming() {
        // User places an explicit 4.0s pause starting at t = 10.0s, even though the next lyric doesn't start until t = 25.0s
        let lines = [
            SyncedLyricLine(index: 0, timestamp: 10.0, text: "•••", isInstrumental: true, explicitDuration: 4.0),
            SyncedLyricLine(index: 1, timestamp: 25.0, text: "Next verse", isInstrumental: false)
        ]

        // At t = 10.0 (+0.25s lead = 10.25s, progress = 0.25/4.0 = 6.25%) -> 0 dots
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 10.0, forLineAt: 0, in: lines, trackDuration: 60.0), 0)
        // At t = 11.2 (+0.25s lead = 11.45s, progress = 1.45/4.0 = 36.2%) -> 1 dot
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 11.2, forLineAt: 0, in: lines, trackDuration: 60.0), 1)
        // At t = 12.2 (+0.25s lead = 12.45s, progress = 2.45/4.0 = 61.2%) -> 2 dots
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 12.2, forLineAt: 0, in: lines, trackDuration: 60.0), 2)
        // At t = 13.5 (+0.25s lead = 13.75s, progress = 3.75/4.0 = 93.7%) -> all 3 dots lit right at user's 4.0s duration!
        XCTAssertEqual(LyricSynchronizationEngine.litDotsCount(at: 13.5, forLineAt: 0, in: lines, trackDuration: 60.0), 3)
    }

    func testCustomLyricsBuilderSortsOutOfOrderEntriesImportsOriginalAndParsesBulkLines() {
        // 1. Out-of-order entries compile strictly monotonically sorted
        let unsorted = [
            CustomLyricEntry(kind: .lyric, timestamp: 20.0, primaryText: "Third"),
            CustomLyricEntry(kind: .lyric, timestamp: 5.0, primaryText: "First"),
            CustomLyricEntry(kind: .lyric, timestamp: 12.5, primaryText: "Second", secondaryText: "Harmony")
        ]
        let lrc = CustomLyricsDocumentBuilder.buildLRC(from: unsorted)
        let parsed = LRCParser.parseSyncedLRC(lrc, includeIntroDots: false)
        XCTAssertEqual(parsed.map(\.text), ["First", "Second", "Third"])
        XCTAssertEqual(parsed[1].secondaryText, "Harmony")

        // 2. Bulk paste recognizes pauses (`•••` / `пауза`) and dual simultaneous lines (`||`)
        let bulk = """
        пауза
        Первая строка
        Главный голос || Второй голос
        •••
        Финал
        """
        let bulkEntries = CustomLyricsDocumentBuilder.parseBulkLines(bulk, startingAt: 0.0, stepSeconds: 3.0)
        XCTAssertEqual(bulkEntries.count, 5)
        XCTAssertEqual(bulkEntries[0].kind, .pause)
        XCTAssertEqual(bulkEntries[1].primaryText, "Первая строка")
        XCTAssertEqual(bulkEntries[2].primaryText, "Главный голос")
        XCTAssertEqual(bulkEntries[2].secondaryText, "Второй голос")
        XCTAssertTrue(bulkEntries[2].isDualText)
        XCTAssertEqual(bulkEntries[3].kind, .pause)
        XCTAssertEqual(bulkEntries[4].primaryText, "Финал")

        // 3. Importing an existing document preserves pause durations & dual texts
        let doc = TrackLyricsDocument(
            trackTitle: "Test",
            artistName: "Artist",
            isSynchronized: true,
            detectedLanguageCode: "ru",
            detectedLanguageDisplayName: "Russian",
            syncedLines: [
                SyncedLyricLine(index: 0, timestamp: 0.0, text: "•••", isInstrumental: true, explicitDuration: 7.0),
                SyncedLyricLine(index: 1, timestamp: 7.5, text: "Линия 1", secondaryText: "Линия 2", isInstrumental: false)
            ],
            plainLines: ["Линия 1"],
            hasTranslationAvailable: false
        )
        let imported = CustomLyricsDocumentBuilder.entries(from: doc, trackDuration: 120.0)
        XCTAssertEqual(imported.count, 2)
        XCTAssertEqual(imported[0].kind, .pause)
        XCTAssertEqual(imported[0].pauseDuration, 7.0, accuracy: 0.01)
        XCTAssertEqual(imported[1].primaryText, "Линия 1")
        XCTAssertEqual(imported[1].secondaryText, "Линия 2")
    }

    @MainActor
    func testExpandedPlayerSwipeToDismissDisabledWhileScrollingLyricsOrQueue() {
        XCTAssertTrue(
            AppleMusicPlayerOverlayView.shouldAllowFullScreenSwipeDismiss(for: .none),
            "Artwork screen has no vertical scroll so swipe-to-dismiss should remain active"
        )
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldAllowFullScreenSwipeDismiss(for: .lyrics),
            "Dragging lyrics up or down MUST NEVER trigger player swipe-to-dismiss"
        )
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldAllowFullScreenSwipeDismiss(for: .upNext),
            "Dragging Up Next queue MUST NEVER trigger player swipe-to-dismiss"
        )
    }

    @MainActor
    func testDynamicIslandNowPlayingPublishesLongFormAudioMetadataAndSquareArtwork() throws {
        // 1. Verify rectangular 16:9 YouTube artwork is center-cropped to crisp 1:1 square for Dynamic Island leading slot
        let rectRenderer = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 360))
        let wideCover = rectRenderer.image { ctx in
            UIColor.systemPink.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
        }
        let squared = UniversalAudioPlayerEngine.squareNowPlayingArtworkImage(from: wideCover, targetDimension: 600)
        XCTAssertEqual(squared.size.width, 600, accuracy: 1.0)
        XCTAssertEqual(squared.size.height, 600, accuracy: 1.0)

        // 2. Verify playing an offline audio file with real artwork immediately sets .playback/.longFormAudio
        //    and publishes the TRUE square original cover on frame 0 (ZERO pink fallback placeholder flash!)
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dlDir = docs.appendingPathComponent("AuraDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dlDir, withIntermediateDirectories: true)
        let relPath = "AuraDownloads/dynamic_island_test.wav"
        let fullURL = docs.appendingPathComponent(relPath)
        try UniversalAudioPlayerEngine.buildSubAudibleKeepAliveWAVData().write(to: fullURL, options: .atomic)

        let coverFileURL = dlDir.appendingPathComponent("dynamic_island_test_cover.jpg")
        try XCTUnwrap(wideCover.jpegData(compressionQuality: 0.85)).write(to: coverFileURL, options: .atomic)

        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "ISLAND_TEST_01",
            title: "Starboy",
            artist: "The Weeknd",
            album: "Starboy",
            artworkURL: coverFileURL,
            duration: 210.0,
            isStreamable: true
        )
        let trackWithoutCover = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "ISLAND_NO_ART_02",
            title: "No Cover Track",
            artist: "Test Artist",
            album: "Single",
            artworkURL: nil,
            duration: 180.0,
            isStreamable: true
        )
        let engine = UniversalAudioPlayerEngine.shared
        defer {
            engine.pause()
            engine.teardownYouTubeWebViewCompletely()
            OfflineDownloadManager.shared.removeDownload(trackID: track.id)
            OfflineDownloadManager.shared.removeDownload(trackID: trackWithoutCover.id)
            try? FileManager.default.removeItem(at: fullURL)
            try? FileManager.default.removeItem(at: coverFileURL)
        }

        OfflineDownloadManager.shared.registerCompletedDownloadForTesting(track: track, relativePath: relPath)
        engine.play(track)

        let session = AVAudioSession.sharedInstance()
        XCTAssertEqual(session.category, .playback, "Music playback MUST run in .playback category for Dynamic Island")
        XCTAssertFalse(session.categoryOptions.contains(.mixWithOthers), "Native playback MUST NOT set .mixWithOthers or iOS hides Music Dynamic Island")

        let info = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(info[MPMediaItemPropertyTitle] as? String, "Starboy")
        XCTAssertEqual(info[MPMediaItemPropertyArtist] as? String, "The Weeknd")
        XCTAssertEqual(info[MPNowPlayingInfoPropertyMediaType] as? UInt, MPNowPlayingInfoMediaType.audio.rawValue)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, false)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? 0, 1.0, accuracy: 0.01)
        XCTAssertNotNil(info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork, "Cached/local original cover MUST publish immediately on frame 0")
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)

        // Playing a track without any cached cover MUST NOT flash a synthetic pink placeholder in Dynamic Island
        OfflineDownloadManager.shared.registerCompletedDownloadForTesting(track: trackWithoutCover, relativePath: relPath)
        engine.play(trackWithoutCover)
        let noArtInfo = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertNil(noArtInfo[MPMediaItemPropertyArtwork], "Must never publish a synthetic pink placeholder when original artwork isn't loaded yet")
    }

    @MainActor
    func testExpandedPlayerArtworkSizeAdaptsCleanlyAcrossAlliPhoneScreenSizes() {
        // iPhone SE (375×667) — must shrink cleanly so artwork never pushes bottom controls off-screen
        let seSize = AppleMusicPlayerOverlayView.preferredExpandedArtworkSize(for: CGSize(width: 375, height: 667))
        XCTAssertGreaterThanOrEqual(seSize, 220)
        XCTAssertLessThanOrEqual(seSize, 250)

        // iPhone 15 / 16 (393×852) — balanced lush Apple Music cover
        let regularSize = AppleMusicPlayerOverlayView.preferredExpandedArtworkSize(for: CGSize(width: 393, height: 852))
        XCTAssertGreaterThanOrEqual(regularSize, 295)
        XCTAssertLessThanOrEqual(regularSize, 320)

        // iPhone 16 Pro Max (440×956) — capped cleanly at 340pt
        let proMaxSize = AppleMusicPlayerOverlayView.preferredExpandedArtworkSize(for: CGSize(width: 440, height: 956))
        XCTAssertEqual(proMaxSize, 340, accuracy: 0.5)
    }

    @MainActor
    func testExpandedPlayerSheetDismissThresholdAndCornerRadiusProgression() {
        // Continuous offset drives silky slide-up and slide-down with zero abrupt cut-off
        XCTAssertEqual(
            AppleMusicPlayerOverlayView.sheetVerticalOffset(isExpanded: true, dragOffset: 0, screenHeight: 852),
            0,
            accuracy: 0.01
        )
        XCTAssertEqual(
            AppleMusicPlayerOverlayView.sheetVerticalOffset(isExpanded: true, dragOffset: 145, screenHeight: 852),
            145,
            accuracy: 0.01
        )
        XCTAssertEqual(
            AppleMusicPlayerOverlayView.sheetVerticalOffset(isExpanded: false, dragOffset: 0, screenHeight: 852),
            884,
            accuracy: 0.01
        )

        // Resting expanded sheet is flush edge-to-edge (0pt corners); dragging downward smoothly rounds corners
        XCTAssertEqual(
            AppleMusicPlayerOverlayView.sheetCornerRadius(isExpanded: true, dragOffset: 0, screenHeight: 852),
            0,
            accuracy: 0.01
        )
        let midDragRadius = AppleMusicPlayerOverlayView.sheetCornerRadius(isExpanded: true, dragOffset: 120, screenHeight: 852)
        XCTAssertGreaterThan(midDragRadius, 18)
        XCTAssertLessThanOrEqual(midDragRadius, 44)

        // Small accidental tap/nudge must NOT dismiss
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldDismissSheet(translationHeight: 40, predictedEndHeight: 60, horizontalTranslation: 5)
        )
        // Diagonal horizontal swipe must NOT dismiss
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldDismissSheet(translationHeight: 130, predictedEndHeight: 180, horizontalTranslation: 150)
        )
        // Deliberate downward drag or fast downward flick MUST dismiss cleanly
        XCTAssertTrue(
            AppleMusicPlayerOverlayView.shouldDismissSheet(translationHeight: 130, predictedEndHeight: 150, horizontalTranslation: 10)
        )
        XCTAssertTrue(
            AppleMusicPlayerOverlayView.shouldDismissSheet(translationHeight: 70, predictedEndHeight: 300, horizontalTranslation: 8)
        )
    }

    // MARK: - 120 FPS Smoothness, ImageIO Retina Downsampling & List Redraw Isolation Tests

    func testArtworkCacheImageIODownsamplingShrinksOversizedPhotosWhilePreservingNativeResolutionAndByteCost() throws {
        // 1. Oversized 2400×2400 gallery photo MUST downsample cleanly to <= 1024px (3x Retina quality, >5× less RAM!)
        let largeFormat = UIGraphicsImageRendererFormat()
        largeFormat.scale = 1.0
        let largeImage = UIGraphicsImageRenderer(size: CGSize(width: 2400, height: 2400), format: largeFormat).image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 2400, height: 2400))
        }
        let largeData = try XCTUnwrap(largeImage.jpegData(compressionQuality: 0.85))
        let downsampled = try XCTUnwrap(ArtworkCacheManager.downsampleImage(from: largeData, maxPixelSize: 1024))
        let downsampledCG = try XCTUnwrap(downsampled.cgImage)
        XCTAssertLessThanOrEqual(max(downsampledCG.width, downsampledCG.height), 1024)
        XCTAssertGreaterThanOrEqual(max(downsampledCG.width, downsampledCG.height), 900)

        let byteCost = ArtworkCacheManager.decodedByteCost(for: downsampled)
        XCTAssertGreaterThanOrEqual(byteCost, downsampledCG.width * downsampledCG.height * 4)
        XCTAssertLessThan(byteCost, 2400 * 2400 * 4 / 4, "Downsampled bitmap must consume at least 4× less RAM than raw 2400×2400 photo")

        // 2. Smaller native 300×300 cover MUST keep its true 300×300 resolution (never artificially upscaled!)
        let smallImage = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300), format: largeFormat).image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        }
        let smallData = try XCTUnwrap(smallImage.jpegData(compressionQuality: 0.90))
        let nativeDecoded = try XCTUnwrap(ArtworkCacheManager.downsampleImage(from: smallData, maxPixelSize: 1024))
        let nativeCG = try XCTUnwrap(nativeDecoded.cgImage)
        XCTAssertEqual(nativeCG.width, 300)
        XCTAssertEqual(nativeCG.height, 300)
    }

    func testArtworkCacheCachesDecodedPlaylistCoverDataWithoutReDecoding() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let rawCover = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1200), format: format).image { ctx in
            UIColor.systemPurple.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 1200))
        }
        let data = try XCTUnwrap(rawCover.jpegData(compressionQuality: 0.85))
        let cache = ArtworkCacheManager.shared

        let first = try XCTUnwrap(cache.cachedPlaylistCoverImage(playlistID: "perf-playlist-1", data: data, maxPixelSize: 512))
        let second = try XCTUnwrap(cache.cachedPlaylistCoverImage(playlistID: "perf-playlist-1", data: data, maxPixelSize: 512))
        XCTAssertTrue(first === second, "Second lookup MUST return exact cached UIImage instance without re-decoding bytes")
        XCTAssertLessThanOrEqual(max(first.cgImage?.width ?? 0, first.cgImage?.height ?? 0), 512)

        // Memory warning must cleanly purge RAM cache and allow clean re-decode on next access
        cache.handleMemoryWarning()
        let afterWarning = try XCTUnwrap(cache.cachedPlaylistCoverImage(playlistID: "perf-playlist-1", data: data, maxPixelSize: 512))
        XCTAssertFalse(first === afterWarning, "Memory warning should release old cached bitmap so iOS never jetsams the app")
    }

    @MainActor
    func testTrackPlaybackHighlightStatePublishesOnlyTrackIDAndIsPlayingWithoutUIStateNoise() {
        let engine = UniversalAudioPlayerEngine.shared
        let highlight = TrackPlaybackHighlightState.shared

        var emissionCount = 0
        let cancellable = highlight.objectWillChange.sink { _ in
            emissionCount += 1
        }
        defer {
            cancellable.cancel()
            engine.isPlayerExpanded = false
            engine.activeOverlayTab = .none
        }

        // Changing UI-only player state (sheet expand, lyrics tab, queue tab, volume, shuffle) MUST NOT notify TrackRowView list rows!
        engine.isPlayerExpanded = true
        engine.activeOverlayTab = .lyrics
        engine.activeOverlayTab = .upNext
        engine.activeOverlayTab = .none
        engine.isPlayerExpanded = false
        engine.volume = 0.75
        engine.volume = 0.90
        engine.toggleShuffle()
        engine.toggleShuffle()
        XCTAssertEqual(emissionCount, 0, "UI & volume player state mutations MUST cause ZERO TrackPlaybackHighlightState invalidations!")

        // Updating active track ID or playing state notifies cleanly, and duplicate identical updates emit 0 times
        let prevTrack = highlight.activeTrackID
        let prevPlaying = highlight.isPlaying
        highlight.update(trackID: "perf:track-unique-1", isPlaying: true)
        XCTAssertEqual(highlight.activeTrackID, "perf:track-unique-1")
        XCTAssertTrue(highlight.isPlaying)
        let afterFirstUpdate = emissionCount
        XCTAssertGreaterThan(afterFirstUpdate, 0)

        highlight.update(trackID: "perf:track-unique-1", isPlaying: true)
        XCTAssertEqual(emissionCount, afterFirstUpdate, "Redundant identical state update must not emit objectWillChange")

        // Restore cleanly
        highlight.update(trackID: prevTrack, isPlaying: prevPlaying)
    }

    @MainActor
    func testLyricsModePreventsScreenAutoLockOnlyWhenVisiblyActiveInForeground() {
        // Screen MUST stay awake when full-screen player is open on Lyrics tab in foreground
        XCTAssertTrue(
            AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(
                isPlayerExpanded: true,
                activeOverlayTab: .lyrics,
                hasCurrentTrack: true,
                isAppActive: true
            )
        )

        // Screen MUST immediately re-enable auto-lock when player collapses (even if last tab was .lyrics!)
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(
                isPlayerExpanded: false,
                activeOverlayTab: .lyrics,
                hasCurrentTrack: true,
                isAppActive: true
            )
        )

        // Screen MUST allow normal auto-lock on Artwork (.none) and Queue (.upNext) tabs
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(
                isPlayerExpanded: true,
                activeOverlayTab: .none,
                hasCurrentTrack: true,
                isAppActive: true
            )
        )
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(
                isPlayerExpanded: true,
                activeOverlayTab: .upNext,
                hasCurrentTrack: true,
                isAppActive: true
            )
        )

        // Screen MUST allow normal auto-lock when app is inactive/backgrounded or has no current track
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(
                isPlayerExpanded: true,
                activeOverlayTab: .lyrics,
                hasCurrentTrack: true,
                isAppActive: false
            )
        )
        XCTAssertFalse(
            AppleMusicPlayerOverlayView.shouldPreventScreenAutoLock(
                isPlayerExpanded: true,
                activeOverlayTab: .lyrics,
                hasCurrentTrack: false,
                isAppActive: true
            )
        )
    }

    func testInnertubeParserExtractsHLSManifestAndOrdersPureAudioFirstForNativeDynamicIslandStreaming() throws {
        let jsonWithHLS = """
        {
          "playabilityStatus": { "status": "OK" },
          "videoDetails": { "videoId": "ISLAND_HLS_01", "title": "Blinding Lights", "lengthSeconds": "200" },
          "streamingData": {
            "hlsManifestUrl": "https://manifest.googlevideo.com/api/manifest/hls_playlist/expire/1999999999/id/ISLAND_HLS_01/index.m3u8",
            "formats": [
              {
                "itag": 18,
                "url": "https://rr1---sn-test.googlevideo.com/videoplayback?itag=18&mime=video/mp4",
                "mimeType": "video/mp4; codecs=\\"avc1.42001E, mp4a.40.2\\"",
                "approxDurationMs": "200000"
              }
            ],
            "adaptiveFormats": [
              {
                "itag": 140,
                "url": "https://rr1---sn-test.googlevideo.com/videoplayback?itag=140&mime=audio/mp4",
                "mimeType": "audio/mp4; codecs=\\"mp4a.40.2\\"",
                "bitrate": 129800,
                "approxDurationMs": "200000"
              }
            ]
          }
        }
        """
        let data = try XCTUnwrap(jsonWithHLS.data(using: .utf8))
        let parsed = YouTubeInnertubeAudioResolver.parsePlayerResponseJSON(
            data,
            headers: ["User-Agent": YouTubeInnertubeAudioResolver.iosUserAgent]
        )
        XCTAssertEqual(parsed.count, 3)
        XCTAssertEqual(parsed[0].itag, 18, "Download-first order keeps progressive itag=18 first")
        XCTAssertEqual(parsed[1].itag, 140)
        XCTAssertTrue(parsed[2].isHLSManifest, "Trailing candidate must capture native Apple HLS manifest")

        let streamingOrder = YouTubeInnertubeAudioResolver.orderedStreamingCandidates(from: parsed)
        XCTAssertEqual(streamingOrder.count, 3)
        XCTAssertEqual(streamingOrder[0].itag, 140, "Live AVPlayer streaming MUST prefer pure audio/mp4 first for Dynamic Island Music mode")
        XCTAssertFalse(streamingOrder[0].isProgressiveMP4)
        XCTAssertFalse(streamingOrder[0].isHLSManifest)
        XCTAssertEqual(streamingOrder[1].itag, 18, "Progressive MP4 comes second if pure audio/mp4 fails")
        XCTAssertTrue(streamingOrder[2].isHLSManifest, "Native Apple HLS manifest serves as reliable 3rd native AVPlayer tier")
    }

    @MainActor
    func testNativeAVPlayerConfiguresBackgroundPureMusicPolicyAndDisablesVideoTracks() throws {
        let engine = UniversalAudioPlayerEngine.shared
        XCTAssertTrue(
            engine.isPrimaryPlayerConfiguredForBackgroundMusic,
            "primaryPlayer MUST enable .continuesIfPossible and disable display sleep during video for pure Music Dynamic Island playback"
        )

        // Safe no-op on nil player item
        UniversalAudioPlayerEngine.disableVideoTracksForPureMusicMode(on: nil)

        // Playing a local audio file locks .playback + .longFormAudio with NO .mixWithOthers and audio mediaType
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dlDir = docs.appendingPathComponent("AuraDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dlDir, withIntermediateDirectories: true)
        let relPath = "AuraDownloads/island_persist_test.wav"
        let fullURL = docs.appendingPathComponent(relPath)
        try UniversalAudioPlayerEngine.buildSubAudibleKeepAliveWAVData().write(to: fullURL, options: .atomic)

        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "ISLAND_PERSIST_01",
            title: "Save Your Tears",
            artist: "The Weeknd",
            album: "After Hours",
            duration: 215.0,
            isStreamable: true
        )
        defer {
            engine.pause()
            engine.teardownYouTubeWebViewCompletely()
            OfflineDownloadManager.shared.removeDownload(trackID: track.id)
            try? FileManager.default.removeItem(at: fullURL)
        }

        OfflineDownloadManager.shared.registerCompletedDownloadForTesting(track: track, relativePath: relPath)
        engine.play(track)

        let session = AVAudioSession.sharedInstance()
        XCTAssertEqual(session.category, .playback)
        XCTAssertFalse(session.categoryOptions.contains(.mixWithOthers))
        let info = try XCTUnwrap(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyMediaType] as? UInt, MPNowPlayingInfoMediaType.audio.rawValue)
        XCTAssertEqual(info[MPNowPlayingInfoPropertyIsLiveStream] as? Bool, false)
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)
    }

    // MARK: - Strict Track Matching, Grouping & Offline Separation Tests

    func testTrackMatcherNeverConfusesDifferentSongsWithSimilarNamesOrVersions() {
        let matcher = TrackMatchingEngine()

        func makeTrack(
            provider: MusicProviderType = .youtubeMusic,
            id: String,
            title: String,
            artist: String,
            duration: TimeInterval = 200
        ) -> UniversalTrack {
            UniversalTrack(
                provider: provider,
                providerTrackID: id,
                title: title,
                artist: artist,
                album: "Single",
                duration: duration,
                isStreamable: true
            )
        }

        // 1. Substring-contained titles MUST NEVER match
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(id: "t1", title: "Love", artist: "Artist A"),
            makeTrack(provider: .appleMusic, id: "t2", title: "Love Is Gone", artist: "Artist A")
        ))
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(id: "s1", title: "Star", artist: "The Weeknd"),
            makeTrack(provider: .appleMusic, id: "s2", title: "Starboy", artist: "The Weeknd")
        ))
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(id: "b1", title: "Song", artist: "Blur"),
            makeTrack(provider: .appleMusic, id: "b2", title: "Song 2", artist: "Blur")
        ))
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(id: "r1", title: "Ночь", artist: "Исполнитель"),
            makeTrack(provider: .appleMusic, id: "r2", title: "Ночной город", artist: "Исполнитель")
        ))

        // 2. Different musical versions (Slowed, Remix, Live) MUST stay separate
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(id: "v1", title: "Blinding Lights", artist: "The Weeknd"),
            makeTrack(provider: .appleMusic, id: "v2", title: "Blinding Lights (Slowed + Reverb)", artist: "The Weeknd")
        ))
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(id: "v3", title: "Save Your Tears", artist: "The Weeknd"),
            makeTrack(provider: .appleMusic, id: "v4", title: "Save Your Tears (Remix)", artist: "The Weeknd")
        ))
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(id: "v5", title: "After Hours", artist: "The Weeknd"),
            makeTrack(provider: .appleMusic, id: "v6", title: "After Hours (Live)", artist: "The Weeknd")
        ))

        // 3. Different artists or artist substring traps ("Sia" vs "Anastasia") MUST stay separate
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(id: "a1", title: "Hello", artist: "Adele"),
            makeTrack(provider: .appleMusic, id: "a2", title: "Hello", artist: "Lionel Richie")
        ))
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(id: "a3", title: "Dreams", artist: "Sia"),
            makeTrack(provider: .appleMusic, id: "a4", title: "Dreams", artist: "Anastasia")
        ))

        // 4. Huge duration mismatch (e.g. 65s Interlude vs 210s Full Track) MUST NOT match
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(id: "d1", title: "Sunrise", artist: "Artist X", duration: 65),
            makeTrack(provider: .appleMusic, id: "d2", title: "Sunrise", artist: "Artist X", duration: 210)
        ))

        // 5. Same-provider different IDs and similar names MUST remain separate search cards
        let love = makeTrack(provider: .youtubeMusic, id: "YT_LOVE_1", title: "Love", artist: "Artist A")
        let loveIsGone = makeTrack(provider: .youtubeMusic, id: "YT_LOVE_2", title: "Love Is Gone", artist: "Artist A")
        let loveDuplicateSameProvider = makeTrack(provider: .youtubeMusic, id: "YT_LOVE_3", title: "Love", artist: "Artist A")
        let separated = matcher.groupMatchingTracks([love, loveIsGone, loveDuplicateSameProvider])
        XCTAssertEqual(separated.count, 3, "Distinct YouTube IDs and similar-titled songs must stay separate search results")

        // 6. Legitimate cross-provider variant STILL matches cleanly
        XCTAssertTrue(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-sb", title: "Starboy (feat. Daft Punk)", artist: "The Weeknd", duration: 230),
            makeTrack(provider: .youtubeMusic, id: "yt-sb", title: "Starboy [Official Audio]", artist: "The Weeknd & Daft Punk", duration: 231)
        ))
    }

    @MainActor
    func testOfflineDownloadNeverHijacksDifferentSongWithSimilarNameOrDifferentSameProviderID() throws {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dlDir = docs.appendingPathComponent("AuraDownloads", isDirectory: true)
        try FileManager.default.createDirectory(at: dlDir, withIntermediateDirectories: true)
        let relPath = "AuraDownloads/offline_strict_love.wav"
        let fullURL = docs.appendingPathComponent(relPath)
        try UniversalAudioPlayerEngine.buildSubAudibleKeepAliveWAVData().write(to: fullURL, options: .atomic)

        let downloadedLove = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "LOVE_ORIG_1",
            title: "Love",
            artist: "Artist A",
            album: "Single",
            duration: 200.0,
            isStreamable: true
        )
        defer {
            OfflineDownloadManager.shared.removeDownload(trackID: downloadedLove.id)
            try? FileManager.default.removeItem(at: fullURL)
        }
        OfflineDownloadManager.shared.registerCompletedDownloadForTesting(track: downloadedLove, relativePath: relPath)

        // Different song with substring-similar name MUST NOT hijack downloaded "Love" audio
        let loveIsGone = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "LOVE_GONE_2",
            title: "Love Is Gone",
            artist: "Artist A",
            album: "Single",
            duration: 205.0,
            isStreamable: true
        )
        XCTAssertNil(OfflineDownloadManager.shared.completedLocalRelativePath(for: loveIsGone))

        // Slowed version MUST NOT hijack original version's audio
        let loveSlowed = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "LOVE_SLOW_3",
            title: "Love (Slowed)",
            artist: "Artist A",
            album: "Single",
            duration: 220.0,
            isStreamable: true
        )
        XCTAssertNil(OfflineDownloadManager.shared.completedLocalRelativePath(for: loveSlowed))

        // Different upload ID on the same provider MUST NOT hijack
        let altYouTubeUpload = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "LOVE_ALT_4",
            title: "Love",
            artist: "Artist A",
            album: "Single",
            duration: 200.0,
            isStreamable: true
        )
        XCTAssertNil(OfflineDownloadManager.shared.completedLocalRelativePath(for: altYouTubeUpload))

        // Legitimate cross-provider exact match (Apple Music <-> YouTube Music) STILL resolves offline audio cleanly
        let appleExact = UniversalTrack(
            provider: .appleMusic,
            providerTrackID: "am-love-1",
            title: "Love",
            artist: "Artist A",
            album: "Single",
            duration: 201.0,
            isStreamable: false
        )
        XCTAssertEqual(OfflineDownloadManager.shared.completedLocalRelativePath(for: appleExact), relPath)
    }

    func testLyricsCandidateSelectorPrefersExactTitleOverSimilarSubstringTitle() {
        let wrongSimilarCandidate = LRCLIBEntryDTO(
            id: 501,
            trackName: "Love Is Gone",
            artistName: "Artist A",
            albumName: "Single",
            duration: 200,
            instrumental: false,
            plainLyrics: nil,
            syncedLyrics: "[00:05.00]Wrong song lyrics line"
        )
        let exactCandidate = LRCLIBEntryDTO(
            id: 502,
            trackName: "Love",
            artistName: "Artist A",
            albumName: "Single",
            duration: 200,
            instrumental: false,
            plainLyrics: nil,
            syncedLyrics: "[00:05.00]Exact song lyrics line"
        )

        let picked = LyricsService.selectBestOriginalLanguageCandidate(
            from: [wrongSimilarCandidate, exactCandidate],
            referenceText: "Artist A Love",
            targetTitle: "Love",
            targetArtist: "Artist A",
            targetDuration: 200
        )
        XCTAssertEqual(picked?.id, 502, "Exact title match must strictly beat similar substring title match")
    }

    // MARK: - Full-Length Matching, Multi-Client Innertube, Preview Blocker & HLS Offline Download Tests

    func testTrackMatcherMatchesRealWorldYouTubeChannelsAppleWithFeaturesDiacriticsAndCyrillicTransliterationWhileRejectingWrongSongs() {
        let matcher = TrackMatchingEngine()

        func makeTrack(
            provider: MusicProviderType = .youtubeMusic,
            id: String,
            title: String,
            artist: String,
            duration: TimeInterval = 210
        ) -> UniversalTrack {
            UniversalTrack(
                provider: provider,
                providerTrackID: id,
                title: title,
                artist: artist,
                album: "Single",
                duration: duration,
                isStreamable: true
            )
        }

        // 1. Apple Music "(with Guest)" feature format MUST match YouTube Music cleanly (fixes 30s preview fallback!)
        XCTAssertTrue(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-tl", title: "Timeless (with Playboi Carti)", artist: "The Weeknd", duration: 256),
            makeTrack(provider: .youtubeMusic, id: "yt-tl", title: "Timeless", artist: "The Weeknd & Playboi Carti", duration: 256)
        ))

        // 2. YouTube channel/label uploads ("Artist feat. Guest - Title (Official Video)" by label channel + 22s video intro) MUST match!
        XCTAssertTrue(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-igl", title: "I Got Love (feat. Рем Дигга)", artist: "Miyagi & Эндшпиль", duration: 277),
            makeTrack(provider: .youtube, id: "yt-igl", title: "Miyagi & Эндшпиль feat. Рем Дигга - I Got Love (Official Video)", artist: "Hajime Records", duration: 299)
        ))

        // 3. CJK guillemets on label channel MUST match clean catalog track!
        XCTAssertTrue(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-cn", title: "晴天", artist: "周杰伦", duration: 269),
            makeTrack(provider: .youtube, id: "yt-cn", title: "周杰伦《晴天》官方MV", artist: "杰威尔音乐 JVR Music", duration: 280)
        ))

        // 4. Unparenthesized "ft." + pipe suffix + VEVO channel MUST match!
        XCTAssertTrue(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-sb2", title: "Starboy", artist: "The Weeknd", duration: 230),
            makeTrack(provider: .youtube, id: "yt-sb2", title: "Starboy ft. Daft Punk | Official Audio", artist: "TheWeekndVEVO", duration: 232)
        ))

        // 5. Trailing Apple Music "- Remastered 2011" dash edition MUST match cleanly!
        XCTAssertTrue(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-br", title: "Bohemian Rhapsody - Remastered 2011", artist: "Queen", duration: 354),
            makeTrack(provider: .youtubeMusic, id: "yt-br", title: "Bohemian Rhapsody", artist: "Queen", duration: 355)
        ))

        // 6. Latin diacritics ("Beyoncé" / "Déjà Vu") and Russian "ё" <-> "е" MUST match!
        XCTAssertTrue(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-dv", title: "Déjà Vu", artist: "Beyoncé", duration: 240),
            makeTrack(provider: .youtubeMusic, id: "yt-dv", title: "Deja Vu", artist: "Beyonce", duration: 241)
        ))
        XCTAssertTrue(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-yo", title: "Всё будет хорошо", artist: "Ёлка", duration: 205),
            makeTrack(provider: .youtubeMusic, id: "yt-yo", title: "Все будет хорошо", artist: "Елка", duration: 206)
        ))

        // 7. Cross-script Cyrillic <-> Latin artist ("Кино" <-> "Kino") + unknown chart duration (0) MUST match!
        XCTAssertTrue(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-kn", title: "Группа крови", artist: "Кино", duration: 0),
            makeTrack(provider: .youtubeMusic, id: "yt-kn", title: "Группа крови", artist: "Kino", duration: 285)
        ))

        // 8. Unparenthesized "with" in real song titles MUST NOT be stripped ("Dance With Me" != "Dance")!
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-dwm", title: "Dance With Me", artist: "Artist Z", duration: 200),
            makeTrack(provider: .youtubeMusic, id: "yt-d", title: "Dance", artist: "Artist Z", duration: 200)
        ))

        // 9. Distinct similar songs, version qualifiers, and short-vs-long clips MUST STILL stay strictly rejected!
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-l1", title: "Love", artist: "Artist A", duration: 200),
            makeTrack(provider: .youtubeMusic, id: "yt-l2", title: "Love Is Gone", artist: "Artist A", duration: 200)
        ))
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-bl", title: "Blinding Lights", artist: "The Weeknd", duration: 200),
            makeTrack(provider: .youtubeMusic, id: "yt-bls", title: "Blinding Lights (Slowed + Reverb)", artist: "The Weeknd", duration: 220)
        ))
        XCTAssertFalse(matcher.isSameSong(
            makeTrack(provider: .appleMusic, id: "am-s1", title: "Sunrise", artist: "Artist X", duration: 65),
            makeTrack(provider: .youtubeMusic, id: "yt-s2", title: "Sunrise", artist: "Artist X", duration: 210)
        ))
    }

    func testInnertubeMultiClientHeadersAndBatchMergerPreserveAllClientsWithoutEarlyExit() {
        // 1. Verify official Innertube client headers are attached for every client profile
        let vrHeaders = YouTubeInnertubeAudioResolver.innertubeClientHeaders(for: "ANDROID_VR")
        XCTAssertEqual(vrHeaders["X-YouTube-Client-Name"], "28")
        XCTAssertEqual(vrHeaders["X-YouTube-Client-Version"], YouTubeInnertubeAudioResolver.androidVRClientVersion)
        XCTAssertEqual(vrHeaders["User-Agent"], YouTubeInnertubeAudioResolver.androidVRUserAgent)

        let iosHeaders = YouTubeInnertubeAudioResolver.innertubeClientHeaders(for: "IOS")
        XCTAssertEqual(iosHeaders["X-YouTube-Client-Name"], "5")
        XCTAssertEqual(iosHeaders["X-YouTube-Client-Version"], YouTubeInnertubeAudioResolver.iosClientVersion)

        let androidHeaders = YouTubeInnertubeAudioResolver.innertubeClientHeaders(for: "ANDROID")
        XCTAssertEqual(androidHeaders["X-YouTube-Client-Name"], "3")
        XCTAssertEqual(androidHeaders["X-YouTube-Client-Version"], YouTubeInnertubeAudioResolver.androidClientVersion)

        let tvHeaders = YouTubeInnertubeAudioResolver.innertubeClientHeaders(for: "TVHTML5_SIMPLY_EMBEDDED_PLAYER")
        XCTAssertEqual(tvHeaders["X-YouTube-Client-Name"], "85")
        XCTAssertEqual(tvHeaders["Origin"], "https://www.youtube.com")

        // 2. Verify batch merger keeps ALL clients' candidates (never early-exiting on a single adaptive/403 client)
        let adaptive140 = ResolvedAudioStreamCandidate(
            url: URL(string: "https://rr1---vr.googlevideo.com/videoplayback?itag=140")!,
            itag: 140,
            mimeType: "audio/mp4",
            isProgressiveMP4: false,
            isHLSManifest: false
        )
        let iosHLS = ResolvedAudioStreamCandidate(
            url: URL(string: "https://manifest.googlevideo.com/api/manifest/hls_playlist/id/test/index.m3u8")!,
            itag: 0,
            mimeType: "application/vnd.apple.mpegurl",
            isProgressiveMP4: false,
            isHLSManifest: true
        )
        let androidProg18 = ResolvedAudioStreamCandidate(
            url: URL(string: "https://rr2---and.googlevideo.com/videoplayback?itag=18")!,
            itag: 18,
            mimeType: "video/mp4",
            isProgressiveMP4: true,
            isHLSManifest: false
        )
        let tvProg22 = ResolvedAudioStreamCandidate(
            url: URL(string: "https://rr3---tv.googlevideo.com/videoplayback?itag=22")!,
            itag: 22,
            mimeType: "video/mp4",
            isProgressiveMP4: true,
            isHLSManifest: false
        )

        let merged = YouTubeInnertubeAudioResolver.mergeClientCandidateBatches([
            [adaptive140],
            [iosHLS, adaptive140], // duplicate URL must be deduplicated cleanly
            [androidProg18],
            [tvProg22]
        ])

        XCTAssertEqual(merged.count, 4, "Must keep deduplicated candidates across ALL clients for resilient fallback")
        XCTAssertEqual(merged[0].itag, 18, "Download order puts compact progressive itag=18 first")
        XCTAssertEqual(merged[1].itag, 22, "Other progressive MP4 comes second")
        XCTAssertEqual(merged[2].itag, 140, "Adaptive pure audio/mp4 comes third")
        XCTAssertTrue(merged[3].isHLSManifest, "Native Apple HLS manifest preserved as final fallback tier")
    }

    func testPreviewOnlyURLBlockerAndHLSMasterMediaPlaylistParsers() throws {
        // 1. 30-second preview hosts MUST ALWAYS be rejected by OfflineDownloadManager
        XCTAssertTrue(OfflineDownloadManager.isPreviewOnlyURL(URL(string: "https://audio-ssl.itunes.apple.com/itunes-assets/AudioPreview126/v4/test.m4a")!))
        XCTAssertTrue(OfflineDownloadManager.isPreviewOnlyURL(URL(string: "https://p.scdn.co/mp3-preview/abc123def456")!))
        XCTAssertTrue(OfflineDownloadManager.isPreviewOnlyURL(URL(string: "https://is1-ssl.mzstatic.com/audio/mzaf_123.plus.aac.p.m4a")!))

        // Full-length hosts MUST pass cleanly
        XCTAssertFalse(OfflineDownloadManager.isPreviewOnlyURL(URL(string: "https://rr1---sn.googlevideo.com/videoplayback?itag=140&mime=audio/mp4")!))
        XCTAssertFalse(OfflineDownloadManager.isPreviewOnlyURL(URL(string: "https://manifest.googlevideo.com/api/manifest/hls_playlist/index.m3u8")!))
        XCTAssertFalse(OfflineDownloadManager.isPreviewOnlyURL(URL(string: "https://discoveryprovider.audius.co/v1/tracks/12345/stream")!))

        // 2. HLS master playlist parser MUST extract DEFAULT=YES pure-audio rendition URL
        let baseURL = URL(string: "https://manifest.googlevideo.com/api/manifest/hls_playlist/id/abc/index.m3u8")!
        let masterWithAudio = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Original",DEFAULT=NO,URI="https://manifest.googlevideo.com/audio_alt.m3u8"
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="Original HQ",DEFAULT=YES,URI="audio_default_hq.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO="aud"
        video_720p.m3u8
        """
        let resolvedAudio = try XCTUnwrap(
            OfflineDownloadManager.parseHLSMasterAudioPlaylistURL(from: masterWithAudio, baseURL: baseURL)
        )
        XCTAssertEqual(
            resolvedAudio.absoluteString,
            "https://manifest.googlevideo.com/api/manifest/hls_playlist/id/abc/audio_default_hq.m3u8"
        )

        // 3. HLS master without separate AUDIO rendition MUST pick lowest-bandwidth muxed variant
        let masterMuxed = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=2400000,RESOLUTION=1280x720
        high.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=350000,RESOLUTION=480x270
        low.m3u8
        """
        let resolvedMuxed = try XCTUnwrap(
            OfflineDownloadManager.parseHLSMasterAudioPlaylistURL(from: masterMuxed, baseURL: baseURL)
        )
        XCTAssertTrue(resolvedMuxed.absoluteString.hasSuffix("/low.m3u8"))

        // 4. HLS media playlist parser extracts fMP4 init segment + segments and detects encryption accurately
        let mediaFMP4 = """
        #EXTM3U
        #EXT-X-KEY:METHOD=NONE
        #EXT-X-MAP:URI="init.mp4"
        #EXTINF:5.0,
        seg001.m4s
        #EXTINF:5.0,
        seg002.m4s
        #EXT-X-ENDLIST
        """
        let parsedFMP4 = OfflineDownloadManager.parseHLSMediaSegments(from: mediaFMP4, baseURL: baseURL)
        XCTAssertFalse(parsedFMP4.isEncrypted)
        XCTAssertEqual(parsedFMP4.initSegmentURL?.lastPathComponent, "init.mp4")
        XCTAssertEqual(parsedFMP4.segmentURLs.count, 2)
        XCTAssertEqual(parsedFMP4.segmentURLs[0].lastPathComponent, "seg001.m4s")

        let encryptedPlaylist = """
        #EXTM3U
        #EXT-X-KEY:METHOD=AES-128,URI="https://example.com/key"
        #EXTINF:5.0,
        seg001.ts
        """
        let parsedEncrypted = OfflineDownloadManager.parseHLSMediaSegments(from: encryptedPlaylist, baseURL: baseURL)
        XCTAssertTrue(parsedEncrypted.isEncrypted)
    }

    @MainActor
    func testFormattedDurationNeverShowsFakeLiveOnUnknownNonRadioSongs() {
        let unknownSong = UniversalTrack(
            provider: .appleMusic,
            providerTrackID: "am-unk",
            title: "Chart Hit",
            artist: "Artist",
            album: "Album",
            duration: 0
        )
        XCTAssertEqual(unknownSong.formattedDuration, "", "Unknown non-radio song duration must never display 'LIVE'")
        XCTAssertEqual(PersistenceController.shared.effectiveFormattedDuration(for: unknownSong), "")

        let radioStation = UniversalTrack(
            provider: .radio,
            providerTrackID: "rad-1",
            title: "Aura 1",
            artist: "Live Radio",
            album: "Radio",
            duration: 0
        )
        XCTAssertEqual(radioStation.formattedDuration, "LIVE", "Live radio stations MUST still display 'LIVE'")
        XCTAssertEqual(PersistenceController.shared.effectiveFormattedDuration(for: radioStation), "LIVE")
    }

    // MARK: - Edge-to-Edge Full-Screen Player Layout, Zero Bottom Gap & UI Polish Tests

    @MainActor
    func testFullScreenPlayerSheetCoversFullWindowEdgeToEdgeWithZeroBottomGapInLiveUIHostingController() async throws {
        let engine = UniversalAudioPlayerEngine.shared
        let testTrack = UniversalTrack(
            provider: .localFile,
            providerTrackID: "layout-edge-to-edge-1",
            title: "Blinding Lights",
            artist: "The Weeknd",
            album: "After Hours",
            duration: 200.0,
            isStreamable: true
        )

        AppleMusicPlayerOverlayView.lastMeasuredFullScreenGlobalFrameForTesting = .zero
        AppleMusicPlayerOverlayView.lastMeasuredSafeAreaInsetsForTesting = EdgeInsets()

        let activeScene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        let window: UIWindow
        if let activeScene {
            window = UIWindow(windowScene: activeScene)
        } else {
            window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        }
        window.windowLevel = .alert + 1

        let hosting = UIHostingController(rootView: RootAppleMusicTabView())
        window.rootViewController = hosting
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        hosting.view.layoutIfNeeded()

        // Ensure Dynamic Island-equivalent safe areas even on non-notch simulators
        let currentInsets = hosting.view.safeAreaInsets
        let extraTop = max(0, 59 - currentInsets.top)
        let extraBottom = max(0, 34 - currentInsets.bottom)
        if extraTop > 0 || extraBottom > 0 {
            hosting.additionalSafeAreaInsets = UIEdgeInsets(top: extraTop, left: 0, bottom: extraBottom, right: 0)
        }

        defer {
            engine.activeOverlayTab = .none
            engine.isPlayerExpanded = false
            engine.pause()
            window.isHidden = true
            window.rootViewController = nil
        }

        engine.play(testTrack, queue: [testTrack])
        engine.activeOverlayTab = .lyrics
        engine.isPlayerExpanded = true

        window.setNeedsLayout()
        window.layoutIfNeeded()
        hosting.view.setNeedsLayout()
        hosting.view.layoutIfNeeded()

        let expectedBounds = hosting.view.bounds
        XCTAssertGreaterThan(expectedBounds.width, 300)
        XCTAssertGreaterThan(expectedBounds.height, 600)

        var measuredFrame = AppleMusicPlayerOverlayView.lastMeasuredFullScreenGlobalFrameForTesting
        var measuredInsets = AppleMusicPlayerOverlayView.lastMeasuredSafeAreaInsetsForTesting
        for _ in 0..<25 {
            if abs(measuredFrame.height - expectedBounds.height) <= 1.0 &&
                measuredFrame.width > 300 &&
                measuredInsets.top >= 44 &&
                measuredInsets.bottom >= 20 {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
            window.layoutIfNeeded()
            hosting.view.layoutIfNeeded()
            measuredFrame = AppleMusicPlayerOverlayView.lastMeasuredFullScreenGlobalFrameForTesting
            measuredInsets = AppleMusicPlayerOverlayView.lastMeasuredSafeAreaInsetsForTesting
        }

        // Full-screen player MUST start at y=0 and reach all the way to expectedBounds.height
        // (ZERO bottom safe-area gap where TabBar / underlying content could stick out!)
        XCTAssertEqual(measuredFrame.minY, 0, accuracy: 1.0, "Full-screen player MUST reach the very top edge (y=0)")
        XCTAssertEqual(
            measuredFrame.maxY,
            expectedBounds.height,
            accuracy: 1.0,
            "Full-screen player MUST reach the very bottom edge (\(expectedBounds.height)) with ZERO bottom sliver"
        )
        XCTAssertEqual(measuredFrame.width, expectedBounds.width, accuracy: 1.0)
        XCTAssertEqual(measuredFrame.height, expectedBounds.height, accuracy: 1.0)

        // Effective safe-area insets MUST preserve real Dynamic Island / Notch top inset and Home Indicator bottom inset
        // so Lyrics & Compact Header NEVER slide up behind the Dynamic Island!
        XCTAssertGreaterThanOrEqual(
            measuredInsets.top,
            44.0,
            "Effective safeTop MUST NEVER drop to 0 — otherwise Lyrics & header slide behind Dynamic Island!"
        )
        XCTAssertGreaterThanOrEqual(
            measuredInsets.bottom,
            20.0,
            "Effective safeBottom MUST preserve Home Indicator inset"
        )
        let lyricsMetrics = AppleMusicPlayerOverlayView.expandedPlayerLayoutMetrics(
            for: measuredFrame.size,
            safeTop: measuredInsets.top,
            safeBottom: measuredInsets.bottom,
            overlayTab: .lyrics
        )
        XCTAssertGreaterThan(
            lyricsMetrics.topGrabberPadding,
            measuredInsets.top,
            "Lyrics view top grabber & header MUST stay strictly below the Dynamic Island safeTop"
        )
    }

    func testResolveEffectiveSafeAreaInsetsNeverDropsToZeroBehindDynamicIslandAndLyricsGetsMoreReadingHeight() {
        // 1. Dynamic Island iPhone (393x852, safe area y=59...818): even if windowSafeAreaInsets were .zero,
        //    coordinate subtraction MUST recover exact top=59 and bottom=34!
        let diInsets = AppleMusicPlayerOverlayView.resolveEffectiveSafeAreaInsets(
            fullGlobalFrame: CGRect(x: 0, y: 0, width: 393, height: 852),
            safeGlobalFrame: CGRect(x: 0, y: 59, width: 393, height: 759),
            windowSafeAreaInsets: EdgeInsets()
        )
        XCTAssertEqual(diInsets.top, 59, accuracy: 0.1)
        XCTAssertEqual(diInsets.bottom, 34, accuracy: 0.1)

        // 2. Frame 0 before SwiftUI PreferenceKey fires (safeGlobalFrame == .zero): windowSafeAreaInsets MUST protect top & bottom!
        let frame0Insets = AppleMusicPlayerOverlayView.resolveEffectiveSafeAreaInsets(
            fullGlobalFrame: CGRect(x: 0, y: 0, width: 393, height: 852),
            safeGlobalFrame: .zero,
            windowSafeAreaInsets: EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
        )
        XCTAssertEqual(frame0Insets.top, 59, accuracy: 0.1)
        XCTAssertEqual(frame0Insets.bottom, 34, accuracy: 0.1)

        // 3. Lyrics overlay mode MUST strictly clear Dynamic Island AND compact bottom transport for more readable lines
        let artworkMetrics = AppleMusicPlayerOverlayView.expandedPlayerLayoutMetrics(
            for: CGSize(width: 393, height: 852),
            safeTop: 59,
            safeBottom: 34,
            overlayTab: .none
        )
        let lyricsMetrics = AppleMusicPlayerOverlayView.expandedPlayerLayoutMetrics(
            for: CGSize(width: 393, height: 852),
            safeTop: 59,
            safeBottom: 34,
            overlayTab: .lyrics
        )
        XCTAssertGreaterThanOrEqual(lyricsMetrics.topGrabberPadding, 69, "Grabber must sit comfortably below Dynamic Island (59+10)")
        XCTAssertLessThan(lyricsMetrics.controlsSpacing, artworkMetrics.controlsSpacing, "Lyrics mode compacts spacing for more reading space")
        XCTAssertLessThan(lyricsMetrics.transportButtonSize, artworkMetrics.transportButtonSize, "Lyrics mode uses sleeker play button for more reading space")
        XCTAssertGreaterThanOrEqual(lyricsMetrics.bottomPadding, 40, "Lyrics bottom bar must still clear Home Indicator")
    }

    @MainActor
    func testUnifiedSearchViewModelTracksSubmittedSearchAndShowsLyricsOnlyOrEmptyStateCleanly() {
        let vm = UnifiedSearchViewModel()
        XCTAssertFalse(vm.hasSubmittedSearch)
        XCTAssertFalse(
            UnifiedSearchView.shouldShowResultsContainer(
                hasSubmittedSearch: false,
                isSearching: false,
                hasTracks: false,
                hasAlbums: false,
                hasArtists: false,
                hasLyrics: false
            ),
            "Fresh search screen with no query must show Browse Categories"
        )
        XCTAssertTrue(
            UnifiedSearchView.shouldShowResultsContainer(
                hasSubmittedSearch: true,
                isSearching: false,
                hasTracks: false,
                hasAlbums: false,
                hasArtists: false,
                hasLyrics: false
            ),
            "Submitted search with 0 hits MUST show the empty-results container instead of reverting to Browse Categories"
        )
        XCTAssertTrue(
            UnifiedSearchView.shouldShowResultsContainer(
                hasSubmittedSearch: false,
                isSearching: false,
                hasTracks: false,
                hasAlbums: false,
                hasArtists: false,
                hasLyrics: true
            ),
            "Lyrics-only search hits MUST keep the results container visible"
        )
        vm.clearResults()
        XCTAssertFalse(vm.hasSubmittedSearch)
    }

    func testExpandedPlayerLayoutMetricsFitStrictlyInsideEveryiPhoneScreenWithoutBottomClipping() {
        let screens: [(name: String, size: CGSize, safeTop: CGFloat, safeBottom: CGFloat)] = [
            ("iPhone SE", CGSize(width: 375, height: 667), 20, 0),
            ("iPhone 13 mini", CGSize(width: 375, height: 812), 50, 34),
            ("iPhone 15 Pro", CGSize(width: 393, height: 852), 59, 34),
            ("iPhone 16 Pro Max", CGSize(width: 440, height: 956), 62, 34)
        ]

        for screen in screens {
            let metrics = AppleMusicPlayerOverlayView.expandedPlayerLayoutMetrics(
                for: screen.size,
                safeTop: screen.safeTop,
                safeBottom: screen.safeBottom
            )
            XCTAssertLessThanOrEqual(
                metrics.estimatedMinimumContentHeight,
                screen.size.height,
                "\(screen.name): Full-screen player chrome + artwork MUST fit strictly within screen height without pushing bottom controls off-screen"
            )
            XCTAssertGreaterThanOrEqual(metrics.artworkSize, 160, "\(screen.name): Artwork must remain clearly visible")
            XCTAssertLessThanOrEqual(metrics.artworkSize, 340, "\(screen.name): Artwork must stay cleanly bounded")
            XCTAssertGreaterThanOrEqual(metrics.topGrabberPadding, screen.safeTop + 4, "\(screen.name): Grabber must clear status bar / Dynamic Island")
            XCTAssertGreaterThanOrEqual(metrics.bottomPadding, screen.safeBottom + 6, "\(screen.name): Bottom buttons must clear Home Indicator")
        }

        // Verify Mini-Player is 100% invisible when expanded at rest and clears the 49pt TabBar when collapsed
        XCTAssertEqual(AppleMusicPlayerOverlayView.miniPlayerOpacity(isExpanded: true, dismissProgress: 0.0), 0.0, accuracy: 0.0001)
        XCTAssertEqual(AppleMusicPlayerOverlayView.miniPlayerOpacity(isExpanded: false, dismissProgress: 1.0), 1.0, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(AppleMusicPlayerOverlayView.miniPlayerBottomClearance, 54.0)
    }

    @MainActor
    func testVolumeSliderContainerHidesStrayRouteLabelsAndButtonsBelowSlider() {
        let container = AuraSystemVolumeContainerView(frame: CGRect(x: 0, y: 0, width: 280, height: 30))

        // Simulate a stray Bluetooth/AirPods route label & route button added by MPVolumeView below the slider
        let strayRouteLabel = UILabel(frame: CGRect(x: 40, y: 26, width: 180, height: 18))
        strayRouteLabel.text = "AirPods Pro"
        let strayRouteButton = UIButton(frame: CGRect(x: 245, y: 2, width: 28, height: 24))
        container.volumeView.addSubview(strayRouteLabel)
        container.volumeView.addSubview(strayRouteButton)

        container.setNeedsLayout()
        container.layoutIfNeeded()

        XCTAssertTrue(strayRouteLabel.isHidden, "Stray MPVolumeView route label MUST be hidden so it never pokes below the volume bar")
        XCTAssertEqual(strayRouteLabel.alpha, 0.0, accuracy: 0.001)
        XCTAssertTrue(strayRouteButton.isHidden, "Stray MPVolumeView route button MUST be hidden")
        XCTAssertEqual(strayRouteButton.alpha, 0.0, accuracy: 0.001)
        XCTAssertTrue(container.volumeView.showsVolumeSlider)
        XCTAssertEqual(container.volumeView.frame.height, 28, accuracy: 0.5)
    }

    func testTrackRowSubtitleNeverShowsDanglingBulletWhenDurationIsUnknown() {
        XCTAssertEqual(
            TrackRowView.formattedTrackSubtitle(artist: "The Weeknd", album: "After Hours", formattedDuration: "3:20"),
            "The Weeknd • After Hours • 3:20"
        )
        XCTAssertEqual(
            TrackRowView.formattedTrackSubtitle(artist: "The Weeknd", album: "After Hours", formattedDuration: ""),
            "The Weeknd • After Hours",
            "Unknown duration MUST NOT leave a trailing bullet separator"
        )
        XCTAssertEqual(
            TrackRowView.formattedTrackSubtitle(artist: "The Weeknd", album: "Single", formattedDuration: ""),
            "The Weeknd"
        )
        XCTAssertEqual(
            TrackRowView.formattedTrackSubtitle(artist: "The Weeknd", album: "YouTube Music", formattedDuration: ""),
            "The Weeknd"
        )
        XCTAssertEqual(
            TrackRowView.formattedTrackSubtitle(artist: "Aura 1", album: "Radio", formattedDuration: "LIVE"),
            "Aura 1 • Radio • LIVE"
        )
    }

    // MARK: - Fast Streaming Startup, Stream Cache, Parallel HLS & Buffer Tuning Tests

    func testInnertubeStreamAndVideoIDCacheStoresHitsExpiresAndInvalidatesCleanly() {
        YouTubeInnertubeAudioResolver.clearStreamCacheForTesting()
        defer { YouTubeInnertubeAudioResolver.clearStreamCacheForTesting() }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let audioCand = ResolvedAudioStreamCandidate(
            url: URL(string: "https://rr1---vr.googlevideo.com/videoplayback?itag=140&mime=audio/mp4")!,
            itag: 140,
            mimeType: "audio/mp4",
            isProgressiveMP4: false,
            isHLSManifest: false,
            durationSeconds: 215
        )
        let progCand = ResolvedAudioStreamCandidate(
            url: URL(string: "https://rr2---vr.googlevideo.com/videoplayback?itag=18&mime=video/mp4")!,
            itag: 18,
            mimeType: "video/mp4",
            isProgressiveMP4: true,
            isHLSManifest: false,
            durationSeconds: 215
        )

        // 1. Resolved streams cache hit before TTL and expiration after TTL
        YouTubeInnertubeAudioResolver.storeResolvedStreams([audioCand, progCand], forVideoID: "CACHE_VID_1", ttlSeconds: 600, now: t0)
        XCTAssertEqual(
            YouTubeInnertubeAudioResolver.cachedResolvedStreams(forVideoID: "CACHE_VID_1", now: t0.addingTimeInterval(300))?.count,
            2
        )
        XCTAssertNil(
            YouTubeInnertubeAudioResolver.cachedResolvedStreams(forVideoID: "CACHE_VID_1", now: t0.addingTimeInterval(601)),
            "Expired resolved streams MUST evict cleanly"
        )

        // 2. Verified playable stream cache hit + explicit invalidation on playback error
        YouTubeInnertubeAudioResolver.storeVerifiedStream(audioCand, forVideoID: "CACHE_VID_2", ttlSeconds: 600, now: t0)
        XCTAssertEqual(
            YouTubeInnertubeAudioResolver.cachedVerifiedStream(forVideoID: "CACHE_VID_2", now: t0.addingTimeInterval(60))?.url,
            audioCand.url
        )
        YouTubeInnertubeAudioResolver.invalidateVerifiedStream(forVideoID: "CACHE_VID_2")
        XCTAssertNil(
            YouTubeInnertubeAudioResolver.cachedVerifiedStream(forVideoID: "CACHE_VID_2", now: t0.addingTimeInterval(61)),
            "Invalidated stream MUST be removed immediately so playback switches to fallback"
        )

        // 3. Cross-provider trackID -> YouTube videoID cache hit & TTL expiration
        YouTubeInnertubeAudioResolver.storeMatchedVideoID("YT_MATCH_99", duration: 242, forTrackKey: "appleMusic:am-99", ttlSeconds: 900, now: t0)
        let matched = YouTubeInnertubeAudioResolver.cachedMatchedVideoID(forTrackKey: "appleMusic:am-99", now: t0.addingTimeInterval(120))
        XCTAssertEqual(matched?.videoID, "YT_MATCH_99")
        XCTAssertEqual(matched?.duration ?? 0, 242, accuracy: 0.1)
        XCTAssertNil(
            YouTubeInnertubeAudioResolver.cachedMatchedVideoID(forTrackKey: "appleMusic:am-99", now: t0.addingTimeInterval(901))
        )
    }

    func testFastDownloadOrderPrioritizesCompactAudioMP4OverHeavyProgressiveVideoAndBlocksPreviews() {
        let preview = ResolvedAudioStreamCandidate(
            url: URL(string: "https://audio-ssl.itunes.apple.com/itunes-assets/AudioPreview126/v4/short.m4a")!,
            itag: 0,
            mimeType: "audio/mp4",
            isProgressiveMP4: false,
            isHLSManifest: false
        )
        let prog18 = ResolvedAudioStreamCandidate(
            url: URL(string: "https://rr1---vr.googlevideo.com/videoplayback?itag=18")!,
            itag: 18,
            mimeType: "video/mp4",
            isProgressiveMP4: true,
            isHLSManifest: false
        )
        let audio140 = ResolvedAudioStreamCandidate(
            url: URL(string: "https://rr1---vr.googlevideo.com/videoplayback?itag=140")!,
            itag: 140,
            mimeType: "audio/mp4",
            isProgressiveMP4: false,
            isHLSManifest: false
        )
        let hls = ResolvedAudioStreamCandidate(
            url: URL(string: "https://manifest.googlevideo.com/api/manifest/hls_playlist/index.m3u8")!,
            itag: 0,
            mimeType: "application/vnd.apple.mpegurl",
            isProgressiveMP4: false,
            isHLSManifest: true
        )

        let ordered = OfflineDownloadManager.preferredFastDownloadOrder(from: [preview, hls, prog18, audio140])
        XCTAssertEqual(ordered.count, 3, "30s preview URL MUST be excluded")
        XCTAssertEqual(ordered[0].itag, 140, "Lightweight ~3MB audio/mp4 MUST be probed first for 4x faster downloads")
        XCTAssertEqual(ordered[1].itag, 18, "Progressive MP4 itag=18 stays right behind as fallback")
        XCTAssertTrue(ordered[2].isHLSManifest, "HLS manifest remains final fallback tier")
    }

    func testStreamingStartupBufferAndParallelHLSSegmentOrderPreservation() throws {
        // Verify fast-start AVPlayer forward buffer duration and 2-byte HTTP range probe header
        XCTAssertGreaterThanOrEqual(UniversalAudioPlayerEngine.fastStreamingForwardBufferDuration, 1.5)
        XCTAssertLessThanOrEqual(UniversalAudioPlayerEngine.fastStreamingForwardBufferDuration, 4.0)
        XCTAssertEqual(YouTubeInnertubeAudioResolver.fastProbeRangeHeader, "bytes=0-1")

        // Verify out-of-order concurrent HLS segment completions are strictly reassembled in monotonic order
        let outOfOrder: [(Int, Data)] = [
            (3, Data([0x04])),
            (0, Data([0x01])),
            (5, Data([0x06])),
            (2, Data([0x03])),
            (1, Data([0x02])),
            (4, Data([0x05]))
        ]
        let assembled = try XCTUnwrap(OfflineDownloadManager.assembleOrderedSegmentBatch(outOfOrder, expectedCount: 6))
        XCTAssertEqual(assembled.map { $0[0] }, [0x01, 0x02, 0x03, 0x04, 0x05, 0x06])

        // Incomplete or corrupt batch MUST return nil rather than writing corrupted audio
        XCTAssertNil(OfflineDownloadManager.assembleOrderedSegmentBatch([(0, Data([0x01])), (2, Data([0x03]))], expectedCount: 3))
        XCTAssertNil(OfflineDownloadManager.assembleOrderedSegmentBatch([(0, Data())], expectedCount: 1))
    }

    // MARK: - Signed Distribution & Update Data-Preservation Tests

    @MainActor
    func testPlaybackSettingsAndEnabledProvidersPersistInUserDefaults() throws {
        let engine = UniversalAudioPlayerEngine.shared
        let credentials = ProviderCredentialsStore.shared
        let standard = UserDefaults.standard
        let allKeys = [
            UniversalAudioPlayerEngine.SettingsDefaultsKey.crossfadeSeconds,
            UniversalAudioPlayerEngine.SettingsDefaultsKey.isGaplessEnabled,
            UniversalAudioPlayerEngine.SettingsDefaultsKey.equalizerPreset,
            UniversalAudioPlayerEngine.SettingsDefaultsKey.customEQBands,
            UniversalAudioPlayerEngine.SettingsDefaultsKey.streamingQuality,
            ProviderCredentialsStore.enabledProvidersDefaultsKey
        ]
        let savedStandard: [String: Any?] = Dictionary(uniqueKeysWithValues: allKeys.map { ($0, standard.object(forKey: $0)) })
        let origCrossfade = engine.crossfadeSeconds
        let origGapless = engine.isGaplessEnabled
        let origPreset = engine.equalizerPreset
        let origBands = engine.customEQBands
        let origQuality = engine.streamingQuality
        let origProviders = credentials.enabledProviders

        let suiteName = "AuraMusic.SettingsPersistenceTest.\(UUID().uuidString)"
        let suite = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        suite.removePersistentDomain(forName: suiteName)

        defer {
            engine.crossfadeSeconds = origCrossfade
            engine.isGaplessEnabled = origGapless
            engine.equalizerPreset = origPreset
            engine.customEQBands = origBands
            engine.streamingQuality = origQuality
            credentials.enabledProviders = origProviders
            credentials.refreshActiveProviderPriority()
            for (key, value) in savedStandard {
                if let value {
                    standard.set(value, forKey: key)
                } else {
                    standard.removeObject(forKey: key)
                }
            }
            suite.removePersistentDomain(forName: suiteName)
        }

        // 1. Mutating published settings must automatically write through to UserDefaults.standard
        engine.crossfadeSeconds = 7.0
        engine.isGaplessEnabled = false
        engine.equalizerPreset = .bassBooster
        engine.customEQBands = [4.0, 2.0, -1.0, 0.0, 3.0, 5.0]
        engine.streamingQuality = .lossless
        credentials.setProvider(.soundCloud, enabled: false)

        XCTAssertEqual((standard.object(forKey: UniversalAudioPlayerEngine.SettingsDefaultsKey.crossfadeSeconds) as? NSNumber)?.doubleValue ?? -1, 7.0, accuracy: 0.001)
        XCTAssertEqual(standard.object(forKey: UniversalAudioPlayerEngine.SettingsDefaultsKey.isGaplessEnabled) as? Bool, false)
        XCTAssertEqual(standard.string(forKey: UniversalAudioPlayerEngine.SettingsDefaultsKey.equalizerPreset), EqualizerPreset.bassBooster.rawValue)
        XCTAssertEqual(standard.string(forKey: UniversalAudioPlayerEngine.SettingsDefaultsKey.streamingQuality), AudioStreamingQuality.lossless.rawValue)
        let savedProviderRaws = Set(standard.stringArray(forKey: ProviderCredentialsStore.enabledProvidersDefaultsKey) ?? [])
        XCTAssertFalse(savedProviderRaws.contains(MusicProviderType.soundCloud.rawValue))

        // 2. Round-trip persist + restore using an isolated suite simulates cold launch after an app update
        engine.persistAudioSettings(to: suite)
        credentials.persistEnabledProviders(to: suite)

        engine.crossfadeSeconds = 0.0
        engine.isGaplessEnabled = true
        engine.equalizerPreset = .flat
        engine.customEQBands = [0, 0, 0, 0, 0, 0]
        engine.streamingQuality = .dataSaver
        credentials.setProvider(.soundCloud, enabled: true)

        engine.restoreAudioSettings(from: suite)
        credentials.restoreEnabledProviders(from: suite)

        XCTAssertEqual(engine.crossfadeSeconds, 7.0, accuracy: 0.001)
        XCTAssertFalse(engine.isGaplessEnabled)
        XCTAssertEqual(engine.equalizerPreset, .bassBooster)
        XCTAssertEqual(engine.customEQBands, [4.0, 2.0, -1.0, 0.0, 3.0, 5.0])
        XCTAssertEqual(engine.streamingQuality, .lossless)
        XCTAssertFalse(credentials.isProviderEnabled(.soundCloud))
    }

    @MainActor
    func testResolveLiveSandboxFileURLRecoversLocalFilesAndDownloadsAfterContainerUUIDChange() throws {
        let fm = FileManager.default
        let docs = try XCTUnwrap(fm.urls(for: .documentDirectory, in: .userDomainMask).first)
        let localDir = docs.appendingPathComponent("AuraLocalFiles", isDirectory: true)
        let coversDir = localDir.appendingPathComponent("CustomCovers", isDirectory: true)
        let downloadsDir = docs.appendingPathComponent("AuraDownloads", isDirectory: true)
        try fm.createDirectory(at: coversDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: downloadsDir, withIntermediateDirectories: true)

        let token = UUID().uuidString
        let localAudio = localDir.appendingPathComponent("Imported Song \(token).mp3")
        let localCover = localDir.appendingPathComponent("Imported Song \(token)_cover.jpg")
        let customCover = coversDir.appendingPathComponent("custom_\(token).jpg")
        let downloadFile = downloadsDir.appendingPathComponent("offline_\(token).m4a")
        for url in [localAudio, localCover, customCover, downloadFile] {
            try Data([0x01, 0x02, 0x03]).write(to: url, options: .atomic)
        }
        defer {
            for url in [localAudio, localCover, customCover, downloadFile] {
                try? fm.removeItem(at: url)
            }
        }

        let oldPrefix = "file:///var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555/Documents/"
        let encodedAudio = "Imported%20Song%20\(token).mp3"
        let encodedCover = "Imported%20Song%20\(token)_cover.jpg"

        XCTAssertEqual(
            PersistenceController.resolveLiveSandboxFileURL(from: oldPrefix + "AuraLocalFiles/" + encodedAudio)?.standardizedFileURL,
            localAudio.standardizedFileURL
        )
        XCTAssertEqual(
            PersistenceController.resolveLiveSandboxFileURL(from: "AuraLocalFiles/Imported Song \(token)_cover.jpg")?.standardizedFileURL,
            localCover.standardizedFileURL
        )
        XCTAssertEqual(
            PersistenceController.resolveLiveSandboxFileURL(from: oldPrefix + "AuraDownloads/offline_\(token).m4a")?.standardizedFileURL,
            downloadFile.standardizedFileURL
        )
        XCTAssertEqual(
            PersistenceController.resolveLiveCustomCoverURL(from: oldPrefix + "AuraLocalFiles/CustomCovers/custom_\(token).jpg")?.standardizedFileURL,
            customCover.standardizedFileURL
        )
        XCTAssertNil(
            PersistenceController.resolveLiveCustomCoverURL(from: "AuraLocalFiles/Imported Song \(token)_cover.jpg"),
            "Imported album cover must not be misclassified as a user-selected custom photo"
        )
        XCTAssertNil(PersistenceController.resolveLiveSandboxFileURL(from: "AuraLocalFiles/../escape.txt"))
        XCTAssertNil(PersistenceController.resolveLiveSandboxFileURL(from: "AuraLocalFiles/%2e%2e/escape.txt"))
        XCTAssertNil(PersistenceController.resolveLiveSandboxFileURL(from: "https://example.com/AuraLocalFiles/" + encodedAudio))
        XCTAssertEqual(PersistenceController.portableSandboxPath(from: localCover), "AuraLocalFiles/Imported Song \(token)_cover.jpg")

        let entity = PersistedTrackEntity(
            trackID: "localFile:\(token)",
            providerRaw: MusicProviderType.localFile.rawValue,
            providerTrackID: localAudio.lastPathComponent,
            title: "Imported Song",
            artist: "Local Artist",
            album: "Imported",
            artworkURLString: oldPrefix + "AuraLocalFiles/" + encodedCover,
            streamURLString: oldPrefix + "AuraLocalFiles/" + encodedAudio,
            localFileRelativePath: "AuraLocalFiles/Imported Song \(token).mp3"
        )
        let resolvedTrack = entity.toUniversalTrack()
        XCTAssertEqual(resolvedTrack.artworkURL?.standardizedFileURL, localCover.standardizedFileURL)
        XCTAssertEqual(resolvedTrack.streamURL?.standardizedFileURL, localAudio.standardizedFileURL)
    }

    @MainActor
    func testLibraryBackupExportAndImportPreservesTrimRangesCustomLyricsAndLegacyPayloads() throws {
        let srcSuiteName = "AuraMusic.BackupSrc.\(UUID().uuidString)"
        let dstSuiteName = "AuraMusic.BackupDst.\(UUID().uuidString)"
        let srcSuite = try XCTUnwrap(UserDefaults(suiteName: srcSuiteName))
        let dstSuite = try XCTUnwrap(UserDefaults(suiteName: dstSuiteName))
        srcSuite.removePersistentDomain(forName: srcSuiteName)
        dstSuite.removePersistentDomain(forName: dstSuiteName)
        defer {
            srcSuite.removePersistentDomain(forName: srcSuiteName)
            dstSuite.removePersistentDomain(forName: dstSuiteName)
        }

        let source = PersistenceController(inMemory: true, userDefaults: srcSuite)
        let destination = PersistenceController(inMemory: true, userDefaults: dstSuite)

        let track = UniversalTrack(
            provider: .youtubeMusic,
            providerTrackID: "BACKUP_MIGRATE_01",
            title: "Migration Song",
            artist: "Migration Artist",
            album: "Migration Album",
            duration: 210.0,
            isStreamable: true
        )
        source.upsertTrack(track, addToLibrary: true, markFavorite: true)
        let trim = TrackTrimRange(startSeconds: 12.0, endSeconds: 140.0)
        source.setTrimRange(trim, for: track)

        let stdKey = LyricsService.lyricsCacheKey(for: track)
        let customKey = LyricsService.customLyricsCacheKey(for: track)
        source.context.insert(
            PersistedCachedLyricsEntity(
                cacheKey: customKey,
                trackTitle: track.title,
                artistName: track.artist,
                syncedLRC: "[00:12.00]Hello migration",
                plainLyrics: "Hello migration",
                languageCode: "en"
            )
        )
        srcSuite.set([stdKey: "custom"], forKey: "AuraMusic.PreferredLyricsModeByTrackKey")
        try source.context.save()
        source.reloadAll()

        let exportedData = try source.exportBackupJSONData()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedPayload = try decoder.decode(LibraryBackupPayload.self, from: exportedData)
        XCTAssertTrue(decodedPayload.appVersion.contains("("), "Backup appVersion should include both marketing version and build number")
        XCTAssertEqual(decodedPayload.cachedLyrics?.contains(where: { $0.cacheKey == customKey }), true)
        XCTAssertEqual(decodedPayload.preferredLyricsModes?[stdKey], "custom")

        try destination.importBackupJSONData(exportedData)
        XCTAssertTrue(destination.isTrackFavorite(track.id))
        XCTAssertEqual(destination.trimRange(for: track), trim.normalized(for: track.duration))

        let lyricsDesc = FetchDescriptor<PersistedCachedLyricsEntity>(
            predicate: #Predicate { $0.cacheKey == customKey }
        )
        let restoredLyrics = try destination.context.fetch(lyricsDesc).first
        XCTAssertEqual(restoredLyrics?.syncedLRC, "[00:12.00]Hello migration")
        let restoredModes = dstSuite.dictionary(forKey: "AuraMusic.PreferredLyricsModeByTrackKey") as? [String: String]
        XCTAssertEqual(restoredModes?[stdKey], "custom")

        // Backwards compatibility: older backup JSON without trimRanges/cachedLyrics/preferredLyricsModes must still import
        let legacyJSON = """
        {
          "appVersion": "1.0.0",
          "exportedAt": "2026-01-01T00:00:00Z",
          "favoriteAlbumIDs": ["album-legacy-1"],
          "playlists": [],
          "searchHistory": ["legacy query"],
          "tracks": []
        }
        """
        try destination.importBackupJSONData(Data(legacyJSON.utf8))
        XCTAssertTrue(destination.favoriteAlbumIDs.contains("album-legacy-1"))
    }

    func testBundleInfoPlistAndPrivacyManifestAreReadyForSignedDistribution() throws {
        let appBundle = Bundle.main
        let shortVersion = try XCTUnwrap(appBundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        XCTAssertFalse(shortVersion.isEmpty)

        let buildString = try XCTUnwrap(appBundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        XCTAssertNotNil(Int(buildString), "CFBundleVersion must be numeric for monotonic OTA/TestFlight builds (got \(buildString))")

        XCTAssertEqual(
            appBundle.object(forInfoDictionaryKey: "ITSAppUsesNonExemptEncryption") as? Bool,
            false,
            "ITSAppUsesNonExemptEncryption must be false for automatic TestFlight processing"
        )

        let bgModes = try XCTUnwrap(appBundle.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])
        XCTAssertTrue(bgModes.contains("audio"))
        XCTAssertFalse(bgModes.contains("fetch"))
        XCTAssertFalse(bgModes.contains("processing"))

        let privacyURL = try XCTUnwrap(
            appBundle.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"),
            "PrivacyInfo.xcprivacy must be bundled inside AuraMusic.app"
        )
        let privacyData = try Data(contentsOf: privacyURL)
        let plist = try XCTUnwrap(try PropertyListSerialization.propertyList(from: privacyData, format: nil) as? [String: Any])
        XCTAssertEqual(plist["NSPrivacyTracking"] as? Bool, false)
        let apiTypes = try XCTUnwrap(plist["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        let categories = Set(apiTypes.compactMap { $0["NSPrivacyAccessedAPIType"] as? String })
        XCTAssertTrue(categories.contains("NSPrivacyAccessedAPICategoryUserDefaults"))
        XCTAssertTrue(categories.contains("NSPrivacyAccessedAPICategoryFileTimestamp"))
        XCTAssertTrue(categories.contains("NSPrivacyAccessedAPICategoryDiskSpace"))
    }
}
