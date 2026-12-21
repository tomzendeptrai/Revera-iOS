// SPDX-License-Identifier: GPL-3.0-only
// Resolves playable audio streams: lossless audio-source extensions first (in user order), then ad-free YouTube Music InnerTube fallback.

import Foundation

public actor AdFreeAudioResolver {
    private let spotify: SpotifyClient
    private let extensions: ExtensionManager
    private let session: URLSession
    private var cache: [String: AudioStreamDescriptor] = [:]

    public init(spotify: SpotifyClient, extensions: ExtensionManager, session: URLSession = .shared) {
        self.spotify = spotify
        self.extensions = extensions
        self.session = session
    }

    public func clearCache(for trackUri: String? = nil) {
        if let uri = trackUri { cache.removeValue(forKey: uri) }
        else { cache.removeAll() }
    }

    public func resolve(track: Track, ahead: Bool = false) async -> (descriptor: AudioStreamDescriptor?, attempts: [SourceAttemptLog]) {
        if let cached = cache[track.uri], cached.expiresAt.map({ $0 > Date().addingTimeInterval(15) }) ?? true {
            return (cached, [SourceAttemptLog(sourceName: cached.providerName, outcome: "cached", elapsedMs: 0, detail: cached.qualityLine)])
        }

        var enrichedTrack = track
        if enrichedTrack.isrc == nil && track.uri.hasPrefix("spotify:track:") {
            enrichedTrack.isrc = await spotify.isrc(forTrackUri: track.uri)
        }

        var attempts: [SourceAttemptLog] = []

        // 1. Ask enabled audio-source extensions in user's configured order (e.g. lossless FLAC / Hi-Res extensions).
        let activeExts = await MainActor.run { extensions.audioSourceExtensions }
        for ext in activeExts {
            guard let worker = await MainActor.run(body: { extensions.worker(for: ext.id) }) else { continue }
            let t0 = Date()
            let (desc, outcome) = await worker.callAudioSource(track: enrichedTrack, ahead: ahead)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            attempts.append(SourceAttemptLog(
                sourceName: ext.manifest.name,
                outcome: outcome ?? (desc != nil ? "found" : "not-found"),
                elapsedMs: ms,
                detail: desc?.qualityLine
            ))
            if let desc {
                cache[track.uri] = desc
                return (desc, attempts)
            }
        }

        // 2. Built-in Ad-Free Audio fallback via YouTube Music / InnerTube (direct AAC/M4A stream, zero ads).
        let t0 = Date()
        if let ytm = await resolveYouTubeMusicAdFree(track: enrichedTrack) {
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            attempts.append(SourceAttemptLog(sourceName: "Ad-Free Stream", outcome: "found", elapsedMs: ms, detail: ytm.qualityLine))
            cache[track.uri] = ytm
            return (ytm, attempts)
        } else {
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            attempts.append(SourceAttemptLog(sourceName: "Ad-Free Stream", outcome: "not-found", elapsedMs: ms, detail: nil))
        }

        return (nil, attempts)
    }

    // MARK: - YouTube Music InnerTube Ad-Free Resolver

    private func resolveYouTubeMusicAdFree(track: Track) async -> AudioStreamDescriptor? {
        let query = "\(track.name) \(track.primaryArtist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty,
              let videoId = await searchYouTubeMusicVideoId(query: query, targetDurationSec: Int(track.durationMs / 1000)) else {
            return nil
        }
        // Try IOS client first (returns direct M4A/AAC audio-only adaptive streams with no signature cipher & zero ads),
        // then fall back to ANDROID_VR.
        if let stream = await fetchInnerTubeAudio(videoId: videoId, client: .ios) {
            return stream
        }
        return await fetchInnerTubeAudio(videoId: videoId, client: .androidVR)
    }

    private func searchYouTubeMusicVideoId(query: String, targetDurationSec: Int) async -> String? {
        // Songs filter params ("EgWKAQIIAWoMEAMQBBAJEAoQBRAV") finds official Topic / YTM song tracks first.
        for params in ["EgWKAQIIAWoMEAMQBBAJEAoQBRAV", nil] as [String?] {
            var body: [String: Any] = [
                "context": [
                    "client": [
                        "clientName": "WEB_REMIX",
                        "clientVersion": "1.20251103.01.00",
                        "hl": "en",
                        "gl": "US"
                    ]
                ],
                "query": query
            ]
            if let params { body["params"] = params }

            guard let url = URL(string: "https://music.youtube.com/youtubei/v1/search?prettyPrint=false"),
                  let payload = try? JSONSerialization.data(withJSONObject: body) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.httpBody = payload
            req.timeoutInterval = 12
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
            req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
            req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("1.20251103.01.00", forHTTPHeaderField: "X-YouTube-Client-Version")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")

            guard let (data, resp) = try? await session.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) else { continue }

            let candidates = Self.extractYTMCandidates(from: root)
            if let best = Self.pickBestCandidate(candidates, targetDurationSec: targetDurationSec) {
                return best
            }
        }
        return nil
    }

    private struct YTMCandidate {
        let videoId: String
        let durationSec: Int?
    }

    private static func extractYTMCandidates(from json: Any) -> [YTMCandidate] {
        var out: [YTMCandidate] = []
        var seen = Set<String>()
        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                if let renderer = dict["musicResponsiveListItemRenderer"] as? [String: Any] {
                    if let vid = findVideoId(in: renderer), !seen.contains(vid) {
                        seen.insert(vid)
                        let dur = findDurationSeconds(in: renderer)
                        out.append(YTMCandidate(videoId: vid, durationSec: dur))
                    }
                    return
                }
                for (_, v) in dict { walk(v) }
            } else if let arr = node as? [Any] {
                for item in arr { walk(item) }
            }
        }
        walk(json)
        return out
    }

    private static func findVideoId(in node: Any) -> String? {
        if let dict = node as? [String: Any] {
            if let watch = dict["watchEndpoint"] as? [String: Any], let id = watch["videoId"] as? String, id.count == 11 {
                return id
            }
            for (_, v) in dict {
                if let found = findVideoId(in: v) { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findVideoId(in: item) { return found }
            }
        }
        return nil
    }

    private static func findDurationSeconds(in node: Any) -> Int? {
        if let dict = node as? [String: Any] {
            if let text = dict["text"] as? String, let secs = parseClockSeconds(text) {
                return secs
            }
            for (_, v) in dict {
                if let found = findDurationSeconds(in: v) { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                if let found = findDurationSeconds(in: item) { return found }
            }
        }
        return nil
    }

    private static func parseClockSeconds(_ s: String) -> Int? {
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let nums = parts.compactMap { Int($0) }
        guard nums.count == parts.count else { return nil }
        if nums.count == 2 { return nums[0] * 60 + nums[1] }
        return nums[0] * 3600 + nums[1] * 60 + nums[2]
    }

    private static func pickBestCandidate(_ list: [YTMCandidate], targetDurationSec: Int) -> String? {
        guard !list.isEmpty else { return nil }
        guard targetDurationSec > 0 else { return list.first?.videoId }
        if let close = list.min(by: { a, b in
            let da = a.durationSec.map { abs($0 - targetDurationSec) } ?? 999
            let db = b.durationSec.map { abs($0 - targetDurationSec) } ?? 999
            return da < db
        }), let dur = close.durationSec, abs(dur - targetDurationSec) <= 15 {
            return close.videoId
        }
        return list.first?.videoId
    }

    private enum InnerTubeClientKind { case ios, androidVR }

    private func fetchInnerTubeAudio(videoId: String, client: InnerTubeClientKind) async -> AudioStreamDescriptor? {
        let clientObj: [String: Any]
        let ua: String
        switch client {
        case .ios:
            clientObj = [
                "clientName": "IOS",
                "clientVersion": "20.10.4",
                "deviceMake": "Apple",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "18.3.2.22D82",
                "hl": "en",
                "gl": "US"
            ]
            ua = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)"
        case .androidVR:
            clientObj = [
                "clientName": "ANDROID_VR",
                "clientVersion": "1.62.27",
                "deviceMake": "Oculus",
                "deviceModel": "Quest 3",
                "osName": "Android",
                "osVersion": "12L",
                "hl": "en",
                "gl": "US"
            ]
            ua = "com.google.android.apps.youtube.vr.oculus/1.62.27 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip"
        }

        let body: [String: Any] = [
            "context": ["client": clientObj],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"),
              let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = payload
        req.timeoutInterval = 14
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(ua, forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streaming = root["streamingData"] as? [String: Any] else { return nil }

        let adaptive = (streaming["adaptiveFormats"] as? [[String: Any]]) ?? []
        let mp4Audio = adaptive.filter { fmt in
            let mime = (fmt["mimeType"] as? String ?? "").lowercased()
            return mime.hasPrefix("audio/mp4") && (fmt["url"] as? String) != nil
        }.sorted {
            (($0["bitrate"] as? NSNumber)?.intValue ?? 0) > (($1["bitrate"] as? NSNumber)?.intValue ?? 0)
        }

        if let best = mp4Audio.first, let urlStr = best["url"] as? String, let streamURL = URL(string: urlStr) {
            let bitrateKbps = ((best["bitrate"] as? NSNumber)?.intValue ?? 128_000) / 1000
            let sr = Int(best["audioSampleRate"] as? String ?? "") ?? 44_100
            let expireSec = Double(streaming["expiresInSeconds"] as? String ?? "1800") ?? 1800
            return AudioStreamDescriptor(
                url: streamURL,
                dashManifestBase64: nil,
                headers: ["User-Agent": ua],
                mimeType: "audio/mp4",
                codec: "aac",
                bitDepth: nil,
                sampleRate: sr,
                sourceText: "AAC · \(bitrateKbps) kbps · Ad-Free",
                providerId: nil,
                providerName: "Revera Ad-Free",
                expiresAt: Date().addingTimeInterval(min(expireSec, 1800)),
                transform: nil
            )
        }

        // Fallback to HLS manifest URL (natively playable by iOS AVPlayer, zero ads).
        if let hlsStr = streaming["hlsManifestUrl"] as? String, let hlsURL = URL(string: hlsStr) {
            return AudioStreamDescriptor(
                url: hlsURL,
                dashManifestBase64: nil,
                headers: ["User-Agent": ua],
                mimeType: "application/x-mpegURL",
                codec: "aac",
                bitDepth: nil,
                sampleRate: 44_100,
                sourceText: "HLS · Ad-Free",
                providerId: nil,
                providerName: "Revera Ad-Free",
                expiresAt: Date().addingTimeInterval(1500),
                transform: nil
            )
        }
        return nil
    }
}
