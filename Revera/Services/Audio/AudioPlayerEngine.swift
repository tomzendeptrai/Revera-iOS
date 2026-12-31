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

public enum SleepTimerMode: Equatable {
    case off
    case countdown(endDate: Date)
    case endOfTrack
}

public struct DownloadedTrackItem: Codable, Hashable, Identifiable, Sendable {
    public let track: Track
    public let fileName: String
    public let fileSizeBytes: Int64
    public let formatLabel: String
    public let downloadedAt: Date

    public var id: String { track.spotifyId }

    public var formattedSize: String {
        String(format: "%.1f MB", Double(fileSizeBytes) / 1_048_576.0)
    }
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
            if shuffle { ensureShuffleBagPopulated() }
            scheduleLookahead()
        }
    }
    @Published public var repeatMode: RepeatMode = RepeatMode(rawValue: UserDefaults.standard.integer(forKey: "revera.player.repeat")) ?? .off {
        didSet {
            UserDefaults.standard.set(repeatMode.rawValue, forKey: "revera.player.repeat")
        }
    }
    /// Crossfade duration in seconds (0 = Off, 1...12s).
    @Published public var crossfadeSeconds: Double = {
        if UserDefaults.standard.object(forKey: "revera.player.crossfade") == nil { return 3.0 }
        return max(0, min(12, UserDefaults.standard.double(forKey: "revera.player.crossfade")))
    }() {
        didSet {
            let clamped = max(0, min(12, crossfadeSeconds.rounded()))
            if clamped != crossfadeSeconds { crossfadeSeconds = clamped; return }
            UserDefaults.standard.set(clamped, forKey: "revera.player.crossfade")
        }
    }
    /// Number of upcoming tracks to pre-cache ahead in the queue (2...5).
    @Published public var precacheCount: Int = {
        let saved = UserDefaults.standard.integer(forKey: "revera.player.precacheCount")
        return (2...5).contains(saved) ? saved : 2
    }() {
        didSet {
            let clamped = max(2, min(5, precacheCount))
            if clamped != precacheCount { precacheCount = clamped; return }
            UserDefaults.standard.set(clamped, forKey: "revera.player.precacheCount")
            scheduleLookahead()
        }
    }
    /// Device hardware output volume (0.0...1.0), synced bidirectionally with iOS system volume.
    @Published public var systemVolume: Float = AVAudioSession.sharedInstance().outputVolume
    public var systemVolumeSetter: ((Float) -> Void)?
    /// Sleep timer state & live remaining seconds.
    @Published public private(set) var sleepTimerMode: SleepTimerMode = .off
    @Published public private(set) var sleepTimerRemainingSeconds: Int = 0
    /// Offline downloaded tracks (persisted in Documents/Downloads + index.json).
    @Published public private(set) var downloadedTracks: [DownloadedTrackItem] = []
    @Published public private(set) var downloadedTrackIds: Set<String> = []
    @Published public private(set) var downloadingTrackIds: Set<String> = []
    @Published public private(set) var precachedTrackCount: Int = 0

    public var totalDownloadedBytes: Int64 {
        downloadedTracks.reduce(0) { $0 + $1.fileSizeBytes }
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

    private var player = AVPlayer()
    private var outgoingPlayer: AVPlayer?
    private var outgoingLoader: ChunkedStreamLoader?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failObserver: NSObjectProtocol?
    private var itemStatusObs: NSKeyValueObservation?
    private var timeControlObs: NSKeyValueObservation?
    private var systemVolumeObs: NSKeyValueObservation?

    private var pendingCandidates: [AudioStreamDescriptor] = []
    private var candidateIndex: Int = 0
    private var activeLoader: ChunkedStreamLoader?
    private var shuffleBag: [Int] = []
    private var shufflePlayed: Set<Int> = []
    private var shuffleHistory: [Int] = []

    private var loadTask: Task<Void, Never>?
    private var upgradeTask: Task<Void, Never>?
    private var fullRemuxTask: Task<Void, Never>?
    private var crossfadeTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var canvasTask: Task<Void, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var bitrateTask: Task<Void, Never>?
    private var lookaheadTask: Task<Void, Never>?
    private var radioTask: Task<Void, Never>?
    private var isCrossfading: Bool = false
    private var isSeeking: Bool = false
    private var seekGeneration: Int = 0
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
        attachNotificationObservers()
        attachPlayerObservers()
        observeSystemVolume()
        refreshDownloadedTrackIds()
    }

    deinit {
        if let obs = timeObserver { player.removeTimeObserver(obs) }
        if let end = endObserver { NotificationCenter.default.removeObserver(end) }
        if let fail = failObserver { NotificationCenter.default.removeObserver(fail) }
        itemStatusObs?.invalidate()
        timeControlObs?.invalidate()
        systemVolumeObs?.invalidate()
        activeLoader?.cancelAll()
        outgoingLoader?.cancelAll()
    }

    // MARK: - 60fps Smooth Playhead & Bitrate Formatting

    public func smoothCurrentTime(at date: Date = Date()) -> TimeInterval {
        if isSeeking { return currentTime }
        guard isPlaying, !isLoading, player.timeControlStatus == .playing, player.rate > 0 else {
            return currentTime
        }
        // Read AVPlayer's hardware-locked audio output clock directly so lyrics never drift after seeking.
        let live = player.currentTime().seconds
        if live.isFinite && live >= 0 {
            return min(max(duration, live), live)
        }
        let delta = max(0, min(0.25, date.timeIntervalSince(clockAnchorWallDate)))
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
        radioTask?.cancel()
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

    /// Plays a single selected track immediately (e.g. from Search) and populates Play Queue with Spotify's Song Radio recommendations.
    public func playWithSpotifyRadio(track: Track, contextName: String? = nil) {
        play(track: track, inQueue: [track], contextName: contextName ?? "Radio · \(track.name)")
        radioTask?.cancel()
        radioTask = Task { [weak self] in
            guard let self else { return }
            let recommended = await self.spotify.recommendedRadioTracks(for: track, limit: 25)
            guard !Task.isCancelled, self.currentTrack?.uri == track.uri, !recommended.isEmpty else { return }
            let existing = Set(self.queue.map(\.uri))
            let additions = recommended.filter { !existing.contains($0.uri) }
            guard !additions.isEmpty else { return }
            self.queue.append(contentsOf: additions)
            if self.shuffle {
                self.ensureShuffleBagPopulated()
            }
            self.scheduleLookahead()
        }
    }

    public func reloadCurrentTrackArtwork() {
        guard let track = currentTrack, let coverURL = track.coverURL else { return }
        Task { [weak self] in
            guard let self else { return }
            var req = URLRequest(url: coverURL)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let img = UIImage(data: data),
               self.currentTrack?.uri == track.uri {
                self.currentArtworkImage = img
                self.updateNowPlayingInfo()
            }
        }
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
        cancelCrossfade()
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
        cancelCrossfade()
        let clamped = max(0, min(seconds, max(duration, 0)))
        seekGeneration += 1
        let gen = seekGeneration
        isSeeking = true
        currentTime = clamped
        clockAnchorTrackTime = clamped
        clockAnchorWallDate = Date()

        // If a remote HTTP stream already finished caching locally in background, upgrade to the local file
        // before seeking so CoreAudio seeks sample-accurately with zero HTTP Range drift!
        if let track = currentTrack,
           let currentAsset = player.currentItem?.asset as? AVURLAsset,
           !currentAsset.url.isFileURL,
           let localURL = downloadedFileURL(forTrackId: track.spotifyId)
               ?? cachedAudioFileURL(forTrackId: track.spotifyId, isLossless: activeStream?.isLossless ?? false) {
            let wasPlaying = isPlaying
            let localItem = makePrecisePlayerItem(url: localURL)
            itemStatusObs?.invalidate()
            itemStatusObs = localItem.observe(\.status, options: [.new]) { [weak self] obs, _ in
                Task { @MainActor in
                    guard let self, self.player.currentItem === obs else { return }
                    switch obs.status {
                    case .readyToPlay:
                        self.performPreciseSeek(to: clamped, generation: gen, resumePlaying: wasPlaying)
                    case .failed:
                        if self.seekGeneration == gen { self.isSeeking = false }
                    default:
                        break
                    }
                }
            }
            player.replaceCurrentItem(with: localItem)
            player.volume = 1.0
            if let desc = activeStream {
                startBitrateMeasurement(for: desc, item: localItem, track: track)
            }
            return
        }

        performPreciseSeek(to: clamped, generation: gen, resumePlaying: nil)
    }

    private func performPreciseSeek(to target: TimeInterval, generation: Int, resumePlaying: Bool?) {
        let cmTarget = CMTime(seconds: target, preferredTimescale: 1000)
        player.seek(to: cmTarget, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.seekGeneration == generation else { return }
                let actual = self.player.currentTime().seconds
                let synced = (finished && actual.isFinite && actual >= 0) ? actual : target
                self.currentTime = synced
                self.clockAnchorTrackTime = synced
                self.clockAnchorWallDate = Date()
                self.isSeeking = false
                if let resumePlaying {
                    if resumePlaying {
                        self.player.play()
                        self.isPlaying = true
                    } else {
                        self.player.pause()
                        self.isPlaying = false
                    }
                }
                self.updateNowPlayingInfo()
            }
        }
    }

    public func toggleShuffle() {
        shuffle.toggle()
    }

    // MARK: - System Volume Sync

    private func observeSystemVolume() {
        let session = AVAudioSession.sharedInstance()
        systemVolume = session.outputVolume
        systemVolumeObs = session.observe(\.outputVolume, options: [.new]) { [weak self] s, _ in
            let vol = s.outputVolume
            Task { @MainActor in
                self?.systemVolume = vol
            }
        }
    }

    public func setSystemVolume(_ value: Float) {
        let clamped = max(0, min(1, value))
        systemVolume = clamped
        systemVolumeSetter?(clamped)
    }

    // MARK: - Sleep Timer

    public var isSleepTimerActive: Bool {
        sleepTimerMode != .off
    }

    public var sleepTimerLabel: String {
        switch sleepTimerMode {
        case .off:
            return "Off"
        case .endOfTrack:
            return "End of Track"
        case .countdown:
            let mins = sleepTimerRemainingSeconds / 60
            let secs = sleepTimerRemainingSeconds % 60
            return String(format: "%d:%02d", mins, secs)
        }
    }

    public func setSleepTimer(minutes: Int) {
        sleepTimerTask?.cancel()
        guard minutes > 0 else {
            cancelSleepTimer()
            return
        }
        let endDate = Date().addingTimeInterval(Double(minutes) * 60.0)
        sleepTimerMode = .countdown(endDate: endDate)
        sleepTimerRemainingSeconds = minutes * 60
        sleepTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                let rem = Int(ceil(endDate.timeIntervalSinceNow))
                if rem <= 0 {
                    self.sleepTimerRemainingSeconds = 0
                    await self.triggerSleepTimerFadeOut()
                    return
                }
                self.sleepTimerRemainingSeconds = rem
            }
        }
    }

    public func setSleepTimerEndOfTrack() {
        sleepTimerTask?.cancel()
        sleepTimerRemainingSeconds = 0
        sleepTimerMode = .endOfTrack
    }

    public func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepTimerMode = .off
        sleepTimerRemainingSeconds = 0
        if !isCrossfading { player.volume = 1.0 }
    }

    private func triggerSleepTimerFadeOut() async {
        cancelCrossfade()
        if isPlaying {
            let steps = 16
            for i in 1...steps {
                guard !Task.isCancelled else { break }
                player.volume = max(0, 1.0 - Float(i) / Float(steps))
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            player.pause()
            isPlaying = false
        }
        player.volume = 1.0
        sleepTimerMode = .off
        sleepTimerRemainingSeconds = 0
        updateNowPlayingInfo()
    }

    // MARK: - Queue Ordering, Pre-Cache Peek & Shuffle

    private func ensureShuffleBagPopulated() {
        guard shuffle, queue.count > 1 else { return }
        shuffleBag.removeAll { $0 == currentIndex || !queue.indices.contains($0) }
        if shuffleBag.isEmpty {
            shufflePlayed.insert(currentIndex)
            var remaining = queue.indices.filter { !shufflePlayed.contains($0) }
            if remaining.isEmpty && repeatMode == .context {
                shufflePlayed = [currentIndex]
                remaining = queue.indices.filter { $0 != currentIndex }
            }
            remaining.shuffle()
            shuffleBag = remaining
        }
    }

    private func peekNextIndex(manual: Bool) -> Int? {
        guard !queue.isEmpty else { return nil }
        if !manual && repeatMode == .track { return currentIndex }
        if shuffle && queue.count > 1 {
            ensureShuffleBagPopulated()
            if let first = shuffleBag.first { return first }
            if repeatMode == .context || manual {
                var pool = queue.indices.filter { $0 != currentIndex }
                pool.shuffle()
                shuffleBag = pool
                return shuffleBag.first
            }
            return nil
        }
        if currentIndex + 1 < queue.count { return currentIndex + 1 }
        if repeatMode == .context || (manual && repeatMode == .track) { return 0 }
        return nil
    }

    private func upcomingTrackIndices(limit: Int) -> [Int] {
        guard !queue.isEmpty, limit > 0 else { return [] }
        if shuffle && queue.count > 1 {
            ensureShuffleBagPopulated()
            return Array(shuffleBag.prefix(limit))
        }
        var out: [Int] = []
        var idx = currentIndex + 1
        while out.count < limit {
            if idx < queue.count {
                out.append(idx)
                idx += 1
            } else if repeatMode == .context, queue.count > 1 {
                idx = 0
                if idx == currentIndex || out.contains(idx) { break }
            } else {
                break
            }
        }
        return out
    }

    public func next(manual: Bool = true) {
        cancelCrossfade()
        guard !queue.isEmpty else { return }
        if !manual && sleepTimerMode == .endOfTrack {
            player.pause()
            isPlaying = false
            sleepTimerMode = .off
            updateNowPlayingInfo()
            return
        }
        // Natural track completion repeats the same song in Repeat One mode; manual skip advances to next track.
        if !manual && repeatMode == .track {
            seek(to: 0)
            player.play()
            isPlaying = true
            return
        }
        guard let nextIdx = peekNextIndex(manual: manual) else {
            player.pause()
            isPlaying = false
            return
        }
        if shuffle && queue.count > 1 {
            shufflePlayed.insert(currentIndex)
            if shuffleBag.first == nextIdx { shuffleBag.removeFirst() }
            else { shuffleBag.removeAll { $0 == nextIdx } }
            shuffleHistory.append(currentIndex)
            if shuffleHistory.count > 50 { shuffleHistory.removeFirst() }
        }
        currentIndex = nextIdx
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
        fullRemuxTask?.cancel()
        cancelCrossfade()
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
        isSeeking = false
        seekGeneration += 1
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

            // Instant offline playback when the user has already downloaded this song!
            if let offlineURL = self.downloadedFileURL(forTrackId: track.spotifyId) {
                let offlineExt = offlineURL.pathExtension.lowercased()
                let offlineDesc = AudioStreamDescriptor(
                    url: offlineURL,
                    dashManifestBase64: nil,
                    headers: [:],
                    mimeType: offlineExt == "flac" ? "audio/flac" : "audio/mp4",
                    codec: offlineExt == "flac" ? "flac" : "aac",
                    bitDepth: offlineExt == "flac" ? 16 : nil,
                    sampleRate: 44_100,
                    sourceText: "Offline Download",
                    providerId: "offline",
                    providerName: "Downloaded",
                    expiresAt: nil
                )
                self.lastAttempts = [SourceAttemptLog(sourceName: "Downloaded", outcome: "offline", elapsedMs: 0, detail: offlineURL.lastPathComponent)]
                self.pendingCandidates = [offlineDesc]
                self.candidateIndex = 0
                await self.playCandidate(at: 0, for: track)
                return
            }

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
            player.volume = 1.0
            clockAnchorTrackTime = 0
            clockAnchorWallDate = Date()
            player.play()
            isPlaying = true
            startBitrateMeasurement(for: desc, item: item, track: track)
            updateNowPlayingInfo()
            scheduleFullTrackBackgroundCache(for: desc, trackId: track.spotifyId)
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
            player.volume = 1.0
            if shouldKeepPlaying {
                player.play()
                isPlaying = true
            }
            startBitrateMeasurement(for: desc, item: item, track: track)
            updateNowPlayingInfo()
            scheduleFullTrackBackgroundCache(for: desc, trackId: track.spotifyId)
        } catch {
            lastAttempts.append(SourceAttemptLog(sourceName: desc.providerName, outcome: "upgrade-skip", elapsedMs: 0, detail: error.localizedDescription))
        }
    }

    private func makePrecisePlayerItem(url: URL, headers: [String: String] = [:]) -> AVPlayerItem {
        var opts: [String: Any] = [AVURLAssetPreferPreciseDurationAndTimingKey: true]
        if !headers.isEmpty {
            opts["AVURLAssetHTTPHeaderFieldsKey"] = headers
        }
        let asset = AVURLAsset(url: url, options: opts)
        let item = AVPlayerItem(asset: asset)
        if !url.isFileURL {
            item.preferredForwardBufferDuration = 2.5
        }
        return item
    }

    private func preparePlayerItem(
        for desc: AudioStreamDescriptor,
        trackId: String,
        allowFastChunkPreview: Bool = true
    ) async throws -> (AVPlayerItem, ChunkedStreamLoader?) {
        // 0. Instant local playback from Permanent Downloads or Pre-cache!
        if let localDownload = downloadedFileURL(forTrackId: trackId) {
            return (makePrecisePlayerItem(url: localDownload), nil)
        }
        if let cachedFile = cachedAudioFileURL(forTrackId: trackId, isLossless: desc.isLossless) {
            return (makePrecisePlayerItem(url: cachedFile), nil)
        }

        // 1. Tidal / Hi-Res MPEG-DASH fMP4-FLAC manifest -> fast-start first 4 segments (~12s) immediately,
        // then finish full track remux in background and hot-swap seamlessly at currentTime!
        if let manifest = desc.dashManifestBase64, !manifest.isEmpty {
            let dest = dashFlacCacheDir().appendingPathComponent("\(trackId).flac")
            if FileManager.default.fileExists(atPath: dest.path),
               let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path),
               let sz = attrs[.size] as? Int64, sz > 32_768 {
                return (makePrecisePlayerItem(url: dest), nil)
            }

            if allowFastChunkPreview {
                let previewURL = dashFlacCacheDir().appendingPathComponent("\(trackId).preview.flac")
                final class OnceBox: @unchecked Sendable {
                    private let lock = NSLock()
                    private var resumed = false
                    private let cont: CheckedContinuation<URL, Error>
                    init(_ cont: CheckedContinuation<URL, Error>) { self.cont = cont }
                    @discardableResult
                    func resume(_ result: Result<URL, Error>) -> Bool {
                        lock.lock()
                        defer { lock.unlock() }
                        guard !resumed else { return false }
                        resumed = true
                        cont.resume(with: result)
                        return true
                    }
                }
                let initialReadyURL: URL = try await withCheckedThrowingContinuation { cont in
                    let box = OnceBox(cont)
                    fullRemuxTask?.cancel()
                    fullRemuxTask = Task { [weak self] in
                        do {
                            let fullURL = try await DashFlacRemuxer.remuxProgressive(
                                manifestRaw: manifest,
                                headers: desc.headers,
                                initialSegmentCount: 4,
                                previewURL: previewURL,
                                destinationURL: dest,
                                onInitialReady: { readyPreview in
                                    box.resume(.success(readyPreview))
                                }
                            )
                            if !box.resume(.success(fullURL)) {
                                await MainActor.run {
                                    self?.handoffFullDashFlac(localURL: fullURL, trackId: trackId, desc: desc)
                                }
                            }
                        } catch {
                            box.resume(.failure(error))
                        }
                    }
                }
                return (makePrecisePlayerItem(url: initialReadyURL), nil)
            } else {
                let localURL = try await DashFlacRemuxer.remuxToFile(manifestRaw: manifest, headers: desc.headers, destinationURL: dest)
                return (makePrecisePlayerItem(url: localURL), nil)
            }
        }

        guard let url = desc.url else {
            throw NSError(domain: "ReveraAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing audio URL"])
        }

        if url.isFileURL {
            return (makePrecisePlayerItem(url: url), nil)
        }

        // 2. YouTube googlevideo.com rejects AVPlayer's open-ended `Range: bytes=0-` with HTTP 403.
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
                let asset = AVURLAsset(url: customURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
                asset.resourceLoader.setDelegate(loader, queue: loader.queue)
                let item = AVPlayerItem(asset: asset)
                item.preferredForwardBufferDuration = 2.5
                return (item, loader)
            }
        }

        return (makePrecisePlayerItem(url: url, headers: desc.headers), nil)
    }

    private func handoffFullDashFlac(localURL: URL, trackId: String, desc: AudioStreamDescriptor) {
        guard currentTrack?.spotifyId == trackId, !isCrossfading else { return }
        let resumePos = currentTime
        let wasPlaying = isPlaying
        let fullItem = makePrecisePlayerItem(url: localURL)
        itemStatusObs?.invalidate()
        itemStatusObs = fullItem.observe(\.status, options: [.new]) { [weak self] observed, _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === observed, observed.status == .readyToPlay else { return }
                if resumePos > 0.3 {
                    await self.player.seek(
                        to: CMTime(seconds: resumePos, preferredTimescale: 1000),
                        toleranceBefore: .zero,
                        toleranceAfter: .zero
                    )
                }
                if wasPlaying {
                    self.player.play()
                    self.isPlaying = true
                }
                self.clockAnchorTrackTime = resumePos
                self.clockAnchorWallDate = Date()
                self.updateNowPlayingInfo()
            }
        }
        player.replaceCurrentItem(with: fullItem)
        player.volume = 1.0
        if wasPlaying { player.play() }
        if let track = currentTrack {
            startBitrateMeasurement(for: desc, item: fullItem, track: track)
        }
    }

    // MARK: - Dual-AVPlayer Equal-Power Crossfade

    private func cancelCrossfade() {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        outgoingPlayer?.pause()
        outgoingPlayer = nil
        outgoingLoader?.cancelAll()
        outgoingLoader = nil
        isCrossfading = false
        player.volume = 1.0
    }

    private func maybeTriggerCrossfade() {
        guard crossfadeSeconds >= 1.0,
              isPlaying,
              !isLoading,
              !isCrossfading,
              repeatMode != .track,
              sleepTimerMode != .endOfTrack,
              duration > crossfadeSeconds + 4.0 else { return }
        let remaining = duration - currentTime
        guard remaining <= crossfadeSeconds && remaining > 0.35 else { return }
        guard let nextIdx = peekNextIndex(manual: false),
              queue.indices.contains(nextIdx),
              nextIdx != currentIndex else { return }

        isCrossfading = true
        let fadeDur = min(crossfadeSeconds, remaining)
        crossfadeTask = Task { [weak self] in
            await self?.runCrossfade(toIndex: nextIdx, duration: fadeDur)
        }
    }

    private func runCrossfade(toIndex nextIdx: Int, duration fadeDur: TimeInterval) async {
        guard queue.indices.contains(nextIdx) else { isCrossfading = false; return }
        let nextTrack = queue[nextIdx]

        let (candidates, attempts) = await resolver.resolveCandidates(track: nextTrack)
        guard !Task.isCancelled, let best = candidates.first else {
            isCrossfading = false
            return
        }

        do {
            let (nextItem, nextLoader) = try await preparePlayerItem(for: best, trackId: nextTrack.spotifyId, allowFastChunkPreview: false)
            guard !Task.isCancelled else {
                nextLoader?.cancelAll()
                isCrossfading = false
                return
            }

            if best.dashManifestBase64 == nil && !(best.url?.isFileURL ?? false) {
                _ = try? await nextItem.asset.load(.isPlayable)
                guard !Task.isCancelled else {
                    nextLoader?.cancelAll()
                    isCrossfading = false
                    return
                }
            }

            let incomingPlayer = AVPlayer(playerItem: nextItem)
            incomingPlayer.automaticallyWaitsToMinimizeStalling = true
            incomingPlayer.volume = 0.0

            // Commit queue transition & swap active player cleanly.
            if shuffle && queue.count > 1 {
                shufflePlayed.insert(currentIndex)
                if shuffleBag.first == nextIdx { shuffleBag.removeFirst() }
                else { shuffleBag.removeAll { $0 == nextIdx } }
                shuffleHistory.append(currentIndex)
                if shuffleHistory.count > 50 { shuffleHistory.removeFirst() }
            }
            currentIndex = nextIdx
            currentTrack = nextTrack
            lastAttempts = attempts
            pendingCandidates = candidates
            candidateIndex = 0
            activeStream = best
            measuredBitrateKbps = nil
            measuredStreamBytes = nil
            observedNetworkKbps = nil
            currentTime = 0
            duration = max(nextTrack.durationSeconds, 1)
            clockAnchorTrackTime = 0
            clockAnchorWallDate = Date()

            let prevPlayer = self.player
            let prevLoader = self.activeLoader
            detachPlayerObservers(from: prevPlayer)
            self.outgoingPlayer = prevPlayer
            self.outgoingLoader = prevLoader
            self.player = incomingPlayer
            self.activeLoader = nextLoader
            attachPlayerObservers()

            incomingPlayer.play()
            isPlaying = true
            isLoading = false
            startBitrateMeasurement(for: best, item: nextItem, track: nextTrack)
            loadTrackSideMetadata(for: nextTrack)
            updateNowPlayingInfo()

            let steps = 24
            let stepNs = UInt64(max(0.04, fadeDur / Double(steps)) * 1_000_000_000)
            for i in 1...steps {
                guard !Task.isCancelled else { break }
                let progress = Float(i) / Float(steps)
                let angle = progress * (.pi / 2.0)
                prevPlayer.volume = cos(angle)
                incomingPlayer.volume = sin(angle)
                try? await Task.sleep(nanoseconds: stepNs)
            }

            prevPlayer.pause()
            prevLoader?.cancelAll()
            if self.outgoingPlayer === prevPlayer { self.outgoingPlayer = nil }
            if self.outgoingLoader === prevLoader { self.outgoingLoader = nil }
            incomingPlayer.volume = 1.0
            isCrossfading = false
            scheduleLookahead()
        } catch {
            isCrossfading = false
        }
    }

    private func loadTrackSideMetadata(for track: Track) {
        canvasTask?.cancel()
        lyricsTask?.cancel()
        animatedCover = nil
        currentLyrics = nil
        isLyricsLoading = true
        availableLyricsSources = []
        currentArtworkImage = nil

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
    }

    // MARK: - Pre-Cache (2–5 Upcoming Tracks) & Permanent Offline Downloads

    private func audioCacheDir() -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ReveraAudioCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func dashFlacCacheDir() -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("ReveraDashFlac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func downloadsDir() -> URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func cachedAudioFileURL(forTrackId trackId: String, isLossless: Bool) -> URL? {
        let fm = FileManager.default
        let exts = isLossless ? ["flac"] : ["flac", "m4a", "mp3"]
        for ext in exts {
            let u = audioCacheDir().appendingPathComponent("\(trackId).\(ext)")
            if fm.fileExists(atPath: u.path),
               let sz = (try? fm.attributesOfItem(atPath: u.path))?[.size] as? Int64, sz > 32_768 {
                return u
            }
        }
        let dash = dashFlacCacheDir().appendingPathComponent("\(trackId).flac")
        if fm.fileExists(atPath: dash.path),
           let sz = (try? fm.attributesOfItem(atPath: dash.path))?[.size] as? Int64, sz > 32_768 {
            return dash
        }
        return nil
    }

    public func downloadedFileURL(forTrackId trackId: String) -> URL? {
        let dir = downloadsDir()
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return nil }
        let tag = "[\(trackId)]"
        return files.first { $0.lastPathComponent.contains(tag) && !$0.pathExtension.isEmpty && $0.pathExtension != "part" }
    }

    public func isTrackDownloaded(_ track: Track) -> Bool {
        downloadedTrackIds.contains(track.spotifyId)
    }

    public func isTrackDownloading(_ track: Track) -> Bool {
        downloadingTrackIds.contains(track.spotifyId)
    }

    private func downloadsIndexURL() -> URL {
        downloadsDir().appendingPathComponent("index.json")
    }

    public func refreshDownloadedTrackIds() {
        let dir = downloadsDir()
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey]) else {
            downloadedTracks = []
            downloadedTrackIds = []
            return
        }

        let audioExts: Set<String> = ["flac", "m4a", "mp3", "wav", "aac"]
        var indexedById: [String: DownloadedTrackItem] = [:]
        if let data = try? Data(contentsOf: downloadsIndexURL()),
           let saved = try? JSONDecoder().decode([DownloadedTrackItem].self, from: data) {
            for item in saved { indexedById[item.track.spotifyId] = item }
        }

        var items: [DownloadedTrackItem] = []
        var ids = Set<String>()
        for f in files where audioExts.contains(f.pathExtension.lowercased()) {
            let stem = f.deletingPathExtension().lastPathComponent
            guard let open = stem.lastIndex(of: "["), let close = stem.lastIndex(of: "]"), open < close else { continue }
            let id = String(stem[stem.index(after: open)..<close])
            guard !id.isEmpty else { continue }
            ids.insert(id)

            let vals = try? f.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let created = vals?.creationDate ?? Date()
            let fmt = f.pathExtension.uppercased()

            if let existing = indexedById[id] {
                items.append(DownloadedTrackItem(
                    track: existing.track,
                    fileName: f.lastPathComponent,
                    fileSizeBytes: size > 0 ? size : existing.fileSizeBytes,
                    formatLabel: existing.formatLabel.isEmpty ? fmt : existing.formatLabel,
                    downloadedAt: existing.downloadedAt
                ))
            } else {
                // Reconstruct track metadata for files downloaded before index.json existed.
                let prefix = String(stem[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
                let parts = prefix.components(separatedBy: " - ")
                let artistName = parts.count >= 2 ? parts[0] : "Unknown Artist"
                let title = parts.count >= 2 ? parts.dropFirst().joined(separator: " - ") : (prefix.isEmpty ? id : prefix)
                let reconstructed = Track(
                    uri: "spotify:track:\(id)",
                    name: title,
                    durationMs: 0,
                    artists: [ArtistRef(uri: "", name: artistName)]
                )
                items.append(DownloadedTrackItem(
                    track: reconstructed,
                    fileName: f.lastPathComponent,
                    fileSizeBytes: size,
                    formatLabel: fmt,
                    downloadedAt: created
                ))
            }
        }

        items.sort { $0.downloadedAt > $1.downloadedAt }
        downloadedTracks = items
        downloadedTrackIds = ids
        persistDownloadsIndex(items)
    }

    private func persistDownloadsIndex(_ items: [DownloadedTrackItem]) {
        if let data = try? JSONEncoder().encode(items) {
            try? data.write(to: downloadsIndexURL(), options: .atomic)
        }
    }

    public func downloadTrack(_ track: Track) {
        let trackId = track.spotifyId
        guard !downloadedTrackIds.contains(trackId), !downloadingTrackIds.contains(trackId) else { return }
        downloadingTrackIds.insert(trackId)
        Task { [weak self] in
            guard let self else { return }
            defer { Task { @MainActor in self.downloadingTrackIds.remove(trackId) } }

            let (candidates, _) = await self.resolver.resolveCandidates(track: track)
            // Prefer lossless FLAC or direct M4A/MP3 (skip HLS .m3u8 playlists when downloading standalone offline file).
            let downloadable = candidates.first(where: {
                ($0.dashManifestBase64 != nil && !$0.dashManifestBase64!.isEmpty) ||
                ($0.url != nil && !($0.mimeType?.lowercased().contains("mpegurl") == true) && $0.url?.pathExtension.lowercased() != "m3u8")
            })
            guard let desc = downloadable else { return }

            let ext = desc.isLossless || desc.dashManifestBase64 != nil ? "flac" : "m4a"
            let safeName = Self.sanitizeFilename("\(track.primaryArtist) - \(track.name)")
            let dest = self.downloadsDir().appendingPathComponent("\(safeName) [\(trackId)].\(ext)")

            do {
                if let manifest = desc.dashManifestBase64, !manifest.isEmpty {
                    let cachedDash = self.dashFlacCacheDir().appendingPathComponent("\(trackId).flac")
                    let src = try await DashFlacRemuxer.remuxToFile(manifestRaw: manifest, headers: desc.headers, destinationURL: cachedDash)
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.copyItem(at: src, to: dest)
                } else if let url = desc.url {
                    try await self.downloadURL(url, headers: desc.headers, to: dest)
                }
                let size = ((try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size] as? Int64) ?? 0
                let fmt = desc.isLossless || ext == "flac" ? (desc.bitDepth.map { "FLAC \($0)-bit" } ?? "FLAC") : "M4A"
                let entry = DownloadedTrackItem(
                    track: track,
                    fileName: dest.lastPathComponent,
                    fileSizeBytes: size,
                    formatLabel: fmt,
                    downloadedAt: Date()
                )
                var current = self.downloadedTracks.filter { $0.track.spotifyId != trackId }
                current.insert(entry, at: 0)
                self.persistDownloadsIndex(current)
                self.refreshDownloadedTrackIds()

                // Also save synced lyrics permanently so downloaded songs display lyrics offline!
                let wordSync = self.theme.wordByWordLyrics
                let extra = self.theme.extraLyricsSources
                let genius = self.theme.geniusLyricsEnabled
                await self.lyricsService.saveLyricsForOffline(
                    track: track,
                    wordSyncFirst: wordSync,
                    extraSources: extra,
                    geniusEnabled: genius
                )
            } catch {
                try? FileManager.default.removeItem(at: dest)
            }
        }
    }

    public func deleteDownload(for track: Track) {
        deleteDownload(trackId: track.spotifyId)
    }

    public func deleteDownload(trackId: String) {
        if let url = downloadedFileURL(forTrackId: trackId) {
            try? FileManager.default.removeItem(at: url)
        }
        let updated = downloadedTracks.filter { $0.track.spotifyId != trackId }
        persistDownloadsIndex(updated)
        refreshDownloadedTrackIds()
        Task { await self.lyricsService.deleteOfflineLyrics(forTrackId: trackId) }
    }

    public func deleteAllDownloads() {
        let fm = FileManager.default
        let dir = downloadsDir()
        if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
            for f in files { try? fm.removeItem(at: f) }
        }
        downloadedTracks = []
        downloadedTrackIds = []
    }

    public func clearAllAudioCaches() async {
        await resolver.clearCache()
        await lyricsService.clearCache()
        let fm = FileManager.default
        for dir in [audioCacheDir(), dashFlacCacheDir()] {
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for f in files { try? fm.removeItem(at: f) }
            }
        }
        precachedTrackCount = 0
    }

    private func scheduleFullTrackBackgroundCache(for desc: AudioStreamDescriptor, trackId: String) {
        guard desc.dashManifestBase64 == nil,
              let url = desc.url,
              !url.isFileURL,
              desc.mimeType?.lowercased().contains("mpegurl") != true,
              url.pathExtension.lowercased() != "m3u8",
              url.host?.lowercased().contains("googlevideo.com") != true else { return }
        if cachedAudioFileURL(forTrackId: trackId, isLossless: desc.isLossless) != nil { return }
        let ext = desc.isLossless ? "flac" : "m4a"
        let dest = audioCacheDir().appendingPathComponent("\(trackId).\(ext)")
        let headers = desc.headers
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            try? await self.downloadURL(url, headers: headers, to: dest)
            await MainActor.run { self.pruneAudioCacheIfNeeded() }
        }
    }

    private func scheduleLookahead() {
        let upcomingIndices = upcomingTrackIndices(limit: precacheCount)
        guard !upcomingIndices.isEmpty else { return }
        let tracksToCache = upcomingIndices.compactMap { queue.indices.contains($0) ? queue[$0] : nil }
        let wordSync = theme.wordByWordLyrics
        let extraLyrics = theme.extraLyricsSources
        let geniusLyrics = theme.geniusLyricsEnabled
        lookaheadTask?.cancel()
        lookaheadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            var readyCount = 0
            for upcoming in tracksToCache {
                guard !Task.isCancelled else { return }
                // Pre-cache both audio stream and synced word-by-word lyrics concurrently so next song starts 100% synced in 0ms!
                async let audioPair = self.resolver.resolveCandidates(track: upcoming)
                async let lyricWarm = self.lyricsService.fetchBest(
                    for: upcoming,
                    wordSyncFirst: wordSync,
                    extraSources: extraLyrics,
                    geniusEnabled: geniusLyrics
                )
                let (candidates, _) = await audioPair
                _ = await lyricWarm
                guard !Task.isCancelled else { return }
                if let best = candidates.first {
                    await self.precacheDescriptor(best, trackId: upcoming.spotifyId)
                }
                readyCount += 1
                self.precachedTrackCount = readyCount
            }
            self.pruneAudioCacheIfNeeded()
        }
    }

    private func precacheDescriptor(_ desc: AudioStreamDescriptor, trackId: String) async {
        if downloadedFileURL(forTrackId: trackId) != nil ||
            cachedAudioFileURL(forTrackId: trackId, isLossless: desc.isLossless) != nil {
            return
        }
        if let manifest = desc.dashManifestBase64, !manifest.isEmpty {
            let dest = dashFlacCacheDir().appendingPathComponent("\(trackId).flac")
            _ = try? await DashFlacRemuxer.remuxToFile(manifestRaw: manifest, headers: desc.headers, destinationURL: dest)
            return
        }
        guard let url = desc.url,
              !url.isFileURL,
              desc.mimeType?.lowercased().contains("mpegurl") != true,
              url.pathExtension.lowercased() != "m3u8",
              url.host?.lowercased().contains("googlevideo.com") != true else { return }
        let ext = desc.isLossless ? "flac" : "m4a"
        let dest = audioCacheDir().appendingPathComponent("\(trackId).\(ext)")
        try? await downloadURL(url, headers: desc.headers, to: dest)
    }

    private nonisolated func downloadURL(_ url: URL, headers: [String: String], to dest: URL) async throws {
        var req = URLRequest(url: url)
        req.timeoutInterval = 35
        for (k, v) in headers {
            let low = k.lowercased()
            if ["host", "content-length", "connection", "transfer-encoding"].contains(low) { continue }
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (tmpURL, resp) = try await URLSession.shared.download(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else {
            try? FileManager.default.removeItem(at: tmpURL)
            throw NSError(domain: "ReveraDownload", code: code, userInfo: nil)
        }
        let fm = FileManager.default
        let attrs = try fm.attributesOfItem(atPath: tmpURL.path)
        let sz = (attrs[.size] as? Int64) ?? 0
        guard sz > 32_768 && sz < 160_000_000 else {
            try? fm.removeItem(at: tmpURL)
            throw NSError(domain: "ReveraDownload", code: -1, userInfo: nil)
        }
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: tmpURL, to: dest)
    }

    private func pruneAudioCacheIfNeeded() {
        let maxFiles = max(precacheCount + 3, 8)
        let fm = FileManager.default
        var entries: [(URL, Date)] = []
        for dir in [audioCacheDir(), dashFlacCacheDir()] {
            if let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) {
                for f in files where !f.lastPathComponent.hasSuffix(".preview.flac") {
                    let mod = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    entries.append((f, mod))
                }
            }
        }
        guard entries.count > maxFiles else { return }
        let sorted = entries.sorted { $0.1 > $1.1 }
        for (oldURL, _) in sorted.dropFirst(maxFiles) {
            try? fm.removeItem(at: oldURL)
        }
    }

    private static func sanitizeFilename(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Track" : String(cleaned.prefix(80))
    }

    // MARK: - AVAudioSession & Now Playing

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        // Note: .allowAirPlay/.allowBluetoothA2DP are invalid with .playback (throw OSStatus -50);
        // .playback routes to AirPlay and Bluetooth A2DP automatically.
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    private func detachPlayerObservers(from oldPlayer: AVPlayer) {
        if let obs = timeObserver {
            oldPlayer.removeTimeObserver(obs)
            timeObserver = nil
        }
        timeControlObs?.invalidate()
        timeControlObs = nil
    }

    private func attachPlayerObservers() {
        detachPlayerObservers(from: player)
        let interval = CMTime(seconds: 0.08, preferredTimescale: 1000)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                if !self.isSeeking {
                    let sec = time.seconds
                    if sec.isFinite && sec >= 0 {
                        self.currentTime = sec
                        self.clockAnchorTrackTime = sec
                        self.clockAnchorWallDate = Date()
                    }
                }
                if let itemDur = self.player.currentItem?.duration.seconds, itemDur.isFinite && itemDur > 0 {
                    let prevDur = self.duration
                    self.duration = itemDur
                    if abs(prevDur - itemDur) > 0.5, let bytes = self.measuredStreamBytes, bytes > 0 {
                        self.measuredBitrateKbps = Int(((Double(bytes) * 8.0) / max(itemDur, 1.0) / 1000.0).rounded())
                    }
                }
                self.refreshAccessLogBitrate()
                self.maybeTriggerCrossfade()
            }
        }

        timeControlObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            Task { @MainActor in
                guard let self, p === self.player else { return }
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
    }

    private func attachNotificationObservers() {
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
