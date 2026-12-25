// SPDX-License-Identifier: GPL-3.0-only
// Full-screen synced word-by-word karaoke lyrics with native Liquid Glass controls & 9-source switcher.

import SwiftUI

public struct LyricsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var theme: ThemeManager
    @EnvironmentObject var player: AudioPlayerEngine
    @Environment(\.dismiss) private var dismiss

    @State private var lyrics: Lyrics?
    @State private var isLoading: Bool = true
    @State private var showSourcePicker: Bool = false
    @State private var sources: [LyricsSourceInfo] = []

    public var body: some View {
        ZStack {
            backgroundColor.ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar

                if isLoading {
                    Spacer()
                    ProgressView().tint(.white)
                    Text("Fetching synced lyrics...")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                        .padding(.top, 8)
                    Spacer()
                } else if let lyrics, !lyrics.isEmpty {
                    syncedLyricsScroll(lyrics)
                } else {
                    Spacer()
                    VStack(spacing: 12) {
                        Image(systemName: "music.quarternote.3")
                            .font(.system(size: 40))
                            .foregroundStyle(.white.opacity(0.5))
                        Text("No lyrics found")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Button("Try another source") { showSourcePicker = true }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .reveraGlassCapsule()
                    }
                    Spacer()
                }

                bottomControls
            }
        }
        .task(id: player.currentTrack?.uri) {
            await loadBestLyrics()
        }
        .sheet(isPresented: $showSourcePicker) {
            sourcePickerSheet
                .reveraSheetMaterial()
        }
    }

    private var backgroundColor: Color {
        if let bg = lyrics?.colors?.background {
            return Color(argb: bg)
        }
        return Color(hex: "#18181B")
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            if let track = player.currentTrack {
                ArtworkImage(url: track.coverURL, cornerRadius: 8).frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.name).font(.subheadline.weight(.bold)).foregroundStyle(.white).lineLimit(1)
                    Text(lyrics?.provider ?? track.artistDisplay)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
            }
            Spacer()
            ReveraGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button { showSourcePicker = true } label: {
                        Text("Source")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .reveraGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)

                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .reveraGlassCircle(interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func syncedLyricsScroll(_ lyrics: Lyrics) -> some View {
        let nowMs = Int64(player.currentTime * 1000)
        let activeIdx = activeLineIndex(in: lyrics, nowMs: nowMs)

        return ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.element.id) { idx, line in
                        let isActive = lyrics.synced && idx == activeIdx
                        let isPast = lyrics.synced && idx < activeIdx
                        let alignRight = line.voice == 2

                        VStack(alignment: alignRight ? .trailing : .leading, spacing: 5) {
                            lineTextView(line: line, isActive: isActive, isPast: isPast, nowMs: nowMs)
                            if let bg = line.background {
                                Text("(\(bg))")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.white.opacity(isActive ? 0.72 : 0.32))
                            }
                            if let roman = line.romanization {
                                Text(roman)
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(isActive ? 0.78 : 0.38))
                            }
                            if let tr = line.translation {
                                Text(tr)
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(isActive ? 0.85 : 0.42))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: alignRight ? .trailing : .leading)
                        .id(line.id)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if lyrics.synced {
                                player.seek(to: TimeInterval(line.timeMs) / 1000.0)
                            }
                        }
                    }
                    if let prov = lyrics.provider {
                        Text("Lyrics provided by \(prov)")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.45))
                            .padding(.top, 20)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 24)
            }
            .onChange(of: activeIdx) { newIdx in
                guard lyrics.lines.indices.contains(newIdx) else { return }
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(lyrics.lines[newIdx].id, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private func lineTextView(line: LyricLine, isActive: Bool, isPast: Bool, nowMs: Int64) -> some View {
        if isActive, let words = line.words, !words.isEmpty {
            words.reduce(Text("")) { acc, word in
                let sung = nowMs >= word.startMs
                let piece = Text(word.text)
                    .foregroundColor(sung ? .white : .white.opacity(0.42))
                return acc + piece
            }
            .font(.system(size: 26, weight: .bold))
            .multilineTextAlignment(line.voice == 2 ? .trailing : .leading)
        } else {
            Text(line.text)
                .font(.system(size: isActive ? 26 : 22, weight: .bold))
                .foregroundStyle(isActive ? .white : (isPast ? .white.opacity(0.5) : .white.opacity(0.35)))
                .multilineTextAlignment(line.voice == 2 ? .trailing : .leading)
        }
    }

    private func activeLineIndex(in lyrics: Lyrics, nowMs: Int64) -> Int {
        guard lyrics.synced else { return -1 }
        var idx = -1
        for (i, line) in lyrics.lines.enumerated() {
            if line.timeMs <= nowMs + 120 { idx = i } else { break }
        }
        return idx
    }

    private var bottomControls: some View {
        ReveraGlassGroup(spacing: 24) {
            HStack(spacing: 30) {
                Button { player.previous() } label: {
                    Image(systemName: "backward.fill")
                        .font(.title3)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .reveraGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)

                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 56, height: 56)
                        .reveraGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)

                Button { player.next() } label: {
                    Image(systemName: "forward.fill")
                        .font(.title3)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .reveraGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 16)
    }

    private var sourcePickerSheet: some View {
        NavigationStack {
            List {
                Section("Select Lyrics Provider") {
                    ForEach(sources) { src in
                        Button {
                            showSourcePicker = false
                            Task { await loadFromSource(src.id) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(src.name).foregroundStyle(.white)
                                    if src.wordSyncedCapable {
                                        Text("Word-by-word capable").font(.caption2).foregroundStyle(theme.accent)
                                    }
                                }
                                Spacer()
                                if let cur = lyrics?.provider, cur.localizedCaseInsensitiveContains(src.name) {
                                    Image(systemName: "checkmark").foregroundStyle(theme.accent)
                                }
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Lyrics Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { showSourcePicker = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func loadBestLyrics() async {
        guard let track = player.currentTrack else { return }
        isLoading = true
        lyrics = nil
        sources = await app.lyricsService.availableSources(for: track, geniusEnabled: theme.geniusLyricsEnabled)
        lyrics = await app.lyricsService.fetchBest(
            for: track,
            wordSyncFirst: theme.wordByWordLyrics,
            extraSources: theme.extraLyricsSources,
            geniusEnabled: theme.geniusLyricsEnabled
        )
        isLoading = false
    }

    private func loadFromSource(_ id: String) async {
        guard let track = player.currentTrack else { return }
        isLoading = true
        lyrics = await app.lyricsService.fetchFrom(sourceId: id, track: track)
        isLoading = false
    }
}
