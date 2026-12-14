import SwiftUI

public struct HomeArtistSet: Codable, Identifiable, Equatable {
    public var id: String { name.lowercased() }
    public let name: String
    public let picture: String?
    public let tracks: [Track]

    public init(name: String, picture: String?, tracks: [Track]) {
        self.name = name
        self.picture = picture
        self.tracks = tracks
    }
}

public struct PortArtistSetShelfView: View {
    public let sets: [HomeArtistSet]
    public let serverURL: String
    public let activeTrackId: String?
    public let isPlaying: Bool
    public let onPlayTrack: (Track, HomeArtistSet) -> Void

    public init(
        sets: [HomeArtistSet],
        serverURL: String,
        activeTrackId: String?,
        isPlaying: Bool,
        onPlayTrack: @escaping (Track, HomeArtistSet) -> Void
    ) {
        self.sets = sets
        self.serverURL = serverURL
        self.activeTrackId = activeTrackId
        self.isPlaying = isPlaying
        self.onPlayTrack = onPlayTrack
    }

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(sets) { artistSet in
                    PortArtistSetCard(
                        artistSet: artistSet,
                        serverURL: serverURL,
                        activeTrackId: activeTrackId,
                        isPlaying: isPlaying,
                        onPlayTrack: { track in
                            onPlayTrack(track, artistSet)
                        }
                    )
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

private struct PortArtistSetCard: View {
    let artistSet: HomeArtistSet
    let serverURL: String
    let activeTrackId: String?
    let isPlaying: Bool
    let onPlayTrack: (Track) -> Void

    @ObservedObject private var offlineManager = OfflineDownloadManager.shared

    private var initials: String {
        let parts = artistSet.name.split(separator: " ")
        if parts.count >= 2 {
            return String(parts[0].prefix(1) + parts[1].prefix(1)).uppercased()
        }
        return String(artistSet.name.prefix(2)).uppercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            NavigationLink(value: AppRoute.artist(name: artistSet.name, coverUrl: artistSet.picture)) {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color(hex: "#1c1c20"))
                            .frame(width: 48, height: 48)

                        Text(initials)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(Color.white.opacity(0.70))

                        if let resolved = resolveCoverURL(artistSet.picture, serverURL: serverURL) {
                            PortCachedAsyncImage(url: resolved) { image in
                                image
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 48, height: 48)
                                    .clipShape(Circle())
                            } placeholder: {
                                EmptyView()
                            }
                        }
                    }
                    .frame(width: 48, height: 48)
                    .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("KÜNSTLER-SET")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(1.1)
                            .foregroundColor(Color.white.opacity(0.52))

                        Text(artistSet.name)
                            .font(.manosque(size: 21))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                    }

                    Spacer(minLength: 6)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.45))
                }
            }
            .buttonStyle(PlainButtonStyle())

            VStack(spacing: 2) {
                let rows = Array(artistSet.tracks.prefix(4))
                ForEach(Array(rows.enumerated()), id: \.element.id) { idx, track in
                    let isActive = (activeTrackId == track.id)
                    let isDownloaded = offlineManager.isDownloaded(trackId: track.id)

                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onPlayTrack(track)
                    }) {
                        HStack(spacing: 10) {
                            ZStack {
                                PortCoverImage(
                                    coverUrl: track.coverUrl ?? artistSet.picture,
                                    serverURL: serverURL,
                                    placeholderIcon: "music.note",
                                    trackId: track.id
                                )
                                .frame(width: 42, height: 42)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                                if isActive {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.black.opacity(0.48))
                                        .frame(width: 42, height: 42)
                                    Image(systemName: isPlaying ? "waveform" : "pause.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundColor(.white)
                                }
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.system(size: 13.5, weight: isActive ? .bold : .semibold))
                                    .foregroundColor(isActive ? Color(hex: "#ff3b5c") : .white)
                                    .lineLimit(1)

                                HStack(spacing: 5) {
                                    if isDownloaded {
                                        Image(systemName: "arrow.down.circle.fill")
                                            .font(.system(size: 10))
                                            .foregroundColor(Color(hex: "#30d158"))
                                    }
                                    Text(track.album?.isEmpty == false ? track.album! : track.artist)
                                        .font(.system(size: 11.5))
                                        .foregroundColor(Color.white.opacity(0.58))
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 6)

                            Image(systemName: isActive && isPlaying ? "pause.circle.fill" : "play.circle")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundColor(isActive ? .white : Color.white.opacity(0.55))
                        }
                        .padding(.vertical, 6)
                        .padding(.horizontal, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())

                    if idx < rows.count - 1 {
                        Divider()
                            .background(Color.white.opacity(0.06))
                            .padding(.leading, 56)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 304)
        .background(Color.white.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
    }
}
