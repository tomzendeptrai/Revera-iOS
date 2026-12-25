// SPDX-License-Identifier: GPL-3.0-only

import SwiftUI
import AVFoundation
import AVKit
import UIKit

public struct ArtworkImage: View {
    public let url: URL?
    public let cornerRadius: CGFloat
    public let fallbackIcon: String

    public init(url: URL?, cornerRadius: CGFloat = 8, fallbackIcon: String = "music.note") {
        self.url = url
        self.cornerRadius = cornerRadius
        self.fallbackIcon = fallbackIcon
    }

    public var body: some View {
        Color.clear
            .overlay {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        ZStack {
                            Color.white.opacity(0.08)
                            Image(systemName: fallbackIcon)
                                .font(.system(size: 20))
                                .foregroundStyle(.white.opacity(0.38))
                        }
                    }
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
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

public struct TrackRowView: View {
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
