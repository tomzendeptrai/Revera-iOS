// SPDX-License-Identifier: GPL-3.0-only
// Native Apple Music & Revera Immersive Full Player:
// - Native swipe-down sheet dismissal (no tap-to-go-back required!)
// - Always-visible 2-line live word-by-word karaoke preview above Song Title (Screenshot 1)
// - Seamless inline morph into full Apple Music blurred word-by-word Lyrics view (Screenshot 2)
// - Capsule scrub & volume bars + live measured audio bitrate meter (kbps)

import SwiftUI
import UIKit

public struct FullPlayerView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var imageCacheBuster = ImageCacheBuster.shared

    @State private var showLyrics: Bool = false
    @State private var showQueue: Bool = false
    @State private var showQualitySheet: Bool = false
    @State private var showLyricsSourceSheet: Bool = false
    @State private var showSleepTimerSheet: Bool = false
    @State private var isScrubbing: Bool = false
    @State private var scrubFraction: Double = 0

    public init() {}

    public var body: some View {
        Group {
            if let track = player.currentTrack {
                if theme.lookMode == .immersive || showLyrics || showQueue {
                    appleMusicImmersiveBody(track)
                } else {
                    classicBody(track)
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
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { backdropLayer }
        .onAppear {
            if app.openFullPlayerInLyrics {
                showLyrics = true
                showQueue = false
                app.openFullPlayerInLyrics = false
            }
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
        .sheet(isPresented: $showSleepTimerSheet) {
            SleepTimerSheetView()
                .environmentObject(theme)
                .environmentObject(player)
                .presentationDetents([.medium, .large])
                .reveraSheetMaterial()
        }
    }

    // MARK: - Backdrop (Blurred Artwork Mesh OR Full-bleed Spotify Canvas Video)

    @ViewBuilder
    private var backdropLayer: some View {
        let isOverlayPane = showLyrics || showQueue
        Color(hex: theme.lookMode == .immersive ? "#1A1B20" : "#153827")
            .overlay {
                if !isOverlayPane, theme.animatedCoversEnabled, let canvas = player.animatedCover, !canvas.isSquare {
                    LoopingVideoView(url: canvas.videoURL, isPaused: !player.isPlaying)
                } else if let url = player.currentTrack?.coverURL {
                    AsyncImage(url: url) { phase in
                        if case .success(let img) = phase {
                            img.resizable()
                                .scaledToFill()
                                .blur(radius: 72)
                                .scaleEffect(1.35)
                                .opacity(isOverlayPane ? 0.76 : 0.70)
                        }
                    }
                    .id("\(url.absoluteString)-\(imageCacheBuster.version)")
                }
            }
            .overlay {
                LinearGradient(
                    colors: [
                        .black.opacity(isOverlayPane ? 0.24 : 0.18),
                        .black.opacity(isOverlayPane ? 0.36 : 0.48),
                        .black.opacity(0.84)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .clipped()
            .ignoresSafeArea()
    }

    // MARK: - Apple Music / Revera Unified Body (Artwork <-> Lyrics <-> Play Queue)

    private func appleMusicImmersiveBody(_ track: Track) -> some View {
        let isOverlayPane = showLyrics || showQueue
        return VStack(spacing: 0) {
            // Top spacing below system presentationDragIndicator
            Spacer().frame(height: 18)

            if showLyrics {
                // Compact Apple Music Lyrics Header (48x48 cover + Title + Artist + •••)
                appleMusicCompactHeader(track, showStar: false)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))

                // Blurred depth-of-field 60fps word-by-word scrolling lyrics
                AppleMusicInlineLyricsScroll {
                    showLyricsSourceSheet = true
                }
                .frame(maxHeight: .infinity)
                .transition(.opacity)
            } else if showQueue {
                // Apple Music Inline Play Queue Header + Shuffle/Repeat Pills + Upcoming Tracks
                appleMusicCompactHeader(track, showStar: true)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 14)
                    .transition(.move(edge: .top).combined(with: .opacity))

                inlinePlayQueuePane
                    .frame(maxHeight: .infinity)
                    .transition(.opacity)
            } else {
                // Screenshot 1: Main Artwork / Full-bleed Canvas + 2-Line Live Inline Lyrics above Song Title
                Spacer(minLength: 10)

                if !(theme.animatedCoversEnabled && player.animatedCover?.isSquare == false) {
                    squareCoverView(track, cornerRadius: 16)
                        .frame(maxWidth: 320, maxHeight: 320)
                        .aspectRatio(1, contentMode: .fit)
                        .shadow(color: .black.opacity(0.48), radius: 26, y: 14)
                        .scaleEffect(player.isPlaying ? 1.0 : 0.88)
                        .animation(.spring(response: 0.45, dampingFraction: 0.78), value: player.isPlaying)
                        .padding(.horizontal, 28)
                } else {
                    Spacer()
                }

                Spacer(minLength: 14)

                // Always-visible 2-line live word-by-word karaoke preview right above Song Title (Screenshot 1!)
                InlineNowPlayingLyricsPreview {
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        showLyrics = true
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 8)

                // Title, Artist + Circular Glass Star & Menu buttons
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.name)
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        artistNameTrigger(for: track, font: .system(size: 18, weight: .regular), opacity: 0.72)
                    }
                    Spacer()

                    ReveraGlassGroup(spacing: 10) {
                        HStack(spacing: 10) {
                            Button { player.toggleLikeCurrentTrack() } label: {
                                Image(systemName: player.isCurrentTrackLiked ? "star.fill" : "star")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(player.isCurrentTrackLiked ? theme.accent : .white.opacity(0.9))
                                    .frame(width: 38, height: 38)
                                    .reveraGlassCircle(interactive: true)
                            }
                            .buttonStyle(.plain)

                            overflowMenuButton
                        }
                    }
                }
                .padding(.horizontal, 24)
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
                .padding(.horizontal, 24)
                .padding(.top, 8)
            }

            // Shared Apple Music Capsule Progress Scrubber + Live Bitrate Center Badge (Screenshots 1 & 2)
            appleMusicScrubberSection
                .padding(.horizontal, 24)
                .padding(.top, isOverlayPane ? 10 : 18)

            // Shared Apple Music Transport Controls
            HStack(spacing: 54) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 29, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button { player.togglePlayPause() } label: {
                    if player.isLoading {
                        ProgressView().tint(.white).scaleEffect(1.35)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 44, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
                .frame(width: 60, height: 56)

                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 29, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, isOverlayPane ? 12 : 18)

            // Shared Apple Music Capsule System Volume Bar (synced with iPhone hardware volume!)
            HStack(spacing: 12) {
                Image(systemName: "speaker.fill")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
                AppleMusicCapsuleSlider(
                    value: Binding(
                        get: { Double(player.systemVolume) },
                        set: { player.setSystemVolume(Float($0)) }
                    ),
                    trackHeight: 6,
                    expandedHeight: 11
                )
                .frame(height: 16)
                Image(systemName: "speaker.wave.3.fill")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
            }
            .background(SystemVolumeBridge().frame(width: 1, height: 1))
            .padding(.horizontal, 24)
            .padding(.top, isOverlayPane ? 14 : 20)

            // Shared Apple Music Bottom Action Row (Lyrics toggle pill, AirPlay, Play Queue toggle)
            HStack {
                Button {
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        showQueue = false
                        showLyrics.toggle()
                    }
                } label: {
                    Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(showLyrics ? .black : .white.opacity(0.78))
                        .frame(width: 40, height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(showLyrics ? Color.white.opacity(0.88) : Color.clear)
                        )
                }
                .buttonStyle(.plain)

                Spacer()

                AirPlayRouteButton(tintColor: UIColor.white.withAlphaComponent(0.82))
                    .frame(width: 34, height: 34)

                Spacer()

                Button {
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        showLyrics = false
                        showQueue.toggle()
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(showQueue ? .black : .white.opacity(0.78))
                        .frame(width: 40, height: 40)
                        .background(
                            Circle()
                                .fill(showQueue ? Color.white.opacity(0.82) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 42)
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
    }

    private var inlinePlayQueuePane: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Shuffle & Repeat pill row — exclusively inside Play Queue
            HStack(spacing: 12) {
                Button { player.toggleShuffle() } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(player.shuffle ? .black : .white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(
                            Capsule()
                                .fill(player.shuffle ? Color.white.opacity(0.78) : Color.white.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.shuffle ? "Shuffle On" : "Shuffle Off")

                Button { player.cycleRepeatMode() } label: {
                    Image(systemName: player.repeatSystemImage)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(player.repeatMode == .off ? .white : .black)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(
                            Capsule()
                                .fill(player.repeatMode == .off ? Color.white.opacity(0.14) : Color.white.opacity(0.78))
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(player.repeatLabel)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 18)

            // Queue Header + Clear
            HStack {
                Text("Queue")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                if player.currentIndex + 1 < player.queue.count {
                    Button("Clear") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            player.clearUpcomingQueue()
                        }
                    }
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.68))
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)

            // Scrollable Upcoming Tracks
            if player.currentIndex + 1 < player.queue.count {
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(player.queue[(player.currentIndex + 1)...].enumerated()), id: \.offset) { offset, item in
                            let actualIndex = player.currentIndex + 1 + offset
                            Button {
                                player.skipToQueueIndex(actualIndex)
                            } label: {
                                HStack(spacing: 12) {
                                    ArtworkImage(url: item.coverURL, cornerRadius: 7)
                                        .frame(width: 46, height: 46)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.system(size: 15.5, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(item.artistDisplay)
                                            .font(.system(size: 13.5))
                                            .foregroundStyle(.white.opacity(0.65))
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "line.3.horizontal")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.36))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 22)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black, location: 0.88),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            } else {
                Spacer()
                HStack {
                    Spacer()
                    Text("No upcoming songs in queue")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                    Spacer()
                }
                Spacer()
            }
        }
    }

    private func appleMusicCompactHeader(_ track: Track, showStar: Bool = false) -> some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                    showLyrics = false
                    showQueue = false
                }
            } label: {
                HStack(spacing: 12) {
                    ArtworkImage(url: track.coverURL, cornerRadius: 9)
                        .frame(width: 48, height: 48)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.name)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.artistDisplay)
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            if showStar {
                Button { player.toggleLikeCurrentTrack() } label: {
                    Image(systemName: player.isCurrentTrackLiked ? "star.fill" : "star")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(player.isCurrentTrackLiked ? theme.accent : .white.opacity(0.9))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
            }

            overflowMenuButton
        }
    }

    private var overflowMenuButton: some View {
        Menu {
            if let track = player.currentTrack {
                if track.artists.count == 1, let artist = track.artists.first {
                    Button {
                        dismiss()
                        app.navigate(to: .artist(uri: artist.uri, name: artist.name, imageURL: track.coverURL))
                    } label: {
                        Label("Go to Artist", systemImage: "person.wave.2")
                    }
                } else if track.artists.count > 1 {
                    Menu {
                        ForEach(track.artists) { artist in
                            Button(artist.name) {
                                dismiss()
                                app.navigate(to: .artist(uri: artist.uri, name: artist.name, imageURL: track.coverURL))
                            }
                        }
                    } label: {
                        Label("Go to Artist", systemImage: "person.wave.2")
                    }
                }

                if let album = track.album {
                    Button {
                        dismiss()
                        app.navigate(to: .album(uri: album.uri, title: album.name, coverURL: album.coverURL ?? track.coverURL))
                    } label: {
                        Label("Go to Album", systemImage: "square.stack")
                    }
                }

                if player.isTrackDownloaded(track) {
                    Button(role: .destructive) { player.deleteDownload(for: track) } label: {
                        Label("Remove Download", systemImage: "checkmark.circle.fill")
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
            }

            Divider()

            Button {
                showSleepTimerSheet = true
            } label: {
                Label(
                    player.isSleepTimerActive ? "Sleep Timer (\(player.sleepTimerLabel))" : "Sleep Timer",
                    systemImage: "moon.zzz"
                )
            }

            Divider()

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
            Button {
                withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                    showLyrics = false
                    showQueue = true
                }
            } label: {
                Label("Up Next Queue", systemImage: "list.bullet")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 36, height: 36)
                .reveraGlassCircle(interactive: true)
        }
    }

    private var appleMusicScrubberSection: some View {
        let dur = max(player.duration, 1)
        let currentFrac = isScrubbing ? scrubFraction : min(1, max(0, player.currentTime / dur))
        let displaySec = currentFrac * dur

        return VStack(spacing: 6) {
            AppleMusicCapsuleSlider(
                value: Binding(
                    get: { currentFrac },
                    set: { newFrac in
                        scrubFraction = newFrac
                    }
                ),
                trackHeight: 6.5,
                expandedHeight: 12,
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
            .frame(height: 16)

            HStack(alignment: .center) {
                Text(formatDuration(displaySec))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))
                    .frame(width: 46, alignment: .leading)

                Spacer()

                // Center quality & live measured bitrate badge (tap for full bitrate diagnostics!)
                Button { showQualitySheet = true } label: {
                    HStack(spacing: 4) {
                        if player.activeStream?.isLossless == true {
                            Image(systemName: "waveform")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(theme.accent)
                        }
                        Text(player.compactQualityBadge)
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white.opacity(0.72))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                Text("-\(formatDuration(max(0, dur - displaySec)))")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.58))
                    .frame(width: 46, alignment: .trailing)
            }
        }
    }

    // MARK: - Classic Mode Body (Swipe-down ready + inline lyrics preview)

    private func classicBody(_ track: Track) -> some View {
        VStack(spacing: 0) {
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

            Spacer(minLength: 12)

            if !(theme.animatedCoversEnabled && player.animatedCover?.isSquare == false) {
                squareCoverView(track, cornerRadius: 12)
                    .frame(maxWidth: 310, maxHeight: 310)
                    .aspectRatio(1, contentMode: .fit)
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 10)
                    .padding(.horizontal, 24)
            } else {
                Spacer()
            }

            Spacer(minLength: 12)

            InlineNowPlayingLyricsPreview {
                withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                    showLyrics = true
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 6)

            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    artistNameTrigger(for: track, font: .subheadline, opacity: 0.78)
                }
                Spacer()
                Button { player.toggleLikeCurrentTrack() } label: {
                    Image(systemName: player.isCurrentTrackLiked ? "checkmark.circle.fill" : "plus.circle")
                        .font(.title2)
                        .foregroundStyle(player.isCurrentTrackLiked ? theme.accent : .white)
                }
            }
            .padding(.horizontal, 24)

            appleMusicScrubberSection
                .padding(.horizontal, 24)
                .padding(.top, 14)

            HStack(spacing: 54) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.end.fill").font(.title).foregroundStyle(.white)
                }
                Button { player.togglePlayPause() } label: {
                    ZStack {
                        Circle().fill(.white).frame(width: 62, height: 62)
                        if player.isLoading {
                            ProgressView().tint(.black)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.title2)
                                .foregroundStyle(.black)
                        }
                    }
                }
                Button { player.next() } label: {
                    Image(systemName: "forward.end.fill").font(.title).foregroundStyle(.white)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)

            HStack {
                Button {
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        showQueue = false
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

                Button {
                    withAnimation(.spring(response: 0.44, dampingFraction: 0.86)) {
                        showLyrics = false
                        showQueue = true
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)
            .padding(.bottom, 18)
        }
    }

    @ViewBuilder
    private func artistNameTrigger(for track: Track, font: Font, opacity: Double) -> some View {
        let validArtists = track.artists.filter { !$0.uri.isEmpty }
        if validArtists.count == 1, let artist = validArtists.first {
            Button {
                dismiss()
                app.navigate(to: .artist(uri: artist.uri, name: artist.name, imageURL: track.coverURL))
            } label: {
                Text(track.artistDisplay)
                    .font(font)
                    .foregroundStyle(.white.opacity(opacity))
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
        } else if validArtists.count > 1 {
            Menu {
                ForEach(validArtists) { artist in
                    Button(artist.name) {
                        dismiss()
                        app.navigate(to: .artist(uri: artist.uri, name: artist.name, imageURL: track.coverURL))
                    }
                }
            } label: {
                Text(track.artistDisplay)
                    .font(font)
                    .foregroundStyle(.white.opacity(opacity))
                    .lineLimit(1)
            }
        } else {
            Text(track.artistDisplay)
                .font(font)
                .foregroundStyle(.white.opacity(opacity))
                .lineLimit(1)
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
}

// MARK: - Authentic Apple Music Capsule Slider (Progress & Volume — No Bulky Round Knob!)

struct AppleMusicCapsuleSlider: View {
    @Binding var value: Double // 0.0 ... 1.0
    var trackHeight: CGFloat = 6.5
    var expandedHeight: CGFloat = 12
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

// MARK: - Sleep Timer Sheet (Interactive Slider 1–120 min + End of Track)

public struct SleepTimerSheetView: View {
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.dismiss) private var dismiss

    @State private var selectedMinutes: Double = 30

    private let presets: [Int] = [5, 15, 30, 45, 60]

    public init() {}

    public var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                VStack(spacing: 6) {
                    if player.isSleepTimerActive {
                        Label(
                            player.sleepTimerMode == .endOfTrack
                                ? "Stopping at End of Track"
                                : "Stopping in \(player.sleepTimerLabel)",
                            systemImage: "moon.zzz.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(theme.accent.opacity(0.16), in: Capsule())
                    }

                    Text(formattedMinutes(Int(selectedMinutes)))
                        .font(.system(size: 40, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                }
                .padding(.top, 8)

                VStack(spacing: 8) {
                    Slider(value: $selectedMinutes, in: 1...120, step: 1)
                        .tint(theme.accent)
                    HStack {
                        Text("1 min")
                        Spacer()
                        Text("60 min")
                        Spacer()
                        Text("120 min")
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
                }
                .padding(.horizontal, 24)

                HStack(spacing: 8) {
                    ForEach(presets, id: \.self) { m in
                        let isSelected = Int(selectedMinutes) == m
                        Button {
                            selectedMinutes = Double(m)
                        } label: {
                            Text("\(m)m")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(isSelected ? .black : .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    Capsule().fill(isSelected ? Color.white : Color.white.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)

                VStack(spacing: 10) {
                    Button {
                        player.setSleepTimer(minutes: Int(selectedMinutes))
                        dismiss()
                    } label: {
                        Text("Start Sleep Timer (\(formattedMinutes(Int(selectedMinutes))))")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        player.setSleepTimerEndOfTrack()
                        dismiss()
                    } label: {
                        Label("Stop at End of Track", systemImage: "stop.circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if player.isSleepTimerActive {
                        Button(role: .destructive) {
                            player.cancelSleepTimer()
                            dismiss()
                        } label: {
                            Text("Turn Off Sleep Timer")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                        }
                    }
                }
                .padding(.horizontal, 24)

                Spacer()
            }
            .navigationTitle("Sleep Timer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                if case .countdown = player.sleepTimerMode, player.sleepTimerRemainingSeconds >= 60 {
                    selectedMinutes = min(120, max(1, Double((player.sleepTimerRemainingSeconds + 30) / 60)))
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func formattedMinutes(_ mins: Int) -> String {
        if mins < 60 { return "\(mins) min" }
        let h = mins / 60
        let m = mins % 60
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }
}
