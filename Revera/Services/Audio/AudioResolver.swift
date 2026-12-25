// SPDX-License-Identifier: GPL-3.0-only
// Native Audio Resolver: queries enabled lossless sources concurrently, ranks every candidate strictly
// from HIGHEST audio quality (24-bit/192kHz -> 24-bit/96kHz -> 16-bit/44.1kHz FLAC) down to lower-quality
// fallbacks (Full-Track Apple HLS -> adaptive AAC) so AVPlayer always plays the best stream first.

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

    /// Resolves all available candidates ordered strictly from highest audio quality to lowest fallback.
    public func resolveCandidates(track: Track) async -> (candidates: [AudioStreamDescriptor], attempts: [SourceAttemptLog]) {
        if let cached = cache[track.uri],
           let first = cached.first,
           first.expiresAt.map({ $0 > Date().addingTimeInterval(20) }) ?? true {
            return (cached, [SourceAttemptLog(sourceName: first.providerName, outcome: "cached", elapsedMs: 0, detail: first.qualityLine)])
        }

        let config = await MainActor.run { settings.snapshot() }
        var enriched = track
        let losslessKinds: [LosslessProviderKind] = config.order.filter {
            $0 != .youtubeMusic && config.enabled.contains($0)
        }
        if enriched.isrc == nil && !losslessKinds.isEmpty && track.uri.hasPrefix("spotify:track:") {
            enriched.isrc = await spotify.isrc(forTrackUri: track.uri)
        }

        // 1. Query ALL enabled lossless providers concurrently so we can pick the highest bit-depth/sample-rate stream!
        struct ProviderResult: Sendable {
            let orderIndex: Int
            let descriptors: [AudioStreamDescriptor]
            let log: SourceAttemptLog
        }

        var results: [ProviderResult] = []
        if !losslessKinds.isEmpty {
            let trackCopy = enriched
            results = await withTaskGroup(of: ProviderResult.self) { group in
                for (idx, kind) in losslessKinds.enumerated() {
                    group.addTask {
                        let t0 = Date()
                        switch kind {
                        case .qobuz:
                            let (desc, outcome) = await self.qobuz.resolve(track: trackCopy, config: config)
                            let ms = Int(Date().timeIntervalSince(t0) * 1000)
                            return ProviderResult(
                                orderIndex: idx,
                                descriptors: desc.map { [$0] } ?? [],
                                log: SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: desc?.qualityLine)
                            )
                        case .tidal:
                            let (desc, outcome) = await self.tidal.resolve(track: trackCopy, config: config)
                            let ms = Int(Date().timeIntervalSince(t0) * 1000)
                            return ProviderResult(
                                orderIndex: idx,
                                descriptors: desc.map { [$0] } ?? [],
                                log: SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: desc?.qualityLine)
                            )
                        case .amazonMusic:
                            let (desc, outcome) = await self.amazon.resolve(track: trackCopy, config: config)
                            let ms = Int(Date().timeIntervalSince(t0) * 1000)
                            return ProviderResult(
                                orderIndex: idx,
                                descriptors: desc.map { [$0] } ?? [],
                                log: SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: desc?.qualityLine)
                            )
                        case .youtubeMusic:
                            return ProviderResult(
                                orderIndex: idx,
                                descriptors: [],
                                log: SourceAttemptLog(sourceName: kind.displayName, outcome: "skipped", elapsedMs: 0, detail: nil)
                            )
                        }
                    }
                }
                var collected: [ProviderResult] = []
                for await item in group { collected.append(item) }
                return collected.sorted { $0.orderIndex < $1.orderIndex }
            }
        }

        var attempts: [SourceAttemptLog] = results.map(\.log)
        // Rank lossless candidates strictly from highest qualityRankScore to lowest; tie-break by user's providerOrder!
        var rankedCandidates: [(score: Int, order: Int, desc: AudioStreamDescriptor)] = []
        for res in results {
            for d in res.descriptors {
                rankedCandidates.append((d.qualityRankScore, res.orderIndex, d))
            }
        }
        rankedCandidates.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.order < $1.order
        }

        var candidates = rankedCandidates.map(\.desc)

        // 2. Query lower-tier YouTube Music fallback immediately only when no lossless candidate matched
        // (keeps lossless startup sub-400ms; AudioPlayerEngine calls resolveLossyFallbacks if lossless streams fail).
        if candidates.isEmpty && config.enabled.contains(.youtubeMusic) {
            let (ytStreams, log) = await resolveLossyFallbacks(track: enriched)
            attempts.append(log)
            candidates.append(contentsOf: ytStreams)
        }

        if !candidates.isEmpty {
            cache[track.uri] = candidates
        }
        return (candidates, attempts)
    }

    public func resolveLossyFallbacks(track: Track) async -> ([AudioStreamDescriptor], SourceAttemptLog) {
        let config = await MainActor.run { settings.snapshot() }
        guard config.enabled.contains(.youtubeMusic) else {
            return ([], SourceAttemptLog(sourceName: LosslessProviderKind.youtubeMusic.displayName, outcome: "disabled", elapsedMs: 0, detail: nil))
        }
        let t0 = Date()
        let (ytStreams, outcome) = await youtubeMusic.resolveCandidates(track: track)
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        let sorted = ytStreams.sorted { $0.qualityRankScore > $1.qualityRankScore }
        let log = SourceAttemptLog(sourceName: LosslessProviderKind.youtubeMusic.displayName, outcome: outcome, elapsedMs: ms, detail: sorted.first?.qualityLine)
        return (sorted, log)
    }
}
