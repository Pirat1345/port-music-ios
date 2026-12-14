import SwiftUI

public struct HomeView: View {
    public let serverURL: String
    public let user: UserProfile

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.portIsDesktopSidebarMode) private var isDesktopSidebarMode
    @Environment(\.portExtraTopInset) private var extraTopInset
    @Environment(\.portBottomBarReserveHeight) private var bottomReserveHeight

    @ObservedObject private var playerPresence = AudioPlayerPresence.shared
    @ObservedObject private var offlineManager = OfflineDownloadManager.shared
    @ObservedObject private var sessionManager = SessionManager.shared

    private var player: AudioPlayerManager { AudioPlayerManager.shared }

    private struct HomeSnapshotPayload: Codable {
        let discovery: DiscoveryHomeResponse
        let favorites: [Track]
        let playlists: [DiscoveryPlaylist]
        let recommendedTracks: [Track]
        let spotlightArtist: String?
        let spotlightTracks: [Track]
        let radarTracks: [Track]
        let artistSets: [HomeArtistSet]?
    }
    private static let snapshotIOQueue = DispatchQueue(label: "com.portmusic.home.snapshot", qos: .userInitiated)

    private var isPhoneLandscape: Bool {
        UIDevice.current.userInterfaceIdiom != .pad && verticalSizeClass == .compact
    }

    @State private var discovery: DiscoveryHomeResponse? = nil
    @State private var cachedShelves: DeduplicatedResult? = nil
    @State private var smartMixes: [SmartPlaylistItem] = []
    @State private var isRefreshingMixes: Bool = false
    @State private var userFavorites: [Track] = []
    @State private var userPlaylists: [DiscoveryPlaylist] = []
    @State private var recommendedTracks: [Track] = []
    @State private var topArtistSpotlight: (name: String, tracks: [Track])? = nil
    @State private var artistSets: [HomeArtistSet] = []
    @State private var radarTracks: [Track] = []

    @State private var isLoading: Bool = true
    @State private var isLoadHomeRunning: Bool = false
    @State private var errorMessage: String? = nil
    @State private var showSettingsSheet: Bool = false

    private var activeProfileUser: UserProfile {
        sessionManager.currentUser ?? user
    }

    public init(serverURL: String, user: UserProfile) {
        self.serverURL = serverURL
        self.user = user
    }

    // Exakt identisch zur Web-Funktion getGreeting() in Index.tsx
    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Guten Morgen"
        case 12..<18: return "Guten Tag"
        case 18..<23: return "Guten Abend"
        default: return "Gute Nacht"
        }
    }

    private var timeContextSubtitle: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Dein Sound für den Morgen · Favoriten und Empfehlungen"
        case 12..<18: return "Dein Mix für den Tag · Favoriten, Neuheiten und Trends"
        case 18..<23: return "Dein Abend-Mix · Passend zu deinem Geschmack"
        default: return "Spätabend-Vibes · Favoriten und Entdeckungen"
        }
    }

    public var body: some View {
        let scrollHeaderWithContent = isPhoneLandscape || isDesktopSidebarMode

        ZStack {
            // Reines Schwarz (#000000) wie auf der Webseite
            Color.black
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: isPhoneLandscape ? 20 : 32) {
                    if scrollHeaderWithContent {
                        topGreetingHeader(scrolling: true)
                    }

                    mainContentBody

                    // Ausreichend Abstand am unteren Rand fuer MiniPlayer & TabBar
                    Spacer(minLength: bottomReserveHeight)
                }
                .padding(.top, scrollHeaderWithContent ? 4 : 8)
            }
            .refreshable {
                await loadHomeData(forceRefresh: true)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if !scrollHeaderWithContent {
                    topGreetingHeader(scrolling: false)
                }
            }
            .ignoresSafeArea(edges: .bottom)
        }
        .task {
            if discovery == nil {
                await loadCachedSnapshotIfAvailable()
            }
            guard sessionManager.allowsOnlineRequests else {
                isLoading = false
                return
            }
            if discovery == nil || !isLoadHomeRunning {
                if discovery == nil {
                    await loadHomeData()
                } else {
                    await loadHomeData(forceRefresh: false)
                }
            } else {
                let token = SessionManager.shared.currentToken
                let historyRes = await MusicService.shared.fetchStatsAndHistory(serverURL: serverURL, token: token)
                if !historyRes.isEmpty {
                    player.mergeServerHistory(historyRes)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            Task {
                guard sessionManager.allowsOnlineRequests else { return }
                if sessionManager.isOfflineMode {
                    _ = await sessionManager.retryConnection()
                }
                guard sessionManager.allowsOnlineRequests else { return }
                let token = SessionManager.shared.currentToken
                await FavoritesManager.shared.syncPendingWithServer(serverURL: serverURL, token: token)
                let historyRes = await MusicService.shared.fetchStatsAndHistory(serverURL: serverURL, token: token)
                if !historyRes.isEmpty {
                    player.mergeServerHistory(historyRes)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .portMusicDidReconnect)) { _ in
            Task {
                guard sessionManager.allowsOnlineRequests else { return }
                await loadHomeData()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .portMusicOpenOnboarding)) { _ in
            showSettingsSheet = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .portMusicSmartMixesUpdated)) { _ in
            Task {
                await reloadSmartMixesOnly()
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsMainView(user: activeProfileUser, serverURL: serverURL) {
                SessionManager.shared.logout()
            }
        }
    }

    @ViewBuilder
    private var mainContentBody: some View {
        if !sessionManager.allowsOnlineRequests || (sessionManager.isOfflineMode && discovery == nil) {
            offlineHomeSection(tracks: offlineManager.allDownloadedTracks())
        } else if isLoading && discovery == nil {
            VStack(spacing: 28) {
                PortShelfSkeletonView()
                PortShelfSkeletonView()
                PortShelfSkeletonView()
            }
            .padding(.top, 8)
        } else if errorMessage != nil, discovery == nil {
            offlineHomeSection(tracks: offlineManager.allDownloadedTracks())
        } else if let data = discovery, let deduplicated = cachedShelves {
            discoveryShelvesContent(deduplicated: deduplicated, rawData: data)
        }
    }

    @ViewBuilder
    private func discoveryShelvesContent(deduplicated: DeduplicatedResult, rawData: DiscoveryHomeResponse) -> some View {
        // Offline-/Server-Statusleiste falls Startseite aus lokalem Snapshot gezeigt wird
        if sessionManager.isServerUnreachable && !sessionManager.isLocalFallbackModeActive {
            homeServerStatusBanner
        }

        // 0. Schnellzugriff (Lieblingssongs + Eigene Playlists)
        if !userFavorites.isEmpty || !userPlaylists.isEmpty {
            quickAccessGridSection
        }

        // 1. Top-Picks für dich (3:4 Poster-Karten, 204x282)
        if !deduplicated.topPicks.isEmpty {
            shelfTopPicks(picks: deduplicated.topPicks, allDiscovery: rawData)
        }

        // 2. Zuletzt gehört (Chronologischer Verlauf)
        if !deduplicated.recentTracks.isEmpty {
            shelfRecentlyPlayed(tracks: deduplicated.recentTracks, allDiscovery: rawData)
        }

        // 2a. Personalisierte Kernl-Mixes (Daily Mix 1-4, Discover Mix, On Repeat, Start-Mix)
        if !smartMixes.isEmpty {
            shelfSmartMixes(mixes: smartMixes)
        }

        // 2b. Dynamische personalisierte Mixe vom Backend (Genre-Mixe, Co-Occurrence, Wiederentdecken)
        ForEach(deduplicated.personalShelves) { shelf in
            if !shelf.tracks.isEmpty {
                shelfPersonalShelf(shelf: shelf, allDiscovery: rawData)
            }
        }

        // 3. Mehr von <Top-Künstler> (Artist Deep Cuts Spotlight wie im Web)
        if let spotlight = topArtistSpotlight, !deduplicated.deepCuts.isEmpty {
            shelfDeepCuts(artistName: spotlight.name, tracks: deduplicated.deepCuts, allDiscovery: rawData)
        }

        // 3a. Künstler-Sets (Profilbild + Name + direkte Song-Sets mehrerer Lieblingskünstler)
        if !artistSets.isEmpty {
            shelfArtistSets(sets: artistSets, allDiscovery: rawData)
        }

        // 4. Frisch erschienen (Release Radar aus Top-Künstlern & Neuheiten)
        if !deduplicated.releaseRadar.isEmpty {
            shelfReleaseRadar(tracks: deduplicated.releaseRadar, allDiscovery: rawData)
        }

        // 5. Für dich empfohlen (Personalisierte Empfehlungen)
        if !deduplicated.forYou.isEmpty {
            shelfForYou(tracks: deduplicated.forYou, allDiscovery: rawData)
        }

        // 6. Trending überall
        if !deduplicated.trending.isEmpty {
            shelfTrending(tracks: deduplicated.trending, allDiscovery: rawData)
        }

        // 7. Neue Alben & EPs
        if !deduplicated.topAlbums.isEmpty {
            shelfAlbums(albums: deduplicated.topAlbums, allDiscovery: rawData)
        }

        // 8. Frische Song-Drops
        if !deduplicated.newMusicDrops.isEmpty {
            shelfSongDrops(drops: deduplicated.newMusicDrops, allDiscovery: rawData)
        }

        // 9. Top Hits heute (mit Rang-Badges)
        if !deduplicated.topHits.isEmpty {
            shelfTopHits(tracks: deduplicated.topHits, allDiscovery: rawData)
        }

        // 10. Top 100: Global (mit Rang-Badges)
        if !deduplicated.top100.isEmpty {
            shelfTop100Global(tracks: deduplicated.top100, allDiscovery: rawData)
        }

        // 11. Top-Playlists
        if !deduplicated.topPlaylists.isEmpty {
            shelfTopPlaylists(playlists: deduplicated.topPlaylists, allDiscovery: rawData)
        }

        // 12. Stimmungen & Genres (aus Discovery moodsAndGenres)
        if !deduplicated.moodsAndGenres.isEmpty {
            shelfMoodsAndGenres(genres: deduplicated.moodsAndGenres)
        }

        // 13. Deine Playlists (Persönliche Playlists aus der Bibliothek)
        if !userPlaylists.isEmpty {
            shelfUserPlaylists(playlists: userPlaylists)
        }

        // 14. Angesagte Künstler (Runde Avatare)
        if !deduplicated.trendingArtists.isEmpty {
            shelfTrendingArtists(artists: deduplicated.trendingArtists)
        }
    }

    // MARK: - Header (Sticky Top-Bar im Hochformat, sauber mitscrollend im Landscape & Desktop)
    private func topGreetingHeader(scrolling: Bool) -> some View {
        let compactHeader = isPhoneLandscape

        return HStack(alignment: .center, spacing: 12) {
            Text(greeting)
                .font(.system(size: compactHeader ? 24 : 32, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.82)

            Spacer()

            if !isDesktopSidebarMode {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showSettingsSheet = true
                } label: {
                    PortUserAvatarView(
                        rawAvatar: activeProfileUser.avatar,
                        username: activeProfileUser.username,
                        serverURL: serverURL,
                        size: compactHeader ? 32 : 36
                    )
                    .clipShape(Circle())
                    .frame(width: compactHeader ? 38 : 44, height: compactHeader ? 38 : 44)
                    .contentShape(Circle())
                    .portLiquidGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Benutzerprofil")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, (scrolling ? 6 : 10) + extraTopInset)
        .padding(.bottom, compactHeader ? 4 : 12)
        .background(
            Group {
                if !scrolling {
                    LinearGradient(
                        stops: [
                            .init(color: Color.black, location: 0.0),
                            .init(color: Color.black.opacity(0.92), location: 0.78),
                            .init(color: Color.black.opacity(0.0), location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(edges: .top)
                }
            }
        )
    }

    // MARK: - Offline Fallback Section
    private func offlineHomeSection(tracks: [Track]) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(PortColors.accentOrange)

                VStack(alignment: .leading, spacing: 2) {
                    Text(offlineBannerTitle)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.white)
                    Text("\(offlineBannerSubtitle) · \(tracks.count) gespeicherte Titel bereit")
                        .font(.system(size: 12))
                        .foregroundColor(Color.white.opacity(0.60))
                }

                Spacer()

                if sessionManager.isManualOfflineMode {
                    Button("Online gehen") {
                        sessionManager.setManualOfflineMode(false)
                    }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white)
                    .clipShape(Capsule())
                } else if sessionManager.networkInterface == .cellular && sessionManager.cellularStreamingMode == .offlineOnly {
                    Button("Sparmodus") {
                        sessionManager.setCellularStreamingMode(.dataSaver)
                    }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Capsule())
                } else {
                    Button("Verbinden") {
                        Task {
                            _ = await SessionManager.shared.retryConnection()
                            await loadHomeData()
                        }
                    }
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.12))
                    .clipShape(Capsule())
                }
            }
            .padding(14)
            .background(Color.white.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 20)

            let offlinePlaylists = offlineManager.allDownloadedPlaylists()
            if !offlinePlaylists.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    PortShelfHeader(
                        iconName: "music.note.list",
                        iconColor: .white,
                        title: "Heruntergeladene Playlists",
                        seeAllTitle: nil,
                        seeAllRoute: nil
                    )
                    .padding(.horizontal, 20)

                    PortShelfContainer {
                        ForEach(offlinePlaylists) { pl in
                            let sub = pl.nbTracks.map { "\($0) Songs · Offline" } ?? "Offline gespeichert"
                            NavigationLink(value: AppRoute.playlist(id: pl.id, title: pl.title, coverUrl: pl.cover)) {
                                VStack(alignment: .leading, spacing: 8) {
                                    PlaylistArtworkView(
                                        coverUrl: pl.cover,
                                        trackCovers: pl.trackCovers,
                                        cornerRadius: 14,
                                        iconSize: 32,
                                        serverURL: serverURL
                                    )
                                    .frame(width: 145, height: 145)
                                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.10), lineWidth: 1))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pl.title)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        Text(sub)
                                            .font(.system(size: 11.5))
                                            .foregroundColor(Color.white.opacity(0.55))
                                            .lineLimit(1)
                                    }
                                    .frame(width: 145, alignment: .leading)
                                }
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }
                }
            }

            if tracks.isEmpty && offlinePlaylists.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 36))
                        .foregroundColor(Color.white.opacity(0.30))
                    Text("Noch keine Songs heruntergeladen")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                    Text("Speichere Songs im WLAN über das Drei-Punkte-Menü, um sie ohne Internet zu hören.")
                        .font(.system(size: 12.5))
                        .foregroundColor(Color.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
            } else {
                PortShelfHeader(
                    iconName: "arrow.down.circle.fill",
                    iconColor: Color(hex: "#00d26a"),
                    title: "Heruntergeladene Musik",
                    seeAllTitle: "Alle anzeigen",
                    seeAllRoute: .libraryCategory(category: "downloaded")
                )
                .padding(.horizontal, 20)

                LazyVStack(spacing: 4) {
                    ForEach(Array(tracks.prefix(30).enumerated()), id: \.element.id) { index, track in
                        TrackRowView(
                            track: track,
                            index: index,
                            contextQueue: tracks,
                            serverURL: serverURL,
                            isLiked: FavoritesManager.shared.isFavorite(trackId: track.id),
                            isDownloaded: true,
                            showCover: true,
                            showTrackNumber: false
                        )
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Shelf 0: Schnellzugriff (2 Spalten Hochformat, 3 Spalten Landscape, 4 Spalten iPad Desktop)
    private var quickAccessColumns: [GridItem] {
        let count = isDesktopSidebarMode ? 4 : (isPhoneLandscape ? 3 : 2)
        return Array(repeating: GridItem(.flexible(), spacing: 10), count: count)
    }

    private var quickAccessGridSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Schnellzugriff")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(.white)
                .padding(.horizontal, 20)

            LazyVGrid(
                columns: quickAccessColumns,
                spacing: 10
            ) {
                if !userFavorites.isEmpty {
                    NavigationLink(value: AppRoute.likedSongs) {
                        HStack(spacing: 10) {
                            ZStack {
                                LinearGradient(
                                    colors: [Color(hex: "#6366f1"), Color(hex: "#a855f7")],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundColor(.white)
                            }
                            .frame(width: 50, height: 50)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Lieblingssongs")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text("\(userFavorites.count) Titel")
                                    .font(.system(size: 11))
                                    .foregroundColor(Color.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                        }
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color.white.opacity(0.08), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                let maxPlaylists = userFavorites.isEmpty ? 6 : 5
                ForEach(userPlaylists.prefix(maxPlaylists)) { pl in
                    NavigationLink(value: AppRoute.playlist(id: pl.id, title: pl.title, coverUrl: pl.cover)) {
                        HStack(spacing: 10) {
                            PlaylistArtworkView(
                                coverUrl: pl.cover,
                                trackCovers: pl.trackCovers,
                                cornerRadius: 0,
                                iconSize: 18,
                                serverURL: serverURL
                            )
                            .frame(width: 50, height: 50)
                            .clipped()

                            VStack(alignment: .leading, spacing: 2) {
                                Text(pl.title)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                if let nb = pl.nbTracks {
                                    Text("\(nb) Songs")
                                        .font(.system(size: 11))
                                        .foregroundColor(Color.white.opacity(0.55))
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                        }
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(Color.white.opacity(0.08), lineWidth: 0.8)
                        )
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            .padding(.horizontal, 20)
        }
    }

    // MARK: - Shelf 1: Top-Picks für dich (3:4 Poster-Karten)
    private func shelfTopPicks(picks: [DiscoveryPosterPick], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "sparkles",
                iconColor: .white,
                title: "Top-Picks für dich",
                subtitle: timeContextSubtitle
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(picks) { pick in
                    let isCurrentPlaying = playerPresence.isPlaying && playerPresence.activeTrackId == pick.id
                    PortPosterCard(
                        title: pick.title,
                        subtitle: pick.subtitle,
                        coverUrl: pick.cover,
                        serverURL: serverURL,
                        isPlaying: isCurrentPlaying,
                        trackId: pick.id
                    ) {
                        playTrackWithFullQueue(
                            pick.toTrack(),
                            discovery: allDiscovery,
                            sourceContext: "home_top_picks"
                        )
                    }
                }
            }
        }
    }

    // MARK: - Shelf 2: Zuletzt gehört (Recently Played)
    private func shelfRecentlyPlayed(tracks: [Track], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "clock",
                iconColor: .white,
                title: "Zuletzt gehört",
                seeAllTitle: "Alle anzeigen",
                seeAllRoute: .libraryCategory(category: "history")
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(tracks.prefix(16)) { track in
                    let isCurrentPlaying = playerPresence.isPlaying && playerPresence.activeTrackId == track.id
                    PortTrackCard(
                        title: track.title,
                        subtitle: track.artist,
                        coverUrl: track.coverUrl,
                        serverURL: serverURL,
                        isPlaying: isCurrentPlaying,
                        trackId: track.id
                    ) {
                        playTrackWithFullQueue(
                            track,
                            discovery: allDiscovery,
                            sourceContext: "home_recent"
                        )
                    }
                }
            }
        }
    }

    // MARK: - Shelf 2b: Backend Personalisierte Regale (Genre, Co-Occurrence, Wiederentdecken)
    private func personalShelfIcon(for kind: String) -> String {
        switch kind {
        case "genre":
            return "sparkles"
        case "cooccurrence":
            return "waveform.path.badge.plus"
        case "rediscover":
            return "arrow.counterclockwise"
        case "recent_favorites":
            return "heart.circle.fill"
        default:
            return "music.note"
        }
    }

    private func personalShelfFallbackTitle(for shelf: DeduplicatedPersonalShelf) -> String {
        let normKind = shelf.kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normTitle = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if normKind == "genre" {
            let g = (shelf.genre?.isEmpty == false ? shelf.genre! : shelf.title)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !g.isEmpty {
                return "Dein \(g)-Mix"
            }
            return "Dein Genre-Mix"
        }
        if normKind == "cooccurrence" || normTitle == "similar_favorites" {
            return "Ähnlich wie deine Favoriten"
        }
        if normKind == "rediscover" || normTitle == "rediscover" {
            return "Wiederentdecken"
        }
        if normKind == "recent_favorites" || normTitle == "recent_favorites_30d" {
            return "Zuletzt oft gehört"
        }

        let cleanTitle = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            return cleanTitle
        }
        return "Für dich zusammengestellt"
    }

    private func personalShelfSubtitle(for shelf: DeduplicatedPersonalShelf) -> String? {
        let cleanSub = shelf.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSub.isEmpty {
            return cleanSub
        }
        let normKind = shelf.kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normTitle = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if normKind == "genre" {
            return "Personalisiert aus deinem Hörverlauf"
        }
        if normKind == "cooccurrence" || normTitle == "similar_favorites" {
            return "Entdeckungen passend zu Künstlern, die du oft gemeinsam hörst"
        }
        if normKind == "rediscover" || normTitle == "rediscover" {
            return "Lange nicht gehört – Songs aus deinen früheren Favoriten"
        }
        if normKind == "recent_favorites" || normTitle == "recent_favorites_30d" {
            return "Deine meistgehörten Titel der letzten 30 Tage"
        }
        return nil
    }

    private func personalShelfSourceContext(for kind: String) -> String {
        switch kind {
        case "genre": return "home_personal_genre"
        case "cooccurrence": return "home_personal_cooccurrence"
        case "rediscover": return "home_personal_rediscover"
        case "recent_favorites": return "home_personal_favorites"
        default: return "home_personal"
        }
    }

    private func shelfSmartMixes(mixes: [SmartPlaylistItem]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                PortShelfHeader(
                    iconName: "sparkles",
                    iconColor: .white,
                    title: "Daily Mixes & Für Dich",
                    subtitle: "Dein Start-Mix, Daily Mixes, Discover & On Repeat"
                )
                Spacer()
                Button(action: {
                    Task { await refreshAllSmartMixes() }
                }) {
                    HStack(spacing: 5) {
                        if isRefreshingMixes {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .scaleEffect(0.68)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        Text(isRefreshingMixes ? "Mischt..." : "Neu mischen")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.white.opacity(0.85))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                }
                .disabled(isRefreshingMixes)
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(mixes) { mix in
                    let sub = (mix.artistsSubtitle?.isEmpty == false ? mix.artistsSubtitle : nil) ?? mix.description
                    NavigationLink(value: AppRoute.playlist(id: mix.id, title: mix.name, coverUrl: mix.cover)) {
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack(alignment: .topLeading) {
                                PlaylistArtworkView(
                                    coverUrl: mix.cover,
                                    trackCovers: mix.covers,
                                    cornerRadius: 14,
                                    iconSize: 32,
                                    serverURL: serverURL
                                )
                                .frame(width: 152, height: 152)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14)
                                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                                )

                                if !mix.badge.isEmpty {
                                    Text(mix.badge.uppercased())
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.black.opacity(0.62))
                                        .clipShape(Capsule())
                                        .padding(8)
                                }
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(mix.name)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(sub)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(Color.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            .frame(width: 152, alignment: .leading)
                        }
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
        }
    }

    private func reloadSmartMixesOnly() async {
        guard sessionManager.allowsOnlineRequests else { return }
        let token = SessionManager.shared.currentToken
        if let res = await MusicService.shared.fetchSmartPlaylists(serverURL: serverURL, token: token),
           let mixes = res.playlists {
            await MainActor.run {
                self.smartMixes = mixes
            }
        }
    }

    private func refreshAllSmartMixes() async {
        guard !isRefreshingMixes, sessionManager.allowsOnlineRequests else { return }
        await MainActor.run { isRefreshingMixes = true }
        let token = SessionManager.shared.currentToken
        let refreshed = await MusicService.shared.refreshSmartPlaylists(id: "all", serverURL: serverURL, token: token)
        await MainActor.run {
            if let refreshed {
                self.smartMixes = refreshed
            }
            self.isRefreshingMixes = false
        }
    }

    private func shelfPersonalShelf(shelf: DeduplicatedPersonalShelf, allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: personalShelfIcon(for: shelf.kind),
                iconColor: .white,
                title: personalShelfFallbackTitle(for: shelf),
                subtitle: personalShelfSubtitle(for: shelf)
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(shelf.tracks.prefix(16)) { track in
                    let isCurrentPlaying = playerPresence.isPlaying && playerPresence.activeTrackId == track.id
                    PortTrackCard(
                        title: track.title,
                        subtitle: track.artist,
                        coverUrl: track.coverUrl,
                        serverURL: serverURL,
                        isPlaying: isCurrentPlaying,
                        trackId: track.id
                    ) {
                        playTrackWithFullQueue(
                            track,
                            discovery: allDiscovery,
                            sourceContext: personalShelfSourceContext(for: shelf.kind)
                        )
                    }
                }
            }
        }
    }

    // MARK: - Shelf 3: Mehr von Top-Künstler (Deep Cuts Spotlight)
    private func shelfDeepCuts(artistName: String, tracks: [Track], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "opticaldisc",
                iconColor: .white,
                title: artistName,
                subtitle: "Weitere Titel und Highlights",
                eyebrow: "Mehr von",
                accentTitleFont: true,
                seeAllTitle: "Alle anzeigen",
                seeAllRoute: .artist(name: artistName, coverUrl: nil)
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(tracks.prefix(14)) { track in
                    let isCurrentPlaying = playerPresence.isPlaying && playerPresence.activeTrackId == track.id
                    PortTrackCard(
                        title: track.title,
                        subtitle: track.artist,
                        coverUrl: track.coverUrl,
                        serverURL: serverURL,
                        isPlaying: isCurrentPlaying,
                        trackId: track.id
                    ) {
                        playTrackWithFullQueue(
                            track,
                            discovery: allDiscovery,
                            sourceContext: "home_deep_cuts"
                        )
                    }
                }
            }
        }
    }

    // MARK: - Shelf 3a: Künstler-Sets (Profilbild + Name + 4 Titel pro Künstler)
    private func shelfArtistSets(sets: [HomeArtistSet], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "person.2.wave.2.fill",
                iconColor: .white,
                title: "Künstler-Sets für dich",
                subtitle: "Profil, Topsongs & Direktstart"
            )
            .padding(.horizontal, 20)

            PortArtistSetShelfView(
                sets: sets,
                serverURL: serverURL,
                activeTrackId: playerPresence.activeTrackId,
                isPlaying: playerPresence.isPlaying
            ) { selectedTrack, artistSet in
                var queueTracks = [selectedTrack] + artistSet.tracks.filter { $0.id != selectedTrack.id }
                let discoveryMix = makeDiscoveryQueue(targetTrack: selectedTrack, discovery: allDiscovery)
                let existingIds = Set(queueTracks.map(\.id))
                queueTracks.append(contentsOf: discoveryMix.filter { !existingIds.contains($0.id) })
                player.play(
                    track: selectedTrack,
                    from: Array(queueTracks.prefix(40)),
                    serverURL: serverURL,
                    sourceContext: "home_artist_set",
                    queueId: nil
                )
                player.seedRecommendationsAfterCurrentTrack(selectedTrack, serverURL: serverURL)
            }
        }
    }

    private var homeServerStatusBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.icloud.fill")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(Color(hex: "#ff9f0a"))

            VStack(alignment: .leading, spacing: 2) {
                Text("Server nicht erreichbar")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.white)
                Text("Zwischengespeicherte Startseite · Verbindung wird im Hintergrund geprüft")
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.white.opacity(0.65))
                    .lineLimit(2)
            }

            Spacer(minLength: 6)

            Button("Server") {
                sessionManager.openServerSwitcherFromUnreachablePrompt()
            }
            .font(.system(size: 11.5, weight: .bold))
            .foregroundColor(.black)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white)
            .clipShape(Capsule())

            Button("Lokal") {
                sessionManager.dismissUnreachablePromptForLocalMusic()
            }
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.14))
            .clipShape(Capsule())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
        )
        .padding(.horizontal, 20)
    }

    // MARK: - Shelf 4: Frisch erschienen (Release Radar)
    private func shelfReleaseRadar(tracks: [Track], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "bolt.fill",
                iconColor: .white,
                title: "Frisch erschienen",
                subtitle: "Neue Veröffentlichungen deiner Favoriten & Entdeckungen"
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(tracks.prefix(16)) { track in
                    let isCurrentPlaying = playerPresence.isPlaying && playerPresence.activeTrackId == track.id
                    PortTrackCard(
                        title: track.title,
                        subtitle: track.artist,
                        coverUrl: track.coverUrl,
                        serverURL: serverURL,
                        isPlaying: isCurrentPlaying,
                        trackId: track.id
                    ) {
                        playTrackWithFullQueue(
                            track,
                            discovery: allDiscovery,
                            sourceContext: "home_release_radar"
                        )
                    }
                }
            }
        }
    }

    // MARK: - Shelf 5: Für dich empfohlen (Kompaktes Cover-links-Layout)
    private func shelfForYou(tracks: [Track], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "flame.fill",
                iconColor: .white,
                title: "Für dich empfohlen",
                subtitle: "Basierend auf deinem Hörverlauf"
            )
            .padding(.horizontal, 20)

            PortCompactTrackColumnsView(
                tracks: Array(tracks.prefix(16)),
                serverURL: serverURL,
                activeTrackId: playerPresence.activeTrackId,
                isPlaying: playerPresence.isPlaying,
                rowsPerColumn: 4,
                showRankNumbers: false
            ) { track in
                playTrackWithFullQueue(
                    track,
                    discovery: allDiscovery,
                    sourceContext: "home_for_you"
                )
            }
        }
    }

    // MARK: - Shelf 6: Trending überall
    private func shelfTrending(tracks: [Track], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "chart.line.uptrend.xyaxis",
                iconColor: .white,
                title: "Trending überall",
                subtitle: "Aktuell weltweit angesagte Titel"
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(tracks.prefix(16)) { track in
                    let isCurrentPlaying = playerPresence.isPlaying && playerPresence.activeTrackId == track.id
                    PortTrackCard(
                        title: track.title,
                        subtitle: track.artist,
                        coverUrl: track.coverUrl,
                        serverURL: serverURL,
                        isPlaying: isCurrentPlaying,
                        trackId: track.id
                    ) {
                        playTrackWithFullQueue(
                            track,
                            discovery: allDiscovery,
                            sourceContext: "home_trending"
                        )
                    }
                }
            }
        }
    }

    // MARK: - Shelf 7: Neue Alben & EPs
    private func shelfAlbums(albums: [DiscoveryAlbum], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "square.stack.fill",
                iconColor: .white,
                title: "Neue Alben & EPs",
                subtitle: "Brandneue Alben & Veröffentlichungen der Woche"
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(albums.prefix(24)) { album in
                    NavigationLink(value: AppRoute.album(
                        id: album.id,
                        title: album.title,
                        artist: album.artist,
                        coverUrl: album.cover
                    )) {
                        PortAlbumCard(
                            title: album.title,
                            subtitle: album.artist,
                            coverUrl: album.cover,
                            serverURL: serverURL,
                            onTap: nil,
                            onPlay: {
                                Task {
                                    if let detail = await MusicService.shared.fetchAlbum(id: album.id, serverURL: serverURL, token: SessionManager.shared.currentToken) {
                                        let trks = detail.tracks.map {
                                            $0.toTrack(fallbackCover: detail.cover ?? album.cover, fallbackAlbum: detail.title)
                                        }
                                        if let first = trks.first {
                                            await MainActor.run {
                                                player.play(
                                                    track: first,
                                                    from: trks,
                                                    serverURL: serverURL,
                                                    sourceContext: "album",
                                                    queueId: "album:\(album.id)"
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        )
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
        }
    }

    // MARK: - Shelf 8: Frische Song-Drops
    private func shelfSongDrops(drops: [DiscoveryAlbum], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "sparkles",
                iconColor: .white,
                title: "Frische Song-Drops",
                subtitle: "Tagesaktuelle Hits & Drops, handverlesen"
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(drops.prefix(24)) { drop in
                    NavigationLink(value: AppRoute.album(
                        id: drop.id,
                        title: drop.title,
                        artist: drop.artist,
                        coverUrl: drop.cover
                    )) {
                        PortTrackCard(
                            title: drop.title,
                            subtitle: drop.artist,
                            coverUrl: drop.cover,
                            serverURL: serverURL,
                            onTap: nil,
                            onPlay: {
                                // Song-Drops liefern Album-/Single-IDs — zuerst über fetchAlbum den echten Song auflösen
                                Task {
                                    let token = SessionManager.shared.currentToken
                                    if let detail = await MusicService.shared.fetchAlbum(id: drop.id, serverURL: serverURL, token: token),
                                       !detail.tracks.isEmpty {
                                        let albumTracks = detail.tracks.map {
                                            $0.toTrack(fallbackCover: detail.cover ?? drop.cover, fallbackAlbum: detail.title)
                                        }
                                        if let first = albumTracks.first {
                                            await MainActor.run {
                                                player.play(
                                                    track: first,
                                                    from: albumTracks,
                                                    serverURL: serverURL,
                                                    sourceContext: "album",
                                                    queueId: "album:\(drop.id)"
                                                )
                                            }
                                            return
                                        }
                                    }
                                    let safeFallback = Track(
                                        id: "search:\(drop.title) \(drop.artist)",
                                        title: drop.title,
                                        artist: drop.artist,
                                        album: drop.title,
                                        coverUrl: drop.cover
                                    )
                                    await MainActor.run {
                                        playTrackWithFullQueue(
                                            safeFallback,
                                            discovery: allDiscovery,
                                            sourceContext: "home_new_drops"
                                        )
                                    }
                                }
                            }
                        )
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
        }
    }

    // MARK: - Shelf 9: Top Hits heute (Kompaktes Rank-Spaltenlayout)
    private func shelfTopHits(tracks: [DiscoveryChartTrack], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "chart.line.uptrend.xyaxis",
                iconColor: .white,
                title: "Top Hits heute",
                subtitle: "Die meistgespielten Titel"
            )
            .padding(.horizontal, 20)

            PortCompactTrackColumnsView(
                tracks: Array(tracks.prefix(16).map { $0.toTrack() }),
                serverURL: serverURL,
                activeTrackId: playerPresence.activeTrackId,
                isPlaying: playerPresence.isPlaying,
                rowsPerColumn: 4,
                showRankNumbers: true
            ) { track in
                playTrackWithFullQueue(
                    track,
                    discovery: allDiscovery,
                    sourceContext: "home_top_hits"
                )
            }
        }
    }

    // MARK: - Shelf 10: Top 100: Global
    private func shelfTop100Global(tracks: [DiscoveryChartTrack], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "bolt.fill",
                iconColor: .white,
                title: "Top 100: Global",
                subtitle: "Live-Chart — täglich aktualisiert"
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(Array(tracks.prefix(25).enumerated()), id: \.element.id) { index, item in
                    let track = item.toTrack()
                    let isCurrentPlaying = playerPresence.isPlaying && playerPresence.activeTrackId == track.id
                    let rankNum = item.rank ?? (index + 1)
                    PortAlbumCard(
                        title: track.title,
                        subtitle: track.artist,
                        coverUrl: track.coverUrl,
                        serverURL: serverURL,
                        rank: rankNum,
                        isPlaying: isCurrentPlaying,
                        trackId: track.id
                    ) {
                        playTrackWithFullQueue(
                            track,
                            discovery: allDiscovery,
                            sourceContext: "home_top_100"
                        )
                    }
                }
            }
        }
    }

    // MARK: - Shelf 11: Top-Playlists
    private func shelfTopPlaylists(playlists: [DiscoveryPlaylist], allDiscovery: DiscoveryHomeResponse) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "music.note.list",
                iconColor: .white,
                title: "Top-Playlists",
                subtitle: "Die beliebtesten Playlists der Community"
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(playlists.prefix(20)) { playlist in
                    let sub = playlist.user ?? (playlist.nbTracks.map { "\($0) Songs" } ?? "Playlist")
                    NavigationLink(value: AppRoute.playlist(
                        id: playlist.id,
                        title: playlist.title,
                        coverUrl: playlist.cover
                    )) {
                        PortTrackCard(
                            title: playlist.title,
                            subtitle: sub,
                            coverUrl: playlist.cover,
                            serverURL: serverURL,
                            onTap: nil,
                            onPlay: {
                                Task {
                                    if let detail = await MusicService.shared.fetchDiscoveryPlaylist(id: playlist.id, serverURL: serverURL, token: SessionManager.shared.currentToken) {
                                        let trks = detail.tracks.map { $0.toTrack() }
                                        if let first = trks.first {
                                            await MainActor.run {
                                                player.play(
                                                    track: first,
                                                    from: trks,
                                                    serverURL: serverURL,
                                                    sourceContext: "playlist",
                                                    queueId: "playlist:\(playlist.id)"
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        )
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
        }
    }

    // MARK: - Shelf 12: Stimmungen & Genres
    private func shelfMoodsAndGenres(genres: [DiscoveryMoodGenre]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "square.grid.2x2.fill",
                iconColor: .white,
                title: "Stimmungen & Genres",
                subtitle: "Entdecke passende Playlists und Sounds nach Genre"
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(genres) { genre in
                    NavigationLink(value: AppRoute.appleCategory(
                        id: genre.id,
                        title: genre.title,
                        artworkUrl: genre.cover,
                        bgColor: nil
                    )) {
                        ZStack(alignment: .bottomLeading) {
                            PortCoverImage(
                                coverUrl: genre.cover,
                                serverURL: serverURL,
                                placeholderIcon: "music.quarternote.3"
                            )
                            .frame(width: 150, height: 110)
                            .clipped()

                            LinearGradient(
                                stops: [
                                    .init(color: .clear, location: 0.25),
                                    .init(color: Color.black.opacity(0.84), location: 1.0)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )

                            Text(genre.title)
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)
                                .lineLimit(2)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 10)
                        }
                        .frame(width: 150, height: 110)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(Color.white.opacity(0.12), lineWidth: 1)
                        )
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
        }
    }

    // MARK: - Shelf 13: Deine Playlists (aus Bibliothek)
    private func shelfUserPlaylists(playlists: [DiscoveryPlaylist]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "music.note.list",
                iconColor: .white,
                title: "Deine Playlists",
                seeAllTitle: "Alle anzeigen",
                seeAllRoute: .libraryCategory(category: "playlists")
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(playlists.prefix(12)) { pl in
                    let sub = pl.nbTracks.map { "\($0) Songs" } ?? "Eigene Playlist"
                    NavigationLink(value: AppRoute.playlist(
                        id: pl.id,
                        title: pl.title,
                        coverUrl: pl.cover
                    )) {
                        VStack(alignment: .leading, spacing: 8) {
                            ZStack(alignment: .bottomTrailing) {
                                PlaylistArtworkView(
                                    coverUrl: pl.cover,
                                    trackCovers: pl.trackCovers,
                                    cornerRadius: 14,
                                    iconSize: 34,
                                    serverURL: serverURL
                                )
                                .frame(width: 145, height: 145)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14)
                                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                                )

                                Button(action: {
                                    Task {
                                        if let detail = await MusicService.shared.fetchDiscoveryPlaylist(id: pl.id, serverURL: serverURL, token: SessionManager.shared.currentToken) {
                                            let trks = detail.tracks.map { $0.toTrack() }
                                            if let first = trks.first {
                                                await MainActor.run {
                                                    player.play(
                                                        track: first,
                                                        from: trks,
                                                        serverURL: serverURL,
                                                        sourceContext: "playlist",
                                                        queueId: "playlist:\(pl.id)"
                                                    )
                                                }
                                            }
                                        }
                                    }
                                }) {
                                    ZStack {
                                        Circle()
                                            .fill(Color.white)
                                            .frame(width: 38, height: 38)
                                            .shadow(color: Color.black.opacity(0.40), radius: 6, y: 2)
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundColor(.black)
                                            .offset(x: 1)
                                    }
                                }
                                .buttonStyle(PlainButtonStyle())
                                .padding(8)
                            }
                            .frame(width: 145, height: 145)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(pl.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(sub)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(Color.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            .frame(width: 145, alignment: .leading)
                        }
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
        }
    }

    // MARK: - Shelf 14: Angesagte Künstler
    private func shelfTrendingArtists(artists: [DiscoveryArtist]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            PortShelfHeader(
                iconName: "dot.radiowaves.left.and.right",
                iconColor: .white,
                title: "Angesagte Künstler"
            )
            .padding(.horizontal, 20)

            PortShelfContainer {
                ForEach(artists) { artist in
                    NavigationLink(value: AppRoute.artist(
                        name: artist.name,
                        coverUrl: artist.picture
                    )) {
                        PortArtistCard(artist: artist, serverURL: serverURL)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
        }
    }

    // MARK: - Master Cross-Shelf Deduplication Pipeline (Ohne Leerlaufen von Drops & Top Hits)
    private struct DeduplicatedPersonalShelf: Identifiable {
        let id: String
        let kind: String
        let title: String
        let subtitle: String
        let genre: String?
        let tracks: [Track]
    }

    private struct DeduplicatedResult {
        let topPicks: [DiscoveryPosterPick]
        let recentTracks: [Track]
        let personalShelves: [DeduplicatedPersonalShelf]
        let deepCuts: [Track]
        let releaseRadar: [Track]
        let forYou: [Track]
        let trending: [Track]
        let topAlbums: [DiscoveryAlbum]
        let newMusicDrops: [DiscoveryAlbum]
        let topHits: [DiscoveryChartTrack]
        let top100: [DiscoveryChartTrack]
        let topPlaylists: [DiscoveryPlaylist]
        let moodsAndGenres: [DiscoveryMoodGenre]
        let trendingArtists: [DiscoveryArtist]
    }

    private func stableShuffled<T>(_ items: [T], salt: UInt64, key: (T) -> String) -> [T] {
        guard items.count > 1 else { return items }
        return items.enumerated()
            .map { index, item -> (hash: UInt64, item: T) in
                var hash: UInt64 = 14695981039346656037 &+ salt &+ (UInt64(index) &* 1099511628211)
                for byte in key(item).utf8 {
                    hash ^= UInt64(byte)
                    hash &*= 1099511628211
                }
                hash ^= hash >> 30
                hash &*= 0xbf58476d1ce4e5b9
                hash ^= hash >> 27
                hash &*= 0x94d049bb133111eb
                hash ^= hash >> 31
                return (hash, item)
            }
            .sorted { $0.hash < $1.hash }
            .map(\.item)
    }

    private func deduplicateShelves(data: DiscoveryHomeResponse, recentHistory: [Track], salt: UInt64) -> DeduplicatedResult {
        var seenIds = Set<String>()
        var seenSignatures = Set<String>()

        func getSignature(title: String, artist: String) -> String {
            let cleanTitle = title.lowercased()
                .replacingOccurrences(of: "\\s*\\(remaster(ed)?(\\s*\\d+)?\\)", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\s*\\[official.*?\\]", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\s*\\(feat\\..*?\\)", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\s*\\(with.*?\\)", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\s*-\\s*ep$", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\s*-\\s*single$", with: "", options: .regularExpression)
                .filter { $0.isLetter || $0.isNumber }

            let cleanArtist = artist.lowercased()
                .replacingOccurrences(of: "\\s*feat\\..*$", with: "", options: .regularExpression)
                .filter { $0.isLetter || $0.isNumber }

            return cleanArtist.isEmpty ? cleanTitle : "\(cleanTitle):::\(cleanArtist)"
        }

        func primaryArtistKey(_ artist: String) -> String {
            let base = artist
                .components(separatedBy: CharacterSet(charactersIn: ",;/&"))
                .first ?? artist
            return base.lowercased()
                .replacingOccurrences(of: "\\s*feat\\..*$", with: "", options: .regularExpression)
                .filter { $0.isLetter || $0.isNumber }
        }

        func isDuplicate(id: String, title: String, artist: String) -> Bool {
            if !id.isEmpty && seenIds.contains(id) { return true }
            let sig = getSignature(title: title, artist: artist)
            if !sig.isEmpty && seenSignatures.contains(sig) { return true }
            return false
        }

        func register(id: String, title: String, artist: String) {
            if !id.isEmpty { seenIds.insert(id) }
            let sig = getSignature(title: title, artist: artist)
            if !sig.isEmpty { seenSignatures.insert(sig) }
        }

        // 1. Top-Picks: Personalisierte Mischung aus Favoriten, Verlauf, Empfehlungen & Server-Picks (bis zu 8, ein Künstler pro Pick)
        var dedupTopPicks: [DiscoveryPosterPick] = []
        var topPickArtists = Set<String>()

        func tryAddPick(_ pick: DiscoveryPosterPick) {
            guard dedupTopPicks.count < 8 else { return }
            let aKey = primaryArtistKey(pick.subtitle)
            if !aKey.isEmpty && topPickArtists.contains(aKey) { return }
            guard !pick.cover.isEmpty else { return }
            if !isDuplicate(id: pick.id, title: pick.title, artist: pick.subtitle) {
                register(id: pick.id, title: pick.title, artist: pick.subtitle)
                if !aKey.isEmpty { topPickArtists.insert(aKey) }
                dedupTopPicks.append(pick)
            }
        }

        for pick in data.topPicks ?? [] {
            tryAddPick(pick)
        }
        for rec in stableShuffled(recommendedTracks, salt: salt, key: { $0.id }) {
            if let cov = rec.coverUrl, !cov.isEmpty {
                tryAddPick(DiscoveryPosterPick(
                    id: rec.id,
                    tag: "Empfehlung",
                    title: rec.title,
                    subtitle: rec.artist,
                    cover: cov,
                    kind: "track",
                    targetUrl: ""
                ))
            }
        }
        for tr in stableShuffled(data.trendingEverywhere ?? [], salt: salt, key: { $0.id }) {
            if let cov = tr.cover, !cov.isEmpty {
                tryAddPick(DiscoveryPosterPick(
                    id: tr.id,
                    tag: "Trending",
                    title: tr.title,
                    subtitle: tr.artist,
                    cover: cov,
                    kind: "track",
                    targetUrl: ""
                ))
            }
        }
        for fav in stableShuffled(userFavorites, salt: salt, key: { $0.id }).prefix(2) {
            if let cov = fav.coverUrl, !cov.isEmpty {
                tryAddPick(DiscoveryPosterPick(
                    id: fav.id,
                    tag: "Favorit",
                    title: fav.title,
                    subtitle: fav.artist,
                    cover: cov,
                    kind: "track",
                    targetUrl: ""
                ))
            }
        }

        // 2. Zuletzt gehört (darf NIEMALS durch Top-Picks geleert werden!)
        var dedupRecent: [Track] = []
        var recentSeen = Set<String>()
        var recentSigs = Set<String>()
        for t in recentHistory {
            let sig = getSignature(title: t.title, artist: t.artist)
            if recentSeen.contains(t.id) || (!sig.isEmpty && recentSigs.contains(sig)) {
                continue
            }
            recentSeen.insert(t.id)
            if !sig.isEmpty { recentSigs.insert(sig) }
            register(id: t.id, title: t.title, artist: t.artist)
            dedupRecent.append(t)
        }

        // 2b. Personalisierte Backend-Shelves (Genre-Mixe, Co-Occurrence, Wiederentdecken)
        var dedupPersonalShelves: [DeduplicatedPersonalShelf] = []
        for shelf in data.personalShelves ?? [] {
            var shelfTracks: [Track] = []
            var shelfSeenIds = Set<String>()
            var shelfSeenSigs = Set<String>()
            let allowRecentOverlap = (shelf.kind == "recent_favorites")
            for raw in shelf.tracks {
                let t = raw.toTrack()
                let sig = getSignature(title: t.title, artist: t.artist)
                if shelfSeenIds.contains(t.id) || (!sig.isEmpty && shelfSeenSigs.contains(sig)) {
                    continue
                }
                if !allowRecentOverlap && isDuplicate(id: t.id, title: t.title, artist: t.artist) {
                    continue
                }
                shelfSeenIds.insert(t.id)
                if !sig.isEmpty { shelfSeenSigs.insert(sig) }
                register(id: t.id, title: t.title, artist: t.artist)
                shelfTracks.append(t)
                if shelfTracks.count >= 16 { break }
            }
            if !shelfTracks.isEmpty {
                dedupPersonalShelves.append(DeduplicatedPersonalShelf(
                    id: shelf.id,
                    kind: shelf.kind,
                    title: shelf.title,
                    subtitle: shelf.subtitle,
                    genre: shelf.genre,
                    tracks: shelfTracks
                ))
            }
        }

        // 3. Mehr von Top-Künstler (Deep Cuts Spotlight)
        var dedupDeepCuts: [Track] = []
        if let spotlight = topArtistSpotlight {
            for t in spotlight.tracks {
                if !isDuplicate(id: t.id, title: t.title, artist: t.artist) {
                    register(id: t.id, title: t.title, artist: t.artist)
                    dedupDeepCuts.append(t)
                }
            }
        }

        // 4. Frisch erschienen (Release Radar — aufgelöste echte Single/Album-Tracks aus Künstler-Releases)
        var dedupRadar: [Track] = []
        var radarArtists = Set<String>()
        for t in radarTracks {
            let aKey = primaryArtistKey(t.artist)
            if !aKey.isEmpty && radarArtists.contains(aKey) { continue }
            if !isDuplicate(id: t.id, title: t.title, artist: t.artist) {
                register(id: t.id, title: t.title, artist: t.artist)
                if !aKey.isEmpty { radarArtists.insert(aKey) }
                dedupRadar.append(t)
            }
        }

        // 5. Für dich empfohlen (Recommendations + tieferer Top100/Trending-Pool + leichte Favoriten-Abwechslung)
        var dedupForYou: [Track] = []
        var forYouArtists = Set<String>()
        let deeperTop100 = stableShuffled(
            Array((data.top100Global ?? []).dropFirst(16).map { $0.toTrack() }),
            salt: salt,
            key: { $0.id }
        )
        let deeperTrending = stableShuffled(
            Array((data.trendingEverywhere ?? []).dropFirst(8).map { $0.toTrack() }),
            salt: salt,
            key: { $0.id }
        )
        let forYouCandidates: [Track] =
            stableShuffled(recommendedTracks, salt: salt, key: { $0.id })
            + deeperTop100
            + deeperTrending
            + Array(stableShuffled(userFavorites, salt: salt, key: { $0.id }).prefix(3))
        for t in forYouCandidates {
            guard dedupForYou.count < 16 else { break }
            let aKey = primaryArtistKey(t.artist)
            if !aKey.isEmpty && forYouArtists.contains(aKey) { continue }
            if !isDuplicate(id: t.id, title: t.title, artist: t.artist) {
                register(id: t.id, title: t.title, artist: t.artist)
                if !aKey.isEmpty { forYouArtists.insert(aKey) }
                dedupForYou.append(t)
            }
        }

        // 6. Trending überall
        var dedupTrending: [Track] = []
        for item in data.trendingEverywhere ?? [] {
            let t = item.toTrack()
            if !isDuplicate(id: t.id, title: t.title, artist: t.artist) {
                register(id: t.id, title: t.title, artist: t.artist)
                dedupTrending.append(t)
            }
        }

        // 7. Neue Alben & EPs (eigener Album-Pool, dedupliziert innerhalb Alben)
        var dedupAlbums: [DiscoveryAlbum] = []
        var seenAlbumArtists = Set<String>()
        var seenAlbumIds = Set<String>()
        for album in data.topAlbums ?? [] {
            if seenAlbumIds.contains(album.id) { continue }
            let aKey = primaryArtistKey(album.artist)
            if !aKey.isEmpty && seenAlbumArtists.contains(aKey) { continue }
            seenAlbumIds.insert(album.id)
            if !aKey.isEmpty { seenAlbumArtists.insert(aKey) }
            dedupAlbums.append(album)
        }

        // 8. Frische Song-Drops (komplett aus data.newMusic — bleibt voll erhalten!)
        var dedupDrops: [DiscoveryAlbum] = []
        var dropArtists = Set<String>()
        for drop in data.newMusic ?? [] {
            let aKey = primaryArtistKey(drop.artist)
            if !aKey.isEmpty && dropArtists.contains(aKey) { continue }
            if !isDuplicate(id: drop.id, title: drop.title, artist: drop.artist) {
                register(id: drop.id, title: drop.title, artist: drop.artist)
                if !aKey.isEmpty { dropArtists.insert(aKey) }
                dedupDrops.append(drop)
            }
        }

        // 9. Top Hits heute (aus data.todaysTopHits — bleibt voll erhalten mit Rang-Badges!)
        var dedupHits: [DiscoveryChartTrack] = []
        var hitsArtists = Set<String>()
        for item in data.todaysTopHits ?? [] {
            let t = item.toTrack()
            let aKey = primaryArtistKey(t.artist)
            if !aKey.isEmpty && hitsArtists.contains(aKey) { continue }
            if !isDuplicate(id: t.id, title: t.title, artist: t.artist) {
                register(id: t.id, title: t.title, artist: t.artist)
                if !aKey.isEmpty { hitsArtists.insert(aKey) }
                dedupHits.append(item)
            }
        }

        // 10. Top 100: Global (eigenständiger Chart wie im Web — bewahrt Ränge 1..25)
        var dedup100: [DiscoveryChartTrack] = []
        var seenTop100Keys = Set<String>()
        for item in data.top100Global ?? [] {
            let key = "\(item.id)_\(item.title)_\(item.artist)".lowercased()
            if !seenTop100Keys.contains(key) {
                seenTop100Keys.insert(key)
                dedup100.append(item)
            }
        }

        return DeduplicatedResult(
            topPicks: dedupTopPicks,
            recentTracks: dedupRecent,
            personalShelves: dedupPersonalShelves,
            deepCuts: dedupDeepCuts,
            releaseRadar: dedupRadar,
            forYou: dedupForYou,
            trending: dedupTrending,
            topAlbums: dedupAlbums,
            newMusicDrops: dedupDrops,
            topHits: dedupHits,
            top100: dedup100,
            topPlaylists: data.topPlaylists ?? [],
            moodsAndGenres: data.moodsAndGenres ?? [],
            trendingArtists: data.trendingArtists ?? []
        )
    }

    // MARK: - Queue Seeding Helper (Feature #7: Dynamic Discovery Queue Pre-seeding)
    private func makeDiscoveryQueue(targetTrack: Track, discovery: DiscoveryHomeResponse) -> [Track] {
        var queue: [Track] = []
        var seenIds = Set<String>()

        seenIds.insert(targetTrack.id)
        queue.append(targetTrack)

        // Mische echte abspielbare Discovery-Tracks durch (keine Album-IDs wie newMusic!),
        // damit Continuous Autoplay auf der Startseite sauber und abwechslungsreich bleibt.
        let personalTracks = discovery.personalShelves?.flatMap { $0.tracks.map { $0.toTrack() } } ?? []
        let pickTracks = discovery.topPicks?.compactMap { $0.track?.toTrack() } ?? []
        let rawPools: [Track] = (discovery.trendingEverywhere?.map { $0.toTrack() } ?? [])
            + (discovery.todaysTopHits?.map { $0.toTrack() } ?? [])
            + (discovery.top100Global?.map { $0.toTrack() } ?? [])
            + personalTracks
            + pickTracks
            + recommendedTracks

        for t in rawPools.shuffled() {
            if !seenIds.contains(t.id) {
                seenIds.insert(t.id)
                queue.append(t)
                if queue.count >= 40 { break }
            }
        }

        return queue
    }

    private func playTrackWithFullQueue(
        _ targetTrack: Track,
        discovery: DiscoveryHomeResponse,
        sourceContext: String = "home_discovery",
        queueId: String? = nil
    ) {
        var resolvedTrack = targetTrack
        if resolvedTrack.durationSeconds <= 0 {
            if let m = (discovery.trendingEverywhere ?? []).first(where: { $0.id == targetTrack.id || ($0.title.lowercased() == targetTrack.title.lowercased() && $0.artist.lowercased() == targetTrack.artist.lowercased()) }) {
                resolvedTrack = m.toTrack()
            } else if let m = (discovery.todaysTopHits ?? []).first(where: { $0.id == targetTrack.id || ($0.title.lowercased() == targetTrack.title.lowercased() && $0.artist.lowercased() == targetTrack.artist.lowercased()) }) {
                resolvedTrack = m.toTrack()
            } else if let m = (discovery.personalShelves ?? []).flatMap(\.tracks).first(where: { $0.id == targetTrack.id }) {
                resolvedTrack = m.toTrack()
            }
        }
        let queue = makeDiscoveryQueue(targetTrack: resolvedTrack, discovery: discovery)
        player.play(
            track: resolvedTrack,
            from: queue,
            serverURL: serverURL,
            sourceContext: sourceContext,
            queueId: queueId
        )
        player.seedRecommendationsAfterCurrentTrack(resolvedTrack, serverURL: serverURL)
    }

    // MARK: - Fehleranzeige
    private func errorStateView(_ error: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 38))
                .foregroundColor(PortColors.errorRed)

            Text("Entdeckungen konnten nicht geladen werden")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(PortColors.textPrimary)

            Text(error)
                .font(.system(size: 12))
                .foregroundColor(Color.white.opacity(0.60))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            Button(action: {
                Task {
                    await loadHomeData()
                }
            }) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .bold))
                    Text("Erneut versuchen")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundColor(.black)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(PortColors.buttonPrimaryBg)
                .clipShape(Capsule())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }

    private var offlineBannerTitle: String {
        if sessionManager.isManualOfflineMode {
            return "Offline-Modus (0 Bytes)"
        }
        if sessionManager.networkInterface == .cellular && sessionManager.cellularStreamingMode == .offlineOnly {
            return "Mobilfunk-Schutz aktiv"
        }
        return "Offline-Modus"
    }

    private var offlineBannerSubtitle: String {
        if sessionManager.isManualOfflineMode {
            return "Alle externen Anfragen blockiert"
        }
        if sessionManager.networkInterface == .cellular && sessionManager.cellularStreamingMode == .offlineOnly {
            return "Im Mobilfunk nur lokale Downloads"
        }
        return "Keine Serververbindung"
    }

    // MARK: - API Abruf & Personalisierte Anreicherung
    @MainActor
    private func loadHomeData(forceRefresh: Bool = false) async {
        guard SessionManager.shared.allowsOnlineRequests else {
            self.isLoading = false
            return
        }
        guard !isLoadHomeRunning else { return }
        isLoadHomeRunning = true
        defer { isLoadHomeRunning = false }

        if forceRefresh {
            MusicService.shared.invalidateStartupReadCaches()
        }

        if discovery == nil {
            isLoading = true
        }
        errorMessage = nil

        let loadSalt = UInt64.random(in: 0...UInt64.max)
        let token = SessionManager.shared.currentToken

        async let discoveryFetch = MusicService.shared.fetchHomeDiscovery(serverURL: serverURL, token: token)
        async let smartFetch = MusicService.shared.fetchSmartPlaylists(serverURL: serverURL, token: token)
        async let historyFetch = MusicService.shared.fetchStatsAndHistory(serverURL: serverURL, token: token)
        async let favoritesFetch = MusicService.shared.fetchFavorites(serverURL: serverURL, token: token, forceRefresh: forceRefresh)
        async let playlistsFetch = MusicService.shared.fetchPlaylists(serverURL: serverURL, token: token)

        let (discoveryRes, smartRes, historyRes, favsRes, plsRes) = await (discoveryFetch, smartFetch, historyFetch, favoritesFetch, playlistsFetch)

        if let mixes = smartRes?.playlists {
            await MainActor.run {
                self.smartMixes = mixes
            }
        }

        if !historyRes.isEmpty {
            player.mergeServerHistory(historyRes)
        }

        await MainActor.run {
            if !favsRes.isEmpty || discoveryRes != nil {
                self.userFavorites = favsRes
            } else if self.userFavorites.isEmpty {
                self.userFavorites = FavoritesManager.shared.cachedFavoriteTracks
            }
            if !plsRes.isEmpty || discoveryRes != nil {
                self.userPlaylists = plsRes
            }
        }

        if let response = discoveryRes {
            let recentSnapshot = !historyRes.isEmpty ? historyRes : player.recentTracks
            await MainActor.run {
                SessionManager.shared.setOfflineMode(false)
                self.discovery = response
                self.cachedShelves = self.deduplicateShelves(
                    data: response,
                    recentHistory: recentSnapshot,
                    salt: loadSalt
                )
                self.isLoading = false
            }
            prefetchHomeCovers(from: response)
            await enrichPersonalizedShelves(
                discovery: response,
                favorites: favsRes,
                recentHistory: recentSnapshot,
                salt: loadSalt,
                token: token
            )
            persistHomeSnapshot(
                discovery: response,
                favorites: favsRes,
                playlists: plsRes,
                recommended: self.recommendedTracks,
                spotlight: self.topArtistSpotlight,
                artistSets: self.artistSets,
                radar: self.radarTracks
            )
        } else {
            await MainActor.run {
                SessionManager.shared.reportSuspectedConnectionFailure()
                self.errorMessage = "Keine Verbindung zum Server auf \(serverURL)."
                self.isLoading = false
            }
        }
    }

    private func enrichPersonalizedShelves(
        discovery: DiscoveryHomeResponse,
        favorites: [Track],
        recentHistory: [Track],
        salt: UInt64,
        token: String?
    ) async {
        let pool = player.recentTracks + favorites
        var artistCounts: [String: (display: String, count: Int)] = [:]
        for t in pool {
            let raw = t.artist
                .components(separatedBy: CharacterSet(charactersIn: ",;/&"))
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let clean = raw.replacingOccurrences(of: "\\s*feat\\..*$", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean.lowercased() != "unbekannt", clean.lowercased() != "unbekannter interpret" else { continue }
            let key = clean.lowercased()
            let existing = artistCounts[key]?.count ?? 0
            artistCounts[key] = (display: artistCounts[key]?.display ?? clean, count: existing + 1)
        }

        let topArtists = artistCounts.values
            .sorted { $0.count > $1.count }
            .map { $0.display }

        // 1 & 2. Empfehlungen + Top-Künstler-Details parallel laden (kein serieller Waterfall)
        let qualifiedHistory = !recentHistory.isEmpty ? recentHistory : player.recentTracks
        let seedTrack = qualifiedHistory.prefix(12).randomElement()
            ?? favorites.randomElement()
            ?? discovery.trendingEverywhere?.randomElement()?.toTrack()
        let currentYear = Calendar.current.component(.year, from: Date())
        let resolvedArtistNames: [String] = !topArtists.isEmpty
            ? topArtists
            : (discovery.trendingArtists ?? []).map(\.name)
        let targetArtists = Array(resolvedArtistNames.prefix(4).enumerated())

        async let recTask: [Track] = {
            guard let seed = seedTrack else { return [] }
            let extraArtists = Array(topArtists.shuffled().prefix(4))
            let extraTitles = Array(qualifiedHistory.shuffled().prefix(3).map(\.title))
            return await MusicService.shared.fetchRecommendations(
                trackId: seed.id,
                artist: seed.artist.isEmpty ? (extraArtists.first ?? "") : seed.artist,
                title: seed.title,
                extraArtists: extraArtists,
                extraTitles: extraTitles,
                serverURL: serverURL,
                token: token
            )
        }()

        async let artistsTask: [(Int, DiscoveryArtistDetailData)] = {
            var collected: [(Int, DiscoveryArtistDetailData)] = []
            await withTaskGroup(of: (Int, DiscoveryArtistDetailData?).self) { group in
                for (idx, artistName) in targetArtists {
                    group.addTask {
                        let detail = await MusicService.shared.fetchArtist(
                            name: artistName,
                            serverURL: serverURL,
                            token: token,
                            useMemoryCache: true
                        )
                        return (idx, detail)
                    }
                }
                for await (idx, detail) in group {
                    if let detail {
                        collected.append((idx, detail))
                    }
                }
            }
            collected.sort { $0.0 < $1.0 }
            return collected
        }()

        var spotlightResult: (name: String, tracks: [Track])? = nil
        var builtArtistSets: [HomeArtistSet] = []
        var fallbackFirstSet: HomeArtistSet? = nil
        var radarCandidates: [(item: DiscoveryArtistAlbumItem, fallbackArtistPic: String?)] = []
        let (recResults, fetchedArtistsByIndex) = await (recTask, artistsTask)

        for (idx, detail) in fetchedArtistsByIndex {
            if !detail.topTracks.isEmpty {
                let mapped = detail.topTracks.map { $0.toTrack(fallbackCover: detail.picture, fallbackAlbum: detail.name) }
                let artistSet = HomeArtistSet(
                    name: detail.name,
                    picture: detail.picture,
                    tracks: Array(mapped.prefix(4))
                )
                if idx == 0 {
                    spotlightResult = (name: detail.name, tracks: mapped)
                    fallbackFirstSet = artistSet
                } else if builtArtistSets.count < 3 {
                    builtArtistSets.append(artistSet)
                }
            }

            let recentItems = detail.singles + detail.albums
            var addedForArtist = 0
            for item in recentItems {
                if let y = item.year, y >= currentYear - 1 {
                    radarCandidates.append((item: item, fallbackArtistPic: detail.picture))
                    addedForArtist += 1
                    if addedForArtist >= 2 { break }
                }
            }
        }
        if builtArtistSets.count < 2, let firstSet = fallbackFirstSet {
            builtArtistSets.insert(firstSet, at: 0)
        }

        var radarResults: [Track] = []
        await withTaskGroup(of: Track?.self) { group in
            for cand in radarCandidates.prefix(6) {
                group.addTask {
                    if let albumDetail = await MusicService.shared.fetchAlbum(
                        id: cand.item.id,
                        serverURL: serverURL,
                        token: token,
                        useMemoryCache: true
                    ),
                       let firstTrack = albumDetail.tracks.first {
                        return firstTrack.toTrack(
                            fallbackCover: albumDetail.cover ?? cand.item.cover ?? cand.fallbackArtistPic,
                            fallbackAlbum: albumDetail.title
                        )
                    }
                    return nil
                }
            }
            for await resolved in group {
                if let track = resolved {
                    radarResults.append(track)
                }
            }
        }

        await MainActor.run {
            self.recommendedTracks = recResults
            self.topArtistSpotlight = spotlightResult
            self.artistSets = builtArtistSets
            self.radarTracks = radarResults
            self.cachedShelves = self.deduplicateShelves(
                data: discovery,
                recentHistory: recentHistory,
                salt: salt
            )
        }
    }

    private func prefetchHomeCovers(from res: DiscoveryHomeResponse) {
        guard SessionManager.shared.allowsOnlineRequests,
              !SessionManager.shared.isDataSaverActive else {
            return
        }
        var rawUrls: [String?] = []
        res.topPicks?.prefix(8).forEach { rawUrls.append($0.cover) }
        res.personalShelves?.first?.tracks.prefix(6).forEach { rawUrls.append($0.cover) }
        res.trendingEverywhere?.prefix(6).forEach { rawUrls.append($0.cover) }
        res.todaysTopHits?.prefix(6).forEach { rawUrls.append($0.cover) }

        let resolved = Array(rawUrls.compactMap { resolveCoverURL($0, serverURL: serverURL) }.prefix(16))
        guard !resolved.isEmpty else { return }
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            PortImageCache.shared.prefetch(urls: resolved)
        }
    }

    private static func homeSnapshotFileURL(serverURL: String) -> URL? {
        guard let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let cleaned = serverURL
            .replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return cachesDir.appendingPathComponent("port_home_snapshot_\(cleaned).json")
    }

    private func loadCachedSnapshotIfAvailable() async {
        guard let fileURL = Self.homeSnapshotFileURL(serverURL: serverURL) else { return }
        let snapshot: HomeSnapshotPayload? = await withCheckedContinuation { cont in
            Self.snapshotIOQueue.async {
                guard let data = try? Data(contentsOf: fileURL),
                      let decoded = try? JSONDecoder().decode(HomeSnapshotPayload.self, from: data) else {
                    cont.resume(returning: nil)
                    return
                }
                cont.resume(returning: decoded)
            }
        }
        guard let snapshot else { return }
        let loadSalt = UInt64.random(in: 0...UInt64.max)
        let recent = player.recentTracks
        self.userFavorites = snapshot.favorites
        self.userPlaylists = snapshot.playlists
        self.recommendedTracks = snapshot.recommendedTracks
        if let artist = snapshot.spotlightArtist, !snapshot.spotlightTracks.isEmpty {
            self.topArtistSpotlight = (name: artist, tracks: snapshot.spotlightTracks)
        }
        if let savedSets = snapshot.artistSets, !savedSets.isEmpty {
            self.artistSets = savedSets
        }
        self.radarTracks = snapshot.radarTracks
        self.discovery = snapshot.discovery
        self.cachedShelves = self.deduplicateShelves(
            data: snapshot.discovery,
            recentHistory: recent,
            salt: loadSalt
        )
        self.isLoading = false
    }

    private func persistHomeSnapshot(
        discovery: DiscoveryHomeResponse,
        favorites: [Track],
        playlists: [DiscoveryPlaylist],
        recommended: [Track],
        spotlight: (name: String, tracks: [Track])?,
        artistSets: [HomeArtistSet],
        radar: [Track]
    ) {
        guard let fileURL = Self.homeSnapshotFileURL(serverURL: serverURL) else { return }
        let payload = HomeSnapshotPayload(
            discovery: discovery,
            favorites: favorites,
            playlists: playlists,
            recommendedTracks: recommended,
            spotlightArtist: spotlight?.name,
            spotlightTracks: spotlight?.tracks ?? [],
            radarTracks: radar,
            artistSets: artistSets
        )
        Self.snapshotIOQueue.async {
            guard let data = try? JSONEncoder().encode(payload) else { return }
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
