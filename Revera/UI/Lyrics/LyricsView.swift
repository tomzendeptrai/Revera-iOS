// SPDX-License-Identifier: GPL-3.0-only
// Authentic Apple Music 60fps Word-by-Word Wave Karaoke Engine:
// - Continuous multi-word raised-cosine traveling wave ("độ lượn sóng" — adjacent words rise, crest & settle together smoothly)
// - Wide soft horizontal gradient sweep + automatic word synthesis for line-synced LRC songs
// - Responsive phone typography (never clips on 375pt iPhone screens)
// - Progressive depth-of-field blur, 2-line Now Playing preview, and Home live lyrics banner

import SwiftUI

// MARK: - Word & Syllable Wave Clustering Engine

public struct KaraokeWordCluster: Identifiable, Equatable {
    public struct Span: Equatable {
        public let text: String
        public let startMs: Int64
        public let endMs: Int64
        public let weight: CGFloat
    }

    public let id: Int
    public let displayText: String
    public let spans: [Span]
    public let startMs: Int64
    public let endMs: Int64
    public let hasSpaceAfter: Bool

    /// Continuous 0.0 ... 1.0 horizontal fill progress across all syllables in this word.
    public func fillProgress(at nowMs: Int64) -> CGFloat {
        guard !spans.isEmpty else { return nowMs >= startMs ? 1.0 : 0.0 }
        let leadIn: Int64 = 45
        if nowMs <= startMs - leadIn { return 0.0 }
        let effectiveEnd = max(endMs, startMs + 160)
        if nowMs >= effectiveEnd { return 1.0 }

        var totalWeight: CGFloat = 0
        var filledWeight: CGFloat = 0
        for s in spans {
            let w = max(s.weight, 0.5)
            totalWeight += w
            let dur = max(s.endMs - (s.startMs - leadIn), 140)
            let raw = CGFloat(nowMs - (s.startMs - leadIn)) / CGFloat(dur)
            let clamped = min(1.0, max(0.0, raw))
            // Smoothstep easing so the sweep glides organically instead of robotic linear motion.
            let eased = clamped * clamped * (3.0 - 2.0 * clamped)
            filledWeight += w * eased
        }
        guard totalWeight > 0 else { return 0.0 }
        return min(1.0, max(0.0, filledWeight / totalWeight))
    }

    /// Continuous 0.0 ... 1.0 raised-cosine traveling wave spanning neighboring words:
    /// gently rises 260ms BEFORE `startMs`, crests across `[startMs..endMs]`, and decays smoothly over 450ms AFTER `endMs`
    /// so 2–3 adjacent words move together in a cohesive liquid wave rather than jumping discretely!
    public func waveElevation(at nowMs: Int64) -> CGFloat {
        let preMs: Double = 260.0
        let postMs: Double = 450.0
        let s = Double(startMs)
        let e = Double(max(endMs, startMs + 180))
        let t = Double(nowMs)

        if t <= s - preMs || t >= e + postMs {
            return 0.0
        }
        if t < s {
            // Approaching wave crest: smooth 0 -> 0.55 cosine rise
            let u = (t - (s - preMs)) / preMs // 0..1
            return CGFloat(0.55 * 0.5 * (1.0 - cos(.pi * u)))
        } else if t <= e {
            // Active singing crest: smooth 0.55 -> 1.0 -> 0.85 arch
            let u = (t - s) / max(1.0, e - s) // 0..1
            return CGFloat(0.55 + 0.45 * sin(.pi * min(1.0, u * 0.85 + 0.15)))
        } else {
            // Trailing wave wake: smooth 0.85 -> 0 cosine settle while next words crest
            let u = (t - e) / postMs // 0..1
            return CGFloat(0.85 * 0.5 * (1.0 + cos(.pi * u)))
        }
    }
}

public enum KaraokeTiming {
    public static func activeLineIndex(in lyrics: Lyrics, nowMs: Int64) -> Int {
        guard lyrics.synced, !lyrics.lines.isEmpty else { return -1 }
        var idx = -1
        for (i, line) in lyrics.lines.enumerated() {
            if line.timeMs <= nowMs + 110 { idx = i } else { break }
        }
        return idx
    }

    /// Synthesizes smooth proportional word timings when a lyrics provider only supplies line-synced LRC timestamps,
    /// so every synced song gets the fluid Apple Music traveling wave!
    public static func effectiveWords(for line: LyricLine, nextLineMs: Int64?) -> [LyricWord] {
        if let existing = line.words, !existing.isEmpty {
            return existing
        }
        let tokens = line.text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }
        let nextMs = nextLineMs ?? (line.timeMs + 3_400)
        let spanMs = max(900, min(5_200, (nextMs - line.timeMs) - 180))
        let totalWeight = max(1, tokens.reduce(0) { $0 + max(2, $1.count) })
        var cursor = line.timeMs
        var result: [LyricWord] = []
        for (i, tok) in tokens.enumerated() {
            let w = max(2, tok.count)
            let dur = max(110, Int64((Double(w) / Double(totalWeight)) * Double(spanMs)))
            let end = (i == tokens.count - 1) ? max(cursor + 120, line.timeMs + spanMs) : (cursor + dur)
            let suffix = (i == tokens.count - 1) ? "" : " "
            result.append(LyricWord(startMs: cursor, endMs: end, text: tok + suffix))
            cursor = end
        }
        return result
    }

    public static func buildClusters(from words: [LyricWord]) -> [KaraokeWordCluster] {
        var clusters: [KaraokeWordCluster] = []
        var curText = ""
        var curSpans: [KaraokeWordCluster.Span] = []

        func flush(spaceAfter: Bool) {
            guard !curText.isEmpty, !curSpans.isEmpty else {
                curText = ""
                curSpans = []
                return
            }
            let sMs = curSpans.first?.startMs ?? 0
            let eMs = curSpans.map { max($0.endMs, $0.startMs + 140) }.max() ?? (sMs + 180)
            clusters.append(KaraokeWordCluster(
                id: clusters.count,
                displayText: curText,
                spans: curSpans,
                startMs: sMs,
                endMs: eMs,
                hasSpaceAfter: spaceAfter
            ))
            curText = ""
            curSpans = []
        }

        for word in words {
            let raw = word.text
            if raw.isEmpty { continue }
            let leadingSpace = raw.first?.isWhitespace == true
            let trailingSpace = raw.last?.isWhitespace == true
            if leadingSpace && !curText.isEmpty {
                flush(spaceAfter: true)
            }

            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if !curText.isEmpty { flush(spaceAfter: true) }
                continue
            }

            let parts = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            if parts.count > 1 {
                let totalChars = max(1, parts.reduce(0) { $0 + $1.count })
                let totalDur = max(Int64(140), word.endMs - word.startMs)
                var cursorMs = word.startMs
                for (i, part) in parts.enumerated() {
                    let share = Int64((Double(part.count) / Double(totalChars)) * Double(totalDur))
                    let partEnd = (i == parts.count - 1) ? max(word.endMs, cursorMs + 90) : (cursorMs + max(70, share))
                    curText += part
                    curSpans.append(.init(text: part, startMs: cursorMs, endMs: partEnd, weight: CGFloat(part.count)))
                    let isLast = (i == parts.count - 1)
                    if !isLast || trailingSpace {
                        flush(spaceAfter: true)
                    }
                    cursorMs = partEnd
                }
            } else {
                let isCJK = trimmed.unicodeScalars.contains {
                    ($0.value >= 0x3040 && $0.value <= 0x9FFF) || ($0.value >= 0xAC00 && $0.value <= 0xD7AF)
                }
                curText += trimmed
                curSpans.append(.init(
                    text: trimmed,
                    startMs: word.startMs,
                    endMs: max(word.endMs, word.startMs + 140),
                    weight: CGFloat(max(1, trimmed.count))
                ))
                if trailingSpace {
                    flush(spaceAfter: true)
                } else if isCJK {
                    flush(spaceAfter: false)
                }
            }
        }

        if !curText.isEmpty {
            flush(spaceAfter: false)
        }
        return clusters
    }
}

// MARK: - Phone-Safe Wrapping Word Flow Layout (iOS 16+)

public struct KaraokeWordWrapLayout: Layout {
    public var spaceWidth: CGFloat
    public var lineSpacing: CGFloat
    public var alignTrailing: Bool

    public init(spaceWidth: CGFloat = 6.5, lineSpacing: CGFloat = 6, alignTrailing: Bool = false) {
        self.spaceWidth = spaceWidth
        self.lineSpacing = lineSpacing
        self.alignTrailing = alignTrailing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = max(60, proposal.width ?? 320)
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        guard !rows.isEmpty else { return .zero }
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        return CGSize(width: proposal.width ?? (rows.map(\.width).max() ?? 0), height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = max(60, bounds.width)
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = alignTrailing ? (bounds.maxX - row.width) : bounds.minX
            for item in row.items {
                let yOffset = y + (row.height - item.size.height) * 0.5
                subviews[item.index].place(
                    at: CGPoint(x: x, y: yOffset),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + item.gapAfter
            }
            y += row.height + lineSpacing
        }
    }

    private struct RowItem {
        let index: Int
        let size: CGSize
        let gapAfter: CGFloat
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for (idx, sub) in subviews.enumerated() {
            let size = sub.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            let wantsSpace = sub[KaraokeSpaceAfterKey.self]
            let gap = wantsSpace ? spaceWidth : 0

            if !current.items.isEmpty && current.width + size.width > maxWidth + 0.5 {
                if let last = current.items.last {
                    current.width -= last.gapAfter
                    current.items[current.items.count - 1] = RowItem(index: last.index, size: last.size, gapAfter: 0)
                }
                rows.append(current)
                current = Row()
            }

            current.items.append(RowItem(index: idx, size: size, gapAfter: gap))
            current.width += size.width + gap
            current.height = max(current.height, size.height)
        }

        if !current.items.isEmpty {
            if let last = current.items.last {
                current.width -= last.gapAfter
                current.items[current.items.count - 1] = RowItem(index: last.index, size: last.size, gapAfter: 0)
            }
            rows.append(current)
        }
        return rows
    }
}

private struct KaraokeSpaceAfterKey: LayoutValueKey {
    static let defaultValue: Bool = true
}

// MARK: - Single Wave Word View (Soft Gradient Sweep + Cohesive Traveling Wave Float & Scale)

public struct KaraokeWordPieceView: View {
    public let cluster: KaraokeWordCluster
    public let nowMs: Int64
    public let fontSize: CGFloat
    public let fontWeight: Font.Weight
    public let unsungOpacity: Double
    public let waveAmplitude: CGFloat

    public var body: some View {
        let p = cluster.fillProgress(at: nowMs)
        let wave = cluster.waveElevation(at: nowMs)
        let font = Font.system(size: fontSize, weight: fontWeight, design: .rounded)

        Text(cluster.displayText)
            .font(font)
            .foregroundStyle(.white.opacity(unsungOpacity + 0.14 * Double(wave)))
            .overlay {
                if p > 0.001 {
                    Text(cluster.displayText)
                        .font(font)
                        .foregroundStyle(.white)
                        .mask(
                            GeometryReader { geo in
                                if p >= 0.999 {
                                    Color.white
                                } else {
                                    // Wide 34% feather creates a silky liquid sweep across letters.
                                    let feather: CGFloat = 0.34
                                    let expanded = p * (1.0 + feather) - feather * 0.5
                                    let lead = min(1, max(0, expanded - feather * 0.5))
                                    let trail = min(1, max(lead + 0.001, expanded + feather * 0.5))
                                    LinearGradient(
                                        stops: [
                                            .init(color: .white, location: 0),
                                            .init(color: .white, location: lead),
                                            .init(color: .clear, location: trail),
                                            .init(color: .clear, location: 1)
                                        ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                    .frame(width: geo.size.width, height: geo.size.height)
                                }
                            }
                        )
                }
            }
            .scaleEffect(1.0 + 0.032 * wave)
            .offset(y: -waveAmplitude * wave)
            .shadow(color: .white.opacity(0.32 * Double(wave)), radius: 8 * wave, x: 0, y: 1)
            .layoutValue(key: KaraokeSpaceAfterKey.self, value: cluster.hasSpaceAfter)
    }
}

// MARK: - Karaoke Line Renderer

public struct KaraokeLineTextView: View {
    public let line: LyricLine
    public let nextLineMs: Int64?
    public let isActive: Bool
    public let isPast: Bool
    public let nowMs: Int64
    public let activeFontSize: CGFloat
    public let inactiveFontSize: CGFloat
    public let unsungOpacity: Double
    public let waveAmplitude: CGFloat
    public let wordSyncEnabled: Bool

    public init(
        line: LyricLine,
        nextLineMs: Int64? = nil,
        isActive: Bool,
        isPast: Bool,
        nowMs: Int64,
        activeFontSize: CGFloat = 25,
        inactiveFontSize: CGFloat = 23,
        unsungOpacity: Double = 0.35,
        waveAmplitude: CGFloat = 3.2,
        wordSyncEnabled: Bool = true
    ) {
        self.line = line
        self.nextLineMs = nextLineMs
        self.isActive = isActive
        self.isPast = isPast
        self.nowMs = nowMs
        self.activeFontSize = activeFontSize
        self.inactiveFontSize = inactiveFontSize
        self.unsungOpacity = unsungOpacity
        self.waveAmplitude = waveAmplitude
        self.wordSyncEnabled = wordSyncEnabled
    }

    public var body: some View {
        let alignTrailing = line.voice == 2
        if isActive, wordSyncEnabled {
            let words = KaraokeTiming.effectiveWords(for: line, nextLineMs: nextLineMs)
            let clusters = KaraokeTiming.buildClusters(from: words)
            if !clusters.isEmpty {
                KaraokeWordWrapLayout(
                    spaceWidth: activeFontSize * 0.27,
                    lineSpacing: activeFontSize * 0.20,
                    alignTrailing: alignTrailing
                ) {
                    ForEach(clusters) { cluster in
                        KaraokeWordPieceView(
                            cluster: cluster,
                            nowMs: nowMs,
                            fontSize: activeFontSize,
                            fontWeight: .bold,
                            unsungOpacity: unsungOpacity,
                            waveAmplitude: waveAmplitude
                        )
                    }
                }
            } else {
                fallbackStaticText(alignTrailing: alignTrailing)
            }
        } else {
            fallbackStaticText(alignTrailing: alignTrailing)
        }
    }

    private func fallbackStaticText(alignTrailing: Bool) -> some View {
        Text(line.text)
            .font(.system(size: isActive ? activeFontSize : inactiveFontSize, weight: .bold, design: .rounded))
            .foregroundStyle(.white.opacity(isActive ? 1.0 : (isPast ? 0.34 : 0.44)))
            .multilineTextAlignment(alignTrailing ? .trailing : .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - 2-Line Live Karaoke Preview on Main Now Playing Screen

public struct InlineNowPlayingLyricsPreview: View {
    @EnvironmentObject var player: AudioPlayerEngine
    @EnvironmentObject var theme: ThemeManager
    public let onTap: () -> Void

    public init(onTap: @escaping () -> Void) {
        self.onTap = onTap
    }

    public var body: some View {
        if let lyrics = player.currentLyrics, !lyrics.lines.isEmpty {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !player.isPlaying)) { context in
                let nowMs = Int64(player.smoothCurrentTime(at: context.date) * 1000)
                let rawIdx = KaraokeTiming.activeLineIndex(in: lyrics, nowMs: nowMs)
                let firstIdx = max(0, rawIdx)
                let firstLine = lyrics.lines[firstIdx]
                let secondLine: LyricLine? = (firstIdx + 1 < lyrics.lines.count) ? lyrics.lines[firstIdx + 1] : nil

                Button(action: onTap) {
                    HStack(alignment: .center, spacing: 8) {
                        VStack(alignment: .leading, spacing: 5) {
                            KaraokeLineTextView(
                                line: firstLine,
                                nextLineMs: secondLine?.timeMs,
                                isActive: lyrics.synced && rawIdx >= 0,
                                isPast: false,
                                nowMs: nowMs,
                                activeFontSize: 16,
                                inactiveFontSize: 16,
                                unsungOpacity: 0.46,
                                waveAmplitude: 1.8,
                                wordSyncEnabled: theme.wordByWordLyrics
                            )

                            if let next = secondLine {
                                Text(next.text)
                                    .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(.white.opacity(0.48))
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Compact Live Lyrics Banner on App Home Screen

public struct HomeLiveLyricsBanner: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: AudioPlayerEngine
    @EnvironmentObject var theme: ThemeManager

    public init() {}

    public var body: some View {
        if let track = player.currentTrack,
           let lyrics = player.currentLyrics,
           !lyrics.lines.isEmpty {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !player.isPlaying)) { context in
                let nowMs = Int64(player.smoothCurrentTime(at: context.date) * 1000)
                let idx = max(0, KaraokeTiming.activeLineIndex(in: lyrics, nowMs: nowMs))
                let line = lyrics.lines[idx]
                let nextLine = (idx + 1 < lyrics.lines.count) ? lyrics.lines[idx + 1] : nil

                Button {
                    app.openFullPlayerInLyrics = true
                    app.showFullPlayer = true
                } label: {
                    HStack(spacing: 12) {
                        ArtworkImage(url: track.coverURL, cornerRadius: 8)
                            .frame(width: 42, height: 42)

                        VStack(alignment: .leading, spacing: 3) {
                            KaraokeLineTextView(
                                line: line,
                                nextLineMs: nextLine?.timeMs,
                                isActive: lyrics.synced,
                                isPast: false,
                                nowMs: nowMs,
                                activeFontSize: 14,
                                inactiveFontSize: 14,
                                unsungOpacity: 0.48,
                                waveAmplitude: 1.2,
                                wordSyncEnabled: theme.wordByWordLyrics
                            )
                            .lineLimit(2)

                            Text(nextLine?.text ?? "\(track.name) · \(track.primaryArtist)")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.50))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Image(systemName: "quote.bubble.fill")
                            .font(.subheadline)
                            .foregroundStyle(theme.accent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .reveraGlassCard(cornerRadius: 16, interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Full Apple Music Inline Scrolling Lyrics View (Phone-Optimized Width & Depth Blur)

public struct AppleMusicInlineLyricsScroll: View {
    @EnvironmentObject var player: AudioPlayerEngine
    @EnvironmentObject var theme: ThemeManager
    public let containerWidth: CGFloat
    public let onOpenSourcePicker: () -> Void

    public init(containerWidth: CGFloat = 375, onOpenSourcePicker: @escaping () -> Void) {
        self.containerWidth = containerWidth
        self.onOpenSourcePicker = onOpenSourcePicker
    }

    private var activeFontSize: CGFloat {
        containerWidth <= 385 ? 24.5 : 27.5
    }

    private var inactiveFontSize: CGFloat {
        containerWidth <= 385 ? 22.0 : 24.5
    }

    public var body: some View {
        if player.isLyricsLoading && player.currentLyrics == nil {
            VStack(spacing: 10) {
                Spacer()
                ProgressView().tint(.white)
                Text("Loading synced lyrics...")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if let lyrics = player.currentLyrics, !lyrics.isEmpty {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !player.isPlaying)) { context in
                let nowMs = Int64(player.smoothCurrentTime(at: context.date) * 1000)
                let activeIdx = KaraokeTiming.activeLineIndex(in: lyrics, nowMs: nowMs)

                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 22) {
                            Color.clear.frame(height: 16)

                            ForEach(Array(lyrics.lines.enumerated()), id: \.element.id) { idx, line in
                                let isActive = lyrics.synced && idx == activeIdx
                                let isPast = lyrics.synced && activeIdx >= 0 && idx < activeIdx
                                let nextMs = (idx + 1 < lyrics.lines.count) ? lyrics.lines[idx + 1].timeMs : nil
                                let dist = (lyrics.synced && activeIdx >= 0) ? (idx - activeIdx) : 0
                                let blurAmount = appleMusicBlur(distance: dist, synced: lyrics.synced)
                                let rowOpacity = appleMusicOpacity(distance: dist, synced: lyrics.synced)
                                let alignRight = line.voice == 2

                                VStack(alignment: alignRight ? .trailing : .leading, spacing: 6) {
                                    KaraokeLineTextView(
                                        line: line,
                                        nextLineMs: nextMs,
                                        isActive: isActive,
                                        isPast: isPast,
                                        nowMs: nowMs,
                                        activeFontSize: activeFontSize,
                                        inactiveFontSize: inactiveFontSize,
                                        unsungOpacity: 0.36,
                                        waveAmplitude: 3.4,
                                        wordSyncEnabled: theme.wordByWordLyrics
                                    )

                                    if let bg = line.background {
                                        Text("(\(bg))")
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(.white.opacity(isActive ? 0.72 : 0.32))
                                    }
                                    if let roman = line.romanization {
                                        Text(roman)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.white.opacity(isActive ? 0.75 : 0.35))
                                    }
                                    if let tr = line.translation {
                                        Text(tr)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.white.opacity(isActive ? 0.82 : 0.38))
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: alignRight ? .trailing : .leading)
                                .padding(.vertical, 2)
                                .opacity(rowOpacity)
                                .blur(radius: blurAmount)
                                .scaleEffect(isActive ? 1.0 : 0.965, anchor: alignRight ? .trailing : .leading)
                                .animation(.interpolatingSpring(stiffness: 170, damping: 22), value: activeIdx)
                                .id(line.id)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if lyrics.synced {
                                        player.seek(to: TimeInterval(line.timeMs) / 1000.0)
                                    }
                                }
                            }

                            if let prov = lyrics.provider {
                                Button(action: onOpenSourcePicker) {
                                    Text("Synced via \(prov) · Tap to switch source")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.45))
                                        .padding(.top, 12)
                                        .padding(.bottom, 42)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 22)
                        .frame(width: containerWidth)
                    }
                    .frame(width: containerWidth)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.08),
                                .init(color: .black, location: 0.86),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onAppear {
                        if lyrics.lines.indices.contains(activeIdx) {
                            proxy.scrollTo(lyrics.lines[activeIdx].id, anchor: UnitPoint(x: 0.5, y: 0.32))
                        }
                    }
                    .onChange(of: activeIdx) { newIdx in
                        guard lyrics.lines.indices.contains(newIdx) else { return }
                        withAnimation(.interpolatingSpring(stiffness: 150, damping: 21)) {
                            proxy.scrollTo(lyrics.lines[newIdx].id, anchor: UnitPoint(x: 0.5, y: 0.32))
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "quote.bubble")
                    .font(.system(size: 34))
                    .foregroundStyle(.white.opacity(0.45))
                Text("No lyrics found for this track")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
                Button("Choose Lyrics Source", action: onOpenSourcePicker)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .reveraGlassCapsule()
                Spacer()
            }
            .frame(width: containerWidth)
        }
    }

    private func appleMusicBlur(distance: Int, synced: Bool) -> CGFloat {
        guard synced else { return 0 }
        switch distance {
        case 0: return 0
        case 1: return 0.4
        case -1: return 2.2
        case 2: return 1.8
        default: return min(4.5, CGFloat(abs(distance)) * 1.45)
        }
    }

    private func appleMusicOpacity(distance: Int, synced: Bool) -> Double {
        guard synced else { return 0.92 }
        switch distance {
        case 0: return 1.0
        case 1: return 0.76
        case -1: return 0.40
        case 2: return 0.50
        default: return max(0.20, 0.50 - Double(abs(distance) - 2) * 0.10)
        }
    }
}

// MARK: - Lyrics Source Switcher Sheet

public struct LyricsSourcePickerSheet: View {
    @EnvironmentObject var player: AudioPlayerEngine
    @EnvironmentObject var theme: ThemeManager
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                Section("Select Lyrics Provider") {
                    ForEach(player.availableLyricsSources) { src in
                        Button {
                            player.selectLyricsSource(src.id)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(src.name).foregroundStyle(.white)
                                    if src.wordSyncedCapable {
                                        Text("Word-by-word Apple Music wave sync")
                                            .font(.caption2)
                                            .foregroundStyle(theme.accent)
                                    }
                                }
                                Spacer()
                                if let cur = player.currentLyrics?.provider,
                                   cur.localizedCaseInsensitiveContains(src.name) {
                                    Image(systemName: "checkmark").foregroundStyle(theme.accent)
                                }
                            }
                        }
                        .listRowBackground(Color.white.opacity(0.06))
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Lyrics Source")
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
