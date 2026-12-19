import SwiftUI

// MARK: - Animated Equalizer Bars Live Indicator
public struct EqualizerBarsView: View {
    @State private var isAnimating: Bool = false
    public var color: Color = .white

    public init(color: Color = .white) {
        self.color = color
    }

    public var body: some View {
        HStack(spacing: 2.5) {
            RoundedRectangle(cornerRadius: 1)
                .fill(color)
                .frame(width: 2.5, height: isAnimating ? 15 : 4)
                .animation(Animation.easeInOut(duration: 0.45).repeatForever(autoreverses: true), value: isAnimating)
            RoundedRectangle(cornerRadius: 1)
                .fill(color)
                .frame(width: 2.5, height: isAnimating ? 7 : 16)
                .animation(Animation.easeInOut(duration: 0.35).repeatForever(autoreverses: true).delay(0.12), value: isAnimating)
            RoundedRectangle(cornerRadius: 1)
                .fill(color)
                .frame(width: 2.5, height: isAnimating ? 16 : 5)
                .animation(Animation.easeInOut(duration: 0.50).repeatForever(autoreverses: true).delay(0.24), value: isAnimating)
        }
        .frame(height: 18)
        .onAppear {
            isAnimating = true
        }
    }
}

// MARK: - Mobile TrackRow Component (Feature #16)
public struct TrackRowView: View {
    public let track: Track
    public var index: Int? = nil
    public var contextQueue: [Track] = []
    public let serverURL: String
    public var isLiked: Bool = false
    public var isDownloaded: Bool = false
    public var showCover: Bool = true
    public var showTrackNumber: Bool = false
    public var onToggleLike: (() -> Void)? = nil
    public var onSelectArtist: ((String) -> Void)? = nil
    public var onSelectAlbum: ((String) -> Void)? = nil
    public var onAddToPlaylist: (() -> Void)? = nil
    public var onRemoveFromPlaylist: (() -> Void)? = nil
    public var excludedPlaylistId: String? = nil
    public var sourceContext: String? = nil
    public var queueId: String? = nil
    public var onTap: (() -> Void)? = nil
    public var onEditLocalMetadata: ((Track) -> Void)? = nil
    public var onDeleteLocalTrack: ((Track) -> Void)? = nil
    public var useFlatListRowStyle: Bool = false

    @ObservedObject private var playerPresence = AudioPlayerPresence.shared
    @ObservedObject private var offlineManager = OfflineDownloadManager.shared
    private var player: AudioPlayerManager { AudioPlayerManager.shared }
    @ObservedObject private var sessionManager = SessionManager.shared
    @State private var localLiked: Bool = false
    @State private var showShareSheet: Bool = false
    @State private var showAddToPlaylistSheet: Bool = false

    public init(
        track: Track,
        index: Int? = nil,
        contextQueue: [Track] = [],
        serverURL: String,
        isLiked: Bool = false,
        isDownloaded: Bool = false,
        showCover: Bool = true,
        showTrackNumber: Bool = false,
        onToggleLike: (() -> Void)? = nil,
        onSelectArtist: ((String) -> Void)? = nil,
        onSelectAlbum: ((String) -> Void)? = nil,
        onAddToPlaylist: (() -> Void)? = nil,
        onRemoveFromPlaylist: (() -> Void)? = nil,
        excludedPlaylistId: String? = nil,
        sourceContext: String? = nil,
        queueId: String? = nil,
        onTap: (() -> Void)? = nil,
        onEditLocalMetadata: ((Track) -> Void)? = nil,
        onDeleteLocalTrack: ((Track) -> Void)? = nil,
        useFlatListRowStyle: Bool = false
    ) {
        self.track = track
        self.index = index
        self.contextQueue = contextQueue
        self.serverURL = serverURL
        self.isLiked = isLiked
        self.isDownloaded = isDownloaded
        self.showCover = showCover
        self.showTrackNumber = showTrackNumber
        self.onToggleLike = onToggleLike
        self.onSelectArtist = onSelectArtist
        self.onSelectAlbum = onSelectAlbum
        self.onAddToPlaylist = onAddToPlaylist
        self.onRemoveFromPlaylist = onRemoveFromPlaylist
        self.excludedPlaylistId = excludedPlaylistId
        self.sourceContext = sourceContext
        self.queueId = queueId
        self.onTap = onTap
        self.onEditLocalMetadata = onEditLocalMetadata
        self.onDeleteLocalTrack = onDeleteLocalTrack
        self.useFlatListRowStyle = useFlatListRowStyle
        self._localLiked = State(initialValue: isLiked)
    }

    private var isPlayingThis: Bool {
        playerPresence.activeTrackId == track.id
    }

    private var isActuallyDownloaded: Bool {
        track.isDeviceLocal ? false : offlineManager.isDownloaded(trackId: track.id)
    }

    private var isCurrentlyDownloading: Bool {
        track.isDeviceLocal ? false : offlineManager.isDownloading(trackId: track.id)
    }

    private var isUnavailableOffline: Bool {
        sessionManager.isOfflineMode &&
        !track.isDeviceLocal &&
        !isActuallyDownloaded &&
        !track.isLive
    }

    public var body: some View {
        HStack(spacing: 12) {
            // Optional: Track Index Number (fuer Alben / Playlists)
            if showTrackNumber, let idx = index {
                Text(String(idx + 1))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(isPlayingThis ? .white : Color.white.opacity(0.40))
                    .frame(width: 24, alignment: .center)
            }

            // Thumbnail Artwork mit 6px Rundung & Play-State-Overlay
            if showCover {
                artworkView
                    .opacity(isUnavailableOffline ? 0.42 : 1.0)
            }

            // Title & Artist / Album Metadaten
            titleAndArtistView
                .opacity(isUnavailableOffline ? 0.45 : 1.0)

            Spacer(minLength: 6)

            // Right-Side Controls: Ladestatus / offline nicht verfügbar, Heart & Menu (grüner Download-Pfeil nur beim Interpreten)
            HStack(spacing: 4) {
                if isCurrentlyDownloading {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(0.72)
                        .frame(width: 18, height: 18)
                        .padding(.trailing, 2)
                } else if isUnavailableOffline {
                    Image(systemName: "wifi.slash")
                        .font(.system(size: 12))
                        .foregroundColor(Color.white.opacity(0.35))
                        .padding(.trailing, 2)
                }

                // Heart Like Toggle Button (niemals fuer Handy-Musik)
                if !track.isDeviceLocal {
                    Button(action: toggleLikeAction) {
                        Image(systemName: localLiked ? "heart.fill" : "heart")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(localLiked ? Color(hex: "#fc3c44") : Color.white.opacity(0.40))
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityLabel(localLiked ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen")
                }

                if useFlatListRowStyle, !track.duration.isEmpty, track.duration != "0:00" {
                    Text(track.duration)
                        .font(.system(size: 12.5, weight: .regular).monospacedDigit())
                        .foregroundColor(Color.white.opacity(0.48))
                        .padding(.trailing, 4)
                }

                // 3-Dots Action Menu
                actionMenu
                    .accessibilityLabel("Weitere Aktionen für \(track.title)")
            }
        }
        .padding(.horizontal, useFlatListRowStyle ? 4 : 12)
        .padding(.vertical, useFlatListRowStyle ? 6 : 8)
        .frame(minHeight: useFlatListRowStyle ? 60 : 56)
        .background(
            isPlayingThis
                ? Color.white.opacity(0.08)
                : (useFlatListRowStyle ? Color.clear : Color.white.opacity(0.02))
        )
        .clipShape(RoundedRectangle(cornerRadius: useFlatListRowStyle ? 12 : 10, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            handleRowTap()
        }
        .onAppear {
            if FavoritesManager.shared.pendingMutations[track.id] != nil {
                self.localLiked = FavoritesManager.shared.isFavorite(trackId: track.id)
            } else {
                self.localLiked = isLiked || FavoritesManager.shared.isFavorite(trackId: track.id)
            }
        }
        .onChange(of: isLiked) { newVal in
            if FavoritesManager.shared.pendingMutations[track.id] == nil {
                self.localLiked = newVal
            }
        }
        .sheet(isPresented: $showShareSheet) {
            if track.isDeviceLocal, let localFileURL = DeviceAudioManager.shared.localAudioFileURL(for: track.id) {
                ShareSheet(activityItems: [localFileURL])
            } else {
                ShareSheet(activityItems: [
                    "Höre '\(track.title)' von \(track.artist) auf Port Music",
                    serverURL
                ])
            }
        }
        .sheet(isPresented: $showAddToPlaylistSheet) {
            AddToPlaylistSheet(
                track: track,
                serverURL: serverURL,
                excludedPlaylistId: excludedPlaylistId
            )
            .portAddToPlaylistSheetPresentation()
        }
    }

    // MARK: - Artwork with Play State Overlay
    private var artworkView: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(hex: "#1c1c1f"))
                .frame(width: 44, height: 44)

            let resolved = resolveTrackCoverURL(track, serverURL: serverURL)
            PortCachedAsyncImage(url: resolved) { img in
                img
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } placeholder: {
                ZStack {
                    LinearGradient(
                        colors: [Color.white.opacity(0.10), Color.white.opacity(0.04)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: track.isDeviceLocal ? "waveform" : "music.note")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(Color.white.opacity(0.45))
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            // Play State Overlay
            if isPlayingThis {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.black.opacity(0.60))
                        .frame(width: 44, height: 44)

                    if playerPresence.isPlaying {
                        EqualizerBarsView(color: .white)
                    } else {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.white.opacity(0.12), lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.35), radius: 3, y: 1)
    }

    // MARK: - Title & Artist
    private var titleAndArtistView: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(track.title)
                    .font(.system(size: 14, weight: isPlayingThis ? .bold : .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)

                if track.isExplicit {
                    Text("E")
                        .font(.system(size: 8.5, weight: .heavy))
                        .foregroundColor(.black)
                        .padding(.horizontal, 3.5)
                        .padding(.vertical, 1)
                        .background(Color.white.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 2.5))
                }
            }

            HStack(spacing: 4) {
                if track.isDeviceLocal {
                    Image(systemName: "iphone")
                        .font(.system(size: 10.5))
                        .foregroundColor(Color.white.opacity(0.55))
                } else if isActuallyDownloaded {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(Color(hex: "#00d26a"))
                }

                Text(track.artist)
                    .font(.system(size: 12))
                    .foregroundColor(Color(hex: "#a0a0a0"))
                    .lineLimit(1)

                if let album = track.album, !album.isEmpty, album != track.title {
                    Text("•")
                        .font(.system(size: 10))
                        .foregroundColor(Color(hex: "#a0a0a0").opacity(0.6))
                    Text(album)
                        .font(.system(size: 12))
                        .foregroundColor(Color(hex: "#a0a0a0").opacity(0.8))
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: - 3-Dots Action Menu
    private var actionMenu: some View {
        Menu {
            if !track.isDeviceLocal {
                // Offline Download Aktion
                if offlineManager.isDownloaded(trackId: track.id) {
                    Button(role: .destructive, action: {
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.impactOccurred()
                        offlineManager.removeDownload(trackId: track.id)
                    }) {
                        Label("Download entfernen", systemImage: "trash")
                    }
                } else if offlineManager.isDownloading(trackId: track.id) {
                    Button(action: {}) {
                        Label("Wird heruntergeladen...", systemImage: "arrow.down.circle")
                    }
                    .disabled(true)
                } else {
                    Button(action: {
                        let generator = UIImpactFeedbackGenerator(style: .light)
                        generator.impactOccurred()
                        Task {
                            await offlineManager.downloadTrack(
                                track: track,
                                serverURL: serverURL,
                                token: SessionManager.shared.currentToken
                            )
                        }
                    }) {
                        Label("Herunterladen", systemImage: "arrow.down.circle")
                    }
                }

                Divider()
            }

            Button(action: {
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.impactOccurred()
                player.playNext(track: track)
            }) {
                Label("Als nächstes abspielen", systemImage: "text.insert")
            }

            Button(action: {
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.impactOccurred()
                player.addToQueue(track: track)
            }) {
                Label("Zur Warteschlange hinzufügen", systemImage: "text.append")
            }

            if !track.isLive && !track.isDeviceLocal {
                Button(action: {
                    let generator = UIImpactFeedbackGenerator(style: .light)
                    generator.impactOccurred()
                    if let onAddToPlaylist = onAddToPlaylist {
                        onAddToPlaylist()
                    } else {
                        showAddToPlaylistSheet = true
                    }
                }) {
                    Label("Zu Playlist hinzufügen", systemImage: "text.badge.plus")
                }
            }

            if let onRemoveFromPlaylist = onRemoveFromPlaylist {
                Button(role: .destructive, action: {
                    let generator = UIImpactFeedbackGenerator(style: .medium)
                    generator.impactOccurred()
                    onRemoveFromPlaylist()
                }) {
                    Label("Aus Playlist entfernen", systemImage: "minus.circle")
                }
            }

            if !track.isDeviceLocal {
                let resolvedArtists = track.resolvedArtists
                if !resolvedArtists.isEmpty && !track.isLive {
                    if resolvedArtists.count == 1, let singleArtist = resolvedArtists.first {
                        Button(action: {
                            navigateToArtist(singleArtist)
                        }) {
                            Label("Zu Künstler: \(singleArtist)", systemImage: "person.fill")
                        }
                    } else {
                        Menu {
                            ForEach(resolvedArtists, id: \.self) { artistName in
                                Button(action: {
                                    navigateToArtist(artistName)
                                }) {
                                    Label(artistName, systemImage: "person.fill")
                                }
                            }
                        } label: {
                            Label("Zu Künstler", systemImage: "person.2.fill")
                        }
                    }
                }

                if let onSelectAlbum = onSelectAlbum, let album = track.album, !album.isEmpty {
                    Button(action: {
                        onSelectAlbum(album)
                    }) {
                        Label("Zu Album: \(album)", systemImage: "opticaldisc")
                    }
                }
            }

            if track.isDeviceLocal, let onEditLocalMetadata {
                Divider()
                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onEditLocalMetadata(track)
                }) {
                    Label("Metadaten bearbeiten", systemImage: "pencil")
                }
            }

            Divider()

            Button(action: {
                showShareSheet = true
            }) {
                Label(track.isDeviceLocal ? "Audiodatei teilen" : "Teilen", systemImage: "square.and.arrow.up")
            }

            if track.isDeviceLocal, let onDeleteLocalTrack {
                Divider()
                Button(role: .destructive, action: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onDeleteLocalTrack(track)
                }) {
                    Label("Vom Gerät löschen", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Color.white.opacity(0.50))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
    }

    // MARK: - Actions
    private func navigateToArtist(_ artistName: String) {
        let trimmed = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "unbekannter interpret" else { return }
        if let onSelectArtist = onSelectArtist {
            onSelectArtist(trimmed)
        } else {
            NotificationCenter.default.post(
                name: .portMusicNavigateToArtist,
                object: nil,
                userInfo: ["name": trimmed]
            )
        }
    }

    private func handleRowTap() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()

        if let customTap = onTap {
            customTap()
            return
        }

        if isPlayingThis {
            player.togglePlayPause()
        } else {
            let queue = !contextQueue.isEmpty ? contextQueue : [track]
            player.play(
                track: track,
                from: queue,
                serverURL: serverURL,
                sourceContext: sourceContext,
                queueId: queueId
            )
        }
    }

    private func toggleLikeAction() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        localLiked.toggle()
        let desired = localLiked
        FavoritesManager.shared.enqueueMutation(track: track, isFavorite: desired)
        onToggleLike?()

        let token = SessionManager.shared.currentToken
        Task {
            _ = await MusicService.shared.toggleFavorite(
                track: track,
                desiredState: desired,
                serverURL: serverURL,
                token: token
            )
        }
    }
}

// MARK: - UIKit UIActivityViewController Wrapper for Sharing
public struct ShareSheet: UIViewControllerRepresentable {
    public let activityItems: [Any]
    public let applicationActivities: [UIActivity]? = nil

    public init(activityItems: [Any]) {
        self.activityItems = activityItems
    }

    public func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: activityItems,
            applicationActivities: applicationActivities
        )
        return controller
    }

    public func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
