import Foundation

private actor MusicServiceReadCoordinator {
    private struct TimedEntry<Value> {
        let value: Value
        let storedAt: Date
    }

    private struct InFlightEntry<Value> {
        let token: UUID
        let task: Task<Value, Never>
    }

    private var inFlightFavorites: [String: InFlightEntry<(tracks: [Track], serverResponded: Bool, hadTransportError: Bool)>] = [:]
    private var cachedFavorites: [String: TimedEntry<[Track]>] = [:]

    private var inFlightStatsSummary: [String: InFlightEntry<StatsSummaryResponse?>] = [:]
    private var cachedStatsSummary: [String: TimedEntry<StatsSummaryResponse>] = [:]

    private var inFlightStateData: [String: InFlightEntry<(data: Data?, serverResponded: Bool, hadTransportError: Bool)>] = [:]
    private var cachedStateData: [String: TimedEntry<Data>] = [:]

    private var inFlightArtists: [String: InFlightEntry<DiscoveryArtistDetailData?>] = [:]
    private var cachedArtists: [String: TimedEntry<DiscoveryArtistDetailData>] = [:]

    private var inFlightAlbums: [String: InFlightEntry<DiscoveryAlbumDetailData?>] = [:]
    private var cachedAlbums: [String: TimedEntry<DiscoveryAlbumDetailData>] = [:]

    private var inFlightFavoriteChecks: [String: InFlightEntry<Bool>] = [:]
    private var cachedFavoriteChecks: [String: TimedEntry<Bool>] = [:]

    private var inFlightLyrics: [String: InFlightEntry<String?>] = [:]
    private var cachedLyrics: [String: TimedEntry<String?>] = [:]

    func runFavorites(
        key: String,
        ttl: TimeInterval = 3.0,
        forceRefresh: Bool = false,
        loader: @escaping () async -> (tracks: [Track], serverResponded: Bool, hadTransportError: Bool)
    ) async -> (tracks: [Track], serverResponded: Bool, hadTransportError: Bool, fromCache: Bool) {
        if !forceRefresh, let entry = cachedFavorites[key], Date().timeIntervalSince(entry.storedAt) < ttl {
            return (entry.value, true, false, true)
        }
        if !forceRefresh, let existing = inFlightFavorites[key] {
            let res = await existing.task.value
            return (res.tracks, res.serverResponded, res.hadTransportError, false)
        }
        let opToken = UUID()
        let task = Task { await loader() }
        inFlightFavorites[key] = InFlightEntry(token: opToken, task: task)
        let res = await task.value
        if inFlightFavorites[key]?.token == opToken {
            inFlightFavorites.removeValue(forKey: key)
            if res.serverResponded {
                cachedFavorites[key] = TimedEntry(value: res.tracks, storedAt: Date())
            }
        }
        return (res.tracks, res.serverResponded, res.hadTransportError, false)
    }

    func runStatsSummary(
        key: String,
        ttl: TimeInterval = 3.0,
        forceRefresh: Bool = false,
        loader: @escaping () async -> StatsSummaryResponse?
    ) async -> StatsSummaryResponse? {
        if !forceRefresh, let entry = cachedStatsSummary[key], Date().timeIntervalSince(entry.storedAt) < ttl {
            return entry.value
        }
        if !forceRefresh, let existing = inFlightStatsSummary[key] {
            return await existing.task.value
        }
        let opToken = UUID()
        let task = Task { await loader() }
        inFlightStatsSummary[key] = InFlightEntry(token: opToken, task: task)
        let res = await task.value
        if inFlightStatsSummary[key]?.token == opToken {
            inFlightStatsSummary.removeValue(forKey: key)
            if let value = res {
                cachedStatsSummary[key] = TimedEntry(value: value, storedAt: Date())
            }
        }
        return res
    }

    func runStateData(
        key: String,
        ttl: TimeInterval = 3.0,
        forceRefresh: Bool = false,
        loader: @escaping () async -> (data: Data?, serverResponded: Bool, hadTransportError: Bool)
    ) async -> (data: Data?, serverResponded: Bool, hadTransportError: Bool) {
        if !forceRefresh, let entry = cachedStateData[key], Date().timeIntervalSince(entry.storedAt) < ttl {
            return (entry.value, true, false)
        }
        if !forceRefresh, let existing = inFlightStateData[key] {
            return await existing.task.value
        }
        let opToken = UUID()
        let task = Task { await loader() }
        inFlightStateData[key] = InFlightEntry(token: opToken, task: task)
        let res = await task.value
        if inFlightStateData[key]?.token == opToken {
            inFlightStateData.removeValue(forKey: key)
            if res.serverResponded, let data = res.data {
                cachedStateData[key] = TimedEntry(value: data, storedAt: Date())
            }
        }
        return res
    }

    func runArtist(
        key: String,
        useMemoryCache: Bool,
        ttl: TimeInterval = 300.0,
        loader: @escaping () async -> DiscoveryArtistDetailData?
    ) async -> DiscoveryArtistDetailData? {
        if useMemoryCache, let entry = cachedArtists[key], Date().timeIntervalSince(entry.storedAt) < ttl {
            return entry.value
        }
        if let existing = inFlightArtists[key] {
            return await existing.task.value
        }
        let opToken = UUID()
        let task = Task { await loader() }
        inFlightArtists[key] = InFlightEntry(token: opToken, task: task)
        let res = await task.value
        if inFlightArtists[key]?.token == opToken {
            inFlightArtists.removeValue(forKey: key)
            if let value = res {
                cachedArtists[key] = TimedEntry(value: value, storedAt: Date())
            }
        }
        return res
    }

    func runAlbum(
        key: String,
        useMemoryCache: Bool,
        ttl: TimeInterval = 300.0,
        loader: @escaping () async -> DiscoveryAlbumDetailData?
    ) async -> DiscoveryAlbumDetailData? {
        if useMemoryCache, let entry = cachedAlbums[key], Date().timeIntervalSince(entry.storedAt) < ttl {
            return entry.value
        }
        if let existing = inFlightAlbums[key] {
            return await existing.task.value
        }
        let opToken = UUID()
        let task = Task { await loader() }
        inFlightAlbums[key] = InFlightEntry(token: opToken, task: task)
        let res = await task.value
        if inFlightAlbums[key]?.token == opToken {
            inFlightAlbums.removeValue(forKey: key)
            if let value = res {
                cachedAlbums[key] = TimedEntry(value: value, storedAt: Date())
            }
        }
        return res
    }

    func runFavoriteCheck(
        key: String,
        ttl: TimeInterval = 3.0,
        forceRefresh: Bool = false,
        loader: @escaping () async -> Bool
    ) async -> Bool {
        if !forceRefresh, let entry = cachedFavoriteChecks[key], Date().timeIntervalSince(entry.storedAt) < ttl {
            return entry.value
        }
        if !forceRefresh, let existing = inFlightFavoriteChecks[key] {
            return await existing.task.value
        }
        let opToken = UUID()
        let task = Task { await loader() }
        inFlightFavoriteChecks[key] = InFlightEntry(token: opToken, task: task)
        let res = await task.value
        if inFlightFavoriteChecks[key]?.token == opToken {
            inFlightFavoriteChecks.removeValue(forKey: key)
            cachedFavoriteChecks[key] = TimedEntry(value: res, storedAt: Date())
        }
        return res
    }

    func runLyrics(
        key: String,
        positiveTTL: TimeInterval = 1800.0,
        negativeTTL: TimeInterval = 300.0,
        forceRefresh: Bool = false,
        loader: @escaping () async -> String?
    ) async -> String? {
        if !forceRefresh, let entry = cachedLyrics[key] {
            let ttl = entry.value != nil ? positiveTTL : negativeTTL
            if Date().timeIntervalSince(entry.storedAt) < ttl {
                return entry.value
            }
        }
        if !forceRefresh, let existing = inFlightLyrics[key] {
            return await existing.task.value
        }
        let opToken = UUID()
        let task = Task { await loader() }
        inFlightLyrics[key] = InFlightEntry(token: opToken, task: task)
        let res = await task.value
        if inFlightLyrics[key]?.token == opToken {
            inFlightLyrics.removeValue(forKey: key)
            if !forceRefresh || res != nil {
                cachedLyrics[key] = TimedEntry(value: res, storedAt: Date())
            }
        }
        return res
    }

    func invalidateFavorites() {
        inFlightFavorites.removeAll()
        cachedFavorites.removeAll()
        inFlightFavoriteChecks.removeAll()
        cachedFavoriteChecks.removeAll()
    }

    func invalidateFavoriteChecks() {
        inFlightFavoriteChecks.removeAll()
        cachedFavoriteChecks.removeAll()
    }

    func invalidateStats() {
        inFlightStatsSummary.removeAll()
        cachedStatsSummary.removeAll()
    }

    func invalidateState() {
        inFlightStateData.removeAll()
        cachedStateData.removeAll()
    }

    func invalidateAll() {
        inFlightFavorites.removeAll()
        cachedFavorites.removeAll()
        inFlightStatsSummary.removeAll()
        cachedStatsSummary.removeAll()
        inFlightStateData.removeAll()
        cachedStateData.removeAll()
        inFlightArtists.removeAll()
        cachedArtists.removeAll()
        inFlightAlbums.removeAll()
        cachedAlbums.removeAll()
        inFlightFavoriteChecks.removeAll()
        cachedFavoriteChecks.removeAll()
        inFlightLyrics.removeAll()
        cachedLyrics.removeAll()
    }
}

public final class MusicService {
    public static let shared = MusicService()

    private let session: URLSession
    private let discoverySession: URLSession
    private let readCoordinator = MusicServiceReadCoordinator()
    private let artistCacheStorageKey = "port_music_artist_detail_cache_v1"
    private let curatedRadioCacheKey = "port_music_curated_radio_cache_v1"
    private let radioFavoritesCacheKey = "port_music_radio_favorites_cache_v1"
    private let podcastChartsCacheKey = "port_music_podcast_charts_cache_v1"
    private let podcastFeedCacheKey = "port_music_podcast_feeds_cache_v1"
    private let userPlaylistsCacheKey = "port_music_cached_playlists_v1"
    private let libraryCollectionsCacheKey = "port_music_cached_library_collections_v1"
    private let listeningStatsStorageKey = "port_music_ios_listening_stats_v1"
    private let pendingListeningEventsKeyPrefix = "port_music_ios_pending_events_v1"
    private let listeningStatsLock = NSLock()
    private let listeningStatsQueue = DispatchQueue(label: "com.portmusic.stats.ledger", qos: .utility)
    private var cachedAnalyticsUserId: String? = nil
    private var isSyncingListeningStats = false

    private init() {
        let clientHeaders: [AnyHashable: Any] = [
            "User-Agent": "PortMusic-iOS",
            "X-Device-Model": "iPhone",
            "X-Device-ID": AuthService.shared.deviceId,
            "X-Visitor-ID": AuthService.shared.visitorId
        ]

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 6.0
        config.timeoutIntervalForResource = 15.0
        config.httpAdditionalHeaders = clientHeaders
        PortNetworkFirewall.applyPolicy(to: config)
        self.session = URLSession(configuration: config)

        let discConfig = URLSessionConfiguration.default
        discConfig.timeoutIntervalForRequest = 20.0
        discConfig.timeoutIntervalForResource = 35.0
        discConfig.httpAdditionalHeaders = clientHeaders
        PortNetworkFirewall.applyPolicy(to: discConfig)
        self.discoverySession = URLSession(configuration: discConfig)
    }

    private func cleanURL(_ raw: String) -> String {
        return PortOriginSecurity.normalizeServerURL(raw)
    }

    public func invalidateStartupReadCaches() {
        Task {
            await readCoordinator.invalidateFavorites()
            await readCoordinator.invalidateStats()
            await readCoordinator.invalidateState()
        }
    }

    public func clearAllCaches() {
        Task {
            await readCoordinator.invalidateAll()
        }
        let ud = UserDefaults.standard
        ud.removeObject(forKey: artistCacheStorageKey)
        ud.removeObject(forKey: curatedRadioCacheKey)
        ud.removeObject(forKey: radioFavoritesCacheKey)
        ud.removeObject(forKey: podcastChartsCacheKey)
        ud.removeObject(forKey: podcastFeedCacheKey)
        ud.removeObject(forKey: userPlaylistsCacheKey)
        ud.removeObject(forKey: libraryCollectionsCacheKey)
        ud.removeObject(forKey: categoryDetailCacheKey)
    }

    // MARK: - Stream URL Builder
    public func streamURL(for track: Track, serverURL: String, qualityOverride: String? = nil) -> URL? {
        guard !track.isDeviceLocal else { return nil }
        let base = cleanURL(serverURL)

        // Live-Radio-Sender explizit ueber /api/radio/stream routen (HLS .m3u8 direkt fuer AVPlayer)
        if track.isLive, let src = track.sourceUrl, !src.isEmpty {
            if src.lowercased().contains(".m3u8"), let directHls = URL(string: src) {
                return directHls
            }
            if src.hasPrefix("http://") || src.hasPrefix("https://") {
                var comps = URLComponents(string: "\(base)/api/radio/stream")
                comps?.queryItems = [URLQueryItem(name: "url", value: src)]
                return comps?.url
            }
            if src.hasPrefix("/api/radio/stream") {
                return URL(string: "\(base)\(src)")
            }
        }

        // Hochgeladene lokale Server-Audiodateien sowie Podcast-Folgen über ihren Server-Endpunkt abspielen
        if !track.isLive, let src = track.sourceUrl, !src.isEmpty {
            if src.hasPrefix("/api/files/audio/") || src.hasPrefix("/api/podcasts/stream") {
                return URL(string: "\(base)\(src)")
            }
            if track.album == "Podcast", src.hasPrefix("http://") || src.hasPrefix("https://") {
                var comps = URLComponents(string: "\(base)/api/podcasts/stream")
                comps?.queryItems = [URLQueryItem(name: "url", value: src)]
                return comps?.url
            }
        }

        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedId = track.id.addingPercentEncoding(withAllowedCharacters: allowed) ?? track.id
        guard var components = URLComponents(string: "\(base)/api/stream/\(encodedId)") else {
            return nil
        }

        var items: [URLQueryItem] = [
            URLQueryItem(name: "title", value: track.title),
            URLQueryItem(name: "artist", value: track.artist)
        ]
        if let album = track.album, !album.isEmpty {
            items.append(URLQueryItem(name: "album", value: album))
        }
        if let cover = track.coverUrl, !cover.isEmpty {
            items.append(URLQueryItem(name: "cover", value: cover))
            items.append(URLQueryItem(name: "cover_url", value: cover))
        }
        if track.durationSeconds > 0 {
            items.append(URLQueryItem(name: "duration", value: "\(track.durationSeconds)"))
        }
        let effectiveQuality = qualityOverride ?? PortNetworkFirewall.shared.effectiveAudioQuality
        if !effectiveQuality.isEmpty {
            items.append(URLQueryItem(name: "quality", value: effectiveQuality))
        }
        components.queryItems = items
        return components.url
    }

    /// Wärmt den Stream-Resolver & Server-Disk-Cache für nachfolgende Queue-Titel im Voraus auf.
    public func prefetchStream(for track: Track, serverURL: String) {
        guard !track.isLive,
              !track.isDeviceLocal,
              !serverURL.isEmpty,
              PortNetworkFirewall.shared.allowsOnlineRequests,
              !PortNetworkFirewall.shared.isDataSaverActive else {
            return
        }
        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedId = track.id.addingPercentEncoding(withAllowedCharacters: allowed) ?? track.id
        guard var comps = URLComponents(string: "\(base)/api/stream/\(encodedId)/prefetch") else { return }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "title", value: track.title),
            URLQueryItem(name: "artist", value: track.artist)
        ]
        if let album = track.album, !album.isEmpty {
            items.append(URLQueryItem(name: "album", value: album))
        }
        let effectiveQuality = PortNetworkFirewall.shared.effectiveAudioQuality
        items.append(URLQueryItem(name: "quality", value: effectiveQuality))
        comps.queryItems = items
        guard let url = comps.url else { return }

        let trackId = track.id
        let sess = self.session
        Task.detached(priority: .utility) {
            let (shouldPrefetch, token): (Bool, String?) = await MainActor.run {
                let offline = SessionManager.shared.isOfflineMode
                let downloaded = OfflineDownloadManager.shared.localAudioFileURL(for: trackId) != nil
                return (!offline && !downloaded, SessionManager.shared.currentToken)
            }
            guard shouldPrefetch else { return }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 8.0
            req.setValue("PortMusic-iOS", forHTTPHeaderField: "User-Agent")
            req.setValue("iPhone", forHTTPHeaderField: "X-Device-Model")
            if let tok = token, !tok.isEmpty {
                req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                req.setValue(tok, forHTTPHeaderField: "x-session-token")
            }
            _ = try? await sess.data(for: req)
        }
    }

    // MARK: - Fetch Home Discovery Shelves
    public func fetchHomeDiscovery(serverURL: String, token: String?) async -> DiscoveryHomeResponse? {
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/discovery/home") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            let decoded = try JSONDecoder().decode(DiscoveryHomeResponse.self, from: data)
            return decoded
        } catch {
            print("MusicService.fetchHomeDiscovery error: \(error)")
            return nil
        }
    }

    // MARK: - Online Search
    public func search(query: String, serverURL: String, token: String?) async -> [Track] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let base = cleanURL(serverURL)
        guard var components = URLComponents(string: "\(base)/api/discovery/search") else {
            return []
        }
        components.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20.0
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return []
            }
            if let decoded = try? JSONDecoder().decode(DiscoverySearchResponse.self, from: data) {
                return decoded.tracks?.map { $0.toTrack() } ?? []
            }
            if let trackList = try? JSONDecoder().decode([DiscoveryTrack].self, from: data) {
                return trackList.map { $0.toTrack() }
            }
            return []
        } catch {
            print("MusicService.search error: \(error)")
            return []
        }
    }

    // MARK: - Discovery Full Search (/api/discovery/search?q={query})
    public func fetchDiscoverySearch(query: String, serverURL: String, token: String?) async -> DiscoverySearchResponse? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let base = cleanURL(serverURL)
        guard var components = URLComponents(string: "\(base)/api/discovery/search") else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20.0
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return try JSONDecoder().decode(DiscoverySearchResponse.self, from: data)
        } catch {
            print("MusicService.fetchDiscoverySearch error: \(error)")
            return nil
        }
    }

    // MARK: - Online Artist Discovery (/api/discovery/artist/:name)
    public func cachedArtist(name: String) -> DiscoveryArtistDetailData? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty,
              let data = UserDefaults.standard.data(forKey: artistCacheStorageKey),
              let dict = try? JSONDecoder().decode([String: DiscoveryArtistDetailData].self, from: data) else {
            return nil
        }
        return dict[key]
    }

    private func persistCachedArtist(_ artist: DiscoveryArtistDetailData, lookupKey: String) {
        var dict: [String: DiscoveryArtistDetailData] = [:]
        if let data = UserDefaults.standard.data(forKey: artistCacheStorageKey),
           let existing = try? JSONDecoder().decode([String: DiscoveryArtistDetailData].self, from: data) {
            dict = existing
        }
        let cleanLookup = lookupKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let canonicalKey = artist.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !cleanLookup.isEmpty { dict[cleanLookup] = artist }
        if !canonicalKey.isEmpty { dict[canonicalKey] = artist }
        if dict.count > 20 {
            let trimmedKeys = Array(dict.keys.prefix(15))
            var compact: [String: DiscoveryArtistDetailData] = [:]
            for k in trimmedKeys { compact[k] = dict[k] }
            if !cleanLookup.isEmpty { compact[cleanLookup] = artist }
            if !canonicalKey.isEmpty { compact[canonicalKey] = artist }
            dict = compact
        }
        if let encoded = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(encoded, forKey: artistCacheStorageKey)
        }
    }

    private static func extractPrimaryArtistName(_ raw: String) -> String {
        var working = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            "\\s+(?:feat\\.?|ft\\.?|featuring|mit|with)\\s+.*$",
            "\\s*[,;]\\s+.*$",
            "\\s+[x×]\\s+.*$",
            "\\s+/\\s+.*$"
        ]
        for pat in patterns {
            working = working.replacingOccurrences(of: pat, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return working.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func performSingleArtistFetch(target: String, base: String, token: String?) async -> DiscoveryArtistDetailData? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedName = target.addingPercentEncoding(withAllowedCharacters: allowed) ?? target
        guard let url = URL(string: "\(base)/api/discovery/artist/\(encodedName)") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 22.0
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            if let envelope = try? JSONDecoder().decode(DiscoveryArtistResponse.self, from: data),
               let artist = envelope.artist {
                return artist
            }
            if let direct = try? JSONDecoder().decode(DiscoveryArtistDetailData.self, from: data) {
                return direct
            }
            return nil
        } catch {
            print("MusicService.fetchArtist error: \(error)")
            return nil
        }
    }

    public func fetchArtist(
        name: String,
        serverURL: String,
        token: String?,
        useMemoryCache: Bool = false
    ) async -> DiscoveryArtistDetailData? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return cachedArtist(name: trimmed)
        }

        let base = cleanURL(serverURL)
        let cacheKey = "\(base)|\(trimmed.lowercased())"
        let fetched = await readCoordinator.runArtist(key: cacheKey, useMemoryCache: useMemoryCache) { [weak self] in
            guard let self else { return nil }
            if let exact = await self.performSingleArtistFetch(target: trimmed, base: base, token: token) {
                self.persistCachedArtist(exact, lookupKey: trimmed)
                return exact
            }

            // Kollaborationen ("Artist A, Artist B" / "Artist A feat. B") auf Hauptkuenstler aufloesen
            let primary = Self.extractPrimaryArtistName(trimmed)
            if !primary.isEmpty, primary.lowercased() != trimmed.lowercased(),
               let fallback = await self.performSingleArtistFetch(target: primary, base: base, token: token) {
                self.persistCachedArtist(fallback, lookupKey: trimmed)
                return fallback
            }

            // Letzter Versuch bei Band-/Collab-Trenner "&" falls volle Schreibweise nichts ergab
            if let ampIdx = trimmed.range(of: " & ") {
                let beforeAmp = String(trimmed[..<ampIdx.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !beforeAmp.isEmpty,
                   let ampArtist = await self.performSingleArtistFetch(target: beforeAmp, base: base, token: token) {
                    self.persistCachedArtist(ampArtist, lookupKey: trimmed)
                    return ampArtist
                }
            }
            return nil
        }

        return fetched ?? cachedArtist(name: trimmed)
    }

    public func fetchArtistTracks(name: String, serverURL: String, token: String?) async -> [DiscoveryArtistTrackItem] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let candidates = [trimmed, Self.extractPrimaryArtistName(trimmed)].filter { !$0.isEmpty }
        var tried = Set<String>()

        for cand in candidates {
            let key = cand.lowercased()
            if tried.contains(key) { continue }
            tried.insert(key)

            let encoded = cand.addingPercentEncoding(withAllowedCharacters: allowed) ?? cand
            guard let url = URL(string: "\(base)/api/discovery/artist/\(encoded)/tracks") else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 22.0
            if let tok = token, !tok.isEmpty {
                request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                request.setValue(tok, forHTTPHeaderField: "x-session-token")
            }

            if let (data, response) = try? await discoverySession.data(for: request),
               let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(DiscoveryArtistTracksResponse.self, from: data),
               let list = decoded.tracks, !list.isEmpty {
                return list
            }
        }
        return []
    }

    public func lookupArtistImagesBatch(names: [String], serverURL: String, token: String?) async -> [String: String] {
        let cleanNames = Array(Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).prefix(60)
        guard !cleanNames.isEmpty else { return [:] }
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/artists/lookup-batch") else { return [:] }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["names": Array(cleanNames)])

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
                return [:]
            }
            var result: [String: String] = [:]
            for (key, obj) in json {
                if let img = obj["image"] as? String, !img.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result[key.lowercased()] = img
                }
            }
            return result
        } catch {
            return [:]
        }
    }

    public func syncSavedAlbumState(
        albumTitle: String,
        artistName: String,
        coverUrl: String?,
        isSaved: Bool,
        serverURL: String,
        token: String?
    ) async {
        let titleClean = albumTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let artistClean = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !titleClean.isEmpty else { return }
        let compositeKey = "\(titleClean)::\(artistClean)"

        let base = cleanURL(serverURL)
        guard let getUrl = URL(string: "\(base)/api/state"),
              let tok = token, !tok.isEmpty else { return }

        var getReq = URLRequest(url: getUrl)
        getReq.httpMethod = "GET"
        getReq.timeoutInterval = 6.0
        getReq.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        getReq.setValue(tok, forHTTPHeaderField: "x-session-token")

        guard let (data, resp) = try? await session.data(for: getReq),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        var libState = (json["libraryState"] as? [String: Any]) ?? [:]
        var savedAlbums = (libState["savedAlbums"] as? [String]) ?? []
        var albumCovers = (libState["albumCovers"] as? [String: String]) ?? [:]

        if isSaved {
            if !savedAlbums.contains(where: { $0.lowercased() == compositeKey.lowercased() }) {
                savedAlbums.append(compositeKey)
            }
            if let cov = coverUrl, !cov.isEmpty {
                albumCovers[compositeKey] = cov
            }
        } else {
            savedAlbums.removeAll {
                $0.lowercased() == compositeKey.lowercased()
                || $0.lowercased() == titleClean.lowercased()
            }
        }
        libState["savedAlbums"] = savedAlbums
        if !albumCovers.isEmpty { libState["albumCovers"] = albumCovers }

        var payload: [String: Any] = [
            "playlists": [],
            "folders": [],
            "favorites": [],
            "libraryState": libState
        ]
        if let bookmarks = json["audiobookBookmarks"] { payload["audiobookBookmarks"] = bookmarks }
        if let ignored = json["ignoredDuplicatePairs"] { payload["ignoredDuplicatePairs"] = ignored }

        var putReq = URLRequest(url: getUrl)
        putReq.httpMethod = "PUT"
        putReq.timeoutInterval = 8.0
        putReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        putReq.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        putReq.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        putReq.setValue(tok, forHTTPHeaderField: "x-session-token")
        putReq.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await session.data(for: putReq)
        await readCoordinator.invalidateState()
    }

    // MARK: - Podcasts API (/api/podcasts/*)
    public func cachedPodcastCharts(genre: Int? = nil) -> [PodcastItem] {
        let key = genre.map { "genre_\($0)" } ?? "all"
        guard let data = UserDefaults.standard.data(forKey: podcastChartsCacheKey),
              let dict = try? JSONDecoder().decode([String: [PodcastItem]].self, from: data),
              let list = dict[key] else {
            return []
        }
        return list
    }

    private func persistPodcastCharts(_ list: [PodcastItem], genre: Int?) {
        let key = genre.map { "genre_\($0)" } ?? "all"
        var dict: [String: [PodcastItem]] = [:]
        if let data = UserDefaults.standard.data(forKey: podcastChartsCacheKey),
           let existing = try? JSONDecoder().decode([String: [PodcastItem]].self, from: data) {
            dict = existing
        }
        dict[key] = list
        if let encoded = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(encoded, forKey: podcastChartsCacheKey)
        }
    }

    public func cachedPodcastFeed(id: String? = nil, feedUrl: String? = nil) -> PodcastFeedDetail? {
        guard let data = UserDefaults.standard.data(forKey: podcastFeedCacheKey),
              let dict = try? JSONDecoder().decode([String: PodcastFeedDetail].self, from: data) else {
            return nil
        }
        if let fUrl = feedUrl?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !fUrl.isEmpty, let found = dict[fUrl] {
            return found
        }
        if let pId = id?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !pId.isEmpty, let found = dict[pId] {
            return found
        }
        return nil
    }

    private func persistPodcastFeed(_ detail: PodcastFeedDetail, id: String?, feedUrl: String?) {
        var dict: [String: PodcastFeedDetail] = [:]
        if let data = UserDefaults.standard.data(forKey: podcastFeedCacheKey),
           let existing = try? JSONDecoder().decode([String: PodcastFeedDetail].self, from: data) {
            dict = existing
        }
        let keys = [
            id?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            feedUrl?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            detail.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            detail.feedUrl.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        ].compactMap { $0 }.filter { !$0.isEmpty }
        for k in keys {
            dict[k] = detail
        }
        if dict.count > 30 {
            let keepKeys = Array(dict.keys.prefix(20))
            var compact: [String: PodcastFeedDetail] = [:]
            for k in keepKeys { compact[k] = dict[k] }
            for k in keys { compact[k] = detail }
            dict = compact
        }
        if let encoded = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(encoded, forKey: podcastFeedCacheKey)
        }
    }

    public func fetchPodcastCharts(genre: Int? = nil, limit: Int = 25, serverURL: String, token: String?) async -> [PodcastItem] {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return cachedPodcastCharts(genre: genre)
        }
        let base = cleanURL(serverURL)
        guard var comps = URLComponents(string: "\(base)/api/podcasts/charts") else {
            return cachedPodcastCharts(genre: genre)
        }
        var qItems = [
            URLQueryItem(name: "country", value: "de"),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]
        if let g = genre {
            qItems.append(URLQueryItem(name: "genre", value: "\(g)"))
        }
        comps.queryItems = qItems
        guard let url = comps.url else { return cachedPodcastCharts(genre: genre) }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12.0
        if let tok = token, !tok.isEmpty {
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.setValue(tok, forHTTPHeaderField: "x-session-token")
        }
        guard let (data, resp) = try? await discoverySession.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let wrapper = try? JSONDecoder().decode(PodcastChartsListResponse.self, from: data),
              let results = wrapper.results else {
            return cachedPodcastCharts(genre: genre)
        }
        if !results.isEmpty {
            persistPodcastCharts(results, genre: genre)
        }
        return results
    }

    public func searchPodcasts(query: String, serverURL: String, token: String?) async -> [PodcastItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return []
        }
        let base = cleanURL(serverURL)
        guard var comps = URLComponents(string: "\(base)/api/podcasts/search") else { return [] }
        comps.queryItems = [URLQueryItem(name: "q", value: trimmed), URLQueryItem(name: "country", value: "DE")]
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 12.0
        if let tok = token, !tok.isEmpty {
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.setValue(tok, forHTTPHeaderField: "x-session-token")
        }
        guard let (data, resp) = try? await discoverySession.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let wrapper = try? JSONDecoder().decode(PodcastChartsListResponse.self, from: data) else {
            return []
        }
        return wrapper.results ?? []
    }

    public func resolvePodcastURL(url inputUrl: String, serverURL: String, token: String?) async -> PodcastResolveResult? {
        let trimmed = inputUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = cleanURL(serverURL)
        guard var comps = URLComponents(string: "\(base)/api/podcasts/resolve") else { return nil }
        comps.queryItems = [URLQueryItem(name: "url", value: trimmed)]
        guard let url = comps.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 14.0
        if let tok = token, !tok.isEmpty {
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.setValue(tok, forHTTPHeaderField: "x-session-token")
        }
        guard let (data, resp) = try? await discoverySession.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }
        return try? JSONDecoder().decode(PodcastResolveResult.self, from: data)
    }

    public func fetchPodcastFeed(id: String? = nil, feedUrl: String? = nil, serverURL: String, token: String?) async -> PodcastFeedDetail? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return cachedPodcastFeed(id: id, feedUrl: feedUrl)
        }
        let base = cleanURL(serverURL)
        guard var comps = URLComponents(string: "\(base)/api/podcasts/feed") else {
            return cachedPodcastFeed(id: id, feedUrl: feedUrl)
        }
        if let fUrl = feedUrl, !fUrl.isEmpty {
            comps.queryItems = [URLQueryItem(name: "url", value: fUrl)]
        } else if let pId = id, !pId.isEmpty {
            comps.queryItems = [URLQueryItem(name: "id", value: pId)]
        } else {
            return cachedPodcastFeed(id: id, feedUrl: feedUrl)
        }
        guard let url = comps.url else { return cachedPodcastFeed(id: id, feedUrl: feedUrl) }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 18.0
        if let tok = token, !tok.isEmpty {
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.setValue(tok, forHTTPHeaderField: "x-session-token")
        }
        guard let (data, resp) = try? await discoverySession.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let detail = try? JSONDecoder().decode(PodcastFeedDetail.self, from: data) else {
            return cachedPodcastFeed(id: id, feedUrl: feedUrl)
        }
        persistPodcastFeed(detail, id: id, feedUrl: feedUrl)
        return detail
    }

    public func syncSavedArtistState(artistName: String, isSaved: Bool, serverURL: String, token: String?) async {
        let trimmed = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let base = cleanURL(serverURL)
        guard let getUrl = URL(string: "\(base)/api/state"),
              let tok = token, !tok.isEmpty else { return }

        var getReq = URLRequest(url: getUrl)
        getReq.httpMethod = "GET"
        getReq.timeoutInterval = 6.0
        getReq.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        getReq.setValue(tok, forHTTPHeaderField: "x-session-token")

        guard let (data, resp) = try? await session.data(for: getReq),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        var libState = (json["libraryState"] as? [String: Any]) ?? [:]
        var savedArtists = (libState["savedArtists"] as? [String]) ?? []
        if isSaved {
            if !savedArtists.contains(where: { $0.lowercased() == trimmed.lowercased() }) {
                savedArtists.append(trimmed)
            }
        } else {
            savedArtists.removeAll { $0.lowercased() == trimmed.lowercased() }
        }
        libState["savedArtists"] = savedArtists

        var payload: [String: Any] = [
            "playlists": [],
            "folders": [],
            "favorites": [],
            "libraryState": libState
        ]
        if let bookmarks = json["audiobookBookmarks"] {
            payload["audiobookBookmarks"] = bookmarks
        }
        if let ignored = json["ignoredDuplicatePairs"] {
            payload["ignoredDuplicatePairs"] = ignored
        }

        var putReq = URLRequest(url: getUrl)
        putReq.httpMethod = "PUT"
        putReq.timeoutInterval = 8.0
        putReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        putReq.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        putReq.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        putReq.setValue(tok, forHTTPHeaderField: "x-session-token")
        putReq.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await session.data(for: putReq)
        await readCoordinator.invalidateState()
    }

    // MARK: - Online Album Discovery (/api/discovery/album/:id)
    public func fetchAlbum(
        id: String,
        serverURL: String,
        token: String?,
        useMemoryCache: Bool = false
    ) async -> DiscoveryAlbumDetailData? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedId = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmed
        guard let url = URL(string: "\(base)/api/discovery/album/\(encodedId)") else {
            return nil
        }

        let cacheKey = "\(base)|\(trimmed)"
        return await readCoordinator.runAlbum(key: cacheKey, useMemoryCache: useMemoryCache) { [weak self] in
            guard let self else { return nil }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 20.0
            if let tok = token, !tok.isEmpty {
                request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                request.setValue(tok, forHTTPHeaderField: "x-session-token")
            }

            do {
                let (data, response) = try await self.discoverySession.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return nil
                }
                if let envelope = try? JSONDecoder().decode(DiscoveryAlbumResponse.self, from: data),
                   let album = envelope.album {
                    return album
                }
                if let direct = try? JSONDecoder().decode(DiscoveryAlbumDetailData.self, from: data) {
                    return direct
                }
                return nil
            } catch {
                print("MusicService.fetchAlbum error: \(error)")
                return nil
            }
        }
    }

    // MARK: - Search History Sync (/api/user-settings/search-history)
    public func fetchSearchHistory(serverURL: String, token: String?) async -> [String] {
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/user-settings/search-history") else {
            return []
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20.0
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return []
            }
            if let decoded = try? JSONDecoder().decode([String].self, from: data) {
                return decoded
            }
            return []
        } catch {
            return []
        }
    }

    public func saveSearchHistory(_ history: [String], serverURL: String, token: String?) async {
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/user-settings/search-history") else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        }

        let cleanList = Array(history.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(30))
        guard let bodyData = try? JSONEncoder().encode(cleanList) else { return }
        request.httpBody = bodyData

        do {
            _ = try await session.data(for: request)
        } catch {
            // Silently handle network errors
        }
    }

    // MARK: - Apple Music Browse Categories (/api/categories)
    public func fetchCategories(serverURL: String) async -> [BrowseCategoryItem] {
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/categories") else {
            return BrowseCategoryItem.defaultCategories
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return BrowseCategoryItem.defaultCategories
            }
            let decoded = try JSONDecoder().decode([BrowseCategoryItem].self, from: data)
            let cleaned = decoded.filter { !$0.title.contains("3D") && $0.id != "1564180390" }
            return cleaned.isEmpty ? BrowseCategoryItem.defaultCategories : cleaned
        } catch {
            return BrowseCategoryItem.defaultCategories
        }
    }

    // MARK: - Category Detail (/api/category/:id) mit Offline-Cache
    private let categoryDetailCacheKey = "port_music_category_detail_cache_v1"

    public func cachedCategoryDetail(id: String) -> AppleCategoryDetailData? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty,
              let data = UserDefaults.standard.data(forKey: categoryDetailCacheKey),
              let dict = try? JSONDecoder().decode([String: AppleCategoryDetailData].self, from: data) else {
            return nil
        }
        return dict[key]
    }

    private func persistCategoryDetail(_ detail: AppleCategoryDetailData, for id: String) {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return }
        var dict: [String: AppleCategoryDetailData] = [:]
        if let data = UserDefaults.standard.data(forKey: categoryDetailCacheKey),
           let existing = try? JSONDecoder().decode([String: AppleCategoryDetailData].self, from: data) {
            dict = existing
        }
        dict[key] = detail
        if dict.count > 25 {
            let keep = Array(dict.keys.prefix(15))
            var trimmed: [String: AppleCategoryDetailData] = [:]
            for k in keep { trimmed[k] = dict[k] }
            trimmed[key] = detail
            dict = trimmed
        }
        if let encoded = try? JSONEncoder().encode(dict) {
            UserDefaults.standard.set(encoded, forKey: categoryDetailCacheKey)
        }
    }

    public func fetchCategoryDetail(id: String, serverURL: String, token: String?) async -> AppleCategoryDetailData? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return cachedCategoryDetail(id: id)
        }
        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        guard let encoded = id.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "\(base)/api/category/\(encoded)") else {
            return cachedCategoryDetail(id: id)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20.0
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return cachedCategoryDetail(id: id)
            }
            let decoded = try JSONDecoder().decode(AppleCategoryDetailData.self, from: data)
            persistCategoryDetail(decoded, for: id)
            return decoded
        } catch {
            return cachedCategoryDetail(id: id)
        }
    }

    // MARK: - Device Identifier for Sync
    // Einheitlich mit AuthService.deviceId ("pm-ios-..."), damit Server-Device-Liste und /api/stats exakt matchen.
    public var currentDeviceId: String {
        return AuthService.shared.deviceId
    }

    // MARK: - Universal Track Parser from JSON (Stats & History Resilient)
    public func parseTracksFromAnyJSON(data: Data) -> [Track] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var results: [Track] = []

        // Case 1: /api/stats -> { "currentDeviceId": "...", "devices": [ { "history": [ { "track": {...}, "timestamp": ... } ] } ] }
        if let dict = json as? [String: Any], let devices = dict["devices"] as? [[String: Any]] {
            var allEntries: [(track: Track, timestamp: Int64)] = []
            for dev in devices {
                if let hist = dev["history"] as? [[String: Any]] {
                    for item in hist {
                        let ts = (item["timestamp"] as? NSNumber)?.int64Value ?? 0
                        if let isQual = item["isQualifiedPlay"] as? Bool, !isQual { continue }
                        if let durList = (item["durationListened"] as? NSNumber)?.doubleValue, durList < 30.0 { continue }
                        if let tDict = item["track"] as? [String: Any] {
                            let itemLive = (tDict["isLive"] as? Bool) ?? (tDict["is_live"] as? Bool) ?? false
                            if itemLive { continue }
                            if let track = trackFromDictionary(tDict) {
                                allEntries.append((track, ts))
                            }
                        }
                    }
                }
            }
            allEntries.sort { $0.timestamp > $1.timestamp }
            var seen = Set<String>()
            for entry in allEntries {
                if !seen.contains(entry.track.id) {
                    seen.insert(entry.track.id)
                    results.append(entry.track)
                }
            }
            if !results.isEmpty { return results }
        }

        // Case 2: Object containing tracks array e.g. { "tracks": [ ... ] } or { "data": [ ... ] }
        if let dict = json as? [String: Any] {
            let rawList = (dict["tracks"] as? [[String: Any]]) ?? (dict["data"] as? [[String: Any]])
            if let list = rawList {
                var seen = Set<String>()
                for item in list {
                    if let track = trackFromDictionary(item) {
                        if !seen.contains(track.id) {
                            seen.insert(track.id)
                            results.append(track)
                        }
                    }
                }
                if !results.isEmpty { return results }
            }
        }

        // Case 3: /api/history -> Array of { id: ..., track: { ... }, played_at: ... }
        if let arr = json as? [[String: Any]] {
            var seen = Set<String>()
            for item in arr {
                if let tDict = item["track"] as? [String: Any], let track = trackFromDictionary(tDict) {
                    if !seen.contains(track.id) {
                        seen.insert(track.id)
                        results.append(track)
                    }
                } else if let track = trackFromDictionary(item) {
                    // Case 4: Direct array of tracks
                    if !seen.contains(track.id) {
                        seen.insert(track.id)
                        results.append(track)
                    }
                }
            }
        }
        return results
    }

    private func trackFromDictionary(_ dict: [String: Any]) -> Track? {
        guard let id = (dict["id"] as? String) ?? (dict["trackId"] as? String), !id.isEmpty,
              let title = dict["title"] as? String, !title.isEmpty else {
            return nil
        }
        let artist = (dict["artist"] as? String) ?? "Unbekannt"
        let album = dict["album"] as? String
        let cover = (dict["cover"] as? String) ?? (dict["cover_url"] as? String) ?? (dict["artworkUrl"] as? String)

        var durSec: Double = 0.0
        var durStr = "0:00"
        if let dNum = dict["duration"] as? NSNumber {
            durSec = dNum.doubleValue
            let m = Int(durSec) / 60
            let s = Int(durSec) % 60
            durStr = String(format: "%d:%02d", m, s)
        } else if let dStr = dict["duration"] as? String {
            durStr = dStr
            let parts = dStr.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2 { durSec = parts[0] * 60 + parts[1] }
            else if parts.count == 3 { durSec = parts[0] * 3600 + parts[1] * 60 + parts[2] }
        }
        if let dsNum = dict["durationSeconds"] as? NSNumber, durSec == 0 {
            durSec = dsNum.doubleValue
        }

        let sourceUrl = (dict["sourceUrl"] as? String) ?? (dict["source_url"] as? String)
        let genre = dict["genre"] as? String
        let releaseYear = (dict["releaseYear"] as? Int) ?? (dict["release_year"] as? Int)
        let mediaType = (dict["mediaType"] as? String) ?? (dict["media_type"] as? String)
        let artists = dict["artists"] as? [String]

        return Track(
            id: id,
            title: title,
            artist: artist,
            artists: artists,
            album: album,
            duration: durStr,
            durationSeconds: durSec,
            coverUrl: cover,
            isLive: false,
            isExplicit: (dict["is_explicit"] as? Bool) ?? (dict["isExplicit"] as? Bool) ?? false,
            sourceUrl: sourceUrl,
            genre: genre,
            releaseYear: releaseYear,
            mediaType: mediaType
        )
    }

    // MARK: - Fetch Listening Summary & History (/api/stats/summary + Fallback)
    public func fetchStatsSummary(
        range: String = "30d",
        deviceId: String? = nil,
        includeSkips: Bool = false,
        serverURL: String,
        token: String?,
        forceRefresh: Bool = false
    ) async -> StatsSummaryResponse? {
        let base = cleanURL(serverURL)
        guard !base.isEmpty, let tok = token, !tok.isEmpty else { return nil }
        guard var comps = URLComponents(string: "\(base)/api/stats/summary") else { return nil }
        let tzOffsetMin = TimeZone.current.secondsFromGMT() / 60
        var qItems: [URLQueryItem] = [
            URLQueryItem(name: "range", value: range),
            URLQueryItem(name: "includeSkips", value: includeSkips ? "true" : "false"),
            URLQueryItem(name: "tzOffsetMin", value: String(tzOffsetMin))
        ]
        if let dev = deviceId, !dev.isEmpty, dev != "general" {
            qItems.append(URLQueryItem(name: "deviceId", value: dev))
        }
        comps.queryItems = qItems
        guard let url = comps.url else { return nil }

        let cacheKey = "\(url.absoluteString)|\(tok)"
        return await readCoordinator.runStatsSummary(key: cacheKey, forceRefresh: forceRefresh) { [weak self] in
            guard let self else { return nil }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue(self.currentDeviceId, forHTTPHeaderField: "X-Device-ID")
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")

            do {
                let (data, response) = try await self.session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return nil
                }
                return try JSONDecoder().decode(StatsSummaryResponse.self, from: data)
            } catch {
                return nil
            }
        }
    }

    public func fetchStats(serverURL: String, token: String?) async -> [Track] {
        if let summary = await fetchStatsSummary(range: "30d", includeSkips: false, serverURL: serverURL, token: token) {
            var seen = Set<String>()
            var qualifiedTracks: [Track] = []
            for ev in summary.recentHistory where ev.isQualifiedPlay && ev.listenedSec >= 30.0 && !ev.trackId.hasPrefix("radio_") {
                if seen.insert(ev.trackId).inserted {
                    qualifiedTracks.append(ev.toTrack())
                }
            }
            if !qualifiedTracks.isEmpty {
                return qualifiedTracks
            }
        }

        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/stats") else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return []
            }
            return parseTracksFromAnyJSON(data: data)
        } catch {
            return []
        }
    }

    public func fetchHistory(serverURL: String, token: String?) async -> [Track] {
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/history") else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return []
            }
            return parseTracksFromAnyJSON(data: data)
        } catch {
            return []
        }
    }

    public func fetchStatsAndHistory(serverURL: String, token: String?) async -> [Track] {
        // Bevorzugt qualifizierte Wiedergaben (>= 30s, ohne Radio) ueber /api/stats/summary
        if let summary = await fetchStatsSummary(range: "30d", includeSkips: false, serverURL: serverURL, token: token) {
            var combined: [Track] = []
            var seen = Set<String>()
            for ev in summary.recentHistory where ev.isQualifiedPlay && ev.listenedSec >= 30.0 && !ev.trackId.hasPrefix("radio_") {
                if seen.insert(ev.trackId).inserted {
                    combined.append(ev.toTrack())
                }
            }
            if !combined.isEmpty {
                return combined
            }
        }

        async let statsFetch = fetchStats(serverURL: serverURL, token: token)
        async let historyFetch = fetchHistory(serverURL: serverURL, token: token)
        let (statsTracks, histTracks) = await (statsFetch, historyFetch)

        var combined: [Track] = []
        var seen = Set<String>()

        for t in statsTracks where !t.isLive {
            if seen.insert(t.id).inserted {
                combined.append(t)
            }
        }
        for t in histTracks where !t.isLive {
            if seen.insert(t.id).inserted {
                combined.append(t)
            }
        }
        return combined
    }

    // MARK: - Search Click Telemetry & Personal Suggestions
    public func fetchSearchSuggestions(serverURL: String, token: String?) async -> SearchSuggestionsResponse? {
        let base = cleanURL(serverURL)
        guard !base.isEmpty, let tok = token, !tok.isEmpty else { return nil }
        guard let url = URL(string: "\(base)/api/search/suggestions") else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        request.setValue(tok, forHTTPHeaderField: "x-session-token")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return try JSONDecoder().decode(SearchSuggestionsResponse.self, from: data)
        } catch {
            return nil
        }
    }

    public func postSearchClickEvent(
        query: String,
        resultCount: Int? = nil,
        track: Track,
        serverURL: String,
        token: String?
    ) async {
        let cleanQ = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleanURL(serverURL)
        guard !cleanQ.isEmpty, !base.isEmpty, let tok = token, !tok.isEmpty else { return }
        guard let url = URL(string: "\(base)/api/search/click") else { return }

        var body: [String: Any] = [
            "query": cleanQ,
            "clickedTrackId": track.id,
            "clickedArtist": track.artist,
            "clickedTitle": track.title
        ]
        if let rc = resultCount {
            body["resultCount"] = rc
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        request.setValue(tok, forHTTPHeaderField: "x-session-token")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await session.data(for: request)
    }

    // MARK: - Incremental Listening Event Ledger Queue (/api/stats/events + /api/playback)

    private struct LocalListenTrackSnapshot: Codable {
        let id: String
        let title: String
        let artist: String
        let album: String?
        let cover: String
        let duration: String
        let durationSeconds: Double
    }

    private struct LocalListenEntry: Codable {
        let trackId: String
        let track: LocalListenTrackSnapshot
        let timestamp: Int64
        var durationListened: Double
    }

    private struct LocalListeningStatsState: Codable {
        var history: [LocalListenEntry]
        var totalListenTime: Double
        var pendingSync: Bool
        var hydratedFromServer: Bool
    }

    private static func sanitizeStatsCoverUrl(_ raw: String?) -> String {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return ""
        }
        let lower = trimmed.lowercased()
        if lower.contains("default-cover")
            || lower.hasPrefix("file:")
            || lower.hasPrefix("capacitor:")
            || lower.hasPrefix("content:")
            || lower.hasPrefix("ph:")
            || lower.hasPrefix("assets-library:") {
            return ""
        }
        return trimmed
    }

    private func pendingEventsStorageKey(userId: String?) -> String {
        let cleanUid = (userId ?? cachedAnalyticsUserId ?? "active").trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = cleanUid.isEmpty ? "active" : cleanUid
        return "\(pendingListeningEventsKeyPrefix):\(suffix)"
    }

    private func loadPendingEventsLocked(userId: String?) -> [ListeningEventPayload] {
        let key = pendingEventsStorageKey(userId: userId)
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([ListeningEventPayload].self, from: data) {
            return decoded
        }
        return []
    }

    private func savePendingEventsLocked(_ events: [ListeningEventPayload], userId: String?) {
        let key = pendingEventsStorageKey(userId: userId)
        if events.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
            return
        }
        if let encoded = try? JSONEncoder().encode(events) {
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }

    private func outcomeRank(_ outcome: String) -> Int {
        switch outcome {
        case "complete", "live": return 4
        case "partial": return 3
        case "skip_mid": return 2
        default: return 1
        }
    }

    private func migrateLegacyStatsIntoPendingLocked(userId: String?) {
        guard let data = UserDefaults.standard.data(forKey: listeningStatsStorageKey),
              let legacy = try? JSONDecoder().decode(LocalListeningStatsState.self, from: data) else {
            return
        }
        var current = loadPendingEventsLocked(userId: userId)
        var byId = Dictionary(current.map { ($0.clientEventId, $0) }, uniquingKeysWith: { first, _ in first })
        let tzMin = TimeZone.current.secondsFromGMT() / 60

        for entry in legacy.history where entry.durationListened >= 2.0 {
            let cid = "ios_legacy_\(entry.trackId)_\(entry.timestamp)"
            let dur = entry.track.durationSeconds
            let outcome: String
            if entry.durationListened >= 30.0 {
                let threshold = dur > 5.0 ? min(dur * 0.8, 240.0) : 240.0
                outcome = (dur > 5.0 && entry.durationListened >= threshold) ? "complete" : "partial"
            } else if entry.durationListened >= 10.0 {
                outcome = "skip_mid"
            } else {
                outcome = "skip_early"
            }
            let payload = ListeningEventPayload(
                clientEventId: cid,
                deviceId: currentDeviceId,
                deviceName: nil,
                mediaType: "track",
                isLive: false,
                trackId: entry.trackId,
                title: entry.track.title,
                artist: entry.track.artist,
                artists: PortArtistParser.split(entry.track.artist),
                album: entry.track.album,
                cover: Self.sanitizeStatsCoverUrl(entry.track.cover),
                genre: nil,
                releaseYear: nil,
                source: "legacy_ios",
                startedAt: entry.timestamp,
                endedAt: entry.timestamp + Int64(entry.durationListened * 1000),
                tzOffsetMin: tzMin,
                trackDurationSec: dur > 0 ? dur : nil,
                listenedSec: (entry.durationListened * 10).rounded() / 10,
                outcome: outcome,
                clientVersion: "ios"
            )
            if let existing = byId[cid] {
                var merged = existing
                merged.listenedSec = max(existing.listenedSec, payload.listenedSec)
                if outcomeRank(payload.outcome) > outcomeRank(existing.outcome) {
                    merged.outcome = payload.outcome
                }
                byId[cid] = merged
            } else {
                byId[cid] = payload
            }
        }
        current = byId.values.sorted { $0.startedAt < $1.startedAt }
        if current.count > 500 {
            current = Array(current.suffix(500))
        }
        savePendingEventsLocked(current, userId: userId)
        UserDefaults.standard.removeObject(forKey: listeningStatsStorageKey)
    }

    public func resetLocalListeningStats() {
        listeningStatsLock.lock()
        let ud = UserDefaults.standard
        ud.removeObject(forKey: listeningStatsStorageKey)
        for key in ud.dictionaryRepresentation().keys where key.hasPrefix(pendingListeningEventsKeyPrefix) {
            ud.removeObject(forKey: key)
        }
        cachedAnalyticsUserId = nil
        isSyncingListeningStats = false
        listeningStatsLock.unlock()
    }

    public func enqueueListeningEvent(_ event: ListeningEventPayload, userId: String? = nil) {
        guard !event.trackId.hasPrefix(Track.deviceLocalPrefix),
              !event.trackId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              event.listenedSec >= 2.0 else {
            return
        }

        listeningStatsQueue.async { [weak self] in
            guard let self else { return }
            self.listeningStatsLock.lock()
            if let uid = userId, !uid.isEmpty {
                self.cachedAnalyticsUserId = uid
            }
            let targetUid = userId ?? self.cachedAnalyticsUserId
            self.migrateLegacyStatsIntoPendingLocked(userId: targetUid)
            var pending = self.loadPendingEventsLocked(userId: targetUid)

            if let idx = pending.firstIndex(where: { $0.clientEventId == event.clientEventId }) {
                var existing = pending[idx]
                existing.listenedSec = max(existing.listenedSec, event.listenedSec)
                if let nextEnd = event.endedAt {
                    existing.endedAt = max(existing.endedAt ?? nextEnd, nextEnd)
                }
                if let dur = event.trackDurationSec, dur > 0 {
                    existing.trackDurationSec = dur
                }
                if self.outcomeRank(event.outcome) >= self.outcomeRank(existing.outcome) {
                    existing.outcome = event.outcome
                }
                pending[idx] = existing
            } else {
                pending.append(event)
                if pending.count > 500 {
                    pending = Array(pending.suffix(500))
                }
            }
            self.savePendingEventsLocked(pending, userId: targetUid)
            self.listeningStatsLock.unlock()
            Task { await self.readCoordinator.invalidateStats() }
        }
    }

    public func flushPendingListeningEvents(serverURL: String, token: String?, userId: String? = nil) async {
        let base = cleanURL(serverURL)
        guard !base.isEmpty, let tok = token, !tok.isEmpty else { return }

        let (canGoOnline, resolvedUid) = await MainActor.run {
            (
                !SessionManager.shared.isOfflineMode && SessionManager.shared.allowsOnlineRequests,
                SessionManager.shared.currentUser?.id
            )
        }
        guard canGoOnline else { return }
        let targetUid = userId ?? resolvedUid

        let snapshot: [ListeningEventPayload]? = await withCheckedContinuation { cont in
            listeningStatsQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: nil)
                    return
                }
                self.listeningStatsLock.lock()
                if self.isSyncingListeningStats {
                    self.listeningStatsLock.unlock()
                    cont.resume(returning: nil)
                    return
                }
                if let uid = targetUid, !uid.isEmpty {
                    self.cachedAnalyticsUserId = uid
                }
                self.isSyncingListeningStats = true
                self.migrateLegacyStatsIntoPendingLocked(userId: targetUid)
                let snap = self.loadPendingEventsLocked(userId: targetUid)
                self.listeningStatsLock.unlock()
                cont.resume(returning: snap)
            }
        }
        guard let snapshot else { return }

        defer {
            listeningStatsQueue.async { [weak self] in
                guard let self else { return }
                self.listeningStatsLock.lock()
                self.isSyncingListeningStats = false
                self.listeningStatsLock.unlock()
            }
        }

        guard !snapshot.isEmpty, let url = URL(string: "\(base)/api/stats/events") else {
            return
        }

        let devId = currentDeviceId
        let chunkSize = 50
        var idx = 0
        while idx < snapshot.count {
            let end = min(idx + chunkSize, snapshot.count)
            let batch = Array(snapshot[idx..<end])
            idx = end

            struct BatchEnvelope: Encodable {
                let events: [ListeningEventPayload]
            }
            guard let bodyData = try? JSONEncoder().encode(BatchEnvelope(events: batch)) else {
                continue
            }

            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(devId, forHTTPHeaderField: "X-Device-ID")
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.setValue(tok, forHTTPHeaderField: "x-session-token")
            req.httpBody = bodyData

            guard let (_, resp) = try? await session.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) else {
                break
            }

            let acknowledgedIds = Dictionary(batch.map { ($0.clientEventId, $0.listenedSec) }, uniquingKeysWith: { _, latest in latest })
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                listeningStatsQueue.async { [weak self] in
                    guard let self else {
                        cont.resume()
                        return
                    }
                    self.listeningStatsLock.lock()
                    var latest = self.loadPendingEventsLocked(userId: targetUid)
                    latest.removeAll { item in
                        guard let sentSec = acknowledgedIds[item.clientEventId] else { return false }
                        return item.listenedSec <= sentSec + 0.01
                    }
                    self.savePendingEventsLocked(latest, userId: targetUid)
                    self.listeningStatsLock.unlock()
                    cont.resume()
                }
            }
            await readCoordinator.invalidateStats()
        }
    }

    public func syncListeningStatsWithServer(serverURL: String, token: String?) async {
        await flushPendingListeningEvents(serverURL: serverURL, token: token)
    }

    public func reportPlayback(track: Track, serverURL: String, token: String?) async {
        guard !track.isDeviceLocal else { return }
        let base = cleanURL(serverURL)
        let devId = currentDeviceId
        guard !base.isEmpty else { return }

        // Active Session Playback aktualisieren (/api/playback) — ohne Stats-Blob-Upload
        if let playbackURL = URL(string: "\(base)/api/playback") {
            var req = URLRequest(url: playbackURL)
            req.httpMethod = "PUT"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(devId, forHTTPHeaderField: "X-Device-ID")
            if let tok = token, !tok.isEmpty {
                req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                req.setValue(tok, forHTTPHeaderField: "x-session-token")
            }

            var trackDict: [String: Any] = [
                "id": track.id,
                "title": track.title,
                "artist": track.artist,
                "artists": track.resolvedArtists,
                "cover": Self.sanitizeStatsCoverUrl(track.coverUrl),
                "duration": track.duration,
                "durationSeconds": track.durationSeconds,
                "isLive": track.isLive,
                "mediaType": track.isLive ? "radio" : (track.mediaType ?? "track")
            ]
            if let album = track.album, !album.isEmpty {
                trackDict["album"] = album
            }
            if let genre = track.genre, !genre.isEmpty {
                trackDict["genre"] = genre
            }

            let playbackPayload: [String: Any] = [
                "track": trackDict,
                "isPlaying": true,
                "progress": 0
            ]
            if let bodyData = try? JSONSerialization.data(withJSONObject: playbackPayload) {
                req.httpBody = bodyData
                _ = try? await session.data(for: req)
                await readCoordinator.invalidateStats()
            }
        }
    }

    public static func extractPlaylistTrackCovers(from rawTracks: [[String: Any]]) -> [String] {
        var seen = Set<String>()
        var covers: [String] = []
        for track in rawTracks {
            let rawCover = (track["cover_url"] as? String)
                ?? (track["cover"] as? String)
                ?? (track["coverUrl"] as? String)
                ?? ""
            let trimmed = rawCover.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.contains("cover-1."),
                  trimmed != "/default-cover.svg",
                  !trimmed.hasSuffix("/default-cover.svg") else {
                continue
            }
            if seen.insert(trimmed).inserted {
                covers.append(trimmed)
                if covers.count >= 4 { break }
            }
        }
        return covers
    }

    // MARK: - Fetch User Playlists (/api/playlists & /api/state) + Offline Cache
    public func cachedPlaylistsMergedWithOffline() async -> [DiscoveryPlaylist] {
        var cached: [DiscoveryPlaylist] = []
        if let data = UserDefaults.standard.data(forKey: userPlaylistsCacheKey),
           let decoded = try? JSONDecoder().decode([DiscoveryPlaylist].self, from: data) {
            cached = decoded
        }
        return await MainActor.run {
            OfflineDownloadManager.shared.mergeOfflinePlaylists(with: cached)
        }
    }

    private func fetchUserStateData(
        base: String,
        token: String?,
        timeout: TimeInterval = 6.0,
        useDiscoverySession: Bool = false,
        forceRefresh: Bool = false
    ) async -> (data: Data?, serverResponded: Bool, hadTransportError: Bool) {
        let key = "\(base)|\(token ?? "")"
        return await readCoordinator.runStateData(key: key, forceRefresh: forceRefresh) { [weak self] in
            guard let self, let stateUrl = URL(string: "\(base)/api/state") else {
                return (nil, false, false)
            }
            var request = URLRequest(url: stateUrl)
            request.httpMethod = "GET"
            request.timeoutInterval = timeout
            request.setValue(self.currentDeviceId, forHTTPHeaderField: "X-Device-ID")
            if let tok = token, !tok.isEmpty {
                request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                request.setValue(tok, forHTTPHeaderField: "x-session-token")
            }

            let targetSession = useDiscoverySession ? self.discoverySession : self.session
            do {
                let (data, response) = try await targetSession.data(for: request)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    return (data, true, false)
                }
                return (nil, false, false)
            } catch {
                let isCancel = SessionManager.isCancellationError(error)
                return (nil, false, !isCancel)
            }
        }
    }

    public func fetchPlaylists(serverURL: String, token: String?) async -> [DiscoveryPlaylist] {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return await cachedPlaylistsMergedWithOffline()
        }

        let base = cleanURL(serverURL)
        var resultPlaylists: [DiscoveryPlaylist] = []
        var serverResponded = false
        var hadTransportError = false

        // 1. Try /api/playlists
        if let url = URL(string: "\(base)/api/playlists") {
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 5.0
            if let tok = token, !tok.isEmpty {
                request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                request.setValue(tok, forHTTPHeaderField: "x-session-token")
            }

            do {
                let (data, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    serverResponded = true
                    let jsonArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
                    var extraTrackCoversById: [String: [String]] = [:]
                    if let jsonArray {
                        for item in jsonArray {
                            if let id = item["id"] as? String,
                               let rawTracks = item["tracks"] as? [[String: Any]] {
                                let tc = Self.extractPlaylistTrackCovers(from: rawTracks)
                                if !tc.isEmpty {
                                    extraTrackCoversById[id] = tc
                                }
                            }
                        }
                    }

                    if let list = try? JSONDecoder().decode([DiscoveryPlaylist].self, from: data), !list.isEmpty {
                        let enriched = list.map { pl in
                            if pl.trackCovers?.isEmpty != false, let tc = extraTrackCoversById[pl.id] {
                                return DiscoveryPlaylist(
                                    id: pl.id,
                                    title: pl.title,
                                    cover: pl.cover,
                                    nbTracks: pl.nbTracks,
                                    user: pl.user,
                                    folderId: pl.folderId,
                                    trackCovers: tc
                                )
                            }
                            return pl
                        }
                        resultPlaylists.append(contentsOf: enriched)
                    } else if let jsonArray {
                        for item in jsonArray {
                            guard let id = item["id"] as? String else { continue }
                            let title = item["title"] as? String ?? item["name"] as? String ?? "Playlist"
                            let cover = item["cover_url"] as? String ?? item["cover"] as? String ?? ""
                            let user = item["owner_id"] as? String ?? item["user"] as? String
                            let tc = extraTrackCoversById[id]
                            resultPlaylists.append(DiscoveryPlaylist(id: id, title: title, cover: cover, nbTracks: nil, user: user, trackCovers: tc))
                        }
                    }
                }
            } catch {
                hadTransportError = true
            }
        }

        // 2. Also fetch /api/state to enrich track counts & covers (nur wenn noch nicht abgebrochen oder bereits geantwortet)
        if (serverResponded || !hadTransportError) {
            let stateRes = await fetchUserStateData(base: base, token: token, timeout: 5.0)
            if stateRes.serverResponded {
                serverResponded = true
                if let data = stateRes.data,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let pls = json["playlists"] as? [[String: Any]] {
                        var stateMap: [String: (title: String, cover: String, count: Int, owner: String?, folderId: String?, trackCovers: [String])] = [:]
                        for pl in pls {
                            guard let id = pl["id"] as? String else { continue }
                            let title = pl["name"] as? String ?? pl["title"] as? String ?? "Playlist"
                            let cover = pl["cover"] as? String ?? pl["cover_url"] as? String ?? ""
                            let rawTracks = pl["tracks"] as? [[String: Any]] ?? []
                            let tracksCount = rawTracks.isEmpty ? ((pl["tracks"] as? [Any])?.count ?? 0) : rawTracks.count
                            let tc = Self.extractPlaylistTrackCovers(from: rawTracks)
                            let owner = pl["ownerId"] as? String ?? pl["owner_id"] as? String
                            let folderId = pl["folderId"] as? String ?? pl["folder_id"] as? String
                            stateMap[id] = (title, cover, tracksCount, owner, folderId, tc)
                        }

                        if resultPlaylists.isEmpty {
                            for pl in pls {
                                guard let id = pl["id"] as? String, let info = stateMap[id] else { continue }
                                resultPlaylists.append(DiscoveryPlaylist(
                                    id: id,
                                    title: info.title,
                                    cover: info.cover,
                                    nbTracks: info.count,
                                    user: info.owner,
                                    folderId: info.folderId,
                                    trackCovers: info.trackCovers.isEmpty ? nil : info.trackCovers
                                ))
                            }
                        } else {
                            resultPlaylists = resultPlaylists.map { existing in
                                if let info = stateMap[existing.id] {
                                    let mergedTrackCovers: [String]?
                                    if let existingTc = existing.trackCovers, !existingTc.isEmpty {
                                        mergedTrackCovers = existingTc
                                    } else {
                                        mergedTrackCovers = info.trackCovers.isEmpty ? nil : info.trackCovers
                                    }
                                    return DiscoveryPlaylist(
                                        id: existing.id,
                                        title: existing.title,
                                        cover: existing.cover.isEmpty ? info.cover : existing.cover,
                                        nbTracks: existing.nbTracks ?? info.count,
                                        user: existing.user ?? info.owner,
                                        folderId: existing.folderId ?? info.folderId,
                                        trackCovers: mergedTrackCovers
                                    )
                                }
                                return existing
                            }
                        }
                }
            } else if stateRes.hadTransportError {
                hadTransportError = true
            }
        }

        if serverResponded {
            let finalMerged = await MainActor.run {
                SessionManager.shared.setOfflineMode(false)
                return OfflineDownloadManager.shared.mergeOfflinePlaylists(with: resultPlaylists)
            }
            if !resultPlaylists.isEmpty, let encoded = try? JSONEncoder().encode(resultPlaylists) {
                UserDefaults.standard.set(encoded, forKey: userPlaylistsCacheKey)
            }
            return finalMerged
        } else {
            if hadTransportError {
                await MainActor.run {
                    SessionManager.shared.reportSuspectedConnectionFailure()
                }
            }
            return await cachedPlaylistsMergedWithOffline()
        }
    }

    // MARK: - Fetch Favorites (/api/favorites & /api/state) + Offline Sync Flush
    public func fetchFavorites(serverURL: String, token: String?, forceRefresh: Bool = false) async -> [Track] {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return await MainActor.run { FavoritesManager.shared.cachedFavoriteTracks }
        }

        let base = cleanURL(serverURL)
        let cacheKey = "\(base)|\(token ?? "")"
        let outcome = await readCoordinator.runFavorites(key: cacheKey, forceRefresh: forceRefresh) { [weak self] in
            guard let self else { return ([], false, false) }
            // Zuerst ausstehende Offline-Likes/-Unlikes an den Server uebertragen
            await FavoritesManager.shared.syncPendingWithServer(serverURL: serverURL, token: token)

            var resultTracks: [Track] = []
            var serverResponded = false
            var hadTransportError = false

            // Helper to parse dynamic track dictionaries from backend TrackRecord / ApiTrackDto
            func parseTrackDict(_ item: [String: Any]) -> Track? {
                guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                let title = item["title"] as? String ?? item["name"] as? String ?? "Kein Titel"
                let artist = item["artist"] as? String ?? "Unbekannter Interpret"
                let album = item["album"] as? String
                let cover = item["cover_url"] as? String ?? item["cover"] as? String ?? item["coverUrl"] as? String

                let durationSeconds: Double
                if let d = item["duration"] as? Double {
                    durationSeconds = d
                } else if let d = item["durationSeconds"] as? Double {
                    durationSeconds = d
                } else if let d = item["durationSeconds"] as? Int {
                    durationSeconds = Double(d)
                } else if let d = item["duration_seconds"] as? Int {
                    durationSeconds = Double(d)
                } else {
                    durationSeconds = 0
                }

                let durationStr: String
                if let s = item["duration"] as? String, !s.isEmpty {
                    durationStr = s
                } else {
                    let sec = Int(max(0, durationSeconds))
                    let m = sec / 60
                    let s = sec % 60
                    durationStr = String(format: "%d:%02d", m, s)
                }

                let isExp = (item["isExplicit"] as? Bool) ?? (item["explicit_content"] as? Bool) ?? false
                return Track(
                    id: id,
                    title: title,
                    artist: artist,
                    album: album,
                    duration: durationStr,
                    durationSeconds: durationSeconds,
                    coverUrl: cover,
                    isLive: false,
                    isExplicit: isExp
                )
            }

            // 1. Try /api/favorites
            if let url = URL(string: "\(base)/api/favorites") {
                var request = URLRequest(url: url)
                request.httpMethod = "GET"
                request.timeoutInterval = 6.0
                if let tok = token, !tok.isEmpty {
                    request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                    request.setValue(tok, forHTTPHeaderField: "x-session-token")
                }

                do {
                    let (data, response) = try await self.session.data(for: request)
                    if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                        serverResponded = true
                        if let jsonArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                            for item in jsonArray {
                                if let track = parseTrackDict(item) {
                                    resultTracks.append(track)
                                }
                            }
                        } else if let tracks = try? JSONDecoder().decode([DiscoveryTrack].self, from: data) {
                            resultTracks.append(contentsOf: tracks.map { $0.toTrack() })
                        } else if let directTracks = try? JSONDecoder().decode([Track].self, from: data) {
                            resultTracks.append(contentsOf: directTracks)
                        }
                    }
                } catch {
                    hadTransportError = true
                }
            }

            // 2. Also check /api/state if /api/favorites was empty
            if resultTracks.isEmpty {
                let stateRes = await self.fetchUserStateData(base: base, token: token, timeout: 6.0)
                if stateRes.serverResponded {
                    serverResponded = true
                    if let data = stateRes.data,
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let favList = json["favorites"] as? [[String: Any]] {
                        for item in favList {
                            if let track = parseTrackDict(item) {
                                resultTracks.append(track)
                            }
                        }
                    }
                } else if stateRes.hadTransportError {
                    hadTransportError = true
                }
            }

            return (resultTracks, serverResponded, hadTransportError)
        }

        if outcome.serverResponded {
            if !outcome.fromCache {
                await readCoordinator.invalidateFavoriteChecks()
            }
            return await MainActor.run {
                SessionManager.shared.setOfflineMode(false)
                if outcome.fromCache {
                    return FavoritesManager.shared.cachedFavoriteTracks
                }
                return FavoritesManager.shared.syncWithServerList(outcome.tracks)
            }
        } else {
            return await MainActor.run {
                if outcome.hadTransportError {
                    SessionManager.shared.reportSuspectedConnectionFailure()
                }
                return FavoritesManager.shared.cachedFavoriteTracks
            }
        }
    }

    // MARK: - Check Favorite (/api/favorites/:id)
    public func checkIsFavorite(
        trackId: String,
        serverURL: String,
        token: String?,
        forceRefresh: Bool = false
    ) async -> Bool {
        let trimmed = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(Track.deviceLocalPrefix) else { return false }

        // Lokale ausstehende Offline-Aenderung hat Vorrang bis zum Server-Abgleich
        if let pendingVal = await MainActor.run(body: { FavoritesManager.shared.pendingMutations[trimmed]?.isFavorite }) {
            return pendingVal
        }
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return await MainActor.run { FavoritesManager.shared.isFavorite(trackId: trimmed) }
        }

        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedId = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmed
        guard let url = URL(string: "\(base)/api/favorites/\(encodedId)") else { return false }

        let checkKey = "\(base)|\(token ?? "")|\(trimmed)"
        return await readCoordinator.runFavoriteCheck(key: checkKey, forceRefresh: forceRefresh) { [weak self] in
            guard let self else {
                return await MainActor.run { FavoritesManager.shared.isFavorite(trackId: trimmed) }
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 5.0
            if let tok = token, !tok.isEmpty {
                request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                request.setValue(tok, forHTTPHeaderField: "x-session-token")
            }

            do {
                let (data, response) = try await self.session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    return await MainActor.run {
                        FavoritesManager.shared.isFavorite(trackId: trimmed)
                    }
                }
                if let isFav = try? JSONDecoder().decode(Bool.self, from: data) {
                    return await MainActor.run {
                        if let pendingVal = FavoritesManager.shared.pendingMutations[trimmed]?.isFavorite {
                            return pendingVal
                        }
                        FavoritesManager.shared.setFavorite(trackId: trimmed, isFavorite: isFav)
                        return isFav
                    }
                }
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let isFav = (json["isFavorite"] as? Bool) ?? (json["favorite"] as? Bool) {
                    return await MainActor.run {
                        if let pendingVal = FavoritesManager.shared.pendingMutations[trimmed]?.isFavorite {
                            return pendingVal
                        }
                        FavoritesManager.shared.setFavorite(trackId: trimmed, isFavorite: isFav)
                        return isFav
                    }
                }
                return await MainActor.run {
                    FavoritesManager.shared.isFavorite(trackId: trimmed)
                }
            } catch {
                return await MainActor.run {
                    FavoritesManager.shared.isFavorite(trackId: trimmed)
                }
            }
        }
    }

    // MARK: - Direct Server Request for Favorites (POST /api/favorites, DELETE /api/favorites/:id)
    public func sendFavoriteRequest(track: Track, isFavorite: Bool, serverURL: String, token: String?) async -> Bool {
        let trimmed = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let base = cleanURL(serverURL)
        guard !base.isEmpty else { return false }

        if isFavorite {
            guard let url = URL(string: "\(base)/api/favorites") else { return false }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 6.0
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let tok = token, !tok.isEmpty {
                request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                request.setValue(tok, forHTTPHeaderField: "x-session-token")
            }

            var durSec: Double = track.durationSeconds > 0 ? track.durationSeconds : 210.0
            let parts = track.duration.split(separator: ":")
            if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]), (m * 60 + s) > 0 {
                durSec = m * 60 + s
            }

            let body: [String: Any] = [
                "id": trimmed,
                "title": track.title,
                "artist": track.artist,
                "album": track.album ?? "",
                "duration": durSec,
                "cover_url": track.coverUrl ?? "",
                "cached_at": Int64(Date().timeIntervalSince1970 * 1000)
            ]
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)

            do {
                let (_, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    await readCoordinator.invalidateFavorites()
                    await readCoordinator.invalidateState()
                    return true
                }
                return false
            } catch {
                return false
            }
        } else {
            let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
            let encodedId = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmed
            guard let url = URL(string: "\(base)/api/favorites/\(encodedId)") else { return false }

            var request = URLRequest(url: url)
            request.httpMethod = "DELETE"
            request.timeoutInterval = 6.0
            if let tok = token, !tok.isEmpty {
                request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
                request.setValue(tok, forHTTPHeaderField: "x-session-token")
            }

            do {
                let (_, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse, ((200...299).contains(http.statusCode) || http.statusCode == 404) {
                    await readCoordinator.invalidateFavorites()
                    await readCoordinator.invalidateState()
                    return true
                }
                return false
            } catch {
                return false
            }
        }
    }

    // MARK: - Unified Offline-Capable Favorite State Setter
    @discardableResult
    public func setFavoriteState(track: Track, isFavorite: Bool, serverURL: String, token: String?) async -> Bool {
        let trimmed = track.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        // 1. Sofort lokal anwenden & fuer Reconnect-Sync vormerken
        await MainActor.run {
            FavoritesManager.shared.enqueueMutation(track: track, isFavorite: isFavorite)
        }

        // 2. Falls offline: direkt als lokal gesichert bestaetigen
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return true
        }

        // 3. Direkt an Server senden; bei Transportfehler bleibt Mutation in Queue
        let synced = await sendFavoriteRequest(track: track, isFavorite: isFavorite, serverURL: serverURL, token: token)
        if synced {
            await MainActor.run {
                FavoritesManager.shared.resolveMutationOnline(trackId: trimmed)
            }
        } else {
            await MainActor.run {
                SessionManager.shared.reportSuspectedConnectionFailure()
            }
        }
        return true
    }

    // MARK: - Add Favorite (POST /api/favorites)
    public func addFavorite(track: Track, serverURL: String, token: String?) async -> Bool {
        await setFavoriteState(track: track, isFavorite: true, serverURL: serverURL, token: token)
    }

    // MARK: - Remove Favorite (DELETE /api/favorites/:id)
    public func removeFavorite(trackId: String, serverURL: String, token: String?) async -> Bool {
        let trimmed = trackId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let dummy = Track(id: trimmed, title: "", artist: "")
        return await setFavoriteState(track: dummy, isFavorite: false, serverURL: serverURL, token: token)
    }

    // MARK: - Toggle Favorite (/api/favorites)
    @discardableResult
    public func toggleFavorite(trackId: String, serverURL: String, token: String?) async -> Bool {
        guard !trackId.hasPrefix(Track.deviceLocalPrefix) else { return false }
        let isCurrentlyFav = await checkIsFavorite(trackId: trackId, serverURL: serverURL, token: token)
        if isCurrentlyFav {
            return await removeFavorite(trackId: trackId, serverURL: serverURL, token: token)
        } else {
            let dummy = Track(id: trackId, title: "", artist: "")
            return await addFavorite(track: dummy, serverURL: serverURL, token: token)
        }
    }

    @discardableResult
    public func toggleFavorite(track: Track, desiredState: Bool? = nil, serverURL: String, token: String?) async -> Bool {
        guard !track.isDeviceLocal else { return false }
        let targetState: Bool
        if let explicit = desiredState {
            targetState = explicit
        } else {
            let currentFav = await checkIsFavorite(trackId: track.id, serverURL: serverURL, token: token)
            targetState = !currentFav
        }
        return await setFavoriteState(track: track, isFavorite: targetState, serverURL: serverURL, token: token)
    }

    // MARK: - Online Playlist Discovery (/api/discovery/playlist/:id)
    public func fetchDiscoveryPlaylist(id: String, serverURL: String, token: String?) async -> DiscoveryPlaylistDetailData? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return nil
        }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let cleanId = trimmed
            .replacingOccurrences(of: "discovery:", with: "")
            .replacingOccurrences(of: "deezer:", with: "")
            .replacingOccurrences(of: "yt:", with: "")

        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedId = cleanId.addingPercentEncoding(withAllowedCharacters: allowed) ?? cleanId
        guard let url = URL(string: "\(base)/api/discovery/playlist/\(encodedId)") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20.0
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            if let envelope = try? JSONDecoder().decode(DiscoveryPlaylistResponse.self, from: data),
               let detail = envelope.toDetailData() {
                return detail
            }
            if let direct = try? JSONDecoder().decode(DiscoveryPlaylistDetailData.self, from: data) {
                return direct
            }
            return nil
        } catch {
            print("MusicService.fetchDiscoveryPlaylist error: \(error)")
            return nil
        }
    }

    // MARK: - Smart Mixes & Kaltstart-Onboarding APIs
    private func applyAuthHeaders(_ request: inout URLRequest, token: String?) {
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
    }

    public func fetchSmartPlaylists(serverURL: String, token: String?, lang: String = "de") async -> SmartPlaylistsResponse? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return nil
        }
        let base = cleanURL(serverURL)
        guard var components = URLComponents(string: "\(base)/api/smart-playlists") else { return nil }
        components.queryItems = [URLQueryItem(name: "lang", value: lang)]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20.0
        applyAuthHeaders(&request, token: token)

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return try? JSONDecoder().decode(SmartPlaylistsResponse.self, from: data)
        } catch {
            return nil
        }
    }

    public func fetchSmartPlaylistDetail(id: String, serverURL: String, token: String?, lang: String = "de") async -> DiscoveryPlaylistDetailData? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return nil
        }
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedId = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmed
        guard var components = URLComponents(string: "\(base)/api/smart-playlists/\(encodedId)") else { return nil }
        components.queryItems = [URLQueryItem(name: "lang", value: lang)]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 25.0
        applyAuthHeaders(&request, token: token)

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            if let envelope = try? JSONDecoder().decode(SmartPlaylistSingleResponse.self, from: data),
               let playlist = envelope.playlist {
                return playlist.toPlaylistDetailData()
            }
            if let direct = try? JSONDecoder().decode(SmartPlaylistItem.self, from: data) {
                return direct.toPlaylistDetailData()
            }
            return nil
        } catch {
            return nil
        }
    }

    public func refreshSmartPlaylists(id: String = "all", serverURL: String, token: String?, lang: String = "de") async -> [SmartPlaylistItem]? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return nil
        }
        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
        guard var components = URLComponents(string: "\(base)/api/smart-playlists/\(encodedId)/refresh") else { return nil }
        components.queryItems = [URLQueryItem(name: "lang", value: lang)]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("{}".utf8)
        applyAuthHeaders(&request, token: token)

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            let decoded = try? JSONDecoder().decode(SmartPlaylistsResponse.self, from: data)
            return decoded?.playlists
        } catch {
            return nil
        }
    }

    public func saveSmartPlaylist(id: String, name: String? = nil, description: String? = nil, serverURL: String, token: String?) async -> SaveSmartPlaylistResponse? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return nil
        }
        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
        guard let url = URL(string: "\(base)/api/smart-playlists/\(encodedId)/save") else { return nil }

        var payload: [String: String] = [:]
        if let name, !name.isEmpty { payload["name"] = name }
        if let description, !description.isEmpty { payload["description"] = description }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        applyAuthHeaders(&request, token: token)

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return try? JSONDecoder().decode(SaveSmartPlaylistResponse.self, from: data)
        } catch {
            return nil
        }
    }

    public func fetchTasteStatus(serverURL: String, token: String?) async -> TasteSignalsStatusResponse? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return nil
        }
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/taste/signals") else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12.0
        applyAuthHeaders(&request, token: token)

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return try? JSONDecoder().decode(TasteSignalsStatusResponse.self, from: data)
        } catch {
            return nil
        }
    }

    public func fetchOnboardingArtistsResponse(query: String = "", serverURL: String, token: String?) async -> OnboardingArtistsResponse? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return nil
        }
        let base = cleanURL(serverURL)
        guard var components = URLComponents(string: "\(base)/api/discovery/onboarding/artists") else { return nil }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            components.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        }
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15.0
        applyAuthHeaders(&request, token: token)

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return try? JSONDecoder().decode(OnboardingArtistsResponse.self, from: data)
        } catch {
            return nil
        }
    }

    public func fetchOnboardingArtists(query: String = "", serverURL: String, token: String?) async -> [DiscoveryArtist] {
        return await fetchOnboardingArtistsResponse(query: query, serverURL: serverURL, token: token)?.artists ?? []
    }

    public func fetchOnboardingRelatedArtists(artist: String, serverURL: String, token: String?) async -> [DiscoveryArtist] {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return []
        }
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let base = cleanURL(serverURL)
        guard var components = URLComponents(string: "\(base)/api/discovery/onboarding/related") else { return [] }
        components.queryItems = [URLQueryItem(name: "artist", value: trimmed)]
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15.0
        applyAuthHeaders(&request, token: token)

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return []
            }
            return (try? JSONDecoder().decode(OnboardingArtistsResponse.self, from: data))?.artists ?? []
        } catch {
            return []
        }
    }

    public func completeOnboarding(artists: [DiscoveryArtist], skipped: Bool, serverURL: String, token: String?) async -> OnboardingCompleteResponse? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return nil
        }
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/discovery/onboarding/complete") else { return nil }

        let artistsPayload: [[String: String]] = artists.map { artist in
            var dict: [String: String] = ["id": artist.id, "name": artist.name]
            if let pic = artist.picture { dict["picture"] = pic }
            return dict
        }
        let bodyDict: [String: Any] = [
            "artists": artistsPayload,
            "skipped": skipped
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: bodyDict)
        applyAuthHeaders(&request, token: token)

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                return nil
            }
            return try? JSONDecoder().decode(OnboardingCompleteResponse.self, from: data)
        } catch {
            return nil
        }
    }

    // MARK: - Fetch User State Playlists & Tracks (/api/state)
    public func fetchUserState(serverURL: String, token: String?) async -> (playlists: [DiscoveryPlaylistDetailData], favorites: [Track]) {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return ([], [])
        }
        let base = cleanURL(serverURL)
        let stateRes = await fetchUserStateData(base: base, token: token, timeout: 20.0, useDiscoverySession: true)
        guard stateRes.serverResponded,
              let data = stateRes.data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([], [])
        }

        var resultPlaylists: [DiscoveryPlaylistDetailData] = []
        if let pls = json["playlists"] as? [[String: Any]] {
            for p in pls {
                let pid = (p["id"] as? String) ?? UUID().uuidString
                let name = (p["name"] as? String) ?? (p["title"] as? String) ?? "Playlist"
                let desc = p["description"] as? String
                let cover = (p["cover"] as? String) ?? (p["cover_url"] as? String)
                var trackItems: [DiscoveryTrack] = []
                if let rawTracks = p["tracks"] as? [[String: Any]] {
                    for t in rawTracks {
                        if let id = t["id"] as? String, let title = t["title"] as? String {
                            let art = (t["artist"] as? String) ?? "Unbekannt"
                            let alb = t["album"] as? String
                            let cov = (t["cover"] as? String) ?? (t["cover_url"] as? String)
                            let dur = (t["duration"] as? String) ?? "0:00"
                            let durSec = (t["durationSeconds"] as? Int) ?? 0
                            let isExp = (t["isExplicit"] as? Bool) ?? false
                            trackItems.append(DiscoveryTrack(
                                id: id,
                                title: title,
                                artist: art,
                                album: alb,
                                duration: dur,
                                durationSeconds: durSec,
                                cover: cov,
                                sourceUrl: nil,
                                storageType: nil,
                                sourceType: nil,
                                isExplicit: isExp
                            ))
                        }
                    }
                }
                resultPlaylists.append(DiscoveryPlaylistDetailData(
                    id: pid,
                    title: name,
                    description: desc,
                    cover: cover,
                    heroArtwork: nil,
                    motionVideo: nil,
                    user: nil,
                    nbTracks: trackItems.count,
                    tracks: trackItems
                ))
            }
        }

        var resultFavorites: [Track] = []
        if let favs = json["favorites"] as? [[String: Any]] {
            for f in favs {
                if let track = trackFromDictionary(f) {
                    resultFavorites.append(track)
                }
            }
        }

        return (resultPlaylists, resultFavorites)
    }

    // MARK: - Synchronized Lyrics Retrieval (Feature #18)
    public func fetchLyrics(
        trackId: String,
        title: String,
        artist: String,
        album: String? = nil,
        durationSeconds: Double? = nil,
        forceRefresh: Bool = false,
        serverURL: String,
        token: String? = nil
    ) async -> String? {
        guard !trackId.hasPrefix(Track.deviceLocalPrefix), !serverURL.isEmpty else { return nil }
        let cleanBase = serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let (currentAlbum, currentDur): (String?, Double?) = await MainActor.run {
            let tr = AudioPlayerManager.shared.currentTrack
            let isMatchingActiveTrack = (tr?.id == trackId)
            let metaDur = durationSeconds ?? (isMatchingActiveTrack && (tr?.durationSeconds ?? 0) > 0 ? tr?.durationSeconds : nil)
            let playerDur = (isMatchingActiveTrack && AudioPlayerManager.shared.duration > 1.0) ? AudioPlayerManager.shared.duration : nil
            return (album ?? (isMatchingActiveTrack ? tr?.album : nil), metaDur ?? playerDur)
        }
        let durBucket = currentDur.flatMap { $0 > 1.0 ? Int((($0 / 10.0).rounded()) * 10) : nil }
        let cacheKey = "\(cleanBase)|\(trackId.lowercased())|\(title.lowercased())|\(artist.lowercased())|d:\(durBucket ?? 0)"

        return await readCoordinator.runLyrics(key: cacheKey, forceRefresh: forceRefresh) { [weak self] in
            guard let self else { return nil }

            // 1. Primärer Weg: POST /api/tracks/fetch-lyrics (wie in der Web-App fetchPortMusicLyrics)
            if let postUrl = URL(string: "\(cleanBase)/api/tracks/fetch-lyrics") {
                var postReq = URLRequest(url: postUrl)
                postReq.httpMethod = "POST"
                postReq.timeoutInterval = 12.0
                postReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                if let t = token, !t.isEmpty {
                    postReq.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
                }

                var postBody: [String: Any] = [
                    "title": title,
                    "artist": artist,
                    "trackId": trackId
                ]
                if let a = currentAlbum, !a.isEmpty {
                    postBody["album"] = a
                }
                if let d = currentDur, d > 0 {
                    postBody["duration_seconds"] = d
                }
                if forceRefresh {
                    postBody["forceRefresh"] = true
                }
                if trackId.hasPrefix("yt_") {
                    let vid = trackId.replacingOccurrences(of: "yt_", with: "")
                    postBody["youtubeUrl"] = "https://www.youtube.com/watch?v=\(vid)"
                }

                if let bodyData = try? JSONSerialization.data(withJSONObject: postBody),
                   PortNetworkFirewall.shared.allowsOnlineRequests,
                   let (data, response) = try? await self.session.upload(for: postReq, from: bodyData),
                   let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let lrc = json["lyrics"] as? String, !lrc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return lrc
                    }
                    // Wenn der moderne Endpunkt sauber mit 200 (ohne Lyrics) geantwortet hat, kein redundantes GET /api/lyrics nachfeuern
                    return nil
                }
            }

            // 2. Sekundärer Fallback: GET /api/lyrics?title=...&artist=...
            var comps = URLComponents(string: "\(cleanBase)/api/lyrics")
            var queryItems = [
                URLQueryItem(name: "trackId", value: trackId),
                URLQueryItem(name: "title", value: title),
                URLQueryItem(name: "artist", value: artist)
            ]
            if let a = currentAlbum, !a.isEmpty {
                queryItems.append(URLQueryItem(name: "album", value: a))
            }
            if let d = currentDur, d > 0 {
                queryItems.append(URLQueryItem(name: "duration", value: String(d)))
            }
            if forceRefresh {
                queryItems.append(URLQueryItem(name: "forceRefresh", value: "true"))
            }
            comps?.queryItems = queryItems

            guard let url = comps?.url, PortNetworkFirewall.shared.allowsOnlineRequests else { return nil }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 10.0
            PortOriginSecurity.attachSessionAuthIfSameOrigin(to: &request, token: token, serverURL: cleanBase)

            do {
                let (data, response) = try await self.session.data(for: request)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let lrc = json["lyrics"] as? String ?? json["lrc"] as? String {
                        let clean = lrc.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !clean.isEmpty && clean.lowercased() != "null" {
                            return clean
                        }
                    }
                    // Strukturierte Backend-Antwort (LyricsResponse mit lines: [{ text, start, end, words }])
                    if let lines = json["lines"] as? [[String: Any]], !lines.isEmpty {
                        func fmtTag(_ sec: Double) -> String {
                            let clamped = max(0.0, sec)
                            let m = Int(clamped) / 60
                            let s = Int(clamped) % 60
                            let h = Int((clamped.truncatingRemainder(dividingBy: 1.0) * 100.0).rounded()) % 100
                            return String(format: "%02d:%02d.%02d", m, s, h)
                        }
                        var lrcBuilder = ""
                        for line in lines {
                            let lineText = (line["text"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                            let start = line["start"] as? Double ?? 0.0
                            if let rawWords = line["words"] as? [[String: Any]], !rawWords.isEmpty {
                                var lineContent = ""
                                for (idx, w) in rawWords.enumerated() {
                                    let wText = (w["text"] as? String ?? "")
                                    let wStart = w["start"] as? Double ?? start
                                    let joined = w["joined"] as? Bool ?? false
                                    if idx > 0 && !joined && !lineContent.hasSuffix(" ") && !wText.hasPrefix(" ") {
                                        lineContent += " "
                                    }
                                    lineContent += "<\(fmtTag(wStart))>\(wText)"
                                }
                                lrcBuilder += "[\(fmtTag(start))]\(lineContent)\n"
                            } else {
                                lrcBuilder += "[\(fmtTag(start))]\(lineText)\n"
                            }
                        }
                        if !lrcBuilder.isEmpty {
                            return lrcBuilder
                        }
                    }
                    return nil
                }
                if let rawText = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawText.isEmpty,
                   rawText.lowercased() != "null",
                   rawText.lowercased() != "undefined",
                   !rawText.hasPrefix("{"),
                   !rawText.hasPrefix("[") {
                    return rawText
                }
                return nil
            } catch {
                return nil
            }
        }
    }

    // MARK: - Similar Songs / Recommendations (Feature #20)
    public func fetchRecommendations(
        trackId: String,
        artist: String,
        title: String,
        extraArtists: [String] = [],
        extraTitles: [String] = [],
        excludeIds: [String] = [],
        serverURL: String,
        token: String? = nil
    ) async -> [Track] {
        guard !serverURL.isEmpty else { return [] }
        let cleanBase = serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(cleanBase)/api/discovery/recommendations") else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let t = token, !t.isEmpty {
            request.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
            request.setValue(t, forHTTPHeaderField: "x-session-token")
        }

        var artistsList: [String] = []
        for candidate in ([artist] + extraArtists) {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && trimmed != "Unbekannt" && !artistsList.contains(trimmed) {
                artistsList.append(trimmed)
                if artistsList.count >= 4 { break }
            }
        }

        var seedTracksList: [String] = []
        for seed in ([title] + extraTitles) {
            let trimmed = seed.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !seedTracksList.contains(trimmed) {
                seedTracksList.append(trimmed)
                if seedTracksList.count >= 4 { break }
            }
        }

        var seedIdsList: [String] = []
        if !trackId.isEmpty {
            seedIdsList.append(trackId)
        }

        var excludeIdsList = excludeIds
        if !trackId.isEmpty && !excludeIdsList.contains(trackId) {
            excludeIdsList.insert(trackId, at: 0)
        }

        let body: [String: Any] = [
            "artists": artistsList,
            "seed_tracks": seedTracksList,
            "seed_ids": seedIdsList,
            "exclude_ids": excludeIdsList,
            "limit": 15,
            "external_recommendations": true
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return [] }
            return parseTracksFromAnyJSON(data: data)
        } catch {
            return []
        }
    }

    // MARK: - Library Collections (/api/state) + Offline Cache
    public func cachedLibraryCollections() async -> LibraryCollectionsData {
        var cached = LibraryCollectionsData()
        if let data = UserDefaults.standard.data(forKey: libraryCollectionsCacheKey),
           let decoded = try? JSONDecoder().decode(LibraryCollectionsData.self, from: data) {
            cached = decoded
        }
        let mergedPlaylists = await MainActor.run {
            OfflineDownloadManager.shared.mergeOfflinePlaylists(with: cached.playlists)
        }
        cached.playlists = mergedPlaylists
        return cached
    }

    public func fetchLibraryCollections(serverURL: String, token: String?) async -> LibraryCollectionsData {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return await cachedLibraryCollections()
        }
        let base = cleanURL(serverURL)
        let stateRes = await fetchUserStateData(base: base, token: token, timeout: 5.0)

        var result = LibraryCollectionsData()
        guard stateRes.serverResponded,
              let data = stateRes.data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            if stateRes.hadTransportError {
                await MainActor.run {
                    SessionManager.shared.reportSuspectedConnectionFailure()
                }
            }
            return await cachedLibraryCollections()
        }

        if let pls = json["playlists"] as? [[String: Any]] {
                for pl in pls {
                    guard let id = pl["id"] as? String else { continue }
                    let title = pl["name"] as? String ?? pl["title"] as? String ?? "Playlist"
                    let cover = pl["cover"] as? String ?? pl["cover_url"] as? String ?? ""
                    let owner = pl["ownerId"] as? String ?? pl["owner_id"] as? String
                    let folderId = pl["folderId"] as? String ?? pl["folder_id"] as? String
                    let rawTracks = pl["tracks"] as? [[String: Any]] ?? []
                    let parsedTracks = rawTracks.compactMap { parseLibraryTrackDict($0) }
                    let tc = Self.extractPlaylistTrackCovers(from: rawTracks)
                    result.playlistTracksMap[id] = parsedTracks
                    result.playlists.append(DiscoveryPlaylist(
                        id: id,
                        title: title,
                        cover: cover,
                        nbTracks: parsedTracks.count,
                        user: owner,
                        folderId: folderId,
                        trackCovers: tc.isEmpty ? nil : tc
                    ))
                }
            }

            if let foldersArr = json["folders"] as? [[String: Any]] {
                for f in foldersArr {
                    guard let id = f["id"] as? String else { continue }
                    let name = f["name"] as? String ?? "Ordner"
                    let parentId = f["parentId"] as? String ?? f["parentFolderId"] as? String
                    let color = f["color"] as? String
                    result.folders.append(LibraryFolder(id: id, name: name, parentId: parentId, color: color))
                }
            }

            if let favs = json["favorites"] as? [[String: Any]] {
                result.favorites = favs.compactMap { parseLibraryTrackDict($0) }
            }
            if let globals = json["globalTracks"] as? [[String: Any]] {
                result.globalTracks = globals.compactMap { parseLibraryTrackDict($0) }
            }

            if let libState = json["libraryState"] as? [String: Any] {
                result.savedArtists = libState["savedArtists"] as? [String] ?? []
                result.savedAlbums = libState["savedAlbums"] as? [String] ?? []
                result.albumCovers = libState["albumCovers"] as? [String: String] ?? [:]
                result.pinnedPlaylists = libState["pinnedPlaylists"] as? [String] ?? []
                result.pinnedFolders = libState["pinnedFolders"] as? [String] ?? []
            }
            if let encoded = try? JSONEncoder().encode(result) {
                UserDefaults.standard.set(encoded, forKey: libraryCollectionsCacheKey)
            }
            result.playlists = await MainActor.run {
                SessionManager.shared.setOfflineMode(false)
                return OfflineDownloadManager.shared.mergeOfflinePlaylists(with: result.playlists)
            }
            return result
    }

    public func createFolder(name: String, parentFolderId: String? = nil, serverURL: String, token: String?) async -> LibraryFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/state") else { return nil }

        let folderId = "folder_\(Int64(Date().timeIntervalSince1970 * 1000))_\(Int.random(in: 100...999))"
        var folderObj: [String: Any] = [
            "id": folderId,
            "name": trimmed
        ]
        if let pid = parentFolderId, !pid.isEmpty {
            folderObj["parentFolderId"] = pid
        }

        let payload: [String: Any] = [
            "playlists": [],
            "folders": [folderObj],
            "favorites": []
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        do {
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                await readCoordinator.invalidateState()
                return LibraryFolder(id: folderId, name: trimmed, parentId: parentFolderId, color: nil)
            }
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - Folder & Playlist State Mutations (/api/state & /api/playlists)
    private func authorizedStateRequest(url: URL, method: String, token: String?, body: [String: Any]? = nil) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 8.0
        req.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.setValue(tok, forHTTPHeaderField: "x-session-token")
        }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    private func fetchStateJSON(serverURL: String, token: String?) async -> [String: Any]? {
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/state") else { return nil }
        let req = authorizedStateRequest(url: url, method: "GET", token: token)
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json
    }

    private func putStatePayload(_ payload: [String: Any], serverURL: String, token: String?) async -> Bool {
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/state") else { return false }
        let req = authorizedStateRequest(url: url, method: "PUT", token: token, body: payload)
        guard let (_, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return false
        }
        await readCoordinator.invalidateState()
        return true
    }

    public func updateFolder(
        id: String,
        name: String,
        parentFolderId: String?,
        serverURL: String,
        token: String?
    ) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !trimmed.isEmpty else { return false }

        var folderObj: [String: Any] = [
            "id": id,
            "name": trimmed
        ]
        if let pid = parentFolderId, !pid.isEmpty {
            folderObj["parentFolderId"] = pid
        } else {
            folderObj["parentFolderId"] = NSNull()
        }

        let payload: [String: Any] = [
            "playlists": [],
            "folders": [folderObj],
            "favorites": []
        ]
        return await putStatePayload(payload, serverURL: serverURL, token: token)
    }

    public func deleteFolder(id: String, serverURL: String, token: String?) async -> Bool {
        guard !id.isEmpty, let json = await fetchStateJSON(serverURL: serverURL, token: token) else {
            return false
        }

        // Unterordner und Playlists auf Hauptebene (null) heben, bevor Ordner gelöscht wird
        let rawFolders = (json["folders"] as? [[String: Any]]) ?? []
        var updatedFolders: [[String: Any]] = []
        for var f in rawFolders {
            let fid = f["id"] as? String ?? ""
            let pId = (f["parentId"] as? String) ?? (f["parentFolderId"] as? String)
            if fid != id, pId == id {
                f["parentFolderId"] = NSNull()
                f["parentId"] = NSNull()
                updatedFolders.append(f)
            }
        }

        let rawPlaylists = (json["playlists"] as? [[String: Any]]) ?? []
        var updatedPlaylists: [[String: Any]] = []
        for var pl in rawPlaylists {
            if (pl["folderId"] as? String) == id {
                pl["folderId"] = NSNull()
                updatedPlaylists.append(pl)
            }
        }

        var libState = (json["libraryState"] as? [String: Any]) ?? [:]
        var pinnedFolders = (libState["pinnedFolders"] as? [String]) ?? []
        pinnedFolders.removeAll { $0 == id }
        libState["pinnedFolders"] = pinnedFolders
        if var order = libState["folderOrder"] as? [String] {
            order.removeAll { $0 == id }
            libState["folderOrder"] = order
        }

        var payload: [String: Any] = [
            "playlists": updatedPlaylists,
            "folders": updatedFolders,
            "favorites": [],
            "libraryState": libState,
            "_deletedFolderIds": [id]
        ]
        if let bookmarks = json["audiobookBookmarks"] { payload["audiobookBookmarks"] = bookmarks }
        if let ignored = json["ignoredDuplicatePairs"] { payload["ignoredDuplicatePairs"] = ignored }

        return await putStatePayload(payload, serverURL: serverURL, token: token)
    }

    public func updatePlaylistMetadata(
        id: String,
        name: String? = nil,
        folderId: String?,
        shouldUpdateFolder: Bool,
        serverURL: String,
        token: String?
    ) async -> Bool {
        guard !id.isEmpty, let json = await fetchStateJSON(serverURL: serverURL, token: token) else {
            return false
        }

        let rawPlaylists = (json["playlists"] as? [[String: Any]]) ?? []
        guard var target = rawPlaylists.first(where: { ($0["id"] as? String) == id }) else {
            return false
        }

        if let newName = name?.trimmingCharacters(in: .whitespacesAndNewlines), !newName.isEmpty {
            target["name"] = newName
        }
        if shouldUpdateFolder {
            if let fid = folderId, !fid.isEmpty {
                target["folderId"] = fid
            } else {
                target["folderId"] = NSNull()
            }
        }

        let payload: [String: Any] = [
            "playlists": [target],
            "folders": [],
            "favorites": []
        ]
        return await putStatePayload(payload, serverURL: serverURL, token: token)
    }

    public func deletePlaylist(id: String, serverURL: String, token: String?) async -> Bool {
        guard !id.isEmpty else { return false }
        let base = cleanURL(serverURL)
        var restDeleted = false
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedId = id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
        if let deleteUrl = URL(string: "\(base)/api/playlists/\(encodedId)") {
            let req = authorizedStateRequest(url: deleteUrl, method: "DELETE", token: token)
            if let (_, resp) = try? await session.data(for: req),
               let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                restDeleted = true
            }
        }

        var stateDeleted = false
        if let json = await fetchStateJSON(serverURL: serverURL, token: token) {
            var libState = (json["libraryState"] as? [String: Any]) ?? [:]
            if var pinned = libState["pinnedPlaylists"] as? [String] {
                pinned.removeAll { $0 == id }
                libState["pinnedPlaylists"] = pinned
            }
            if var saved = libState["savedPlaylists"] as? [String] {
                saved.removeAll { $0 == id }
                libState["savedPlaylists"] = saved
            }
            if var order = libState["playlistOrder"] as? [String] {
                order.removeAll { $0 == id }
                libState["playlistOrder"] = order
            }

            var payload: [String: Any] = [
                "playlists": [],
                "folders": [],
                "favorites": [],
                "libraryState": libState,
                "_deletedPlaylistIds": [id]
            ]
            if let bookmarks = json["audiobookBookmarks"] { payload["audiobookBookmarks"] = bookmarks }
            if let ignored = json["ignoredDuplicatePairs"] { payload["ignoredDuplicatePairs"] = ignored }
            stateDeleted = await putStatePayload(payload, serverURL: serverURL, token: token)
        }
        return restDeleted || stateDeleted
    }

    public func setLibraryPinState(
        id: String,
        isFolder: Bool,
        isPinned: Bool,
        serverURL: String,
        token: String?
    ) async -> Bool {
        guard !id.isEmpty, let json = await fetchStateJSON(serverURL: serverURL, token: token) else {
            return false
        }
        var libState = (json["libraryState"] as? [String: Any]) ?? [:]
        let key = isFolder ? "pinnedFolders" : "pinnedPlaylists"
        var list = (libState[key] as? [String]) ?? []
        if isPinned {
            if !list.contains(id) { list.append(id) }
        } else {
            list.removeAll { $0 == id }
        }
        libState[key] = list

        var payload: [String: Any] = [
            "playlists": [],
            "folders": [],
            "favorites": [],
            "libraryState": libState
        ]
        if let bookmarks = json["audiobookBookmarks"] { payload["audiobookBookmarks"] = bookmarks }
        if let ignored = json["ignoredDuplicatePairs"] { payload["ignoredDuplicatePairs"] = ignored }

        return await putStatePayload(payload, serverURL: serverURL, token: token)
    }

    private func parseLibraryTrackDict(_ item: [String: Any]) -> Track? {
        guard let id = item["id"] as? String, !id.isEmpty else { return nil }
        let title = item["title"] as? String ?? item["name"] as? String ?? "Kein Titel"
        let artist = item["artist"] as? String ?? "Unbekannter Interpret"
        let album = item["album"] as? String
        let cover = item["cover_url"] as? String ?? item["cover"] as? String ?? item["coverUrl"] as? String
        let sourceUrl = item["sourceUrl"] as? String ?? item["source_url"] as? String ?? item["url"] as? String

        var durSec: Double = 0
        if let d = item["durationSeconds"] as? Double {
            durSec = d
        } else if let d = item["durationSeconds"] as? Int {
            durSec = Double(d)
        } else if let d = item["duration"] as? Double {
            durSec = d
        } else if let s = item["duration"] as? String {
            let parts = s.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2 { durSec = parts[0] * 60 + parts[1] }
            else if parts.count == 3 { durSec = parts[0] * 3600 + parts[1] * 60 + parts[2] }
        }

        let formattedDur: String
        if let s = item["duration"] as? String, !s.isEmpty, s != "LIVE" {
            formattedDur = s
        } else {
            let m = Int(durSec) / 60
            let sec = Int(durSec) % 60
            formattedDur = String(format: "%d:%02d", m, sec)
        }

        return Track(
            id: id,
            title: title,
            artist: artist,
            album: album,
            duration: formattedDur,
            durationSeconds: durSec,
            coverUrl: cover,
            isLive: false,
            isExplicit: (item["explicitContent"] as? Bool) ?? (item["is_explicit"] as? Bool) ?? false,
            sourceUrl: sourceUrl
        )
    }

    // MARK: - Create & Import Playlists
    public func createPlaylist(title: String, description: String? = nil, serverURL: String, token: String?) async -> DiscoveryPlaylist? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/playlists") else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        var body: [String: Any] = ["title": trimmed]
        if let desc = description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
            body["description"] = desc
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = json["id"] as? String else {
                return nil
            }
            let plTitle = json["title"] as? String ?? trimmed
            let cover = json["cover_url"] as? String ?? json["cover"] as? String ?? ""
            let owner = json["owner_id"] as? String
            await readCoordinator.invalidateState()
            return DiscoveryPlaylist(id: id, title: plTitle, cover: cover, nbTracks: 0, user: owner)
        } catch {
            return nil
        }
    }

    public func addTrackToPlaylist(playlistId: String, track: Track, serverURL: String, token: String?) async -> Bool {
        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedId = playlistId.addingPercentEncoding(withAllowedCharacters: allowed) ?? playlistId
        guard let url = URL(string: "\(base)/api/playlists/\(encodedId)/tracks") else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        var durSec = track.durationSeconds
        if durSec <= 0 {
            let parts = track.duration.split(separator: ":")
            if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) {
                durSec = m * 60 + s
            }
        }
        let body: [String: Any] = [
            "id": track.id,
            "title": track.title,
            "artist": track.artist,
            "artists": track.resolvedArtists,
            "album": track.album ?? "",
            "duration": durSec,
            "cover_url": track.coverUrl ?? "",
            "cached_at": Int64(Date().timeIntervalSince1970 * 1000)
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (_, response) = try await session.data(for: request)
            let ok = (response as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
            if ok { await readCoordinator.invalidateState() }
            return ok
        } catch {
            return false
        }
    }

    public func removeTrackFromPlaylist(playlistId: String, trackId: String, serverURL: String, token: String?) async -> Bool {
        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
        let encodedPlaylistId = playlistId.addingPercentEncoding(withAllowedCharacters: allowed) ?? playlistId
        let encodedTrackId = trackId.addingPercentEncoding(withAllowedCharacters: allowed) ?? trackId
        guard let url = URL(string: "\(base)/api/playlists/\(encodedPlaylistId)/tracks/\(encodedTrackId)") else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (_, response) = try await session.data(for: request)
            let ok = (response as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
            if ok { await readCoordinator.invalidateState() }
            return ok
        } catch {
            return false
        }
    }

    public func previewImportPlaylist(url inputUrl: String, serverURL: String, token: String?) async -> (preview: PlaylistImportPreview?, error: String?) {
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/discovery/playlist-preview") else {
            return (nil, "Ungültige Server-URL")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["url": inputUrl])

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return (nil, "Keine Antwort vom Server")
            }
            if !(200...299).contains(http.statusCode) {
                if let errJson = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let msg = errJson["error"] as? String ?? errJson["message"] as? String {
                    return (nil, msg)
                }
                return (nil, "Playlist konnte nicht geladen werden (HTTP \(http.statusCode))")
            }
            let decoded = try JSONDecoder().decode(PlaylistImportPreview.self, from: data)
            if !decoded.success {
                return (nil, "Playlist-Vorschau fehlgeschlagen")
            }
            return (decoded, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    // MARK: - Local Uploaded Audio Files (/api/files/audio)
    public func fetchLocalAudioFiles(serverURL: String, token: String?) async -> [Track] {
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/files/audio") else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let items = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                return []
            }
            return items.compactMap { item -> Track? in
                guard let id = item["id"] as? String, !id.isEmpty else { return nil }
                let title = item["title"] as? String ?? "Audiodatei"
                let artist = item["artist"] as? String ?? "Lokale Datei"
                let album = item["album"] as? String
                let durSec = (item["duration"] as? Double) ?? 0
                let durFmt = item["duration_formatted"] as? String ?? {
                    let m = Int(durSec) / 60
                    let s = Int(durSec) % 60
                    return String(format: "%d:%02d", m, s)
                }()
                let cover = item["cover_url"] as? String
                let streamPath = item["url"] as? String ?? "/api/files/audio/\(id)"
                return Track(
                    id: id,
                    title: title,
                    artist: artist,
                    album: album,
                    duration: durFmt,
                    durationSeconds: durSec,
                    coverUrl: cover,
                    isLive: false,
                    isExplicit: false,
                    sourceUrl: streamPath
                )
            }
        } catch {
            return []
        }
    }

    // MARK: - Curated & Directory Radio API (/api/radio/*)
    public func cachedCuratedRadio() -> CuratedRadioResponse? {
        guard let data = UserDefaults.standard.data(forKey: curatedRadioCacheKey),
              let decoded = try? JSONDecoder().decode(CuratedRadioResponse.self, from: data) else {
            return nil
        }
        return decoded
    }

    public func fetchCuratedRadio(serverURL: String, token: String?) async -> CuratedRadioResponse? {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return cachedCuratedRadio()
        }
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/radio/stations") else { return cachedCuratedRadio() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15.0
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(CuratedRadioResponse.self, from: data) else {
                return cachedCuratedRadio()
            }
            if let encoded = try? JSONEncoder().encode(decoded) {
                UserDefaults.standard.set(encoded, forKey: curatedRadioCacheKey)
            }
            return decoded
        } catch {
            return cachedCuratedRadio()
        }
    }

    public func fetchTopRadioStations(country: String = "", limit: Int = 60, offset: Int = 0, serverURL: String, token: String?) async -> [RadioBrowserStation] {
        var items = [
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "offset", value: "\(offset)")
        ]
        if !country.isEmpty {
            items.append(URLQueryItem(name: "country", value: country))
        }
        return await performRadioDirectoryQuery(endpoint: "/api/radio/top", queryItems: items, serverURL: serverURL, token: token)
    }

    public func searchRadioStations(query: String, country: String = "", limit: Int = 60, offset: Int = 0, serverURL: String, token: String?) async -> [RadioBrowserStation] {
        var items = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "offset", value: "\(offset)")
        ]
        if !country.isEmpty {
            items.append(URLQueryItem(name: "country", value: country))
        }
        return await performRadioDirectoryQuery(endpoint: "/api/radio/search", queryItems: items, serverURL: serverURL, token: token)
    }

    public func fetchRadioStationsByTag(tag: String, country: String = "", limit: Int = 60, offset: Int = 0, serverURL: String, token: String?) async -> [RadioBrowserStation] {
        var items = [
            URLQueryItem(name: "tag", value: tag),
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "offset", value: "\(offset)")
        ]
        if !country.isEmpty {
            items.append(URLQueryItem(name: "country", value: country))
        }
        return await performRadioDirectoryQuery(endpoint: "/api/radio/bytag", queryItems: items, serverURL: serverURL, token: token)
    }

    private func performRadioDirectoryQuery(endpoint: String, queryItems: [URLQueryItem], serverURL: String, token: String?) async -> [RadioBrowserStation] {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return []
        }
        let base = cleanURL(serverURL)
        guard var comps = URLComponents(string: "\(base)\(endpoint)") else { return [] }
        comps.queryItems = queryItems
        guard let url = comps.url else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15.0
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let decoded = try? JSONDecoder().decode(RadioStationsListResponse.self, from: data) else {
                return []
            }
            return decoded.stations
        } catch {
            return []
        }
    }

    public func fetchRadioMixTracks(mixId: Int, mixTitle: String, fallbackCover: String?, serverURL: String, token: String?) async -> [Track] {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return []
        }
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/radio/mix/\(mixId)") else { return [] }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15.0
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let rawTracks = try? JSONDecoder().decode([DiscoveryTrack].self, from: data) else {
                return []
            }
            return rawTracks.map { item in
                Track(
                    id: item.id,
                    title: item.title,
                    artist: item.artist,
                    album: item.album ?? mixTitle,
                    duration: item.duration ?? "0:00",
                    durationSeconds: Double(item.durationSeconds ?? 0),
                    coverUrl: item.cover ?? fallbackCover,
                    isLive: false,
                    isExplicit: item.isExplicit ?? false
                )
            }
        } catch {
            return []
        }
    }

    // MARK: - Radio Favorites (/api/radio/favorites)
    public func cachedRadioFavorites() -> [LibraryRadioStation] {
        guard let data = UserDefaults.standard.data(forKey: radioFavoritesCacheKey),
              let decoded = try? JSONDecoder().decode([LibraryRadioStation].self, from: data) else {
            return []
        }
        return decoded
    }

    private func persistRadioFavoritesCache(_ stations: [LibraryRadioStation]) {
        if let encoded = try? JSONEncoder().encode(stations) {
            UserDefaults.standard.set(encoded, forKey: radioFavoritesCacheKey)
        }
    }

    public func fetchRadioFavorites(serverURL: String, token: String?) async -> [LibraryRadioStation] {
        if await MainActor.run(body: { SessionManager.shared.isOfflineMode }) {
            return cachedRadioFavorites()
        }
        let base = cleanURL(serverURL)
        guard let url = URL(string: "\(base)/api/radio/favorites") else { return cachedRadioFavorites() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let stationsData = json["stations"],
                  let rawData = try? JSONSerialization.data(withJSONObject: stationsData),
                  let list = try? JSONDecoder().decode([LibraryRadioStation].self, from: rawData) else {
                return cachedRadioFavorites()
            }
            persistRadioFavoritesCache(list)
            return list
        } catch {
            return cachedRadioFavorites()
        }
    }

    public func toggleRadioFavorite(station: LibraryRadioStation, isFavorite: Bool, serverURL: String, token: String?) async -> Bool {
        let base = cleanURL(serverURL)
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+?#"))
        let encodedId = station.id.addingPercentEncoding(withAllowedCharacters: allowed) ?? station.id

        let urlString = isFavorite ? "\(base)/api/radio/favorites?id=\(encodedId)" : "\(base)/api/radio/favorites"
        guard let url = URL(string: urlString) else { return false }

        var request = URLRequest(url: url)
        request.httpMethod = isFavorite ? "DELETE" : "POST"
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }
        if !isFavorite {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(["station": station])
        }

        do {
            let (data, response) = try await session.data(for: request)
            let ok = (response as? HTTPURLResponse).map { (200...299).contains($0.statusCode) } ?? false
            if ok,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let stationsData = json["stations"],
               let rawData = try? JSONSerialization.data(withJSONObject: stationsData),
               let updated = try? JSONDecoder().decode([LibraryRadioStation].self, from: rawData) {
                persistRadioFavoritesCache(updated)
            }
            return ok
        } catch {
            return false
        }
    }

    // MARK: - Apple Music Animated Covers
    public struct AppleMotionCoverInfo: Sendable, Equatable {
        public let url: URL
        public let fallbackURL: URL?

        public init(url: URL, fallbackURL: URL? = nil) {
            self.url = url
            self.fallbackURL = fallbackURL
        }
    }

    private static let motionCoverLock = NSLock()
    private static var motionCoverCache: [String: AppleMotionCoverInfo] = [:]

    public func fetchMotionCover(for track: Track, serverURL: String, token: String?) async -> AppleMotionCoverInfo? {
        guard !track.isLive, !track.isDeviceLocal else {
            return nil
        }
        let onlineAllowed = await SessionManager.shared.allowsOnlineRequests
        guard onlineAllowed else {
            return nil
        }
        let base = cleanURL(serverURL)
        guard !base.isEmpty else { return nil }

        let cacheKey = track.id.hasPrefix("apple_")
            ? "id:\(track.id)"
            : "q:\(track.title.lowercased())|\(track.artist.lowercased())|\((track.album ?? "").lowercased())"

        Self.motionCoverLock.lock()
        if let cached = Self.motionCoverCache[cacheKey] {
            Self.motionCoverLock.unlock()
            return cached
        }
        Self.motionCoverLock.unlock()

        var components = URLComponents(string: "\(base)/api/apple/motion-cover")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "trackId", value: track.id),
            URLQueryItem(name: "title", value: track.title),
            URLQueryItem(name: "artist", value: track.artist)
        ]
        if let album = track.album, !album.isEmpty {
            items.append(URLQueryItem(name: "album", value: album))
        }
        if track.durationSeconds > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(track.durationSeconds.rounded()))))
        }
        components?.queryItems = items
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12.0
        request.setValue(currentDeviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = token, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            request.setValue(tok, forHTTPHeaderField: "x-session-token")
        }

        do {
            let (data, response) = try await discoverySession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? -1
                Task { @MainActor in
                    DebugLogStore.shared.log(tag: "motion", category: .stream, message: "motion-cover HTTP \(status) fuer \(track.title)")
                }
                return nil
            }
            let found = (json["found"] as? Bool) == true
            let rawURL = json["url"] as? String
            let rawFallback = json["fallbackUrl"] as? String
            let result: AppleMotionCoverInfo? = (found && rawURL != nil)
                ? URL(string: rawURL!).map { AppleMotionCoverInfo(url: $0, fallbackURL: rawFallback.flatMap(URL.init(string:))) }
                : nil

            Task { @MainActor in
                DebugLogStore.shared.log(
                    tag: "motion",
                    category: .stream,
                    message: "motion-cover '\(track.title)': found=\(found) url=\(result?.url.lastPathComponent ?? "nil")"
                )
            }

            if let result {
                Self.motionCoverLock.lock()
                if Self.motionCoverCache.count > 200 {
                    Self.motionCoverCache.removeAll(keepingCapacity: true)
                }
                Self.motionCoverCache[cacheKey] = result
                Self.motionCoverLock.unlock()
            }
            return result
        } catch {
            let errText = error.localizedDescription
            Task { @MainActor in
                DebugLogStore.shared.log(tag: "motion", category: .stream, message: "motion-cover Fehler fuer '\(track.title)': \(errText)")
            }
            return nil
        }
    }
}
