// SPDX-License-Identifier: GPL-3.0-only
// Native Audio Resolver orchestrating Tidal, Qobuz, Amazon Music (lossless FLAC) and built-in Ad-Free YouTube Music fallback.

import Foundation

public actor AudioResolver {
    private let spotify: SpotifyClient
    private let settings: LosslessSettings
    public let tidal: TidalProvider
    public let qobuz: QobuzProvider
    public let amazon: AmazonMusicProvider
    public let youtubeMusic: YouTubeMusicProvider
    private var cache: [String: [AudioStreamDescriptor]] = [:]

    public init(spotify: SpotifyClient, settings: LosslessSettings, session: URLSession = .shared) {
        self.spotify = spotify
        self.settings = settings
        self.tidal = TidalProvider(session: session)
        self.qobuz = QobuzProvider(session: session)
        self.amazon = AmazonMusicProvider(session: session)
        self.youtubeMusic = YouTubeMusicProvider(session: session)
    }

    public func clearCache(for trackUri: String? = nil) {
        if let uri = trackUri { cache.removeValue(forKey: uri) }
        else { cache.removeAll() }
    }

    /// Resolves an ordered list of playable audio candidates so AVPlayer can seamlessly fail over if any stream errors.
    public func resolveCandidates(track: Track) async -> (candidates: [AudioStreamDescriptor], attempts: [SourceAttemptLog]) {
        if let cached = cache[track.uri],
           let first = cached.first,
           first.expiresAt.map({ $0 > Date().addingTimeInterval(20) }) ?? true {
            return (cached, [SourceAttemptLog(sourceName: first.providerName, outcome: "cached", elapsedMs: 0, detail: first.qualityLine)])
        }

        let config = await MainActor.run { settings.snapshot() }
        var enriched = track
        let needsISRC = config.enabled.contains(.tidal) || config.enabled.contains(.qobuz) || config.enabled.contains(.amazonMusic)
        if enriched.isrc == nil && needsISRC && track.uri.hasPrefix("spotify:track:") {
            enriched.isrc = await spotify.isrc(forTrackUri: track.uri)
        }

        var candidates: [AudioStreamDescriptor] = []
        var attempts: [SourceAttemptLog] = []

        for kind in config.order where config.enabled.contains(kind) {
            let t0 = Date()
            switch kind {
            case .tidal:
                let (desc, outcome) = await tidal.resolve(track: enriched, config: config)
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                attempts.append(SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: desc?.qualityLine))
                if let desc { candidates.append(desc) }

            case .qobuz:
                let (desc, outcome) = await qobuz.resolve(track: enriched, config: config)
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                attempts.append(SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: desc?.qualityLine))
                if let desc { candidates.append(desc) }

            case .amazonMusic:
                let (desc, outcome) = await amazon.resolve(track: enriched, config: config)
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                attempts.append(SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: desc?.qualityLine))
                if let desc { candidates.append(desc) }

            case .youtubeMusic:
                // Only query YTM if we don't already have a lossless stream, OR append as instant resilience backup.
                let (streams, outcome) = await youtubeMusic.resolveCandidates(track: enriched)
                let ms = Int(Date().timeIntervalSince(t0) * 1000)
                attempts.append(SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: streams.first?.qualityLine))
                candidates.append(contentsOf: streams)
            }
            // Stop searching further lossless providers once we already have a lossless FLAC stream (still fast!).
            if candidates.contains(where: { $0.isLossless }) { break }
        }

        if !candidates.isEmpty {
            cache[track.uri] = candidates
        }
        return (candidates, attempts)
    }
}
