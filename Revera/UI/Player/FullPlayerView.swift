// SPDX-License-Identifier: GPL-3.0-only
// Native Apple Liquid Glass Full Player (Immersive & Classic looks), Animated Covers, Quality Sheet, and Queue Sheet.

import SwiftUI
import UIKit

public struct FullPlayerView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.dismiss) private var dismiss

    @State private var showLyrics: Bool = false
    @State private var showQueue: Bool = false
    @State private var showQualitySheet: Bool = false
    @State private var isScrubbing: Bool = false
    @State private var scrubPosition: TimeInterval = 0

    public var body: some View {
        ZStack {
            backdropLayer

            if let track = player.currentTrack {
                if theme.lookMode == .immersive {
                    immersiveBody(track)
                } else {
                    classicBody(track)
                }
            } else {
                VStack(spacing: 16) {
                    Text("Nothing Playing").foregroundStyle(.white)
                    Button("Close") { dismiss() }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .reveraGlassCapsule()
                }
            }
        }
        .sheet(isPresented: $showLyrics) {
            LyricsView()
                .environmentObject(app)
                .environmentObject(theme)
                .environmentObject(player)
        }
        .sheet(isPresented: $showQueue) {
            QueueSheetView()
                .environmentObject(theme)
                .environmentObject(player)
                .reveraSheetMaterial()
        }
        .sheet(isPresented: $showQualitySheet) {
            SoundQualitySheetView()
                .environmentObject(app)
                .environmentObject(theme)
                .environmentObject(player)
                .reveraSheetMaterial()
        }
    }

    // MARK: - Backdrop (Blurred Artwork Mesh OR Full-bleed Spotify Canvas Video)

    @ViewBuilder
    private var backdropLayer: some View {
        ZStack {
            if theme.animatedCoversEnabled, let canvas = player.animatedCover, !canvas.isSquare {
                LoopingVideoView(url: canvas.videoURL, isPaused: !player.isPlaying)
                    .ignoresSafeArea()
                LinearGradient(
                    colors: [.black.opacity(0.35), .black.opacity(0.2), .black.opacity(0.78)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
            } else {
                Color(hex: theme.lookMode == .immersive ? "#1C1C20" : "#153827").ignoresSafeArea()
                if let url = player.currentTrack?.coverURL {
                    AsyncImage(url: url) { phase in
                        if case .success(let img) = phase {
                            img.resizable()
                                .aspectRatio(contentMode: .fill)
                                .blur(radius: 68)
                                .scaleEffect(1.3)
                                .opacity(0.68)
                                .ignoresSafeArea()
                        }
                    }
                }
                LinearGradient(
                    colors: [.black.opacity(0.2), .black.opacity(0.55), .black.opacity(0.88)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()
            }
        }
    }

    // MARK: - Immersive Liquid Glass Player

    private func immersiveBody(_ track: Track) -> some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.white.opacity(0.38))
                .frame(width: 40, height: 5)
                .padding(.top, 10)
                .onTapGesture { dismiss() }

            Spacer(minLength: 14)

            if !(theme.animatedCoversEnabled && player.animatedCover?.isSquare == false) {
                squareCoverView(track, cornerRadius: 16)
                    .frame(maxWidth: 330, maxHeight: 330)
                    .aspectRatio(1, contentMode: .fit)
                    .shadow(color: .black.opacity(0.45), radius: 24, y: 12)
                    .padding(.horizontal, 24)
            } else {
                Spacer()
            }

            Spacer(minLength: 18)

            // Title, Artist, Lossless Badge + Liquid Glass Star & Menu buttons
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(track.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(track.artistDisplay)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)

                    Button { showQualitySheet = true } label: {
                        HStack(spacing: 5) {
                            if player.activeStream?.isLossless == true {
                                Image(systemName: "waveform")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(theme.accent)
                            }
                            Text(player.activeStream?.qualityLine ?? (player.isLoading ? "Resolving stream..." : "Tap for audio source"))
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .reveraGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
                Spacer()

                ReveraGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button { player.toggleLikeCurrentTrack() } label: {
                            Image(systemName: player.isCurrentTrackLiked ? "star.fill" : "star")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(player.isCurrentTrackLiked ? theme.accent : .white)
                                .frame(width: 38, height: 38)
                                .reveraGlassCircle(interactive: true)
                        }
                        .buttonStyle(.plain)

                        Menu {
                            Button { showQualitySheet = true } label: { Label("Sound Quality & Sources", systemImage: "waveform") }
                            Button { player.retryCurrentTrack() } label: { Label("Retry Stream", systemImage: "arrow.clockwise") }
                            Button { showLyrics = true } label: { Label("Synced Lyrics", systemImage: "quote.bubble") }
                            Button { showQueue = true } label: { Label("Queue", systemImage: "list.bullet") }
                            if let canvas = player.animatedCover {
                                Label("Cover: \(canvas.source)", systemImage: "sparkles.tv")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .reveraGlassCircle(interactive: true)
                        }
                    }
                }
            }
            .padding(.horizontal, 24)

            if let err = player.playbackError {
                HStack(spacing: 8) {
                    Text(err).font(.caption).foregroundStyle(.red.opacity(0.95)).lineLimit(2)
                    Spacer()
                    Button("Retry") { player.retryCurrentTrack() }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .reveraGlassCapsule()
                }
                .padding(.horizontal, 24)
                .padding(.top, 8)
            }

            scrubberView(remainingNegative: true)
                .padding(.horizontal, 24)
                .padding(.top, 16)

            // Main Transport Controls
            HStack(spacing: 48) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white)
                }
                Button { player.togglePlayPause() } label: {
                    if player.isLoading {
                        ProgressView().tint(.white).scaleEffect(1.35)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 46))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 60, height: 60)
                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white)
                }
            }
            .padding(.top, 14)

            // Volume Slider
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill").font(.caption2).foregroundStyle(.white.opacity(0.6))
                Slider(value: $player.volume, in: 0...1)
                    .tint(.white)
                Image(systemName: "speaker.wave.3.fill").font(.caption2).foregroundStyle(.white.opacity(0.6))
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)

            // Bottom Liquid Glass Action Bar (Lyrics, AirPlay, Queue)
            ReveraGlassGroup(spacing: 16) {
                HStack {
                    Button { showLyrics = true } label: {
                        Image(systemName: "quote.bubble")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 48, height: 44)
                            .reveraGlassCircle(interactive: true)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    HStack(spacing: 6) {
                        AirPlayRouteButton(tintColor: .white)
                            .frame(width: 28, height: 28)
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 8)
                    .reveraGlassCapsule(interactive: true)

                    Spacer()

                    Button { showQueue = true } label: {
                        Image(systemName: "list.bullet")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 48, height: 44)
                            .reveraGlassCircle(interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 16)
            .padding(.bottom, 16)
        }
    }

    // MARK: - Classic Player

    private func classicBody(_ track: Track) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.down")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .reveraGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
                Spacer()
                VStack(spacing: 1) {
                    Text("PLAYING FROM")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    Text(player.contextName)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                Spacer()
                Button { showQualitySheet = true } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3)
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .reveraGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            Spacer(minLength: 14)

            if !(theme.animatedCoversEnabled && player.animatedCover?.isSquare == false) {
                squareCoverView(track, cornerRadius: 12)
                    .frame(maxWidth: 330, maxHeight: 330)
                    .aspectRatio(1, contentMode: .fit)
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 10)
                    .padding(.horizontal, 24)
            } else {
                Spacer()
            }

            Spacer(minLength: 18)

            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(track.artistDisplay)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer()
                Button { player.toggleLikeCurrentTrack() } label: {
                    Image(systemName: player.isCurrentTrackLiked ? "checkmark.circle.fill" : "plus.circle")
                        .font(.title2)
                        .foregroundStyle(player.isCurrentTrackLiked ? theme.accent : .white)
                }
            }
            .padding(.horizontal, 24)

            if let err = player.playbackError {
                HStack {
                    Text(err).font(.caption).foregroundStyle(.red).lineLimit(1)
                    Spacer()
                    Button("Retry") { player.retryCurrentTrack() }.font(.caption.bold()).foregroundStyle(.white)
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
            }

            scrubberView(remainingNegative: false)
                .padding(.horizontal, 24)
                .padding(.top, 14)

            HStack {
                Button { player.shuffle.toggle() } label: {
                    Image(systemName: "shuffle")
                        .font(.title3)
                        .foregroundStyle(player.shuffle ? theme.accent : .white.opacity(0.8))
                }
                Spacer()
                Button { player.previous() } label: {
                    Image(systemName: "backward.end.fill").font(.title).foregroundStyle(.white)
                }
                Spacer()
                Button { player.togglePlayPause() } label: {
                    ZStack {
                        Circle().fill(.white).frame(width: 64, height: 64)
                        if player.isLoading {
                            ProgressView().tint(.black)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title2)
                                .foregroundStyle(.black)
                        }
                    }
                }
                Spacer()
                Button { player.next() } label: {
                    Image(systemName: "forward.end.fill").font(.title).foregroundStyle(.white)
                }
                Spacer()
                Button { player.cycleRepeatMode() } label: {
                    Image(systemName: player.repeatMode == .track ? "repeat.1" : "repeat")
                        .font(.title3)
                        .foregroundStyle(player.repeatMode == .off ? .white.opacity(0.8) : theme.accent)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)

            HStack {
                HStack(spacing: 6) {
                    AirPlayRouteButton(tintColor: UIColor(theme.accent))
                        .frame(width: 24, height: 24)
                    Button { showQualitySheet = true } label: {
                        Text(player.activeStream?.qualityLine ?? "This iPhone")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(theme.accent)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Button { showQueue = true } label: {
                    Image(systemName: "list.bullet")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)

            Button { showLyrics = true } label: {
                HStack {
                    Text("Lyrics")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(Color.black.opacity(0.28), in: Circle())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .reveraGlassCard(cornerRadius: 16, interactive: true)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private func squareCoverView(_ track: Track, cornerRadius: CGFloat) -> some View {
        if theme.animatedCoversEnabled, let canvas = player.animatedCover, canvas.isSquare {
            LoopingVideoView(url: canvas.videoURL, isPaused: !player.isPlaying)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            ArtworkImage(url: track.coverURL, cornerRadius: cornerRadius)
        }
    }

    private func scrubberView(remainingNegative: Bool) -> some View {
        let dur = max(player.duration, 1)
        let current = isScrubbing ? scrubPosition : player.currentTime
        return VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { current },
                    set: { scrubPosition = $0 }
                ),
                in: 0...dur,
                onEditingChanged: { editing in
                    isScrubbing = editing
                    if !editing { player.seek(to: scrubPosition) }
                }
            )
            .tint(.white)

            HStack {
                Text(formatDuration(current))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
                Spacer()
                Text(remainingNegative ? "-\(formatDuration(max(0, dur - current)))" : formatDuration(dur))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
            }
        }
    }
}

// MARK: - Queue Sheet

struct QueueSheetView: View {
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let current = player.currentTrack {
                    Section("Now Playing") {
                        TrackRowView(track: current) { dismiss() }
                            .listRowBackground(Color.white.opacity(0.06))
                    }
                }
                if player.currentIndex + 1 < player.queue.count {
                    Section("Next Up") {
                        ForEach(Array(player.queue[(player.currentIndex + 1)...].enumerated()), id: \.element.uri) { offset, track in
                            let actualIndex = player.currentIndex + 1 + offset
                            TrackRowView(track: track) {
                                player.skipToQueueIndex(actualIndex)
                                dismiss()
                            }
                            .listRowBackground(Color.white.opacity(0.06))
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - Sound Quality & Source Diagnostics Sheet

struct SoundQualitySheetView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Active Stream") {
                    if let s = player.activeStream {
                        LabeledContent("Provider", value: s.providerName)
                        LabeledContent("Quality", value: s.qualityLine)
                        if let codec = s.codec { LabeledContent("Codec", value: codec.uppercased()) }
                        if let bd = s.bitDepth { LabeledContent("Bit Depth", value: "\(bd)-bit") }
                        if let sr = s.sampleRate { LabeledContent("Sample Rate", value: "\(sr) Hz") }
                        if s.dashManifestBase64 != nil { LabeledContent("Transport", value: "DASH-FLAC Native Remux") }
                    } else {
                        Text("No active stream").foregroundStyle(theme.muted)
                    }
                    Button("Retry Playback") {
                        player.retryCurrentTrack()
                        dismiss()
                    }
                    .foregroundStyle(theme.accent)
                }
                .listRowBackground(Color.white.opacity(0.06))

                Section("Source Resolution Log") {
                    ForEach(player.lastAttempts) { attempt in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(attempt.sourceName).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("\(attempt.outcome) · \(attempt.elapsedMs) ms")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(attempt.outcome == "found" || attempt.outcome == "cached" ? theme.accent : theme.muted)
                            }
                            if let d = attempt.detail {
                                Text(d).font(.caption).foregroundStyle(theme.muted)
                            }
                        }
                    }
                }
                .listRowBackground(Color.white.opacity(0.06))
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Sound Quality")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
