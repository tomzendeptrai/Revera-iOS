// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import AVFoundation
import AVKit
import MediaPlayer
import UIKit

/// Global cache-busting token bumped when the user refreshes Spotify metadata & cover artwork.
@MainActor
public final class ImageCacheBuster: ObservableObject {
    public static let shared = ImageCacheBuster()
    @Published public var version: Int = 0
    public func bump() { version += 1 }
}

/// High-speed in-memory decoded UIImage cache with request coalescing and off-main-thread decoding.
public final class ArtworkImageCache: @unchecked Sendable {
    public static let shared = ArtworkImageCache()

    private let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 400
        c.totalCostLimit = 80 * 1024 * 1024
        return c
    }()
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache.shared
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.timeoutIntervalForRequest = 10
        return URLSession(configuration: cfg)
    }()
    private let lock = NSLock()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    public func cachedImage(for url: URL?) -> UIImage? {
        guard let url else { return nil }
        return cache.object(forKey: url as NSURL)
    }

    public func clearAll() {
        cache.removeAllObjects()
        lock.lock()
        let tasks = inFlight.values
        inFlight.removeAll()
        lock.unlock()
        for t in tasks { t.cancel() }
    }

    public func load(url: URL, ignoreCache: Bool = false) async -> UIImage? {
        if !ignoreCache, let hit = cache.object(forKey: url as NSURL) {
            return hit
        }
        lock.lock()
        if !ignoreCache, let existing = inFlight[url] {
            lock.unlock()
            return await existing.value
        }
        let task = Task<UIImage?, Never> {
            var req = URLRequest(url: url)
            req.cachePolicy = ignoreCache ? .reloadIgnoringLocalCacheData : .returnCacheDataElseLoad
            guard let (data, resp) = try? await self.session.data(for: req),
                  (resp as? HTTPURLResponse)?.statusCode == 200,
                  let raw = UIImage(data: data) else {
                return nil
            }
            let decoded = raw.preparingForDisplay() ?? raw
            let cost = Int(decoded.size.width * decoded.size.height * decoded.scale * decoded.scale * 4)
            self.cache.setObject(decoded, forKey: url as NSURL, cost: max(cost, 1))
            return decoded
        }
        inFlight[url] = task
        lock.unlock()

        let result = await task.value
        lock.lock()
        inFlight.removeValue(forKey: url)
        lock.unlock()
        return result
    }
}

public struct ArtworkImage: View {
    public let url: URL?
    public let cornerRadius: CGFloat
    public let fallbackIcon: String
    @ObservedObject private var cacheBuster = ImageCacheBuster.shared
    @State private var loadedImage: UIImage?
    @State private var loadedVersion: Int = -1

    public init(url: URL?, cornerRadius: CGFloat = 8, fallbackIcon: String = "music.note") {
        self.url = url
        self.cornerRadius = cornerRadius
        self.fallbackIcon = fallbackIcon
    }

    public var body: some View {
        let displayImage: UIImage? = {
            if let hit = ArtworkImageCache.shared.cachedImage(for: url) { return hit }
            if loadedVersion == cacheBuster.version { return loadedImage }
            return nil
        }()

        Color.clear
            .overlay {
                if let img = displayImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color.white.opacity(0.08)
                        Image(systemName: fallbackIcon)
                            .font(.system(size: 20))
                            .foregroundStyle(.white.opacity(0.38))
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .task(id: "\(url?.absoluteString ?? "nil")-\(cacheBuster.version)") {
                guard let url else { loadedImage = nil; return }
                if let hit = ArtworkImageCache.shared.cachedImage(for: url) {
                    loadedImage = hit
                    loadedVersion = cacheBuster.version
                    return
                }
                let fetched = await ArtworkImageCache.shared.load(url: url)
                if !Task.isCancelled {
                    loadedImage = fetched
                    loadedVersion = cacheBuster.version
                }
            }
    }
}

public struct LikedSongsTileArt: View {
    public let cornerRadius: CGFloat
    public init(cornerRadius: CGFloat = 8) { self.cornerRadius = cornerRadius }

    public var body: some View {
        LinearGradient(
            colors: [Color(hex: "#450AF5"), Color(hex: "#8E8EE5"), Color(hex: "#C4EFD9")],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay(
            Image(systemName: "heart.fill")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
        )
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Looping muted video view for Spotify Canvas & Apple Music animated covers.
public struct LoopingVideoView: UIViewRepresentable {
    public let url: URL
    public let isPaused: Bool

    public init(url: URL, isPaused: Bool = false) {
        self.url = url
        self.isPaused = isPaused
    }

    public func makeUIView(context: Context) -> PlayerLayerUIView {
        let view = PlayerLayerUIView()
        context.coordinator.configure(url: url, in: view)
        return view
    }

    public func updateUIView(_ uiView: PlayerLayerUIView, context: Context) {
        context.coordinator.update(url: url, isPaused: isPaused, in: uiView)
    }

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public final class Coordinator {
        private var currentURL: URL?
        private var queuePlayer: AVQueuePlayer?
        private var looper: AVPlayerLooper?

        func configure(url: URL, in view: PlayerLayerUIView) {
            currentURL = url
            let item = AVPlayerItem(url: url)
            let qp = AVQueuePlayer()
            qp.isMuted = true
            qp.actionAtItemEnd = .none
            let lp = AVPlayerLooper(player: qp, templateItem: item)
            self.queuePlayer = qp
            self.looper = lp
            view.playerLayer.player = qp
            view.playerLayer.videoGravity = .resizeAspectFill
            qp.play()
        }

        func update(url: URL, isPaused: Bool, in view: PlayerLayerUIView) {
            if currentURL != url {
                queuePlayer?.pause()
                looper = nil
                configure(url: url, in: view)
            }
            if isPaused { queuePlayer?.pause() }
            else { queuePlayer?.play() }
        }
    }

    public final class PlayerLayerUIView: UIView {
        public override class var layerClass: AnyClass { AVPlayerLayer.self }
        public var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// Native iOS AirPlay / Bluetooth output selector.
public struct AirPlayRouteButton: UIViewRepresentable {
    public var tintColor: UIColor = .white

    public init(tintColor: UIColor = .white) { self.tintColor = tintColor }

    public func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = tintColor
        picker.activeTintColor = UIColor(Color(hex: "#1DB954"))
        picker.prioritizesVideoDevices = false
        return picker
    }

    public func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
    }
}

/// Hidden MPVolumeView bridge that lets a custom Apple Music slider adjust iOS hardware system volume.
public struct SystemVolumeBridge: UIViewRepresentable {
    @EnvironmentObject var player: AudioPlayerEngine

    public init() {}

    public func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: -2000, y: -2000, width: 1, height: 1))
        view.alpha = 0.001
        view.isUserInteractionEnabled = false
        bindSetter(for: view)
        return view
    }

    public func updateUIView(_ uiView: MPVolumeView, context: Context) {
        bindSetter(for: uiView)
    }

    private func bindSetter(for volumeView: MPVolumeView) {
        player.systemVolumeSetter = { [weak volumeView] value in
            guard let slider = volumeView?.subviews.compactMap({ $0 as? UISlider }).first else { return }
            DispatchQueue.main.async {
                slider.setValue(value, animated: false)
                slider.sendActions(for: .valueChanged)
            }
        }
    }
}

public struct TrackRowView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine

    public let track: Track
    public let indexNumber: Int?
    public let showArtwork: Bool
    public let onTap: () -> Void

    public init(track: Track, indexNumber: Int? = nil, showArtwork: Bool = true, onTap: @escaping () -> Void) {
        self.track = track
        self.indexNumber = indexNumber
        self.showArtwork = showArtwork
        self.onTap = onTap
    }

    private var isCurrent: Bool { player.currentTrack?.uri == track.uri }

    public var body: some View {
        HStack(spacing: 12) {
            if let num = indexNumber {
                Text("\(num)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(isCurrent ? theme.accent : theme.muted)
                    .frame(width: 22, alignment: .trailing)
            }
            if showArtwork {
                ArtworkImage(url: track.coverURL, cornerRadius: 6)
                    .frame(width: 48, height: 48)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(track.name)
                    .font(.subheadline.weight(isCurrent ? .semibold : .medium))
                    .foregroundStyle(isCurrent ? theme.accent : theme.text)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if track.explicit {
                        Text("E")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.white.opacity(0.65))
                            .clipShape(RoundedRectangle(cornerRadius: 2))
                    }
                    Text(track.artistDisplay)
                        .font(.caption)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }
            }
            Spacer()
            Menu {
                Button { player.playNext(track) } label: {
                    Label("Play Next", systemImage: "text.insert")
                }
                Button { player.addToQueue(track) } label: {
                    Label("Add to Queue", systemImage: "text.append")
                }
                if let artist = track.artists.first {
                    Button {
                        app.navigate(to: .artist(uri: artist.uri, name: artist.name, imageURL: track.coverURL))
                    } label: {
                        Label("Go to Artist", systemImage: "person.wave.2")
                    }
                }
                if let album = track.album {
                    Button {
                        app.navigate(to: .album(uri: album.uri, title: album.name, coverURL: album.coverURL ?? track.coverURL))
                    } label: {
                        Label("Go to Album", systemImage: "square.stack")
                    }
                }
                if player.isTrackDownloaded(track) {
                    Button(role: .destructive) { player.deleteDownload(for: track) } label: {
                        Label("Remove Download", systemImage: "trash")
                    }
                } else {
                    Button { player.downloadTrack(track) } label: {
                        Label(
                            player.isTrackDownloading(track) ? "Downloading..." : "Download Song",
                            systemImage: "arrow.down.circle"
                        )
                    }
                    .disabled(player.isTrackDownloading(track))
                }
            } label: {
                Image(systemName: "ellipsis")
                    .foregroundStyle(theme.muted)
                    .frame(width: 32, height: 32)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

public func formatDuration(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite && seconds >= 0 else { return "0:00" }
    let total = Int(seconds)
    return String(format: "%d:%02d", total / 60, total % 60)
}
