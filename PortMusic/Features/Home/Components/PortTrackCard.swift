import SwiftUI

public struct PortCardPlayIcon: View {
    public let trackId: String?
    public let fallbackIsPlaying: Bool
    public var fontSize: CGFloat = 15
    public var color: Color = .black
    public var offsetPlayX: CGFloat = 1

    @ObservedObject private var playerPresence = AudioPlayerPresence.shared

    public init(
        trackId: String?,
        fallbackIsPlaying: Bool = false,
        fontSize: CGFloat = 15,
        color: Color = .black,
        offsetPlayX: CGFloat = 1
    ) {
        self.trackId = trackId
        self.fallbackIsPlaying = fallbackIsPlaying
        self.fontSize = fontSize
        self.color = color
        self.offsetPlayX = offsetPlayX
    }

    private var activePlaying: Bool {
        if let trackId {
            return playerPresence.isPlaying && playerPresence.activeTrackId == trackId
        }
        return fallbackIsPlaying
    }

    public var body: some View {
        Image(systemName: activePlaying ? "pause.fill" : "play.fill")
            .font(.system(size: fontSize, weight: .bold))
            .foregroundColor(color)
            .offset(x: activePlaying ? 0 : offsetPlayX)
    }
}

public struct PortTrackCard: View {
    public let title: String
    public let subtitle: String
    public let coverUrl: String?
    public let serverURL: String
    public let rank: Int?
    public let isPlaying: Bool
    public let trackId: String?
    public let onTap: (() -> Void)?
    public let onPlay: (() -> Void)?

    // Standard Initializer for Songs (tapping card plays the song)
    public init(
        title: String,
        subtitle: String,
        coverUrl: String?,
        serverURL: String = "",
        rank: Int? = nil,
        isPlaying: Bool = false,
        trackId: String? = nil,
        onPlay: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.coverUrl = coverUrl
        self.serverURL = serverURL
        self.rank = rank
        self.isPlaying = isPlaying
        self.trackId = trackId
        self.onTap = onPlay
        self.onPlay = onPlay
    }

    // Initializer for Navigable Items (e.g. Playlists: onTap is nil so NavigationLink triggers, onPlay fetches and plays)
    public init(
        title: String,
        subtitle: String,
        coverUrl: String?,
        serverURL: String = "",
        rank: Int? = nil,
        isPlaying: Bool = false,
        trackId: String? = nil,
        onTap: (() -> Void)? = nil,
        onPlay: (() -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.coverUrl = coverUrl
        self.serverURL = serverURL
        self.rank = rank
        self.isPlaying = isPlaying
        self.trackId = trackId
        self.onTap = onTap
        self.onPlay = onPlay
    }

    public var body: some View {
        let cardContent = VStack(alignment: .leading, spacing: 8) {
            // Cover-Box 1:1
            ZStack(alignment: .topLeading) {
                PortCoverImage(
                    coverUrl: coverUrl,
                    serverURL: serverURL,
                    placeholderIcon: "music.note",
                    trackId: trackId
                )
                .frame(width: 145, height: 145)
                .clipShape(RoundedRectangle(cornerRadius: 14))

                // Rang-Badge (falls vorhanden z. B. in Top Hits)
                if let r = rank {
                    Text("\(r)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(8)
                }

                // Schwebender Play-Button unten rechts
                if let playAction = onPlay {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Button(action: playAction) {
                                ZStack {
                                    Circle()
                                        .fill(Color.white)
                                        .frame(width: 38, height: 38)
                                        .shadow(color: Color.black.opacity(0.40), radius: 6, y: 2)

                                    if let trackId {
                                        PortCardPlayIcon(
                                            trackId: trackId,
                                            fallbackIsPlaying: isPlaying,
                                            fontSize: 15,
                                            color: .black,
                                            offsetPlayX: 1
                                        )
                                    } else {
                                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundColor(.black)
                                            .offset(x: isPlaying ? 0 : 1)
                                    }
                                }
                            }
                            .buttonStyle(PlainButtonStyle())
                            .padding(8)
                        }
                    }
                }
            }
            .frame(width: 145, height: 145)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.white.opacity(0.10), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.35), radius: 8, y: 3)

            // Titel & Interpret
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(PortColors.textPrimary)
                    .lineLimit(1)
                    .frame(width: 145, alignment: .leading)

                Text(subtitle)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundColor(Color(hex: "#a0a0a0"))
                    .lineLimit(1)
                    .frame(width: 145, alignment: .leading)
            }
        }

        if let tapAction = onTap {
            Button(action: tapAction) {
                cardContent
            }
            .buttonStyle(PlainButtonStyle())
        } else {
            cardContent
        }
    }
}
