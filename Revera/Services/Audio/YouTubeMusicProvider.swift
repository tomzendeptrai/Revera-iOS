// SPDX-License-Identifier: GPL-3.0-only
// Built-in zero-config Ad-Free Full-Track Audio provider via YouTube Music InnerTube (Apple visionOS HLS + adaptive M4A fallback).
// Uses youtubei.googleapis.com VISIONOS 1.02 HLS manifest so AVPlayer plays 100% of the track without the 1-minute mobile range cap.

import Foundation

public actor YouTubeMusicProvider {
    private static let googleApiBase = "https://youtubei.googleapis.com/youtubei/v1/"
    private static let visionUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    private let session: URLSession
    private var cachedVisitor: (data: String, expiresAt: Date)?

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func resolveCandidates(track: Track) async -> ([AudioStreamDescriptor], String) {
        let cleanTitle = LyricsParsers.cleanTitle(track.name)
        let query = "\(cleanTitle) \(track.primaryArtist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return ([], "empty-query") }

        let targetSec = Int(track.durationMs / 1000)
        guard let videoId = await findYTMusicVideoId(query: query, targetDurationSec: targetSec) else {
            return ([], "not-found")
        }
        return await extractStreams(videoId: videoId, providerId: "ytmusic", providerName: "YouTube Music")
    }

    public func resolveYouTubeVideoCandidates(track: Track) async -> ([AudioStreamDescriptor], String) {
        let cleanTitle = LyricsParsers.cleanTitle(track.name)
        let query = "\(cleanTitle) \(track.primaryArtist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return ([], "empty-query") }

        let targetSec = Int(track.durationMs / 1000)
        guard let videoId = await findYouTubeWebVideoId(query: query, targetDurationSec: targetSec) else {
            return ([], "not-found")
        }
        return await extractStreams(videoId: videoId, providerId: "youtube", providerName: "YouTube")
    }

    private func extractStreams(videoId: String, providerId: String, providerName: String) async -> ([AudioStreamDescriptor], String) {
        let streams = await fetchVisionOSStreams(videoId: videoId, providerId: providerId, providerName: providerName)
        if !streams.isEmpty {
            return (streams, "found")
        }

        let fallback = await fetchIOSClientStreams(videoId: videoId, providerId: providerId, providerName: providerName)
        if fallback.isEmpty { return ([], "no-playable-format") }
        return (fallback, "found")
    }

    // MARK: - Search

    private func findYTMusicVideoId(query: String, targetDurationSec: Int) async -> String? {
        for params in ["EgWKAQIIAWoMEAMQBBAJEAoQBRAV", nil] as [String?] {
            var body: [String: Any] = [
                "context": [
                    "client": [
                        "clientName": "WEB_REMIX",
                        "clientVersion": "1.20251013.03.00",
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
            req.timeoutInterval = 6
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
            req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
            req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("1.20251013.03.00", forHTTPHeaderField: "X-YouTube-Client-Version")
            req.setValue(Self.visionUserAgent, forHTTPHeaderField: "User-Agent")

            if let (data, resp) = try? await session.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let root = try? JSONSerialization.jsonObject(with: data) {
                let candidates = Self.extractCandidates(from: root)
                if let best = Self.pickBestCandidate(candidates, targetDurationSec: targetDurationSec) {
                    return best
                }
            }
        }
        return nil
    }

    private func findYouTubeWebVideoId(query: String, targetDurationSec: Int) async -> String? {
        for searchQuery in ["\(query) official audio", query] {
            let webBody: [String: Any] = [
                "context": [
                    "client": [
                        "clientName": "WEB",
                        "clientVersion": "2.20251103.00.00",
                        "hl": "en",
                        "gl": "US"
                    ]
                ],
                "query": searchQuery
            ]
            guard let url = URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false"),
                  let payload = try? JSONSerialization.data(withJSONObject: webBody) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.httpBody = payload
            req.timeoutInterval = 6
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(Self.visionUserAgent, forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await session.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let root = try? JSONSerialization.jsonObject(with: data) {
                let candidates = Self.extractCandidates(from: root)
                if let best = Self.pickBestCandidate(candidates, targetDurationSec: targetDurationSec) {
                    return best
                }
            }
        }
        return nil
    }

    // MARK: - Apple visionOS Full-Track HLS Extractor (No 1-Minute Cutoff)

    private func visionClientContext(visitorData: String?) -> [String: Any] {
        var client: [String: Any] = [
            "clientName": "VISIONOS",
            "clientVersion": "1.02",
            "deviceMake": "Apple",
            "deviceModel": "RealityDevice17,1",
            "osName": "visionOS",
            "osVersion": "26.5.23O471",
            "platform": "MOBILE",
            "hl": "en",
            "gl": "US",
            "utcOffsetMinutes": 0
        ]
        if let visitorData, !visitorData.isEmpty {
            client["visitorData"] = visitorData
        }
        return client
    }

    private func obtainVisitorData() async -> String? {
        if let cached = cachedVisitor, cached.expiresAt > Date() {
            return cached.data
        }
        guard let url = URL(string: "\(Self.googleApiBase)visitor_id?prettyPrint=false"),
              let payload = try? JSONSerialization.data(withJSONObject: ["context": ["client": visionClientContext(visitorData: nil)]]) else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = payload
        req.timeoutInterval = 8
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.visionUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")

        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let vd = (json["responseContext"] as? [String: Any])?["visitorData"] as? String,
              !vd.isEmpty else {
            return nil
        }
        cachedVisitor = (vd, Date().addingTimeInterval(3300))
        return vd
    }

    private func fetchVisionOSStreams(videoId: String, providerId: String, providerName: String) async -> [AudioStreamDescriptor] {
        guard let vd = await obtainVisitorData() else { return [] }
        let tNonce = Self.randomNonce(12)
        let cpn = Self.randomNonce(16)
        guard let url = URL(string: "\(Self.googleApiBase)player?prettyPrint=false&id=\(videoId)&t=\(tNonce)") else {
            return []
        }
        let body: [String: Any] = [
            "context": ["client": visionClientContext(visitorData: vd)],
            "videoId": videoId,
            "cpn": cpn,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = payload
        req.timeoutInterval = 6
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(Self.visionUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")

        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streaming = root["streamingData"] as? [String: Any] else { return [] }

        let expireSec = Double(streaming["expiresInSeconds"] as? String ?? "1800") ?? 1800
        let exp = Date().addingTimeInterval(min(expireSec, 1800))
        var out: [AudioStreamDescriptor] = []

        // Primary: Native Apple HLS manifest (plays 100% of track from 0:00 to end in AVPlayer without any 1 MB cap!).
        if let hlsStr = streaming["hlsManifestUrl"] as? String, let hlsURL = URL(string: hlsStr) {
            if let audioOnlyHLS = await extractAudioOnlyHLSPlaylist(from: hlsURL) {
                out.append(AudioStreamDescriptor(
                    url: audioOnlyHLS,
                    dashManifestBase64: nil,
                    headers: [:],
                    mimeType: "application/x-mpegURL",
                    codec: "aac",
                    bitDepth: nil,
                    sampleRate: 44_100,
                    sourceText: "AAC · Full Track HLS",
                    providerId: providerId,
                    providerName: providerName,
                    expiresAt: exp
                ))
            }
            out.append(AudioStreamDescriptor(
                url: hlsURL,
                dashManifestBase64: nil,
                headers: [:],
                mimeType: "application/x-mpegURL",
                codec: "aac",
                bitDepth: nil,
                sampleRate: 44_100,
                sourceText: "HLS · Ad-Free",
                providerId: providerId,
                providerName: providerName,
                expiresAt: exp
            ))
        }

        // Secondary: adaptive audio/mp4 fallback.
        let adaptive = (streaming["adaptiveFormats"] as? [[String: Any]]) ?? []
        let mp4Audio = adaptive.filter {
            ($0["mimeType"] as? String ?? "").lowercased().hasPrefix("audio/mp4") && ($0["url"] as? String) != nil
        }.sorted {
            (($0["bitrate"] as? NSNumber)?.intValue ?? 0) > (($1["bitrate"] as? NSNumber)?.intValue ?? 0)
        }
        if let best = mp4Audio.first, let urlStr = best["url"] as? String, let streamURL = URL(string: urlStr) {
            let kbps = ((best["bitrate"] as? NSNumber)?.intValue ?? 128_000) / 1000
            let sr = Int(best["audioSampleRate"] as? String ?? "") ?? 44_100
            out.append(AudioStreamDescriptor(
                url: streamURL,
                dashManifestBase64: nil,
                headers: ["User-Agent": Self.visionUserAgent],
                mimeType: "audio/mp4",
                codec: "aac",
                bitDepth: nil,
                sampleRate: sr,
                sourceText: "AAC · \(kbps) kbps",
                providerId: providerId,
                providerName: providerName,
                expiresAt: exp
            ))
        }

        return out
    }

    /// Parses `#EXT-X-MEDIA:TYPE=AUDIO,...,URI="..."` out of YouTube's master HLS M3U8 so AVPlayer streams pure audio segments without video overhead.
    private func extractAudioOnlyHLSPlaylist(from masterURL: URL) async -> URL? {
        var req = URLRequest(url: masterURL)
        req.timeoutInterval = 6
        req.setValue(Self.visionUserAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let m3u8 = String(data: data, encoding: .utf8) else { return nil }

        var audioURIs: [String] = []
        for line in m3u8.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("#EXT-X-MEDIA:") else { continue }
            if trimmed.contains("hls_timedtext") || trimmed.contains("TYPE=SUBTITLES") { continue }
            if let r = trimmed.range(of: #"URI="([^"]+)""#, options: .regularExpression) {
                let match = String(trimmed[r])
                let uri = match.replacingOccurrences(of: "URI=\"", with: "").replacingOccurrences(of: "\"", with: "")
                if uri.hasPrefix("https://") {
                    audioURIs.append(uri)
                }
            }
        }
        // YouTube places higher-quality AAC (`234`) after HE-AAC (`233`).
        if let bestURI = audioURIs.last {
            return URL(string: bestURI)
        }
        return nil
    }

    private func fetchIOSClientStreams(videoId: String, providerId: String, providerName: String) async -> [AudioStreamDescriptor] {
        let ua = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)"
        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "IOS",
                    "clientVersion": "20.10.4",
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.3.2.22D82",
                    "hl": "en",
                    "gl": "US"
                ]
            ],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false"),
              let payload = try? JSONSerialization.data(withJSONObject: body) else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = payload
        req.timeoutInterval = 6
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(ua, forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streaming = root["streamingData"] as? [String: Any] else { return [] }

        let expireSec = Double(streaming["expiresInSeconds"] as? String ?? "1800") ?? 1800
        let exp = Date().addingTimeInterval(min(expireSec, 1800))
        var out: [AudioStreamDescriptor] = []

        if let hlsStr = streaming["hlsManifestUrl"] as? String, let hlsURL = URL(string: hlsStr) {
            out.append(AudioStreamDescriptor(
                url: hlsURL, dashManifestBase64: nil, headers: [:],
                mimeType: "application/x-mpegURL", codec: "aac", bitDepth: nil, sampleRate: 44_100,
                sourceText: "HLS · Ad-Free", providerId: providerId, providerName: providerName, expiresAt: exp
            ))
        }

        let adaptive = (streaming["adaptiveFormats"] as? [[String: Any]]) ?? []
        let mp4Audio = adaptive.filter {
            ($0["mimeType"] as? String ?? "").lowercased().hasPrefix("audio/mp4") && ($0["url"] as? String) != nil
        }.sorted {
            (($0["bitrate"] as? NSNumber)?.intValue ?? 0) > (($1["bitrate"] as? NSNumber)?.intValue ?? 0)
        }
        if let best = mp4Audio.first, let urlStr = best["url"] as? String, let streamURL = URL(string: urlStr) {
            let kbps = ((best["bitrate"] as? NSNumber)?.intValue ?? 128_000) / 1000
            let sr = Int(best["audioSampleRate"] as? String ?? "") ?? 44_100
            out.append(AudioStreamDescriptor(
                url: streamURL, dashManifestBase64: nil, headers: [:],
                mimeType: "audio/mp4", codec: "aac", bitDepth: nil, sampleRate: sr,
                sourceText: "AAC · \(kbps) kbps", providerId: providerId, providerName: providerName, expiresAt: exp
            ))
        }
        return out
    }

    private static func randomNonce(_ length: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        return String((0..<length).map { _ in chars.randomElement()! })
    }

    // MARK: - Candidate Parsing

    private struct Candidate {
        let videoId: String
        let durationSec: Int?
    }

    private static func extractCandidates(from json: Any) -> [Candidate] {
        var out: [Candidate] = []
        var seen = Set<String>()
        func walk(_ node: Any) {
            if let dict = node as? [String: Any] {
                for key in ["musicResponsiveListItemRenderer", "musicTwoColumnItemRenderer", "musicCardShelfRenderer", "videoRenderer"] {
                    if let renderer = dict[key] as? [String: Any] {
                        if let vid = findVideoId(in: renderer), !seen.contains(vid) {
                            seen.insert(vid)
                            out.append(Candidate(videoId: vid, durationSec: findDurationSeconds(in: renderer)))
                        }
                        return
                    }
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
            if let id = dict["videoId"] as? String, id.count == 11 { return id }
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
            if let text = dict["text"] as? String, let secs = parseClockSeconds(text) { return secs }
            if let text = dict["simpleText"] as? String, let secs = parseClockSeconds(text) { return secs }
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
        return nums.count == 2 ? (nums[0] * 60 + nums[1]) : (nums[0] * 3600 + nums[1] * 60 + nums[2])
    }

    private static func pickBestCandidate(_ list: [Candidate], targetDurationSec: Int) -> String? {
        guard !list.isEmpty else { return nil }
        guard targetDurationSec > 0 else { return list.first?.videoId }
        if let close = list.min(by: { a, b in
            let da = a.durationSec.map { abs($0 - targetDurationSec) } ?? 999
            let db = b.durationSec.map { abs($0 - targetDurationSec) } ?? 999
            return da < db
        }), let dur = close.durationSec, abs(dur - targetDurationSec) <= 18 {
            return close.videoId
        }
        return list.first?.videoId
    }
}
