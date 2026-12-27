// SPDX-License-Identifier: GPL-3.0-only
// Authentic Apple Music 60fps word-by-word karaoke lyrics engine:
// - Syllable-aware horizontal gradient sweep + subtle active lift & glow
// - Progressive distance blur & vertical edge fade mask (Apple Music iOS style)
// - 2-line inline Now Playing karaoke preview (Revera immersive style)
// - Compact Home screen live lyrics banner

import SwiftUI

// MARK: - Word & Syllable Clustering Engine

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
        if nowMs <= startMs { return 0.0 }
        if nowMs >= endMs && endMs > startMs { return 1.0 }

        var totalWeight: CGFloat = 0
        var filledWeight: CGFloat = 0
        for s in spans {
            let w = max(s.weight, 0.5)
            totalWeight += w
            let dur = max(s.endMs - s.startMs, 90)
            let local = CGFloat(nowMs - s.startMs) / CGFloat(dur)
            filledWeight += w * min(1.0, max(0.0, local))
        }
        guard totalWeight > 0 else { return 0.0 }
        return min(1.0, max(0.0, filledWeight / totalWeight))
    }

    /// Smooth 0.0 ... 1.0 boost while the word is actively being sung (drives subtle lift & glow).
    public func activeGlow(at nowMs: Int64) -> CGFloat {
        let effectiveEnd = max(endMs, startMs + 180)
        guard nowMs >= startMs - 30 && nowMs <= effectiveEnd + 90 else { return 0.0 }
        let p = fillProgress(at: nowMs)
        // Smooth arch peaking mid-word and settling cleanly as the word completes.
        return sin(p * .pi)
    }
}

public enum KaraokeTiming {
    public static func activeLineIndex(in lyrics: Lyrics, nowMs: Int64) -> Int {
        guard lyrics.synced, !lyrics.lines.isEmpty else { return -1 }
        var idx = -1
        for (i, line) in lyrics.lines.enumerated() {
            if line.timeMs <= nowMs + 100 { idx = i } else { break }
        }
        return idx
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
            let eMs = curSpans.map { max($0.endMs, $0.startMs + 120) }.max() ?? (sMs + 180)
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

            // If a single span contains multiple space-separated words, split proportionally.
            let parts = trimmed.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            if parts.count > 1 {
                let totalChars = max(1, parts.reduce(0) { $0 + $1.count })
                let totalDur = max(Int64(120), word.endMs - word.startMs)
                var cursorMs = word.startMs
                for (i, part) in parts.enumerated() {
                    let share = Int64((Double(part.count) / Double(totalChars)) * Double(totalDur))
                    let partEnd = (i == parts.count - 1) ? max(word.endMs, cursorMs + 80) : (cursorMs + max(60, share))
                    curText += part
                    curSpans.append(.init(text: part, startMs: cursorMs, endMs: partEnd, weight: CGFloat(part.count)))
                    let isLast = (i == parts.count - 1)
                    if !isLast || trailingSpace {
                        flush(spaceAfter: true)
                    }
                    cursorMs = partEnd
                }
            } else {
                // CJK characters can wrap individually without spaces.
                let isCJK = trimmed.unicodeScalars.contains {
                    ($0.value >= 0x3040 && $0.value <= 0x9FFF) || ($0.value >= 0xAC00 && $0.value <= 0xD7AF)
                }
                curText += trimmed
                curSpans.append(.init(
                    text: trimmed,
                    startMs: word.startMs,
                    endMs: max(word.endMs, word.startMs + 120),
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

// MARK: - Wrapping Word Flow Layout (iOS 16+, Fixed Zoom-Safe Balanced Line Wrapping)

public struct KaraokeWordWrapLayout: Layout {
    public var spaceWidth: CGFloat
    public var lineSpacing: CGFloat
    public var alignTrailing: Bool
    public var maxLines: Int?

    public init(spaceWidth: CGFloat = 6.5, lineSpacing: CGFloat = 5, alignTrailing: Bool = false, maxLines: Int? = nil) {
        self.spaceWidth = spaceWidth
        self.lineSpacing = lineSpacing
        self.alignTrailing = alignTrailing
        self.maxLines = maxLines
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        guard !rows.isEmpty else { return .zero }
        let height = rows.reduce(CGFloat(0)) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        let usedWidth = proposal.width ?? (rows.map(\.width).max() ?? 0)
        return CGSize(width: usedWidth, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var placedIndices = Set<Int>()
        var y = bounds.minY
        for row in rows {
            var x = alignTrailing ? (bounds.maxX - row.width) : bounds.minX
            for item in row.items {
                placedIndices.insert(item.index)
                let yOffset = y + (row.height - item.size.height) * 0.5
                subviews[item.index].place(
                    at: CGPoint(x: x, y: yOffset),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + item.gapAfter
            }
            y += row.height + lineSpacing
        }
        // Hide any overflow subviews cleanly when maxLines truncates compact previews (Home/Mini banner).
        if placedIndices.count < subviews.count {
            for idx in subviews.indices where !placedIndices.contains(idx) {
                subviews[idx].place(at: CGPoint(x: bounds.maxX + 4000, y: bounds.maxY + 4000), proposal: .zero)
            }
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
        guard !subviews.isEmpty else { return [] }
        let safeWidth = maxWidth.isFinite ? max(1, maxWidth - 2) : .infinity

        var measured: [RowItem] = []
        measured.reserveCapacity(subviews.count)
        for (idx, sub) in subviews.enumerated() {
            let size = sub.sizeThatFits(ProposedViewSize(width: safeWidth, height: nil))
            let wantsSpace = sub[KaraokeSpaceAfterKey.self]
            measured.append(RowItem(index: idx, size: size, gapAfter: wantsSpace ? spaceWidth : 0))
        }

        // 1. Greedy minimum-row pass at full zoomed-in width (guarantees every row fits at 1.0x active scale).
        let greedy = packRows(items: measured, limit: safeWidth)
        var finalRows = greedy

        // 2. Balance word count across rows when wrapping onto 2+ lines (without ever adding extra rows or exceeding safeWidth).
        if greedy.count >= 2 && maxLines == nil && safeWidth.isFinite {
            let totalWidth = measured.reduce(CGFloat(0)) { $0 + $1.size.width + $1.gapAfter }
            var lo = max(totalWidth / CGFloat(greedy.count), measured.map(\.size.width).max() ?? 0)
            var hi = safeWidth
            var best = greedy
            for _ in 0..<8 {
                let mid = (lo + hi) * 0.5
                let cand = packRows(items: measured, limit: mid)
                if cand.count <= greedy.count {
                    best = cand
                    hi = mid
                } else {
                    lo = mid
                }
            }
            finalRows = best
        }

        if let maxLines, finalRows.count > maxLines {
            return Array(finalRows.prefix(maxLines))
        }
        return finalRows
    }

    private func packRows(items: [RowItem], limit: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for item in items {
            if !current.items.isEmpty && current.width + item.size.width > limit + 0.5 {
                if let last = current.items.last {
                    current.width -= last.gapAfter
                    current.items[current.items.count - 1] = RowItem(index: last.index, size: last.size, gapAfter: 0)
                }
                rows.append(current)
                current = Row()
            }
            current.items.append(item)
            current.width += item.size.width + item.gapAfter
            current.height = max(current.height, item.size.height)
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

// MARK: - Single Karaoke Word View (Smooth Apple Music Horizontal Fill + Lift + Glow)

public struct KaraokeWordPieceView: View {
    public let cluster: KaraokeWordCluster
    public let nowMs: Int64
    public let fontSize: CGFloat
    public let fontWeight: Font.Weight
    public let unsungOpacity: Double

    public var body: some View {
        let p = cluster.fillProgress(at: nowMs)
        let glow = cluster.activeGlow(at: nowMs)
        let font = Font.system(size: fontSize, weight: fontWeight)

        Text(cluster.displayText)
            .font(font)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(.white.opacity(unsungOpacity))
            .overlay {
                if p > 0.001 {
                    Text(cluster.displayText)
                        .font(font)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(.white)
                        .mask(
                            GeometryReader { geo in
                                if p >= 0.999 {
                                    Color.white
                                } else {
                                    // Soft 16% feather edge across the active syllable, exactly like Apple Music Sing.
                                    let feather: CGFloat = 0.16
                                    let lead = max(0, p - feather * 0.5)
                                    let trail = min(1, p + feather * 0.5)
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
            .shadow(color: .white.opacity(0.38 * glow), radius: 7 * glow, x: 0, y: 0)
            .offset(y: -1.6 * glow)
            .layoutValue(key: KaraokeSpaceAfterKey.self, value: cluster.hasSpaceAfter)
    }
}

// MARK: - Karaoke Line Renderer (Word-Synced or Line-Synced)

public struct KaraokeLineTextView: View {
    public let line: LyricLine
    public let isActive: Bool
    public let isPast: Bool
    public let nowMs: Int64
    public let activeFontSize: CGFloat
    public let inactiveFontSize: CGFloat
    public let unsungOpacity: Double
    public let wordSyncEnabled: Bool
    public let maxLines: Int?

    public init(
        line: LyricLine,
        isActive: Bool,
        isPast: Bool,
        nowMs: Int64,
        activeFontSize: CGFloat = 27,
        inactiveFontSize: CGFloat = 27,
        unsungOpacity: Double = 0.36,
        wordSyncEnabled: Bool = true,
        maxLines: Int? = nil
    ) {
        self.line = line
        self.isActive = isActive
        self.isPast = isPast
        self.nowMs = nowMs
        self.activeFontSize = activeFontSize
        self.inactiveFontSize = inactiveFontSize
        self.unsungOpacity = unsungOpacity
        self.wordSyncEnabled = wordSyncEnabled
        self.maxLines = maxLines
    }

    public var body: some View {
        let alignTrailing = line.voice == 2
        // Always lay out every line at its FULL zoomed-in activeFontSize using identical wrapping so
        // zooming in/out via GPU scaleEffect NEVER causes words to reflow or jump lines!
        let layoutSize = max(activeFontSize, inactiveFontSize)

        if wordSyncEnabled, let words = line.words, !words.isEmpty {
            let clusters = KaraokeTiming.buildClusters(from: words)
            KaraokeWordWrapLayout(
                spaceWidth: layoutSize * 0.24,
                lineSpacing: layoutSize * 0.18,
                alignTrailing: alignTrailing,
                maxLines: maxLines
            ) {
                ForEach(clusters) { cluster in
                    if isActive {
                        KaraokeWordPieceView(
                            cluster: cluster,
                            nowMs: nowMs,
                            fontSize: layoutSize,
                            fontWeight: .bold,
                            unsungOpacity: unsungOpacity
                        )
                    } else {
                        Text(cluster.displayText)
                            .font(.system(size: layoutSize, weight: .bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .foregroundStyle(.white.opacity(isPast ? 0.34 : 0.44))
                            .layoutValue(key: KaraokeSpaceAfterKey.self, value: cluster.hasSpaceAfter)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: alignTrailing ? .trailing : .leading)
            .modifier(OptionalClipModifier(shouldClip: maxLines != nil))
        } else {
            Text(line.text)
                .font(.system(size: layoutSize, weight: .bold))
                .foregroundStyle(.white.opacity(isActive ? 1.0 : (isPast ? 0.34 : 0.44)))
                .multilineTextAlignment(alignTrailing ? .trailing : .leading)
                .lineLimit(maxLines)
        }
    }
}

private struct OptionalClipModifier: ViewModifier {
    let shouldClip: Bool
    func body(content: Content) -> some View {
        if shouldClip { content.clipped() }
        else { content }
    }
}

// MARK: - 2-Line Live Karaoke Preview on Main Now Playing Screen (Matches Screenshot 1!)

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
                        VStack(alignment: .leading, spacing: 4) {
                            KaraokeLineTextView(
                                line: firstLine,
                                isActive: lyrics.synced && rawIdx >= 0,
                                isPast: false,
                                nowMs: nowMs,
                                activeFontSize: 16.5,
                                inactiveFontSize: 16.5,
                                unsungOpacity: 0.48,
                                wordSyncEnabled: theme.wordByWordLyrics,
                                maxLines: 2
                            )

                            if let next = secondLine {
                                Text(next.text)
                                    .font(.system(size: 16.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.50))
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
                            .frame(width: 44, height: 44)

                        VStack(alignment: .leading, spacing: 3) {
                            KaraokeLineTextView(
                                line: line,
                                isActive: lyrics.synced,
                                isPast: false,
                                nowMs: nowMs,
                                activeFontSize: 14.5,
                                inactiveFontSize: 14.5,
                                unsungOpacity: 0.48,
                                wordSyncEnabled: theme.wordByWordLyrics,
                                maxLines: 1
                            )

                            Text(nextLine?.text ?? "\(track.name) · \(track.primaryArtist)")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.52))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)

                        Image(systemName: "quote.bubble.fill")
                            .font(.subheadline)
                            .foregroundStyle(theme.accent)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .reveraGlassCard(cornerRadius: 16, interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Full Apple Music Inline Scrolling Lyrics View (Matches Screenshot 2!)

public struct AppleMusicInlineLyricsScroll: View {
    @EnvironmentObject var player: AudioPlayerEngine
    @EnvironmentObject var theme: ThemeManager
    public let onOpenSourcePicker: () -> Void

    public init(onOpenSourcePicker: @escaping () -> Void) {
        self.onOpenSourcePicker = onOpenSourcePicker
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
                        LazyVStack(alignment: .leading, spacing: 24) {
                            Color.clear.frame(height: 18)

                            ForEach(Array(lyrics.lines.enumerated()), id: \.element.id) { idx, line in
                                let isActive = lyrics.synced && idx == activeIdx
                                let isPast = lyrics.synced && activeIdx >= 0 && idx < activeIdx
                                let dist = (lyrics.synced && activeIdx >= 0) ? (idx - activeIdx) : 0
                                let blurAmount = appleMusicBlur(distance: dist, synced: lyrics.synced)
                                let rowOpacity = appleMusicOpacity(distance: dist, synced: lyrics.synced)
                                let alignRight = line.voice == 2

                                VStack(alignment: alignRight ? .trailing : .leading, spacing: 6) {
                                    KaraokeLineTextView(
                                        line: line,
                                        isActive: isActive,
                                        isPast: isPast,
                                        nowMs: nowMs,
                                        activeFontSize: 27,
                                        inactiveFontSize: 27,
                                        unsungOpacity: 0.38,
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
                                .opacity(rowOpacity)
                                .blur(radius: blurAmount)
                                .scaleEffect(isActive ? 1.0 : 0.90, anchor: alignRight ? .trailing : .leading)
                                .animation(.spring(response: 0.42, dampingFraction: 0.86), value: activeIdx)
                                .id(line.id)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if lyrics.synced {
                                        let targetMs = line.words?.first?.startMs ?? line.timeMs
                                        player.seek(to: TimeInterval(max(0, targetMs)) / 1000.0)
                                    }
                                }
                            }

                            if let prov = lyrics.provider {
                                Button(action: onOpenSourcePicker) {
                                    Text("Written & synced via \(prov) · Tap to switch source")
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.45))
                                        .padding(.top, 12)
                                        .padding(.bottom, 48)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 26)
                    }
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .black, location: 0.09),
                                .init(color: .black, location: 0.86),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .onAppear {
                        if lyrics.lines.indices.contains(activeIdx) {
                            proxy.scrollTo(lyrics.lines[activeIdx].id, anchor: UnitPoint(x: 0.5, y: 0.30))
                        }
                    }
                    .onChange(of: activeIdx) { newIdx in
                        guard lyrics.lines.indices.contains(newIdx) else { return }
                        withAnimation(.spring(response: 0.46, dampingFraction: 0.85)) {
                            proxy.scrollTo(lyrics.lines[newIdx].id, anchor: UnitPoint(x: 0.5, y: 0.30))
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: "quote.bubble")
                    .font(.system(size: 36))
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
            .frame(maxWidth: .infinity)
        }
    }

    /// Matches Apple Music iOS lyrics depth-of-field blur (Screenshot 2):
    /// active line = 0, immediate upcoming line (+1) stays crisp for reading ahead, past & distant lines blur progressively.
    private func appleMusicBlur(distance: Int, synced: Bool) -> CGFloat {
        guard synced else { return 0 }
        switch distance {
        case 0: return 0
        case 1: return 0.35
        case -1: return 2.2
        case 2: return 1.8
        default: return min(4.6, CGFloat(abs(distance)) * 1.5)
        }
    }

    private func appleMusicOpacity(distance: Int, synced: Bool) -> Double {
        guard synced else { return 0.92 }
        switch distance {
        case 0: return 1.0
        case 1: return 0.78
        case -1: return 0.42
        case 2: return 0.52
        default: return max(0.22, 0.52 - Double(abs(distance) - 2) * 0.10)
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
                                        Text("Word-by-word Apple Music sync")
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
