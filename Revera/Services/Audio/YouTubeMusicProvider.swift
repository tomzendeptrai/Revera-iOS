// SPDX-License-Identifier: GPL-3.0-only
// Built-in zero-config Ad-Free Audio provider via YouTube Music InnerTube (IOS client -> direct AVPlayer M4A + HLS fallback, zero proxy overhead).

import Foundation

public actor YouTubeMusicProvider {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func resolveCandidates(track: Track) async -> ([AudioStreamDescriptor], String) {
        let cleanTitle = LyricsParsers.cleanTitle(track.name)
        let query = "\(cleanTitle) \(track.primaryArtist)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return ([], "empty-query") }

        let targetSec = Int(track.durationMs / 1000)
        guard let videoId = await findVideoId(query: query, targetDurationSec: targetSec) else {
            return ([], "not-found")
        }

        let streams = await fetchIOSClientStreams(videoId: videoId)
        if streams.isEmpty { return ([], "no-playable-format") }
        return (streams, "found")
    }

    private func findVideoId(query: String, targetDurationSec: Int) async -> String? {
        // 1. YouTube Music WEB_REMIX search (Songs filter first, then unfiltered).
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
            req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
            req.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
            req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("1.20251103.01.00", forHTTPHeaderField: "X-YouTube-Client-Version")
            req.setValue(SpotifyAuthManager.desktopUserAgent, forHTTPHeaderField: "User-Agent")

            if let (data, resp) = try? await session.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let root = try? JSONSerialization.jsonObject(with: data) {
                let candidates = Self.extractCandidates(from: root)
                if let best = Self.pickBestCandidate(candidates, targetDurationSec: targetDurationSec) {
                    return best
                }
            }
        }

        // 2. Fallback: standard YouTube WEB search ("<song> <artist> official audio").
        let webBody: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB",
                    "clientVersion": "2.20251103.00.00",
                    "hl": "en",
                    "gl": "US"
                ]
            ],
            "query": "\(query) official audio"
        ]
        if let url = URL(string: "https://www.youtube.com/youtubei/v1/search?prettyPrint=false"),
           let payload = try? JSONSerialization.data(withJSONObject: webBody) {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.httpBody = payload
            req.timeoutInterval = 10
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(SpotifyAuthManager.desktopUserAgent, forHTTPHeaderField: "User-Agent")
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

    private func fetchIOSClientStreams(videoId: String) async -> [AudioStreamDescriptor] {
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
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(ua, forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streaming = root["streamingData"] as? [String: Any] else { return [] }

        let expireSec = Double(streaming["expiresInSeconds"] as? String ?? "1800") ?? 1800
        let exp = Date().addingTimeInterval(min(expireSec, 1800))
        var out: [AudioStreamDescriptor] = []

        // Candidate 1: Direct audio/mp4 adaptive stream (highest bitrate first).
        // Pass empty headers so AVPlayer plays natively without any proxy/HEAD-403 issue!
        let adaptive = (streaming["adaptiveFormats"] as? [[String: Any]]) ?? []
        let mp4Audio = adaptive.filter { fmt in
            let mime = (fmt["mimeType"] as? String ?? "").lowercased()
            return mime.hasPrefix("audio/mp4") && (fmt["url"] as? String) != nil
        }.sorted {
            (($0["bitrate"] as? NSNumber)?.intValue ?? 0) > (($1["bitrate"] as? NSNumber)?.intValue ?? 0)
        }

        for best in mp4Audio.prefix(2) {
            if let urlStr = best["url"] as? String, let streamURL = URL(string: urlStr) {
                let kbps = ((best["bitrate"] as? NSNumber)?.intValue ?? 128_000) / 1000
                let sr = Int(best["audioSampleRate"] as? String ?? "") ?? 44_100
                out.append(AudioStreamDescriptor(
                    url: streamURL,
                    dashManifestBase64: nil,
                    headers: [:],
                    mimeType: "audio/mp4",
                    codec: "aac",
                    bitDepth: nil,
                    sampleRate: sr,
                    sourceText: "AAC · \(kbps) kbps · Ad-Free",
                    providerId: "ytmusic",
                    providerName: "YouTube Music",
                    expiresAt: exp
                ))
            }
        }

        // Candidate 2: Native Apple HLS manifest fallback (100% natively supported by AVPlayer).
        if let hlsStr = streaming["hlsManifestUrl"] as? String, let hlsURL = URL(string: hlsStr) {
            out.append(AudioStreamDescriptor(
                url: hlsURL,
                dashManifestBase64: nil,
                headers: [:],
                mimeType: "application/x-mpegURL",
                codec: "aac",
                bitDepth: nil,
                sampleRate: 44_100,
                sourceText: "HLS · Ad-Free",
                providerId: "ytmusic",
                providerName: "YouTube Music",
                expiresAt: exp
            ))
        }

        // Candidate 3: Progressive MP4 fallback (itag 18) if adaptive audio fails on older iOS.
        let progressive = (streaming["formats"] as? [[String: Any]]) ?? []
        if let prog = progressive.first(where: { ($0["mimeType"] as? String ?? "").lowercased().hasPrefix("video/mp4") && ($0["url"] as? String) != nil }),
           let urlStr = prog["url"] as? String, let progURL = URL(string: urlStr) {
            out.append(AudioStreamDescriptor(
                url: progURL,
                dashManifestBase64: nil,
                headers: [:],
                mimeType: "video/mp4",
                codec: "aac",
                bitDepth: nil,
                sampleRate: 44_100,
                sourceText: "MP4 · Ad-Free",
                providerId: "ytmusic",
                providerName: "YouTube Music",
                expiresAt: exp
            ))
        }
        return out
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
