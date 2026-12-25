// SPDX-License-Identifier: GPL-3.0-only
// Native Progressive Audio Resolver:
// - Launches all enabled sources concurrently (Qobuz, Tidal, Amazon Music, YouTube Music, YouTube).
// - Phase 1 (first 6 seconds): prioritizes finding the highest-quality lossless source. Emits immediately once
//   all lossless sources reply (typically <1s) or as soon as 6s elapses with the best available stream so playback never stalls.
// - Phase 2 (background): keeps any slower higher-tier lossless sources running and yields an upgrade update if
//   a strictly higher-quality stream arrives, allowing AudioPlayerEngine to seamlessly hot-swap at the current timestamp.

import Foundation

public struct AudioResolutionUpdate: Sendable {
    public let candidates: [AudioStreamDescriptor]
    public let attempts: [SourceAttemptLog]
    public let isFinal: Bool
}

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

    private func cachedCandidates(for uri: String) -> [AudioStreamDescriptor]? {
        guard let cached = cache[uri],
              let first = cached.first,
              first.expiresAt.map({ $0 > Date().addingTimeInterval(20) }) ?? true else {
            return nil
        }
        return cached
    }

    private func storeCache(_ candidates: [AudioStreamDescriptor], for uri: String) {
        guard !candidates.isEmpty else { return }
        cache[uri] = candidates
    }

    /// Progressive resolver: prioritizes highest quality within `highQualityWindowSeconds` (default 6s),
    /// falls back to the best ready stream after 6s, and continues searching higher-tier sources in the background.
    public func resolveProgressive(
        track: Track,
        highQualityWindowSeconds: TimeInterval = 6.0
    ) -> AsyncStream<AudioResolutionUpdate> {
        AsyncStream { continuation in
            let driver = Task {
                if let cached = await self.cachedCandidates(for: track.uri), let first = cached.first {
                    continuation.yield(AudioResolutionUpdate(
                        candidates: cached,
                        attempts: [SourceAttemptLog(sourceName: first.providerName, outcome: "cached", elapsedMs: 0, detail: first.qualityLine)],
                        isFinal: true
                    ))
                    continuation.finish()
                    return
                }

                let config = await MainActor.run { self.settings.snapshot() }
                let orderedEnabled = config.order.filter { config.enabled.contains($0) }
                let highTierKinds = orderedEnabled.filter(\.isLosslessTier)
                let fallbackKinds = orderedEnabled.filter { !$0.isLosslessTier }

                guard !orderedEnabled.isEmpty else {
                    continuation.yield(AudioResolutionUpdate(candidates: [], attempts: [], isFinal: true))
                    continuation.finish()
                    return
                }

                let orderMap = Dictionary(uniqueKeysWithValues: orderedEnabled.enumerated().map { ($1, $0) })
                let race = ResolutionRaceState(
                    pendingHighTier: highTierKinds.count,
                    pendingFallback: fallbackKinds.count
                )

                var childTasks: [Task<Void, Never>] = []

                // 1. Start fallback providers (YouTube Music, YouTube) immediately without waiting for ISRC.
                for kind in fallbackKinds {
                    let orderIdx = orderMap[kind] ?? 99
                    let t = Task {
                        let (descs, log) = await self.queryProvider(kind: kind, track: track, config: config)
                        guard !Task.isCancelled else { return }
                        let decision = await race.record(descriptors: descs, orderIndex: orderIdx, log: log, isHighTier: false)
                        if let update = decision.emit {
                            await self.storeCache(update.candidates, for: track.uri)
                            continuation.yield(update)
                        }
                        if decision.shouldFinish {
                            continuation.finish()
                        }
                    }
                    childTasks.append(t)
                }

                // 2. Enrich ISRC (capped at 2s so slow metadata never stalls lossless search), then launch lossless providers concurrently.
                if !highTierKinds.isEmpty {
                    let losslessLauncher = Task {
                        var enriched = track
                        if enriched.isrc == nil && track.uri.hasPrefix("spotify:track:") {
                            enriched.isrc = await self.fetchISRCWithCap(trackUri: track.uri, timeoutSeconds: 2.0)
                        }
                        guard !Task.isCancelled else { return }
                        let trackCopy = enriched
                        await withTaskGroup(of: Void.self) { group in
                            for kind in highTierKinds {
                                let orderIdx = orderMap[kind] ?? 0
                                group.addTask {
                                    let (descs, log) = await self.queryProvider(kind: kind, track: trackCopy, config: config)
                                    guard !Task.isCancelled else { return }
                                    let decision = await race.record(descriptors: descs, orderIndex: orderIdx, log: log, isHighTier: true)
                                    if let update = decision.emit {
                                        await self.storeCache(update.candidates, for: track.uri)
                                        continuation.yield(update)
                                    }
                                    if decision.shouldFinish {
                                        continuation.finish()
                                    }
                                }
                            }
                        }
                    }
                    childTasks.append(losslessLauncher)
                }

                // 3. Enforce the 6-second high-quality priority window so playback falls back promptly while lossless keeps searching.
                let windowTask = Task {
                    let ns = UInt64(max(0.1, highQualityWindowSeconds) * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: ns)
                    guard !Task.isCancelled else { return }
                    let decision = await race.onWindowTimeout()
                    if let update = decision.emit {
                        await self.storeCache(update.candidates, for: track.uri)
                        continuation.yield(update)
                    }
                    if decision.shouldFinish {
                        continuation.finish()
                    }
                }

                let providerTasks = childTasks
                await withTaskCancellationHandler {
                    for t in providerTasks { await t.value }
                    windowTask.cancel()
                    continuation.finish()
                } onCancel: {
                    windowTask.cancel()
                    for t in providerTasks { t.cancel() }
                }
            }

            continuation.onTermination = { _ in
                driver.cancel()
            }
        }
    }

    /// Convenience single-shot resolution (used for next-track lookahead pre-caching).
    public func resolveCandidates(track: Track) async -> (candidates: [AudioStreamDescriptor], attempts: [SourceAttemptLog]) {
        var latest = AudioResolutionUpdate(candidates: [], attempts: [], isFinal: true)
        for await update in resolveProgressive(track: track, highQualityWindowSeconds: 6.0) {
            latest = update
        }
        return (latest.candidates, latest.attempts)
    }

    public func resolveLossyFallbacks(track: Track) async -> ([AudioStreamDescriptor], SourceAttemptLog) {
        let config = await MainActor.run { settings.snapshot() }
        let kinds = config.order.filter { !$0.isLosslessTier && config.enabled.contains($0) }
        guard !kinds.isEmpty else {
            return ([], SourceAttemptLog(sourceName: "YouTube", outcome: "disabled", elapsedMs: 0, detail: nil))
        }
        let t0 = Date()
        var all: [AudioStreamDescriptor] = []
        var details: [String] = []
        for kind in kinds {
            let (streams, log) = await queryProvider(kind: kind, track: track, config: config)
            all.append(contentsOf: streams)
            details.append("\(log.sourceName): \(log.outcome)")
        }
        let sorted = all.sorted { $0.qualityRankScore > $1.qualityRankScore }
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        return (sorted, SourceAttemptLog(
            sourceName: "YouTube Fallback",
            outcome: sorted.isEmpty ? "not-found" : "found",
            elapsedMs: ms,
            detail: sorted.first?.qualityLine ?? details.joined(separator: ", ")
        ))
    }

    // MARK: - Provider Dispatch

    private func queryProvider(
        kind: LosslessProviderKind,
        track: Track,
        config: LosslessConfigSnapshot
    ) async -> ([AudioStreamDescriptor], SourceAttemptLog) {
        let t0 = Date()
        switch kind {
        case .qobuz:
            let (desc, outcome) = await qobuz.resolve(track: track, config: config)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            return (desc.map { [$0] } ?? [], SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: desc?.qualityLine))
        case .tidal:
            let (desc, outcome) = await tidal.resolve(track: track, config: config)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            return (desc.map { [$0] } ?? [], SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: desc?.qualityLine))
        case .amazonMusic:
            let (desc, outcome) = await amazon.resolve(track: track, config: config)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            return (desc.map { [$0] } ?? [], SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: desc?.qualityLine))
        case .youtubeMusic:
            let (streams, outcome) = await youtubeMusic.resolveCandidates(track: track)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            return (streams, SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: streams.first?.qualityLine))
        case .youtube:
            let (streams, outcome) = await youtubeMusic.resolveYouTubeVideoCandidates(track: track)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            return (streams, SourceAttemptLog(sourceName: kind.displayName, outcome: outcome, elapsedMs: ms, detail: streams.first?.qualityLine))
        }
    }

    private func fetchISRCWithCap(trackUri: String, timeoutSeconds: TimeInterval) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            group.addTask { await self.spotify.isrc(forTrackUri: trackUri) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}

// MARK: - Progressive Race Coordinator

private actor ResolutionRaceState {
    private var pendingHighTier: Int
    private var pendingFallback: Int
    private var windowExpired: Bool = false
    private var emittedInitial: Bool = false
    private var bestEmittedScore: Int = -1
    private var ranked: [(score: Int, order: Int, desc: AudioStreamDescriptor)] = []
    private var attempts: [SourceAttemptLog] = []
    private var didFinish: Bool = false

    init(pendingHighTier: Int, pendingFallback: Int) {
        self.pendingHighTier = pendingHighTier
        self.pendingFallback = pendingFallback
    }

    func record(
        descriptors: [AudioStreamDescriptor],
        orderIndex: Int,
        log: SourceAttemptLog,
        isHighTier: Bool
    ) -> (emit: AudioResolutionUpdate?, shouldFinish: Bool) {
        guard !didFinish else { return (nil, false) }

        if isHighTier {
            pendingHighTier = max(0, pendingHighTier - 1)
        } else {
            pendingFallback = max(0, pendingFallback - 1)
        }

        attempts.append(log)
        for d in descriptors {
            ranked.append((d.qualityRankScore, orderIndex, d))
        }
        ranked.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.order < $1.order
        }

        let allDone = (pendingHighTier == 0 && pendingFallback == 0)

        if !emittedInitial {
            let losslessReady = pendingHighTier == 0 && ranked.contains(where: { $0.desc.isLossless })
            let fallbackReadyAfterLosslessMiss = pendingHighTier == 0 && !ranked.isEmpty && (pendingFallback == 0 || (ranked.first?.score ?? 0) >= 2_200)
            let lateArrivalAfterWindow = windowExpired && !ranked.isEmpty

            if losslessReady || fallbackReadyAfterLosslessMiss || lateArrivalAfterWindow || allDone {
                emittedInitial = true
                bestEmittedScore = ranked.first?.score ?? -1
                if allDone { didFinish = true }
                return (
                    AudioResolutionUpdate(
                        candidates: ranked.map(\.desc),
                        attempts: attempts,
                        isFinal: allDone
                    ),
                    allDone
                )
            }
            return (nil, false)
        }

        // Background upgrade phase: emit whenever a strictly higher-quality stream arrives!
        if let top = ranked.first, top.score > bestEmittedScore {
            bestEmittedScore = top.score
            if allDone { didFinish = true }
            return (
                AudioResolutionUpdate(
                    candidates: ranked.map(\.desc),
                    attempts: attempts,
                    isFinal: allDone
                ),
                allDone
            )
        }

        if allDone {
            didFinish = true
            return (
                AudioResolutionUpdate(
                    candidates: ranked.map(\.desc),
                    attempts: attempts,
                    isFinal: true
                ),
                true
            )
        }
        return (nil, false)
    }

    func onWindowTimeout() -> (emit: AudioResolutionUpdate?, shouldFinish: Bool) {
        guard !didFinish else { return (nil, false) }
        windowExpired = true
        let allDone = (pendingHighTier == 0 && pendingFallback == 0)

        if !emittedInitial && (!ranked.isEmpty || allDone) {
            emittedInitial = true
            bestEmittedScore = ranked.first?.score ?? -1
            if allDone { didFinish = true }
            return (
                AudioResolutionUpdate(
                    candidates: ranked.map(\.desc),
                    attempts: attempts,
                    isFinal: allDone
                ),
                allDone
            )
        }
        return (nil, false)
    }
}
