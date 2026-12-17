import SwiftUI
import UIKit

// MARK: - Active Line & Instrumental Break Resolution

func portActiveLyricIndex(in lines: [LyricLine], at time: Double) -> Int? {
    guard !lines.isEmpty else { return nil }
    let hasTimedLines = lines.contains { $0.isTimed }
    guard hasTimedLines else { return nil }
    guard let first = lines.first(where: { $0.isTimed }), time >= first.time - 0.35 else {
        return nil
    }
    return lines.lastIndex(where: { $0.isTimed && $0.time <= time + 0.14 })
}

private struct ActiveBreakWindow: Equatable {
    let beforeLineIndex: Int
    let start: Double
    let end: Double

    func progress(at time: Double) -> Double {
        let span = max(0.5, end - start)
        return max(0.0, min(1.0, (time - start) / span))
    }
}

private func resolveActiveBreak(in lines: [LyricLine], activeIndex: Int?, at time: Double) -> ActiveBreakWindow? {
    guard !lines.isEmpty, let first = lines.first, first.isTimed else { return nil }

    // 1. Intro-Pause vor der ersten gesungenen Zeile (>= 4.5s)
    if activeIndex == nil {
        if first.time >= 4.5 && time >= 0.25 && time < first.time - 0.45 {
            return ActiveBreakWindow(beforeLineIndex: 0, start: 0.25, end: first.time - 0.45)
        }
        return nil
    }

    // 2. Instrumentale Pause zwischen zwei Zeilen (>= 6.5s Lücke nach Zeilenende)
    guard let idx = activeIndex, idx + 1 < lines.count else { return nil }
    let current = lines[idx]
    let next = lines[idx + 1]
    guard current.isTimed, next.isTimed else { return nil }

    let currentEnd: Double = {
        if let explicitEnd = current.endTime, explicitEnd < next.time - 0.5 {
            return max(current.time + 0.8, explicitEnd)
        }
        if let lastWordEnd = current.words.last?.end, lastWordEnd < next.time - 0.5 {
            return max(current.time + 0.8, lastWordEnd)
        }
        return current.time + 3.2
    }()

    let gap = next.time - currentEnd
    guard gap >= 6.5 else { return nil }
    let breakStart = currentEnd + 0.25
    let breakEnd = next.time - 0.45
    guard time >= breakStart && time < breakEnd else { return nil }
    return ActiveBreakWindow(beforeLineIndex: idx + 1, start: breakStart, end: breakEnd)
}

// MARK: - Word Join Layout Key & Flow Layout (iOS 16+)

private struct WordJoinKey: LayoutValueKey {
    static let defaultValue: Bool = false
}

private struct WordFlowLayout: Layout {
    var wordSpacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let lines = computeRows(maxWidth: maxWidth, subviews: subviews)
        var totalHeight: CGFloat = 0
        var widest: CGFloat = 0
        for (rowIdx, row) in lines.enumerated() {
            if rowIdx > 0 { totalHeight += lineSpacing }
            totalHeight += row.height
            widest = max(widest, row.width)
        }
        let resolvedWidth = proposal.width ?? widest
        return CGSize(width: resolvedWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for (rowIdx, row) in lines.enumerated() {
            if rowIdx > 0 { y += lineSpacing }
            var x = bounds.minX
            for item in row.items {
                let size = item.size
                let subY = y + (row.height - size.height) * 0.5
                subviews[item.index].place(
                    at: CGPoint(x: x, y: subY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(size)
                )
                x += size.width + item.trailingSpace
            }
            y += row.height
        }
    }

    private struct PlacedWord {
        let index: Int
        let size: CGSize
        let trailingSpace: CGFloat
    }

    private struct WordRow {
        var items: [PlacedWord] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [WordRow] {
        guard !subviews.isEmpty else { return [] }

        // Verbundene Silben zu untrennbaren Wort-Clustern gruppieren (kein Umbruch mitten im Wort)
        var clusters: [[Int]] = []
        var currentCluster: [Int] = []
        for idx in subviews.indices {
            currentCluster.append(idx)
            let isJoined = subviews[idx][WordJoinKey.self]
            if !isJoined {
                clusters.append(currentCluster)
                currentCluster = []
            }
        }
        if !currentCluster.isEmpty {
            clusters.append(currentCluster)
        }

        let safeMaxWidth = max(1, maxWidth - 2.0)
        var rows: [WordRow] = [WordRow()]

        for (clusterPos, cluster) in clusters.enumerated() {
            let sizes = cluster.map { subviews[$0].sizeThatFits(.unspecified) }
            let clusterWidth = sizes.reduce(0) { $0 + ceil($1.width) }
            let clusterHeight = sizes.map { ceil($0.height) }.max() ?? 0
            let hasTrailingSpace = (clusterPos + 1 < clusters.count)
            let leadSpace = rows[rows.count - 1].items.isEmpty ? 0 : wordSpacing

            if !rows[rows.count - 1].items.isEmpty,
               rows[rows.count - 1].width + leadSpace + clusterWidth > safeMaxWidth {
                if var last = rows[rows.count - 1].items.popLast() {
                    rows[rows.count - 1].width = max(0, rows[rows.count - 1].width - last.trailingSpace)
                    last = PlacedWord(index: last.index, size: last.size, trailingSpace: 0)
                    rows[rows.count - 1].items.append(last)
                }
                rows.append(WordRow())
            }

            let rowIdx = rows.count - 1
            for (k, subIdx) in cluster.enumerated() {
                let sz = sizes[k]
                let isLastInCluster = (k == cluster.count - 1)
                let trail = (isLastInCluster && hasTrailingSpace) ? wordSpacing : 0
                rows[rowIdx].items.append(PlacedWord(index: subIdx, size: sz, trailingSpace: trail))
                rows[rowIdx].width += sz.width + trail
            }
            rows[rowIdx].height = max(rows[rowIdx].height, clusterHeight)
        }

        if let lastRowIdx = rows.indices.last, var lastItem = rows[lastRowIdx].items.popLast() {
            rows[lastRowIdx].width = max(0, rows[lastRowIdx].width - lastItem.trailingSpace)
            lastItem = PlacedWord(index: lastItem.index, size: lastItem.size, trailingSpace: 0)
            rows[lastRowIdx].items.append(lastItem)
        }

        return rows
    }
}

// MARK: - Apple Music Main Synced Lyrics View

public struct PortAppleMusicLyricsView: View {
    @ObservedObject private var progress = AudioPlayerProgress.shared
    @ObservedObject private var player = AudioPlayerManager.shared

    public let lyricsLines: [LyricLine]
    public let lyricsSizeScale: CGFloat
    public let compact: Bool
    public let isTablet: Bool
    public let onSeek: (Double) -> Void

    @State private var isBrowsing: Bool = false
    @State private var isDragging: Bool = false
    @State private var hasNativeScrollObserver: Bool = false
    @State private var browseResumeWorkItem: DispatchWorkItem? = nil
    @State private var lastAutoScrolledId: String? = nil

    public init(
        lyricsLines: [LyricLine],
        lyricsSizeScale: CGFloat = 1.0,
        compact: Bool = false,
        isTablet: Bool = false,
        onSeek: @escaping (Double) -> Void
    ) {
        self.lyricsLines = lyricsLines
        self.lyricsSizeScale = lyricsSizeScale
        self.compact = compact
        self.isTablet = isTablet
        self.onSeek = onSeek
    }

    private var baseFontSize: CGFloat {
        let base: CGFloat = isTablet ? 29.0 : (compact ? 23.5 : 27.0)
        return base * lyricsSizeScale
    }

    private var lineRowSpacing: CGFloat {
        compact ? 18.0 : (isTablet ? 26.0 : 22.0)
    }

    private var scrollAnchor: UnitPoint {
        UnitPoint(x: 0.5, y: compact ? 0.34 : 0.28)
    }

    private var isSyncedLyrics: Bool {
        lyricsLines.contains { $0.isTimed }
    }

    private func beginBrowsing() {
        browseResumeWorkItem?.cancel()
        browseResumeWorkItem = nil
        isDragging = true
        if !isBrowsing {
            withAnimation(.easeOut(duration: 0.22)) {
                isBrowsing = true
            }
        }
    }

    private func scheduleBrowsingResume() {
        isDragging = false
        guard isSyncedLyrics else { return }
        browseResumeWorkItem?.cancel()
        let work = DispatchWorkItem { [self] in
            resumeFollowing()
        }
        browseResumeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: work)
    }

    private func resumeFollowing(scrollProxy: ScrollViewProxy? = nil) {
        browseResumeWorkItem?.cancel()
        browseResumeWorkItem = nil
        isDragging = false
        withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.48)) {
            isBrowsing = false
            if let proxy = scrollProxy,
               let targetId = activeScrollTargetId(at: progress.currentTime) {
                lastAutoScrolledId = targetId
                proxy.scrollTo(targetId, anchor: scrollAnchor)
            }
        }
    }

    private func activeScrollTargetId(at time: Double) -> String? {
        if let activeIdx = portActiveLyricIndex(in: lyricsLines, at: time) {
            if let activeBreak = resolveActiveBreak(in: lyricsLines, activeIndex: activeIdx, at: time) {
                return "break_\(activeBreak.beforeLineIndex)"
            }
            return lyricsLines[activeIdx].id
        }
        if let introBreak = resolveActiveBreak(in: lyricsLines, activeIndex: nil, at: time) {
            return "break_\(introBreak.beforeLineIndex)"
        }
        return lyricsLines.first?.id
    }

    public var body: some View {
        let activeIdx = portActiveLyricIndex(in: lyricsLines, at: progress.currentTime)
        let activeBreak = resolveActiveBreak(in: lyricsLines, activeIndex: activeIdx, at: progress.currentTime)
        let targetId = activeScrollTargetId(at: progress.currentTime)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let reduceTransparency = UIAccessibility.isReduceTransparencyEnabled

        ScrollViewReader { proxy in
            ZStack(alignment: .bottom) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: lineRowSpacing) {
                        if let breakWin = activeBreak, breakWin.beforeLineIndex == 0 {
                            AppleMusicBreakDotsRow(
                                breakWindow: breakWin,
                                fontSize: baseFontSize,
                                isLivePlaying: player.isPlaying && !player.isBuffering
                            )
                            .id("break_0")
                            .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
                        }

                        ForEach(Array(lyricsLines.enumerated()), id: \.element.id) { index, line in
                            if let breakWin = activeBreak, breakWin.beforeLineIndex == index, index > 0 {
                                AppleMusicBreakDotsRow(
                                    breakWindow: breakWin,
                                    fontSize: baseFontSize,
                                    isLivePlaying: player.isPlaying && !player.isBuffering
                                )
                                .id("break_\(index)")
                                .transition(.opacity.combined(with: .scale(scale: 0.85, anchor: .leading)))
                            }

                            let isCurrent = (activeIdx == index)
                            let distance: Int? = {
                                if let activeBreak {
                                    return index >= activeBreak.beforeLineIndex
                                        ? (index - activeBreak.beforeLineIndex + 1)
                                        : (index - activeBreak.beforeLineIndex)
                                }
                                if let activeIdx {
                                    return index - activeIdx
                                }
                                return nil
                            }()

                            AppleMusicLyricRow(
                                line: line,
                                lineIndex: index,
                                isCurrent: isCurrent,
                                distance: distance,
                                isSynced: isSyncedLyrics,
                                isBrowsing: isBrowsing,
                                fontSize: baseFontSize,
                                isLivePlaying: player.isPlaying && !player.isBuffering,
                                reduceMotion: reduceMotion,
                                reduceTransparency: reduceTransparency,
                                onTapLine: {
                                    guard line.isTimed else { return }
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    onSeek(line.time)
                                    browseResumeWorkItem?.cancel()
                                    browseResumeWorkItem = nil
                                    isDragging = false
                                    withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.48)) {
                                        isBrowsing = false
                                        lastAutoScrolledId = line.id
                                        proxy.scrollTo(line.id, anchor: scrollAnchor)
                                    }
                                }
                            )
                            .id(line.id)
                        }
                    }
                    .padding(.leading, compact ? 10 : 12)
                    .padding(.trailing, compact ? 22 : 26)
                    .padding(.top, compact ? 26 : 44)
                    .padding(.bottom, compact ? 170 : 280)
                    .background(
                        PortScrollDragObserver(
                            onAttached: {
                                if !hasNativeScrollObserver {
                                    hasNativeScrollObserver = true
                                }
                            },
                            onDragBegan: { beginBrowsing() },
                            onDragEnded: { scheduleBrowsingResume() }
                        )
                    )
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            guard !hasNativeScrollObserver else { return }
                            if abs(value.translation.height) > abs(value.translation.width) {
                                beginBrowsing()
                            }
                        }
                        .onEnded { _ in
                            guard !hasNativeScrollObserver else { return }
                            scheduleBrowsingResume()
                        }
                )
                .mask(
                    LinearGradient(
                        gradient: Gradient(stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: compact ? 0.08 : 0.07),
                            .init(color: .black, location: compact ? 0.85 : 0.86),
                            .init(color: .clear, location: 1.0)
                        ]),
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .onAppear {
                    if let id = targetId {
                        lastAutoScrolledId = id
                        proxy.scrollTo(id, anchor: scrollAnchor)
                    }
                }
                .onChange(of: lyricsLines.first?.id) { _ in
                    lastAutoScrolledId = nil
                    if !isBrowsing, let id = targetId {
                        lastAutoScrolledId = id
                        proxy.scrollTo(id, anchor: scrollAnchor)
                    }
                }
                .onChange(of: isBrowsing) { browsing in
                    guard !browsing, let id = targetId else { return }
                    lastAutoScrolledId = id
                    let anim: Animation = reduceMotion
                        ? .easeInOut(duration: 0.25)
                        : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.50)
                    withAnimation(anim) {
                        proxy.scrollTo(id, anchor: scrollAnchor)
                    }
                }
                .onChange(of: targetId) { newId in
                    guard !isBrowsing, let id = newId, id != lastAutoScrolledId else { return }
                    let previousId = lastAutoScrolledId
                    lastAutoScrolledId = id
                    let isJump = {
                        guard let prev = previousId,
                              let oldIdx = lyricsLines.firstIndex(where: { $0.id == prev }),
                              let curIdx = lyricsLines.firstIndex(where: { $0.id == id }) else {
                            return false
                        }
                        return abs(curIdx - oldIdx) > 3
                    }()
                    let anim: Animation = reduceMotion
                        ? .easeInOut(duration: 0.25)
                        : .timingCurve(0.22, 1.0, 0.36, 1.0, duration: isJump ? 0.36 : 0.52)
                    withAnimation(anim) {
                        proxy.scrollTo(id, anchor: scrollAnchor)
                    }
                }
                .onDisappear {
                    browseResumeWorkItem?.cancel()
                    browseResumeWorkItem = nil
                }

                // Schwebender Apple-Music-Rücksprung-Button beim manuellen Scrollen
                if isBrowsing && isSyncedLyrics && !isDragging {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        resumeFollowing(scrollProxy: proxy)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "waveform")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Zum Songtext")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.18), lineWidth: 0.5)
                        )
                        .shadow(color: Color.black.opacity(0.28), radius: 10, y: 4)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .padding(.bottom, compact ? 14 : 20)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)).combined(with: .move(edge: .bottom)))
                }
            }
        }
    }
}

// MARK: - Single Lyric Line Row (Progressive Blur + Pop-Out Scale + Word Sweep)

private struct AppleMusicLyricRow: View {
    let line: LyricLine
    let lineIndex: Int
    let isCurrent: Bool
    let distance: Int?
    let isSynced: Bool
    let isBrowsing: Bool
    let fontSize: CGFloat
    let isLivePlaying: Bool
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let onTapLine: () -> Void

    private var effectiveFontSize: CGFloat {
        line.isBackground ? max(16.0, fontSize * 0.78) : fontSize
    }

    private var targetOpacity: Double {
        if !isSynced {
            return line.isBackground ? 0.72 : 0.88
        }
        if isCurrent {
            return line.isBackground ? 0.92 : 1.0
        }
        if isBrowsing {
            if let d = distance, d > 0 {
                return line.isBackground ? 0.65 : 0.78
            }
            return line.isBackground ? 0.55 : 0.66
        }
        guard let d = distance else {
            // Vor Beginn der ersten gesungenen Zeile
            let idxOpacity = lineIndex == 0 ? 0.68 : (lineIndex == 1 ? 0.50 : 0.34)
            return line.isBackground ? idxOpacity * 0.85 : idxOpacity
        }
        let absDist = abs(d)
        let isUpcoming = d > 0
        let base: Double
        switch absDist {
        case 1:
            base = isUpcoming ? 0.54 : 0.40
        case 2:
            base = isUpcoming ? 0.38 : 0.28
        case 3:
            base = 0.24
        default:
            base = 0.18
        }
        return line.isBackground ? base * 0.88 : base
    }

    private var targetBlur: CGFloat {
        guard isSynced, !isBrowsing, !reduceTransparency, !isCurrent else {
            return 0.0
        }
        guard let d = distance else {
            guard lineIndex > 0, lineIndex <= 6 else { return 0.0 }
            return min(3.4, CGFloat(lineIndex) * 1.1)
        }
        let absDist = abs(d)
        // Weit außerhalb des Viewports keine teuren GPU-Blur-Filter halten
        guard absDist >= 1 && absDist <= 7 else { return 0.0 }
        switch absDist {
        case 1: return 1.15
        case 2: return 2.15
        case 3: return 3.05
        case 4: return 3.85
        default: return 4.35
        }
    }

    private var targetScale: CGFloat {
        guard isSynced else { return 1.0 }
        if isCurrent {
            return reduceMotion ? 1.0 : 1.045
        }
        if isBrowsing {
            return 0.985
        }
        guard let d = distance else {
            return 0.96
        }
        switch abs(d) {
        case 1: return 0.955
        case 2: return 0.94
        default: return 0.925
        }
    }

    private var targetLiftY: CGFloat {
        guard isSynced, !reduceMotion else { return 0.0 }
        return isCurrent ? -2.5 : 0.0
    }

    private var cascadeDelay: Double {
        guard isSynced, !reduceMotion, !isBrowsing, let d = distance, d > 0 else { return 0.0 }
        return min(0.18, Double(d) * 0.032)
    }

    var body: some View {
        let motionAnim: Animation = reduceMotion
            ? .easeInOut(duration: 0.22)
            : .spring(response: 0.54, dampingFraction: 0.86).delay(cascadeDelay)
        let blurAnim: Animation = .easeInOut(duration: 0.42).delay(cascadeDelay)

        Group {
            if isSynced && !line.words.isEmpty {
                UnifiedKaraokeWordLineView(
                    words: line.words,
                    fontSize: effectiveFontSize,
                    isCurrent: isCurrent,
                    isLivePlaying: isLivePlaying,
                    reduceMotion: reduceMotion
                )
            } else {
                Text(line.text)
                    .font(.system(size: effectiveFontSize, weight: isSynced ? .bold : .semibold))
                    .tracking(-0.42)
                    .lineSpacing(3)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.leading)
                    .shadow(
                        color: (isCurrent && isSynced) ? Color.white.opacity(0.28) : .clear,
                        radius: (isCurrent && isSynced) ? 10 : 0,
                        y: 0
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(targetOpacity)
        .scaleEffect(targetScale, anchor: .leading)
        .offset(y: targetLiftY)
        .blur(radius: targetBlur)
        .animation(motionAnim, value: isCurrent)
        .animation(motionAnim, value: targetScale)
        .animation(motionAnim, value: targetOpacity)
        .animation(blurAnim, value: targetBlur)
        .contentShape(Rectangle())
        .onTapGesture {
            onTapLine()
        }
    }
}

// MARK: - Unified Word Flow (Identischer Umbruch im aktiven & inaktiven Zustand + 60 FPS Karaoke)

private struct UnifiedKaraokeWordLineView: View {
    let words: [LyricWord]
    let fontSize: CGFloat
    let isCurrent: Bool
    let isLivePlaying: Bool
    let reduceMotion: Bool

    var body: some View {
        let wordSpacing = max(5.0, fontSize * 0.25)
        let lineSpacing = max(3.0, fontSize * 0.14)
        let font = Font.system(size: fontSize, weight: .bold)

        if isCurrent {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isLivePlaying)) { _ in
                let currentTime = AudioPlayerManager.shared.liveInterpolatedPlaybackTime()
                WordFlowLayout(wordSpacing: wordSpacing, lineSpacing: lineSpacing) {
                    ForEach(words) { word in
                        ActiveKaraokeWordSpan(
                            word: word,
                            currentTime: currentTime,
                            fontSize: fontSize,
                            reduceMotion: reduceMotion
                        )
                        .layoutValue(key: WordJoinKey.self, value: word.joined)
                    }
                }
            }
        } else {
            WordFlowLayout(wordSpacing: wordSpacing, lineSpacing: lineSpacing) {
                ForEach(words) { word in
                    Text(word.text)
                        .font(font)
                        .tracking(-0.42)
                        .foregroundColor(.white)
                        .fixedSize(horizontal: true, vertical: true)
                        .layoutValue(key: WordJoinKey.self, value: word.joined)
                }
            }
        }
    }
}

private struct ActiveKaraokeWordSpan: View {
    let word: LyricWord
    let currentTime: Double
    let fontSize: CGFloat
    let reduceMotion: Bool

    private var sweepProgress: CGFloat {
        if currentTime <= word.start { return 0.0 }
        if currentTime >= word.end { return 1.0 }
        let span = max(0.04, word.end - word.start)
        let raw = max(0.0, min(1.0, (currentTime - word.start) / span))
        let smooth = raw * raw * (3.0 - 2.0 * raw)
        let blended = 0.5 * raw + 0.5 * smooth
        return CGFloat(blended >= 0.99 ? 1.0 : blended)
    }

    private var liftY: CGFloat {
        guard !reduceMotion else { return 0.0 }
        let p = sweepProgress
        if p <= 0.0 || p >= 1.0 { return 0.0 }
        return -2.2 * sin(p * .pi)
    }

    private var glowStrength: Double {
        let held = word.end - word.start
        guard held >= 0.72 else { return 0.0 }
        let strength = min(1.0, (held - 0.72) / 1.5 + 0.30)
        if currentTime < word.start { return 0.0 }
        if currentTime <= word.end {
            return strength * ((currentTime - word.start) / max(0.05, held))
        }
        let fadeAfter = max(0.0, 1.0 - (currentTime - word.end) / 0.45)
        return strength * fadeAfter
    }

    var body: some View {
        let p = sweepProgress
        let font = Font.system(size: fontSize, weight: .bold)

        ZStack(alignment: .leading) {
            Text(word.text)
                .font(font)
                .tracking(-0.42)
                .foregroundColor(Color.white.opacity(0.36))

            if p > 0.002 {
                let litWord = Text(word.text)
                    .font(font)
                    .tracking(-0.42)
                    .foregroundColor(.white)

                if p >= 0.995 {
                    litWord
                        .shadow(
                            color: glowStrength > 0.02 ? Color.white.opacity(0.72 * glowStrength) : .clear,
                            radius: glowStrength > 0.02 ? 9 : 0,
                            y: 0
                        )
                } else {
                    let lead = max(0.0, p - 0.14)
                    let tail = min(1.0, p + 0.14)
                    litWord
                        .mask(
                            GeometryReader { geo in
                                LinearGradient(
                                    stops: [
                                        .init(color: .white, location: 0.0),
                                        .init(color: .white, location: lead),
                                        .init(color: .clear, location: tail),
                                        .init(color: .clear, location: 1.0)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                .frame(width: geo.size.width, height: geo.size.height)
                            }
                        )
                        .shadow(
                            color: glowStrength > 0.02 ? Color.white.opacity(0.72 * glowStrength) : .clear,
                            radius: glowStrength > 0.02 ? 9 : 0,
                            y: 0
                        )
                }
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        .offset(y: liftY)
    }
}

// MARK: - Apple Music Instrumental Break Dots (• • •)

private struct AppleMusicBreakDotsRow: View {
    let breakWindow: ActiveBreakWindow
    let fontSize: CGFloat
    let isLivePlaying: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isLivePlaying)) { _ in
            let now = AudioPlayerManager.shared.liveInterpolatedPlaybackTime()
            let progress = breakWindow.progress(at: now)
            let breath = 0.92 + 0.08 * sin(now * .pi * 0.75)
            let dotSize = max(9.0, min(14.0, fontSize * 0.42))
            let gap = max(6.0, dotSize * 0.58)

            HStack(spacing: gap) {
                ForEach(0..<3, id: \.self) { idx in
                    let segStart = Double(idx) / 3.0
                    let segEnd = Double(idx + 1) / 3.0
                    let dotFill = max(0.0, min(1.0, (progress - segStart) / max(0.01, segEnd - segStart)))
                    let opacity = 0.26 + 0.74 * dotFill
                    let dotScale = (0.86 + 0.16 * dotFill) * breath

                    Circle()
                        .fill(Color.white.opacity(opacity))
                        .frame(width: dotSize, height: dotSize)
                        .scaleEffect(dotScale)
                        .shadow(
                            color: dotFill > 0.3 ? Color.white.opacity(0.28 * dotFill) : .clear,
                            radius: 5
                        )
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - UIScrollView Pan Detector (Blur sofort auf 0 beim Scrollen ohne SwiftUI-Scroll zu blockieren)

private struct PortScrollDragObserver: UIViewRepresentable {
    let onAttached: () -> Void
    let onDragBegan: () -> Void
    let onDragEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onAttached: onAttached, onDragBegan: onDragBegan, onDragEnded: onDragEnded)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onAttached = onAttached
        context.coordinator.onDragBegan = onDragBegan
        context.coordinator.onDragEnded = onDragEnded
        DispatchQueue.main.async { [weak uiView] in
            guard let uiView else { return }
            context.coordinator.attachIfNeeded(from: uiView)
        }
    }

    final class Coordinator: NSObject {
        var onAttached: () -> Void
        var onDragBegan: () -> Void
        var onDragEnded: () -> Void
        private weak var attachedScrollView: UIScrollView?
        private var decelerateTimer: Timer?

        init(onAttached: @escaping () -> Void, onDragBegan: @escaping () -> Void, onDragEnded: @escaping () -> Void) {
            self.onAttached = onAttached
            self.onDragBegan = onDragBegan
            self.onDragEnded = onDragEnded
        }

        deinit {
            decelerateTimer?.invalidate()
        }

        func attachIfNeeded(from view: UIView) {
            var cursor: UIView? = view.superview
            while let current = cursor {
                if let scrollView = current as? UIScrollView {
                    if attachedScrollView !== scrollView {
                        attachedScrollView = scrollView
                        scrollView.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
                        onAttached()
                    }
                    return
                }
                cursor = current.superview
            }
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            switch recognizer.state {
            case .began, .changed:
                decelerateTimer?.invalidate()
                decelerateTimer = nil
                onDragBegan()
            case .ended, .cancelled, .failed:
                waitUntilDecelerationStops()
            default:
                break
            }
        }

        private func waitUntilDecelerationStops() {
            decelerateTimer?.invalidate()
            let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] timer in
                guard let self else {
                    timer.invalidate()
                    return
                }
                guard let scroll = self.attachedScrollView else {
                    timer.invalidate()
                    self.decelerateTimer = nil
                    self.onDragEnded()
                    return
                }
                if !scroll.isDragging && !scroll.isDecelerating {
                    timer.invalidate()
                    self.decelerateTimer = nil
                    self.onDragEnded()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            decelerateTimer = timer
        }
    }
}
