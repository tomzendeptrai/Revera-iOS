// SPDX-License-Identifier: GPL-3.0-only
// Native Qobuz Lossless Provider (Hi-Res 24-bit/192kHz & CD 16-bit/44.1kHz FLAC via Qobuz account token or qobuz-rest-api endpoint).

import Foundation
import CryptoKit

public actor QobuzProvider {
    public static let defaultAppId = "798273057"
    public static let defaultAppSecret = "589be88e4538daea11f509d29e4a23b1"

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Native Qobuz Email/Password Sign-In

    public func signIn(email: String, password: String, appId: String = defaultAppId, appSecret: String = defaultAppSecret) async throws -> QobuzUserSession {
        let pwdMD5 = Insecure.MD5.hash(data: Data(password.utf8)).map { String(format: "%02x", $0) }.joined()
        let qEmail = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? email
        guard let url = URL(string: "https://www.qobuz.com/api.json/0.2/user/login?email=\(qEmail)&password=\(pwdMD5)&app_id=\(appId)") else {
            throw NSError(domain: "QobuzAuth", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid Qobuz URL"])
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue(appId, forHTTPHeaderField: "X-App-Id")
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["user_auth_token"] as? String, !token.isEmpty else {
            throw NSError(domain: "QobuzAuth", code: code, userInfo: [NSLocalizedDescriptionKey: "Qobuz sign-in failed (HTTP \(code))"])
        }
        return QobuzUserSession(userAuthToken: token, email: email, appId: appId, appSecret: appSecret)
    }

    // MARK: - Resolve Lossless Stream

    public func resolve(track: Track, config: LosslessConfigSnapshot) async -> (AudioStreamDescriptor?, String) {
        let hasUser = config.qobuzSession != nil
        let hasEndpoint = !config.qobuzEndpoint.isEmpty
        guard hasUser || hasEndpoint else {
            return (nil, "not-configured")
        }

        let appId = config.qobuzSession?.appId ?? Self.defaultAppId
        guard let qobuzTrackId = await findQobuzTrackId(
            track: track,
            appId: appId,
            userAuthToken: config.qobuzSession?.userAuthToken,
            customEndpoint: config.qobuzEndpoint,
            apiKey: config.qobuzApiKey
        ) else {
            return (nil, "not-found")
        }

        // Qobuz format_id: 27 = 24-bit/192kHz, 7 = 24-bit/96kHz, 6 = 16-bit/44.1kHz, 5 = MP3 320.
        let formats: [Int] = {
            switch config.quality {
            case .hiRes: return [27, 7, 6]
            case .lossless: return [6]
            case .high: return [5, 6]
            }
        }()

        // 1. Direct Qobuz signed getFileUrl with user's token
        if let user = config.qobuzSession {
            for fmt in formats {
                if let desc = await fetchSignedFileUrl(trackId: qobuzTrackId, formatId: fmt, session: user) {
                    return (desc, "found")
                }
            }
        }

        // 2. Custom qobuz-rest-api compatible endpoint
        if hasEndpoint {
            let base = config.qobuzEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            for fmt in formats {
                if let desc = await fetchCustomEndpoint(baseURL: base, trackId: qobuzTrackId, formatId: fmt, apiKey: config.qobuzApiKey) {
                    return (desc, "found")
                }
            }
        }

        return (nil, "stream-unavailable")
    }

    private func findQobuzTrackId(track: Track, appId: String, userAuthToken: String?, customEndpoint: String, apiKey: String) async -> Int64? {
        let base = customEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        // 1. Direct ISRC lookup on Eclipse Qobuz API (`/qobuz/tracks/find-by-isrc/{isrc}`).
        if !base.isEmpty, let isrc = track.isrc?.trimmingCharacters(in: .whitespacesAndNewlines), !isrc.isEmpty {
            let encIsrc = isrc.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? isrc
            if let url = URL(string: "\(base)/qobuz/tracks/find-by-isrc/\(encIsrc)") {
                var req = URLRequest(url: url)
                req.timeoutInterval = 8
                if !apiKey.isEmpty { req.setValue(apiKey, forHTTPHeaderField: "X-API-Key") }
                if let (data, resp) = try? await session.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let id = (json["id"] as? NSNumber)?.int64Value {
                    return id
                }
            }
        }

        let clean = LyricsParsers.cleanTitle(track.name)
        let folded = "\(clean) \(track.primaryArtist)".folding(options: .diacriticInsensitive, locale: .current)
        var seenQ = Set<String>()
        let queries = [
            track.isrc,
            "\(clean) \(track.primaryArtist)",
            folded
        ].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seenQ.insert($0).inserted }

        for q in queries {
            let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q

            // 2. Eclipse Qobuz & qobuz-rest-api search routes.
            if !base.isEmpty {
                for searchURLStr in [
                    "\(base)/qobuz/search/tracks?q=\(enc)&limit=8",
                    "\(base)/search?q=\(enc)&type=track&limit=8"
                ] {
                    guard let url = URL(string: searchURLStr) else { continue }
                    var req = URLRequest(url: url)
                    req.timeoutInterval = 8
                    if !apiKey.isEmpty { req.setValue(apiKey, forHTTPHeaderField: "X-API-Key") }
                    if let (data, resp) = try? await session.data(for: req),
                       (resp as? HTTPURLResponse)?.statusCode == 200,
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        let items = ((json["tracks"] as? [String: Any])?["items"] as? [[String: Any]])
                            ?? (json["tracks"] as? [[String: Any]])
                            ?? (json["items"] as? [[String: Any]]) ?? []
                        if let id = pickBestMatch(items: items, track: track) { return id }
                    }
                }
            }

            // 3. Official Qobuz catalog search when app_id / user token is valid.
            if let url = URL(string: "https://www.qobuz.com/api.json/0.2/track/search?query=\(enc)&limit=8&app_id=\(appId)") {
                var req = URLRequest(url: url)
                req.timeoutInterval = 8
                req.setValue(appId, forHTTPHeaderField: "X-App-Id")
                if let tok = userAuthToken, !tok.isEmpty { req.setValue(tok, forHTTPHeaderField: "X-User-Auth-Token") }
                if let (data, resp) = try? await session.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let items = (json["tracks"] as? [String: Any])?["items"] as? [[String: Any]],
                   let id = pickBestMatch(items: items, track: track) {
                    return id
                }
            }
        }
        return nil
    }

    private func pickBestMatch(items: [[String: Any]], track: Track) -> Int64? {
        if let isrc = track.isrc?.uppercased(), !isrc.isEmpty {
            if let exact = items.first(where: { ($0["isrc"] as? String)?.uppercased() == isrc }),
               let id = (exact["id"] as? NSNumber)?.int64Value {
                return id
            }
        }
        let targetTitle = LyricsParsers.cleanTitle(track.name)
        for item in items {
            let title = (item["title"] as? String) ?? ""
            let artist = ((item["performer"] as? [String: Any])?["name"] as? String)
                ?? (((item["album"] as? [String: Any])?["artist"] as? [String: Any])?["name"] as? String)
                ?? (item["artist"] as? String) ?? ""
            let durSec = (item["duration"] as? NSNumber)?.int64Value ?? 0
            if LyricsParsers.sameSong(candTitle: title, candArtist: artist, candDurationMs: durSec * 1000, title: targetTitle, artist: track.primaryArtist, durationMs: track.durationMs),
               let id = (item["id"] as? NSNumber)?.int64Value {
                return id
            }
        }
        return nil
    }

    private func fetchSignedFileUrl(trackId: Int64, formatId: Int, session user: QobuzUserSession) async -> AudioStreamDescriptor? {
        let ts = Int64(Date().timeIntervalSince1970)
        let sigRaw = "trackgetFileUrlformat_id\(formatId)intentstreamtrack_id\(trackId)\(ts)\(user.appSecret)"
        let sig = Insecure.MD5.hash(data: Data(sigRaw.utf8)).map { String(format: "%02x", $0) }.joined()
        let urlStr = "https://www.qobuz.com/api.json/0.2/track/getFileUrl?track_id=\(trackId)&format_id=\(formatId)&intent=stream&request_ts=\(ts)&request_sig=\(sig)&app_id=\(user.appId)"
        guard let url = URL(string: urlStr) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue(user.appId, forHTTPHeaderField: "X-App-Id")
        req.setValue(user.userAuthToken, forHTTPHeaderField: "X-User-Auth-Token")
        guard let (data, resp) = try? await self.session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Self.parseQobuzDownloadJSON(json, formatId: formatId)
    }

    private func fetchCustomEndpoint(baseURL: String, trackId: Int64, formatId: Int, apiKey: String) async -> AudioStreamDescriptor? {
        let candidates = [
            "\(baseURL)/qobuz/tracks/\(trackId)/file-url?format_id=\(formatId)",
            "\(baseURL)/download-url/\(trackId)?quality=\(formatId)",
            "\(baseURL)/api/download-music?track_id=\(trackId)&quality=\(formatId)"
        ]
        for urlStr in candidates {
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            if !apiKey.isEmpty { req.setValue(apiKey, forHTTPHeaderField: "X-API-Key") }
            guard let (data, resp) = try? await session.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let desc = Self.parseQobuzDownloadJSON(json, formatId: formatId) else { continue }
            return desc
        }
        return nil
    }

    public static func parseQobuzDownloadJSON(_ root: [String: Any], formatId: Int) -> AudioStreamDescriptor? {
        let nested = (root["data"] as? [String: Any]) ?? root
        guard let urlStr = (nested["url"] as? String) ?? (root["url"] as? String),
              let streamURL = URL(string: urlStr) else { return nil }
        let bitDepth = (nested["bit_depth"] as? NSNumber)?.intValue ?? (formatId >= 7 ? 24 : 16)
        var srDouble = (nested["sampling_rate"] as? NSNumber)?.doubleValue ?? (formatId == 27 ? 192.0 : (formatId == 7 ? 96.0 : 44.1))
        if srDouble > 0 && srDouble < 1000 { srDouble *= 1000.0 }
        let codec = formatId == 5 ? "mp3" : "flac"
        return AudioStreamDescriptor(
            url: streamURL,
            dashManifestBase64: nil,
            headers: [:],
            mimeType: codec == "flac" ? "audio/flac" : "audio/mpeg",
            codec: codec,
            bitDepth: codec == "flac" ? bitDepth : nil,
            sampleRate: Int(srDouble),
            sourceText: nil,
            providerId: "qobuz",
            providerName: "Qobuz",
            expiresAt: Date().addingTimeInterval(600)
        )
    }
}
