// SPDX-License-Identifier: GPL-3.0-only
// Native iOS AVPlayer playback engine with background audio, Lock Screen / Control Center integration, lossless FLAC/DASH/Blowfish playback, and queue management.

import Foundation
import AVFoundation
import MediaPlayer
import UIKit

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
    @Published public var shuffle: Bool = false
    @Published public var repeatMode: RepeatMode = .off
    @Published public var volume: Float = 1.0 {
        didSet { player.volume = volume }
    }
    @Published public private(set) var activeStream: AudioStreamDescriptor?
    @Published public private(set) var lastAttempts: [SourceAttemptLog] = []
    @Published public private(set) var playbackError: String?
    @Published public private(set) var animatedCover: CanvasMedia?
    @Published public var isCurrentTrackLiked: Bool = false

    private let resolver: AdFreeAudioResolver
    private let animatedCoverService: AnimatedCoverService
    private let spotify: SpotifyClient
    private let theme: ThemeManager

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var loadTask: Task<Void, Never>?
    private var canvasTask: Task<Void, Never>?
    private var lookaheadTask: Task<Void, Never>?
    private var currentArtworkImage: UIImage?

    public init(
        resolver: AdFreeAudioResolver,
        animatedCoverService: AnimatedCoverService,
        spotify: SpotifyClient,
        theme: ThemeManager
    ) {
        self.resolver = resolver
        self.animatedCoverService = animatedCoverService
        self.spotify = spotify
        self.theme = theme

        configureAudioSession()
        configureRemoteCommands()
        attachObservers()
    }

    deinit {
        if let obs = timeObserver { player.removeTimeObserver(obs) }
        if let end = endObserver { NotificationCenter.default.removeObserver(end) }
    }

    // MARK: - Playback Controls

    public func play(track: Track, inQueue tracks: [Track]? = nil, contextName: String = "Queue") {
        self.contextName = contextName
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
        if queue.isEmpty {
            play(track: track)
        } else {
            let insertIdx = min(currentIndex + 1, queue.count)
            queue.insert(track, at: insertIdx)
        }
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

    public func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if player.currentItem == nil, currentTrack != nil {
                startCurrentTrack()
                return
            }
            player.play()
            isPlaying = true
        }
        updateNowPlayingInfo()
    }

    public func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, max(duration, 0)))
        currentTime = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 1000)) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlayingInfo() }
        }
    }

    public func next() {
        guard !queue.isEmpty else { return }
        if repeatMode == .track {
            seek(to: 0)
            player.play()
            isPlaying = true
            return
        }
        if shuffle && queue.count > 1 {
            var nextIdx = Int.random(in: 0..<queue.count)
            if nextIdx == currentIndex { nextIdx = (currentIndex + 1) % queue.count }
            currentIndex = nextIdx
        } else if currentIndex + 1 < queue.count {
            currentIndex += 1
        } else if repeatMode == .context {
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

    // MARK: - Resolution & Playback Start

    private func startCurrentTrack() {
        guard queue.indices.contains(currentIndex) else { return }
        let track = queue[currentIndex]

        loadTask?.cancel()
        canvasTask?.cancel()
        lookaheadTask?.cancel()

        currentTrack = track
        currentTime = 0
        duration = max(track.durationSeconds, 1)
        isLoading = true
        playbackError = nil
        activeStream = nil
        animatedCover = nil
        currentArtworkImage = nil
        player.pause()
        updateNowPlayingInfo()

        // Fetch artwork, liked state, and animated cover in parallel without blocking audio start.
        Task { [weak self] in
            guard let self else { return }
            let liked = await self.spotify.isTrackLiked(uri: track.uri)
            if self.currentTrack?.uri == track.uri { self.isCurrentTrackLiked = liked }
            if let coverURL = track.coverURL,
               let (data, _) = try? await URLSession.shared.data(from: coverURL),
               let img = UIImage(data: data) {
                if self.currentTrack?.uri == track.uri {
                    self.currentArtworkImage = img
                    self.updateNowPlayingInfo()
                }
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

        loadTask = Task { [weak self] in
            guard let self else { return }
            let (desc, attempts) = await self.resolver.resolve(track: track, ahead: false)
            guard !Task.isCancelled, self.currentTrack?.uri == track.uri else { return }
            self.lastAttempts = attempts

            guard let desc else {
                self.isLoading = false
                self.isPlaying = false
                self.playbackError = "No audio source found for \"\(track.name)\""
                return
            }

            do {
                let playableURL = try await self.preparePlayableURL(for: desc, trackId: track.spotifyId)
                guard !Task.isCancelled, self.currentTrack?.uri == track.uri else { return }

                let item = AVPlayerItem(url: playableURL)
                self.activeStream = desc
                self.player.replaceCurrentItem(with: item)
                self.player.volume = self.volume
                self.player.play()
                self.isPlaying = true
                self.isLoading = false
                self.updateNowPlayingInfo()
                self.scheduleLookahead()
            } catch {
                guard !Task.isCancelled else { return }
                self.isLoading = false
                self.isPlaying = false
                self.playbackError = error.localizedDescription
            }
        }
    }

    private func preparePlayableURL(for desc: AudioStreamDescriptor, trackId: String) async throws -> URL {
        // Case 1: DASH-FLAC manifest (base64 MPD of fMP4 FLAC) -> remux into cached native .flac file.
        if let manifest = desc.dashManifestBase64, !manifest.isEmpty {
            let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
                .appendingPathComponent("ReveraDashFlac", isDirectory: true)
            try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            let dest = cacheDir.appendingPathComponent("\(trackId).flac")
            return try await DashFlacRemuxer.remuxToFile(manifestRaw: manifest, headers: desc.headers, destinationURL: dest)
        }

        guard let url = desc.url else {
            throw NSError(domain: "ReveraAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing audio URL"])
        }

        // Case 2: Stream requires custom headers or Blowfish-CBC patterned decryption -> route via local loopback HTTP proxy.
        if !desc.headers.isEmpty || desc.transform != nil {
            if let proxied = LocalMediaProxy.shared.register(
                upstreamURL: url,
                headers: desc.headers,
                mimeType: desc.mimeType,
                codec: desc.codec,
                transform: desc.transform
            ) {
                return proxied
            }
        }

        // Case 3: Plain direct URL (HLS / M4A / FLAC).
        return url
    }

    private func scheduleLookahead() {
        guard currentIndex + 1 < queue.count else { return }
        let nextTrack = queue[currentIndex + 1]
        lookaheadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self else { return }
            _ = await self.resolver.resolve(track: nextTrack, ahead: true)
        }
    }

    // MARK: - AVAudioSession & Now Playing

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.allowAirPlay, .allowBluetoothA2DP])
        try? session.setActive(true)
    }

    private func attachObservers() {
        let interval = CMTime(seconds: 0.2, preferredTimescale: 1000)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let sec = time.seconds
                if sec.isFinite && sec >= 0 { self.currentTime = sec }
                if let itemDur = self.player.currentItem?.duration.seconds, itemDur.isFinite && itemDur > 0 {
                    self.duration = itemDur
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            Task { @MainActor in
                guard let self, let item = notif.object as? AVPlayerItem, item === self.player.currentItem else { return }
                self.next()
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
}
