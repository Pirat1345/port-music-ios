import Foundation
import Combine
import UIKit

@MainActor
public final class JamManager: ObservableObject {
    public static let shared = JamManager()

    // MARK: - BeatSync NTP Konstanten (Schlank & WLAN/Mobilfunk-resistent)
    public static let maxNTPMeasurements: Int = 16
    public static let burstProbeCount: Int = 8
    public static let initialNTPIntervalMs: Double = 250.0
    public static let steadyNTPIntervalMs: Double = 4000.0
    public static let probeGapMs: Double = 25.0
    public static let probeGapToleranceMs: Double = 20.0
    public static let livenessPingTimeoutMs: Double = 12_000.0
    public static let staleResponseTimeoutMs: Double = 28_000.0

    // MARK: - Low-Frequency Session State (keine Timer-Updates hierauf!)
    @Published public private(set) var isInJam: Bool = false
    @Published public private(set) var currentJamId: String? = nil
    @Published public private(set) var currentJamName: String? = nil
    @Published public private(set) var jamMode: String = "democratic"
    @Published public private(set) var isPublic: Bool = true
    @Published public private(set) var clockDeviceId: String? = nil
    @Published public private(set) var connectionState: JamConnectionState = .disconnected
    @Published public private(set) var activeJams: [ActiveJamDTO] = []
    @Published public private(set) var isLoadingJams: Bool = false
    @Published public private(set) var members: [JamWSClientInfo] = []
    @Published public private(set) var queueTracks: [Track] = []
    @Published public private(set) var currentTrack: Track? = nil
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var isBuffering: Bool = false
    @Published public private(set) var audioOutputEnabled: Bool = true
    @Published public var globalVolume: Double = 1.0
    @Published public private(set) var nudgeMs: Double = 0.0
    @Published public var errorMessage: String? = nil

    public let clientId: String
    public var displayName: String {
        SessionManager.shared.currentUser?.displayName
            ?? SessionManager.shared.currentUser?.username
            ?? UIDevice.current.name
    }

    public var isClockMaster: Bool {
        if let cid = clockDeviceId, cid == clientId {
            return true
        }
        return members.first(where: { $0.clientId == clientId })?.isAdmin ?? false
    }

    public var canControlPlayback: Bool {
        if jamMode != "master" { return true }
        return isClockMaster
    }

    private var shouldAutoAdvanceTrackEnd: Bool {
        guard canControlPlayback, !members.isEmpty else { return false }
        if isClockMaster || members.count == 1 {
            return true
        }
        return members.first?.clientId == clientId
    }

    // MARK: - Interne Clock, Socket, History & Outbox State
    private var webSocketTask: URLSessionWebSocketTask? = nil
    private var wsSession: URLSession? = nil
    private var wsDelegateProxy: JamWebSocketDelegate? = nil
    private var activeServerURL: String = ""
    private var isIntentionalDisconnect: Bool = false
    private var reconnectAttempts: Int = 0
    private var reconnectWorkItem: DispatchWorkItem? = nil
    private var ntpTimerWorkItem: DispatchWorkItem? = nil
    private var volumeThrottleWorkItem: DispatchWorkItem? = nil
    private var pendingVolumeToSend: Double? = nil
    private var pendingOutboundMessages: [[String: Any]] = []
    private var pendingStartPositionByTrackId: [String: Double] = [:]

    private var pastTracks: [Track] = []
    private var isNavigatingBackward: Bool = false
    private var lastPreviousTapDate: Date? = nil
    private var isExtendingQueue: Bool = false
    private var didRequestInitialNTPSync: Bool = false

    private let clockAnchorWallMs: Double
    private let clockAnchorUptimeMs: Double

    private var probeGroupCounter: UInt64 = 0
    private var pendingProbes: [String: Double] = [:]
    private var pendingFirstProbe: JamNTPMeasurement? = nil
    private var pendingFirstProbeGroupId: UInt64? = nil
    private var measurements: [(measurement: JamNTPMeasurement, isPure: Bool)] = []
    private var rawMinRttMs: Double = .infinity
    private var internalClockOffsetMs: Double = 0.0
    private var internalMinRttMs: Double = 0.0
    private var pureCount: Int = 0
    private var impureCount: Int = 0
    private var lastTelemetryPublishUptimeMs: Double = 0.0
    private var lastServerMessageUptimeMs: Double = 0.0
    private var lastLoadedPlaybackSignature: String? = nil

    private let nudgeStorageKey = "port_music_jam_nudge_ms"
    private let audioOutputStorageKey = "port_music_jam_audio_output_enabled"
    private let engine = JamAudioEngine.shared
    private let progressStore = JamProgressStore.shared

    private init() {
        self.clientId = "ios_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10)
        self.clockAnchorWallMs = Date().timeIntervalSince1970 * 1000.0
        self.clockAnchorUptimeMs = ProcessInfo.processInfo.systemUptime * 1000.0

        if UserDefaults.standard.object(forKey: nudgeStorageKey) != nil {
            let saved = UserDefaults.standard.double(forKey: nudgeStorageKey)
            if saved.isFinite {
                self.nudgeMs = saved
            }
        }
        if UserDefaults.standard.object(forKey: audioOutputStorageKey) != nil {
            let savedAudioOut = UserDefaults.standard.bool(forKey: audioOutputStorageKey)
            self.audioOutputEnabled = savedAudioOut
            self.engine.audioOutputEnabled = savedAudioOut
        }

        setupAudioEngineCallbacks()
        setupAppLifecycleObservers()
    }

    private func setupAudioEngineCallbacks() {
        engine.serverTimeProvider = { [weak self] in
            self?.estimatedServerTimeMs() ?? (Date().timeIntervalSince1970 * 1000.0)
        }
        engine.onTrackEnded = { [weak self] finishedTrackId in
            Task { @MainActor [weak self] in
                self?.handleLocalTrackEnded(finishedTrackId: finishedTrackId)
            }
        }
        engine.onPlaybackStateChanged = { [weak self] playing, pos, dur, isMilestone in
            Task { @MainActor [weak self] in
                guard let self = self, self.isInJam else { return }
                let playingChanged = (self.isPlaying != playing)
                if playingChanged {
                    self.isPlaying = playing
                }
                self.progressStore.currentPosition = pos
                if dur > 0 {
                    self.progressStore.duration = dur
                }
                AudioPlayerManager.shared.applyJamExternalPlaybackState(
                    track: self.currentTrack,
                    isPlaying: playing,
                    currentTime: pos,
                    duration: dur > 0 ? dur : (self.currentTrack?.durationSeconds ?? 0),
                    queue: self.queueTracks,
                    shouldUpdateNowPlaying: isMilestone || playingChanged
                )
            }
        }
        engine.onAudioRouteChanged = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self, self.isInJam, self.connectionState == .connected else { return }
                self.sendCodedProbePair()
            }
        }
    }

    private func setupAppLifecycleObservers() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isInJam else { return }
                if self.connectionState == .connected {
                    self.sendCodedProbePair()
                    self.requestSync()
                } else {
                    self.connectWebSocket()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: .portMusicDidReconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isInJam else { return }
                if self.connectionState != .connected {
                    self.connectWebSocket()
                }
            }
        }
    }

    // MARK: - Wall-Clock-Anchored NTP Server Estimate (immune to iOS sleep drift)

    public func monotonicEpochNowMs() -> Double {
        return Date().timeIntervalSince1970 * 1000.0
    }

    public func estimatedServerTimeMs() -> Double {
        return monotonicEpochNowMs() + internalClockOffsetMs
    }

    // MARK: - REST API (/api/jams)

    private func cleanHTTPBase(_ serverURL: String) -> String {
        return PortOriginSecurity.normalizeServerURL(serverURL)
    }

    private func authorizedRequest(url: URL, method: String = "GET", body: Data? = nil) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = 10.0
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("PortMusic-iOS", forHTTPHeaderField: "User-Agent")
        req.setValue("iPhone", forHTTPHeaderField: "X-Device-Model")
        req.setValue(AuthService.shared.deviceId, forHTTPHeaderField: "X-Device-ID")
        PortOriginSecurity.attachSessionAuthIfSameOrigin(
            to: &req,
            token: SessionManager.shared.currentToken,
            serverURL: activeServerURL.isEmpty ? SessionManager.shared.serverURL : activeServerURL
        )
        if let body = body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    public func fetchActiveJams(serverURL: String) async {
        guard PortNetworkFirewall.shared.allowsOnlineRequests else { return }
        let base = cleanHTTPBase(serverURL)
        guard !base.isEmpty, let url = URL(string: "\(base)/api/jams") else { return }

        isLoadingJams = true
        defer { isLoadingJams = false }

        do {
            var req = authorizedRequest(url: url)
            PortOriginSecurity.attachSessionAuthIfSameOrigin(
                to: &req,
                token: SessionManager.shared.currentToken,
                serverURL: base
            )
            let (data, response) = try await PortOriginSecurity.sharedPolicySession.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return }
            let decoded = try JSONDecoder().decode(JamsListResponse.self, from: data)
            let filtered = decoded.jams.filter { $0.isPublic || $0.jamId == currentJamId }
            self.activeJams = filtered

            if let curId = currentJamId, let cur = decoded.jams.first(where: { $0.jamId == curId }) {
                self.clockDeviceId = cur.clockDeviceId
                self.jamMode = cur.mode
                if let name = cur.jamName, !name.isEmpty {
                    self.currentJamName = name
                }
            }
        } catch {
            print("[JamManager] fetchActiveJams error: \(error)")
        }
    }

    public func createJam(
        name: String? = nil,
        mode: String = "democratic",
        isPublic: Bool = true,
        serverURL: String
    ) async {
        guard PortNetworkFirewall.shared.allowsOnlineRequests else {
            self.errorMessage = "Offline-Modus aktiv."
            return
        }
        let base = cleanHTTPBase(serverURL)
        guard !base.isEmpty, let url = URL(string: "\(base)/api/jams/create") else {
            self.errorMessage = "Ungültige Server-URL."
            return
        }

        let resolvedName = (name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "Jam von \(displayName)"
        let payload = CreateJamRequest(
            jamName: resolvedName,
            mode: mode,
            isPublic: isPublic,
            clockDeviceId: clientId
        )

        do {
            let body = try JSONEncoder().encode(payload)
            var req = authorizedRequest(url: url, method: "POST", body: body)
            PortOriginSecurity.attachSessionAuthIfSameOrigin(
                to: &req,
                token: SessionManager.shared.currentToken,
                serverURL: base
            )
            let (data, response) = try await PortOriginSecurity.sharedPolicySession.data(for: req)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                self.errorMessage = "Jam konnte nicht erstellt werden."
                return
            }
            let created = try JSONDecoder().decode(CreateJamResponse.self, from: data)

            let handoffTrack = AudioPlayerManager.shared.currentTrack
            let handoffQueue = AudioPlayerManager.shared.queue
            let handoffPos = AudioPlayerManager.shared.currentTime
            let handoffRecent = AudioPlayerManager.shared.recentTracks

            enterSession(
                jamId: created.jamId,
                jamName: created.jamName,
                mode: created.mode,
                isPublic: created.isPublic,
                clockDeviceId: clientId,
                serverURL: base
            )

            // Sofortiges Einreihen des laufenden Songs + Queue über die Outbox (kein 250ms Blind-Sleep-Rennen!)
            if let track = handoffTrack, !track.isLive {
                var initialQueue: [Track]
                if handoffQueue.count > 1 {
                    initialQueue = handoffQueue
                } else if handoffRecent.count > 1 {
                    initialQueue = [track] + handoffRecent.filter { $0.id != track.id && !$0.isLive }
                } else {
                    initialQueue = [track]
                }
                playTrackInJam(
                    track,
                    queue: initialQueue,
                    startAt: handoffPos > 1.0 ? handoffPos : 0.0
                )
                if initialQueue.count <= 2 && !SessionManager.shared.isOfflineMode {
                    Task { @MainActor [weak self] in
                        await self?.prefillUpcomingQueueIfNeeded()
                    }
                }
            } else if !handoffQueue.isEmpty {
                let playableQueue = handoffQueue.filter { !$0.isLive }
                if !playableQueue.isEmpty {
                    syncQueue(playableQueue)
                }
            }

            await fetchActiveJams(serverURL: base)
        } catch {
            self.errorMessage = "Verbindungsfehler beim Erstellen des Jams."
            print("[JamManager] createJam error: \(error)")
        }
    }

    public func joinJam(jamId: String, serverURL: String) async {
        let cleanedId = jamId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedId.isEmpty else { return }

        let base = cleanHTTPBase(serverURL)
        guard !base.isEmpty else {
            self.errorMessage = "Keine Server-URL konfiguriert."
            return
        }

        if let existing = activeJams.first(where: { $0.jamId == cleanedId }) {
            enterSession(
                jamId: existing.jamId,
                jamName: existing.jamName ?? cleanedId,
                mode: existing.mode,
                isPublic: existing.isPublic,
                clockDeviceId: existing.clockDeviceId,
                serverURL: base
            )
        } else {
            enterSession(
                jamId: cleanedId,
                jamName: cleanedId,
                mode: "democratic",
                isPublic: true,
                clockDeviceId: nil,
                serverURL: base
            )
        }

        await fetchActiveJams(serverURL: base)
    }

    public func setMode(_ newMode: String) async {
        guard PortNetworkFirewall.shared.allowsOnlineRequests,
              let jamId = currentJamId, !activeServerURL.isEmpty else { return }
        let encodedId = jamId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? jamId
        guard let url = URL(string: "\(activeServerURL)/api/jams/\(encodedId)/mode") else { return }
        guard let body = try? JSONSerialization.data(withJSONObject: ["mode": newMode]) else { return }

        do {
            let (_, response) = try await PortOriginSecurity.sharedPolicySession.data(for: authorizedRequest(url: url, method: "PUT", body: body))
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                self.jamMode = newMode
            }
        } catch {
            print("[JamManager] setMode error: \(error)")
        }
    }

    public func leaveJam() {
        isIntentionalDisconnect = true
        stopNTPTimers()
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        volumeThrottleWorkItem?.cancel()
        volumeThrottleWorkItem = nil
        pendingVolumeToSend = nil
        pendingOutboundMessages.removeAll()
        pendingStartPositionByTrackId.removeAll()

        if let jamId = currentJamId {
            if connectionState == .connected {
                sendJSON([
                    "type": "LEAVE_ROOM",
                    "room_id": jamId,
                    "client_id": clientId
                ])
            }

            if SessionManager.shared.allowsOnlineRequests,
               !activeServerURL.isEmpty, let url = URL(string: "\(activeServerURL)/api/jams/leave"),
               let body = try? JSONSerialization.data(withJSONObject: ["jamId": jamId]) {
                let req = authorizedRequest(url: url, method: "POST", body: body)
                Task.detached {
                    _ = try? await PortOriginSecurity.sharedPolicySession.data(for: req)
                }
            }
        }

        closeWebSocketOnly()
        engine.stopAll()
        resetNTPState()
        progressStore.reset()

        self.isInJam = false
        self.currentJamId = nil
        self.currentJamName = nil
        self.clockDeviceId = nil
        self.members = []
        self.queueTracks = []
        self.pastTracks = []
        self.isExtendingQueue = false
        self.currentTrack = nil
        self.isPlaying = false
        self.lastLoadedPlaybackSignature = nil
        self.connectionState = .disconnected
        self.errorMessage = nil

        AudioPlayerManager.shared.applyJamExited()

        if SessionManager.shared.allowsOnlineRequests, !activeServerURL.isEmpty {
            let srv = activeServerURL
            Task { await fetchActiveJams(serverURL: srv) }
        }
    }

    public func disconnectForOfflinePolicyIfNeeded() {
        guard !SessionManager.shared.allowsOnlineRequests else { return }
        reconnectWorkItem?.cancel()
        isIntentionalDisconnect = true
        if isInJam {
            leaveJam()
        } else {
            closeWebSocketOnly()
            engine.stopAll()
        }
    }

    // MARK: - Session & WebSocket Lifecycle

    private func enterSession(
        jamId: String,
        jamName: String,
        mode: String,
        isPublic: Bool,
        clockDeviceId: String?,
        serverURL: String
    ) {
        AudioPlayerManager.shared.pauseAndPrepareForJam()
        errorMessage = nil
        isIntentionalDisconnect = false
        reconnectAttempts = 0
        lastLoadedPlaybackSignature = nil
        pendingOutboundMessages.removeAll()
        pendingStartPositionByTrackId.removeAll()
        pastTracks.removeAll()
        isExtendingQueue = false
        didRequestInitialNTPSync = false

        self.activeServerURL = serverURL
        self.currentJamId = jamId
        self.currentJamName = jamName
        self.jamMode = mode
        self.isPublic = isPublic
        self.clockDeviceId = clockDeviceId
        self.isInJam = true

        connectWebSocket()
    }

    private func buildWebSocketURL() -> URL? {
        guard let jamId = currentJamId, !activeServerURL.isEmpty else { return nil }
        let wsBase = PortOriginSecurity.normalizeWebSocketBaseURL(activeServerURL)

        guard var comps = URLComponents(string: "\(wsBase)/ws/jam") else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "room", value: jamId),
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "name", value: displayName)
        ]
        return comps.url
    }

    private func connectWebSocket() {
        guard isInJam,
              !isIntentionalDisconnect,
              SessionManager.shared.allowsOnlineRequests,
              let wsURL = buildWebSocketURL() else { return }

        closeWebSocketOnly()
        connectionState = reconnectAttempts > 0 ? .reconnecting : .connecting

        var request = URLRequest(url: wsURL)
        request.timeoutInterval = 10.0
        request.setValue("PortMusic-iOS", forHTTPHeaderField: "User-Agent")
        request.setValue("iPhone", forHTTPHeaderField: "X-Device-Model")
        request.setValue(AuthService.shared.deviceId, forHTTPHeaderField: "X-Device-ID")
        if let tok = SessionManager.shared.currentToken, !tok.isEmpty {
            request.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        }

        let config = URLSessionConfiguration.default
        PortNetworkFirewall.applyPolicy(to: config)
        let proxy = JamWebSocketDelegate(
            onOpen: { [weak self] openedTask in
                Task { @MainActor [weak self] in
                    guard let self = self, self.webSocketTask === openedTask, self.isInJam else { return }
                    self.connectionState = .connected
                    self.reconnectAttempts = 0
                    self.errorMessage = nil
                    self.lastServerMessageUptimeMs = ProcessInfo.processInfo.systemUptime * 1000.0
                    if let jamId = self.currentJamId {
                        self.sendJSONImmediate([
                            "type": "JOIN_ROOM",
                            "room_id": jamId,
                            "client_id": self.clientId,
                            "display_name": self.displayName
                        ])
                        self.sendJSONImmediate([
                            "type": "SET_AUDIO_OUTPUT",
                            "room_id": jamId,
                            "client_id": self.clientId,
                            "enabled": self.audioOutputEnabled
                        ])
                    }
                    self.flushPendingOutboundMessages()
                    self.startNTPCalibration()
                }
            },
            onClose: { [weak self] closedTask in
                Task { @MainActor [weak self] in
                    guard let self = self, self.webSocketTask === closedTask else { return }
                    self.closeWebSocketOnly()
                    self.scheduleReconnect()
                }
            }
        )
        self.wsDelegateProxy = proxy
        let session = URLSession(configuration: config, delegate: proxy, delegateQueue: nil)
        let task = session.webSocketTask(with: request)
        self.wsSession = session
        self.webSocketTask = task
        task.resume()
        receiveLoop(for: task)
    }

    private func closeWebSocketOnly() {
        stopNTPTimers()
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        wsSession?.invalidateAndCancel()
        wsSession = nil
        wsDelegateProxy = nil
        if isInJam && !isIntentionalDisconnect {
            connectionState = .reconnecting
        } else {
            connectionState = .disconnected
        }
    }

    private func scheduleReconnect() {
        guard isInJam, !isIntentionalDisconnect else { return }
        reconnectWorkItem?.cancel()
        connectionState = .reconnecting

        let baseDelay = min(pow(2.0, Double(reconnectAttempts)), 8.0)
        let jitter = Double.random(in: 0.0...0.35)
        reconnectAttempts += 1

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self, self.isInJam, !self.isIntentionalDisconnect else { return }
                self.connectWebSocket()
            }
        }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + baseDelay + jitter, execute: work)
    }

    private func receiveLoop(for task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self = self, self.webSocketTask === task else { return }

                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text):
                        self.handleIncomingText(text)
                    case .data(let data):
                        if let text = String(data: data, encoding: .utf8) {
                            self.handleIncomingText(text)
                        }
                    @unknown default:
                        break
                    }
                    self.receiveLoop(for: task)

                case .failure(let error):
                    print("[JamManager] WebSocket receive error: \(error)")
                    self.closeWebSocketOnly()
                    self.scheduleReconnect()
                }
            }
        }
    }

    private func sendJSONImmediate(_ object: [String: Any]) {
        guard let task = webSocketTask,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return
        }
        task.send(.string(text)) { error in
            if let error = error {
                print("[JamManager] WS send error: \(error)")
            }
        }
    }

    private func sendJSON(_ object: [String: Any]) {
        guard connectionState == .connected, webSocketTask != nil else {
            enqueueOutboundMessage(object)
            if isInJam && !isIntentionalDisconnect && webSocketTask == nil {
                connectWebSocket()
            }
            return
        }
        sendJSONImmediate(object)
    }

    private func enqueueOutboundMessage(_ object: [String: Any]) {
        guard let type = object["type"] as? String else { return }
        if type == "NTP_REQUEST" || type == "JOIN_ROOM" { return }

        // Veraltete Steuerbefehle gleichen Typs zusammenführen, damit immer nur der neueste Befehl rausgeht
        if type == "SEEK" || type == "SET_GLOBAL_VOLUME" || type == "SYNC_QUEUE" || type == "SYNC" {
            pendingOutboundMessages.removeAll { ($0["type"] as? String) == type }
        } else if type == "PLAY" || type == "PAUSE" || type == "LOAD_AUDIO_SOURCE" {
            pendingOutboundMessages.removeAll {
                let t = $0["type"] as? String
                return t == "PLAY" || t == "PAUSE"
            }
            if type == "LOAD_AUDIO_SOURCE" {
                pendingOutboundMessages.removeAll { ($0["type"] as? String) == "LOAD_AUDIO_SOURCE" }
            }
        }

        pendingOutboundMessages.append(object)
        if pendingOutboundMessages.count > 32 {
            pendingOutboundMessages.removeFirst(pendingOutboundMessages.count - 32)
        }
    }

    private func flushPendingOutboundMessages() {
        guard connectionState == .connected, !pendingOutboundMessages.isEmpty else { return }
        let batch = pendingOutboundMessages
        pendingOutboundMessages.removeAll()
        for msg in batch {
            sendJSONImmediate(msg)
        }
    }

    // MARK: - Schlankes NTP (6 Probes Burst -> 4 s Steady, ohne UI-Flooding)

    private func resetNTPState() {
        pendingProbes.removeAll()
        pendingFirstProbe = nil
        pendingFirstProbeGroupId = nil
        measurements.removeAll()
        rawMinRttMs = .infinity
        internalClockOffsetMs = 0.0
        internalMinRttMs = 0.0
        pureCount = 0
        impureCount = 0
        lastTelemetryPublishUptimeMs = 0.0
        lastServerMessageUptimeMs = ProcessInfo.processInfo.systemUptime * 1000.0
        didRequestInitialNTPSync = false
    }

    private func stopNTPTimers() {
        ntpTimerWorkItem?.cancel()
        ntpTimerWorkItem = nil
    }

    public func resyncClock() {
        resetNTPState()
        progressStore.minRttMs = 0.0
        progressStore.clockOffsetMs = 0.0
        if connectionState == .connected {
            startNTPCalibration()
            requestSync()
        } else {
            connectWebSocket()
        }
    }

    private func startNTPCalibration() {
        stopNTPTimers()
        resetNTPState()
        sendCodedProbePair()
        scheduleNextNTPProbe()
    }

    private func scheduleNextNTPProbe() {
        guard isInJam, webSocketTask != nil else { return }
        let intervalMs = measurements.count < Self.burstProbeCount
            ? Self.initialNTPIntervalMs
            : Self.steadyNTPIntervalMs

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self, self.isInJam, self.webSocketTask != nil else { return }
                self.sendCodedProbePair()
                self.scheduleNextNTPProbe()
            }
        }
        ntpTimerWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(intervalMs)), execute: work)
    }

    private func sendCodedProbePair() {
        guard connectionState == .connected, webSocketTask != nil else { return }

        let nowUptimeMs = ProcessInfo.processInfo.systemUptime * 1000.0
        let silentMs = lastServerMessageUptimeMs > 0.0 ? (nowUptimeMs - lastServerMessageUptimeMs) : 0.0
        if silentMs > Self.staleResponseTimeoutMs {
            print("[JamManager] WebSocket silent (>28s), reconnecting...")
            lastServerMessageUptimeMs = nowUptimeMs
            closeWebSocketOnly()
            scheduleReconnect()
            return
        }
        if silentMs > Self.livenessPingTimeoutMs {
            sendJSONImmediate(["type": "PING"])
        }

        probeGroupCounter &+= 1
        let groupId = probeGroupCounter
        let totalCompMs = max(0.0, engine.currentOutputLatencyMs() - nudgeMs)

        let t0First = monotonicEpochNowMs()
        pendingProbes["\(groupId)_0"] = t0First
        var msg0: [String: Any] = [
            "type": "NTP_REQUEST",
            "t0": t0First,
            "client_nudge_ms": nudgeMs,
            "probe_group_id": groupId,
            "probe_group_index": 0
        ]
        if rawMinRttMs.isFinite { msg0["client_rtt"] = rawMinRttMs }
        if totalCompMs > 0 { msg0["client_compensation_ms"] = totalCompMs }
        sendJSONImmediate(msg0)

        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(Self.probeGapMs))) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self, self.connectionState == .connected, self.webSocketTask != nil else { return }
                let t0Second = self.monotonicEpochNowMs()
                self.pendingProbes["\(groupId)_1"] = t0Second
                var msg1: [String: Any] = [
                    "type": "NTP_REQUEST",
                    "t0": t0Second,
                    "client_nudge_ms": self.nudgeMs,
                    "probe_group_id": groupId,
                    "probe_group_index": 1
                ]
                if self.rawMinRttMs.isFinite { msg1["client_rtt"] = self.rawMinRttMs }
                if totalCompMs > 0 { msg1["client_compensation_ms"] = totalCompMs }
                self.sendJSONImmediate(msg1)
            }
        }
    }

    private func publishTelemetryIfDue(force: Bool = false) {
        let nowUptime = ProcessInfo.processInfo.systemUptime * 1000.0
        guard force || (nowUptime - lastTelemetryPublishUptimeMs) >= 2000.0 else { return }
        lastTelemetryPublishUptimeMs = nowUptime
        progressStore.minRttMs = internalMinRttMs
        progressStore.clockOffsetMs = internalClockOffsetMs
        progressStore.pureProbeCount = pureCount
        progressStore.impureProbeCount = impureCount
    }

    // MARK: - Incoming WS Handling

    private func handleIncomingText(_ text: String) {
        lastServerMessageUptimeMs = ProcessInfo.processInfo.systemUptime * 1000.0
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        switch type {
        case "NTP_RESPONSE":
            let t3 = monotonicEpochNowMs()
            let groupIdNum = (json["probe_group_id"] as? NSNumber)?.uint64Value ?? 0
            let index = (json["probe_group_index"] as? NSNumber)?.intValue ?? 0
            let key = "\(groupIdNum)_\(index)"
            guard let t0 = pendingProbes.removeValue(forKey: key),
                  let t1 = (json["t1"] as? NSNumber)?.doubleValue,
                  let t2 = (json["t2"] as? NSNumber)?.doubleValue else {
                return
            }

            let offset = ((t1 - t0) + (t2 - t3)) / 2.0
            let rtt = (t3 - t0) - (t2 - t1)
            guard rtt >= 0 && rtt < 5000.0 else { return }

            let measurement = JamNTPMeasurement(
                t0: t0, t1: t1, t2: t2, t3: t3,
                clockOffsetMs: offset,
                roundTripDelayMs: rtt
            )

            if measurements.isEmpty {
                rawMinRttMs = rtt
                internalMinRttMs = rtt
                internalClockOffsetMs = offset
                publishTelemetryIfDue(force: true)

                if !didRequestInitialNTPSync && currentTrack != nil {
                    didRequestInitialNTPSync = true
                    requestSync()
                }
            }

            if index == 0 {
                pendingFirstProbe = measurement
                pendingFirstProbeGroupId = groupIdNum
                return
            }

            let best: JamNTPMeasurement
            let isPure: Bool
            if let first = pendingFirstProbe, pendingFirstProbeGroupId == groupIdNum {
                pendingFirstProbe = nil
                pendingFirstProbeGroupId = nil
                let clientGap = measurement.t0 - first.t0
                let serverGap = measurement.t1 - first.t1
                let gapDrift = abs(serverGap - clientGap)
                isPure = gapDrift <= Self.probeGapToleranceMs
                if isPure { pureCount += 1 } else { impureCount += 1 }
                best = first.roundTripDelayMs <= measurement.roundTripDelayMs ? first : measurement
            } else {
                isPure = false
                best = measurement
            }

            measurements.append((measurement: best, isPure: isPure))
            if measurements.count > Self.maxNTPMeasurements {
                measurements.removeFirst()
            }

            let pureOnly = measurements.filter { $0.isPure }.map { $0.measurement }
            let pool = pureOnly.count >= 4 ? pureOnly : measurements.map { $0.measurement }
            let sortedByRtt = pool.sorted { $0.roundTripDelayMs < $1.roundTripDelayMs }
            if let lowest = sortedByRtt.first {
                let sliceLen = max(1, min(sortedByRtt.count, Int(ceil(Double(sortedByRtt.count) / 3.0))))
                let offsets = sortedByRtt.prefix(sliceLen).map { $0.clockOffsetMs }.sorted()
                let mid = offsets.count / 2
                let medianOffset = offsets.count % 2 == 1
                    ? offsets[mid]
                    : (offsets[mid - 1] + offsets[mid]) / 2.0

                rawMinRttMs = lowest.roundTripDelayMs
                internalMinRttMs = lowest.roundTripDelayMs
                internalClockOffsetMs = medianOffset
                publishTelemetryIfDue()
                if engine.getIsPlaying() {
                    engine.resyncToServerAnchor()
                }
            }

        case "ROOM_STATE":
            if let modeStr = json["mode"] as? String, !modeStr.isEmpty {
                self.jamMode = modeStr
            }
            if let hostId = json["clock_device_id"] as? String, !hostId.isEmpty {
                self.clockDeviceId = hostId
            }
            if let clientsRaw = json["clients"],
               let cData = try? JSONSerialization.data(withJSONObject: clientsRaw),
               let decodedClients = try? JSONDecoder().decode([JamWSClientInfo].self, from: cData) {
                self.members = decodedClients
            }
            if let vol = (json["global_volume"] as? NSNumber)?.doubleValue {
                self.globalVolume = max(0.0, min(1.0, vol))
                engine.setGlobalVolume(self.globalVolume)
            }
            if let pbRaw = json["playback"],
               let pData = try? JSONSerialization.data(withJSONObject: pbRaw),
               let pb = try? JSONDecoder().decode(JamPlaybackState.self, from: pData) {
                applyRoomPlaybackState(pb)
            }

        case "QUEUE_UPDATED":
            if let qRaw = json["queue"],
               let qData = try? JSONSerialization.data(withJSONObject: qRaw),
               let qDecoded = try? JSONDecoder().decode([JamQueueTrack].self, from: qData) {
                let mapped = qDecoded.map { $0.toTrack() }
                if !mapped.isEmpty {
                    self.queueTracks = mapped
                    syncDisplayToPlayerManager(forceNowPlaying: false)
                }
            }

        case "GLOBAL_VOLUME_CONFIG":
            if let vol = (json["volume"] as? NSNumber)?.doubleValue {
                self.globalVolume = max(0.0, min(1.0, vol))
                engine.setGlobalVolume(self.globalVolume)
            }

        case "CLIENT_JOINED":
            if let cRaw = json["client"],
               let cData = try? JSONSerialization.data(withJSONObject: cRaw),
               let client = try? JSONDecoder().decode(JamWSClientInfo.self, from: cData),
               !members.contains(where: { $0.clientId == client.clientId }) {
                members.append(client)
            }

        case "CLIENT_LEFT":
            if let cid = json["client_id"] as? String {
                members.removeAll { $0.clientId == cid }
            }

        case "LOAD_AUDIO_SOURCE":
            guard let trackId = json["track_id"] as? String else { return }
            let streamUrl = (json["stream_url"] as? String) ?? ""
            let title = (json["title"] as? String) ?? "Jam Track"
            let artist = (json["artist"] as? String) ?? "Unbekannt"
            let coverUrl = json["cover_url"] as? String
            let knownQueueTrack = queueTracks.first(where: { $0.id == trackId })

            let track = Track(
                id: trackId,
                title: title,
                artist: artist,
                album: knownQueueTrack?.album ?? "Jam",
                duration: knownQueueTrack?.duration ?? "0:00",
                durationSeconds: knownQueueTrack?.durationSeconds ?? 0,
                coverUrl: coverUrl ?? knownQueueTrack?.coverUrl,
                isLive: false,
                isExplicit: false,
                sourceUrl: streamUrl
            )
            self.errorMessage = nil
            self.isBuffering = self.audioOutputEnabled
            let preservedStart = pendingStartPositionByTrackId[trackId] ?? 0.0
            self.currentTrack = track
            if preservedStart <= 0.1 {
                self.progressStore.currentPosition = 0.0
            }
            if track.durationSeconds > 0 {
                self.progressStore.duration = track.durationSeconds
            }
            syncDisplayToPlayerManager(forceNowPlaying: true)

            let jamIdSnap = currentJamId
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let loadedDur = await self.engine.loadTrack(
                    trackId: trackId,
                    streamURLString: streamUrl,
                    serverURL: self.activeServerURL,
                    token: SessionManager.shared.currentToken
                )
                guard self.isInJam, self.currentJamId == jamIdSnap else { return }
                self.isBuffering = false
                if !self.engine.hasTrackLoaded(trackId) {
                    self.isPlaying = false
                    self.errorMessage = "Audio-Stream konnte nicht geladen werden."
                    self.syncDisplayToPlayerManager(forceNowPlaying: true)
                    self.notifyAudioLoaded(trackId: trackId)
                    return
                }
                if let dur = loadedDur, dur > 0 {
                    let existingDur = self.currentTrack?.durationSeconds ?? 0
                    let resolvedDur = (existingDur > 10 && dur > existingDur * 1.7) ? existingDur : dur
                    self.progressStore.duration = resolvedDur
                    if self.currentTrack?.id == trackId {
                        self.currentTrack = Track(
                            id: track.id,
                            title: track.title,
                            artist: track.artist,
                            album: track.album,
                            duration: Self.formatDuration(resolvedDur),
                            durationSeconds: resolvedDur,
                            coverUrl: track.coverUrl,
                            isLive: false,
                            isExplicit: false,
                            sourceUrl: track.sourceUrl
                        )
                        self.syncDisplayToPlayerManager(forceNowPlaying: true)
                    }
                }
                self.notifyAudioLoaded(trackId: trackId)
                self.pendingStartPositionByTrackId.removeValue(forKey: trackId)
            }

        case "SCHEDULE_PLAY":
            guard let trackId = json["track_id"] as? String else { return }
            let execTime = (json["server_time_to_execute"] as? NSNumber)?.doubleValue ?? 0.0
            let pos = (json["track_position_seconds"] as? NSNumber)?.doubleValue ?? 0.0
            lastLoadedPlaybackSignature = "playing_\(trackId)_\(execTime)_\(pos)"

            self.isPlaying = true
            self.isBuffering = false
            self.progressStore.currentPosition = pos

            if engine.hasTrackLoaded(trackId) || engine.isTrackLoading(trackId) {
                engine.schedulePlay(
                    trackId: trackId,
                    serverTimeToExecuteMs: execTime,
                    positionSeconds: pos,
                    estimatedServerTimeMs: estimatedServerTimeMs(),
                    nudgeMs: nudgeMs
                )
            } else {
                // Falls der lokale Player diesen Track noch nicht geladen hat, Zustand holen & laden
                requestSync()
            }
            syncDisplayToPlayerManager(forceNowPlaying: true)

        case "SCHEDULE_PAUSE":
            let execTime = (json["server_time_to_execute"] as? NSNumber)?.doubleValue ?? 0.0
            let pos = (json["track_position_seconds"] as? NSNumber)?.doubleValue ?? 0.0
            lastLoadedPlaybackSignature = "paused_\(currentTrack?.id ?? "")_\(execTime)_\(pos)"
            self.isPlaying = false
            self.isBuffering = false
            self.progressStore.currentPosition = pos
            engine.schedulePause(
                positionSeconds: pos,
                serverTimeToExecuteMs: execTime,
                estimatedServerTimeMs: estimatedServerTimeMs(),
                nudgeMs: nudgeMs
            )
            syncDisplayToPlayerManager(forceNowPlaying: true)

        case "ERROR":
            if let msg = json["message"] as? String, !msg.isEmpty {
                self.errorMessage = msg
            }

        default:
            break
        }
    }

    private func applyRoomPlaybackState(_ pb: JamPlaybackState) {
        if let q = pb.queue, !q.isEmpty {
            self.queueTracks = q.map { $0.toTrack() }
        }

        guard let trackId = pb.trackId, !trackId.isEmpty else {
            syncDisplayToPlayerManager(forceNowPlaying: false)
            return
        }

        // Niemals laufendes oder bereits ladendes Audio wegen eines ROOM_STATE-Broadcasts (Join/Leave) neu laden!
        if engine.hasTrackLoaded(trackId) || engine.isTrackLoading(trackId) {
            if engine.hasTrackLoaded(trackId) {
                let signature = "\(pb.status)_\(trackId)_\(pb.serverTimeToExecute)_\(pb.trackPositionSeconds)"
                if pb.status == "playing" && pb.serverTimeToExecute > 0 && (!engine.getIsPlaying() || lastLoadedPlaybackSignature != signature) {
                    lastLoadedPlaybackSignature = signature
                    engine.schedulePlay(
                        trackId: trackId,
                        serverTimeToExecuteMs: pb.serverTimeToExecute,
                        positionSeconds: pb.trackPositionSeconds,
                        estimatedServerTimeMs: estimatedServerTimeMs(),
                        nudgeMs: nudgeMs
                    )
                    self.isPlaying = true
                } else if pb.status == "paused" && engine.getIsPlaying() {
                    lastLoadedPlaybackSignature = signature
                    engine.schedulePause(
                        positionSeconds: pb.trackPositionSeconds,
                        serverTimeToExecuteMs: pb.serverTimeToExecute,
                        estimatedServerTimeMs: estimatedServerTimeMs(),
                        nudgeMs: nudgeMs
                    )
                    self.isPlaying = false
                }
            }
            syncDisplayToPlayerManager(forceNowPlaying: false)
            return
        }

        let streamUrl = pb.streamUrl ?? "/api/stream/\(trackId)"
        let title = pb.title ?? "Jam Audio"
        let artist = pb.artist ?? "Live Session"
        let matchedQueue = queueTracks.first(where: { $0.id == trackId })
        let track = Track(
            id: trackId,
            title: title,
            artist: artist,
            album: matchedQueue?.album ?? "Jam",
            duration: matchedQueue?.duration ?? "0:00",
            durationSeconds: matchedQueue?.durationSeconds ?? 0,
            coverUrl: pb.coverUrl ?? matchedQueue?.coverUrl,
            isLive: false,
            isExplicit: false,
            sourceUrl: streamUrl
        )

        let signature = "\(pb.status)_\(trackId)_\(pb.serverTimeToExecute)_\(pb.trackPositionSeconds)"
        if lastLoadedPlaybackSignature == signature && engine.hasTrackLoaded(trackId) {
            syncDisplayToPlayerManager(forceNowPlaying: false)
            return
        }
        lastLoadedPlaybackSignature = signature

        self.currentTrack = track
        if track.durationSeconds > 0 {
            self.progressStore.duration = track.durationSeconds
        }
        self.progressStore.currentPosition = pb.trackPositionSeconds
        self.isPlaying = (pb.status == "playing")
        syncDisplayToPlayerManager(forceNowPlaying: true)

        let jamIdSnap = currentJamId
        Task { @MainActor [weak self] in
            guard let self = self else { return }
            let dur = await self.engine.loadTrack(
                trackId: trackId,
                streamURLString: streamUrl,
                serverURL: self.activeServerURL,
                token: SessionManager.shared.currentToken
            )
            guard self.isInJam,
                  self.currentJamId == jamIdSnap,
                  self.lastLoadedPlaybackSignature == signature else { return }
            if let dur = dur, dur > 0 {
                let existingDur = self.currentTrack?.durationSeconds ?? 0
                let resolvedDur = (existingDur > 10 && dur > existingDur * 1.7) ? existingDur : dur
                self.progressStore.duration = resolvedDur
                self.currentTrack = Track(
                    id: track.id,
                    title: track.title,
                    artist: track.artist,
                    album: track.album,
                    duration: Self.formatDuration(resolvedDur),
                    durationSeconds: resolvedDur,
                    coverUrl: track.coverUrl,
                    isLive: false,
                    isExplicit: false,
                    sourceUrl: track.sourceUrl
                )
                self.syncDisplayToPlayerManager(forceNowPlaying: true)
            }
            if pb.status == "playing" {
                self.engine.schedulePlay(
                    trackId: trackId,
                    serverTimeToExecuteMs: pb.serverTimeToExecute,
                    positionSeconds: pb.trackPositionSeconds,
                    estimatedServerTimeMs: self.estimatedServerTimeMs(),
                    nudgeMs: self.nudgeMs
                )
            } else {
                if self.engine.getIsPlaying() {
                    self.engine.schedulePause(
                        positionSeconds: pb.trackPositionSeconds,
                        serverTimeToExecuteMs: 0,
                        estimatedServerTimeMs: self.estimatedServerTimeMs(),
                        nudgeMs: self.nudgeMs
                    )
                } else {
                    self.engine.prepareSeekWhilePaused(trackId: trackId, to: pb.trackPositionSeconds)
                }
                self.isPlaying = false
                self.progressStore.currentPosition = pb.trackPositionSeconds
                self.syncDisplayToPlayerManager(forceNowPlaying: true)
            }
        }
    }

    // MARK: - Playback & Queue Commands (Spotify-Like Synchronized Controls)

    public func playTrackInJam(_ track: Track, queue: [Track] = [], startAt: Double = 0.0) {
        if track.isLive {
            leaveJam()
            AudioPlayerManager.shared.play(track: track, from: queue.isEmpty ? [track] : queue)
            return
        }
        guard isInJam, let jamId = currentJamId else { return }
        if !canControlPlayback {
            self.errorMessage = "Nur der Host kann im Host-Modus die Wiedergabe steuern."
            return
        }
        self.errorMessage = nil

        if !isNavigatingBackward, let old = self.currentTrack, old.id != track.id {
            if !pastTracks.contains(where: { $0.id == old.id }) {
                pastTracks.append(old)
                if pastTracks.count > 50 {
                    pastTracks.removeFirst()
                }
            }
        }

        // Bestehende Multi-Track-Queue erhalten, wenn nur ein einzelner Track angetippt wird
        if queue.count > 1 {
            syncQueue(queue)
        } else if queueTracks.isEmpty {
            syncQueue([track])
        } else if !queueTracks.contains(where: { $0.id == track.id }) {
            var updated = queueTracks
            if let cur = currentTrack, let curIdx = updated.firstIndex(where: { $0.id == cur.id }) {
                updated.insert(track, at: min(curIdx + 1, updated.count))
            } else {
                updated.insert(track, at: 0)
            }
            syncQueue(updated)
        }

        let cleanStart = max(0.0, startAt)
        if cleanStart > 0.5 {
            pendingStartPositionByTrackId[track.id] = cleanStart
        } else {
            pendingStartPositionByTrackId.removeValue(forKey: track.id)
        }

        // Sofortige optimistische UI-Rückmeldung (MiniPlayer, FullscreenPlayer & JamView reagieren sofort)
        self.currentTrack = track
        self.progressStore.currentPosition = cleanStart
        self.progressStore.duration = track.durationSeconds
        self.isPlaying = true
        self.lastLoadedPlaybackSignature = nil
        syncDisplayToPlayerManager(forceNowPlaying: true)

        let streamPath = buildJamStreamPath(for: track)

        sendJSON([
            "type": "LOAD_AUDIO_SOURCE",
            "room_id": jamId,
            "track_id": track.id,
            "stream_url": streamPath,
            "title": track.title,
            "artist": track.artist,
            "cover_url": track.coverUrl ?? "",
            "start_position_seconds": cleanStart
        ])
    }

    public func setAudioOutputEnabled(_ enabled: Bool) {
        guard self.audioOutputEnabled != enabled else { return }
        self.audioOutputEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: audioOutputStorageKey)
        engine.setAudioOutputEnabled(enabled)
        if let jamId = currentJamId {
            sendJSON([
                "type": "SET_AUDIO_OUTPUT",
                "room_id": jamId,
                "client_id": clientId,
                "enabled": enabled
            ])
        }
    }

    private func buildJamStreamPath(for track: Track) -> String {
        if let src = track.sourceUrl, !src.isEmpty {
            if src.hasPrefix("/api/files/audio/") || src.hasPrefix("/api/podcasts/stream") {
                return src
            }
            if track.album == "Podcast", (src.hasPrefix("http://") || src.hasPrefix("https://")) {
                var comps = URLComponents(string: "/api/podcasts/stream")
                comps?.queryItems = [URLQueryItem(name: "url", value: src)]
                return comps?.string ?? src
            }
        }

        let basePath: String
        if let src = track.sourceUrl, src.hasPrefix("/api/stream/") {
            basePath = src
        } else {
            let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
            let encoded = track.id.addingPercentEncoding(withAllowedCharacters: allowed) ?? track.id
            basePath = "/api/stream/\(encoded)"
        }

        guard var comps = URLComponents(string: basePath) else { return basePath }
        var items = comps.queryItems ?? []
        let existingNames = Set(items.map { $0.name.lowercased() })
        if !existingNames.contains("title") && !track.title.isEmpty {
            items.append(URLQueryItem(name: "title", value: track.title))
        }
        if !existingNames.contains("artist") && !track.artist.isEmpty {
            items.append(URLQueryItem(name: "artist", value: track.artist))
        }
        if !existingNames.contains("album"), let album = track.album, !album.isEmpty {
            items.append(URLQueryItem(name: "album", value: album))
        }
        if !existingNames.contains("cover"), let cover = track.coverUrl, !cover.isEmpty {
            items.append(URLQueryItem(name: "cover", value: cover))
        }
        if !existingNames.contains("duration"), track.durationSeconds > 0 {
            items.append(URLQueryItem(name: "duration", value: "\(Int(track.durationSeconds.rounded()))"))
        }
        comps.queryItems = items.isEmpty ? nil : items
        return comps.string ?? basePath
    }

    public func togglePlayPause() {
        guard isInJam else { return }
        if !canControlPlayback {
            self.errorMessage = "Nur der Host kann im Host-Modus die Wiedergabe steuern."
            return
        }
        self.errorMessage = nil

        let pos = max(0.0, engine.getIsPlaying() ? engine.currentPositionSeconds() : progressStore.currentPosition)
        if isPlaying {
            self.isPlaying = false
            engine.pauseOptimisticLocal(at: pos)
            syncDisplayToPlayerManager(forceNowPlaying: true)
            requestPause(at: pos)
        } else if let cur = currentTrack {
            self.isPlaying = true
            syncDisplayToPlayerManager(forceNowPlaying: true)
            if engine.hasTrackLoaded(cur.id) || !audioOutputEnabled {
                engine.playOptimisticLocal(trackId: cur.id, at: pos)
                requestPlay(trackId: cur.id, at: pos)
            } else {
                // Falls Audio-Item noch nicht geladen oder fehlgeschlagen war: sauber neu laden & starten
                playTrackInJam(cur, queue: queueTracks, startAt: pos)
            }
        } else if let first = queueTracks.first {
            playTrackInJam(first, queue: queueTracks)
        } else if let recentFirst = AudioPlayerManager.shared.recentTracks.first(where: { !$0.isLive }) {
            let pool = AudioPlayerManager.shared.recentTracks.filter { !$0.isLive }
            playTrackInJam(recentFirst, queue: pool)
        } else {
            nextTrack()
        }
    }

    public func requestPlay(trackId: String, at positionSeconds: Double) {
        guard isInJam, let jamId = currentJamId, canControlPlayback else { return }
        sendJSON([
            "type": "PLAY",
            "room_id": jamId,
            "track_id": trackId,
            "position_seconds": max(0.0, positionSeconds)
        ])
    }

    public func requestPause(at positionSeconds: Double) {
        guard isInJam, let jamId = currentJamId, canControlPlayback else { return }
        sendJSON([
            "type": "PAUSE",
            "room_id": jamId,
            "position_seconds": max(0.0, positionSeconds)
        ])
    }

    public func seek(to positionSeconds: Double) {
        guard isInJam, let jamId = currentJamId, currentTrack != nil else { return }
        if !canControlPlayback {
            self.errorMessage = "Nur der Host kann im Host-Modus spulen."
            return
        }
        let maxDur = progressStore.duration > 0 ? progressStore.duration : 3600.0
        let clamped = max(0.0, min(maxDur, positionSeconds))
        progressStore.currentPosition = clamped
        engine.seekOptimisticLocal(to: clamped)
        syncDisplayToPlayerManager(forceNowPlaying: true)
        sendJSON([
            "type": "SEEK",
            "room_id": jamId,
            "position_seconds": clamped
        ])
    }

    public func nextTrack() {
        guard isInJam else { return }
        if !canControlPlayback {
            self.errorMessage = "Nur der Host kann im Host-Modus Titel wechseln."
            return
        }
        self.errorMessage = nil

        if let cur = currentTrack,
           let idx = queueTracks.firstIndex(where: { $0.id == cur.id }),
           idx + 1 < queueTracks.count {
            playTrackInJam(queueTracks[idx + 1], queue: queueTracks)
            return
        }

        if currentTrack == nil, let first = queueTracks.first {
            playTrackInJam(first, queue: queueTracks)
            return
        }

        Task { @MainActor [weak self] in
            await self?.extendQueueAndPlayNext()
        }
    }

    public func previousTrack() {
        guard isInJam else { return }
        if !canControlPlayback {
            self.errorMessage = "Nur der Host kann im Host-Modus Titel wechseln."
            return
        }
        self.errorMessage = nil

        let now = Date()
        let isQuickDoubleTap = (lastPreviousTapDate != nil && now.timeIntervalSince(lastPreviousTapDate!) < 2.0)
        lastPreviousTapDate = now

        let pos = max(engine.currentPositionSeconds(), progressStore.currentPosition)
        if pos > 3.0 && !isQuickDoubleTap && currentTrack != nil {
            seek(to: 0.0)
            return
        }

        if let cur = currentTrack,
           let idx = queueTracks.firstIndex(where: { $0.id == cur.id }),
           idx > 0 {
            isNavigatingBackward = true
            playTrackInJam(queueTracks[idx - 1], queue: queueTracks)
            isNavigatingBackward = false
            return
        }

        while let prevPast = pastTracks.popLast() {
            if prevPast.id != currentTrack?.id && !prevPast.isLive {
                var updated = queueTracks
                if !updated.contains(where: { $0.id == prevPast.id }) {
                    updated.insert(prevPast, at: 0)
                }
                isNavigatingBackward = true
                playTrackInJam(prevPast, queue: updated)
                isNavigatingBackward = false
                return
            }
        }

        if let prevRecent = AudioPlayerManager.shared.recentTracks.first(where: { $0.id != currentTrack?.id && !$0.isLive }) {
            var updated = queueTracks
            if !updated.contains(where: { $0.id == prevRecent.id }) {
                updated.insert(prevRecent, at: 0)
            }
            isNavigatingBackward = true
            playTrackInJam(prevRecent, queue: updated)
            isNavigatingBackward = false
            return
        }

        if currentTrack != nil {
            seek(to: 0.0)
        } else {
            nextTrack()
        }
    }

    private func prefillUpcomingQueueIfNeeded() async {
        guard isInJam, canControlPlayback, !SessionManager.shared.isOfflineMode else { return }
        let fetched = await fetchDiscoveryCandidates(excluding: Set(queueTracks.map { $0.id }))
        guard isInJam, !fetched.isEmpty else { return }
        let existingIds = Set(queueTracks.map { $0.id })
        let fresh = fetched.filter { !existingIds.contains($0.id) }
        guard !fresh.isEmpty else { return }
        var updated = queueTracks
        updated.append(contentsOf: fresh.prefix(15))
        syncQueue(updated)
    }

    private func extendQueueAndPlayNext() async {
        guard isInJam, !isExtendingQueue else { return }
        isExtendingQueue = true
        defer { isExtendingQueue = false }

        let existingIds = Set(queueTracks.map { $0.id })

        if SessionManager.shared.isOfflineMode {
            let downloaded = OfflineDownloadManager.shared.allDownloadedTracks()
            let fresh = downloaded.filter { !existingIds.contains($0.id) && $0.id != currentTrack?.id }
            if let pick = fresh.first {
                var updated = queueTracks
                updated.append(contentsOf: fresh)
                playTrackInJam(pick, queue: updated)
                return
            }
            if let fallback = downloaded.first(where: { $0.id != currentTrack?.id }) {
                playTrackInJam(fallback, queue: downloaded)
                return
            }
        }

        let candidates = await fetchDiscoveryCandidates(excluding: existingIds)
        guard isInJam else { return }

        if let nextUp = candidates.first {
            var updated = queueTracks
            updated.append(contentsOf: candidates.prefix(20))
            playTrackInJam(nextUp, queue: updated)
            return
        }

        // Verlauf als sicherer Offline-/Netz-Fallback vor einem Queue-Wrap
        if let recentPick = AudioPlayerManager.shared.recentTracks.first(where: {
            $0.id != currentTrack?.id && !$0.isLive && !existingIds.contains($0.id)
        }) {
            var updated = queueTracks
            updated.append(recentPick)
            playTrackInJam(recentPick, queue: updated)
            return
        }

        if !queueTracks.isEmpty {
            let nextIdx: Int
            if let cur = currentTrack,
               let idx = queueTracks.firstIndex(where: { $0.id == cur.id }),
               idx + 1 < queueTracks.count {
                nextIdx = idx + 1
            } else {
                nextIdx = 0
            }
            playTrackInJam(queueTracks[nextIdx], queue: queueTracks)
        }
    }

    private func fetchDiscoveryCandidates(excluding existingIds: Set<String>) async -> [Track] {
        guard !activeServerURL.isEmpty else { return [] }
        let token = SessionManager.shared.currentToken
        let anchor = currentTrack ?? AudioPlayerManager.shared.recentTracks.first(where: { !$0.isLive })

        if let cur = anchor {
            let recs = await MusicService.shared.fetchRecommendations(
                trackId: cur.id,
                artist: cur.artist,
                title: cur.title,
                serverURL: activeServerURL,
                token: token
            )
            let filtered = recs.filter { !$0.isLive && $0.id != currentTrack?.id && !existingIds.contains($0.id) }
            if !filtered.isEmpty {
                return filtered
            }

            if !cur.artist.isEmpty && cur.artist != "Unbekannt" && cur.artist != "Live Session" {
                if let artistData = await MusicService.shared.fetchArtist(name: cur.artist, serverURL: activeServerURL, token: token) {
                    let pool = artistData.topTracks.map { $0.toTrack() }
                        .filter { !$0.isLive && $0.id != currentTrack?.id && !existingIds.contains($0.id) }
                    if !pool.isEmpty {
                        return pool
                    }
                }
            }
        }

        if let discovery = await MusicService.shared.fetchHomeDiscovery(serverURL: activeServerURL, token: token) {
            var fresh: [Track] = []
            if let trending = discovery.trendingEverywhere { fresh.append(contentsOf: trending.map { $0.toTrack() }) }
            if let hits = discovery.todaysTopHits { fresh.append(contentsOf: hits.map { $0.toTrack() }) }
            if let top100 = discovery.top100Global { fresh.append(contentsOf: top100.map { $0.toTrack() }) }
            if let picks = discovery.topPicks { fresh.append(contentsOf: picks.map { $0.toTrack() }) }
            let filtered = fresh.filter { !$0.isLive && $0.id != currentTrack?.id && !existingIds.contains($0.id) }
            if !filtered.isEmpty {
                return filtered
            }
        }

        return []
    }

    public func setGlobalVolume(_ volume: Double) {
        let clamped = max(0.0, min(1.0, volume))
        self.globalVolume = clamped
        engine.setGlobalVolume(clamped)
        guard isInJam, let jamId = currentJamId else { return }

        pendingVolumeToSend = clamped
        guard volumeThrottleWorkItem == nil else { return }

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.volumeThrottleWorkItem = nil
                guard let val = self.pendingVolumeToSend, self.isInJam else { return }
                self.pendingVolumeToSend = nil
                self.sendJSON([
                    "type": "SET_GLOBAL_VOLUME",
                    "room_id": jamId,
                    "volume": val
                ])
            }
        }
        volumeThrottleWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(60), execute: work)
    }

    public func applyNudge(deltaMs: Double) {
        let updated = nudgeMs + deltaMs
        setNudge(totalMs: updated, deltaMs: deltaMs)
    }

    public func resetNudge() {
        let delta = -nudgeMs
        setNudge(totalMs: 0.0, deltaMs: delta)
    }

    private func setNudge(totalMs: Double, deltaMs: Double) {
        self.nudgeMs = totalMs
        UserDefaults.standard.set(totalMs, forKey: nudgeStorageKey)

        if let jamId = currentJamId {
            sendJSON([
                "type": "NUDGE",
                "room_id": jamId,
                "client_id": clientId,
                "amount_ms": totalMs
            ])
        }

        if engine.getIsPlaying() && deltaMs != 0 {
            engine.applyLiveNudge(totalNudgeMs: totalMs, deltaMs: deltaMs)
        }
    }

    public func syncQueue(_ tracks: [Track]) {
        self.queueTracks = tracks
        syncDisplayToPlayerManager(forceNowPlaying: false)
        guard isInJam, let jamId = currentJamId else { return }
        let serialized: [[String: Any]] = tracks.map { t in
            var dict: [String: Any] = [
                "id": t.id,
                "title": t.title,
                "artist": t.artist
            ]
            if let alb = t.album { dict["album"] = alb }
            if let cov = t.coverUrl { dict["cover"] = cov }
            dict["duration"] = t.duration
            if t.durationSeconds > 0 { dict["duration_seconds"] = Int(t.durationSeconds.rounded()) }
            dict["source_url"] = buildJamStreamPath(for: t)
            return dict
        }
        sendJSON([
            "type": "SYNC_QUEUE",
            "room_id": jamId,
            "queue": serialized
        ])
    }

    public func requestSync() {
        guard isInJam else { return }
        sendJSON(["type": "SYNC"])
    }

    private func notifyAudioLoaded(trackId: String) {
        guard let jamId = currentJamId else { return }
        sendJSON([
            "type": "AUDIO_SOURCE_LOADED",
            "room_id": jamId,
            "client_id": clientId,
            "track_id": trackId
        ])
    }

    private func handleLocalTrackEnded(finishedTrackId: String) {
        guard isInJam, shouldAutoAdvanceTrackEnd, currentTrack?.id == finishedTrackId else { return }
        nextTrack()
    }

    private func syncDisplayToPlayerManager(forceNowPlaying: Bool) {
        let dur = progressStore.duration > 0 ? progressStore.duration : (currentTrack?.durationSeconds ?? 0)
        AudioPlayerManager.shared.applyJamExternalPlaybackState(
            track: currentTrack,
            isPlaying: isPlaying,
            currentTime: progressStore.currentPosition,
            duration: dur,
            queue: queueTracks,
            shouldUpdateNowPlaying: forceNowPlaying
        )
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

private final class JamWebSocketDelegate: NSObject, URLSessionWebSocketDelegate, URLSessionTaskDelegate {
    private let onOpen: (URLSessionWebSocketTask) -> Void
    private let onClose: (URLSessionWebSocketTask) -> Void

    init(
        onOpen: @escaping (URLSessionWebSocketTask) -> Void,
        onClose: @escaping (URLSessionWebSocketTask) -> Void
    ) {
        self.onOpen = onOpen
        self.onClose = onClose
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        onOpen(webSocketTask)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        onClose(webSocketTask)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let wsTask = task as? URLSessionWebSocketTask, error != nil {
            onClose(wsTask)
        }
    }
}
