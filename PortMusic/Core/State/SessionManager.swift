import Foundation
import Combine
import Network

public extension Notification.Name {
    static let portMusicDidReconnect = Notification.Name("portMusicDidReconnect")
    static let portMusicNavigateToArtist = Notification.Name("portMusicNavigateToArtist")
    static let portMusicOpenOnboarding = Notification.Name("portMusicOpenOnboarding")
    static let portMusicSmartMixesUpdated = Notification.Name("portMusicSmartMixesUpdated")
    static let portMusicOpenServerSettings = Notification.Name("portMusicOpenServerSettings")
    static let portMusicNavigateToLocalMusic = Notification.Name("portMusicNavigateToLocalMusic")
}

@MainActor
public final class SessionManager: ObservableObject {
    public static let shared = SessionManager()

    public enum NetworkInterfaceKind: String, Equatable {
        case wifi = "WLAN (Wi-Fi)"
        case cellular = "Mobile Daten"
        case wiredEthernet = "Ethernet"
        case other = "Verbindung aktiv"
        case disconnected = "Kein Internet"
    }

    @Published public var isAuthenticated: Bool = false
    @Published public var currentUser: UserProfile? = nil
    @Published public var serverURL: String? = nil
    @Published public var isRestoringSession: Bool = false
    @Published public var isOfflineMode: Bool = false

    @Published public private(set) var isManualOfflineMode: Bool = false
    @Published public private(set) var cellularStreamingMode: CellularStreamingMode = .dataSaver
    @Published public private(set) var offlineWifiOnly: Bool = true
    @Published public private(set) var wifiAudioQuality: String = "high"

    @Published public private(set) var isPathSatisfied: Bool = true
    @Published public private(set) var networkInterface: NetworkInterfaceKind = .other
    @Published public private(set) var isExpensiveConnection: Bool = false
    @Published public private(set) var isConstrainedConnection: Bool = false
    @Published public private(set) var networkStatusRaw: String = "wird geprüft"
    @Published public private(set) var lastNetworkUpdate: Date = Date()

    @Published public private(set) var isServerUnreachable: Bool = false
    @Published public var serverUnreachablePromptTrack: Track? = nil
    @Published public private(set) var isLocalFallbackModeActive: Bool = false
    @Published public private(set) var showReconnectedToast: Bool = false

    public var allowsOnlineRequests: Bool {
        !isManualOfflineMode
            && isPathSatisfied
            && !(networkInterface == .cellular && cellularStreamingMode == .offlineOnly)
    }

    public var isDataSaverActive: Bool {
        allowsOnlineRequests
            && networkInterface == .cellular
            && (cellularStreamingMode == .dataSaver || isConstrainedConnection)
    }

    public var effectiveAudioQuality: String {
        isDataSaverActive ? "low" : wifiAudioQuality
    }

    public var allowsDownloads: Bool {
        allowsOnlineRequests && !(offlineWifiOnly && networkInterface == .cellular)
    }

    private let pathMonitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.portmusic.network.monitor")
    private var lastPathSatisfied: Bool = true
    private var lastPolicyBlocked: Bool = false
    private var isProbingReconnect: Bool = false
    private var inFlightAuthCheckTask: Task<UserProfile, Error>?
    private var lastVerifiedAuthAt: Date?
    private var inFlightOnlineSyncTask: Task<Void, Never>?
    private var reachabilityProbeTask: Task<Void, Never>?
    private var reconnectedToastTask: Task<Void, Never>?
    private var pendingTrackRequestedAt: Date?
    private var isAppSceneActive: Bool = true

    public var currentToken: String? {
        if let kc = KeychainHelper.shared.getToken(), !kc.isEmpty {
            return kc
        }
        return nil
    }

    private let serverURLStorageKey = "portmusic_server_url"
    private let userStorageKey = "portmusic_auth_user"
    private let tokenBackupKey = "portmusic_auth_token"

    public init() {
        let ud = UserDefaults.standard
        let manualOffline = ud.bool(forKey: PortNetworkFirewall.manualOfflineKey)
        let rawCellular = ud.string(forKey: PortNetworkFirewall.cellularModeKey) ?? CellularStreamingMode.dataSaver.rawValue
        let cellMode = CellularStreamingMode(rawValue: rawCellular) ?? .dataSaver
        let wifiOnly = (ud.object(forKey: PortNetworkFirewall.wifiOnlyDownloadsKey) as? Bool) ?? true
        let rawQual = ud.string(forKey: PortNetworkFirewall.audioQualityKey) ?? "high"
        let wifiQual = (rawQual == "low" || rawQual == "normal") ? "low" : "high"

        self.isManualOfflineMode = manualOffline
        self.cellularStreamingMode = cellMode
        self.offlineWifiOnly = wifiOnly
        self.wifiAudioQuality = wifiQual
        self.isOfflineMode = manualOffline
        self.lastPolicyBlocked = manualOffline

        PortNetworkFirewall.shared.update(
            manualOfflineMode: manualOffline,
            cellularMode: cellMode,
            wifiAudioQuality: wifiQual,
            offlineWifiOnly: wifiOnly
        )

        let storedURL = UserDefaults.standard.string(forKey: serverURLStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = storedURL, !url.isEmpty {
            self.serverURL = PortOriginSecurity.normalizeServerURL(url)
        }

        // Altlast aus früheren Versionen bereinigen: Tokens dürfen niemals im Klartext in UserDefaults liegen
        UserDefaults.standard.removeObject(forKey: tokenBackupKey)

        let token = KeychainHelper.shared.getToken() ?? ""
        let cached = loadCachedUserProfile()

        if let url = self.serverURL, !url.isEmpty, !token.isEmpty {
            // Sofort mit lokal gespeichertem Konto starten (0 ms Start ohne blockierenden Ladebildschirm)
            self.currentUser = cached ?? UserProfile(
                id: "cached_user",
                username: "Offline-Konto",
                email: nil,
                role: "user",
                avatar: nil
            )
            self.isAuthenticated = true
            self.isRestoringSession = false
        } else {
            self.isAuthenticated = false
            self.isRestoringSession = false
        }

        startNetworkMonitoring()
    }

    public func setManualOfflineMode(_ enabled: Bool) {
        guard self.isManualOfflineMode != enabled else { return }
        UserDefaults.standard.set(enabled, forKey: PortNetworkFirewall.manualOfflineKey)
        PortNetworkFirewall.shared.update(manualOfflineMode: enabled)
        self.isManualOfflineMode = enabled
        DebugLogStore.shared.log(
            tag: "net:offline",
            category: .system,
            message: enabled ? "Manueller 100%-Offline-Modus aktiviert (0 Bytes)" : "Manueller Offline-Modus deaktiviert"
        )
        evaluatePolicyAndEnforceTransitions()
    }

    public func setCellularStreamingMode(_ mode: CellularStreamingMode) {
        guard self.cellularStreamingMode != mode else { return }
        UserDefaults.standard.set(mode.rawValue, forKey: PortNetworkFirewall.cellularModeKey)
        PortNetworkFirewall.shared.update(cellularMode: mode)
        self.cellularStreamingMode = mode
        DebugLogStore.shared.log(
            tag: "net:cellular",
            category: .system,
            message: "Mobilfunk-Modus geändert: \(mode.title)"
        )
        evaluatePolicyAndEnforceTransitions()
    }

    public func setOfflineWifiOnly(_ wifiOnly: Bool) {
        guard self.offlineWifiOnly != wifiOnly else { return }
        UserDefaults.standard.set(wifiOnly, forKey: PortNetworkFirewall.wifiOnlyDownloadsKey)
        PortNetworkFirewall.shared.update(offlineWifiOnly: wifiOnly)
        self.offlineWifiOnly = wifiOnly
        if !self.allowsDownloads {
            OfflineDownloadManager.shared.cancelAllActiveDownloads(keepUserMarks: true)
        }
    }

    public func setWifiAudioQuality(_ quality: String) {
        let normalized = (quality == "low" || quality == "normal") ? "low" : "high"
        UserDefaults.standard.set(normalized, forKey: PortNetworkFirewall.audioQualityKey)
        PortNetworkFirewall.shared.update(wifiAudioQuality: normalized)
        self.wifiAudioQuality = normalized
    }

    private func performHardNetworkCut() {
        OfflineDownloadManager.shared.cancelAllActiveDownloads(keepUserMarks: true)
        AudioPlayerManager.shared.enforceHardOfflineCutIfNeeded()
        JamManager.shared.disconnectForOfflinePolicyIfNeeded()
    }

    private func evaluatePolicyAndEnforceTransitions() {
        PortNetworkFirewall.shared.update(
            manualOfflineMode: isManualOfflineMode,
            cellularMode: cellularStreamingMode,
            wifiAudioQuality: wifiAudioQuality,
            offlineWifiOnly: offlineWifiOnly,
            isPathSatisfied: isPathSatisfied,
            isCellular: networkInterface == .cellular,
            isConstrained: isConstrainedConnection
        )

        let policyBlocksNetwork = !allowsOnlineRequests
        let wasBlocked = lastPolicyBlocked
        lastPolicyBlocked = policyBlocksNetwork

        if policyBlocksNetwork {
            if !self.isOfflineMode {
                self.isOfflineMode = true
            }
            self.isServerUnreachable = false
            self.stopServerReachabilityProbe()
            performHardNetworkCut()
            return
        }

        if !allowsDownloads {
            OfflineDownloadManager.shared.cancelAllActiveDownloads(keepUserMarks: true)
        }

        if (wasBlocked || self.isOfflineMode) && self.isAuthenticated {
            Task { @MainActor [weak self] in
                _ = await self?.retryConnection()
            }
        }
    }

    private func startNetworkMonitoring() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            let iface: NetworkInterfaceKind
            if !satisfied {
                iface = .disconnected
            } else if path.usesInterfaceType(.wifi) {
                iface = .wifi
            } else if path.usesInterfaceType(.cellular) {
                iface = .cellular
            } else if path.usesInterfaceType(.wiredEthernet) {
                iface = .wiredEthernet
            } else {
                iface = .other
            }
            let rawStatus: String
            switch path.status {
            case .satisfied: rawStatus = "satisfied"
            case .unsatisfied: rawStatus = "unsatisfied"
            case .requiresConnection: rawStatus = "requiresConnection"
            @unknown default: rawStatus = "unknown"
            }
            let expensive = path.isExpensive
            let constrained = path.isConstrained

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let changed = (self.networkInterface != iface || self.isPathSatisfied != satisfied || self.networkStatusRaw != rawStatus)
                self.isPathSatisfied = satisfied
                self.networkInterface = iface
                self.isExpensiveConnection = expensive
                self.isConstrainedConnection = constrained
                self.networkStatusRaw = rawStatus
                self.lastNetworkUpdate = Date()

                if changed {
                    DebugLogStore.shared.log(
                        tag: "net:path",
                        category: .system,
                        message: "Status=\(rawStatus), Typ=\(iface.rawValue), teuer=\(expensive), sparmodus=\(constrained)"
                    )
                }

                let wasUnsatisfied = !self.lastPathSatisfied
                self.lastPathSatisfied = satisfied

                PortNetworkFirewall.shared.update(
                    isPathSatisfied: satisfied,
                    isCellular: iface == .cellular,
                    isConstrained: constrained
                )

                if !self.allowsOnlineRequests {
                    self.lastPolicyBlocked = true
                    self.isOfflineMode = true
                    self.isServerUnreachable = false
                    self.stopServerReachabilityProbe()
                    self.performHardNetworkCut()
                } else {
                    let wasBlocked = self.lastPolicyBlocked
                    self.lastPolicyBlocked = false
                    if !self.allowsDownloads {
                        OfflineDownloadManager.shared.cancelAllActiveDownloads(keepUserMarks: true)
                    }
                    if (wasUnsatisfied || wasBlocked || self.isOfflineMode) && self.isAuthenticated {
                        _ = await self.retryConnection()
                    }
                }
            }
        }
        pathMonitor.start(queue: monitorQueue)
    }

    // MARK: - Sitzungswiederherstellung im Hintergrund (Offline-First)

    public func restoreSession() async {
        guard let storedURL = UserDefaults.standard.string(forKey: serverURLStorageKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !storedURL.isEmpty else {
            self.serverURL = nil
            self.isAuthenticated = false
            self.currentUser = nil
            self.isRestoringSession = false
            return
        }

        self.serverURL = storedURL

        let token = currentToken ?? ""
        let cached = loadCachedUserProfile()

        if token.isEmpty && cached == nil {
            self.isAuthenticated = false
            self.currentUser = nil
            self.isRestoringSession = false
            return
        }

        // Sofort im eingeloggten Konto bleiben, waehrend im Hintergrund geprueft wird
        if self.currentUser == nil {
            self.currentUser = cached ?? UserProfile(
                id: "cached_user",
                username: "Offline-Konto",
                email: nil,
                role: "user",
                avatar: nil
            )
        }
        self.isAuthenticated = true
        self.isRestoringSession = false

        guard !token.isEmpty else {
            self.isOfflineMode = true
            return
        }

        guard allowsOnlineRequests else {
            self.isOfflineMode = true
            performHardNetworkCut()
            return
        }

        do {
            let profile = try await performCoalescedCheckAuth(serverURL: storedURL, token: token, timeout: 3.5)
            guard !Task.isCancelled,
                  self.serverURL == storedURL,
                  self.currentToken == token else {
                return
            }
            self.currentUser = profile
            self.isAuthenticated = true
            let wasOfflineOrUnreachable = self.isOfflineMode || self.isServerUnreachable
            self.isOfflineMode = false
            cacheUserProfile(profile)
            handleRecoveredReachability(wasUnreachable: wasOfflineOrUnreachable)
            await handleOnlineSyncAfterReconnect(serverURL: storedURL, token: token)
        } catch let error as AuthError {
            guard !Task.isCancelled,
                  self.serverURL == storedURL,
                  self.currentToken == token else {
                return
            }
            switch error {
            case .unauthorized, .sessionExpired, .invalidCredentials:
                // Nur abmelden, wenn der Server explizit 401/ungueltig geantwortet hat
                KeychainHelper.shared.deleteToken()
                UserDefaults.standard.removeObject(forKey: tokenBackupKey)
                clearCachedUserProfile()
                self.currentUser = nil
                self.isAuthenticated = false
                self.isOfflineMode = false
                self.isServerUnreachable = false
                self.stopServerReachabilityProbe()
            case .networkError, .serverError, .tooManyAttempts, .invalidCode, .captchaRequired, .unknown:
                // Server nicht erreichbar / anderes WLAN / kein Internet -> Eingeloggt im Offline-Modus bleiben
                self.isOfflineMode = true
                self.isAuthenticated = true
                if self.allowsOnlineRequests {
                    self.markServerUnreachableAndProbe()
                }
            }
        } catch {
            guard !Task.isCancelled,
                  self.serverURL == storedURL,
                  self.currentToken == token else {
                return
            }
            // Transportfehler -> Konto behalten, Offline-Modus aktivieren
            self.isOfflineMode = true
            self.isAuthenticated = true
            if self.allowsOnlineRequests {
                self.markServerUnreachableAndProbe()
            }
        }
    }

    @discardableResult
    public func retryConnection() async -> Bool {
        guard allowsOnlineRequests else {
            self.isOfflineMode = true
            self.isServerUnreachable = false
            self.stopServerReachabilityProbe()
            return false
        }
        guard !isProbingReconnect,
              let storedURL = serverURL, !storedURL.isEmpty,
              let token = currentToken, !token.isEmpty else {
            return false
        }
        isProbingReconnect = true
        defer { isProbingReconnect = false }

        do {
            let profile = try await performCoalescedCheckAuth(serverURL: storedURL, token: token, timeout: 4.0)
            guard !Task.isCancelled,
                  self.isAuthenticated,
                  self.serverURL == storedURL,
                  self.currentToken == token else {
                return false
            }
            guard allowsOnlineRequests else {
                self.isOfflineMode = true
                self.isServerUnreachable = false
                self.stopServerReachabilityProbe()
                return false
            }
            let wasOffline = self.isOfflineMode || self.isServerUnreachable
            self.currentUser = profile
            self.isAuthenticated = true
            self.isOfflineMode = false
            cacheUserProfile(profile)
            handleRecoveredReachability(wasUnreachable: wasOffline)
            await handleOnlineSyncAfterReconnect(serverURL: storedURL, token: token)
            guard !Task.isCancelled, self.isAuthenticated else { return false }
            if wasOffline {
                NotificationCenter.default.post(name: .portMusicDidReconnect, object: nil)
            }
            return true
        } catch let error as AuthError {
            guard !Task.isCancelled,
                  self.isAuthenticated,
                  self.serverURL == storedURL,
                  self.currentToken == token else {
                return false
            }
            switch error {
            case .unauthorized, .sessionExpired, .invalidCredentials:
                logout()
                return false
            default:
                self.isOfflineMode = true
                if self.allowsOnlineRequests {
                    self.markServerUnreachableAndProbe()
                }
                return false
            }
        } catch {
            guard !Task.isCancelled,
                  self.isAuthenticated,
                  self.serverURL == storedURL,
                  self.currentToken == token else {
                return false
            }
            self.isOfflineMode = true
            if self.allowsOnlineRequests {
                self.markServerUnreachableAndProbe()
            }
            return false
        }
    }

    private func performCoalescedCheckAuth(serverURL: String, token: String, timeout: TimeInterval) async throws -> UserProfile {
        if let existing = inFlightAuthCheckTask {
            return try await existing.value
        }
        let task = Task<UserProfile, Error> {
            try await AuthService.shared.checkAuth(serverURL: serverURL, token: token, timeout: timeout)
        }
        inFlightAuthCheckTask = task
        do {
            let profile = try await task.value
            inFlightAuthCheckTask = nil
            lastVerifiedAuthAt = Date()
            return profile
        } catch {
            inFlightAuthCheckTask = nil
            throw error
        }
    }

    private func handleOnlineSyncAfterReconnect(serverURL: String, token: String) async {
        guard allowsOnlineRequests else { return }
        if let existing = inFlightOnlineSyncTask {
            await existing.value
            return
        }
        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self, self.allowsOnlineRequests else { return }
            async let statsUpload: Void = MusicService.shared.syncListeningStatsWithServer(serverURL: serverURL, token: token)
            async let favUpload: Void = FavoritesManager.shared.syncPendingWithServer(serverURL: serverURL, token: token)
            _ = await (statsUpload, favUpload)

            async let historyTask = MusicService.shared.fetchStatsAndHistory(serverURL: serverURL, token: token)
            async let favsTask = MusicService.shared.fetchFavorites(serverURL: serverURL, token: token, forceRefresh: true)
            let (syncedHistory, syncedFavorites) = await (historyTask, favsTask)
            AudioPlayerManager.shared.mergeServerHistory(syncedHistory)

            // Hintergrund-Reparaturen leicht verzoegern, damit Home-Discovery beim Start Vorrang hat
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled, self.allowsOnlineRequests else { return }
            if self.allowsDownloads {
                await OfflineDownloadManager.shared.syncSavedPlaylistsOnReconnect(
                    serverURL: serverURL,
                    token: token,
                    prefetchedFavorites: syncedFavorites
                )
            }
            await OfflineDownloadManager.shared.repairMissingLyricsIfNeeded(serverURL: serverURL, token: token)
        }
        inFlightOnlineSyncTask = task
        await task.value
        inFlightOnlineSyncTask = nil
    }

    public func setOfflineMode(_ offline: Bool) {
        let effectiveOffline = offline || !allowsOnlineRequests
        if self.isOfflineMode != effectiveOffline {
            let becameOnline = (self.isOfflineMode == true && effectiveOffline == false)
            self.isOfflineMode = effectiveOffline
            if effectiveOffline {
                if allowsOnlineRequests && isAuthenticated {
                    markServerUnreachableAndProbe()
                } else {
                    isServerUnreachable = false
                    stopServerReachabilityProbe()
                }
                performHardNetworkCut()
            } else if becameOnline, let url = serverURL, let tok = currentToken, !url.isEmpty, !tok.isEmpty {
                handleRecoveredReachability(wasUnreachable: true)
                Task {
                    await handleOnlineSyncAfterReconnect(serverURL: url, token: tok)
                    NotificationCenter.default.post(name: .portMusicDidReconnect, object: nil)
                }
            }
        }
    }

    public func setAppSceneActive(_ active: Bool) {
        self.isAppSceneActive = active
        if active && isServerUnreachable && allowsOnlineRequests && isAuthenticated {
            startServerReachabilityProbeIfNeeded()
            Task { @MainActor [weak self] in
                _ = await self?.retryConnection()
            }
        }
    }

    public func notifyUnreachableOnlineTrackTap(_ track: Track) {
        self.isLocalFallbackModeActive = false
        self.serverUnreachablePromptTrack = track
        self.pendingTrackRequestedAt = Date()
        if allowsOnlineRequests && isAuthenticated {
            self.isOfflineMode = true
            markServerUnreachableAndProbe()
            Task { @MainActor [weak self] in
                _ = await self?.retryConnection()
            }
        }
    }

    public func dismissUnreachablePromptForLocalMusic() {
        self.isLocalFallbackModeActive = true
        self.serverUnreachablePromptTrack = nil
        self.pendingTrackRequestedAt = nil
        NotificationCenter.default.post(name: .portMusicNavigateToLocalMusic, object: nil)
    }

    public func openServerSwitcherFromUnreachablePrompt() {
        self.serverUnreachablePromptTrack = nil
        self.pendingTrackRequestedAt = nil
        NotificationCenter.default.post(name: .portMusicOpenServerSettings, object: nil)
    }

    public func dismissUnreachableBanner() {
        self.serverUnreachablePromptTrack = nil
        self.pendingTrackRequestedAt = nil
    }

    private func markServerUnreachableAndProbe() {
        guard allowsOnlineRequests, isAuthenticated else {
            isServerUnreachable = false
            stopServerReachabilityProbe()
            return
        }
        if !isServerUnreachable {
            isServerUnreachable = true
        }
        startServerReachabilityProbeIfNeeded()
    }

    private func stopServerReachabilityProbe() {
        reachabilityProbeTask?.cancel()
        reachabilityProbeTask = nil
    }

    private func startServerReachabilityProbeIfNeeded() {
        guard reachabilityProbeTask == nil,
              allowsOnlineRequests,
              isAuthenticated,
              isOfflineMode else {
            return
        }
        reachabilityProbeTask = Task { @MainActor [weak self] in
            var attempt = 0
            let intervalsSeconds: [UInt64] = [6, 8, 12, 18, 25, 30]
            while !Task.isCancelled {
                guard let self,
                      self.isAuthenticated,
                      self.isOfflineMode,
                      self.allowsOnlineRequests else {
                    break
                }
                let waitSec = intervalsSeconds[min(attempt, intervalsSeconds.count - 1)]
                try? await Task.sleep(nanoseconds: waitSec * 1_000_000_000)
                if Task.isCancelled { break }
                guard self.isAuthenticated, self.isOfflineMode, self.allowsOnlineRequests else {
                    break
                }
                guard self.isAppSceneActive else {
                    attempt = min(attempt + 1, intervalsSeconds.count - 1)
                    continue
                }
                let ok = await self.retryConnection()
                if ok {
                    break
                }
                attempt += 1
            }
            self?.reachabilityProbeTask = nil
        }
    }

    private func handleRecoveredReachability(wasUnreachable: Bool) {
        stopServerReachabilityProbe()
        let pendingTrack: Track? = {
            guard let t = serverUnreachablePromptTrack,
                  let requestedAt = pendingTrackRequestedAt,
                  Date().timeIntervalSince(requestedAt) <= 25.0 else {
                return nil
            }
            return t
        }()
        let wasLocalFallback = isLocalFallbackModeActive
        isServerUnreachable = false
        isLocalFallbackModeActive = false
        serverUnreachablePromptTrack = nil
        pendingTrackRequestedAt = nil

        if wasUnreachable {
            reconnectedToastTask?.cancel()
            showReconnectedToast = true
            reconnectedToastTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                guard !Task.isCancelled else { return }
                self?.showReconnectedToast = false
            }
        }

        if let trackToResume = pendingTrack, !wasLocalFallback, !AudioPlayerManager.shared.isPlaying {
            let srv = self.serverURL
            AudioPlayerManager.shared.play(
                track: trackToResume,
                from: [],
                serverURL: srv,
                sourceContext: "reconnect_resume"
            )
        }
    }

    nonisolated public static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        let nsErr = error as NSError
        return nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled
    }

    /// Vermeidet falschen Offline-Modus bei abgebrochenen Tasks oder einzelnen fehlerhaften Streams,
    /// solange iOS noch aktive Netzwerkverbindung meldet — prüft stattdessen zuerst /api/auth/check.
    public func reportSuspectedConnectionFailure(_ error: Error? = nil, failedTrack: Track? = nil) {
        if let err = error, Self.isCancellationError(err) {
            return
        }
        if let tr = failedTrack, !tr.isLive {
            self.serverUnreachablePromptTrack = tr
            self.pendingTrackRequestedAt = Date()
        }
        if !allowsOnlineRequests {
            setOfflineMode(true)
            return
        }
        Task { @MainActor [weak self] in
            _ = await self?.retryConnection()
        }
    }

    // MARK: - Anmeldung & Abmeldung

    public func clearAllLocalUserData() {
        AudioPlayerManager.shared.clearResumeAndPlayerForLogout()
        JamManager.shared.leaveJam()
        OfflineDownloadManager.shared.removeAllDownloads()
        FavoritesManager.shared.resetAll()
        MusicService.shared.resetLocalListeningStats()
        MusicService.shared.clearAllCaches()
        PodcastProgressStore.shared.resetAll()
        PortImageCache.shared.clearAllCache()
        clearCachedUserProfile()

        let ud = UserDefaults.standard
        for key in ud.dictionaryRepresentation().keys {
            if key.hasPrefix("pm_avatar_svg_")
                || key.hasPrefix("port-musik-avatar-cache-v1:")
                || key.hasPrefix("port_playlist_downloaded_") {
                ud.removeObject(forKey: key)
            }
        }
    }

    public func loginSuccess(user: UserProfile, token: String, serverURL: String) {
        let normalizedServer = PortOriginSecurity.normalizeServerURL(serverURL)
        let prevUser = self.currentUser ?? loadCachedUserProfile()
        let prevServer = self.serverURL.map { PortOriginSecurity.normalizeServerURL($0) }
        if (prevUser != nil && prevUser?.id != user.id)
            || (prevServer != nil && !prevServer!.isEmpty && prevServer?.lowercased() != normalizedServer.lowercased()) {
            clearAllLocalUserData()
        }

        UserDefaults.standard.removeObject(forKey: tokenBackupKey)
        if !token.isEmpty {
            KeychainHelper.shared.saveToken(token)
            if !normalizedServer.isEmpty {
                KeychainHelper.shared.set(token, forKey: "portmusic_token_\(normalizedServer.lowercased())")
            }
        }
        updateServerURL(normalizedServer)
        cacheUserProfile(user)

        self.currentUser = user
        self.isAuthenticated = true
        self.isOfflineMode = false
        self.isServerUnreachable = false
        self.isLocalFallbackModeActive = false
        self.serverUnreachablePromptTrack = nil
        self.pendingTrackRequestedAt = nil
        self.stopServerReachabilityProbe()
        self.isRestoringSession = false
    }

    public func logout(revokeOnServer: Bool = true) {
        let oldToken = KeychainHelper.shared.getToken()
        let oldServer = self.serverURL

        stopServerReachabilityProbe()
        reconnectedToastTask?.cancel()
        reconnectedToastTask = nil
        self.isServerUnreachable = false
        self.isLocalFallbackModeActive = false
        self.serverUnreachablePromptTrack = nil
        self.pendingTrackRequestedAt = nil
        self.showReconnectedToast = false

        KeychainHelper.shared.deleteToken()
        if let srv = oldServer, !srv.isEmpty {
            let normSrv = PortOriginSecurity.normalizeServerURL(srv)
            KeychainHelper.shared.delete(forKey: "portmusic_token_\(normSrv.lowercased())")
            KeychainHelper.shared.delete(forKey: "portmusic_token_\(srv.lowercased())")
        }
        UserDefaults.standard.removeObject(forKey: tokenBackupKey)
        clearCachedUserProfile()
        clearAllLocalUserData()

        inFlightAuthCheckTask?.cancel()
        inFlightAuthCheckTask = nil
        lastVerifiedAuthAt = nil
        inFlightOnlineSyncTask?.cancel()
        inFlightOnlineSyncTask = nil

        self.currentUser = nil
        self.isAuthenticated = false
        self.isOfflineMode = false
        self.isRestoringSession = false

        if revokeOnServer, allowsOnlineRequests, let srv = oldServer, !srv.isEmpty, let tok = oldToken, !tok.isEmpty {
            Task {
                await AuthService.shared.logout(serverURL: srv, token: tok)
            }
        }
    }

    public func updateServerURL(_ url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.isEmpty ? "" : PortOriginSecurity.normalizeServerURL(trimmed)
        UserDefaults.standard.set(normalized, forKey: serverURLStorageKey)
        self.serverURL = normalized.isEmpty ? nil : normalized
    }

    public func refreshUserProfile(force: Bool = false) async {
        guard allowsOnlineRequests else { return }
        if !force,
           inFlightAuthCheckTask == nil,
           let last = lastVerifiedAuthAt,
           Date().timeIntervalSince(last) < 10.0 {
            return
        }
        guard let storedURL = serverURL ?? UserDefaults.standard.string(forKey: serverURLStorageKey),
              let token = currentToken, !token.isEmpty else { return }
        do {
            let profile = try await performCoalescedCheckAuth(serverURL: storedURL, token: token, timeout: 4.5)
            self.currentUser = profile
            self.isOfflineMode = false
            cacheUserProfile(profile)
        } catch let error as AuthError {
            if case .networkError = error {
                self.reportSuspectedConnectionFailure(error)
            }
        } catch {
            self.reportSuspectedConnectionFailure(error)
        }
    }

    // MARK: - Lokaler Profil-Cache

    private func cacheUserProfile(_ profile: UserProfile) {
        if let data = try? JSONEncoder().encode(profile) {
            UserDefaults.standard.set(data, forKey: userStorageKey)
        }
    }

    private func clearCachedUserProfile() {
        UserDefaults.standard.removeObject(forKey: userStorageKey)
    }

    public func loadCachedUserProfile() -> UserProfile? {
        guard let data = UserDefaults.standard.data(forKey: userStorageKey) else { return nil }
        return try? JSONDecoder().decode(UserProfile.self, from: data)
    }
}
