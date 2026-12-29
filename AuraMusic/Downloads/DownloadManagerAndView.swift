import AVFoundation
import Foundation
import SwiftUI
import UIKit
import WebKit

public struct DownloadTaskItem: Identifiable, Sendable {
    public enum State: String, Sendable {
        case queued = "Queued"
        case downloading = "Downloading"
        case paused = "Paused"
        case completed = "Downloaded"
        case failed = "Failed"
    }

    public let id: String
    public let track: UniversalTrack
    public var state: State
    public var progress: Double
    public var localRelativePath: String?
    public var fileSizeBytes: Int64
    public var hasOfflineLyrics: Bool
    public var syncedLyricsFingerprint: String?
    public var needsLyricsSync: Bool
    public var errorMessage: String?

    public init(
        id: String,
        track: UniversalTrack,
        state: State,
        progress: Double,
        localRelativePath: String? = nil,
        fileSizeBytes: Int64 = 0,
        hasOfflineLyrics: Bool = false,
        syncedLyricsFingerprint: String? = nil,
        needsLyricsSync: Bool = false,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.track = track
        self.state = state
        self.progress = progress
        self.localRelativePath = localRelativePath
        self.fileSizeBytes = fileSizeBytes
        self.hasOfflineLyrics = hasOfflineLyrics
        self.syncedLyricsFingerprint = syncedLyricsFingerprint
        self.needsLyricsSync = needsLyricsSync
        self.errorMessage = errorMessage
    }
}

public struct ExtractedYouTubeAudioResult: Sendable {
    public let candidateURLs: [URL]
    public let cookieHeader: String?
}

public struct ResolvedAudioStreamCandidate: Equatable, Sendable {
    public let url: URL
    public let itag: Int
    public let mimeType: String
    public let isProgressiveMP4: Bool
    public let isHLSManifest: Bool
    public let durationSeconds: TimeInterval
    public let headers: [String: String]

    public init(
        url: URL,
        itag: Int = 0,
        mimeType: String = "audio/mp4",
        isProgressiveMP4: Bool = false,
        isHLSManifest: Bool = false,
        durationSeconds: TimeInterval = 0,
        headers: [String: String] = [:]
    ) {
        self.url = url
        self.itag = itag
        self.mimeType = mimeType
        self.isProgressiveMP4 = isProgressiveMP4
        self.isHLSManifest = isHLSManifest
        self.durationSeconds = durationSeconds
        self.headers = headers
    }
}

// MARK: - Direct Fast Full-Length YouTube Innertube Audio Stream Resolver (Zero WebKit Overhead!)

public enum YouTubeInnertubeAudioResolver {
    public static let androidClientVersion = "20.10.38"
    public static let androidUserAgent = "com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip"
    public static let iosClientVersion = "20.10.4"
    public static let iosUserAgent = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3 like Mac OS X)"
    public static let androidVRClientVersion = "1.61.48"
    public static let androidVRUserAgent = "com.google.android.apps.youtube.vr.oculus/1.61.48 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
    public static let tvEmbeddedClientVersion = "2.0"
    public static let tvEmbeddedUserAgent = "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version"
    public static let fastProbeRangeHeader = "bytes=0-1"
    public static let fastFirstProbeGraceNanoseconds: UInt64 = 300_000_000

    private static let fastNetworkSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 4.0
        config.timeoutIntervalForResource = 12.0
        return URLSession(configuration: config)
    }()

    private final class StreamResolutionCacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var resolvedByVideoID: [String: (streams: [ResolvedAudioStreamCandidate], expiresAt: Date)] = [:]
        private var verifiedByVideoID: [String: (candidate: ResolvedAudioStreamCandidate, expiresAt: Date)] = [:]
        private var matchedVideoIDByTrackKey: [String: (videoID: String, duration: TimeInterval, expiresAt: Date)] = [:]

        func cachedResolvedStreams(forVideoID videoID: String, now: Date) -> [ResolvedAudioStreamCandidate]? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = resolvedByVideoID[videoID] else { return nil }
            if entry.expiresAt <= now {
                resolvedByVideoID.removeValue(forKey: videoID)
                return nil
            }
            return entry.streams
        }

        func storeResolvedStreams(_ streams: [ResolvedAudioStreamCandidate], forVideoID videoID: String, ttlSeconds: TimeInterval, now: Date) {
            guard !videoID.isEmpty, !streams.isEmpty else { return }
            lock.lock()
            defer { lock.unlock() }
            if resolvedByVideoID.count >= 80 {
                resolvedByVideoID = resolvedByVideoID.filter { $0.value.expiresAt > now }
                if resolvedByVideoID.count >= 80, let oldest = resolvedByVideoID.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                    resolvedByVideoID.removeValue(forKey: oldest)
                }
            }
            resolvedByVideoID[videoID] = (streams, now.addingTimeInterval(ttlSeconds))
        }

        func invalidateResolvedStreams(forVideoID videoID: String) {
            lock.lock()
            resolvedByVideoID.removeValue(forKey: videoID)
            verifiedByVideoID.removeValue(forKey: videoID)
            lock.unlock()
        }

        func cachedVerifiedStream(forVideoID videoID: String, now: Date) -> ResolvedAudioStreamCandidate? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = verifiedByVideoID[videoID] else { return nil }
            if entry.expiresAt <= now {
                verifiedByVideoID.removeValue(forKey: videoID)
                return nil
            }
            return entry.candidate
        }

        func storeVerifiedStream(_ candidate: ResolvedAudioStreamCandidate, forVideoID videoID: String, ttlSeconds: TimeInterval, now: Date) {
            guard !videoID.isEmpty else { return }
            lock.lock()
            defer { lock.unlock() }
            if verifiedByVideoID.count >= 80 {
                verifiedByVideoID = verifiedByVideoID.filter { $0.value.expiresAt > now }
                if verifiedByVideoID.count >= 80, let oldest = verifiedByVideoID.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                    verifiedByVideoID.removeValue(forKey: oldest)
                }
            }
            verifiedByVideoID[videoID] = (candidate, now.addingTimeInterval(ttlSeconds))
        }

        func invalidateVerifiedStream(forVideoID videoID: String) {
            lock.lock()
            verifiedByVideoID.removeValue(forKey: videoID)
            lock.unlock()
        }

        func cachedMatchedVideoID(forTrackKey key: String, now: Date) -> (videoID: String, duration: TimeInterval)? {
            lock.lock()
            defer { lock.unlock() }
            guard let entry = matchedVideoIDByTrackKey[key] else { return nil }
            if entry.expiresAt <= now {
                matchedVideoIDByTrackKey.removeValue(forKey: key)
                return nil
            }
            return (entry.videoID, entry.duration)
        }

        func storeMatchedVideoID(_ videoID: String, duration: TimeInterval, forTrackKey key: String, ttlSeconds: TimeInterval, now: Date) {
            guard !videoID.isEmpty, !key.isEmpty else { return }
            lock.lock()
            defer { lock.unlock() }
            if matchedVideoIDByTrackKey.count >= 120 {
                matchedVideoIDByTrackKey = matchedVideoIDByTrackKey.filter { $0.value.expiresAt > now }
                if matchedVideoIDByTrackKey.count >= 120, let oldest = matchedVideoIDByTrackKey.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                    matchedVideoIDByTrackKey.removeValue(forKey: oldest)
                }
            }
            matchedVideoIDByTrackKey[key] = (videoID, duration, now.addingTimeInterval(ttlSeconds))
        }

        func clearAll() {
            lock.lock()
            resolvedByVideoID.removeAll()
            verifiedByVideoID.removeAll()
            matchedVideoIDByTrackKey.removeAll()
            lock.unlock()
        }
    }

    private static let cacheBox = StreamResolutionCacheBox()

    public static func cachedResolvedStreams(forVideoID videoID: String, now: Date = Date()) -> [ResolvedAudioStreamCandidate]? {
        cacheBox.cachedResolvedStreams(forVideoID: videoID, now: now)
    }

    public static func storeResolvedStreams(
        _ streams: [ResolvedAudioStreamCandidate],
        forVideoID videoID: String,
        ttlSeconds: TimeInterval = 20 * 60,
        now: Date = Date()
    ) {
        cacheBox.storeResolvedStreams(streams, forVideoID: videoID, ttlSeconds: ttlSeconds, now: now)
    }

    public static func invalidateCachedStreams(forVideoID videoID: String) {
        cacheBox.invalidateResolvedStreams(forVideoID: videoID)
    }

    public static func cachedVerifiedStream(forVideoID videoID: String, now: Date = Date()) -> ResolvedAudioStreamCandidate? {
        cacheBox.cachedVerifiedStream(forVideoID: videoID, now: now)
    }

    public static func storeVerifiedStream(
        _ candidate: ResolvedAudioStreamCandidate,
        forVideoID videoID: String,
        ttlSeconds: TimeInterval = 20 * 60,
        now: Date = Date()
    ) {
        cacheBox.storeVerifiedStream(candidate, forVideoID: videoID, ttlSeconds: ttlSeconds, now: now)
    }

    public static func invalidateVerifiedStream(forVideoID videoID: String) {
        cacheBox.invalidateVerifiedStream(forVideoID: videoID)
    }

    public static func cachedMatchedVideoID(forTrackKey key: String, now: Date = Date()) -> (videoID: String, duration: TimeInterval)? {
        cacheBox.cachedMatchedVideoID(forTrackKey: key, now: now)
    }

    public static func storeMatchedVideoID(
        _ videoID: String,
        duration: TimeInterval,
        forTrackKey key: String,
        ttlSeconds: TimeInterval = 30 * 60,
        now: Date = Date()
    ) {
        cacheBox.storeMatchedVideoID(videoID, duration: duration, forTrackKey: key, ttlSeconds: ttlSeconds, now: now)
    }

    public static func clearStreamCacheForTesting() {
        cacheBox.clearAll()
    }

    private struct InnertubeClientProfile: Sendable {
        let clientName: String
        let clientNameHeaderID: String
        let clientVersion: String
        let userAgent: String
        let androidSdkVersion: Int?
        let deviceMake: String?
        let deviceModel: String?
        let osName: String?
        let osVersion: String?
        let origin: String?
        let embedURL: String?

        func makeClientContext() -> [String: Any] {
            var ctx: [String: Any] = [
                "clientName": clientName,
                "clientVersion": clientVersion,
                "hl": "en",
                "gl": "US"
            ]
            if let androidSdkVersion { ctx["androidSdkVersion"] = androidSdkVersion }
            if let deviceMake { ctx["deviceMake"] = deviceMake }
            if let deviceModel { ctx["deviceModel"] = deviceModel }
            if let osName { ctx["osName"] = osName }
            if let osVersion { ctx["osVersion"] = osVersion }
            return ctx
        }

        func makePayload(videoID: String) -> [String: Any] {
            var context: [String: Any] = ["client": makeClientContext()]
            if let embedURL {
                context["thirdParty"] = ["embedUrl": embedURL]
            }
            return [
                "videoId": videoID,
                "contentCheckOk": true,
                "racyCheckOk": true,
                "context": context
            ]
        }

        func makeRequestHeaders() -> [String: String] {
            var headers: [String: String] = [
                "Content-Type": "application/json",
                "User-Agent": userAgent,
                "X-YouTube-Client-Name": clientNameHeaderID,
                "X-YouTube-Client-Version": clientVersion
            ]
            if let origin {
                headers["Origin"] = origin
            }
            return headers
        }

        func makeStreamHeaders() -> [String: String] {
            var headers: [String: String] = [
                "User-Agent": userAgent,
                "Accept": "*/*"
            ]
            if let origin {
                headers["Origin"] = origin
                headers["Referer"] = "\(origin)/"
            }
            return headers
        }
    }

    private static var clientProfiles: [InnertubeClientProfile] {
        [
            // 1. ANDROID_VR client: un-gated direct HTTP-200 progressive MP4 & adaptive audio/mp4 (no PO-token 403!)
            InnertubeClientProfile(
                clientName: "ANDROID_VR",
                clientNameHeaderID: "28",
                clientVersion: androidVRClientVersion,
                userAgent: androidVRUserAgent,
                androidSdkVersion: 32,
                deviceMake: "Oculus",
                deviceModel: "Quest 3",
                osName: "Android",
                osVersion: "12L",
                origin: nil,
                embedURL: nil
            ),
            // 2. IOS client: native Apple HLS (.m3u8) + direct audio/mp4 signed specifically for AVPlayer!
            InnertubeClientProfile(
                clientName: "IOS",
                clientNameHeaderID: "5",
                clientVersion: iosClientVersion,
                userAgent: iosUserAgent,
                androidSdkVersion: nil,
                deviceMake: "Apple",
                deviceModel: "iPhone16,2",
                osName: "iPhone",
                osVersion: "18.3.0.22D63",
                origin: nil,
                embedURL: nil
            ),
            // 3. ANDROID client: fast progressive itag=18 + adaptive audio/mp4 (itag=140)
            InnertubeClientProfile(
                clientName: "ANDROID",
                clientNameHeaderID: "3",
                clientVersion: androidClientVersion,
                userAgent: androidUserAgent,
                androidSdkVersion: 34,
                deviceMake: nil,
                deviceModel: nil,
                osName: "Android",
                osVersion: "14",
                origin: nil,
                embedURL: nil
            ),
            // 4. TVHTML5_SIMPLY_EMBEDDED_PLAYER: un-gated fallback for music-label / age-gated tracks
            InnertubeClientProfile(
                clientName: "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                clientNameHeaderID: "85",
                clientVersion: tvEmbeddedClientVersion,
                userAgent: tvEmbeddedUserAgent,
                androidSdkVersion: nil,
                deviceMake: nil,
                deviceModel: nil,
                osName: nil,
                osVersion: nil,
                origin: "https://www.youtube.com",
                embedURL: "https://www.youtube.com/"
            )
        ]
    }

    /// Exposes the exact Innertube HTTP request headers used for each YouTube client profile.
    public static func innertubeClientHeaders(for clientName: String) -> [String: String] {
        guard let profile = clientProfiles.first(where: { $0.clientName.caseInsensitiveCompare(clientName) == .orderedSame }) else {
            return [:]
        }
        return profile.makeRequestHeaders()
    }

    /// Merges candidate batches from multiple YouTube Innertube clients in priority order without losing fallback clients.
    /// Keeps download-optimal order: compact progressive `itag=18` first -> other progressive MP4 -> pure `audio/mp4` -> Apple HLS `.m3u8`.
    public static func mergeClientCandidateBatches(_ batches: [[ResolvedAudioStreamCandidate]]) -> [ResolvedAudioStreamCandidate] {
        var progressive18: [ResolvedAudioStreamCandidate] = []
        var otherProgressive: [ResolvedAudioStreamCandidate] = []
        var adaptiveAudio: [ResolvedAudioStreamCandidate] = []
        var hlsManifests: [ResolvedAudioStreamCandidate] = []
        var seenURLs = Set<URL>()

        for batch in batches {
            for candidate in batch {
                guard !seenURLs.contains(candidate.url) else { continue }
                seenURLs.insert(candidate.url)
                if candidate.isHLSManifest {
                    hlsManifests.append(candidate)
                } else if candidate.isProgressiveMP4 {
                    if candidate.itag == 18 {
                        progressive18.append(candidate)
                    } else {
                        otherProgressive.append(candidate)
                    }
                } else {
                    adaptiveAudio.append(candidate)
                }
            }
        }
        return progressive18 + otherProgressive + adaptiveAudio + hlsManifests
    }

    public static func resolvePlayableStreams(
        videoID: String,
        timeoutSeconds: TimeInterval = 10.0,
        fastFirst: Bool = false
    ) async -> [ResolvedAudioStreamCandidate] {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let safeVideoID = String(videoID.unicodeScalars.filter { allowed.contains($0) }.prefix(24))
        guard !safeVideoID.isEmpty,
              let endpoint = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            return []
        }

        // Instant 0ms RAM cache hit for recently played, pre-warmed, or downloaded tracks!
        if let cached = cachedResolvedStreams(forVideoID: safeVideoID), !cached.isEmpty {
            return cached
        }

        let profiles = clientProfiles
        let perClientTimeout = fastFirst
            ? max(2.2, min(timeoutSeconds, 3.2))
            : max(3.0, min(timeoutSeconds, 4.5))

        // Query all Innertube client profiles concurrently (~200-350ms wall-clock).
        // In `fastFirst` mode (live streaming startup & pre-warming), finish immediately as soon as a priority
        // pure-audio client responds OR 350ms after the first valid client responds, cancelling stalled peers!
        let orderedBatches: [[ResolvedAudioStreamCandidate]] = await withTaskGroup(
            of: (Int, [ResolvedAudioStreamCandidate]).self
        ) { group in
            for (index, profile) in profiles.enumerated() {
                group.addTask {
                    let batch = await fetchStreams(
                        videoID: safeVideoID,
                        endpoint: endpoint,
                        profile: profile,
                        timeoutSeconds: perClientTimeout
                    )
                    return (index, batch)
                }
            }

            var resultsByIndex = Array(repeating: [ResolvedAudioStreamCandidate](), count: profiles.count)
            var nonEmptyClientCount = 0
            var graceTimerStarted = false

            for await (idx, batch) in group {
                if idx == -1 {
                    // Grace window after first valid client expired — stop waiting on slow/stalled clients!
                    if nonEmptyClientCount > 0 {
                        group.cancelAll()
                        break
                    }
                    continue
                }

                resultsByIndex[idx] = batch
                if !batch.isEmpty {
                    nonEmptyClientCount += 1
                    if fastFirst {
                        let hasPriorityPureAudio = (idx <= 1) && batch.contains { !$0.isProgressiveMP4 && !$0.isHLSManifest && $0.mimeType.contains("audio/mp4") }
                        if hasPriorityPureAudio || nonEmptyClientCount >= 2 {
                            group.cancelAll()
                            break
                        }
                        if !graceTimerStarted {
                            graceTimerStarted = true
                            group.addTask {
                                try? await Task.sleep(nanoseconds: 350_000_000)
                                return (-1, [])
                            }
                        }
                    }
                }
            }
            return resultsByIndex
        }

        let merged = mergeClientCandidateBatches(orderedBatches)
        if !merged.isEmpty {
            storeResolvedStreams(merged, forVideoID: safeVideoID)
        }
        return merged
    }

    /// Probes top stream candidates concurrently with a lightweight 2-byte HTTP Range check (`Range: bytes=0-1`)
    /// so PO-token 403 failures resolve in ~80ms in parallel instead of a 5-12 second sequential `AVURLAsset.load` loop!
    /// Returns the highest-priority HTTP 200/206 reachable candidate first, followed by backup candidates.
    public static func probeWorkingCandidates(
        _ candidates: [ResolvedAudioStreamCandidate],
        maxConcurrent: Int = 4,
        timeoutSeconds: TimeInterval = 2.6
    ) async -> [ResolvedAudioStreamCandidate] {
        let nonPreview = candidates.filter { !OfflineDownloadManager.isPreviewOnlyURL($0.url) }
        guard !nonPreview.isEmpty else { return [] }

        let probeCount = min(max(1, maxConcurrent), nonPreview.count)
        let toProbe = Array(nonPreview.prefix(probeCount))
        let unprobedTail = Array(nonPreview.dropFirst(probeCount))

        let (winnerIdx, statusMap): (Int?, [Int: Bool]) = await withTaskGroup(of: (Int, Bool).self) { group in
            for (idx, cand) in toProbe.enumerated() {
                group.addTask {
                    let ok = await fastProbeSingleCandidate(cand, timeoutSeconds: timeoutSeconds)
                    return (idx, ok)
                }
            }

            var statuses: [Int: Bool] = [:]
            var resolvedWinner: Int? = nil
            var graceTimerStarted = false

            for await (idx, ok) in group {
                if idx == -1 {
                    // Grace window expired after at least one backup candidate succeeded — pick best working immediately!
                    if let firstWorking = (0..<toProbe.count).first(where: { statuses[$0] == true }) {
                        resolvedWinner = firstWorking
                        group.cancelAll()
                        break
                    }
                    continue
                }

                statuses[idx] = ok
                // Pick the lowest-index candidate proven reachable once all higher-priority indices have resolved
                var scan = 0
                while scan < toProbe.count {
                    guard let st = statuses[scan] else { break }
                    if st {
                        resolvedWinner = scan
                        break
                    }
                    scan += 1
                }
                if resolvedWinner != nil {
                    group.cancelAll()
                    break
                }
                if ok && !graceTimerStarted {
                    graceTimerStarted = true
                    group.addTask {
                        try? await Task.sleep(nanoseconds: fastFirstProbeGraceNanoseconds)
                        return (-1, false)
                    }
                }
            }
            return (resolvedWinner, statuses)
        }

        if let winnerIdx {
            var ordered: [ResolvedAudioStreamCandidate] = [toProbe[winnerIdx]]
            for (idx, cand) in toProbe.enumerated() where idx != winnerIdx {
                // Exclude candidates already proven dead (HTTP 403/404); keep untested backups behind the winner
                if statusMap[idx] != false {
                    ordered.append(cand)
                }
            }
            return ordered + unprobedTail
        }

        // All top probed candidates failed (e.g. 403) — return any remaining unprobed tail candidates if present
        return unprobedTail
    }

    private static func fastProbeSingleCandidate(
        _ candidate: ResolvedAudioStreamCandidate,
        timeoutSeconds: TimeInterval
    ) async -> Bool {
        var req = URLRequest(url: candidate.url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeoutSeconds
        req.cachePolicy = .reloadIgnoringLocalCacheData
        for (k, v) in candidate.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        if !candidate.isHLSManifest {
            req.setValue(fastProbeRangeHeader, forHTTPHeaderField: "Range")
        }

        do {
            let (data, response) = try await fastNetworkSession.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  !data.isEmpty else {
                return false
            }
            let mime = (http.mimeType ?? "").lowercased()
            if candidate.isHLSManifest {
                if let text = String(data: data.prefix(256), encoding: .utf8), text.contains("#EXTM3U") {
                    return true
                }
                return mime.contains("mpegurl")
            }
            if mime.contains("text/html") || mime.contains("application/json") || mime.contains("text/plain") {
                return false
            }
            return true
        } catch {
            return false
        }
    }

    private static func fetchStreams(
        videoID: String,
        endpoint: URL,
        profile: InnertubeClientProfile,
        timeoutSeconds: TimeInterval
    ) async -> [ResolvedAudioStreamCandidate] {
        let payload = profile.makePayload(videoID: videoID)

        guard let bodyData = try? JSONSerialization.data(withJSONObject: payload) else {
            return []
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.timeoutInterval = timeoutSeconds
        for (key, value) in profile.makeRequestHeaders() {
            request.setValue(value, forHTTPHeaderField: key)
        }

        do {
            let (data, response) = try await fastNetworkSession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return []
            }
            return parsePlayerResponseJSON(data, headers: profile.makeStreamHeaders())
        } catch {
            return []
        }
    }

    /// Orders resolved candidates specifically for native live `AVPlayer` streaming:
    /// 1) Pure audio-only AAC `audio/mp4` (zero video track -> native Dynamic Island Music + higher audio fidelity + 5× less data)
    /// 2) Progressive MP4 `itag=18` (video track disabled at runtime for pure-audio Dynamic Island)
    /// 3) Native Apple HLS `.m3u8` manifest (universal AVPlayer support across restricted music tracks)
    public static func orderedStreamingCandidates(from raw: [ResolvedAudioStreamCandidate]) -> [ResolvedAudioStreamCandidate] {
        let pureAudio = raw.filter { !$0.isProgressiveMP4 && !$0.isHLSManifest && $0.mimeType.contains("audio/mp4") }
        let progressive = raw.filter { $0.isProgressiveMP4 && !$0.isHLSManifest }
        let hls = raw.filter { $0.isHLSManifest }
        return pureAudio + progressive + hls
    }

    /// Parses YouTube `/youtubei/v1/player` JSON, prioritizing unthrottled HTTP-200 progressive MP4 (`itag=18`, avc1+mp4a)
    /// for offline single-file downloads, plus adaptive pure-audio `audio/mp4` (`itag=140`) and Apple native HLS (`hlsManifestUrl`).
    public static func parsePlayerResponseJSON(
        _ data: Data,
        headers: [String: String] = ["User-Agent": androidUserAgent]
    ) -> [ResolvedAudioStreamCandidate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        if let playability = root["playabilityStatus"] as? [String: Any],
           let status = playability["status"] as? String,
           status.uppercased() != "OK" {
            return []
        }

        let detailsDur: TimeInterval = {
            if let details = root["videoDetails"] as? [String: Any],
               let lenStr = details["lengthSeconds"] as? String,
               let secs = Double(lenStr) {
                return secs
            }
            return 0
        }()

        guard let streaming = root["streamingData"] as? [String: Any] else {
            return []
        }

        var progressiveCandidates: [ResolvedAudioStreamCandidate] = []
        if let formats = streaming["formats"] as? [[String: Any]] {
            for item in formats {
                guard let rawURL = item["url"] as? String,
                      let url = URL(string: rawURL) else { continue }
                let mime = (item["mimeType"] as? String ?? "").lowercased()
                guard mime.contains("mp4") else { continue }
                let itag = item["itag"] as? Int ?? 0
                let durMs = Double(item["approxDurationMs"] as? String ?? "") ?? 0
                let dur = durMs > 0 ? durMs / 1000.0 : detailsDur
                progressiveCandidates.append(
                    ResolvedAudioStreamCandidate(
                        url: url,
                        itag: itag,
                        mimeType: mime,
                        isProgressiveMP4: true,
                        isHLSManifest: false,
                        durationSeconds: dur,
                        headers: headers
                    )
                )
            }
        }
        // Prefer itag=18 (compact 360p MP4 with 128kbps AAC audio -> fastest full-song download!)
        progressiveCandidates.sort { lhs, rhs in
            if lhs.itag == 18 && rhs.itag != 18 { return true }
            if rhs.itag == 18 && lhs.itag != 18 { return false }
            return lhs.itag < rhs.itag
        }

        var adaptiveAudioCandidates: [ResolvedAudioStreamCandidate] = []
        if let adaptive = streaming["adaptiveFormats"] as? [[String: Any]] {
            let sortedAdaptive = adaptive.sorted { a, b in
                (a["bitrate"] as? Int ?? 0) > (b["bitrate"] as? Int ?? 0)
            }
            for item in sortedAdaptive {
                guard let rawURL = item["url"] as? String,
                      let url = URL(string: rawURL) else { continue }
                let mime = (item["mimeType"] as? String ?? "").lowercased()
                guard mime.contains("audio/mp4") else { continue }
                let itag = item["itag"] as? Int ?? 0
                let durMs = Double(item["approxDurationMs"] as? String ?? "") ?? 0
                let dur = durMs > 0 ? durMs / 1000.0 : detailsDur
                adaptiveAudioCandidates.append(
                    ResolvedAudioStreamCandidate(
                        url: url,
                        itag: itag,
                        mimeType: mime,
                        isProgressiveMP4: false,
                        isHLSManifest: false,
                        durationSeconds: dur,
                        headers: headers
                    )
                )
            }
        }

        var hlsCandidates: [ResolvedAudioStreamCandidate] = []
        if let rawHLS = streaming["hlsManifestUrl"] as? String,
           let hlsURL = URL(string: rawHLS) {
            hlsCandidates.append(
                ResolvedAudioStreamCandidate(
                    url: hlsURL,
                    itag: 0,
                    mimeType: "application/vnd.apple.mpegurl",
                    isProgressiveMP4: false,
                    isHLSManifest: true,
                    durationSeconds: detailsDur,
                    headers: headers
                )
            )
        }

        return progressiveCandidates + adaptiveAudioCandidates + hlsCandidates
    }
}

// MARK: - Off-Main-Thread Native URLSessionDownloadDelegate (Full Kernel Network Speed, 0% UI Freeze!)

private final class NativeAudioFileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let destinationTempURL: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<(url: URL, mimeType: String, fileSize: Int64), Error>?
    private var lastProgressWallTime: TimeInterval = 0
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var finished = false

    init(destinationTempURL: URL, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.destinationTempURL = destinationTempURL
        self.onProgress = onProgress
        super.init()
    }

    static func download(
        request: URLRequest,
        to destinationTempURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) async throws -> (url: URL, mimeType: String, fileSize: Int64) {
        let downloader = NativeAudioFileDownloader(destinationTempURL: destinationTempURL, onProgress: onProgress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                downloader.start(request: request, continuation: cont)
            }
        } onCancel: {
            downloader.cancel()
        }
    }

    private func start(
        request: URLRequest,
        continuation: CheckedContinuation<(url: URL, mimeType: String, fileSize: Int64), Error>
    ) {
        lock.lock()
        self.continuation = continuation
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 90
        config.waitsForConnectivity = false
        let queue = OperationQueue()
        queue.name = "com.auramusic.offline.download"
        queue.maxConcurrentOperationCount = 1
        let createdSession = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        let createdTask = createdSession.downloadTask(with: request)
        self.session = createdSession
        self.task = createdTask
        lock.unlock()
        createdTask.resume()
    }

    private func cancel() {
        lock.lock()
        let activeTask = task
        let activeSession = session
        task = nil
        session = nil
        lock.unlock()
        activeTask?.cancel()
        activeSession?.invalidateAndCancel()
        complete(with: .failure(CancellationError()))
    }

    private func complete(with result: Result<(url: URL, mimeType: String, fileSize: Int64), Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        let activeSession = session
        session = nil
        task = nil
        lock.unlock()
        activeSession?.finishTasksAndInvalidate()
        switch result {
        case .success(let val):
            cont?.resume(returning: val)
        case .failure(let err):
            cont?.resume(throwing: err)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date.timeIntervalSinceReferenceDate
        lock.lock()
        let shouldReport = (now - lastProgressWallTime) >= 0.14
        if shouldReport {
            lastProgressWallTime = now
        }
        lock.unlock()
        if shouldReport {
            onProgress(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let http = downloadTask.response as? HTTPURLResponse else {
            complete(with: .failure(URLError(.badServerResponse)))
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            complete(with: .failure(NSError(
                domain: "AuraMusicOffline",
                code: http.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "Сервер вернул HTTP \(http.statusCode)"]
            )))
            return
        }
        let mime = (http.mimeType ?? "").lowercased()
        if mime.contains("text/html") || mime.contains("application/json") || mime.contains("text/plain") {
            complete(with: .failure(URLError(.cannotDecodeContentData)))
            return
        }
        do {
            try? FileManager.default.removeItem(at: destinationTempURL)
            try FileManager.default.moveItem(at: location, to: destinationTempURL)
            let attrs = try FileManager.default.attributesOfItem(atPath: destinationTempURL.path)
            let size = (attrs[.size] as? Int64) ?? 0
            complete(with: .success((destinationTempURL, mime, size)))
        } catch {
            complete(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            complete(with: .failure(error))
        }
    }
}

// MARK: - Silent Headless WebKit Full-Length Audio Stream Extractor (No Audio Output, Ad-Filtered)

@MainActor
public final class YouTubeWebKitAudioExtractor: NSObject {
    public static let shared = YouTubeWebKitAudioExtractor()

    public static let safariUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private var isBusy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private override init() {
        super.init()
    }

    private func acquireSlot() async {
        if !isBusy {
            isBusy = true
            return
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    private func releaseSlot() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            isBusy = false
        }
    }

    /// Cleans transient YouTube range/SABR/UMP parameters so `googlevideo.com/videoplayback` returns the complete full-length file.
    nonisolated public static func sanitizeFullLengthYouTubeStreamURL(_ rawURLString: String) -> URL? {
        guard rawURLString.contains("googlevideo.com/videoplayback") else { return nil }
        var cleaned = rawURLString
        let stripPatterns = [
            "&range=[^&]+",
            "&rn=[^&]+",
            "&rbuf=[^&]+",
            "&ump=[^&]+",
            "&srfvp=[^&]+"
        ]
        for pattern in stripPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
            }
        }
        return URL(string: cleaned)
    }

    /// Extracts full-length PO-token-signed audio/mp4 & progressive video/mp4 URLs silently using a 100% muted hidden WKWebView.
    public func extractAudioStreams(videoID: String, timeoutSeconds: TimeInterval = 13.0) async -> ExtractedYouTubeAudioResult {
        await acquireSlot()
        defer { releaseSlot() }

        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        let safeVideoID = String(videoID.unicodeScalars.filter { allowed.contains($0) }.prefix(24))
        guard !safeVideoID.isEmpty,
              let watchURL = URL(string: "https://m.youtube.com/watch?v=\(safeVideoID)") else {
            return ExtractedYouTubeAudioResult(candidateURLs: [], cookieHeader: nil)
        }

        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        if let adRules = YouTubeAdBlockerRuleManager.shared.compiledRuleList {
            config.userContentController.add(adRules)
        }

        let extractorScript = """
        (function() {
          try {
            // Strip ads so we NEVER capture a 15-second pre-roll ad stream!
            function pruneAds(obj) {
              if (!obj || typeof obj !== 'object') return obj;
              if (obj.adPlacements) obj.adPlacements = [];
              if (obj.playerAds) obj.playerAds = [];
              if (obj.adSlots) obj.adSlots = [];
              if (obj.adBreakHeartbeatParams) delete obj.adBreakHeartbeatParams;
              if (obj.playerResponse && typeof obj.playerResponse === 'object') pruneAds(obj.playerResponse);
              return obj;
            }
            var _initResp = undefined;
            try {
              Object.defineProperty(window, 'ytInitialPlayerResponse', {
                get: function() { return _initResp; },
                set: function(v) {
                  _initResp = pruneAds(v);
                  try { inspectStreamingData(_initResp && _initResp.streamingData); } catch(e) {}
                },
                configurable: true
              });
            } catch(e) {}

            var origJSONParse = JSON.parse;
            JSON.parse = function() {
              var p = origJSONParse.apply(this, arguments);
              try {
                if (p && typeof p === 'object') {
                  if (p.adPlacements || p.playerAds || p.adSlots || p.playerResponse) pruneAds(p);
                  if (p.streamingData) inspectStreamingData(p.streamingData);
                }
              } catch(e) {}
              return p;
            };

            // Lock audio strictly muted inside the hidden extractor WebView so downloading never interrupts active music!
            var origMutedDesc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'muted');
            Object.defineProperty(HTMLMediaElement.prototype, 'muted', {
              get: function() { return true; },
              set: function() {
                try { if (origMutedDesc && origMutedDesc.set) origMutedDesc.set.call(this, true); } catch(e) {}
              },
              configurable: true
            });
            Object.defineProperty(HTMLMediaElement.prototype, 'volume', {
              get: function() { return 0; },
              set: function() {},
              configurable: true
            });

            var seen = {};
            function reportURL(rawUrl, kind) {
              if (!rawUrl || typeof rawUrl !== 'string') return;
              var isHLS = (kind === 'hls') || rawUrl.indexOf('manifest.googlevideo.com') !== -1 || rawUrl.indexOf('.m3u8') !== -1;
              if (!isHLS && rawUrl.indexOf('googlevideo.com/videoplayback') === -1) return;
              var mp = document.getElementById('movie_player');
              if (mp && (mp.classList.contains('ad-showing') || mp.classList.contains('ad-interrupting'))) return;
              var clean = isHLS
                ? rawUrl
                : rawUrl.replace(/&range=[^&]+/g, '').replace(/&rn=[^&]+/g, '').replace(/&rbuf=[^&]+/g, '').replace(/&ump=[^&]+/g, '').replace(/&srfvp=[^&]+/g, '');
              if (seen[clean]) return;
              seen[clean] = true;
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.auraExtract) {
                window.webkit.messageHandlers.auraExtract.postMessage({ url: clean, kind: isHLS ? 'hls' : kind });
              }
            }

            function inspectStreamingData(sd) {
              if (!sd || typeof sd !== 'object') return;
              if (sd.hlsManifestUrl && typeof sd.hlsManifestUrl === 'string') {
                reportURL(sd.hlsManifestUrl, 'hls');
              }
              var adaptive = sd.adaptiveFormats || [];
              for (var i = 0; i < adaptive.length; i++) {
                var f = adaptive[i];
                if (f && f.url && f.mimeType && f.mimeType.indexOf('audio/mp4') !== -1) {
                  reportURL(f.url, 'audio_mp4');
                }
              }
              var progressive = sd.formats || [];
              for (var j = 0; j < progressive.length; j++) {
                var pf = progressive[j];
                if (pf && pf.url && pf.mimeType && pf.mimeType.indexOf('video/mp4') !== -1) {
                  reportURL(pf.url, 'video_mp4');
                }
              }
            }

            function classifyAndReport(u) {
              if (!u || typeof u !== 'string') return;
              if (u.indexOf('manifest.googlevideo.com') !== -1 || u.indexOf('.m3u8') !== -1) {
                reportURL(u, 'hls');
                return;
              }
              if (u.indexOf('googlevideo.com/videoplayback') === -1) return;
              if (u.indexOf('mime=audio/mp4') !== -1 || u.indexOf('mime%3Daudio%2Fmp4') !== -1) {
                reportURL(u, 'audio_mp4');
              } else if (u.indexOf('mime=video/mp4') !== -1 || u.indexOf('mime%3Dvideo%2Fmp4') !== -1) {
                reportURL(u, 'video_mp4');
              } else if (u.indexOf('mime=audio') !== -1 || u.indexOf('mime%3Daudio') !== -1) {
                reportURL(u, 'audio_other');
              }
            }

            var origFetch = window.fetch;
            if (origFetch) {
              window.fetch = function(input) {
                try {
                  var u = (typeof input === 'string') ? input : (input && input.url ? input.url : '');
                  classifyAndReport(u);
                } catch(e) {}
                return origFetch.apply(this, arguments);
              };
            }
            var origOpen = XMLHttpRequest.prototype.open;
            XMLHttpRequest.prototype.open = function(method, url) {
              try { classifyAndReport(url); } catch(e) {}
              return origOpen.apply(this, arguments);
            };

            setInterval(function() {
              try {
                var v = document.querySelector('video');
                if (v) {
                  v.setAttribute('muted', '');
                  v.setAttribute('playsinline', '');
                  if (origMutedDesc && origMutedDesc.set) origMutedDesc.set.call(v, true);
                  if (v.currentSrc && v.currentSrc.indexOf('http') === 0) {
                    classifyAndReport(v.currentSrc);
                  }
                  if (v.paused) {
                    var mp = document.getElementById('movie_player');
                    if (mp && mp.playVideo) { try { mp.playVideo(); } catch(e) {} }
                    try { v.play().catch(function(){}); } catch(e) {}
                  }
                }
              } catch(e) {}
            }, 250);
          } catch(e) {}
        })();
        """

        let script = WKUserScript(source: extractorScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        config.userContentController.addUserScript(script)

        final class MessageReceiver: NSObject, WKScriptMessageHandler {
            var audioMP4: [URL] = []
            var videoMP4: [URL] = []
            var hlsManifests: [URL] = []
            var onStrongCandidate: ((UInt64) -> Void)?

            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                guard let dict = message.body as? [String: Any],
                      let urlStr = dict["url"] as? String,
                      let kind = dict["kind"] as? String,
                      let url = URL(string: urlStr) else {
                    return
                }
                if kind == "audio_mp4" {
                    if !audioMP4.contains(url) { audioMP4.append(url) }
                    onStrongCandidate?(450_000_000)
                } else if kind == "video_mp4" {
                    if !videoMP4.contains(url) { videoMP4.append(url) }
                    onStrongCandidate?(450_000_000)
                } else if kind == "hls" {
                    if !hlsManifests.contains(url) { hlsManifests.append(url) }
                    onStrongCandidate?(950_000_000)
                }
            }
        }

        let receiver = MessageReceiver()
        config.userContentController.add(receiver, name: "auraExtract")

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 4, height: 4), configuration: config)
        webView.customUserAgent = Self.safariUserAgent
        webView.alpha = 0.002
        webView.isUserInteractionEnabled = false

        // Attach invisibly to active window so iOS WebKit executes JS & network requests without background throttling
        let hostWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        hostWindow?.addSubview(webView)

        defer {
            webView.stopLoading()
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "auraExtract")
            webView.removeFromSuperview()
        }

        var request = URLRequest(url: watchURL)
        request.setValue("https://m.youtube.com/", forHTTPHeaderField: "Referer")
        webView.load(request)

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            var resumed = false
            var timeoutTask: Task<Void, Never>?
            var settleTask: Task<Void, Never>?

            let finish: @MainActor () -> Void = {
                guard !resumed else { return }
                resumed = true
                timeoutTask?.cancel()
                settleTask?.cancel()
                receiver.onStrongCandidate = nil
                cont.resume()
            }

            receiver.onStrongCandidate = { delayNs in
                // Give brief settle window for higher-priority progressive MP4 / audio_mp4 to arrive, then finish fast!
                guard settleTask == nil || delayNs < 600_000_000 else { return }
                settleTask?.cancel()
                settleTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: delayNs)
                    finish()
                }
            }

            timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                finish()
            }
        }

        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let relevantCookies = cookies.filter {
            let dom = $0.domain.lowercased()
            return dom.contains("youtube.com") || dom.contains("google.com") || dom.contains("googlevideo.com")
        }
        let cookieHeader: String? = relevantCookies.isEmpty
            ? nil
            : relevantCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")

        // Prefer progressive video/mp4 (doesn't hit PO-token 403 on plain GET!) -> adaptive audio/mp4 -> Apple HLS .m3u8
        let combined = receiver.videoMP4 + receiver.audioMP4 + receiver.hlsManifests
        if let firstAudio = receiver.audioMP4.first ?? receiver.hlsManifests.first {
            UniversalAudioPlayerEngine.shared.recordCapturedYouTubeAudioStreamURL(firstAudio, forVideoID: safeVideoID)
        }
        return ExtractedYouTubeAudioResult(candidateURLs: combined, cookieHeader: cookieHeader)
    }
}

// MARK: - Full-Length Offline Audio + Synchronized Lyrics + Cover Download Manager

@MainActor
public final class OfflineDownloadManager: NSObject, ObservableObject {
    public static let shared = OfflineDownloadManager()

    @Published public private(set) var tasks: [DownloadTaskItem] = []
    @Published public private(set) var totalDownloadedBytes: Int64 = 0

    private var activeSwiftTasks: [String: Task<Void, Never>] = [:]
    private var pendingTracksQueue: [UniversalTrack] = []
    private let maxConcurrentDownloads = 3
    private let fileManager = FileManager.default
    private let downloadsDirectoryName = "AuraDownloads"
    private let audiusProvider = AudiusProvider()
    private let ytMusicProvider = YouTubeMusicProvider(providerType: .youtubeMusic)
    private let ytVideoProvider = YouTubeMusicProvider(providerType: .youtube)
    private let matcher = TrackMatchingEngine()

    private override init() {
        super.init()
        ensureDownloadsDirectoryExists()
        reconcileExistingDownloadsFromLibrary()
    }

    private var downloadsDirectoryURL: URL {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent(downloadsDirectoryName, isDirectory: true)
    }

    private func ensureDownloadsDirectoryExists() {
        try? fileManager.createDirectory(at: downloadsDirectoryURL, withIntermediateDirectories: true)
        recalculateStorageBytes()
    }

    private func reconcileExistingDownloadsFromLibrary() {
        for entity in PersistenceController.shared.libraryTracks {
            if let relPath = entity.localFileRelativePath {
                let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
                let fullURL = docs.appendingPathComponent(relPath)
                if fileManager.fileExists(atPath: fullURL.path) {
                    let size = (try? fileManager.attributesOfItem(atPath: fullURL.path)[.size] as? Int64) ?? 0
                    let track = entity.toUniversalTrack()
                    let hasLyrics = LyricsService.shared.hasCachedLyrics(for: track) || (LyricsService.shared.loadCachedCustomLyrics(for: track) != nil)
                    let fingerprint = LyricsService.shared.activeLyricsFingerprint(for: track)
                    tasks.append(
                        DownloadTaskItem(
                            id: track.id,
                            track: track,
                            state: .completed,
                            progress: 1.0,
                            localRelativePath: relPath,
                            fileSizeBytes: size,
                            hasOfflineLyrics: hasLyrics,
                            syncedLyricsFingerprint: fingerprint,
                            needsLyricsSync: !hasLyrics,
                            errorMessage: nil
                        )
                    )
                }
            }
        }
        recalculateStorageBytes()
    }

    // MARK: - Offline Availability & Cross-Provider Lookup (Always Prefer Offline First!)

    public func isDownloaded(_ trackID: String) -> Bool {
        tasks.contains { $0.id == trackID && $0.state == .completed }
    }

    public func isDownloaded(_ track: UniversalTrack) -> Bool {
        completedLocalRelativePath(for: track) != nil
    }

    /// Returns true if a downloaded track has missing or newly changed lyrics (e.g. after switching to AI lyrics or manual LRCLIB pick)
    /// so the UI can show a 1-tap "Докачать лирику" button without re-downloading audio!
    public func hasLyricsUpdateAvailable(for track: UniversalTrack) -> Bool {
        guard let item = matchingCompletedTask(for: track) else { return false }
        if item.needsLyricsSync || !item.hasOfflineLyrics {
            return true
        }
        let latest = LyricsService.shared.activeLyricsFingerprint(for: track)
        if let latest, latest != item.syncedLyricsFingerprint {
            return true
        }
        return false
    }

    /// Called whenever lyrics change for a track (AI lyrics generated, manual LRCLIB pick, or mode switched).
    public func notifyLyricsChanged(for track: UniversalTrack) {
        let latest = LyricsService.shared.activeLyricsFingerprint(for: track)
        for idx in tasks.indices where tasks[idx].state == .completed && taskMatches(tasks[idx], track: track) {
            if latest != tasks[idx].syncedLyricsFingerprint {
                tasks[idx].needsLyricsSync = true
            }
        }
    }

    /// Syncs / downloads updated lyrics & latest cover artwork into offline storage for a downloaded song WITHOUT re-downloading audio!
    /// If the song isn't downloaded yet, enqueues the full offline download (audio + lyrics + cover).
    public func syncOfflineLyricsForTrack(_ track: UniversalTrack) async {
        guard isDownloaded(track) else {
            enqueueDownload(for: track)
            return
        }
        let mode = LyricsService.shared.preferredLyricsMode(for: track)
        var gotLyrics = false
        if mode == .custom, LyricsService.shared.loadCachedCustomLyrics(for: track) != nil {
            gotLyrics = true
        } else {
            gotLyrics = await LyricsService.shared.prefetchAndCacheLyrics(for: track)
        }
        await ArtworkCacheManager.shared.prefetchArtwork(for: PersistenceController.shared.effectiveArtworkURL(for: track))
        let latestFingerprint = LyricsService.shared.activeLyricsFingerprint(for: track)

        for idx in tasks.indices where tasks[idx].state == .completed && taskMatches(tasks[idx], track: track) {
            tasks[idx].hasOfflineLyrics = gotLyrics || (latestFingerprint != nil)
            tasks[idx].syncedLyricsFingerprint = latestFingerprint
            tasks[idx].needsLyricsSync = false
        }
    }

    private func isSameYouTubeFamily(_ a: MusicProviderType, _ b: MusicProviderType) -> Bool {
        (a == .youtube || a == .youtubeMusic) && (b == .youtube || b == .youtubeMusic)
    }

    private func taskMatches(_ item: DownloadTaskItem, track: UniversalTrack) -> Bool {
        if item.id == track.id { return true }
        let sameProviderScope = (item.track.provider == track.provider) || isSameYouTubeFamily(item.track.provider, track.provider)
        if sameProviderScope &&
            !track.providerTrackID.isEmpty &&
            !item.track.providerTrackID.isEmpty {
            if item.track.providerTrackID == track.providerTrackID {
                return true
            }
            // Different IDs from the same provider must NEVER hijack each other via fuzzy metadata matching
            if item.track.provider == track.provider {
                return false
            }
        }
        return matcher.isSameSong(item.track, track)
    }

    private func matchingCompletedTask(for track: UniversalTrack) -> DownloadTaskItem? {
        tasks.first { $0.state == .completed && taskMatches($0, track: track) }
    }

    public func isDownloadingOrQueued(_ track: UniversalTrack) -> Bool {
        tasks.contains { $0.id == track.id && ($0.state == .downloading || $0.state == .queued) }
    }

    public func completedLocalRelativePath(for trackID: String) -> String? {
        if let completed = tasks.first(where: { $0.id == trackID && $0.state == .completed }),
           let rel = completed.localRelativePath,
           localFileExists(relativePath: rel) {
            return rel
        }
        if let rel = PersistenceController.shared.libraryTracks.first(where: { $0.trackID == trackID })?.localFileRelativePath,
           localFileExists(relativePath: rel) {
            return rel
        }
        return nil
    }

    /// Resolves a downloaded local audio file for `track` by exact ID, matching same-family `providerTrackID` (e.g. youtube ↔ youtubeMusic),
    /// OR strict cross-provider song identity (`TrackMatchingEngine.isSameSong`), so offline files NEVER mix up similar titles!
    public func completedLocalRelativePath(for track: UniversalTrack) -> String? {
        if let direct = track.localFileRelativePath, localFileExists(relativePath: direct) {
            return direct
        }
        if let byID = completedLocalRelativePath(for: track.id) {
            return byID
        }
        if let matched = tasks.first(where: {
            $0.state == .completed && taskMatches($0, track: track)
        }),
           let rel = matched.localRelativePath,
           localFileExists(relativePath: rel) {
            return rel
        }
        return nil
    }

    public func playlistDownloadSummary(for tracks: [UniversalTrack]) -> (completed: Int, active: Int, total: Int) {
        var completed = 0
        var active = 0
        for track in tracks {
            if isDownloaded(track) {
                completed += 1
            } else if isDownloadingOrQueued(track) {
                active += 1
            }
        }
        return (completed, active, tracks.count)
    }

    /// Returns true if a URL is a known 30-second preview endpoint (Apple iTunes / Spotify preview).
    nonisolated public static func isPreviewOnlyURL(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        if host.contains("audio-ssl.itunes.apple.com") {
            return true
        }
        if host.contains("p.scdn.co") && path.contains("mp3-preview") {
            return true
        }
        if host.contains("mzstatic.com") && (path.contains("plus.aac.p.m4a") || path.contains("/preview")) {
            return true
        }
        return false
    }

    /// Strictly rejects 30-second previews or 15-second ad clips whenever the track is a full-length song (>= 60s).
    nonisolated public static func isFullLengthDurationValid(
        actualDuration: TimeInterval,
        expectedTrackDuration: TimeInterval
    ) -> Bool {
        guard actualDuration.isFinite, actualDuration >= 5.0 else { return false }
        if expectedTrackDuration >= 60.0 {
            // Never accept a 30-second preview or short clip for a full-length song!
            return actualDuration >= 45.0
        }
        return true
    }

    /// Parses an HLS master manifest (`.m3u8`) and returns the best pure-audio rendition URL (`#EXT-X-MEDIA:TYPE=AUDIO`)
    /// or, if none is separated, the smallest-bandwidth muxed variant URL (fast download + full AAC audio).
    nonisolated public static func parseHLSMasterAudioPlaylistURL(from manifestText: String, baseURL: URL) -> URL? {
        let lines = manifestText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var defaultAudioURL: URL?
        var fallbackAudioURL: URL?

        for line in lines where line.hasPrefix("#EXT-X-MEDIA:") && line.contains("TYPE=AUDIO") {
            guard let uriRange = line.range(of: "URI=\"") else { continue }
            let afterURI = line[uriRange.upperBound...]
            guard let endQuote = afterURI.firstIndex(of: "\"") else { continue }
            let rawURI = String(afterURI[..<endQuote])
            guard let resolved = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL else { continue }
            if line.contains("DEFAULT=YES") {
                defaultAudioURL = resolved
            }
            fallbackAudioURL = resolved
        }

        if let audioURL = defaultAudioURL ?? fallbackAudioURL {
            return audioURL
        }

        // Otherwise pick the lowest-bandwidth #EXT-X-STREAM-INF variant (smallest video payload, same full AAC audio)
        var bestVariant: (bandwidth: Int, url: URL)?
        for idx in lines.indices where lines[idx].hasPrefix("#EXT-X-STREAM-INF:") {
            let nextIdx = idx + 1
            guard nextIdx < lines.count, !lines[nextIdx].hasPrefix("#"),
                  let resolved = URL(string: lines[nextIdx], relativeTo: baseURL)?.absoluteURL else {
                continue
            }
            var bw = Int.max
            if let bwRange = lines[idx].range(of: "BANDWIDTH=") {
                let tail = lines[idx][bwRange.upperBound...]
                let digits = tail.prefix(while: \.isNumber)
                if let parsed = Int(digits) {
                    bw = parsed
                }
            }
            if bestVariant == nil || bw < bestVariant!.bandwidth {
                bestVariant = (bw, resolved)
            }
        }
        return bestVariant?.url
    }

    /// Orders direct download candidates to prioritize lightweight pure `audio/mp4` (~3 MB, zero remuxing!)
    /// when probed reachable, with progressive `itag=18` MP4 immediately behind as fallback and HLS last.
    nonisolated public static func preferredFastDownloadOrder(
        from raw: [ResolvedAudioStreamCandidate]
    ) -> [ResolvedAudioStreamCandidate] {
        let nonPreview = raw.filter { !isPreviewOnlyURL($0.url) }
        let pureAudio = nonPreview.filter { !$0.isProgressiveMP4 && !$0.isHLSManifest && $0.mimeType.contains("audio/mp4") }
        let progressive18 = nonPreview.filter { $0.isProgressiveMP4 && !$0.isHLSManifest && $0.itag == 18 }
        let otherProgressive = nonPreview.filter { $0.isProgressiveMP4 && !$0.isHLSManifest && $0.itag != 18 }
        let otherDirect = nonPreview.filter { !$0.isProgressiveMP4 && !$0.isHLSManifest && !$0.mimeType.contains("audio/mp4") }
        let hls = nonPreview.filter { $0.isHLSManifest }
        return pureAudio + progressive18 + otherProgressive + otherDirect + hls
    }

    /// Reassembles out-of-order concurrent HLS segment download completions into strict monotonic index order.
    nonisolated public static func assembleOrderedSegmentBatch(
        _ indexedParts: [(Int, Data)],
        expectedCount: Int
    ) -> [Data]? {
        guard expectedCount > 0, indexedParts.count == expectedCount else { return nil }
        var ordered = Array<Data?>(repeating: nil, count: expectedCount)
        for (idx, chunk) in indexedParts {
            guard idx >= 0 && idx < expectedCount && !chunk.isEmpty else { return nil }
            ordered[idx] = chunk
        }
        var result: [Data] = []
        result.reserveCapacity(expectedCount)
        for item in ordered {
            guard let chunk = item else { return nil }
            result.append(chunk)
        }
        return result
    }

    /// Parses an HLS media playlist (`.m3u8`) into optional fMP4 init segment, ordered media segment URLs, and encryption flag.
    nonisolated public static func parseHLSMediaSegments(
        from playlistText: String,
        baseURL: URL
    ) -> (initSegmentURL: URL?, segmentURLs: [URL], isEncrypted: Bool) {
        let lines = playlistText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var initURL: URL?
        var segments: [URL] = []
        var isEncrypted = false

        for line in lines {
            if line.hasPrefix("#EXT-X-KEY:") {
                if !line.uppercased().contains("METHOD=NONE") {
                    isEncrypted = true
                }
                continue
            }
            if line.hasPrefix("#EXT-X-MAP:"), let uriRange = line.range(of: "URI=\"") {
                let afterURI = line[uriRange.upperBound...]
                if let endQuote = afterURI.firstIndex(of: "\"") {
                    let rawURI = String(afterURI[..<endQuote])
                    initURL = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL
                }
                continue
            }
            if line.hasPrefix("#") {
                continue
            }
            if let segURL = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                segments.append(segURL)
            }
        }
        return (initURL, segments, isEncrypted)
    }

    private func localFileExists(relativePath: String) -> Bool {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let url = docs.appendingPathComponent(relativePath)
        return fileManager.fileExists(atPath: url.path)
    }

    /// Helper used by tests to register a verified completed offline download cleanly.
    internal func registerCompletedDownloadForTesting(track: UniversalTrack, relativePath: String, fileSizeBytes: Int64 = 3_500_000, hasLyrics: Bool = true) {
        tasks.removeAll { $0.id == track.id }
        tasks.insert(
            DownloadTaskItem(
                id: track.id,
                track: track,
                state: .completed,
                progress: 1.0,
                localRelativePath: relativePath,
                fileSizeBytes: fileSizeBytes,
                hasOfflineLyrics: hasLyrics,
                errorMessage: nil
            ),
            at: 0
        )
    }

    // MARK: - Enqueue Individual Track or Entire Playlist (Audio + Lyrics + Cover!)

    public func enqueueDownload(for track: UniversalTrack) {
        if isDownloaded(track) {
            // Even if audio is already downloaded, sync any updated lyrics (AI or manual) & latest artwork immediately!
            Task {
                await self.syncOfflineLyricsForTrack(track)
            }
            return
        }

        if let existingIdx = tasks.firstIndex(where: { $0.id == track.id }) {
            if tasks[existingIdx].state == .downloading || tasks[existingIdx].state == .queued {
                return
            }
            tasks.remove(at: existingIdx)
        }

        let item = DownloadTaskItem(
            id: track.id,
            track: track,
            state: .queued,
            progress: 0.0,
            localRelativePath: nil,
            fileSizeBytes: 0,
            hasOfflineLyrics: LyricsService.shared.hasCachedLyrics(for: track),
            errorMessage: nil
        )
        tasks.insert(item, at: 0)
        pendingTracksQueue.append(track)
        pumpDownloadQueue()
    }

    public func enqueuePlaylistDownload(tracks: [UniversalTrack]) {
        for track in tracks {
            enqueueDownload(for: track)
        }
    }

    private func pumpDownloadQueue() {
        while activeSwiftTasks.count < maxConcurrentDownloads, !pendingTracksQueue.isEmpty {
            let nextTrack = pendingTracksQueue.removeFirst()
            guard tasks.contains(where: { $0.id == nextTrack.id && $0.state == .queued }) else {
                continue
            }
            let job = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.performFullTrackOfflineDownload(for: nextTrack)
                self.activeSwiftTasks.removeValue(forKey: nextTrack.id)
                self.pumpDownloadQueue()
            }
            activeSwiftTasks[nextTrack.id] = job
        }
    }

    /// Helper used by integration tests to execute & await the complete real offline download pipeline cleanly.
    internal func downloadTrackNowForTesting(_ track: UniversalTrack) async -> DownloadTaskItem? {
        if isDownloaded(track) {
            return tasks.first { $0.id == track.id && $0.state == .completed }
        }
        tasks.removeAll { $0.id == track.id }
        let item = DownloadTaskItem(
            id: track.id,
            track: track,
            state: .queued,
            progress: 0.0,
            localRelativePath: nil,
            fileSizeBytes: 0,
            hasOfflineLyrics: LyricsService.shared.hasCachedLyrics(for: track),
            errorMessage: nil
        )
        tasks.insert(item, at: 0)
        await performFullTrackOfflineDownload(for: track)
        return tasks.first { $0.id == track.id }
    }

    private func performFullTrackOfflineDownload(for track: UniversalTrack) async {
        updateTask(id: track.id) {
            $0.state = .downloading
            $0.progress = 0.04
            $0.errorMessage = nil
        }

        // 1. Download synchronized lyrics + cover artwork in parallel with the full-length audio!
        async let lyricsPrefetch: Bool = LyricsService.shared.prefetchAndCacheLyrics(for: track)
        async let artworkPrefetch: Void = ArtworkCacheManager.shared.prefetchArtwork(for: PersistenceController.shared.effectiveArtworkURL(for: track))

        var savedRelativePath: String? = nil
        var savedFileSize: Int64 = 0
        var lastError: String? = nil
        var triedCandidateURLs = Set<URL>()
        var collectedHLSCandidates: [ResolvedAudioStreamCandidate] = []
        var triedVideoIDs = Set<String>()

        func tryDownloadBatch(_ batch: [ResolvedAudioStreamCandidate]) async -> Bool {
            for candidate in batch {
                guard !Task.isCancelled else { return false }
                guard !Self.isPreviewOnlyURL(candidate.url) else { continue }
                guard !triedCandidateURLs.contains(candidate.url) else { continue }
                triedCandidateURLs.insert(candidate.url)
                do {
                    let result: (relativePath: String, fileSize: Int64)
                    if candidate.isHLSManifest {
                        result = try await downloadHLSAndVerifyFullLengthAudio(candidate: candidate, for: track)
                    } else {
                        result = try await downloadAndVerifyFullLengthAudio(candidate: candidate, for: track)
                    }
                    savedRelativePath = result.relativePath
                    savedFileSize = result.fileSize
                    return true
                } catch {
                    lastError = error.localizedDescription
                }
            }
            return false
        }

        func collectHLS(from streams: [ResolvedAudioStreamCandidate]) {
            for stream in streams where stream.isHLSManifest {
                if !collectedHLSCandidates.contains(where: { $0.url == stream.url }) {
                    collectedHLSCandidates.append(stream)
                }
            }
        }

        // STAGE 1: Direct full-length providers (Audius / SoundCloud) — falls through to YouTube Music if direct stream fails!
        if track.provider == .audius {
            if let stream = try? await audiusProvider.resolvePlayableStreamURL(for: track) {
                _ = await tryDownloadBatch([ResolvedAudioStreamCandidate(url: stream, mimeType: "audio/mpeg")])
            }
        } else if track.provider == .soundCloud, let direct = track.streamURL, track.isStreamable {
            _ = await tryDownloadBatch([ResolvedAudioStreamCandidate(url: direct, mimeType: "audio/mpeg")])
        }

        // STAGE 2: Primary / Matched YouTube VideoIDs via Multi-Client Innertube (ANDROID_VR + IOS + ANDROID + TV_EMBEDDED in parallel!)
        var targetVideoIDs: [String] = []
        if savedRelativePath == nil && !Task.isCancelled {
            if (track.provider == .youtubeMusic || track.provider == .youtube), !track.providerTrackID.isEmpty {
                targetVideoIDs.append(track.providerTrackID)
            } else {
                targetVideoIDs = await findMatchingYouTubeVideoIDs(for: track, excluding: [])
            }

            updateTask(id: track.id) { $0.progress = max($0.progress, 0.08) }
            for vid in targetVideoIDs.prefix(3) {
                guard !Task.isCancelled else { break }
                triedVideoIDs.insert(vid)
                let resolved = await YouTubeInnertubeAudioResolver.resolvePlayableStreams(videoID: vid, fastFirst: true)
                collectHLS(from: resolved)
                let directOrdered = Self.preferredFastDownloadOrder(from: resolved).filter { !$0.isHLSManifest }
                // Fast parallel 2-byte HTTP probe picks 3MB audio/mp4 or working itag=18 in ~120ms, skipping 403s!
                let verifiedDirect = await YouTubeInnertubeAudioResolver.probeWorkingCandidates(directOrdered, maxConcurrent: 4, timeoutSeconds: 2.6)
                if await tryDownloadBatch(verifiedDirect.isEmpty ? directOrdered : verifiedDirect) {
                    break
                }
            }
        }

        // STAGE 3: Alternate strictly-matching YouTube Music / YouTube uploads (rescues region/age/403-restricted uploads!)
        if savedRelativePath == nil && !Task.isCancelled {
            updateTask(id: track.id) { $0.progress = max($0.progress, 0.11) }
            let backupVideoIDs = await findMatchingYouTubeVideoIDs(for: track, excluding: triedVideoIDs)
            for backupVid in backupVideoIDs.prefix(3) {
                guard !Task.isCancelled else { break }
                triedVideoIDs.insert(backupVid)
                if !targetVideoIDs.contains(backupVid) {
                    targetVideoIDs.append(backupVid)
                }
                let resolved = await YouTubeInnertubeAudioResolver.resolvePlayableStreams(videoID: backupVid, fastFirst: true)
                collectHLS(from: resolved)
                let directOrdered = Self.preferredFastDownloadOrder(from: resolved).filter { !$0.isHLSManifest }
                let verifiedDirect = await YouTubeInnertubeAudioResolver.probeWorkingCandidates(directOrdered, maxConcurrent: 4, timeoutSeconds: 2.6)
                if await tryDownloadBatch(verifiedDirect.isEmpty ? directOrdered : verifiedDirect) {
                    break
                }
            }
        }

        // STAGE 4: Silent muted WebKit live-browser extractor (captures PO-token-signed URLs + Safari cookies + HLS!)
        if savedRelativePath == nil && !Task.isCancelled, let primaryVid = targetVideoIDs.first {
            updateTask(id: track.id) { $0.progress = max($0.progress, 0.14) }
            let extracted = await YouTubeWebKitAudioExtractor.shared.extractAudioStreams(videoID: primaryVid, timeoutSeconds: 10.0)
            var safariHeaders: [String: String] = [
                "User-Agent": YouTubeWebKitAudioExtractor.safariUserAgent,
                "Referer": "https://m.youtube.com/",
                "Origin": "https://m.youtube.com",
                "Accept": "*/*"
            ]
            if let cookie = extracted.cookieHeader, !cookie.isEmpty {
                safariHeaders["Cookie"] = cookie
            }
            var webKitDirect: [ResolvedAudioStreamCandidate] = []
            for url in extracted.candidateURLs {
                let lower = url.absoluteString.lowercased()
                let isHLS = lower.contains("manifest.googlevideo.com") || lower.contains(".m3u8")
                let isProg = !isHLS && (lower.contains("mime=video/mp4") || lower.contains("mime%3dvideo%2fmp4"))
                let cand = ResolvedAudioStreamCandidate(
                    url: url,
                    mimeType: isHLS ? "application/vnd.apple.mpegurl" : (isProg ? "video/mp4" : "audio/mp4"),
                    isProgressiveMP4: isProg,
                    isHLSManifest: isHLS,
                    headers: safariHeaders
                )
                if isHLS {
                    collectHLS(from: [cand])
                } else {
                    webKitDirect.append(cand)
                }
            }
            _ = await tryDownloadBatch(webKitDirect)
        }

        // STAGE 5: Native Apple HLS (.m3u8) full-length audio download & M4A remux (rescues HLS-only YouTube music tracks!)
        if savedRelativePath == nil && !Task.isCancelled && !collectedHLSCandidates.isEmpty {
            updateTask(id: track.id) { $0.progress = max($0.progress, 0.18) }
            _ = await tryDownloadBatch(collectedHLSCandidates)
        }

        // STAGE 6: Exact full-length Audius 320kbps MP3 fallback (NEVER 30-second previews!)
        if savedRelativePath == nil && !Task.isCancelled && track.provider != .audius {
            let clean = LyricsService.extractCleanTitleAndArtist(rawTitle: track.title, rawArtist: track.artist)
            let query = "\(clean.title) \(clean.artist)"
            if let openMatches = try? await audiusProvider.searchTracks(query: query, limit: 6),
               let exactOpen = openMatches.first(where: {
                   matcher.isSameSong(track, $0)
                       && Self.isFullLengthDurationValid(actualDuration: $0.duration, expectedTrackDuration: track.duration)
               }),
               let audiusURL = try? await audiusProvider.resolvePlayableStreamURL(for: exactOpen) {
                _ = await tryDownloadBatch([ResolvedAudioStreamCandidate(url: audiusURL, mimeType: "audio/mpeg")])
            }
        }

        let cachedLyrics = await lyricsPrefetch
        await artworkPrefetch
        guard !Task.isCancelled else { return }

        if let relPath = savedRelativePath {
            let latestFP = LyricsService.shared.activeLyricsFingerprint(for: track)
            updateTask(id: track.id) {
                $0.state = .completed
                $0.progress = 1.0
                $0.localRelativePath = relPath
                $0.fileSizeBytes = savedFileSize
                $0.hasOfflineLyrics = cachedLyrics || (latestFP != nil)
                $0.syncedLyricsFingerprint = latestFP
                $0.needsLyricsSync = false
                $0.errorMessage = nil
            }
            var updatedTrack = track
            updatedTrack.localFileRelativePath = relPath
            PersistenceController.shared.upsertTrack(updatedTrack, addToLibrary: true)
            recalculateStorageBytes()
        } else {
            updateTask(id: track.id) {
                $0.state = .failed
                $0.hasOfflineLyrics = cachedLyrics
                $0.errorMessage = lastError ?? "Не удалось скачать полную версию трека (30-сек превью отключены)."
            }
        }
    }

    /// Searches YouTube Music (Songs + Official Audio) and YouTube Videos for strictly matching uploads (`matcher.isSameSong`),
    /// returning ordered distinct videoIDs (Studio Audio & highest similarity score first).
    private func findMatchingYouTubeVideoIDs(for track: UniversalTrack, excluding excluded: Set<String>) async -> [String] {
        let clean = LyricsService.extractCleanTitleAndArtist(rawTitle: track.title, rawArtist: track.artist)
        let primaryQuery = "\(clean.title) \(clean.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !primaryQuery.isEmpty else { return [] }

        var matched: [UniversalTrack] = []
        var seen = excluded

        func collectMatches(_ candidates: [UniversalTrack]) {
            for candidate in candidates {
                let vid = candidate.providerTrackID
                guard !vid.isEmpty, !seen.contains(vid), matcher.isSameSong(track, candidate) else { continue }
                seen.insert(vid)
                matched.append(candidate)
            }
        }

        if let songResults = try? await ytMusicProvider.searchTracks(query: primaryQuery, limit: 10) {
            collectMatches(songResults)
        }
        if matched.count < 2,
           let officialAudioResults = try? await ytMusicProvider.searchTracks(query: "\(primaryQuery) official audio", limit: 8) {
            collectMatches(officialAudioResults)
        }
        if matched.isEmpty,
           let videoResults = try? await ytVideoProvider.searchTracks(query: primaryQuery, limit: 8) {
            collectMatches(videoResults)
        }

        matched.sort { lhs, rhs in
            let lhsStudio = lhs.audioQualityBadge == "STUDIO AUDIO" ? 1 : 0
            let rhsStudio = rhs.audioQualityBadge == "STUDIO AUDIO" ? 1 : 0
            if lhsStudio != rhsStudio { return lhsStudio > rhsStudio }
            return matcher.similarityScore(track, lhs) > matcher.similarityScore(track, rhs)
        }

        return matched.map(\.providerTrackID)
    }

    /// Strips any video track off-main-thread into a pure compact lossless AAC `.m4a` using AVMutableComposition + Passthrough
    /// (~80ms, zero re-encoding), falling back cleanly to `AVAssetExportPresetAppleM4A` if needed.
    /// Also supports remote unencrypted HLS `.m3u8` URLs when `headers` are provided.
    nonisolated public static func extractAudioOnlyM4A(
        from sourceURL: URL,
        headers: [String: String] = [:],
        to destinationURL: URL
    ) async -> Bool {
        let options: [String: Any]? = headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": headers]
        let asset = AVURLAsset(url: sourceURL, options: options)
        do {
            if sourceURL.isFileURL {
                let audioTracks = try await asset.loadTracks(withMediaType: .audio)
                guard let sourceAudio = audioTracks.first else { return false }
                let duration = try await asset.load(.duration)
                guard duration.seconds.isFinite, duration.seconds > 0 else { return false }

                let composition = AVMutableComposition()
                if let compAudio = composition.addMutableTrack(
                    withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid
                ) {
                    try compAudio.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: sourceAudio, at: .zero)
                    try? FileManager.default.removeItem(at: destinationURL)
                    if let passthrough = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough),
                       passthrough.supportedFileTypes.contains(.m4a) {
                        passthrough.outputURL = destinationURL
                        passthrough.outputFileType = .m4a
                        passthrough.shouldOptimizeForNetworkUse = true
                        await passthrough.export()
                        if passthrough.status == .completed && FileManager.default.fileExists(atPath: destinationURL.path) {
                            return true
                        }
                    }
                }
            }

            try? FileManager.default.removeItem(at: destinationURL)
            if let transcoder = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) {
                transcoder.outputURL = destinationURL
                transcoder.outputFileType = .m4a
                transcoder.shouldOptimizeForNetworkUse = true
                await transcoder.export()
                if transcoder.status == .completed && FileManager.default.fileExists(atPath: destinationURL.path) {
                    return true
                }
            }
            return false
        } catch {
            return false
        }
    }

    nonisolated private static func downloadHLSSegmentsToTempFile(
        mediaPlaylistURL: URL,
        headers: [String: String],
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> URL {
        var req = URLRequest(url: mediaPlaylistURL)
        req.timeoutInterval = 20
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (playlistData, playlistResp) = try await URLSession.shared.data(for: req)
        guard let http = playlistResp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let playlistText = String(data: playlistData, encoding: .utf8) else {
            throw URLError(.badServerResponse)
        }

        let parsed = parseHLSMediaSegments(from: playlistText, baseURL: mediaPlaylistURL)
        guard !parsed.isEncrypted, !parsed.segmentURLs.isEmpty, parsed.segmentURLs.count <= 400 else {
            throw URLError(.cannotDecodeContentData)
        }

        let ext = (parsed.initSegmentURL != nil) ? "m4a" : "ts"
        let rawTempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("hls_raw_\(UUID().uuidString).\(ext)")
        FileManager.default.createFile(atPath: rawTempURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: rawTempURL)
        defer { try? handle.close() }

        let allURLs: [URL] = (parsed.initSegmentURL.map { [$0] } ?? []) + parsed.segmentURLs
        let totalCount = allURLs.count
        let batchSize = 6
        var completed = 0
        var batchStart = 0

        do {
            while batchStart < totalCount {
                try Task.checkCancellation()
                let batchEnd = min(batchStart + batchSize, totalCount)
                let batchCount = batchEnd - batchStart
                let batchURLs = Array(allURLs[batchStart..<batchEnd])

                let indexedParts: [(Int, Data)] = try await withThrowingTaskGroup(of: (Int, Data).self) { group in
                    for (offset, segURL) in batchURLs.enumerated() {
                        group.addTask {
                            var segReq = URLRequest(url: segURL)
                            segReq.timeoutInterval = 15
                            for (k, v) in headers { segReq.setValue(v, forHTTPHeaderField: k) }
                            let (segData, segResp) = try await URLSession.shared.data(for: segReq)
                            guard let segHTTP = segResp as? HTTPURLResponse,
                                  (200..<300).contains(segHTTP.statusCode),
                                  !segData.isEmpty else {
                                throw URLError(.badServerResponse)
                            }
                            return (offset, segData)
                        }
                    }

                    var collected: [(Int, Data)] = []
                    collected.reserveCapacity(batchCount)
                    for try await pair in group {
                        collected.append(pair)
                    }
                    return collected
                }

                guard let orderedChunks = assembleOrderedSegmentBatch(indexedParts, expectedCount: batchCount) else {
                    throw URLError(.badServerResponse)
                }
                for chunk in orderedChunks {
                    try handle.write(contentsOf: chunk)
                }
                completed += batchCount
                onProgress(completed, totalCount)
                batchStart = batchEnd
            }
        } catch {
            try? FileManager.default.removeItem(at: rawTempURL)
            throw error
        }
        return rawTempURL
    }

    private func downloadHLSAndVerifyFullLengthAudio(
        candidate: ResolvedAudioStreamCandidate,
        for track: UniversalTrack
    ) async throws -> (relativePath: String, fileSize: Int64) {
        var req = URLRequest(url: candidate.url)
        req.timeoutInterval = 20
        for (k, v) in candidate.headers { req.setValue(v, forHTTPHeaderField: k) }
        let (manifestData, manifestResp) = try await URLSession.shared.data(for: req)
        guard let http = manifestResp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let manifestText = String(data: manifestData, encoding: .utf8) else {
            throw URLError(.badServerResponse)
        }

        let audioPlaylistURL = Self.parseHLSMasterAudioPlaylistURL(from: manifestText, baseURL: candidate.url) ?? candidate.url

        let safeBase = Self.sanitizedFilenameBase(for: track.id)
        let tempM4A = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeBase)_hls_\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tempM4A) }

        updateTask(id: track.id) { $0.progress = max($0.progress, 0.25) }

        // Attempt 1: Native CoreMedia HLS -> M4A export (zero manual segment overhead!)
        var exported = await Self.extractAudioOnlyM4A(from: audioPlaylistURL, headers: candidate.headers, to: tempM4A)

        // Attempt 2: Pure-Swift HLS media segment download + local remux into clean .m4a
        if !exported {
            let trackID = track.id
            let rawSegFile = try await Self.downloadHLSSegmentsToTempFile(
                mediaPlaylistURL: audioPlaylistURL,
                headers: candidate.headers
            ) { [weak self] done, total in
                let ratio = 0.25 + 0.65 * (Double(done) / Double(max(total, 1)))
                Task { @MainActor [weak self] in
                    self?.updateTask(id: trackID) { $0.progress = max($0.progress, ratio) }
                }
            }
            defer { try? FileManager.default.removeItem(at: rawSegFile) }
            exported = await Self.extractAudioOnlyM4A(from: rawSegFile, to: tempM4A)
        }

        guard exported && fileManager.fileExists(atPath: tempM4A.path) else {
            throw URLError(.cannotDecodeContentData)
        }

        let size = (try? fileManager.attributesOfItem(atPath: tempM4A.path)[.size] as? Int64) ?? 0
        guard size >= 50_000 else {
            throw URLError(.dataLengthExceedsMaximum)
        }

        let asset = AVURLAsset(url: tempM4A)
        let (isPlayable, loadedDuration) = try await asset.load(.isPlayable, .duration)
        let actualDuration = loadedDuration.seconds
        guard isPlayable,
              Self.isFullLengthDurationValid(actualDuration: actualDuration, expectedTrackDuration: track.duration) else {
            throw NSError(
                domain: "AuraMusicOffline",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "Отклонён неполный файл (\(Int(actualDuration.isFinite ? actualDuration : 0)) сек) — требуется полная песня."]
            )
        }

        let relativePath = "\(downloadsDirectoryName)/\(safeBase).m4a"
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let destinationURL = docs.appendingPathComponent(relativePath)
        try? fileManager.removeItem(at: destinationURL)
        try fileManager.moveItem(at: tempM4A, to: destinationURL)
        let finalSize = (try? fileManager.attributesOfItem(atPath: destinationURL.path)[.size] as? Int64) ?? size
        return (relativePath, finalSize)
    }

    nonisolated private static func sanitizedFilenameBase(for trackID: String) -> String {
        let replaced = trackID
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: "?", with: "_")
            .replacingOccurrences(of: "&", with: "_")
            .replacingOccurrences(of: "=", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        return replaced.isEmpty ? UUID().uuidString : replaced
    }

    private func downloadAndVerifyFullLengthAudio(
        candidate: ResolvedAudioStreamCandidate,
        for track: UniversalTrack
    ) async throws -> (relativePath: String, fileSize: Int64) {
        var request = URLRequest(url: candidate.url)
        request.timeoutInterval = 90
        for (key, value) in candidate.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let isMP3Hint = candidate.mimeType.contains("mpeg") || candidate.url.pathExtension.lowercased() == "mp3"
        let isVideoHint = candidate.isProgressiveMP4 || candidate.mimeType.contains("video/mp4")
        let tempExt = isMP3Hint ? "mp3" : (isVideoHint ? "mp4" : "m4a")

        let safeBase = Self.sanitizedFilenameBase(for: track.id)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(safeBase)_\(UUID().uuidString).\(tempExt)")

        let trackID = track.id
        let downloaded = try await NativeAudioFileDownloader.download(request: request, to: tempURL) { [weak self] written, expected in
            let ratio: Double = expected > 0
                ? 0.15 + 0.75 * min(1.0, Double(written) / Double(expected))
                : min(0.86, 0.20 + Double(written) / 6_000_000.0)
            Task { @MainActor [weak self] in
                self?.updateTask(id: trackID) {
                    $0.progress = max($0.progress, ratio)
                    $0.fileSizeBytes = written
                }
            }
        }

        let writtenBytes = downloaded.fileSize
        // Reject tiny/corrupt error payloads (< 50 KB)
        guard writtenBytes >= 50_000 else {
            try? FileManager.default.removeItem(at: tempURL)
            throw URLError(.dataLengthExceedsMaximum)
        }

        // Verify real playability & FULL-LENGTH duration via AVURLAsset (strictly rejects 30s previews / ad clips!)
        let asset = AVURLAsset(url: tempURL)
        let (isPlayable, loadedDuration, allTracks) = try await asset.load(.isPlayable, .duration, .tracks)
        let actualDuration = loadedDuration.seconds
        guard isPlayable,
              Self.isFullLengthDurationValid(actualDuration: actualDuration, expectedTrackDuration: track.duration) else {
            try? FileManager.default.removeItem(at: tempURL)
            throw NSError(
                domain: "AuraMusicOffline",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "Отклонён неполный файл (\(Int(actualDuration.isFinite ? actualDuration : 0)) сек) — требуется полная песня."]
            )
        }

        let isMP3 = isMP3Hint || downloaded.mimeType.contains("mpeg")
        let hasVideoTrack = allTracks.contains { $0.mediaType == .video }
        let finalExt = isMP3 ? "mp3" : "m4a"
        let relativePath = "\(downloadsDirectoryName)/\(safeBase).\(finalExt)"
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
        let destinationURL = docs.appendingPathComponent(relativePath)
        try? fileManager.removeItem(at: destinationURL)

        if hasVideoTrack {
            // Strip video track locally on-device into compact lossless .m4a audio (~2.5–4 MB instead of 10+ MB!)
            updateTask(id: track.id) { $0.progress = 0.93 }
            let extractedM4A = await Self.extractAudioOnlyM4A(from: tempURL, to: destinationURL)
            if extractedM4A && fileManager.fileExists(atPath: destinationURL.path) {
                try? FileManager.default.removeItem(at: tempURL)
                let finalSize = (try? fileManager.attributesOfItem(atPath: destinationURL.path)[.size] as? Int64) ?? writtenBytes
                return (relativePath, finalSize)
            }
            // Fallback: keep progressive MP4 directly if export wasn't supported (AVPlayer still plays it audio-only!)
            let mp4Relative = "\(downloadsDirectoryName)/\(safeBase).mp4"
            let mp4Dest = docs.appendingPathComponent(mp4Relative)
            try? fileManager.removeItem(at: mp4Dest)
            try fileManager.moveItem(at: tempURL, to: mp4Dest)
            let finalSize = (try? fileManager.attributesOfItem(atPath: mp4Dest.path)[.size] as? Int64) ?? writtenBytes
            return (mp4Relative, finalSize)
        } else {
            try fileManager.moveItem(at: tempURL, to: destinationURL)
            let finalSize = (try? fileManager.attributesOfItem(atPath: destinationURL.path)[.size] as? Int64) ?? writtenBytes
            return (relativePath, finalSize)
        }
    }

    public func pauseDownload(trackID: String) {
        activeSwiftTasks[trackID]?.cancel()
        activeSwiftTasks.removeValue(forKey: trackID)
        pendingTracksQueue.removeAll { $0.id == trackID }
        updateTask(id: trackID) {
            $0.state = .paused
        }
        pumpDownloadQueue()
    }

    public func resumeDownload(trackID: String) {
        guard let item = tasks.first(where: { $0.id == trackID }) else { return }
        updateTask(id: trackID) {
            $0.state = .queued
            $0.errorMessage = nil
        }
        if !pendingTracksQueue.contains(where: { $0.id == trackID }) {
            pendingTracksQueue.append(item.track)
        }
        pumpDownloadQueue()
    }

    public func removeDownload(trackID: String) {
        activeSwiftTasks[trackID]?.cancel()
        activeSwiftTasks.removeValue(forKey: trackID)
        pendingTracksQueue.removeAll { $0.id == trackID }

        if let item = tasks.first(where: { $0.id == trackID }),
           let rel = item.localRelativePath {
            let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first!
            let fileURL = docs.appendingPathComponent(rel)
            try? fileManager.removeItem(at: fileURL)
        }

        if let entity = PersistenceController.shared.libraryTracks.first(where: { $0.trackID == trackID }) {
            entity.localFileRelativePath = nil
            try? PersistenceController.shared.context.save()
            PersistenceController.shared.reloadAll()
        }

        tasks.removeAll { $0.id == trackID }
        recalculateStorageBytes()
        pumpDownloadQueue()
    }

    public func removeAllDownloads() {
        let ids = tasks.map(\.id)
        for id in ids {
            removeDownload(trackID: id)
        }
    }

    public func recalculateStorageBytes() {
        guard let enumerator = fileManager.enumerator(
            at: downloadsDirectoryURL,
            includingPropertiesForKeys: [.fileSizeKey]
        ) else {
            totalDownloadedBytes = 0
            return
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        totalDownloadedBytes = total
    }

    private func updateTask(id: String, mutation: (inout DownloadTaskItem) -> Void) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        mutation(&tasks[idx])
    }
}

// MARK: - Dedicated Downloads & Offline Storage View

public struct DownloadsManagementView: View {
    @ObservedObject var downloadManager: OfflineDownloadManager = .shared
    @ObservedObject var player: UniversalAudioPlayerEngine = .shared

    public init() {}

    private var formattedStorageUsed: String {
        ByteCountFormatter.string(fromByteCount: downloadManager.totalDownloadedBytes, countStyle: .file)
    }

    public var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(AuraTheme.accentPink.opacity(0.14))
                            .frame(width: 48, height: 48)
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(AuraTheme.accentPink)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Offline Audio Storage")
                            .font(.system(size: 16, weight: .semibold))
                        Text("\(downloadManager.tasks.filter { $0.state == .completed }.count) full tracks • \(formattedStorageUsed)")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if !downloadManager.tasks.isEmpty {
                        Button(role: .destructive) {
                            downloadManager.removeAllDownloads()
                        } label: {
                            Text("Clear All")
                                .font(.system(size: 13, weight: .semibold))
                        }
                    }
                }
                .padding(.vertical, 4)
            } footer: {
                Text("Скачанные треки сохраняются полностью вместе с синхронизированным текстом и обложкой. Даже при наличии интернета AuraMusic воспроизводит скачанный офлайн-файл мгновенно и без рекламы.")
            }

            if !downloadManager.tasks.isEmpty {
                Section("Download Queue & Offline Tracks") {
                    ForEach(downloadManager.tasks) { item in
                        HStack(spacing: 12) {
                            AuraArtworkView(url: PersistenceController.shared.effectiveArtworkURL(for: item.track), size: 48, cornerRadius: 8)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.track.title)
                                    .font(.system(size: 15, weight: .semibold))
                                    .lineLimit(1)
                                Text(item.track.artist)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)

                                if item.state == .downloading || item.state == .paused || item.state == .queued {
                                    ProgressView(value: item.progress)
                                        .tint(AuraTheme.accentPink)
                                } else if let err = item.errorMessage {
                                    Text(err)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.red)
                                        .lineLimit(2)
                                } else {
                                    HStack(spacing: 6) {
                                        if item.fileSizeBytes > 0 {
                                            Text(ByteCountFormatter.string(fromByteCount: item.fileSizeBytes, countStyle: .file))
                                                .font(.system(size: 11))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .fixedSize(horizontal: true, vertical: false)
                                        }
                                        if item.hasOfflineLyrics && !downloadManager.hasLyricsUpdateAvailable(for: item.track) {
                                            HStack(spacing: 3) {
                                                Image(systemName: "quote.bubble.fill")
                                                    .font(.system(size: 8.5, weight: .bold))
                                                Text("Текст сохранён")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .lineLimit(1)
                                            }
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: true, vertical: false)
                                        }
                                    }

                                    if downloadManager.hasLyricsUpdateAvailable(for: item.track) {
                                        Button {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            Task {
                                                await downloadManager.syncOfflineLyricsForTrack(item.track)
                                            }
                                        } label: {
                                            Label("Докачать обновлённую лирику", systemImage: "arrow.down.circle.fill")
                                                .font(.system(size: 11, weight: .bold))
                                                .foregroundStyle(AuraTheme.accentPink)
                                                .lineLimit(1)
                                        }
                                        .buttonStyle(.plain)
                                        .padding(.top, 2)
                                    }
                                }
                            }

                            Spacer()

                            switch item.state {
                            case .downloading:
                                Button {
                                    downloadManager.pauseDownload(trackID: item.id)
                                } label: {
                                    Image(systemName: "pause.circle.fill")
                                        .font(.system(size: 24))
                                        .foregroundStyle(AuraTheme.accentPink)
                                }
                                .buttonStyle(.plain)

                            case .paused, .queued:
                                Button {
                                    downloadManager.resumeDownload(trackID: item.id)
                                } label: {
                                    Image(systemName: "play.circle.fill")
                                        .font(.system(size: 24))
                                        .foregroundStyle(AuraTheme.accentPink)
                                }
                                .buttonStyle(.plain)

                            case .completed:
                                Button {
                                    var offlineTrack = item.track
                                    offlineTrack.localFileRelativePath = item.localRelativePath
                                    let allOffline = downloadManager.tasks
                                        .filter { $0.state == .completed }
                                        .map { task -> UniversalTrack in
                                            var t = task.track
                                            t.localFileRelativePath = task.localRelativePath
                                            return t
                                        }
                                    player.play(offlineTrack, queue: allOffline)
                                } label: {
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(AuraTheme.accentPink)
                                        .padding(8)
                                        .background(Circle().fill(AuraTheme.accentPink.opacity(0.14)))
                                }
                                .buttonStyle(.plain)

                            case .failed:
                                Button {
                                    downloadManager.resumeDownload(trackID: item.id)
                                } label: {
                                    Image(systemName: "arrow.clockwise.circle.fill")
                                        .font(.system(size: 24))
                                        .foregroundStyle(.orange)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                downloadManager.removeDownload(trackID: item.id)
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .contentMargins(.bottom, 88, for: .scrollContent)
        .navigationTitle("Downloaded")
    }
}
