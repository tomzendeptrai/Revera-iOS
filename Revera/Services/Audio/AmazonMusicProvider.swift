// SPDX-License-Identifier: GPL-3.0-only
// Native Amazon Music Lossless Provider (Ultra HD 24-bit/192kHz & HD 16-bit/44.1kHz FLAC via Mornye-compatible Amazon Music API endpoint).

import Foundation

public actor AmazonMusicProvider {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func resolve(track: Track, config: LosslessConfigSnapshot) async -> (AudioStreamDescriptor?, String) {
        guard !config.amazonEndpoint.isEmpty else {
            return (nil, "not-configured")
        }
        let base = config.amazonEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard let asin = await findAsin(track: track, baseURL: base, apiKey: config.amazonApiKey) else {
            return (nil, "not-found")
        }

        let qualities: [String] = {
            switch config.quality {
            case .hiRes: return ["flac_uhd", "flac"]
            case .lossless: return ["flac"]
            case .high: return ["aac", "flac"]
            }
        }()

        for q in qualities {
            guard let url = URL(string: "\(base)/tracks/\(asin)/streams/\(q)") else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            if !config.amazonApiKey.isEmpty {
                req.setValue("Bearer \(config.amazonApiKey)", forHTTPHeaderField: "Authorization")
                req.setValue(config.amazonApiKey, forHTTPHeaderField: "X-API-Key")
            }
            guard let (data, resp) = try? await session.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }

            let audioObj = (json["audio"] as? [String: Any]) ?? json
            if let streamStr = (audioObj["url"] as? String) ?? (json["streamUrl"] as? String),
               let streamURL = URL(string: streamStr) {
                let codec = ((audioObj["codec"] as? String) ?? (q.hasPrefix("flac") ? "flac" : "aac")).lowercased()
                let bitDepth = (audioObj["bitDepth"] as? NSNumber)?.intValue
                    ?? (audioObj["bitsPerSample"] as? NSNumber)?.intValue
                    ?? (q == "flac_uhd" ? 24 : 16)
                let sampleRate = (audioObj["sampleRate"] as? NSNumber)?.intValue
                    ?? (q == "flac_uhd" ? 96_000 : 44_100)
                return (
                    AudioStreamDescriptor(
                        url: streamURL,
                        dashManifestBase64: nil,
                        headers: [:],
                        mimeType: codec.contains("flac") ? "audio/flac" : "audio/mp4",
                        codec: codec,
                        bitDepth: codec.contains("flac") ? bitDepth : nil,
                        sampleRate: sampleRate,
                        sourceText: q == "flac_uhd" ? "Ultra HD FLAC" : "HD FLAC",
                        providerId: "amazon",
                        providerName: "Amazon Music",
                        expiresAt: Date().addingTimeInterval(600)
                    ),
                    "found"
                )
            }
        }
        return (nil, "stream-unavailable")
    }

    private func findAsin(track: Track, baseURL: String, apiKey: String) async -> String? {
        let qRaw = track.isrc ?? "\(LyricsParsers.cleanTitle(track.name)) \(track.primaryArtist)"
        let q = qRaw.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? qRaw
        let candidates = [
            "\(baseURL)/search?q=\(q)&type=track",
            "\(baseURL)/tracks/search?q=\(q)"
        ]
        for urlStr in candidates {
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            if !apiKey.isEmpty {
                req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                req.setValue(apiKey, forHTTPHeaderField: "X-API-Key")
            }
            guard let (data, resp) = try? await session.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: data) else { continue }
            let items: [[String: Any]]
            if let arr = obj as? [[String: Any]] { items = arr }
            else if let dict = obj as? [String: Any] {
                items = (dict["items"] as? [[String: Any]]) ?? (dict["tracks"] as? [[String: Any]]) ?? (dict["results"] as? [[String: Any]]) ?? []
            } else { continue }

            for item in items {
                if let asin = (item["asin"] as? String) ?? (item["id"] as? String), !asin.isEmpty {
                    return asin
                }
            }
        }
        return nil
    }
}
