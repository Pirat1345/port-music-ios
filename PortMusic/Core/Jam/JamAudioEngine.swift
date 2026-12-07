import Foundation
import AVFoundation
import CoreMedia

/// BeatSync Hardware-Audio-Engine für Port Music Jam auf iOS:
/// - Lädt den einheitlichen MP4/AAC-Stream (oder Offline-Cache) lokal in den RAM/Temp-Cache
///   und spielt über `AVAudioEngine` + `AVAudioPlayerNode` + `AVAudioUnitTimePitch`
/// - Ermöglicht sample-genaues Hardware-Scheduling (`AVAudioTime(hostTime:)`) ohne HTTP-Range-Seek-Stottern
/// - Unterstützt Remote-Only-Modus (`audioOutputEnabled == false`) mit virtueller Live-Timeline
/// - Fällt für übergroße Dateien (>45 MB) oder Sonderformate sauber auf `AVPlayer` zurück
@MainActor
public final class JamAudioEngine {
    public static let shared = JamAudioEngine()

    public static let maxTrustworthyOutputLatencyMs: Double = 100.0
    private static let lookaheadSeconds: Double = 0.02
    private static let maxLocalCacheFiles: Int = 5

    // MARK: - AVAudioEngine Nodes (Sample-Accurate Local Buffer/File Playback)
    private var audioEngine: AVAudioEngine? = nil
    private var playerNode: AVAudioPlayerNode? = nil
    private var timePitchNode: AVAudioUnitTimePitch? = nil
    private var audioFile: AVAudioFile? = nil
    private var audioFileFormat: AVAudioFormat? = nil
    private var scheduledStartSeconds: Double = 0.0
    private var scheduleGen: UInt64 = 0

    // MARK: - AVPlayer Fallback (nur für übergroße Streams >45 MB)
    private var fallbackPlayer: AVPlayer? = nil
    private var fallbackItem: AVPlayerItem? = nil
    private var fallbackStatusObserver: NSKeyValueObservation? = nil
    private var fallbackEndObserver: NSObjectProtocol? = nil
    private var isUsingFallback: Bool = false

    // MARK: - Shared State
    private var currentTrackId: String? = nil
    private var currentStreamURLString: String = ""
    private var currentServerURL: String = ""
    private var currentToken: String? = nil
    private var loadingTrackId: String? = nil
    private var isItemReady: Bool = false
    private var currentDurationSeconds: Double = 0.0
    private var isPlayingState: Bool = false
    private var lastReportedPositionSeconds: Double = 0.0
    private var globalVolume: Double = 1.0
    public var audioOutputEnabled: Bool = true

    // Server-Timeline-Anker
    private var anchorServerExecMs: Double = 0.0
    private var anchorPositionSeconds: Double = 0.0
    private var lastAnchorTrackId: String? = nil
    private var currentNudgeMs: Double = 0.0
    private var lastHardSeekUptimeMs: Double = 0.0

    private var loadGeneration: UInt64 = 0
    private var playCommandGeneration: UInt64 = 0
    private var activeDownloadTask: URLSessionDownloadTask? = nil
    private var scheduledPlayWorkItem: DispatchWorkItem? = nil
    private var scheduledPauseWorkItem: DispatchWorkItem? = nil
    private var progressTimer: Timer? = nil
    private var lastPlaybackEmitUptimeMs: Double = 0.0
    private var lastDriftCheckUptimeMs: Double = 0.0

    private var pendingPlayCommand: (
        trackId: String,
        serverTimeToExecuteMs: Double,
        positionSeconds: Double,
        estimatedServerTimeMs: Double,
        nudgeMs: Double
    )? = nil

    public var onTrackEnded: ((String) -> Void)?
    public var onPlaybackStateChanged: ((Bool, Double, Double, Bool) -> Void)?
    public var onAudioRouteChanged: (() -> Void)?
    public var serverTimeProvider: (() -> Double)?

    private var cacheDirectoryURL: URL {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("port_jam_audio_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private init() {
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if self.isPlayingState && self.audioOutputEnabled {
                    self.recoverAudioEngineAfterRouteOrInterruption()
                }
                self.onAudioRouteChanged?()
            }
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if type == .ended && self.isPlayingState && self.audioOutputEnabled {
                    self.recoverAudioEngineAfterRouteOrInterruption()
                }
            }
        }
    }

    // MARK: - AudioSession & Hardware Timing

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setActive(true)
        } catch {
            print("[JamAudioEngine] AudioSession error: \(error)")
        }
    }

    public func currentOutputLatencyMs() -> Double {
        let rawMs = AVAudioSession.sharedInstance().outputLatency * 1000.0
        if rawMs > Self.maxTrustworthyOutputLatencyMs || rawMs < 0 {
            return 0.0
        }
        return rawMs
    }

    private static func machHostTime(afterSeconds delay: Double) -> UInt64 {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let nanos = UInt64(max(0.0, delay) * 1_000_000_000.0)
        let numer = UInt64(max(1, info.numer))
        let denom = UInt64(max(1, info.denom))
        let ticks = (nanos / numer) &* denom + ((nanos % numer) &* denom) / numer
        return mach_absolute_time() &+ ticks
    }

    public func setGlobalVolume(_ volume: Double) {
        let clamped = max(0.0, min(1.0, volume))
        self.globalVolume = clamped
        audioEngine?.mainMixerNode.outputVolume = Float(clamped)
        fallbackPlayer?.volume = Float(clamped)
    }

    public func hasTrackLoaded(_ trackId: String) -> Bool {
        return currentTrackId == trackId && isItemReady
    }

    public func isTrackLoading(_ trackId: String) -> Bool {
        return loadingTrackId == trackId
    }

    public func currentPositionSeconds() -> Double {
        if !isPlayingState {
            return lastReportedPositionSeconds
        }
        if !audioOutputEnabled {
            return clampPosition(expectedServerPositionNow())
        }
        if isUsingFallback, let item = fallbackItem, item.status == .readyToPlay {
            let sec = item.currentTime().seconds
            if sec.isFinite && sec >= 0 {
                return clampPosition(sec)
            }
        }
        if let node = playerNode,
           let nodeTime = node.lastRenderTime,
           let playerTime = node.playerTime(forNodeTime: nodeTime),
           let file = audioFile,
           file.fileFormat.sampleRate > 0 {
            if playerTime.sampleTime < 0 {
                return clampPosition(scheduledStartSeconds)
            }
            let rate = Double(timePitchNode?.rate ?? 1.0)
            let played = (Double(playerTime.sampleTime) / playerTime.sampleRate) * rate
            return clampPosition(scheduledStartSeconds + max(0.0, played))
        }
        return clampPosition(lastReportedPositionSeconds)
    }

    public func currentDuration() -> Double {
        return currentDurationSeconds
    }

    public func getIsPlaying() -> Bool {
        return isPlayingState
    }

    // MARK: - Track Loading (Local File Cache + AVAudioFile)

    public func loadTrack(
        trackId: String,
        streamURLString: String,
        serverURL: String,
        token: String?,
        forceLowQuality: Bool = false
    ) async -> Double? {
        if !forceLowQuality,
           currentTrackId == trackId,
           isItemReady {
            return currentDurationSeconds > 0 ? currentDurationSeconds : nil
        }

        loadGeneration &+= 1
        playCommandGeneration &+= 1
        let myGen = loadGeneration

        cancelActiveDownload()
        cancelScheduledPlay()
        cancelScheduledPause()
        stopAudioNodes()
        cleanupFallbackPlayer()
        pendingPlayCommand = nil

        self.loadingTrackId = trackId
        self.currentTrackId = trackId
        self.currentStreamURLString = streamURLString
        self.currentServerURL = serverURL
        self.currentToken = token
        self.isItemReady = false
        self.isPlayingState = false
        self.isUsingFallback = false
        self.lastReportedPositionSeconds = 0.0
        self.currentDurationSeconds = 0.0
        self.scheduledStartSeconds = 0.0
        self.anchorServerExecMs = 0.0
        self.anchorPositionSeconds = 0.0
        self.lastAnchorTrackId = nil

        // Remote-Only-Modus: nichts herunterladen, sofort einsatzbereit melden
        if !audioOutputEnabled {
            self.loadingTrackId = nil
            self.isItemReady = true
            startProgressLoop()
            if let pending = self.pendingPlayCommand, pending.trackId == trackId {
                self.pendingPlayCommand = nil
                self.schedulePlay(
                    trackId: pending.trackId,
                    serverTimeToExecuteMs: pending.serverTimeToExecuteMs,
                    positionSeconds: pending.positionSeconds,
                    estimatedServerTimeMs: self.serverTimeProvider?() ?? pending.estimatedServerTimeMs,
                    nudgeMs: pending.nudgeMs
                )
            }
            return 0.0
        }

        configureAudioSession()

        // 1. Offline-Download oder lokaler Jam-Cache vorhanden?
        if let localOffline = OfflineDownloadManager.shared.localAudioFileURL(for: trackId) {
            return finishLoadingLocalFile(url: localOffline, trackId: trackId, loadGen: myGen)
        }
        if let cachedLocal = existingCachedFile(for: trackId) {
            return finishLoadingLocalFile(url: cachedLocal, trackId: trackId, loadGen: myGen)
        }

        // 2. Einheitlichen MP4/AAC-Stream vom Server laden
        guard PortNetworkFirewall.shared.allowsOnlineRequests,
              let resolvedURL = buildIOSCompatibleStreamURL(
                trackId: trackId,
                rawStreamURL: streamURLString,
                serverURL: serverURL,
                forceLowQuality: forceLowQuality
              ) else {
            if myGen == loadGeneration {
                loadingTrackId = nil
            }
            return nil
        }

        do {
            let downloadedURL = try await downloadAudioToCache(
                trackId: trackId,
                url: resolvedURL,
                serverURL: serverURL,
                token: token,
                loadGen: myGen
            )
            guard myGen == loadGeneration else { return nil }
            if let fileURL = downloadedURL {
                return finishLoadingLocalFile(url: fileURL, trackId: trackId, loadGen: myGen)
            }
        } catch {
            print("[JamAudioEngine] Download error for \(trackId): \(error)")
            if !forceLowQuality {
                let savedPending = self.pendingPlayCommand
                let retryDur = await loadTrack(
                    trackId: trackId,
                    streamURLString: streamURLString,
                    serverURL: serverURL,
                    token: token,
                    forceLowQuality: true
                )
                if self.pendingPlayCommand == nil, let pending = savedPending, pending.trackId == trackId {
                    if self.hasTrackLoaded(trackId) {
                        self.schedulePlay(
                            trackId: pending.trackId,
                            serverTimeToExecuteMs: pending.serverTimeToExecuteMs,
                            positionSeconds: pending.positionSeconds,
                            estimatedServerTimeMs: self.serverTimeProvider?() ?? pending.estimatedServerTimeMs,
                            nudgeMs: pending.nudgeMs
                        )
                    } else if self.loadingTrackId == trackId {
                        self.pendingPlayCommand = pending
                    }
                }
                return retryDur
            }
        }

        // Fallback auf AVPlayer-Streaming, falls Download fehlschlug
        guard myGen == loadGeneration else { return nil }
        return await loadFallbackAVPlayer(url: resolvedURL, trackId: trackId, serverURL: serverURL, token: token, loadGen: myGen)
    }

    private func finishLoadingLocalFile(url: URL, trackId: String, loadGen myGen: UInt64) -> Double? {
        guard myGen == loadGeneration else { return nil }

        // Übergroße Dateien (>45 MB) per AVPlayer statt AVAudioFile laden
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let fileSize = attrs[.size] as? NSNumber,
           fileSize.int64Value > 45 * 1024 * 1024 {
            return prepareLocalAVPlayerFallback(url: url, trackId: trackId, loadGen: myGen)
        }

        do {
            let file = try AVAudioFile(forReading: url)
            let sampleRate = file.fileFormat.sampleRate
            let duration = sampleRate > 0 ? Double(file.length) / sampleRate : 0.0
            self.audioFile = file
            self.audioFileFormat = file.processingFormat
            self.isUsingFallback = false
            self.currentDurationSeconds = duration
            self.isItemReady = true
            self.loadingTrackId = nil

            try setupAudioEngineGraph(format: file.processingFormat)
            startProgressLoop()

            if let pending = self.pendingPlayCommand, pending.trackId == trackId {
                self.pendingPlayCommand = nil
                self.schedulePlay(
                    trackId: pending.trackId,
                    serverTimeToExecuteMs: pending.serverTimeToExecuteMs,
                    positionSeconds: pending.positionSeconds,
                    estimatedServerTimeMs: self.serverTimeProvider?() ?? pending.estimatedServerTimeMs,
                    nudgeMs: pending.nudgeMs
                )
            }
            return duration > 0 ? duration : nil
        } catch {
            print("[JamAudioEngine] AVAudioFile open failed, using local AVPlayer fallback: \(error)")
            return prepareLocalAVPlayerFallback(url: url, trackId: trackId, loadGen: myGen)
        }
    }

    private func setupAudioEngineGraph(format: AVAudioFormat) throws {
        let engine = self.audioEngine ?? AVAudioEngine()
        let node = self.playerNode ?? AVAudioPlayerNode()
        let pitch = self.timePitchNode ?? AVAudioUnitTimePitch()

        if self.audioEngine == nil {
            engine.attach(node)
            engine.attach(pitch)
            self.audioEngine = engine
            self.playerNode = node
            self.timePitchNode = pitch
        }

        node.stop()
        engine.disconnectNodeOutput(node)
        engine.disconnectNodeOutput(pitch)
        engine.connect(node, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = Float(globalVolume)
        pitch.rate = 1.0
        pitch.pitch = 0.0

        engine.prepare()
        if !engine.isRunning {
            try engine.start()
        }
    }

    private func downloadAudioToCache(
        trackId: String,
        url: URL,
        serverURL: String,
        token: String?,
        loadGen myGen: UInt64
    ) async throws -> URL? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 4.0
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("PortMusic-iOS", forHTTPHeaderField: "User-Agent")
        req.setValue("iPhone", forHTTPHeaderField: "X-Device-Model")
        if PortOriginSecurity.isSameServerOrigin(url, serverURL: serverURL),
           let tok = token, !tok.isEmpty {
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.setValue(tok, forHTTPHeaderField: "x-session-token")
            req.setValue(AuthService.shared.deviceId, forHTTPHeaderField: "X-Device-ID")
        }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 3.0
        config.timeoutIntervalForResource = 5.0
        config.allowsCellularAccess = PortNetworkFirewall.shared.allowsCellularTraffic
        PortNetworkFirewall.applyPolicy(to: config)
        let session = URLSession(configuration: config)

        return try await withCheckedThrowingContinuation { [weak self] continuation in
            let task = session.downloadTask(with: req) { [weak self] tempURL, response, error in
                if let error = error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let tempURL = tempURL else {
                    continuation.resume(returning: nil)
                    return
                }
                let mime = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                if mime.contains("webm") || mime.contains("ogg") || mime.contains("text/html") {
                    continuation.resume(returning: nil)
                    return
                }
                let ext = mime.contains("mpeg") ? "mp3" : (mime.contains("wav") ? "wav" : "m4a")
                Task { @MainActor [weak self] in
                    guard let self = self, myGen == self.loadGeneration else {
                        continuation.resume(returning: nil)
                        return
                    }
                    let dest = self.cacheFileURL(for: trackId, ext: ext)
                    try? FileManager.default.removeItem(at: dest)
                    do {
                        try FileManager.default.moveItem(at: tempURL, to: dest)
                        self.pruneLocalCacheIfNeeded(keeping: dest)
                        continuation.resume(returning: dest)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            Task { @MainActor [weak self] in
                guard let self = self, myGen == self.loadGeneration else {
                    task.cancel()
                    continuation.resume(returning: nil)
                    return
                }
                self.activeDownloadTask = task
                task.resume()
            }
        }
    }

    private func safeCacheKey(for trackId: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return trackId.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
    }

    private func cacheFileURL(for trackId: String, ext: String) -> URL {
        return cacheDirectoryURL.appendingPathComponent("\(safeCacheKey(for: trackId)).\(ext)")
    }

    private func existingCachedFile(for trackId: String) -> URL? {
        for ext in ["m4a", "mp3", "wav", "aac"] {
            let candidate = cacheFileURL(for: trackId, ext: ext)
            if FileManager.default.fileExists(atPath: candidate.path),
               let attrs = try? FileManager.default.attributesOfItem(atPath: candidate.path),
               let size = attrs[.size] as? NSNumber,
               size.int64Value > 10_000 {
                return candidate
            }
        }
        return nil
    }

    private func pruneLocalCacheIfNeeded(keeping latest: URL) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectoryURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        if urls.count <= Self.maxLocalCacheFiles { return }
        let sorted = urls.filter { $0 != latest }.sorted { a, b in
            let dA = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let dB = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return dA < dB
        }
        let excess = urls.count - Self.maxLocalCacheFiles
        for u in sorted.prefix(excess) {
            try? FileManager.default.removeItem(at: u)
        }
    }

    // MARK: - AVPlayer Fallback (für übergroße Dateien / fehlgeschlagenen Download)

    private func prepareLocalAVPlayerFallback(url: URL, trackId: String, loadGen myGen: UInt64) -> Double? {
        guard myGen == loadGeneration else { return nil }
        let item = AVPlayerItem(asset: AVURLAsset(url: url))
        return attachFallbackItem(item, trackId: trackId, loadGen: myGen)
    }

    private func loadFallbackAVPlayer(
        url: URL,
        trackId: String,
        serverURL: String,
        token: String?,
        loadGen myGen: UInt64
    ) async -> Double? {
        var assetOptions: [String: Any] = [
            AVURLAssetAllowsCellularAccessKey: PortNetworkFirewall.shared.allowsCellularTraffic
        ]
        if PortOriginSecurity.isSameServerOrigin(url, serverURL: serverURL),
           let tok = token, !tok.isEmpty {
            assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = [
                "Authorization": "Bearer \(tok)",
                "x-session-token": tok
            ]
        }
        let item = AVPlayerItem(asset: AVURLAsset(url: url, options: assetOptions))
        _ = attachFallbackItem(item, trackId: trackId, loadGen: myGen)

        return await withCheckedContinuation { [weak self] continuation in
            let waiter = FallbackReadyWaiter(continuation: continuation)

            let obs = item.observe(\.status, options: [.initial, .new]) { [weak self] obs, _ in
                Task { @MainActor [weak self] in
                    guard let self = self, myGen == self.loadGeneration else {
                        waiter.finish(nil)
                        return
                    }
                    if obs.status == .readyToPlay {
                        let dur = obs.duration.seconds
                        let cleanDur = (dur.isFinite && dur > 0) ? dur : nil
                        waiter.finish(cleanDur ?? 0.0)
                    } else if obs.status == .failed {
                        if self.loadingTrackId == trackId {
                            self.loadingTrackId = nil
                        }
                        self.isItemReady = false
                        waiter.finish(nil)
                    }
                }
            }
            waiter.obsToken = obs

            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self = self, myGen == self.loadGeneration else {
                        waiter.finish(nil)
                        return
                    }
                    if item.status == .readyToPlay {
                        let dur = item.duration.seconds
                        waiter.finish((dur.isFinite && dur > 0) ? dur : 0.0)
                    } else {
                        if self.loadingTrackId == trackId {
                            self.loadingTrackId = nil
                        }
                        self.isItemReady = false
                        waiter.finish(nil)
                    }
                }
            }
            waiter.timeoutWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0, execute: work)
        }
    }

    private func attachFallbackItem(_ item: AVPlayerItem, trackId: String, loadGen myGen: UInt64) -> Double? {
        cleanupFallbackPlayer()
        self.isUsingFallback = true
        self.fallbackItem = item
        let player = AVPlayer(playerItem: item)
        player.volume = Float(globalVolume)
        self.fallbackPlayer = player

        fallbackStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] obs, _ in
            Task { @MainActor [weak self] in
                guard let self = self, myGen == self.loadGeneration else { return }
                if obs.status == .readyToPlay && !self.isItemReady {
                    self.isItemReady = true
                    self.loadingTrackId = nil
                    let dur = obs.duration.seconds
                    if dur.isFinite && dur > 0 {
                        self.currentDurationSeconds = dur
                    }
                    if let pending = self.pendingPlayCommand, pending.trackId == trackId {
                        self.pendingPlayCommand = nil
                        self.schedulePlay(
                            trackId: pending.trackId,
                            serverTimeToExecuteMs: pending.serverTimeToExecuteMs,
                            positionSeconds: pending.positionSeconds,
                            estimatedServerTimeMs: self.serverTimeProvider?() ?? pending.estimatedServerTimeMs,
                            nudgeMs: pending.nudgeMs
                        )
                    }
                }
            }
        }

        fallbackEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isPlayingState, self.currentTrackId == trackId else { return }
                self.isPlayingState = false
                self.lastReportedPositionSeconds = self.currentDurationSeconds
                self.onPlaybackStateChanged?(false, self.currentDurationSeconds, self.currentDurationSeconds, true)
                self.onTrackEnded?(trackId)
            }
        }

        startProgressLoop()
        return nil
    }

    // MARK: - Optimistische lokale Steuerung (<2ms)

    public func playOptimisticLocal(trackId: String, at positionSeconds: Double) {
        guard currentTrackId == trackId else { return }
        cancelScheduledPause()
        isPlayingState = true
        let clamped = clampPosition(positionSeconds)
        lastReportedPositionSeconds = clamped

        if !audioOutputEnabled {
            onPlaybackStateChanged?(true, clamped, currentDurationSeconds, true)
            return
        }

        if hasTrackLoaded(trackId) {
            scheduleAudioEngineSegment(at: clamped, delaySeconds: 0.0, trackId: trackId)
        } else {
            pendingPlayCommand = (
                trackId: trackId,
                serverTimeToExecuteMs: 0,
                positionSeconds: clamped,
                estimatedServerTimeMs: serverTimeProvider?() ?? 0,
                nudgeMs: currentNudgeMs
            )
        }
        onPlaybackStateChanged?(true, clamped, currentDurationSeconds, true)
    }

    public func pauseOptimisticLocal(at positionSeconds: Double) {
        cancelScheduledPlay()
        cancelScheduledPause()
        pendingPlayCommand = nil
        isPlayingState = false
        let clamped = clampPosition(positionSeconds)
        lastReportedPositionSeconds = clamped
        stopAudioNodes()
        fallbackPlayer?.pause()
        onPlaybackStateChanged?(false, clamped, currentDurationSeconds, true)
    }

    public func seekOptimisticLocal(to positionSeconds: Double) {
        let clamped = clampPosition(positionSeconds)
        lastReportedPositionSeconds = clamped
        anchorPositionSeconds = clamped
        anchorServerExecMs = serverTimeProvider?() ?? (Date().timeIntervalSince1970 * 1000.0)
        lastHardSeekUptimeMs = ProcessInfo.processInfo.systemUptime * 1000.0

        if audioOutputEnabled {
            if isUsingFallback, let player = fallbackPlayer {
                let cm = CMTime(seconds: clamped, preferredTimescale: 600)
                player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            } else if isPlayingState, let tid = currentTrackId, audioFile != nil {
                scheduleAudioEngineSegment(at: clamped, delaySeconds: 0.0, trackId: tid)
            }
        }
        onPlaybackStateChanged?(isPlayingState, clamped, currentDurationSeconds, true)
    }

    public func prepareSeekWhilePaused(trackId: String, to positionSeconds: Double) {
        guard currentTrackId == trackId, !isPlayingState else { return }
        let clamped = clampPosition(positionSeconds)
        lastReportedPositionSeconds = clamped
        if isUsingFallback, let player = fallbackPlayer {
            let cm = CMTime(seconds: clamped, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    public func setAudioOutputEnabled(_ enabled: Bool) {
        guard audioOutputEnabled != enabled else { return }
        audioOutputEnabled = enabled

        if !enabled {
            stopAudioNodes()
            fallbackPlayer?.pause()
            return
        }

        if let tid = currentTrackId, !currentStreamURLString.isEmpty {
            let wasPlaying = isPlayingState
            let execMs = anchorServerExecMs
            let pos = anchorPositionSeconds
            let urlStr = currentStreamURLString
            let srv = currentServerURL
            let tok = currentToken
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let _ = await self.loadTrack(trackId: tid, streamURLString: urlStr, serverURL: srv, token: tok)
                if wasPlaying && self.currentTrackId == tid {
                    self.schedulePlay(
                        trackId: tid,
                        serverTimeToExecuteMs: execMs,
                        positionSeconds: pos,
                        estimatedServerTimeMs: self.serverTimeProvider?() ?? (Date().timeIntervalSince1970 * 1000.0),
                        nudgeMs: self.currentNudgeMs
                    )
                }
            }
        }
    }

    // MARK: - Sample-Genaues Synchron-Scheduling

    public func schedulePlay(
        trackId: String,
        serverTimeToExecuteMs: Double,
        positionSeconds: Double,
        estimatedServerTimeMs: Double,
        nudgeMs: Double
    ) {
        cancelScheduledPause()
        cancelScheduledPlay()
        self.currentNudgeMs = nudgeMs

        if loadingTrackId == trackId && !hasTrackLoaded(trackId) {
            pendingPlayCommand = (
                trackId: trackId,
                serverTimeToExecuteMs: serverTimeToExecuteMs,
                positionSeconds: positionSeconds,
                estimatedServerTimeMs: estimatedServerTimeMs,
                nudgeMs: nudgeMs
            )
            self.isPlayingState = true
            self.lastReportedPositionSeconds = max(0.0, positionSeconds)
            onPlaybackStateChanged?(true, self.lastReportedPositionSeconds, currentDurationSeconds, true)
            return
        }

        guard currentTrackId == trackId, isItemReady else { return }

        pendingPlayCommand = nil
        playCommandGeneration &+= 1
        let myPlayGen = playCommandGeneration

        let effectiveExecMs = serverTimeToExecuteMs > 0 ? serverTimeToExecuteMs : estimatedServerTimeMs
        self.anchorServerExecMs = effectiveExecMs
        self.anchorPositionSeconds = max(0.0, positionSeconds)
        self.lastAnchorTrackId = trackId
        self.isPlayingState = true
        self.lastHardSeekUptimeMs = ProcessInfo.processInfo.systemUptime * 1000.0

        let outputLatencyMs = audioOutputEnabled ? currentOutputLatencyMs() : 0.0
        let effectiveNudgeMs = audioOutputEnabled ? nudgeMs : 0.0
        let waitTimeMs = (effectiveExecMs - estimatedServerTimeMs) - outputLatencyMs + effectiveNudgeMs

        let clampedTargetPos: Double
        let startDelaySeconds: Double

        if waitTimeMs > (Self.lookaheadSeconds * 1000.0) && waitTimeMs < 5000.0 {
            clampedTargetPos = clampPosition(positionSeconds)
            startDelaySeconds = waitTimeMs / 1000.0
        } else {
            let overdueSec = waitTimeMs < 0 ? (-waitTimeMs / 1000.0) : 0.0
            startDelaySeconds = 0.0
            clampedTargetPos = clampPosition(positionSeconds + overdueSec)
        }

        self.lastReportedPositionSeconds = clampedTargetPos
        onPlaybackStateChanged?(true, clampedTargetPos, currentDurationSeconds, true)
        startProgressLoop()

        if !audioOutputEnabled {
            stopAudioNodes()
            fallbackPlayer?.pause()
            return
        }

        configureAudioSession()

        if !isUsingFallback, audioFile != nil {
            scheduleAudioEngineSegment(at: clampedTargetPos, delaySeconds: startDelaySeconds, trackId: trackId)
            return
        }

        // AVPlayer fallback path
        if let player = fallbackPlayer {
            player.volume = Float(globalVolume)
            let cm = CMTime(seconds: clampedTargetPos, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] _ in
                Task { @MainActor [weak self, weak player] in
                    guard let self = self,
                          let player = player,
                          self.isPlayingState,
                          self.playCommandGeneration == myPlayGen else { return }
                    if startDelaySeconds > 0.025 {
                        player.pause()
                        let work = DispatchWorkItem { [weak player, weak self] in
                            Task { @MainActor [weak player, weak self] in
                                guard let self = self, self.isPlayingState, self.playCommandGeneration == myPlayGen else { return }
                                player?.play()
                            }
                        }
                        self.scheduledPlayWorkItem = work
                        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int((startDelaySeconds * 1000.0).rounded())), execute: work)
                    } else {
                        player.play()
                    }
                }
            }
        }
    }

    private func scheduleAudioEngineSegment(at positionSeconds: Double, delaySeconds: Double, trackId: String) {
        guard let file = audioFile,
              let node = playerNode,
              let engine = audioEngine else { return }

        let sampleRate = file.fileFormat.sampleRate
        guard sampleRate > 0 else { return }

        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                print("[JamAudioEngine] engine.start error: \(error)")
                return
            }
        }

        let totalFrames = file.length
        guard totalFrames > 64 else { return }
        let requestedFrame = max(0, AVAudioFramePosition((positionSeconds * sampleRate).rounded()))
        let safeTailMargin = min(totalFrames - 64, AVAudioFramePosition(sampleRate * 0.25))
        let startFrame = min(max(0, totalFrames - max(64, safeTailMargin)), requestedFrame)
        let remaining = totalFrames - startFrame
        guard remaining > 64 else { return }

        scheduleGen &+= 1
        let capturedGen = scheduleGen
        node.stop()
        timePitchNode?.rate = 1.0
        self.scheduledStartSeconds = Double(startFrame) / sampleRate

        let avTime: AVAudioTime? = delaySeconds > 0.005
            ? AVAudioTime(hostTime: Self.machHostTime(afterSeconds: delaySeconds))
            : nil

        node.scheduleSegment(
            file,
            startingFrame: startFrame,
            frameCount: AVAudioFrameCount(remaining),
            at: avTime,
            completionCallbackType: .dataPlayedBack
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self,
                      self.scheduleGen == capturedGen,
                      self.isPlayingState,
                      self.currentTrackId == trackId else { return }
                self.isPlayingState = false
                self.lastReportedPositionSeconds = self.currentDurationSeconds
                self.onPlaybackStateChanged?(false, self.currentDurationSeconds, self.currentDurationSeconds, true)
                self.onTrackEnded?(trackId)
            }
        }

        node.play()
    }

    public func schedulePause(
        positionSeconds: Double,
        serverTimeToExecuteMs: Double,
        estimatedServerTimeMs: Double,
        nudgeMs: Double
    ) {
        cancelScheduledPause()
        cancelScheduledPlay()
        pendingPlayCommand = nil
        playCommandGeneration &+= 1
        self.currentNudgeMs = nudgeMs

        let outputLatencyMs = audioOutputEnabled ? currentOutputLatencyMs() : 0.0
        let effectiveNudgeMs = audioOutputEnabled ? nudgeMs : 0.0
        let waitTimeMs = serverTimeToExecuteMs > 0
            ? (serverTimeToExecuteMs - estimatedServerTimeMs) - outputLatencyMs + effectiveNudgeMs
            : 0.0

        if waitTimeMs > 25.0 && waitTimeMs < 5000.0 && isPlayingState {
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.executePauseNow(positionSeconds: positionSeconds)
                }
            }
            scheduledPauseWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(waitTimeMs.rounded())), execute: work)
        } else {
            executePauseNow(positionSeconds: positionSeconds)
        }
    }

    private func executePauseNow(positionSeconds: Double) {
        scheduledPauseWorkItem = nil
        isPlayingState = false
        let clamped = clampPosition(positionSeconds)
        lastReportedPositionSeconds = clamped
        anchorServerExecMs = 0.0
        anchorPositionSeconds = clamped

        stopAudioNodes()
        if let player = fallbackPlayer {
            player.pause()
            if let item = fallbackItem, item.status == .readyToPlay {
                let cm = CMTime(seconds: clamped, preferredTimescale: 600)
                player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }

        onPlaybackStateChanged?(false, clamped, currentDurationSeconds, true)
    }

    public func applyLiveNudge(totalNudgeMs: Double, deltaMs: Double) {
        self.currentNudgeMs = totalNudgeMs
        guard isPlayingState, audioOutputEnabled else { return }

        if abs(deltaMs) >= 15.0 {
            let expected = clampPosition(expectedServerPositionNow())
            if !isUsingFallback, let tid = currentTrackId, audioFile != nil {
                scheduleAudioEngineSegment(at: expected, delaySeconds: 0.0, trackId: tid)
            } else if let player = fallbackPlayer {
                let targetCM = CMTime(seconds: expected, preferredTimescale: 600)
                player.seek(to: targetCM, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        } else {
            performDriftCorrectionTick()
        }
    }

    public func resyncToServerAnchor() {
        guard isPlayingState,
              audioOutputEnabled,
              currentTrackId == lastAnchorTrackId,
              anchorServerExecMs > 0 else {
            return
        }
        let expected = clampPosition(expectedServerPositionNow())
        let actual = currentPositionSeconds()
        guard abs(actual - expected) > 0.15 else { return }

        lastHardSeekUptimeMs = ProcessInfo.processInfo.systemUptime * 1000.0
        if !isUsingFallback, let tid = currentTrackId, audioFile != nil {
            scheduleAudioEngineSegment(at: expected, delaySeconds: 0.0, trackId: tid)
        } else if let player = fallbackPlayer, fallbackItem?.status == .readyToPlay {
            let cm = CMTime(seconds: expected, preferredTimescale: 600)
            player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    // MARK: - Drift-Abgleich & Progress Loop

    private func expectedServerPositionNow() -> Double {
        guard anchorServerExecMs > 0 else {
            return lastReportedPositionSeconds
        }
        let serverNow = serverTimeProvider?() ?? (Date().timeIntervalSince1970 * 1000.0)
        let outputLatencyMs = audioOutputEnabled ? currentOutputLatencyMs() : 0.0
        let nudge = audioOutputEnabled ? currentNudgeMs : 0.0
        let elapsedMs = (serverNow - anchorServerExecMs) - outputLatencyMs + nudge
        return max(0.0, anchorPositionSeconds + (elapsedMs / 1000.0))
    }

    private func startProgressLoop() {
        stopProgressLoop()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isPlayingState else { return }
                let pos = self.currentPositionSeconds()
                self.lastReportedPositionSeconds = pos

                let nowUptime = ProcessInfo.processInfo.systemUptime * 1000.0
                if self.audioOutputEnabled && nowUptime - self.lastDriftCheckUptimeMs >= 800.0 {
                    self.lastDriftCheckUptimeMs = nowUptime
                    self.performDriftCorrectionTick()
                }

                if nowUptime - self.lastPlaybackEmitUptimeMs >= 250.0 {
                    self.lastPlaybackEmitUptimeMs = nowUptime
                    self.onPlaybackStateChanged?(true, pos, self.currentDurationSeconds, false)
                }
            }
        }
    }

    private func stopProgressLoop() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func performDriftCorrectionTick() {
        guard isPlayingState,
              audioOutputEnabled,
              currentTrackId == lastAnchorTrackId,
              anchorServerExecMs > 0 else {
            return
        }

        let serverNow = serverTimeProvider?() ?? (Date().timeIntervalSince1970 * 1000.0)
        if serverNow < anchorServerExecMs { return }

        let expected = expectedServerPositionNow()
        if currentDurationSeconds > 1.0 && expected >= currentDurationSeconds - 0.15 {
            return
        }

        let actual = currentPositionSeconds()
        let driftSec = actual - expected
        let absDrift = abs(driftSec)
        let nowUptime = ProcessInfo.processInfo.systemUptime * 1000.0

        if !isUsingFallback, let tid = currentTrackId, audioFile != nil {
            if absDrift > 0.25 {
                if nowUptime - lastHardSeekUptimeMs < 1500.0 { return }
                lastHardSeekUptimeMs = nowUptime
                scheduleAudioEngineSegment(at: clampPosition(expected), delaySeconds: 0.0, trackId: tid)
            } else if absDrift > 0.025 {
                let targetRate: Float = driftSec > 0 ? 0.99 : 1.01
                if abs((timePitchNode?.rate ?? 1.0) - targetRate) > 0.001 {
                    timePitchNode?.rate = targetRate
                }
            } else if abs((timePitchNode?.rate ?? 1.0) - 1.0) > 0.001 {
                timePitchNode?.rate = 1.0
            }
            return
        }

        if let player = fallbackPlayer, fallbackItem?.status == .readyToPlay {
            if absDrift > 0.50 {
                if nowUptime - lastHardSeekUptimeMs < 2500.0 { return }
                lastHardSeekUptimeMs = nowUptime
                let cm = CMTime(seconds: clampPosition(expected), preferredTimescale: 600)
                player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
            } else if absDrift > 0.025 {
                let targetRate: Float = driftSec > 0 ? 0.985 : 1.015
                if abs(player.rate - targetRate) > 0.002 {
                    player.rate = targetRate
                }
            } else if abs(player.rate - 1.0) > 0.002 {
                player.rate = 1.0
            }
        }
    }

    private func recoverAudioEngineAfterRouteOrInterruption() {
        configureAudioSession()
        if !isUsingFallback, let tid = currentTrackId, audioFile != nil {
            let expected = clampPosition(expectedServerPositionNow())
            scheduleAudioEngineSegment(at: expected, delaySeconds: 0.0, trackId: tid)
        } else if let player = fallbackPlayer {
            player.play()
        }
    }

    // MARK: - Cleanup

    public func stopAll() {
        loadGeneration &+= 1
        playCommandGeneration &+= 1
        cancelActiveDownload()
        cancelScheduledPlay()
        cancelScheduledPause()
        stopProgressLoop()
        stopAudioNodes()
        cleanupFallbackPlayer()
        audioEngine?.stop()
        pendingPlayCommand = nil

        audioFile = nil
        audioFileFormat = nil
        currentTrackId = nil
        currentStreamURLString = ""
        loadingTrackId = nil
        isItemReady = false
        isPlayingState = false
        isUsingFallback = false
        lastReportedPositionSeconds = 0.0
        currentDurationSeconds = 0.0
        scheduledStartSeconds = 0.0
        anchorServerExecMs = 0.0
        anchorPositionSeconds = 0.0
        lastAnchorTrackId = nil
    }

    private func stopAudioNodes() {
        scheduleGen &+= 1
        playerNode?.stop()
        timePitchNode?.rate = 1.0
    }

    private func cleanupFallbackPlayer() {
        fallbackStatusObserver?.invalidate()
        fallbackStatusObserver = nil
        if let obs = fallbackEndObserver {
            NotificationCenter.default.removeObserver(obs)
            fallbackEndObserver = nil
        }
        fallbackPlayer?.pause()
        fallbackPlayer?.replaceCurrentItem(with: nil)
        fallbackPlayer = nil
        fallbackItem = nil
    }

    private func cancelActiveDownload() {
        activeDownloadTask?.cancel()
        activeDownloadTask = nil
    }

    private func cancelScheduledPlay() {
        scheduledPlayWorkItem?.cancel()
        scheduledPlayWorkItem = nil
    }

    private func cancelScheduledPause() {
        scheduledPauseWorkItem?.cancel()
        scheduledPauseWorkItem = nil
    }

    private func clampPosition(_ sec: Double) -> Double {
        let low = max(0.0, sec)
        if currentDurationSeconds > 1.0 {
            return min(currentDurationSeconds, low)
        }
        return low
    }

    private func buildIOSCompatibleStreamURL(
        trackId: String,
        rawStreamURL: String,
        serverURL: String,
        forceLowQuality: Bool = false
    ) -> URL? {
        let cleanServer = PortOriginSecurity.normalizeServerURL(serverURL)

        let resolvedString: String
        if rawStreamURL.hasPrefix("http://") || rawStreamURL.hasPrefix("https://") {
            resolvedString = rawStreamURL
        } else if rawStreamURL.hasPrefix("/") {
            resolvedString = cleanServer + rawStreamURL
        } else if !rawStreamURL.isEmpty {
            resolvedString = cleanServer + "/" + rawStreamURL
        } else {
            let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#"))
            let encoded = trackId.addingPercentEncoding(withAllowedCharacters: allowed) ?? trackId
            resolvedString = "\(cleanServer)/api/stream/\(encoded)"
        }

        guard var comps = URLComponents(string: resolvedString) else { return nil }
        if comps.path.contains("/api/stream/") {
            var items = comps.queryItems ?? []
            if !items.contains(where: { $0.name.lowercased() == "format" }) {
                items.append(URLQueryItem(name: "format", value: "mp4"))
            }
            let prefersLow = forceLowQuality || PortNetworkFirewall.shared.effectiveAudioQuality == "low"
            if prefersLow {
                items.removeAll { $0.name.lowercased() == "quality" }
                items.append(URLQueryItem(name: "quality", value: "low"))
            }
            comps.queryItems = items
        }
        return comps.url
    }
}

@MainActor
private final class FallbackReadyWaiter: @unchecked Sendable {
    private var resumed = false
    var timeoutWork: DispatchWorkItem? = nil
    var obsToken: NSKeyValueObservation? = nil
    private let continuation: CheckedContinuation<Double?, Never>

    init(continuation: CheckedContinuation<Double?, Never>) {
        self.continuation = continuation
    }

    func finish(_ value: Double?) {
        guard !resumed else { return }
        resumed = true
        timeoutWork?.cancel()
        timeoutWork = nil
        obsToken?.invalidate()
        obsToken = nil
        continuation.resume(returning: value)
    }
}
