// SPDX-License-Identifier: GPL-3.0-only
// Native Tidal Lossless Provider (Hi-Res 24-bit/192kHz & CD 16-bit/44.1kHz FLAC via Tidal OAuth or hifi-api compatible endpoint).
// Derived in part from Mornye tidal-web (LGPL-3.0) & Monochrome.

import Foundation

public struct TidalDeviceAuthPrompt: Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURL: String
    public let intervalSeconds: Int
}

public actor TidalProvider {
    private static let clientId = "txNoH4kkV41MfH25"
    private static let clientSecret = "dQjy0MinCEvxi1O4UmxvxWnDjt4cgHBPw8ll6nYBk98="
    private static let deviceClientId = "zU4XHVVkc2tDPo4t"
    private static let deviceClientSecret = "VJKhDFqJPqvsPVNBV6ukXTJmwlvbttP7wlMlrc72se4="

    private let session: URLSession
    private var appBearer: (token: String, expiresAt: Date)?

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Device OAuth Sign-In (for user's own Tidal HiFi account)

    public func startDeviceLogin() async throws -> TidalDeviceAuthPrompt {
        var req = URLRequest(url: URL(string: "https://auth.tidal.com/v1/oauth2/device_authorization")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = "client_id=\(Self.deviceClientId)&scope=r_usr+w_usr+w_sub".data(using: .utf8)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let deviceCode = json["deviceCode"] as? String,
              let userCode = json["userCode"] as? String else {
            throw NSError(domain: "TidalAuth", code: code, userInfo: [NSLocalizedDescriptionKey: "Tidal device auth failed (HTTP \(code))"])
        }
        let uri = (json["verificationUriComplete"] as? String) ?? (json["verificationUri"] as? String) ?? "https://link.tidal.com"
        let fullURL = uri.hasPrefix("http") ? uri : "https://\(uri)"
        let interval = (json["interval"] as? NSNumber)?.intValue ?? 3
        return TidalDeviceAuthPrompt(deviceCode: deviceCode, userCode: userCode, verificationURL: fullURL, intervalSeconds: max(2, interval))
    }

    public func pollDeviceLogin(deviceCode: String) async throws -> TidalUserSession? {
        var req = URLRequest(url: URL(string: "https://auth.tidal.com/v1/oauth2/token")!)
        req.httpMethod = "POST"
        let basic = Data("\(Self.deviceClientId):\(Self.deviceClientSecret)".utf8).base64EncodedString()
        req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = "client_id=\(Self.deviceClientId)&device_code=\(deviceCode)&grant_type=urn:ietf:params:oauth:grant-type:device_code&scope=r_usr+w_usr+w_sub"
        req.httpBody = body.data(using: .utf8)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else {
            return nil
        }
        let refresh = json["refresh_token"] as? String
        let ttl = (json["expires_in"] as? NSNumber)?.int64Value ?? 86_400
        let user = json["user"] as? [String: Any]
        let country = (user?["countryCode"] as? String) ?? "US"
        let username = (user?["username"] as? String) ?? (user?["email"] as? String)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        return TidalUserSession(
            accessToken: access,
            refreshToken: refresh,
            expiresAtMs: nowMs + ttl * 1000,
            countryCode: country,
            userName: username
        )
    }

    // MARK: - Resolve Lossless Stream

    public func resolve(track: Track, config: LosslessConfigSnapshot) async -> (AudioStreamDescriptor?, String) {
        let hasUserToken = config.tidalSession != nil
        let hasCustomEndpoint = !config.tidalEndpoint.isEmpty
        guard hasUserToken || hasCustomEndpoint else {
            return (nil, "not-configured")
        }

        let country = config.tidalSession?.countryCode ?? "US"
        guard let tidalId = await findTidalTrackId(track: track, countryCode: country, customEndpoint: config.tidalEndpoint) else {
            return (nil, "not-found")
        }

        let qualities: [String] = {
            switch config.quality {
            case .hiRes: return ["HI_RES_LOSSLESS", "LOSSLESS", "HIGH"]
            case .lossless: return ["LOSSLESS", "HIGH"]
            case .high: return ["HIGH"]
            }
        }()

        // 1. Direct Tidal OAuth playbackinfopostpaywall
        if let userSession = config.tidalSession {
            let activeToken = await validUserAccessToken(userSession) ?? userSession.accessToken
            for q in qualities {
                if let desc = await fetchPlaybackInfo(trackId: tidalId, quality: q, countryCode: country, bearer: activeToken) {
                    return (desc, "found")
                }
            }
        }

        // 2. User-configured hifi-api compatible server (GET {base}/track/?id={id}&quality=...)
        if hasCustomEndpoint {
            let base = config.tidalEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            for q in qualities {
                if let desc = await fetchHiFiMirror(baseURL: base, trackId: tidalId, quality: q) {
                    return (desc, "found")
                }
            }
        }

        return (nil, "stream-unavailable")
    }

    // MARK: - Catalog Matching (ISRC first, then Title + Artist + Duration)

    private func findTidalTrackId(track: Track, countryCode: String, customEndpoint: String) async -> Int64? {
        // Prefer official Tidal v1 search with client_credentials bearer (verified live!).
        if let token = await catalogBearerToken() {
            let cleanTitle = LyricsParsers.cleanTitle(track.name)
            let q = "\(cleanTitle) \(track.primaryArtist)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if let url = URL(string: "https://api.tidal.com/v1/search/tracks?query=\(q)&limit=10&countryCode=\(countryCode)") {
                var req = URLRequest(url: url)
                req.timeoutInterval = 8
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                if let (data, resp) = try? await session.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let items = json["items"] as? [[String: Any]],
                   let matched = pickBestMatch(items: items, track: track) {
                    return matched
                }
            }
        }

        // Fallback: search via custom hifi-api endpoint if provided.
        if !customEndpoint.isEmpty {
            let base = customEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let isrc = track.isrc, !isrc.isEmpty,
               let url = URL(string: "\(base)/search/?i=\(isrc)"),
               let (data, resp) = try? await session.data(from: url),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let items = ((json["data"] as? [String: Any])?["items"] as? [[String: Any]]) ?? (json["items"] as? [[String: Any]]) ?? []
                if let id = pickBestMatch(items: items, track: track) { return id }
            }
            let q = "\(track.name) \(track.primaryArtist)".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if let url = URL(string: "\(base)/search/?s=\(q)"),
               let (data, resp) = try? await session.data(from: url),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let items = ((json["data"] as? [String: Any])?["items"] as? [[String: Any]]) ?? (json["items"] as? [[String: Any]]) ?? []
                if let id = pickBestMatch(items: items, track: track) { return id }
            }
        }
        return nil
    }

    private func pickBestMatch(items: [[String: Any]], track: Track) -> Int64? {
        if let isrc = track.isrc?.uppercased(), !isrc.isEmpty {
            if let exact = items.first(where: { (($0["isrc"] as? String)?.uppercased() == isrc) }),
               let id = (exact["id"] as? NSNumber)?.int64Value {
                return id
            }
        }
        let targetTitle = LyricsParsers.cleanTitle(track.name)
        let targetArtist = track.primaryArtist
        let targetMs = track.durationMs
        for item in items {
            let title = (item["title"] as? String) ?? ""
            let artist = ((item["artist"] as? [String: Any])?["name"] as? String)
                ?? ((item["artists"] as? [[String: Any]])?.first?["name"] as? String) ?? ""
            let durSec = (item["duration"] as? NSNumber)?.int64Value ?? 0
            if LyricsParsers.sameSong(candTitle: title, candArtist: artist, candDurationMs: durSec * 1000, title: targetTitle, artist: targetArtist, durationMs: targetMs),
               let id = (item["id"] as? NSNumber)?.int64Value {
                return id
            }
        }
        return nil
    }

    private func catalogBearerToken() async -> String? {
        if let cached = appBearer, cached.expiresAt > Date().addingTimeInterval(60) {
            return cached.token
        }
        var req = URLRequest(url: URL(string: "https://auth.tidal.com/v1/oauth2/token")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        let basic = Data("\(Self.clientId):\(Self.clientSecret)".utf8).base64EncodedString()
        req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = "grant_type=client_credentials".data(using: .utf8)
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String else { return nil }
        let ttl = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        appBearer = (token, Date().addingTimeInterval(ttl))
        return token
    }

    private func validUserAccessToken(_ user: TidalUserSession) async -> String? {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        if user.expiresAtMs - nowMs > 120_000 { return user.accessToken }
        guard let refresh = user.refreshToken, !refresh.isEmpty else { return user.accessToken }
        var req = URLRequest(url: URL(string: "https://auth.tidal.com/v1/oauth2/token")!)
        req.httpMethod = "POST"
        let basic = Data("\(Self.deviceClientId):\(Self.deviceClientSecret)".utf8).base64EncodedString()
        req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = "client_id=\(Self.deviceClientId)&refresh_token=\(refresh)&grant_type=refresh_token".data(using: .utf8)
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String else { return user.accessToken }
        return token
    }

    // MARK: - Playback Info & Manifest Parsing

    private func fetchPlaybackInfo(trackId: Int64, quality: String, countryCode: String, bearer: String) async -> AudioStreamDescriptor? {
        let urlStr = "https://api.tidal.com/v1/tracks/\(trackId)/playbackinfopostpaywall?audioquality=\(quality)&playbackmode=STREAM&assetpresentation=FULL&countryCode=\(countryCode)"
        guard let url = URL(string: urlStr) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Self.parsePlaybackPayload(json, providerName: "Tidal")
    }

    private func fetchHiFiMirror(baseURL: String, trackId: Int64, quality: String) async -> AudioStreamDescriptor? {
        guard let url = URL(string: "\(baseURL)/track/?id=\(trackId)&quality=\(quality)") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }

        if let arr = obj as? [[String: Any]] {
            for item in arr {
                if let direct = item["OriginalTrackUrl"] as? String, let u = URL(string: direct) {
                    return AudioStreamDescriptor(
                        url: u, dashManifestBase64: nil, headers: [:], mimeType: "audio/flac",
                        codec: "flac", bitDepth: 16, sampleRate: 44_100, sourceText: quality,
                        providerId: "tidal", providerName: "Tidal", expiresAt: Date().addingTimeInterval(600)
                    )
                }
            }
        }
        if let dict = obj as? [String: Any] {
            let inner = (dict["data"] as? [String: Any]) ?? dict
            return Self.parsePlaybackPayload(inner, providerName: "Tidal")
        }
        return nil
    }

    public static func parsePlaybackPayload(_ payload: [String: Any], providerName: String) -> AudioStreamDescriptor? {
        let bitDepth = (payload["bitDepth"] as? NSNumber)?.intValue
        let sampleRate = (payload["sampleRate"] as? NSNumber)?.intValue
        let mime = (payload["manifestMimeType"] as? String) ?? ""
        guard let manifestB64 = payload["manifest"] as? String, !manifestB64.isEmpty else { return nil }
        let cleaned = manifestB64.components(separatedBy: .whitespacesAndNewlines).joined()
        guard let decodedData = Data(base64Encoded: cleaned),
              let decodedText = String(data: decodedData, encoding: .utf8) else { return nil }

        // Case 1: BTS JSON manifest containing direct FLAC/M4A URLs.
        if decodedText.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{"),
           let bts = try? JSONSerialization.jsonObject(with: decodedData) as? [String: Any],
           let urls = bts["urls"] as? [String],
           let firstStr = urls.first, let streamURL = URL(string: firstStr) {
            let codecs = (bts["codecs"] as? String) ?? (mime.contains("flac") ? "flac" : "aac")
            let btsMime = (bts["mimeType"] as? String) ?? "audio/flac"
            return AudioStreamDescriptor(
                url: streamURL,
                dashManifestBase64: nil,
                headers: [:],
                mimeType: btsMime,
                codec: codecs.lowercased().contains("flac") ? "flac" : codecs.lowercased(),
                bitDepth: bitDepth ?? (codecs.lowercased().contains("flac") ? 16 : nil),
                sampleRate: sampleRate ?? 44_100,
                sourceText: nil,
                providerId: "tidal",
                providerName: providerName,
                expiresAt: Date().addingTimeInterval(600)
            )
        }

        // Case 2: MPEG-DASH XML manifest (HI_RES_LOSSLESS 24-bit/192kHz FLAC in fMP4) -> remuxed via DashFlacRemuxer!
        if decodedText.contains("<MPD") {
            return AudioStreamDescriptor(
                url: nil,
                dashManifestBase64: cleaned,
                headers: [:],
                mimeType: "audio/flac",
                codec: "flac",
                bitDepth: bitDepth ?? 24,
                sampleRate: sampleRate ?? 96_000,
                sourceText: "Hi-Res DASH FLAC",
                providerId: "tidal",
                providerName: providerName,
                expiresAt: Date().addingTimeInterval(600)
            )
        }
        return nil
    }
}
