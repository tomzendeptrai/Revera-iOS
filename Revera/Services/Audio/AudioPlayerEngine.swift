// SPDX-License-Identifier: GPL-3.0-only
// Native iOS AVPlayer playback engine: direct hardware FLAC/M4A/HLS playback, DASH-FLAC remuxing,
// AVPlayerItem status KVO, automatic multi-candidate failover, background audio, and Lock Screen controls.

import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import UniformTypeIdentifiers

public enum RepeatMode: Int, CaseIterable {
    case off = 0
    case context = 1
    case track = 2
}

@MainActor
public final class AudioPlayerEngine: ObservableObject {
    @Published public private(set) var currentTrack: Track?
    @Published public private(set) var contextName: String = "Queue"
    @Published public private(set) var queue: [Track] = []
    @Published public private(set) var currentIndex: Int = -1
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var isLoading: Bool = false
    @Published public private(set) var currentTime: TimeInterval = 0
    @Published public private(set) var duration: TimeInterval = 0
    @Published public var shuffle: Bool = UserDefaults.standard.bool(forKey: "revera.player.shuffle") {
        didSet {
            UserDefaults.standard.set(shuffle, forKey: "revera.player.shuffle")
            shuffleBag.removeAll()
            shufflePlayed = shuffle ? [currentIndex] : []
        }
    }
    @Published public var repeatMode: RepeatMode = RepeatMode(rawValue: UserDefaults.standard.integer(forKey: "revera.player.repeat")) ?? .off {
        didSet {
            UserDefaults.standard.set(repeatMode.rawValue, forKey: "revera.player.repeat")
        }
    }
    @Published public var volume: Float = 1.0 {
        didSet { player.volume = volume }
    }
    @Published public private(set) var activeStream: AudioStreamDescriptor?
    @Published public private(set) var measuredBitrateKbps: Int?
    @Published public private(set) var measuredStreamBytes: Int64?
    @Published public private(set) var observedNetworkKbps: Int?
    @Published public private(set) var lastAttempts: [SourceAttemptLog] = []
    @Published public private(set) var playbackError: String?
    @Published public private(set) var animatedCover: CanvasMedia?
    @Published public private(set) var currentLyrics: Lyrics?
    @Published public private(set) var isLyricsLoading: Bool = false
    @Published public private(set) var availableLyricsSources: [LyricsSourceInfo] = []
    @Published public var isCurrentTrackLiked: Bool = false

    private let resolver: AudioResolver
    private let animatedCoverService: AnimatedCoverService
    private let lyricsService: LyricsService
    private let spotify: SpotifyClient
    private let theme: ThemeManager

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var itemStatusObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?

    private var pendingCandidates: [AudioStreamDescriptor] = []
    private var candidateIndex: Int = 0
    private var activeLoader: ChunkedStreamLoader?
    private var shuffleBag: [Int] = []
    private var shufflePlayed: Set<Int> = []
    private var shuffleHistory: [Int] = []

    private var loadTask: Task<Void, Never>?
    private var upgradeTask: Task<Void, Never>?
    private var canvasTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var bitrateTask: Task<Void, Never>?
    private var lookaheadTask: Task<Void, Never>?
    private var currentArtworkImage: UIImage?
    private var clockAnchorTrackTime: TimeInterval = 0
    private var clockAnchorWallDate: Date = Date()

    public init(
        resolver: AudioResolver,
        animatedCoverService: AnimatedCoverService,
        lyricsService: LyricsService,
        spotify: SpotifyClient,
        theme: ThemeManager
    ) {
        self.resolver = resolver
        self.animatedCoverService = animatedCoverService
        self.lyricsService = lyricsService
        self.spotify = spotify
        self.theme = theme
        self.player.automaticallyWaitsToMinimizeStalling = true

        configureAudioSession()
        configureRemoteCommands()
        attachObservers()
    }

    deinit {
        if let obs = timeObserver { player.removeTimeObserver(obs) }
        if let end = endObserver { NotificationCenter.default.removeObserver(end) }
        if let fail = failObserver { NotificationCenter.default.removeObserver(fail) }
        itemStatusObs?.invalidate()
        timeControlObs?.invalidate()
        activeLoader?.cancelAll()
    }

    // MARK: - 60fps Smooth Playhead & Bitrate Formatting

    public func smoothCurrentTime(at date: Date = Date()) -> TimeInterval {
        guard isPlaying, !isLoading, player.timeControlStatus == .playing else {
            return currentTime
        }
        let delta = max(0, min(0.35, date.timeIntervalSince(clockAnchorWallDate)))
        return min(max(duration, 1), max(0, clockAnchorTrackTime + delta))
    }

    public static func formatKbps(_ kbps: Int) -> String {
        if kbps >= 1000 {
            let thousands = kbps / 1000
            let rem = kbps % 1000
            return String(format: "%d,%03d kbps", thousands, rem)
        }
        return "\(kbps) kbps"
    }

    /// Compact quality + live measured bitrate label shown under the Now Playing progress bar.
    public var compactQualityBadge: String {
        guard let s = activeStream else {
            return isLoading ? "Resolving..." : "Audio"
        }
        var parts: [String] = [s.providerName]
        if let codec = s.codec?.uppercased(), !codec.isEmpty {
            if let bd = s.bitDepth, let sr = s.sampleRate, codec == "FLAC" {
                let khz = Double(sr) / 1000.0
                let srText = khz.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(khz))" : String(format: "%.1f", khz)
                parts.append("\(codec) \(bd)-bit/\(srText)kHz")
            } else {
                parts.append(codec)
            }
        }
        if let kbps = measuredBitrateKbps, kbps > 0 {
            parts.append(Self.formatKbps(kbps))
        }
        return parts.joined(separator: " · ")
    }

    public func selectLyricsSource(_ sourceId: String) {
        guard let track = currentTrack else { return }
        lyricsTask?.cancel()
        isLyricsLoading = true
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            let fetched = await self.lyricsService.fetchFrom(sourceId: sourceId, track: track)
            guard !Task.isCancelled, self.currentTrack?.uri == track.uri else { return }
            if let fetched { self.currentLyrics = fetched }
            self.isLyricsLoading = false
        }
    }

    public func play(track: Track, inQueue tracks: [Track]? = nil, contextName: String = "Queue") {
        self.contextName = contextName
        self.shuffleBag.removeAll()
        self.shufflePlayed.removeAll()
        self.shuffleHistory.removeAll()
        if let tracks, !tracks.isEmpty {
            self.queue = tracks
            self.currentIndex = tracks.firstIndex(where: { $0.uri == track.uri }) ?? 0
        } else {
            self.queue = [track]
            self.currentIndex = 0
        }
        startCurrentTrack()
    }

    public func playNext(_ track: Track) {
        if queue.isEmpty { play(track: track) }
        else { queue.insert(track, at: min(currentIndex + 1, queue.count)) }
    }

    public func addToQueue(_ track: Track) {
        if queue.isEmpty { play(track: track) }
        else { queue.append(track) }
    }

    public func skipToQueueIndex(_ index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        startCurrentTrack()
    }

    public func clearUpcomingQueue() {
        guard currentIndex + 1 < queue.count else { return }
        queue.removeSubrange((currentIndex + 1)..<queue.count)
        shuffleBag.removeAll()
        shufflePlayed = [currentIndex]
    }

    public func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
            clockAnchorTrackTime = currentTime
            clockAnchorWallDate = Date()
        } else {
            if player.currentItem == nil || playbackError != nil, currentTrack != nil {
                startCurrentTrack()
                return
            }
            try? AVAudioSession.sharedInstance().setActive(true)
            clockAnchorTrackTime = currentTime
            clockAnchorWallDate = Date()
            player.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    public func retryCurrentTrack() {
        guard let track = currentTrack else { return }
        Task {
            await resolver.clearCache(for: track.uri)
            startCurrentTrack()
        }
    }

    public func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, max(duration, 0)))
        currentTime = clamped
        clockAnchorTrackTime = clamped
        clockAnchorWallDate = Date()
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.clockAnchorTrackTime = self.player.currentTime().seconds.isFinite ? self.player.currentTime().seconds : clamped
                self.clockAnchorWallDate = Date()
                self.updateNowPlayingInfo()
            }
        }
    }

    public func toggleShuffle() {
        shuffle.toggle()
    }

    public func next(manual: Bool = true) {
        guard !queue.isEmpty else { return }
        // Natural track completion repeats the same song in Repeat One mode; manual skip advances to next track.
        if !manual && repeatMode == .track {
            seek(to: 0)
            player.play()
            isPlaying = true
            return
        }
        if shuffle && queue.count > 1 {
            shufflePlayed.insert(currentIndex)
            shuffleBag.removeAll { $0 == currentIndex || !queue.indices.contains($0) }
            if shuffleBag.isEmpty {
                var remaining = queue.indices.filter { !shufflePlayed.contains($0) }
                if remaining.isEmpty {
                    if repeatMode == .context || manual {
                        shufflePlayed = [currentIndex]
                        remaining = queue.indices.filter { $0 != currentIndex }
                    } else {
                        player.pause()
                        isPlaying = false
                        return
                    }
                }
                remaining.shuffle()
                shuffleBag = remaining
            }
            if let nextIdx = shuffleBag.first {
                shuffleBag.removeFirst()
                shuffleHistory.append(currentIndex)
                if shuffleHistory.count > 50 { shuffleHistory.removeFirst() }
                currentIndex = nextIdx
            } else {
                player.pause()
                isPlaying = false
                return
            }
        } else if currentIndex + 1 < queue.count {
            currentIndex += 1
        } else if repeatMode == .context || (manual && repeatMode == .track) {
            currentIndex = 0
        } else {
            player.pause()
            isPlaying = false
            return
        }
        startCurrentTrack()
    }

    public func previous() {
        if currentTime > 3.5 {
            seek(to: 0)
            return
        }
        guard !queue.isEmpty else { return }
        if shuffle, let prevIdx = shuffleHistory.popLast(), queue.indices.contains(prevIdx) {
            currentIndex = prevIdx
            startCurrentTrack()
            return
        }
        if currentIndex > 0 {
            currentIndex -= 1
        } else if repeatMode == .context {
            currentIndex = queue.count - 1
        } else {
            seek(to: 0)
            return
        }
        startCurrentTrack()
    }

    public func cycleRepeatMode() {
        repeatMode = RepeatMode(rawValue: (repeatMode.rawValue + 1) % RepeatMode.allCases.count) ?? .off
    }

    public var repeatLabel: String {
        switch repeatMode {
        case .off: return "Repeat Off"
        case .context: return "Repeat All"
        case .track: return "Repeat One"
        }
    }

    public var repeatSystemImage: String {
        repeatMode == .track ? "repeat.1" : "repeat"
    }

    public func toggleLikeCurrentTrack() {
        guard let track = currentTrack else { return }
        let target = !isCurrentTrackLiked
        isCurrentTrackLiked = target
        Task {
            do {
                try await spotify.setTrackLiked(uri: track.uri, liked: target)
            } catch {
                await MainActor.run { self.isCurrentTrackLiked = !target }
            }
        }
    }

    // MARK: - Resolution & Multi-Candidate Playback Start

    private func startCurrentTrack() {
        guard queue.indices.contains(currentIndex) else { return }
        let track = queue[currentIndex]

        loadTask?.cancel()
        upgradeTask?.cancel()
        canvasTask?.cancel()
        lyricsTask?.cancel()
        bitrateTask?.cancel()
        lookaheadTask?.cancel()
        itemStatusObs?.invalidate()
        itemStatusObs = nil
        activeLoader?.cancelAll()
        activeLoader = nil

        currentTrack = track
        currentTime = 0
        clockAnchorTrackTime = 0
        clockAnchorWallDate = Date()
        duration = max(track.durationSeconds, 1)
        isLoading = true
        isPlaying = false
        playbackError = nil
        activeStream = nil
        measuredBitrateKbps = nil
        measuredStreamBytes = nil
        observedNetworkKbps = nil
        animatedCover = nil
        currentLyrics = nil
        isLyricsLoading = true
        availableLyricsSources = []
        currentArtworkImage = nil
        pendingCandidates = []
        candidateIndex = 0
        player.pause()
        player.replaceCurrentItem(with: nil)
        updateNowPlayingInfo()

        // Artwork + liked status in background.
        Task { [weak self] in
            guard let self else { return }
            let liked = await self.spotify.isTrackLiked(uri: track.uri)
            if self.currentTrack?.uri == track.uri { self.isCurrentTrackLiked = liked }
            if let coverURL = track.coverURL,
               let (data, _) = try? await URLSession.shared.data(from: coverURL),
               let img = UIImage(data: data),
               self.currentTrack?.uri == track.uri {
                self.currentArtworkImage = img
                self.updateNowPlayingInfo()
            }
        }

        if theme.animatedCoversEnabled {
            canvasTask = Task { [weak self] in
                guard let self else { return }
                let media = await self.animatedCoverService.fetchAnimatedCover(for: track)
                if !Task.isCancelled && self.currentTrack?.uri == track.uri {
                    self.animatedCover = media
                }
            }
        }

        // Fetch synced word-by-word lyrics immediately so Home, MiniPlayer, and FullPlayer inline preview have them ready.
        lyricsTask = Task { [weak self] in
            guard let self else { return }
            let srcs = await self.lyricsService.availableSources(for: track, geniusEnabled: self.theme.geniusLyricsEnabled)
            guard !Task.isCancelled, self.currentTrack?.uri == track.uri else { return }
            self.availableLyricsSources = srcs
            let best = await self.lyricsService.fetchBest(
                for: track,
                wordSyncFirst: self.theme.wordByWordLyrics,
                extraSources: self.theme.extraLyricsSources,
                geniusEnabled: self.theme.geniusLyricsEnabled
            )
            guard !Task.isCancelled, self.currentTrack?.uri == track.uri else { return }
            self.currentLyrics = best
            self.isLyricsLoading = false
        }

        loadTask = Task { [weak self] in
            guard let self else { return }
            var startedPlayback = false
            var failedKeys = Set<String>()

            for await update in await self.resolver.resolveProgressive(track: track, highQualityWindowSeconds: 6.0) {
                guard !Task.isCancelled, self.currentTrack?.uri == track.uri else { return }
                self.lastAttempts = update.attempts

                if !startedPlayback {
                    if !update.candidates.isEmpty {
                        startedPlayback = true
                        self.pendingCandidates = update.candidates
                        self.candidateIndex = 0
                        await self.playCandidate(at: 0, for: track)
                    } else if update.isFinal {
                        self.isLoading = false
                        self.isPlaying = false
                        self.playbackError = "Không tìm thấy nguồn phát cho \"\(track.name)\"."
                    }
                } else if let best = update.candidates.first {
                    let currentScore = self.activeStream?.qualityRankScore ?? 0
                    let key = "\(best.providerId ?? best.providerName)|\(best.url?.absoluteString ?? best.dashManifestBase64?.prefix(32).description ?? "")"
                    if best.qualityRankScore > currentScore && !failedKeys.contains(key) {
                        failedKeys.insert(key)
                        self.upgradeTask?.cancel()
                        self.upgradeTask = Task { [weak self] in
                            await self?.upgradeToHigherQuality(best, allCandidates: update.candidates, for: track)
                        }
                    }
                }
            }
        }
    }

    private func playCandidate(at index: Int, for track: Track, resumeAt: TimeInterval = 0) async {
        guard currentTrack?.uri == track.uri else { return }
        guard pendingCandidates.indices.contains(index) else {
            isLoading = false
            isPlaying = false
            playbackError = "Không thể phát bài \"\(track.name)\". Nhấn thử lại."
            return
        }

        let desc = pendingCandidates[index]
        candidateIndex = index
        isLoading = true
        playbackError = nil

        do {
            let (item, loader) = try await preparePlayerItem(for: desc, trackId: track.spotifyId)
            guard currentTrack?.uri == track.uri else {
                loader?.cancelAll()
                return
            }
            activeLoader?.cancelAll()
            activeLoader = loader

            itemStatusObs?.invalidate()
            itemStatusObs = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
                Task { @MainActor in
                    guard let self, self.player.currentItem === observedItem else { return }
                    switch observedItem.status {
                    case .readyToPlay:
                        self.isLoading = false
                        self.playbackError = nil
                        if resumeAt > 2 {
                            await self.player.seek(to: CMTime(seconds: resumeAt, preferredTimescale: 1000))
                        }
                        self.updateNowPlayingInfo()
                        self.scheduleLookahead()
                    case .failed:
                        let reason = observedItem.error?.localizedDescription ?? "Stream failed"
                        self.lastAttempts.append(SourceAttemptLog(sourceName: desc.providerName, outcome: "avplayer-failed", elapsedMs: 0, detail: reason))
                        await self.tryNextCandidate(for: track, resumeAt: resumeAt)
                    default:
                        break
                    }
                }
            }

            try? AVAudioSession.sharedInstance().setActive(true)
            activeStream = desc
            measuredBitrateKbps = nil
            measuredStreamBytes = nil
            observedNetworkKbps = nil
            player.replaceCurrentItem(with: item)
            player.volume = volume
            clockAnchorTrackTime = 0
            clockAnchorWallDate = Date()
            player.play()
            isPlaying = true
            startBitrateMeasurement(for: desc, item: item, track: track)
            updateNowPlayingInfo()
        } catch {
            lastAttempts.append(SourceAttemptLog(sourceName: desc.providerName, outcome: "prepare-error", elapsedMs: 0, detail: error.localizedDescription))
            await tryNextCandidate(for: track, resumeAt: resumeAt)
        }
    }

    private func tryNextCandidate(for track: Track, resumeAt: TimeInterval = 0) async {
        let nextIdx = candidateIndex + 1
        if pendingCandidates.indices.contains(nextIdx) {
            await playCandidate(at: nextIdx, for: track, resumeAt: resumeAt)
            return
        }
        // If all lossless candidates failed at runtime, step down to lower-tier lossy fallback streams!
        if !pendingCandidates.contains(where: { $0.providerId == "ytmusic" || $0.providerId == "youtube" }) {
            let (fallbacks, log) = await resolver.resolveLossyFallbacks(track: track)
            guard currentTrack?.uri == track.uri else { return }
            lastAttempts.append(log)
            if !fallbacks.isEmpty {
                let startIdx = pendingCandidates.count
                pendingCandidates.append(contentsOf: fallbacks)
                await playCandidate(at: startIdx, for: track, resumeAt: resumeAt)
                return
            }
        }
        isLoading = false
        isPlaying = false
        playbackError = "Không phát được \"\(track.name)\". Chạm vào thanh chất lượng để xem chi tiết."
    }

    /// Pre-builds a higher-quality stream off the active player and hot-swaps seamlessly at the exact current timestamp.
    private func upgradeToHigherQuality(_ desc: AudioStreamDescriptor, allCandidates: [AudioStreamDescriptor], for track: Track) async {
        do {
            let (item, loader) = try await preparePlayerItem(for: desc, trackId: track.spotifyId)
            guard !Task.isCancelled,
                  currentTrack?.uri == track.uri,
                  desc.qualityRankScore > (activeStream?.qualityRankScore ?? 0) else {
                loader?.cancelAll()
                return
            }

            // Pre-verify remote HTTP asset is playable before touching the currently playing AVPlayerItem.
            if desc.dashManifestBase64 == nil {
                let playable = (try? await item.asset.load(.isPlayable)) ?? false
                guard playable, !Task.isCancelled, currentTrack?.uri == track.uri else {
                    loader?.cancelAll()
                    return
                }
            }

            let resumePos = currentTime
            let shouldKeepPlaying = isPlaying

            activeLoader?.cancelAll()
            activeLoader = loader
            pendingCandidates = allCandidates
            candidateIndex = 0
            activeStream = desc
            measuredBitrateKbps = nil
            measuredStreamBytes = nil
            observedNetworkKbps = nil

            itemStatusObs?.invalidate()
            itemStatusObs = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
                Task { @MainActor in
                    guard let self, self.player.currentItem === observedItem else { return }
                    switch observedItem.status {
                    case .readyToPlay:
                        self.isLoading = false
                        self.playbackError = nil
                        if resumePos > 0.5 {
                            await self.player.seek(
                                to: CMTime(seconds: resumePos, preferredTimescale: 1000),
                                toleranceBefore: .zero,
                                toleranceAfter: .zero
                            )
                        }
                        if shouldKeepPlaying {
                            self.player.play()
                            self.isPlaying = true
                        }
                        self.clockAnchorTrackTime = resumePos
                        self.clockAnchorWallDate = Date()
                        self.updateNowPlayingInfo()
                        self.scheduleLookahead()
                    case .failed:
                        let reason = observedItem.error?.localizedDescription ?? "Upgrade stream failed"
                        self.lastAttempts.append(SourceAttemptLog(sourceName: desc.providerName, outcome: "upgrade-failed", elapsedMs: 0, detail: reason))
                        await self.tryNextCandidate(for: track, resumeAt: self.currentTime)
                    default:
                        break
                    }
                }
            }

            player.replaceCurrentItem(with: item)
            player.volume = volume
            if shouldKeepPlaying {
                player.play()
                isPlaying = true
            }
            startBitrateMeasurement(for: desc, item: item, track: track)
            updateNowPlayingInfo()
        } catch {
            lastAttempts.append(SourceAttemptLog(sourceName: desc.providerName, outcome: "upgrade-skip", elapsedMs: 0, detail: error.localizedDescription))
        }
    }

    private func preparePlayerItem(for desc: AudioStreamDescriptor, trackId: String) async throws -> (AVPlayerItem, ChunkedStreamLoader?) {
        // 1. Tidal / Hi-Res MPEG-DASH fMP4-FLAC manifest -> remux to cached native .flac file.
        if let manifest = desc.dashManifestBase64, !manifest.isEmpty {
            let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                .appendingPathComponent("ReveraDashFlac", isDirectory: true)
            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            let dest = cacheDir.appendingPathComponent("\(trackId).flac")
            let localURL = try await DashFlacRemuxer.remuxToFile(manifestRaw: manifest, headers: desc.headers, destinationURL: dest)
            return (AVPlayerItem(url: localURL), nil)
        }

        guard let url = desc.url else {
            throw NSError(domain: "ReveraAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing audio URL"])
        }

        // 2. YouTube googlevideo.com rejects AVPlayer's open-ended `Range: bytes=0-` with HTTP 403.
        // Serve bounded 128 KB Range chunks natively in-process via AVAssetResourceLoaderDelegate.
        // shortcut: anonymous YouTube mobile streams are server-capped near ~1 MiB; connect Tidal/Qobuz/Amazon Lossless for full-track FLAC.
        let isHLS = desc.mimeType?.lowercased().contains("mpegurl") == true || url.pathExtension.lowercased() == "m3u8"
        if !isHLS, let host = url.host?.lowercased(), host.contains("googlevideo.com"),
           var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let knownLength = comps.queryItems?.first(where: { $0.name == "clen" })?.value.flatMap(Int64.init) ?? 0
            comps.scheme = "revera-stream"
            if let customURL = comps.url {
                let loader = ChunkedStreamLoader(
                    realURL: url,
                    mimeType: desc.mimeType ?? "audio/mp4",
                    knownLength: knownLength,
                    headers: desc.headers
                )
                let asset = AVURLAsset(url: customURL)
                asset.resourceLoader.setDelegate(loader, queue: loader.queue)
                return (AVPlayerItem(asset: asset), loader)
            }
        }

        let asset: AVURLAsset
        if desc.headers.isEmpty {
            asset = AVURLAsset(url: url)
        } else {
            asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": desc.headers])
        }
        return (AVPlayerItem(asset: asset), nil)
    }

    private func scheduleLookahead() {
        guard currentIndex + 1 < queue.count else { return }
        let nextTrack = queue[currentIndex + 1]
        lookaheadTask?.cancel()
        lookaheadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self else { return }
            _ = await self.resolver.resolveCandidates(track: nextTrack)
        }
    }

    // MARK: - AVAudioSession & Now Playing

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        // Note: .allowAirPlay/.allowBluetoothA2DP are invalid with .playback (throw OSStatus -50);
        // .playback routes to AirPlay and Bluetooth A2DP automatically.
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    private func attachObservers() {
        let interval = CMTime(seconds: 0.08, preferredTimescale: 1000)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 {
                    self.currentTime = sec
                    self.clockAnchorTrackTime = sec
                    self.clockAnchorWallDate = Date()
                }
                if let itemDur = self.player.currentItem?.duration.seconds, itemDur.isFinite && itemDur > 0 {
                    let prevDur = self.duration
                    self.duration = itemDur
                    if abs(prevDur - itemDur) > 0.5, let bytes = self.measuredStreamBytes, bytes > 0 {
                        self.measuredBitrateKbps = Int(((Double(bytes) * 8.0) / max(itemDur, 1.0) / 1000.0).rounded())
                    }
                }
                self.refreshAccessLogBitrate()
            }
        }

        timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            Task { @MainActor in
                guard let self else { return }
                switch p.timeControlStatus {
                case .playing:
                    self.isPlaying = true
                    self.isLoading = false
                case .waitingToPlayAtSpecifiedRate:
                    if self.player.currentItem != nil { self.isLoading = true }
                case .paused:
                    self.isPlaying = false
                @unknown default:
                    break
                }
                self.updateNowPlayingInfo()
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            Task { @MainActor in
                guard let self, let item = notif.object as? AVPlayerItem, item === self.player.currentItem else { return }
                self.next(manual: false)
            }
        }

        failObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            Task { @MainActor in
                guard let self,
                      let item = notif.object as? AVPlayerItem,
                      item === self.player.currentItem,
                      let track = self.currentTrack else { return }
                await self.tryNextCandidate(for: track, resumeAt: self.currentTime)
            }
        }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isPlaying else { return }
                self.togglePlayPause()
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(to: posEvent.positionTime) }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.name,
            MPMediaItemPropertyArtist: track.artistDisplay,
            MPMediaItemPropertyAlbumTitle: track.album?.name ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let img = currentArtworkImage {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    // MARK: - True Stream Bitrate Measurement (File / Content-Range / HLS AccessLog)

    private func startBitrateMeasurement(for desc: AudioStreamDescriptor, item: AVPlayerItem, track: Track) {
        bitrateTask?.cancel()

        // 1. Local remuxed DASH-FLAC file -> exact file size on disk.
        if let localURL = (item.asset as? AVURLAsset)?.url, localURL.isFileURL {
            if let attrs = try? FileManager.default.attributesOfItem(atPath: localURL.path),
               let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0 {
                let dur = max(duration, track.durationSeconds, 1)
                self.measuredStreamBytes = size
                self.measuredBitrateKbps = Int(((Double(size) * 8.0) / dur / 1000.0).rounded())
            }
            return
        }

        guard let remoteURL = desc.url else { return }
        let isHLS = desc.mimeType?.lowercased().contains("mpegurl") == true || remoteURL.pathExtension.lowercased() == "m3u8"
        if isHLS {
            // HLS bitrate is updated dynamically from AVPlayerItem.accessLog() as segments arrive.
            return
        }

        // Check `clen` query param first if present.
        if let comps = URLComponents(url: remoteURL, resolvingAgainstBaseURL: false),
           let clenStr = comps.queryItems?.first(where: { $0.name == "clen" })?.value,
           let clen = Int64(clenStr), clen > 0 {
            let dur = max(duration, track.durationSeconds, 1)
            self.measuredStreamBytes = clen
            self.measuredBitrateKbps = Int(((Double(clen) * 8.0) / dur / 1000.0).rounded())
            return
        }

        // 2. Direct HTTPS FLAC / M4A / MP3 stream -> 2-byte Range GET to read exact Content-Range total bytes.
        let trackUri = track.uri
        let headers = desc.headers
        let fallbackDur = max(duration, track.durationSeconds, 1)
        bitrateTask = Task { [weak self] in
            var req = URLRequest(url: remoteURL)
            req.timeoutInterval = 8
            req.setValue("bytes=0-1", forHTTPHeaderField: "Range")
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            guard let (_, resp) = try? await URLSession.shared.data(for: req),
                  !Task.isCancelled,
                  let http = resp as? HTTPURLResponse else { return }

            var totalBytes: Int64?
            if let cr = http.value(forHTTPHeaderField: "Content-Range"),
               let slash = cr.split(separator: "/").last,
               let parsed = Int64(slash), parsed > 0 {
                totalBytes = parsed
            } else if http.statusCode == 200, http.expectedContentLength > 0 {
                totalBytes = http.expectedContentLength
            }

            guard let bytes = totalBytes, bytes > 0 else { return }
            await MainActor.run {
                guard let self, self.currentTrack?.uri == trackUri else { return }
                let dur = max(self.duration, fallbackDur, 1)
                self.measuredStreamBytes = bytes
                self.measuredBitrateKbps = Int(((Double(bytes) * 8.0) / dur / 1000.0).rounded())
            }
        }
    }

    private func refreshAccessLogBitrate() {
        guard let events = player.currentItem?.accessLog()?.events, !events.isEmpty else { return }
        var totalBytes: Int64 = 0
        var totalSegDur: Double = 0
        for ev in events {
            if ev.numberOfBytesTransferred > 0 { totalBytes += ev.numberOfBytesTransferred }
            if ev.segmentsDownloadedDuration > 0 { totalSegDur += ev.segmentsDownloadedDuration }
        }
        if let last = events.last {
            if last.observedBitrate > 0 && last.observedBitrate.isFinite {
                let netKbps = Int((last.observedBitrate / 1000.0).rounded())
                if netKbps > 0 && self.observedNetworkKbps != netKbps {
                    self.observedNetworkKbps = netKbps
                }
            }
            if measuredStreamBytes == nil {
                if totalBytes > 0 && totalSegDur >= 2.0 {
                    let segKbps = Int(((Double(totalBytes) * 8.0) / totalSegDur / 1000.0).rounded())
                    if segKbps > 16 && segKbps < 10_000 && self.measuredBitrateKbps != segKbps {
                        self.measuredBitrateKbps = segKbps
                    }
                } else if last.indicatedBitrate > 0 && last.indicatedBitrate.isFinite {
                    let indKbps = Int((last.indicatedBitrate / 1000.0).rounded())
                    if indKbps > 16 && indKbps < 10_000 && self.measuredBitrateKbps != indKbps {
                        self.measuredBitrateKbps = indKbps
                    }
                }
            }
        }
    }
}

// MARK: - Native In-Process Chunked AVAssetResourceLoaderDelegate

/// Serves bounded 128 KB HTTP Range chunks directly to AVPlayer without any local HTTP proxy.
private final class ChunkedStreamLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let realURL: URL
    private let mimeType: String
    private let headers: [String: String]
    private let chunkSize: Int64 = 131_072 // 128 KB bounded Range chunks
    let queue = DispatchQueue(label: "revera.stream.loader")

    private let session: URLSession
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var totalLength: Int64

    init(realURL: URL, mimeType: String, knownLength: Int64 = 0, headers: [String: String] = [:]) {
        self.realURL = realURL
        self.mimeType = mimeType
        self.totalLength = knownLength
        self.headers = headers
        let cfg = URLSessionConfiguration.default
        cfg.httpMaximumConnectionsPerHost = 4
        self.session = URLSession(configuration: cfg)
    }

    func cancelAll() {
        queue.async {
            for t in self.tasks.values { t.cancel() }
            self.tasks.removeAll()
            self.session.invalidateAndCancel()
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        let task = Task { [weak self] in
            guard let self else { return }
            await self.handle(loadingRequest)
            self.queue.async { self.tasks.removeValue(forKey: key) }
        }
        tasks[key] = task
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel loadingRequest: AVAssetResourceLoadingRequest
    ) {
        let key = ObjectIdentifier(loadingRequest)
        tasks[key]?.cancel()
        tasks.removeValue(forKey: key)
    }

    private func handle(_ loadingRequest: AVAssetResourceLoadingRequest) async {
        do {
            if let info = loadingRequest.contentInformationRequest {
                if totalLength <= 0 {
                    let (_, total, ct) = try await fetchChunk(start: 0, end: 1)
                    if let total, total > 0 { totalLength = total }
                    info.contentType = Self.uti(for: ct ?? mimeType)
                } else {
                    info.contentType = Self.uti(for: mimeType)
                }
                info.isByteRangeAccessSupported = true
                info.contentLength = totalLength
            }

            guard let dataReq = loadingRequest.dataRequest else {
                loadingRequest.finishLoading()
                return
            }

            var offset = dataReq.currentOffset
            let targetEnd: Int64
            if dataReq.requestsAllDataToEndOfResource {
                if totalLength <= 0 {
                    let (_, total, _) = try await fetchChunk(start: 0, end: 1)
                    if let total, total > 0 { totalLength = total }
                }
                targetEnd = totalLength > 0 ? (totalLength - 1) : (offset + chunkSize - 1)
            } else {
                let reqEnd = dataReq.requestedOffset + Int64(dataReq.requestedLength) - 1
                targetEnd = totalLength > 0 ? min(reqEnd, totalLength - 1) : reqEnd
            }

            while offset <= targetEnd {
                if Task.isCancelled || loadingRequest.isCancelled { return }
                let chunkEnd = min(offset + chunkSize - 1, targetEnd)
                let (bytes, total, _) = try await fetchChunk(start: offset, end: chunkEnd)
                if let total, total > 0, totalLength <= 0 { totalLength = total }
                if Task.isCancelled || loadingRequest.isCancelled { return }
                guard !bytes.isEmpty else { break }
                dataReq.respond(with: bytes)
                offset += Int64(bytes.count)
            }

            if !Task.isCancelled && !loadingRequest.isCancelled {
                loadingRequest.finishLoading()
            }
        } catch {
            if !Task.isCancelled && !loadingRequest.isCancelled {
                loadingRequest.finishLoading(with: error)
            }
        }
    }

    private func fetchChunk(start: Int64, end: Int64) async throws -> (Data, Int64?, String?) {
        var req = URLRequest(url: realURL)
        req.timeoutInterval = 15
        req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "ReveraStreamHTTP", code: code, userInfo: [NSLocalizedDescriptionKey: "HTTP \(code) at bytes \(start)-\(end)"])
        }
        var total: Int64?
        if let cr = http.value(forHTTPHeaderField: "Content-Range"),
           let slash = cr.split(separator: "/").last,
           let parsed = Int64(slash) {
            total = parsed
        }
        return (data, total, http.mimeType)
    }

    private static func uti(for mime: String) -> String {
        let lower = mime.lowercased()
        if lower.contains("flac") { return "org.xiph.flac" }
        if lower.contains("mp4") || lower.contains("m4a") { return UTType.mpeg4Audio.identifier }
        if lower.contains("mpeg") { return UTType.mp3.identifier }
        return UTType(mimeType: lower)?.identifier ?? UTType.mpeg4Audio.identifier
    }
}
