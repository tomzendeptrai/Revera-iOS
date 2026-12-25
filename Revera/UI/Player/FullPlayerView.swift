// SPDX-License-Identifier: GPL-3.0-only
// Phone-Optimized Native Apple Music & Revera Immersive Full Player:
// - Strict GeometryReader screen-width constraint (backdrop placed in .background so scaledToFill NEVER widens ZStack!)
// - Native swipe-down sheet dismissal + inline 2-line live wave karaoke preview + full Apple Music inline lyrics mode
// - Capsule scrub & volume sliders + live measured audio bitrate badge (kbps)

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
    @State private var showLyricsSourceSheet: Bool = false
    @State private var isScrubbing: Bool = false
    @State private var scrubFraction: Double = 0

    public init() {}

    public var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            Group {
                if let track = player.currentTrack {
                    if theme.lookMode == .immersive || showLyrics {
                        appleMusicImmersiveBody(track, width: w, height: h)
                    } else {
                        classicBody(track, width: w, height: h)
                    }
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "music.note")
                            .font(.system(size: 40))
                            .foregroundStyle(.white.opacity(0.45))
                        Text("Not Playing")
                            .font(.headline)
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: w, height: h)
            .clipped()
            .background {
                backdropLayer(width: w, height: h)
            }
        }
        .onAppear {
            if app.openFullPlayerInLyrics {
                showLyrics = true
                app.openFullPlayerInLyrics = false
            }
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
        .sheet(isPresented: $showLyricsSourceSheet) {
            LyricsSourcePickerSheet()
                .environmentObject(player)
                .environmentObject(theme)
                .reveraSheetMaterial()
        }
    }

    // MARK: - Strictly Bounded Backdrop (Never expands parent container horizontally!)

    @ViewBuilder
    private func backdropLayer(width: CGFloat, height: CGFloat) -> some View {
        Color(hex: theme.lookMode == .immersive ? "#18191E" : "#153827")
            .overlay {
                if !showLyrics, theme.animatedCoversEnabled, let canvas = player.animatedCover, !canvas.isSquare {
                    LoopingVideoView(url: canvas.videoURL, isPaused: !player.isPlaying)
                } else if let url = player.currentTrack?.coverURL {
                    AsyncImage(url: url) { phase in
                        if case .success(let img) = phase {
                            img.resizable()
                                .scaledToFill()
                                .frame(width: width, height: height)
                                .blur(radius: 68)
                                .scaleEffect(1.3)
                                .opacity(showLyrics ? 0.76 : 0.70)
                        }
                    }
                }
            }
            .overlay {
                LinearGradient(
                    colors: [
                        .black.opacity(showLyrics ? 0.25 : 0.20),
                        .black.opacity(showLyrics ? 0.38 : 0.45),
                        .black.opacity(0.84)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipped()
            .ignoresSafeArea()
    }

    // MARK: - Apple Music / Revera Unified Body (Phone-Safe Width & Height)

    private func appleMusicImmersiveBody(_ track: Track, width: CGFloat, height: CGFloat) -> some View {
        let compactPhone = height < 730 || width <= 380
        let coverSide = min(width - 48, height * (compactPhone ? 0.36 : 0.40))

        return VStack(spacing: 0) {
            Spacer().frame(height: compactPhone ? 16 : 20)

            if showLyrics {
                appleMusicCompactHeader(track)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))

                AppleMusicInlineLyricsScroll(containerWidth: width) {
                    showLyricsSourceSheet = true
                }
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .transition(.opacity)
            } else {
                Spacer(minLength: 6)

                if !(theme.animatedCoversEnabled && player.animatedCover?.isSquare == false) {
                    squareCoverView(track, cornerRadius: 16)
                        .frame(width: coverSide, height: coverSide)
                        .shadow(color: .black.opacity(0.48), radius: 24, y: 12)
                        .scaleEffect(player.isPlaying ? 1.0 : 0.88)
                        .animation(.spring(response: 0.45, dampingFraction: 0.78), value: player.isPlaying)
                } else {
                    Spacer()
                }

                Spacer(minLength: 10)

                // Always-visible 2-line live wave karaoke preview right above Song Title
                InlineNowPlayingLyricsPreview {
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        showLyrics = true
                    }
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 6)

                // Title, Artist + Circular Glass Star & Menu buttons
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.name)
                            .font(.system(size: compactPhone ? 20 : 22, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.artistDisplay)
                            .font(.system(size: compactPhone ? 16 : 17.5))
                            .foregroundStyle(.white.opacity(0.70))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    ReveraGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            Button { player.toggleLikeCurrentTrack() } label: {
                                Image(systemName: player.isCurrentTrackLiked ? "star.fill" : "star")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(player.isCurrentTrackLiked ? theme.accent : .white.opacity(0.9))
                                    .frame(width: 36, height: 36)
                                    .reveraGlassCircle(interactive: true)
                            }
                            .buttonStyle(.plain)

                            overflowMenuButton
                        }
                    }
                }
                .padding(.horizontal, 22)
            }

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
                .padding(.horizontal, 22)
                .padding(.top, 6)
            }

            // Shared Apple Music Capsule Progress Scrubber + Live Bitrate Center Badge
            appleMusicScrubberSection
                .padding(.horizontal, 22)
                .padding(.top, showLyrics ? 8 : (compactPhone ? 12 : 16))

            // Shared Apple Music Transport Controls
            HStack(spacing: compactPhone ? 46 : 54) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: compactPhone ? 26 : 29, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button { player.togglePlayPause() } label: {
                    if player.isLoading {
                        ProgressView().tint(.white).scaleEffect(1.3)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: compactPhone ? 40 : 44, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
                .frame(width: 58, height: 52)

                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: compactPhone ? 26 : 29, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, showLyrics ? 10 : (compactPhone ? 12 : 16))

            // Shared Apple Music Capsule Volume Bar
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
                AppleMusicCapsuleSlider(
                    value: Binding(
                        get: { Double(player.volume) },
                        set: { player.volume = Float($0) }
                    ),
                    trackHeight: 5.5,
                    expandedHeight: 10
                )
                .frame(height: 15)
                Image(systemName: "speaker.wave.3.fill")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.horizontal, 22)
            .padding(.top, showLyrics ? 10 : (compactPhone ? 12 : 18))

            // Shared Apple Music Bottom Action Row (Lyrics toggle pill, AirPlay, Queue — fits 100% inside 375pt!)
            HStack {
                Button {
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        showLyrics.toggle()
                    }
                } label: {
                    Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(showLyrics ? .black : .white.opacity(0.82))
                        .frame(width: 40, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(showLyrics ? Color.white.opacity(0.90) : Color.clear)
                        )
                }
                .buttonStyle(.plain)

                Spacer()

                AirPlayRouteButton(tintColor: UIColor.white.withAlphaComponent(0.82))
                    .frame(width: 32, height: 32)

                Spacer()

                Button { showQueue = true } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.82))
                        .frame(width: 40, height: 34)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 34)
            .padding(.top, 10)
            .padding(.bottom, compactPhone ? 12 : 16)
        }
        .frame(width: width)
    }

    private func appleMusicCompactHeader(_ track: Track) -> some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                    showLyrics = false
                }
            } label: {
                HStack(spacing: 11) {
                    ArtworkImage(url: track.coverURL, cornerRadius: 8)
                        .frame(width: 44, height: 44)
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(track.name)
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.artistDisplay)
                            .font(.system(size: 13.5))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            overflowMenuButton
        }
    }

    private var overflowMenuButton: some View {
        Menu {
            Button { showQualitySheet = true } label: {
                Label("Bitrate & Sound Quality", systemImage: "waveform.badge.magnifyingglass")
            }
            Button { showLyricsSourceSheet = true } label: {
                Label("Switch Lyrics Source", systemImage: "quote.bubble")
            }
            Button { player.toggleLikeCurrentTrack() } label: {
                Label(player.isCurrentTrackLiked ? "Remove from Liked Songs" : "Save to Liked Songs",
                      systemImage: player.isCurrentTrackLiked ? "star.slash" : "star")
            }
            Button { player.retryCurrentTrack() } label: {
                Label("Reload Audio Stream", systemImage: "arrow.clockwise")
            }
            Button { showQueue = true } label: {
                Label("Up Next Queue", systemImage: "list.bullet")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 36, height: 36)
                .reveraGlassCircle(interactive: true)
        }
    }

    private var appleMusicScrubberSection: some View {
        let dur = max(player.duration, 1)
        let currentFrac = isScrubbing ? scrubFraction : min(1, max(0, player.currentTime / dur))
        let displaySec = currentFrac * dur

        return VStack(spacing: 5) {
            AppleMusicCapsuleSlider(
                value: Binding(
                    get: { currentFrac },
                    set: { scrubFraction = $0 }
                ),
                trackHeight: 6,
                expandedHeight: 11,
                onEditingChanged: { editing in
                    if editing {
                        scrubFraction = min(1, max(0, player.currentTime / dur))
                        isScrubbing = true
                    } else {
                        isScrubbing = false
                        player.seek(to: scrubFraction * dur)
                    }
                }
            )
            .frame(height: 15)

            HStack(spacing: 6) {
                Text(formatDuration(displaySec))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))
                    .fixedSize()

                Spacer(minLength: 4)

                Button { showQualitySheet = true } label: {
                    HStack(spacing: 4) {
                        if player.activeStream?.isLossless == true {
                            Image(systemName: "waveform")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(theme.accent)
                        }
                        Text(player.compactQualityBadge)
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                Text("-\(formatDuration(max(0, dur - displaySec)))")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))
                    .fixedSize()
            }
        }
    }

    // MARK: - Classic Mode Body

    private func classicBody(_ track: Track, width: CGFloat, height: CGFloat) -> some View {
        let coverSide = min(width - 52, height * 0.36)
        return VStack(spacing: 0) {
            Spacer().frame(height: 18)

            HStack {
                VStack(spacing: 1) {
                    Text("PLAYING FROM")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                    Text(player.contextName)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
            }
            .overlay(alignment: .trailing) {
                overflowMenuButton
            }
            .padding(.horizontal, 20)

            Spacer(minLength: 10)

            if !(theme.animatedCoversEnabled && player.animatedCover?.isSquare == false) {
                squareCoverView(track, cornerRadius: 12)
                    .frame(width: coverSide, height: coverSide)
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 10)
            } else {
                Spacer()
            }

            Spacer(minLength: 10)

            InlineNowPlayingLyricsPreview {
                withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                    showLyrics = true
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 6)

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
            .padding(.horizontal, 22)

            appleMusicScrubberSection
                .padding(.horizontal, 22)
                .padding(.top, 12)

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
                        Circle().fill(.white).frame(width: 60, height: 60)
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
            .padding(.horizontal, 22)
            .padding(.top, 12)

            HStack {
                Button {
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        showLyrics = true
                    }
                } label: {
                    Label("Apple Music Lyrics", systemImage: "quote.bubble")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .reveraGlassCapsule()
                }
                .buttonStyle(.plain)

                Spacer()

                AirPlayRouteButton(tintColor: UIColor(theme.accent))
                    .frame(width: 28, height: 28)

                Spacer()

                Button { showQueue = true } label: {
                    Image(systemName: "list.bullet")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 16)
        }
        .frame(width: width)
    }

    @ViewBuilder
    private func squareCoverView(_ track: Track, cornerRadius: CGFloat) -> some View {
        if theme.animatedCoversEnabled, let canvas = player.animatedCover, canvas.isSquare {
            Color.clear
                .overlay {
                    LoopingVideoView(url: canvas.videoURL, isPaused: !player.isPlaying)
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            ArtworkImage(url: track.coverURL, cornerRadius: cornerRadius)
        }
    }
}

// MARK: - Authentic Apple Music Capsule Slider

struct AppleMusicCapsuleSlider: View {
    @Binding var value: Double
    var trackHeight: CGFloat = 6
    var expandedHeight: CGFloat = 11
    var onEditingChanged: ((Bool) -> Void)? = nil

    @State private var isDragging: Bool = false

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width, 1)
            let clamped = min(1, max(0, value))
            let h = isDragging ? expandedHeight : trackHeight

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.24))
                    .frame(height: h)

                Capsule()
                    .fill(Color.white.opacity(isDragging ? 0.98 : 0.86))
                    .frame(width: max(h, w * clamped), height: h)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !isDragging {
                            withAnimation(.spring(response: 0.24, dampingFraction: 0.75)) {
                                isDragging = true
                            }
                            onEditingChanged?(true)
                        }
                        let frac = min(1, max(0, Double(drag.location.x / w)))
                        value = frac
                    }
                    .onEnded { drag in
                        let frac = min(1, max(0, Double(drag.location.x / w)))
                        value = frac
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                            isDragging = false
                        }
                        onEditingChanged?(false)
                    }
            )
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

// MARK: - Bitrate Meter & Sound Quality Diagnostics Sheet

struct SoundQualitySheetView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Live Audio Bitrate & Format") {
                    if let s = player.activeStream {
                        LabeledContent("Provider", value: s.providerName)
                        LabeledContent(
                            "Measured Bitrate",
                            value: player.measuredBitrateKbps.map(AudioPlayerEngine.formatKbps) ?? "Measuring..."
                        )
                        if let net = player.observedNetworkKbps, net > 0 {
                            LabeledContent("Network Throughput", value: AudioPlayerEngine.formatKbps(net))
                        }
                        if let bytes = player.measuredStreamBytes, bytes > 0 {
                            LabeledContent("Stream Size", value: String(format: "%.2f MB", Double(bytes) / 1_048_576.0))
                        }
                        if let codec = s.codec { LabeledContent("Codec", value: codec.uppercased()) }
                        if let bd = s.bitDepth { LabeledContent("Bit Depth", value: "\(bd)-bit") }
                        if let sr = s.sampleRate { LabeledContent("Sample Rate", value: "\(sr) Hz") }
                        LabeledContent(
                            "Transport",
                            value: s.dashManifestBase64 != nil ? "DASH-FLAC Native Remux" : (s.mimeType ?? "Direct Stream")
                        )
                    } else {
                        Text("No active stream").foregroundStyle(theme.muted)
                    }

                    Button("Reload Audio Stream") {
                        player.retryCurrentTrack()
                        dismiss()
                    }
                    .foregroundStyle(theme.accent)
                }
                .listRowBackground(Color.white.opacity(0.06))

                Section("Quality-Ranked Source Log") {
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
            .navigationTitle("Bitrate & Quality")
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
