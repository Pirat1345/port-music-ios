import SwiftUI

public struct PortCompactTrackColumnsView: View {
    public let tracks: [Track]
    public let serverURL: String
    public let activeTrackId: String?
    public let isPlaying: Bool
    public let rowsPerColumn: Int
    public let showRankNumbers: Bool
    public let onSelectTrack: (Track) -> Void

    @ObservedObject private var offlineManager = OfflineDownloadManager.shared

    public init(
        tracks: [Track],
        serverURL: String,
        activeTrackId: String?,
        isPlaying: Bool,
        rowsPerColumn: Int = 4,
        showRankNumbers: Bool = false,
        onSelectTrack: @escaping (Track) -> Void
    ) {
        self.tracks = tracks
        self.serverURL = serverURL
        self.activeTrackId = activeTrackId
        self.isPlaying = isPlaying
        self.rowsPerColumn = max(2, rowsPerColumn)
        self.showRankNumbers = showRankNumbers
        self.onSelectTrack = onSelectTrack
    }

    private var trackColumns: [[(offset: Int, track: Track)]] {
        let indexed = Array(tracks.enumerated()).map { (offset: $0.offset, track: $0.element) }
        var cols: [[(offset: Int, track: Track)]] = []
        var idx = 0
        while idx < indexed.count {
            let end = min(idx + rowsPerColumn, indexed.count)
            cols.append(Array(indexed[idx..<end]))
            idx = end
        }
        return cols
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(Array(trackColumns.enumerated()), id: \.offset) { _, column in
                    VStack(spacing: 4) {
                        ForEach(Array(column.enumerated()), id: \.element.track.id) { rowIdx, entry in
                            let track = entry.track
                            let isActive = (activeTrackId == track.id)
                            let isDownloaded = offlineManager.isDownloaded(trackId: track.id)

                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                onSelectTrack(track)
                            }) {
                                HStack(spacing: 11) {
                                    if showRankNumbers {
                                        Text("\(entry.offset + 1)")
                                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                                            .foregroundColor(entry.offset < 3 ? .white : Color.white.opacity(0.50))
                                            .frame(width: 22, alignment: .trailing)
                                    }

                                    ZStack {
                                        PortCoverImage(
                                            coverUrl: track.coverUrl,
                                            serverURL: serverURL,
                                            placeholderIcon: "music.note",
                                            trackId: track.id
                                        )
                                        .frame(width: 52, height: 52)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                        if isActive {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(Color.black.opacity(0.50))
                                                .frame(width: 52, height: 52)
                                            Image(systemName: isPlaying ? "waveform" : "pause.fill")
                                                .font(.system(size: 14, weight: .bold))
                                                .foregroundColor(.white)
                                        }
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(track.title)
                                            .font(.system(size: 14.5, weight: isActive ? .bold : .semibold))
                                            .foregroundColor(isActive ? Color(hex: "#ff3b5c") : .white)
                                            .lineLimit(1)

                                        HStack(spacing: 5) {
                                            if isDownloaded {
                                                Image(systemName: "arrow.down.circle.fill")
                                                    .font(.system(size: 10.5))
                                                    .foregroundColor(Color(hex: "#30d158"))
                                            }
                                            Text(track.artist)
                                                .font(.system(size: 12.5))
                                                .foregroundColor(Color.white.opacity(0.62))
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer(minLength: 6)

                                    Image(systemName: isActive && isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(isActive ? .white : Color.white.opacity(0.42))
                                }
                                .padding(.vertical, 5)
                                .padding(.horizontal, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PlainButtonStyle())

                            if rowIdx < column.count - 1 {
                                Divider()
                                    .background(Color.white.opacity(0.07))
                                    .padding(.leading, showRankNumbers ? 96 : 68)
                            }
                        }
                    }
                    .frame(width: 296)
                }
            }
            .padding(.horizontal, 20)
        }
    }
}
