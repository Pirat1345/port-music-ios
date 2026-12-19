import Foundation
import AVFoundation
import MediaPlayer
import Combine
import UIKit
import CoreImage

@MainActor
public final class AudioPlayerProgress: ObservableObject {
    public static let shared = AudioPlayerProgress()

    @Published public var currentTime: Double = 0.0

    private init() {}
}

@MainActor
public final class AudioPlayerVisibility: ObservableObject {
    public static let shared = AudioPlayerVisibility()

    @Published public private(set) var hasActiveTrack: Bool = false

    private init() {}

    fileprivate func updateTrack(_ track: Track?) {
        let nextHas = (track != nil)
        if hasActiveTrack != nextHas {
            hasActiveTrack = nextHas
        }
    }
}

@MainActor
public final class AudioPlayerPresence: ObservableObject {
    public static let shared = AudioPlayerPresence()

    @Published public private(set) var hasActiveTrack: Bool = false
    @Published public private(set) var activeTrackId: String? = nil
    @Published public private(set) var isPlaying: Bool = false

    private init() {}

    fileprivate func updateTrack(_ track: Track?) {
        AudioPlayerVisibility.shared.updateTrack(track)
        let nextHas = (track != nil)
        let nextId = track?.id
        if hasActiveTrack != nextHas {
            hasActiveTrack = nextHas
        }
        if activeTrackId != nextId {
            activeTrackId = nextId
        }
    }

    fileprivate func updateIsPlaying(_ playing: Bool) {
        if isPlaying != playing {
            isPlaying = playing
        }
    }
}

@MainActor
public final class AudioPlayerManager: ObservableObject {
    public static let shared = AudioPlayerManager()

    // MARK: - Reactive State (Non-High-Frequency)
    @Published public private(set) var currentTrack: Track? = nil {
        didSet {
            AudioPlayerPresence.shared.updateTrack(currentTrack)
        }
    }
    @Published public private(set) var isPlaying: Bool = false {
        didSet {
            AudioPlayerPresence.shared.updateIsPlaying(isPlaying)
        }
    }
    @Published public private(set) var isBuffering: Bool = false
    @Published public private(set) var isPlayingOffline: Bool = false
    @Published public private(set) var duration: Double = 0.0
    @Published public private(set) var queue: [Track] = []
    @Published public private(set) var queueIndex: Int = 0
    @Published public private(set) var recentTracks: [Track] = []
    @Published public private(set) var pastTracks: [Track] = []

    @Published public var isShuffle: Bool = false
    /// Unsortierte Ausgangs-Warteschlange, damit Shuffle an/aus die echte Reihenfolge sauber wiederherstellt.
    private var unshuffledQueue: [Track] = []
    @Published public var isRepeat: Bool = false

    // Entkoppelte Wiedergabeposition: AudioPlayerProgress publiziert separat,
    // damit nicht der gesamte SwiftUI-View-Tree (HomeView, MainTabView, TrackRows) 4x pro Sekunde invalidiert wird.
    private var lastClockSampleHostTime: TimeInterval = 0
    private var lastClockSampleSongTime: Double = 0

    public var currentTime: Double {
        get { AudioPlayerProgress.shared.currentTime }
        set {
            AudioPlayerProgress.shared.currentTime = newValue
            lastClockSampleSongTime = newValue
            lastClockSampleHostTime = ProcessInfo.processInfo.systemUptime
        }
    }

    public func liveInterpolatedPlaybackTime() -> Double {
        let base = AudioPlayerProgress.shared.currentTime
        guard isPlaying, !isBuffering, isEngineItemActivated, lastClockSampleHostTime > 0 else {
            return base
        }
        let elapsed = max(0.0, ProcessInfo.processInfo.systemUptime - lastClockSampleHostTime)
        let interpolated = lastClockSampleSongTime + min(0.32, elapsed)
        return duration > 0 ? min(duration, interpolated) : interpolated
    }

    public private(set) var currentServerURL: String? = nil
    private var lastPreviousTapTime: Date? = nil
    private var isNavigatingBackward: Bool = false
    private var pendingSeekTime: Double? = nil
    private var activeQualityOverride: String? = nil
    private var didAttemptQualityFallbackForCurrentTrack: Bool = false
    private var consecutiveFailureSkips: Int = 0
    private var isAdvancingAfterFailure: Bool = false
    private var handledEndForCurrentItem: Bool = false
    private var isExtendingAutoplay: Bool = false
    private var autoplayGeneration: Int = 0
    private var prefetchedStreamIds: Set<String> = []
    private var skipTimerWorkItem: DispatchWorkItem? = nil
    private var prebufferDebounceWorkItem: DispatchWorkItem? = nil
    private var nowPlayingQueue = DispatchQueue(label: "com.portmusic.player.nowplaying", qos: .utility)
    private var nowPlayingWorkItem: DispatchWorkItem? = nil
    private var deferredEnginePlayWorkItem: DispatchWorkItem? = nil
    private var deferredArtworkTask: Task<Void, Never>? = nil
    private var lastStartPlaybackTime: Double = 0
    private var consecutiveRapidSkipCount: Int = 0

    private struct PreloadedPlayerItem {
        let trackId: String
        let qualityKey: String
        let isOffline: Bool
        let item: AVPlayerItem
    }
    public private(set) var lastTransitionDirection: Int = 0
    private let backdropMemoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 40
        return cache
    }()
    private var bufferingGraceWorkItem: DispatchWorkItem? = nil
    private var persistenceQueue = DispatchQueue(label: "com.portmusic.player.persistence", qos: .utility)
    private var persistStateWorkItem: DispatchWorkItem? = nil
    private var persistRecentWorkItem: DispatchWorkItem? = nil
    private var playbackReportTask: Task<Void, Never>? = nil
    nonisolated private static let sharedBackdropCIContext = CIContext(options: [.useSoftwareRenderer: false])

    private struct ActiveListenSession {
        let clientEventId: String
        let track: Track
        let sourceContext: String
        let startedAtMs: Int64
        var activeListenedSec: Double
        var lastObservedPlayerSec: Double
        var lastCheckpointSentSec: Double
        var hasPromotedToRecent: Bool
    }

    private var activeListenSession: ActiveListenSession? = nil
    private var activeSourceContext: String = "direct"
    private var activeQueueId: String? = nil

    // Skip-Recovery & < 30s Seed-Schutz
    private var sessionEarlySkippedIds: Set<String> = []
    private var lastQualifiedSeedTrack: Track? = nil
    private var consecutiveEarlySkips: Int = 0
    private var recentEarlySkipArtists: [String] = []
    private var sessionBlockedArtists: Set<String> = []

    private var isAdvancingViaNextSkip: Bool = false
    private let recentTracksStorageKey = "port_music_recent_tracks"

    private var configuredSkipTimeoutSeconds: Int {
        if UserDefaults.standard.object(forKey: "playback_skip_timeout") != nil {
            return max(0, UserDefaults.standard.integer(forKey: "playback_skip_timeout"))
        }
        return 10
    }

    // MARK: - Internal Player Engine (Offloaded off Main Thread)
    private final class AVQueueEngine: @unchecked Sendable {
        let controlQueue = DispatchQueue(label: "com.portmusic.avplayer.control", qos: .userInteractive)
        private let stateLock = NSLock()
        private var _latestGeneration: Int = 0
        private var _hasPreloadedNextItems: Bool = false

        var player: AVQueuePlayer? = nil
        var preloadedNextItems: [String: PreloadedPlayerItem] = [:] {
            didSet {
                stateLock.lock()
                _hasPreloadedNextItems = !preloadedNextItems.isEmpty
                stateLock.unlock()
            }
        }
        weak var activeObservedItem: AVPlayerItem? = nil
        var timeObserverToken: Any? = nil
        var playerTimeControlObserver: NSKeyValueObservation? = nil
        var itemStatusObserver: NSKeyValueObservation? = nil
        var itemDurationObserver: NSKeyValueObservation? = nil
        var itemBufferObserver: NSKeyValueObservation? = nil
        var endObserverToken: NSObjectProtocol? = nil
        var failObserverToken: NSObjectProtocol? = nil
        weak var owner: AudioPlayerManager?

        func bumpGeneration() -> Int {
            stateLock.lock()
            _latestGeneration &+= 1
            let g = _latestGeneration
            stateLock.unlock()
            return g
        }

        func currentGeneration() -> Int {
            stateLock.lock()
            let g = _latestGeneration
            stateLock.unlock()
            return g
        }

        var hasPreloadedNextItems: Bool {
            stateLock.lock()
            let has = _hasPreloadedNextItems
            stateLock.unlock()
            return has
        }

        func setVolume(_ volume: Float) {
            let clamped = max(0.0, min(1.0, volume))
            controlQueue.async { [weak self] in
                self?.player?.volume = clamped
            }
        }

        func cancelItemLoading(_ item: AVPlayerItem?) {
            item?.asset.cancelLoading()
        }

        func removeTrailingQueueItems(from player: AVQueuePlayer, cancelLoadingExcept keepItem: AVPlayerItem? = nil) {
            for item in player.items().dropFirst() {
                if item !== keepItem {
                    cancelItemLoading(item)
                }
                player.remove(item)
            }
        }

        func cleanupObservers(cancelingExcept keepItem: AVPlayerItem? = nil) {
            itemStatusObserver?.invalidate()
            itemStatusObserver = nil
            itemDurationObserver?.invalidate()
            itemDurationObserver = nil
            itemBufferObserver?.invalidate()
            itemBufferObserver = nil
            if let token = endObserverToken {
                NotificationCenter.default.removeObserver(token)
                endObserverToken = nil
            }
            if let token = failObserverToken {
                NotificationCenter.default.removeObserver(token)
                failObserverToken = nil
            }
            if let old = activeObservedItem, old !== keepItem {
                cancelItemLoading(old)
            }
            activeObservedItem = nil
        }

        private func installPeriodicTimeObserver(on player: AVQueuePlayer) {
            if let token = timeObserverToken {
                player.removeTimeObserver(token)
                timeObserverToken = nil
            }
            let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
            timeObserverToken = player.addPeriodicTimeObserver(
                forInterval: interval,
                queue: .main
            ) { [weak self] time in
                let sec = time.seconds
                Task { @MainActor [weak self] in
                    self?.owner?.handlePeriodicTimeTick(seconds: sec)
                }
            }
        }

        private func installTimeControlObserver(on player: AVQueuePlayer) {
            playerTimeControlObserver?.invalidate()
            playerTimeControlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observedPlayer, _ in
                guard let self else { return }
                let status = observedPlayer.timeControlStatus
                let reason = observedPlayer.reasonForWaitingToPlay
                self.controlQueue.async { [weak self] in
                    guard let self else { return }
                    let generation = self.currentGeneration()
                    Task { @MainActor [weak owner = self.owner] in
                        owner?.onEngineTimeControlStatusChanged(generation: generation, status: status, reason: reason)
                    }
                }
            }
        }

        private func observeItem(_ item: AVPlayerItem, trackId: String, isLive: Bool, generation: Int) {
            itemStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
                guard let self else { return }
                self.controlQueue.async { [weak self] in
                    guard let self,
                          self.currentGeneration() == generation,
                          self.activeObservedItem === observedItem else { return }
                    let status = observedItem.status
                    let dur = observedItem.duration.seconds
                    let err = observedItem.error
                    Task { @MainActor [weak owner = self.owner] in
                        owner?.onEngineItemStatusChanged(
                            generation: generation,
                            status: status,
                            durationSeconds: dur,
                            error: err
                        )
                    }
                }
            }

            itemDurationObserver = item.observe(\.duration, options: [.initial, .new]) { [weak self] observedItem, _ in
                guard let self else { return }
                self.controlQueue.async { [weak self] in
                    guard let self,
                          self.currentGeneration() == generation,
                          self.activeObservedItem === observedItem else { return }
                    let dur = observedItem.duration.seconds
                    Task { @MainActor [weak owner = self.owner] in
                        owner?.onEngineItemDurationChanged(generation: generation, durationSeconds: dur)
                    }
                }
            }

            itemBufferObserver = item.observe(\.isPlaybackLikelyToKeepUp, options: [.new]) { [weak self] observedItem, _ in
                guard let self else { return }
                self.controlQueue.async { [weak self] in
                    guard let self,
                          self.currentGeneration() == generation,
                          self.activeObservedItem === observedItem else { return }
                    let likely = observedItem.isPlaybackLikelyToKeepUp
                    let status = observedItem.status
                    Task { @MainActor [weak owner = self.owner] in
                        owner?.onEngineItemBufferChanged(generation: generation, likelyToKeepUp: likely, status: status)
                    }
                }
            }

            endObserverToken = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: nil
            ) { [weak self] notification in
                guard let self else { return }
                let endedItem = notification.object as? AVPlayerItem
                let rawPos = endedItem?.currentTime().seconds
                let rawDur = endedItem?.duration.seconds
                let err = endedItem?.error
                let capturedPos = (rawPos?.isFinite == true) ? rawPos : nil
                let capturedDur = (rawDur?.isFinite == true) ? rawDur : nil
                self.controlQueue.async { [weak self] in
                    guard let self,
                          self.currentGeneration() == generation,
                          let endedItem,
                          self.activeObservedItem === endedItem else { return }
                    Task { @MainActor [weak owner = self.owner] in
                        owner?.handleNaturalTrackEnd(
                            generation: generation,
                            capturedPosition: capturedPos,
                            capturedItemDuration: capturedDur,
                            itemError: err
                        )
                    }
                }
            }

            failObserverToken = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemFailedToPlayToEndTime,
                object: item,
                queue: nil
            ) { [weak self] notification in
                guard let self else { return }
                let failedItem = notification.object as? AVPlayerItem
                let failError = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
                let rawPos = failedItem?.currentTime().seconds
                let capturedPos = (rawPos?.isFinite == true) ? rawPos : nil
                self.controlQueue.async { [weak self] in
                    guard let self,
                          self.currentGeneration() == generation,
                          let failedItem,
                          self.activeObservedItem === failedItem else { return }
                    Task { @MainActor [weak owner = self.owner] in
                        owner?.handleStreamFailedToEnd(
                            generation: generation,
                            capturedPosition: capturedPos,
                            error: failError
                        )
                    }
                }
            }
        }

        func play(
            trackId: String,
            isLive: Bool,
            playbackURL: URL,
            isOffline: Bool,
            resolvedQualityKey: String,
            allowsCellular: Bool,
            generation: Int
        ) {
            controlQueue.async { [weak self] in
                guard let self, self.currentGeneration() == generation else { return }
                let eqStartNs = DispatchTime.now().uptimeNanoseconds

                let playerItem: AVPlayerItem
                let reusedPreload = self.preloadedNextItems.removeValue(forKey: trackId)
                if let pre = reusedPreload,
                   pre.isOffline == isOffline,
                   pre.qualityKey == resolvedQualityKey,
                   pre.item.status != .failed,
                   pre.item.error == nil {
                    playerItem = pre.item
                } else {
                    self.cancelItemLoading(reusedPreload?.item)
                    if isOffline {
                        playerItem = AVPlayerItem(url: playbackURL)
                        playerItem.preferredForwardBufferDuration = 6.0
                    } else {
                        let asset = AVURLAsset(
                            url: playbackURL,
                            options: [AVURLAssetAllowsCellularAccessKey: allowsCellular]
                        )
                        playerItem = AVPlayerItem(asset: asset)
                        playerItem.preferredForwardBufferDuration = isLive ? 4.0 : 6.0
                    }
                }

                // Pruefen ob waehrend Item-Erzeugung schon weiter-geskippt wurde
                guard self.currentGeneration() == generation else {
                    if self.player?.items().contains(where: { $0 === playerItem }) != true {
                        self.cancelItemLoading(playerItem)
                    }
                    return
                }

                self.cleanupObservers(cancelingExcept: playerItem)
                self.activeObservedItem = playerItem
                self.observeItem(playerItem, trackId: trackId, isLive: isLive, generation: generation)

                if let existing = self.player {
                    if existing.currentItem === playerItem {
                        self.removeTrailingQueueItems(from: existing)
                    } else if existing.items().dropFirst().first === playerItem,
                              playerItem.status == .readyToPlay {
                        for item in existing.items().dropFirst(2) {
                            self.cancelItemLoading(item)
                            existing.remove(item)
                        }
                        self.cancelItemLoading(existing.currentItem)
                        existing.advanceToNextItem()
                    } else {
                        existing.pause()
                        if existing.currentItem !== playerItem {
                            self.cancelItemLoading(existing.currentItem)
                        }
                        self.removeTrailingQueueItems(from: existing, cancelLoadingExcept: playerItem)
                        existing.replaceCurrentItem(with: playerItem)
                    }
                } else {
                    let newPlayer = AVQueuePlayer(playerItem: playerItem)
                    newPlayer.automaticallyWaitsToMinimizeStalling = true
                    newPlayer.allowsExternalPlayback = true
                    self.player = newPlayer
                    self.installPeriodicTimeObserver(on: newPlayer)
                    self.installTimeControlObserver(on: newPlayer)
                }

                guard self.currentGeneration() == generation else { return }
                self.player?.play()

                let isReady = (playerItem.status == .readyToPlay)
                let likelyKeepUp = playerItem.isPlaybackLikelyToKeepUp
                let preDur = playerItem.duration.seconds
                let itemErr = playerItem.error
                let engineMs = Double(DispatchTime.now().uptimeNanoseconds - eqStartNs) / 1_000_000.0

                Task { @MainActor [weak owner = self.owner] in
                    owner?.onEnginePlaybackActivated(
                        generation: generation,
                        trackId: trackId,
                        isLive: isLive,
                        isOffline: isOffline,
                        isReady: isReady,
                        likelyKeepUp: likelyKeepUp,
                        durationSeconds: preDur,
                        error: itemErr,
                        engineMs: engineMs
                    )
                }
            }
        }

        func resume(generation: Int) {
            controlQueue.async { [weak self] in
                guard let self, self.currentGeneration() == generation else { return }
                self.player?.play()
            }
        }

        func pause(generation: Int) {
            controlQueue.async { [weak self] in
                guard let self, self.currentGeneration() == generation else { return }
                self.player?.pause()
            }
        }

        func seek(to targetSeconds: Double, generation: Int) {
            let time = CMTime(seconds: targetSeconds, preferredTimescale: 600)
            let tolerance = CMTime(seconds: 0.25, preferredTimescale: 600)
            controlQueue.async { [weak self] in
                guard let self, self.currentGeneration() == generation, let player = self.player else { return }
                player.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak owner = self.owner] _ in
                    Task { @MainActor [weak owner] in
                        owner?.updateNowPlayingInfo()
                    }
                }
            }
        }

        func clearPreloadedItems(keepOfflineOnly: Bool) {
            controlQueue.async { [weak self] in
                guard let self else { return }
                if keepOfflineOnly {
                    for (key, entry) in self.preloadedNextItems where !entry.isOffline {
                        self.cancelItemLoading(entry.item)
                        self.preloadedNextItems.removeValue(forKey: key)
                    }
                    if let player = self.player {
                        for item in player.items().dropFirst() {
                            let isKept = self.preloadedNextItems.values.contains { $0.item === item }
                            if !isKept {
                                self.cancelItemLoading(item)
                                player.remove(item)
                            }
                        }
                    }
                } else {
                    for entry in self.preloadedNextItems.values {
                        self.cancelItemLoading(entry.item)
                    }
                    self.preloadedNextItems.removeAll()
                    if let player = self.player {
                        self.removeTrailingQueueItems(from: player)
                    }
                }
            }
        }

        func stopAndClear(resetPlayer: Bool, keepOfflinePreloads: Bool, generation: Int) {
            controlQueue.async { [weak self] in
                guard let self else { return }
                if keepOfflinePreloads {
                    for (key, entry) in self.preloadedNextItems where !entry.isOffline {
                        self.cancelItemLoading(entry.item)
                        self.preloadedNextItems.removeValue(forKey: key)
                    }
                } else {
                    for entry in self.preloadedNextItems.values {
                        self.cancelItemLoading(entry.item)
                    }
                    self.preloadedNextItems.removeAll()
                }

                self.player?.pause()
                self.cleanupObservers(cancelingExcept: nil)
                if let p = self.player {
                    self.removeTrailingQueueItems(from: p)
                    self.cancelItemLoading(p.currentItem)
                    p.replaceCurrentItem(with: nil)
                    if resetPlayer {
                        self.playerTimeControlObserver?.invalidate()
                        self.playerTimeControlObserver = nil
                        if let token = self.timeObserverToken {
                            p.removeTimeObserver(token)
                            self.timeObserverToken = nil
                        }
                        self.player = nil
                    }
                }
            }
        }

        func prebufferNextTrack(
            trackId: String,
            isOffline: Bool,
            targetURL: URL,
            targetQuality: String,
            isDataSaver: Bool,
            allowsCellular: Bool,
            generation: Int
        ) {
            controlQueue.async { [weak self] in
                guard let self, self.currentGeneration() == generation else { return }

                for (key, entry) in self.preloadedNextItems where key != trackId {
                    self.cancelItemLoading(entry.item)
                    self.preloadedNextItems.removeValue(forKey: key)
                }

                let primaryPre: PreloadedPlayerItem
                if let existing = self.preloadedNextItems[trackId],
                   existing.isOffline == isOffline,
                   existing.qualityKey == targetQuality,
                   existing.item.status != .failed,
                   existing.item.error == nil {
                    primaryPre = existing
                } else {
                    if let stale = self.preloadedNextItems.removeValue(forKey: trackId) {
                        self.cancelItemLoading(stale.item)
                        if let p = self.player, p.items().contains(where: { $0 === stale.item && $0 !== p.currentItem }) {
                            p.remove(stale.item)
                        }
                    }

                    let item: AVPlayerItem
                    if isOffline {
                        item = AVPlayerItem(url: targetURL)
                        item.preferredForwardBufferDuration = 6.0
                    } else {
                        let asset = AVURLAsset(
                            url: targetURL,
                            options: [AVURLAssetAllowsCellularAccessKey: allowsCellular]
                        )
                        asset.loadValuesAsynchronously(forKeys: ["playable"], completionHandler: nil)
                        item = AVPlayerItem(asset: asset)
                        if isDataSaver {
                            item.preferredPeakBitRate = 96_000
                            item.preferredForwardBufferDuration = 12.0
                        } else {
                            item.preferredForwardBufferDuration = 6.0
                        }
                    }
                    let pre = PreloadedPlayerItem(
                        trackId: trackId,
                        qualityKey: targetQuality,
                        isOffline: isOffline,
                        item: item
                    )
                    self.preloadedNextItems[trackId] = pre
                    primaryPre = pre
                }

                if let player = self.player,
                   let currentItem = player.currentItem,
                   primaryPre.item !== currentItem,
                   (isOffline || currentItem.status == .readyToPlay) {
                    if player.items().dropFirst().first !== primaryPre.item {
                        self.removeTrailingQueueItems(from: player)
                        if !player.items().contains(where: { $0 === primaryPre.item }),
                           player.canInsert(primaryPre.item, after: currentItem) {
                            player.insert(primaryPre.item, after: currentItem)
                        }
                    }
                }
            }
        }
    }

    private let engine = AVQueueEngine()
    private var latestEngineGeneration: Int = 0
    private var isEngineItemActivated: Bool = false
    private var hasPreparedEngineItem: Bool = false
    private var isEngineItemLikelyToKeepUp: Bool = false
    private var lastEngineItemError: Error? = nil
    @Published public private(set) var nowPlayingArtwork: UIImage? = nil
    @Published public private(set) var nowPlayingBlurredBackdrop: UIImage? = nil
    private var hasActivatedAudioSession: Bool = false

    public func setVolume(_ volume: Float) {
        engine.setVolume(volume)
    }

    private let lastPlayedTrackKey = "port_music_last_played_track"
    private let lastPlayedTimeKey = "port_music_last_played_time"
    private let lastPlayedDurationKey = "port_music_last_played_duration"
    private let lastPlayedQueueKey = "port_music_last_played_queue"

    private init() {
        engine.owner = self
        setupAudioSession()
        setupRemoteCommandCenter()
        loadPersistedRecentTracks()
        loadPersistedPlayerState()
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // Buffer locally on backgrounding when Data Saver is active; flush on track change or Wi-Fi reconnect.
                self?.checkpointActiveListenSession(syncIfOnline: !SessionManager.shared.isDataSaverActive)
            }
        }
    }

    private func localPlaybackFileURL(for trackId: String) -> URL? {
        DeviceAudioManager.shared.localAudioFileURL(for: trackId)
            ?? OfflineDownloadManager.shared.localAudioFileURL(for: trackId)
    }

    private func localPlaybackCoverURL(for trackId: String) -> URL? {
        DeviceAudioManager.shared.localCoverFileURL(for: trackId)
            ?? OfflineDownloadManager.shared.localCoverFileURL(for: trackId)
    }

    // MARK: - Last Played State Persistence & Restoration
    public func loadPersistedPlayerState() {
        if self.currentTrack != nil { return }
        if let data = UserDefaults.standard.data(forKey: lastPlayedTrackKey),
           let track = try? JSONDecoder().decode(Track.self, from: data) {
            self.currentTrack = track
            let savedTime = UserDefaults.standard.double(forKey: lastPlayedTimeKey)
            let savedDur = UserDefaults.standard.double(forKey: lastPlayedDurationKey)
            let parsed = parseDurationSeconds(from: track)
            self.currentTime = max(0, savedTime)
            if parsed > 0 && savedDur > 0 && abs(savedDur - parsed * 2.0) < 25.0 {
                self.duration = parsed
            } else if parsed > 0 {
                self.duration = parsed
            } else {
                self.duration = savedDur > 0 ? savedDur : 0.0
            }

            if let qData = UserDefaults.standard.data(forKey: lastPlayedQueueKey),
               let q = try? JSONDecoder().decode([Track].self, from: qData), !q.isEmpty {
                self.queue = q
                if let idx = q.firstIndex(where: { $0.id == track.id }) {
                    self.queueIndex = idx
                } else {
                    self.queueIndex = 0
                }
            } else {
                self.queue = [track]
                self.queueIndex = 0
            }
            self.isPlayingOffline = localPlaybackFileURL(for: track.id) != nil
            loadArtwork(from: track.coverUrl)
        }
    }

    private static func inferSourceContext(queueId: String?, track: Track) -> String {
        if track.isLive || track.id.hasPrefix("radio_") { return "radio" }
        guard let qId = queueId, !qId.isEmpty else { return "direct" }
        if qId == "top-picks" || qId == "home-top-picks" { return "home_top_picks" }
        if qId.hasPrefix("home-") { return qId.replacingOccurrences(of: "-", with: "_") }
        if qId.hasPrefix("search") { return "search" }
        if qId.hasPrefix("artist") { return "artist_page" }
        if qId.hasPrefix("album") { return "album" }
        if qId.hasPrefix("playlist") { return "playlist" }
        if qId.hasPrefix("library") { return "library" }
        return "queue"
    }

    private func trackMatchesBlockedArtists(_ track: Track) -> Bool {
        guard !sessionBlockedArtists.isEmpty else { return false }
        return track.resolvedArtists.contains {
            sessionBlockedArtists.contains($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
    }

    private func promoteTrackToRecentHistory(_ track: Track) {
        guard !track.isLive, !track.isDeviceLocal else { return }
        if let existingIdx = self.recentTracks.firstIndex(where: { $0.id == track.id }) {
            self.recentTracks.remove(at: existingIdx)
        }
        self.recentTracks.insert(track, at: 0)
        if self.recentTracks.count > 50 {
            self.recentTracks.removeLast()
        }
        persistRecentTracks()
    }

    private func buildEventPayload(from sess: ActiveListenSession, isComplete: Bool) -> ListeningEventPayload {
        let track = sess.track
        let effectiveDur = self.duration > 1.0 ? self.duration : parseDurationSeconds(from: track)
        let threshold = effectiveDur > 5.0 ? min(effectiveDur * 0.8, 240.0) : 240.0
        let outcome: String
        if track.isLive {
            outcome = "live"
        } else if isComplete || (effectiveDur > 5.0 && sess.activeListenedSec >= threshold) {
            outcome = "complete"
        } else if sess.activeListenedSec >= 30.0 {
            outcome = "partial"
        } else if sess.activeListenedSec >= 10.0 {
            outcome = "skip_mid"
        } else {
            outcome = "skip_early"
        }
        let appVer = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return ListeningEventPayload(
            clientEventId: sess.clientEventId,
            deviceId: MusicService.shared.currentDeviceId,
            deviceName: UIDevice.current.name,
            mediaType: track.isLive ? "radio" : (track.mediaType ?? "track"),
            isLive: track.isLive,
            trackId: track.id,
            title: track.title,
            artist: track.artist,
            artists: track.resolvedArtists,
            album: track.album,
            cover: track.coverUrl,
            genre: track.genre,
            releaseYear: track.releaseYear,
            source: sess.sourceContext,
            startedAt: sess.startedAtMs,
            endedAt: Int64(Date().timeIntervalSince1970 * 1000),
            tzOffsetMin: TimeZone.current.secondsFromGMT() / 60,
            trackDurationSec: effectiveDur > 0 ? effectiveDur : nil,
            listenedSec: (sess.activeListenedSec * 10.0).rounded() / 10.0,
            outcome: outcome,
            clientVersion: "ios-\(appVer)"
        )
    }

    private func enqueueSessionEvent(_ sess: ActiveListenSession, isComplete: Bool, syncIfOnline: Bool) {
        guard !sess.track.isDeviceLocal, sess.activeListenedSec >= 2.0 else { return }
        let payload = buildEventPayload(from: sess, isComplete: isComplete)
        let uid = SessionManager.shared.currentUser?.id
        MusicService.shared.enqueueListeningEvent(payload, userId: uid)

        if syncIfOnline,
           SessionManager.shared.allowsOnlineRequests,
           let effUrl = self.currentServerURL ?? SessionManager.shared.serverURL,
           !effUrl.isEmpty,
           let tok = SessionManager.shared.currentToken {
            Task {
                await MusicService.shared.flushPendingListeningEvents(serverURL: effUrl, token: tok, userId: uid)
            }
        }
    }

    private func checkpointActiveListenSession(syncIfOnline: Bool) {
        guard var sess = activeListenSession else { return }
        guard sess.activeListenedSec >= 30.0,
              sess.activeListenedSec > sess.lastCheckpointSentSec + 1.0 else { return }
        sess.lastCheckpointSentSec = sess.activeListenedSec
        activeListenSession = sess
        enqueueSessionEvent(sess, isComplete: false, syncIfOnline: syncIfOnline)
    }

    private func finalizeActiveListenSession(isComplete: Bool, syncIfOnline: Bool) {
        guard let sess = activeListenSession else { return }
        activeListenSession = nil

        if !sess.track.isLive && (sess.activeListenedSec >= 30.0 || isComplete) {
            if !sess.hasPromotedToRecent {
                promoteTrackToRecentHistory(sess.track)
            }
            lastQualifiedSeedTrack = sess.track
            sessionEarlySkippedIds.remove(sess.track.id)
        }
        if sess.activeListenedSec >= 2.0 {
            enqueueSessionEvent(sess, isComplete: isComplete, syncIfOnline: syncIfOnline)
        }
    }

    private func commitActiveListenSegment(syncIfOnline: Bool = false) {
        finalizeActiveListenSession(isComplete: false, syncIfOnline: syncIfOnline)
    }

    public func clearResumeAndPlayerForLogout() {
        finalizeActiveListenSession(isComplete: false, syncIfOnline: false)
        persistStateWorkItem?.cancel()
        persistStateWorkItem = nil
        persistRecentWorkItem?.cancel()
        persistRecentWorkItem = nil
        let gen = engine.bumpGeneration()
        latestEngineGeneration = gen
        isEngineItemActivated = false
        hasPreparedEngineItem = false
        isEngineItemLikelyToKeepUp = false
        lastEngineItemError = nil
        engine.stopAndClear(resetPlayer: true, keepOfflinePreloads: false, generation: gen)

        currentTrack = nil
        isPlaying = false
        isBuffering = false
        isPlayingOffline = false
        duration = 0.0
        currentTime = 0.0
        currentServerURL = nil
        queue.removeAll()
        queueIndex = 0
        recentTracks.removeAll()
        pastTracks.removeAll()
        activeQueueId = nil
        activeSourceContext = "direct"
        sessionEarlySkippedIds.removeAll()
        lastQualifiedSeedTrack = nil
        consecutiveEarlySkips = 0
        recentEarlySkipArtists.removeAll()
        sessionBlockedArtists.removeAll()
        skipTimerWorkItem?.cancel()
        skipTimerWorkItem = nil
        deferredEnginePlayWorkItem?.cancel()
        deferredEnginePlayWorkItem = nil
        deferredArtworkTask?.cancel()
        deferredArtworkTask = nil
        prebufferDebounceWorkItem?.cancel()
        prebufferDebounceWorkItem = nil
        bufferingGraceWorkItem?.cancel()
        bufferingGraceWorkItem = nil
        if nowPlayingArtwork != nil {
            nowPlayingArtwork = nil
        }
        if nowPlayingBlurredBackdrop != nil {
            nowPlayingBlurredBackdrop = nil
        }
        playbackReportTask?.cancel()
        playbackReportTask = nil
        updateNowPlayingInfo()

        let trackKey = lastPlayedTrackKey
        let timeKey = lastPlayedTimeKey
        let durationKey = lastPlayedDurationKey
        let queueKey = lastPlayedQueueKey
        let recentKey = recentTracksStorageKey

        let ud = UserDefaults.standard
        ud.removeObject(forKey: trackKey)
        ud.removeObject(forKey: timeKey)
        ud.removeObject(forKey: durationKey)
        ud.removeObject(forKey: queueKey)
        ud.removeObject(forKey: recentKey)

        // Auch laufende Bloecke auf persistenceQueue sauber ueberholen
        persistenceQueue.async {
            let defaults = UserDefaults.standard
            defaults.removeObject(forKey: trackKey)
            defaults.removeObject(forKey: timeKey)
            defaults.removeObject(forKey: durationKey)
            defaults.removeObject(forKey: queueKey)
            defaults.removeObject(forKey: recentKey)
        }
    }

    public func persistPlayerState() {
        guard let track = currentTrack else { return }
        let savedTime = self.currentTime
        let savedDuration = self.duration
        let queueSnapshot = self.queue
        let trackKey = lastPlayedTrackKey
        let timeKey = lastPlayedTimeKey
        let durationKey = lastPlayedDurationKey
        let queueKey = lastPlayedQueueKey

        persistStateWorkItem?.cancel()
        let work = DispatchWorkItem {
            if let data = try? JSONEncoder().encode(track) {
                UserDefaults.standard.set(data, forKey: trackKey)
            }
            UserDefaults.standard.set(savedTime, forKey: timeKey)
            UserDefaults.standard.set(savedDuration, forKey: durationKey)
            if let qData = try? JSONEncoder().encode(queueSnapshot) {
                UserDefaults.standard.set(qData, forKey: queueKey)
            }
        }
        persistStateWorkItem = work
        persistenceQueue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    public func syncLastPlayedFromServerIfNeeded(serverURL: String, token: String?) async {
        if self.currentTrack != nil { return }
        let statsTracks = await MusicService.shared.fetchStats(serverURL: serverURL, token: token)
        if let first = statsTracks.first, self.currentTrack == nil {
            await MainActor.run {
                self.currentTrack = first
                self.duration = self.parseDurationSeconds(from: first)
                self.currentTime = 0
                self.queue = statsTracks
                self.persistPlayerState()
            }
        }
    }

    // MARK: - Local Recent Tracks Persistence
    private func loadPersistedRecentTracks() {
        guard let data = UserDefaults.standard.data(forKey: recentTracksStorageKey),
              let list = try? JSONDecoder().decode([Track].self, from: data) else {
            return
        }
        self.recentTracks = list
    }

    private func persistRecentTracks() {
        let snapshot = self.recentTracks
        let storageKey = recentTracksStorageKey
        persistRecentWorkItem?.cancel()
        let work = DispatchWorkItem {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            UserDefaults.standard.set(data, forKey: storageKey)
        }
        persistRecentWorkItem = work
        persistenceQueue.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    // MARK: - Audio Session Configuration
    private func setupAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
        } catch {
            print("AudioPlayerManager: Audio session configuration error: \(error)")
        }
    }

    private func ensureAudioSessionActive(force: Bool = false) {
        guard force || !hasActivatedAudioSession else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            hasActivatedAudioSession = true
        } catch {
            print("AudioPlayerManager: Audio session activation error: \(error)")
        }
    }

    // MARK: - Duration String Parser Helper
    public func parseDurationSeconds(from track: Track) -> Double {
        let clean = track.duration.trimmingCharacters(in: .whitespacesAndNewlines)
        var parsedSec = 0.0
        let parts = clean.split(separator: ":").compactMap { Double($0) }
        if parts.count == 2 {
            parsedSec = parts[0] * 60.0 + parts[1]
        } else if parts.count == 3 {
            parsedSec = parts[0] * 3600.0 + parts[1] * 60.0 + parts[2]
        } else if let direct = Double(clean), direct > 0 {
            parsedSec = direct
        }

        let rawSec = track.durationSeconds
        // If rawSec was corrupted by previous doubling bug to ~2x of parsed string, prefer parsedSec
        if parsedSec > 0 && rawSec > 0 && abs(rawSec - parsedSec * 2.0) < 25.0 {
            return parsedSec
        }
        if rawSec > 0 {
            return rawSec
        }
        if parsedSec > 0 {
            return parsedSec
        }
        return 0.0
    }

    // MARK: - Duration Resolution Helper (Authoritative Metadata + CoreMedia AAC SBR Fix)
    public func resolveAuthoritativeDuration(knownTrack: Track?, audioDuration: Double) -> Double {
        let known = knownTrack != nil ? parseDurationSeconds(from: knownTrack!) : 0.0
        let validAudioDur = (!audioDuration.isNaN && audioDuration > 1.0) ? audioDuration : 0.0

        // WebKit CoreMedia AAC SBR doubling bug detection (matches frontend/src/context/player/utils.ts)
        let isDoubled = validAudioDur > 0 && known > 0 &&
            (abs(validAudioDur - known * 2.0) < 25.0 ||
             (validAudioDur > known * 1.7 && validAudioDur < known * 2.3))

        if isDoubled {
            return known > 0 ? known : round(validAudioDur / 2.0)
        } else if known > 10.0 {
            // Reale Metadaten-Dauer von Apple/Deezer ist stets die verbindliche Songdauer
            return known
        } else if validAudioDur > 0 {
            return validAudioDur
        }
        return known > 0 ? known : 0.0
    }

    // MARK: - Playback Control API
    private func resolveOfflineCandidate(
        requested: Track,
        contextQueue: [Track],
        allowSubstitute: Bool
    ) -> (track: Track, queue: [Track])? {
        guard SessionManager.shared.isOfflineMode else {
            return (requested, contextQueue)
        }

        let downloader = OfflineDownloadManager.shared
        if !requested.isLive && localPlaybackFileURL(for: requested.id) != nil {
            return (requested, contextQueue)
        }

        // Expliziter Nutzer-Tipp auf einen nicht lokal gespeicherten Song:
        // Niemals still einen zufälligen Offline-Track starten, sondern Banner anzeigen.
        guard allowSubstitute else {
            return nil
        }

        // Offline-Auto-Skip innerhalb einer lokal spielbaren Queue
        let candidatePool: [Track]
        if contextQueue.count > 1 {
            candidatePool = contextQueue
        } else if !self.queue.isEmpty {
            candidatePool = self.queue
        } else {
            candidatePool = downloader.allDownloadedTracks()
        }

        if let startIdx = candidatePool.firstIndex(where: { $0.id == requested.id }) {
            let after = candidatePool.indices.dropFirst(startIdx + 1).first {
                localPlaybackFileURL(for: candidatePool[$0].id) != nil
            }
            let wrapped = after ?? candidatePool.indices.first {
                localPlaybackFileURL(for: candidatePool[$0].id) != nil
            }
            if let matchIdx = wrapped {
                return (candidatePool[matchIdx], candidatePool)
            }
        } else if let firstInPool = candidatePool.first(where: {
            localPlaybackFileURL(for: $0.id) != nil
        }) {
            return (firstInPool, candidatePool)
        }

        let allOffline = downloader.allDownloadedTracks()
        if let fallback = allOffline.first {
            return (fallback, allOffline)
        }
        return nil
    }

    // MARK: - Hard Offline Cut (Sofortiger Abbruch laufender Online-Streams)
    public func enforceHardOfflineCutIfNeeded() {
        guard !SessionManager.shared.allowsOnlineRequests else { return }
        skipTimerWorkItem?.cancel()
        skipTimerWorkItem = nil
        deferredEnginePlayWorkItem?.cancel()
        deferredEnginePlayWorkItem = nil
        deferredArtworkTask?.cancel()
        deferredArtworkTask = nil
        prebufferDebounceWorkItem?.cancel()
        prebufferDebounceWorkItem = nil
        bufferingGraceWorkItem?.cancel()
        bufferingGraceWorkItem = nil
        autoplayGeneration &+= 1
        isExtendingAutoplay = false
        engine.clearPreloadedItems(keepOfflineOnly: true)

        if let current = currentTrack,
           !current.isLive,
           localPlaybackFileURL(for: current.id) != nil {
            self.isPlayingOffline = true
            return
        }

        let gen = engine.bumpGeneration()
        latestEngineGeneration = gen
        isEngineItemActivated = false
        hasPreparedEngineItem = false
        isEngineItemLikelyToKeepUp = false
        lastEngineItemError = nil
        engine.stopAndClear(resetPlayer: false, keepOfflinePreloads: true, generation: gen)
        self.isPlaying = false
        self.isBuffering = false
        self.isPlayingOffline = false
        updateNowPlayingInfo()
    }

    // MARK: - Jam Integration Bridge
    public func pauseAndPrepareForJam() {
        skipTimerWorkItem?.cancel()
        skipTimerWorkItem = nil
        deferredEnginePlayWorkItem?.cancel()
        deferredEnginePlayWorkItem = nil
        deferredArtworkTask?.cancel()
        deferredArtworkTask = nil
        prebufferDebounceWorkItem?.cancel()
        prebufferDebounceWorkItem = nil
        bufferingGraceWorkItem?.cancel()
        bufferingGraceWorkItem = nil
        let gen = engine.bumpGeneration()
        latestEngineGeneration = gen
        isEngineItemActivated = false
        hasPreparedEngineItem = false
        isEngineItemLikelyToKeepUp = false
        lastEngineItemError = nil
        engine.stopAndClear(resetPlayer: false, keepOfflinePreloads: false, generation: gen)
        self.isPlaying = false
        self.isBuffering = false
        self.isPlayingOffline = false
    }

    public func applyJamExternalPlaybackState(
        track: Track?,
        isPlaying: Bool,
        currentTime: Double,
        duration: Double,
        queue: [Track],
        shouldUpdateNowPlaying: Bool = false
    ) {
        let trackChanged = (self.currentTrack?.id != track?.id)
        let playingChanged = (self.isPlaying != isPlaying)
        let durChanged = (duration > 0 && abs(self.duration - duration) > 1.0)

        if let tr = track {
            self.currentTrack = tr
        }
        if !queue.isEmpty {
            self.queue = queue
            if let cur = track, let idx = queue.firstIndex(where: { $0.id == cur.id }) {
                self.queueIndex = idx
            }
        }
        if playingChanged {
            self.isPlaying = isPlaying
        }
        self.isBuffering = false
        self.isPlayingOffline = false
        self.currentTime = max(0.0, currentTime)
        if duration > 0 {
            self.duration = duration
        }

        if trackChanged, let tr = track {
            loadArtwork(from: tr.coverUrl)
        } else if shouldUpdateNowPlaying || playingChanged || durChanged {
            // Niemals auf periodischen Time-Observer-Ticks MPNowPlayingInfoCenter XPC auslösen!
            updateNowPlayingInfo()
        }
    }

    public func applyJamExited() {
        self.isPlaying = false
        self.isBuffering = false
        updateNowPlayingInfo()
    }

    public func play(
        track: Track,
        from contextQueue: [Track] = [],
        serverURL: String? = nil,
        startAt: Double? = nil,
        sourceContext: String? = nil,
        queueId: String? = nil
    ) {
        startPlayback(
            track: track,
            from: contextQueue,
            serverURL: serverURL,
            startAt: startAt,
            qualityOverride: nil,
            isQualityRetry: false,
            sourceContext: sourceContext,
            queueId: queueId,
            preferredQueueIndex: nil
        )
    }

    public func playQueueItem(at index: Int, serverURL: String? = nil) {
        guard queue.indices.contains(index) else { return }
        let target = queue[index]
        startPlayback(
            track: target,
            from: queue,
            serverURL: serverURL ?? currentServerURL,
            startAt: nil,
            qualityOverride: nil,
            isQualityRetry: false,
            sourceContext: activeSourceContext,
            queueId: activeQueueId,
            preferredQueueIndex: index
        )
    }

    private func setQueueIfChanged(_ newQueue: [Track]) {
        if queue.count != newQueue.count || !zip(queue, newQueue).allSatisfy({ $0.id == $1.id }) {
            queue = newQueue
        }
    }

    private func setQueueIndexIfChanged(_ nextIndex: Int) {
        if queueIndex != nextIndex {
            queueIndex = nextIndex
        }
    }

    private func dispatchEnginePlayback(
        track: Track,
        playbackURL: URL,
        isOfflinePlayback: Bool,
        resolvedQualityKey: String,
        generation: Int
    ) {
        guard self.latestEngineGeneration == generation, self.isPlaying else { return }
        self.hasPreparedEngineItem = true
        self.deferredEnginePlayWorkItem = nil
        engine.play(
            trackId: track.id,
            isLive: track.isLive,
            playbackURL: playbackURL,
            isOffline: isOfflinePlayback,
            resolvedQualityKey: resolvedQualityKey,
            allowsCellular: PortNetworkFirewall.shared.allowsCellularTraffic,
            generation: generation
        )
    }

    private func startPlayback(
        track: Track,
        from contextQueue: [Track],
        serverURL: String?,
        startAt: Double?,
        qualityOverride: String?,
        isQualityRetry: Bool,
        sourceContext: String? = nil,
        queueId: String? = nil,
        preferredQueueIndex: Int? = nil,
        allowOfflineSubstitute: Bool = false
    ) {
        let startNs = DispatchTime.now().uptimeNanoseconds
        let nowMonotonic = Double(startNs) / 1_000_000_000.0
        let elapsedSinceLastStart = nowMonotonic - lastStartPlaybackTime
        let isRapidSkipBurst = (lastStartPlaybackTime > 0 && elapsedSinceLastStart < 0.30)
        lastStartPlaybackTime = nowMonotonic
        if isRapidSkipBurst {
            consecutiveRapidSkipCount += 1
        } else {
            consecutiveRapidSkipCount = 0
        }
        let burstCountSnapshot = consecutiveRapidSkipCount

        ensureAudioSessionActive()
        if let sUrl = serverURL, !sUrl.isEmpty {
            self.currentServerURL = sUrl
        }
        if JamManager.shared.isInJam {
            if track.isLive || track.isDeviceLocal {
                JamManager.shared.leaveJam()
            } else {
                JamManager.shared.playTrackInJam(track, queue: contextQueue, startAt: startAt ?? 0.0)
                return
            }
        }
        skipTimerWorkItem?.cancel()
        skipTimerWorkItem = nil
        deferredEnginePlayWorkItem?.cancel()
        deferredEnginePlayWorkItem = nil
        deferredArtworkTask?.cancel()
        deferredArtworkTask = nil
        prebufferDebounceWorkItem?.cancel()
        prebufferDebounceWorkItem = nil
        handledEndForCurrentItem = false
        autoplayGeneration &+= 1
        isExtendingAutoplay = false
        if !isQualityRetry {
            self.activeQualityOverride = nil
            self.didAttemptQualityFallbackForCurrentTrack = false
            if !self.isAdvancingAfterFailure {
                self.consecutiveFailureSkips = 0
            }
        } else {
            self.activeQualityOverride = qualityOverride
            self.didAttemptQualityFallbackForCurrentTrack = true
        }

        let effectiveServerURL = (serverURL != nil && !serverURL!.isEmpty) ? serverURL! : (self.currentServerURL ?? SessionManager.shared.serverURL ?? "")
        let token = SessionManager.shared.currentToken

        guard let resolvedOffline = resolveOfflineCandidate(
            requested: track,
            contextQueue: contextQueue,
            allowSubstitute: allowOfflineSubstitute
        ) else {
            if self.isBuffering { self.isBuffering = false }
            if self.currentTrack == nil {
                if self.isPlayingOffline { self.isPlayingOffline = false }
                if self.isPlaying { self.isPlaying = false }
            }
            SessionManager.shared.notifyUnreachableOnlineTrackTap(track)
            return
        }
        let track = resolvedOffline.track
        let contextQueue = resolvedOffline.queue

        if !isQualityRetry {
            finalizeActiveListenSession(isComplete: false, syncIfOnline: true)
            let resolvedQueueId = queueId ?? (contextQueue.isEmpty ? self.activeQueueId : nil)
            self.activeQueueId = resolvedQueueId
            self.activeSourceContext = sourceContext ?? Self.inferSourceContext(queueId: resolvedQueueId, track: track)
            if !isAdvancingViaNextSkip && !isNavigatingBackward {
                sessionEarlySkippedIds.remove(track.id)
                consecutiveEarlySkips = 0
                recentEarlySkipArtists.removeAll()
            }
            // Track-Historie fuer Rueckwaerts-Springen fuehren (nur bei Vorwaerts-Wiedergabe)
            if !isNavigatingBackward, let current = self.currentTrack, current.id != track.id {
                if !self.pastTracks.contains(where: { $0.id == current.id }) {
                    self.pastTracks.append(current)
                    if self.pastTracks.count > 50 {
                        self.pastTracks.removeFirst()
                    }
                }
            }

            // Queue aktualisieren (ohne redundante @Published-Events bei unveraenderter Queue)
            if contextQueue.count > 1 {
                setQueueIfChanged(contextQueue)
                if let pref = preferredQueueIndex,
                   self.queue.indices.contains(pref),
                   self.queue[pref].id == track.id {
                    setQueueIndexIfChanged(pref)
                } else if let idx = self.queue.firstIndex(where: { $0.id == track.id }) {
                    setQueueIndexIfChanged(idx)
                } else {
                    var updatedQueue = self.queue
                    updatedQueue.insert(track, at: 0)
                    setQueueIfChanged(updatedQueue)
                    setQueueIndexIfChanged(0)
                }
            } else if contextQueue.count == 1 {
                // Einzeltitel sauber starten, ohne veraltete Rest-Queue mitzuschleppen
                setQueueIfChanged([track])
                setQueueIndexIfChanged(0)
            } else {
                if let pref = preferredQueueIndex,
                   self.queue.indices.contains(pref),
                   self.queue[pref].id == track.id {
                    setQueueIndexIfChanged(pref)
                } else if let idx = self.queue.firstIndex(where: { $0.id == track.id }) {
                    setQueueIndexIfChanged(idx)
                } else {
                    setQueueIfChanged([track])
                    setQueueIndexIfChanged(0)
                }
            }
            if !self.queue.isEmpty {
                let clampedIdx = max(0, min(self.queueIndex, self.queue.count - 1))
                setQueueIndexIfChanged(clampedIdx)
            }
        }

        let direction = isNavigatingBackward ? -1 : (isAdvancingViaNextSkip ? 1 : 0)
        self.lastTransitionDirection = direction
        self.currentTrack = track
        let initialSeek = (startAt ?? 0.0) > 1.0 && !track.isLive ? startAt : nil
        self.pendingSeekTime = initialSeek
        self.currentTime = initialSeek ?? 0.0
        let nextDur = track.isLive ? 0.0 : parseDurationSeconds(from: track)
        if self.duration != nextDur {
            self.duration = nextDur
        }

        // Background-Metadaten-Anreicherung falls Dauer unbekannt (0s) und online (niemals fuer Live-Radio oder Handy-Musik)
        if !track.isLive && !track.isDeviceLocal && self.duration <= 0 && SessionManager.shared.allowsOnlineRequests {
            let searchQ = "\(track.title) \(track.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
            if !searchQ.isEmpty {
                let trackId = track.id
                Task {
                    if let searchRes = await MusicService.shared.fetchDiscoverySearch(query: searchQ, serverURL: effectiveServerURL, token: token) {
                        if let matched = searchRes.tracks?.first, let dSecs = matched.durationSeconds, dSecs > 0 {
                            await MainActor.run {
                                if self.currentTrack?.id == trackId {
                                    let cleanDur = Double(dSecs)
                                    if self.duration <= 0 || (self.duration > cleanDur * 1.7 && self.duration < cleanDur * 2.3) {
                                        if self.duration != cleanDur {
                                            self.duration = cleanDur
                                        }
                                        self.updateNowPlayingInfo()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Neue aktive Session anlegen (erst ab >= 30s wird Track zu Zuletzt gehoert promoviert — keine 0s-Leichen; niemals fuer Handy-Musik)
        if !isQualityRetry {
            if track.isDeviceLocal {
                self.activeListenSession = nil
            } else {
                self.activeListenSession = ActiveListenSession(
                    clientEventId: UUID().uuidString,
                    track: track,
                    sourceContext: self.activeSourceContext,
                    startedAtMs: Int64(Date().timeIntervalSince1970 * 1000),
                    activeListenedSec: 0.0,
                    lastObservedPlayerSec: initialSeek ?? 0.0,
                    lastCheckpointSentSec: 0.0,
                    hasPromotedToRecent: false
                )
            }
        }

        // Background Playback Reporting to server (debounced bei schnellem Skippen; niemals fuer Handy-Musik)
        playbackReportTask?.cancel()
        if !track.isDeviceLocal && SessionManager.shared.allowsOnlineRequests {
            playbackReportTask = Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                await MusicService.shared.reportPlayback(track: track, serverURL: effectiveServerURL, token: token)
            }
        }

        // Hybrid-Wiedergabe: Bevorzuge lokale Handy-/Offline-Datei, falls vorhanden (0 ms Latenz, kein Traffic)
        let localFileURL = localPlaybackFileURL(for: track.id)
        let isOfflinePlayback = (localFileURL != nil)
        let resolvedQualityKey = qualityOverride ?? PortNetworkFirewall.shared.effectiveAudioQuality

        let playbackURL: URL
        if let localURL = localFileURL {
            playbackURL = localURL
            if !self.isPlayingOffline { self.isPlayingOffline = true }
        } else if !SessionManager.shared.allowsOnlineRequests {
            if self.isPlayingOffline { self.isPlayingOffline = false }
            if self.isBuffering { self.isBuffering = false }
            if self.isPlaying { self.isPlaying = false }
            return
        } else if let streamURL = MusicService.shared.streamURL(for: track, serverURL: effectiveServerURL, qualityOverride: qualityOverride) {
            playbackURL = streamURL
            if self.isPlayingOffline { self.isPlayingOffline = false }
        } else {
            if self.isPlayingOffline { self.isPlayingOffline = false }
            if self.isBuffering { self.isBuffering = false }
            return
        }

        let gen = engine.bumpGeneration()
        self.latestEngineGeneration = gen
        self.isEngineItemActivated = false
        self.hasPreparedEngineItem = !isRapidSkipBurst
        self.isEngineItemLikelyToKeepUp = isOfflinePlayback
        self.lastEngineItemError = nil
        skipTimerWorkItem?.cancel()
        skipTimerWorkItem = nil

        if isOfflinePlayback {
            bufferingGraceWorkItem?.cancel()
            bufferingGraceWorkItem = nil
            if self.isBuffering { self.isBuffering = false }
        } else {
            scheduleBufferingIndicatorIfNeeded(forGeneration: gen)
        }

        if !self.isPlaying {
            self.isPlaying = true
        }
        if var sess = self.activeListenSession, sess.track.id == track.id {
            sess.lastObservedPlayerSec = self.currentTime
            self.activeListenSession = sess
        }

        loadArtwork(from: track.coverUrl, deferNetworkAndDisk: isRapidSkipBurst, targetGeneration: gen)
        updateNowPlayingInfo()

        if isRapidSkipBurst {
            let work = DispatchWorkItem { [weak self] in
                self?.dispatchEnginePlayback(
                    track: track,
                    playbackURL: playbackURL,
                    isOfflinePlayback: isOfflinePlayback,
                    resolvedQualityKey: resolvedQualityKey,
                    generation: gen
                )
            }
            self.deferredEnginePlayWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        } else {
            dispatchEnginePlayback(
                track: track,
                playbackURL: playbackURL,
                isOfflinePlayback: isOfflinePlayback,
                resolvedQualityKey: resolvedQualityKey,
                generation: gen
            )
        }

        // Prebuffer/Prefetch leicht verzoegert starten, damit schnelles Doppel-Skippen
        // weder AVURLAssets noch Server-Requests unnoetig stapelt.
        // Offline sofort vorladen; Online erst nach aktivem/stabilem Start (.readyToPlay / .playing / likelyToKeepUp),
        // damit Next-Track-Probes nicht mit dem Initial-Stream konkurrieren.
        if isOfflinePlayback {
            scheduleDeferredPrebufferAndPrefetch(serverURL: effectiveServerURL, delay: 0.25)
        }

        let mainSyncMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
        let trackTitle = track.title
        let trackArtist = track.artist
        let qualityDesc = qualityOverride ?? "default"
        let isLiveTrack = track.isLive
        DispatchQueue.main.async {
            let commitMs = Double(DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000.0
            DebugLogStore.shared.log(
                tag: isLiveTrack ? "play:live" : "skip:timing",
                category: .stream,
                message: "\(trackTitle) (\(trackArtist)) offline=\(isOfflinePlayback) quality=\(qualityDesc) main=\(String(format: "%.1f", mainSyncMs))ms commit=\(String(format: "%.1f", commitMs))ms coalesced=\(isRapidSkipBurst) burst=\(burstCountSnapshot)"
            )
        }
    }

    private var isExternalNextSongRecommendationsEnabled: Bool {
        if UserDefaults.standard.object(forKey: "external_next_song_recommendations") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "external_next_song_recommendations")
    }

    /// Lädt für einen gestarteten Song im Hintergrund frische, thematisch
    /// passende Online-Empfehlungen und fügt sie direkt nach dem aktuellen Track ein,
    /// statt auf eine statische Favoriten-Reihenfolge zurückzufallen.
    public func seedRecommendationsAfterCurrentTrack(_ seedTrack: Track, serverURL: String? = nil) {
        let effectiveURL = serverURL ?? currentServerURL ?? SessionManager.shared.serverURL ?? ""
        guard !effectiveURL.isEmpty,
              !seedTrack.isLive,
              !seedTrack.isDeviceLocal,
              isExternalNextSongRecommendationsEnabled,
              SessionManager.shared.allowsOnlineRequests else {
            return
        }

        // Geordnete Sammlungen (Album, Artist, Playlist) mit verbliebenen Folgetiteln nicht durch 15 Fremd-Empfehlungen unterbrechen
        if let qId = activeQueueId,
           (qId.hasPrefix("album:") || qId.hasPrefix("artist:") || qId.hasPrefix("playlist:")),
           self.queueIndex + 1 < self.queue.count {
            return
        }

        // Seed-Schutz: niemals von einem < 30s geskippten Track seeden
        let effectiveSeed: Track
        if sessionEarlySkippedIds.contains(seedTrack.id) || trackMatchesBlockedArtists(seedTrack) {
            guard let qualified = lastQualifiedSeedTrack,
                  !sessionEarlySkippedIds.contains(qualified.id),
                  !trackMatchesBlockedArtists(qualified) else {
                return
            }
            effectiveSeed = qualified
        } else {
            effectiveSeed = seedTrack
        }

        let targetCurrentId = self.currentTrack?.id
        let seedId = effectiveSeed.id
        let seedArtist = effectiveSeed.artist
        let seedTitle = effectiveSeed.title
        let token = SessionManager.shared.currentToken
        let excludeIds = Array(Set(self.queue.prefix(20).map(\.id) + Array(sessionEarlySkippedIds)))

        Task { @MainActor in
            let recs = await MusicService.shared.fetchRecommendations(
                trackId: seedId,
                artist: seedArtist,
                title: seedTitle,
                extraArtists: [],
                extraTitles: [],
                excludeIds: excludeIds,
                serverURL: effectiveURL,
                token: token
            )
            guard self.currentTrack?.id == targetCurrentId,
                  !SessionManager.shared.isOfflineMode,
                  !recs.isEmpty else {
                return
            }

            let existingIds = Set(self.queue.map { $0.id.lowercased() })
            let fresh = recs.filter {
                $0.id != seedId
                && !existingIds.contains($0.id.lowercased())
                && !self.sessionEarlySkippedIds.contains($0.id)
                && !self.trackMatchesBlockedArtists($0)
            }
            guard !fresh.isEmpty else { return }

            let insertPos = min(max(0, self.queueIndex + 1), self.queue.count)
            self.queue.insert(contentsOf: fresh, at: insertPos)
            self.clearPreloadedItems(keepOfflineOnly: false)
            self.scheduleDeferredPrebufferAndPrefetch(serverURL: effectiveURL, delay: 0.45)
        }
    }

    public func mergeServerHistory(_ serverList: [Track]) {
        guard !serverList.isEmpty else { return }
        var merged: [Track] = []
        var seenIds = Set<String>()

        // 1. Nicht-synchronisierte lokale Tracks (in der aktuellen Session abgespielt) ganz oben behalten
        for local in recentTracks {
            if !serverList.contains(where: { $0.id == local.id }) {
                if !seenIds.contains(local.id) {
                    seenIds.insert(local.id)
                    merged.append(local)
                }
            }
        }

        // 2. Server-Verlauf (aktuelle Aktivitäten geräteübergreifend, neueste zuerst)
        for s in serverList {
            if !seenIds.contains(s.id) {
                seenIds.insert(s.id)
                merged.append(s)
            }
        }

        // 3. Verbleibende lokale Tracks beibehalten
        for local in recentTracks {
            if !seenIds.contains(local.id) {
                seenIds.insert(local.id)
                merged.append(local)
            }
        }

        if merged.count > 50 {
            merged = Array(merged.prefix(50))
        }
        self.recentTracks = merged
        persistRecentTracks()
    }

    public func refreshTrackMetadata(_ updated: Track) {
        if currentTrack?.id == updated.id {
            currentTrack = updated
            updateNowPlayingInfo()
            persistPlayerState()
        }
        for idx in queue.indices where queue[idx].id == updated.id {
            queue[idx] = updated
        }
    }

    public func togglePlayPause() {
        if JamManager.shared.isInJam {
            JamManager.shared.togglePlayPause()
            return
        }
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    public func resume() {
        if JamManager.shared.isInJam {
            if !JamManager.shared.isPlaying {
                JamManager.shared.togglePlayPause()
            }
            return
        }
        guard hasPreparedEngineItem else {
            if let current = currentTrack {
                let startPos = self.currentTime
                let effUrl = self.currentServerURL ?? SessionManager.shared.serverURL ?? ""
                play(
                    track: current,
                    from: queue.isEmpty ? [current] : queue,
                    serverURL: effUrl,
                    startAt: startPos > 1.0 ? startPos : nil,
                    sourceContext: activeSourceContext,
                    queueId: activeQueueId
                )
            }
            return
        }
        ensureAudioSessionActive()
        self.isPlaying = true
        engine.resume(generation: latestEngineGeneration)
        if var sess = self.activeListenSession, sess.track.id == currentTrack?.id {
            sess.lastObservedPlayerSec = self.currentTime
            self.activeListenSession = sess
        }
        updateNowPlayingInfo()
    }

    public func pause() {
        if JamManager.shared.isInJam {
            if JamManager.shared.isPlaying {
                JamManager.shared.togglePlayPause()
            }
            return
        }
        let hadPendingDeferredPlay = (deferredEnginePlayWorkItem != nil)
        deferredEnginePlayWorkItem?.cancel()
        deferredEnginePlayWorkItem = nil
        deferredArtworkTask?.cancel()
        deferredArtworkTask = nil
        guard hasPreparedEngineItem || hadPendingDeferredPlay else { return }
        if hadPendingDeferredPlay {
            hasPreparedEngineItem = false
        }
        if self.isPlaying { self.isPlaying = false }
        if self.isBuffering { self.isBuffering = false }
        engine.pause(generation: latestEngineGeneration)
        skipTimerWorkItem?.cancel()
        skipTimerWorkItem = nil
        commitActiveListenSegment(syncIfOnline: true)
        if let track = currentTrack {
            PodcastProgressStore.shared.recordProgress(
                track: track,
                positionSeconds: currentTime,
                durationSeconds: duration,
                forcePersist: true
            )
        }
        updateNowPlayingInfo()
        persistPlayerState()
    }

    public func next(serverURL: String? = nil) {
        if JamManager.shared.isInJam {
            JamManager.shared.nextTrack()
            return
        }
        let activeURL = serverURL ?? currentServerURL ?? SessionManager.shared.serverURL ?? ""
        if queue.isEmpty {
            if let track = currentTrack {
                self.queue = [track]
                self.queueIndex = 0
                extendAutoplayQueueAndPlayNext(serverURL: activeURL)
            }
            return
        }

        if SessionManager.shared.isOfflineMode || !SessionManager.shared.allowsOnlineRequests {
            let downloader = OfflineDownloadManager.shared
            let playableIndices = queue.indices.filter { localPlaybackFileURL(for: queue[$0].id) != nil }

            if let nextIdx = playableIndices.first(where: { $0 > queueIndex }) {
                startPlayback(
                    track: queue[nextIdx],
                    from: queue,
                    serverURL: activeURL,
                    startAt: nil,
                    qualityOverride: nil,
                    isQualityRetry: false,
                    sourceContext: activeSourceContext,
                    queueId: activeQueueId,
                    preferredQueueIndex: nextIdx
                )
                return
            }

            // Weitere lokale Downloads nur im Offline-Modus anhängen, wenn Autoplay aktiv ist
            let autoplayEnabled = UserDefaults.standard.object(forKey: "playback_autoplay_enabled") as? Bool ?? true
            if autoplayEnabled && !SessionManager.shared.allowsOnlineRequests {
                let offlineList = downloader.allDownloadedTracks()
                let existingIds = Set(queue.map { $0.id })
                let extraOffline = offlineList.filter { !existingIds.contains($0.id) }
                if let firstNew = extraOffline.first {
                    let insertStart = self.queue.count
                    var updatedQueue = self.queue
                    updatedQueue.append(contentsOf: extraOffline)
                    startPlayback(
                        track: firstNew,
                        from: updatedQueue,
                        serverURL: activeURL,
                        startAt: nil,
                        qualityOverride: nil,
                        isQualityRetry: false,
                        sourceContext: activeSourceContext,
                        queueId: activeQueueId,
                        preferredQueueIndex: insertStart
                    )
                    return
                }
            }

            if isRepeat, let firstPlayable = playableIndices.first {
                startPlayback(
                    track: queue[firstPlayable],
                    from: queue,
                    serverURL: activeURL,
                    startAt: nil,
                    qualityOverride: nil,
                    isQualityRetry: false,
                    sourceContext: activeSourceContext,
                    queueId: activeQueueId,
                    preferredQueueIndex: firstPlayable
                )
                return
            }

            self.isPlaying = false
            self.isBuffering = false
            return
        }

        // Skip-Erkennung & Recovery vor dem Weiterschalten auswerten
        var triggeredSkipRecovery = false
        if !handledEndForCurrentItem && !isAdvancingAfterFailure, let cur = currentTrack, !cur.isLive {
            let activeSec = activeListenSession?.activeListenedSec ?? 0.0
            if activeSec >= 30.0 {
                lastQualifiedSeedTrack = cur
                sessionEarlySkippedIds.remove(cur.id)
                consecutiveEarlySkips = 0
                recentEarlySkipArtists.removeAll()
            } else {
                sessionEarlySkippedIds.insert(cur.id)
                if activeSec < 10.0 {
                    consecutiveEarlySkips += 1
                    recentEarlySkipArtists.append(contentsOf: cur.resolvedArtists.map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    })
                    if consecutiveEarlySkips >= 2 {
                        for a in recentEarlySkipArtists where !a.isEmpty {
                            sessionBlockedArtists.insert(a)
                        }
                        consecutiveEarlySkips = 0
                        recentEarlySkipArtists.removeAll()
                        triggeredSkipRecovery = true
                    }
                } else {
                    consecutiveEarlySkips = 0
                    recentEarlySkipArtists.removeAll()
                }
            }
        }

        if triggeredSkipRecovery && queueIndex + 1 < queue.count {
            let tail = Array(queue[(queueIndex + 1)...]).filter {
                !sessionEarlySkippedIds.contains($0.id) && !trackMatchesBlockedArtists($0)
            }
            queue.replaceSubrange((queueIndex + 1)..<queue.count, with: tail)
        }

        isAdvancingViaNextSkip = true
        defer { isAdvancingViaNextSkip = false }

        let nextIndex = queueIndex + 1

        if nextIndex < queue.count {
            let nextTrack = queue[nextIndex]
            startPlayback(
                track: nextTrack,
                from: queue,
                serverURL: activeURL,
                startAt: nil,
                qualityOverride: nil,
                isQualityRetry: false,
                sourceContext: activeSourceContext,
                queueId: activeQueueId,
                preferredQueueIndex: nextIndex
            )
            if triggeredSkipRecovery, !nextTrack.isDeviceLocal, isExternalNextSongRecommendationsEnabled, SessionManager.shared.allowsOnlineRequests {
                if let cleanSeed = lastQualifiedSeedTrack ?? (!trackMatchesBlockedArtists(nextTrack) && !sessionEarlySkippedIds.contains(nextTrack.id) ? nextTrack : nil) {
                    seedRecommendationsAfterCurrentTrack(cleanSeed, serverURL: activeURL)
                }
            }
        } else if isRepeat {
            if isShuffle && queue.count > 1 {
                let currentId = currentTrack?.id
                var reshuffled = queue.shuffled()
                if let cid = currentId, reshuffled.first?.id == cid, let swapIdx = reshuffled.indices.dropFirst().first {
                    reshuffled.swapAt(0, swapIdx)
                }
                queue = reshuffled
            }
            let firstTrack = queue[0]
            startPlayback(
                track: firstTrack,
                from: queue,
                serverURL: activeURL,
                startAt: nil,
                qualityOverride: nil,
                isQualityRetry: false,
                sourceContext: activeSourceContext,
                queueId: activeQueueId,
                preferredQueueIndex: 0
            )
        } else {
            let autoplayEnabled = UserDefaults.standard.object(forKey: "playback_autoplay_enabled") as? Bool ?? true
            if autoplayEnabled && currentTrack?.isDeviceLocal != true {
                extendAutoplayQueueAndPlayNext(serverURL: activeURL)
            } else {
                finalizeActiveListenSession(isComplete: false, syncIfOnline: true)
                self.isPlaying = false
                self.isBuffering = false
            }
        }
    }

    private func extendAutoplayQueueAndPlayNext(serverURL: String) {
        guard !isExtendingAutoplay, currentTrack?.isDeviceLocal != true else { return }
        isExtendingAutoplay = true
        self.isBuffering = true
        let gen = self.autoplayGeneration
        let seedTrackId = self.currentTrack?.id
        let rawSeedTrack = self.currentTrack
        let cleanSeedTrack: Track?
        if let cur = rawSeedTrack, !sessionEarlySkippedIds.contains(cur.id), !trackMatchesBlockedArtists(cur) {
            cleanSeedTrack = cur
        } else if let qualified = lastQualifiedSeedTrack, !sessionEarlySkippedIds.contains(qualified.id), !trackMatchesBlockedArtists(qualified) {
            cleanSeedTrack = qualified
        } else {
            cleanSeedTrack = nil
        }
        let snapshotQueue = self.queue

        Task { @MainActor in
            defer {
                if self.autoplayGeneration == gen {
                    self.isExtendingAutoplay = false
                }
            }

            if SessionManager.shared.isOfflineMode || !SessionManager.shared.allowsOnlineRequests {
                if SessionManager.shared.allowsOnlineRequests && SessionManager.shared.isPathSatisfied {
                    SessionManager.shared.reportSuspectedConnectionFailure()
                    self.isPlaying = false
                    self.isBuffering = false
                    return
                }
                let offlineList = OfflineDownloadManager.shared.allDownloadedTracks()
                let existingIds = Set(self.queue.map { $0.id })
                let newOffline = offlineList.filter { !existingIds.contains($0.id) }
                if let firstNew = newOffline.first {
                    let insertStart = self.queue.count
                    self.queue.append(contentsOf: newOffline)
                    self.queueIndex = insertStart
                    self.play(track: firstNew, from: self.queue, serverURL: serverURL, sourceContext: "autoplay", queueId: self.activeQueueId)
                } else {
                    self.isPlaying = false
                    self.isBuffering = false
                }
                return
            }

            let token = SessionManager.shared.currentToken
            let existingIds = Set(snapshotQueue.map { $0.id })
            let extraArtists = snapshotQueue.filter { !self.sessionEarlySkippedIds.contains($0.id) && !self.trackMatchesBlockedArtists($0) }.suffix(5).map(\.artist)
            let extraTitles = snapshotQueue.filter { !self.sessionEarlySkippedIds.contains($0.id) && !self.trackMatchesBlockedArtists($0) }.suffix(5).map(\.title)
            let excludeList = Array(Set(snapshotQueue.suffix(15).map(\.id) + Array(self.sessionEarlySkippedIds)))

            // 1. Höchste Priorität: Ähnliche Titel / Discovery Recommendations zur beendeten Playlist/Track
            if self.isExternalNextSongRecommendationsEnabled, let cur = cleanSeedTrack {
                let recs = await MusicService.shared.fetchRecommendations(
                    trackId: cur.id,
                    artist: cur.artist,
                    title: cur.title,
                    extraArtists: extraArtists,
                    extraTitles: extraTitles,
                    excludeIds: excludeList,
                    serverURL: serverURL,
                    token: token
                )
                guard self.autoplayGeneration == gen, self.currentTrack?.id == seedTrackId else { return }
                let newRecs = recs.filter {
                    !existingIds.contains($0.id)
                    && $0.id != seedTrackId
                    && !self.sessionEarlySkippedIds.contains($0.id)
                    && !self.trackMatchesBlockedArtists($0)
                }
                if !newRecs.isEmpty {
                    let insertStart = self.queue.count
                    self.queue.append(contentsOf: newRecs)
                    self.queueIndex = insertStart
                    let nextTrack = self.queue[insertStart]
                    self.play(track: nextTrack, from: self.queue, serverURL: serverURL, sourceContext: "autoplay", queueId: self.activeQueueId)
                    return
                }
            }

            // 2. Mittlere Priorität: Weitere Top-Tracks des Künstlers abrufen
            if let cur = cleanSeedTrack, !cur.artist.isEmpty && cur.artist != "Unbekannt" {
                if let artistData = await MusicService.shared.fetchArtist(name: cur.artist, serverURL: serverURL, token: token) {
                    guard self.autoplayGeneration == gen, self.currentTrack?.id == seedTrackId else { return }
                    let artistPool = artistData.topTracks.map { $0.toTrack() }
                    let newArtistTracks = artistPool.filter {
                        !existingIds.contains($0.id)
                        && $0.id != seedTrackId
                        && !self.sessionEarlySkippedIds.contains($0.id)
                        && !self.trackMatchesBlockedArtists($0)
                    }
                    if !newArtistTracks.isEmpty {
                        let insertStart = self.queue.count
                        self.queue.append(contentsOf: newArtistTracks)
                        self.queueIndex = insertStart
                        let nextTrack = self.queue[insertStart]
                        self.play(track: nextTrack, from: self.queue, serverURL: serverURL, sourceContext: "autoplay", queueId: self.activeQueueId)
                        return
                    }
                }
            }

            // 3. Fallback: Frische Home-Discovery-Tracks (Trending, Hits, For You, Radar)
            if let discovery = await MusicService.shared.fetchHomeDiscovery(serverURL: serverURL, token: token) {
                guard self.autoplayGeneration == gen, self.currentTrack?.id == seedTrackId else { return }
                var freshTracks: [Track] = []
                if let trending = discovery.trendingEverywhere {
                    freshTracks.append(contentsOf: trending.map { $0.toTrack() })
                }
                if let hits = discovery.todaysTopHits {
                    freshTracks.append(contentsOf: hits.map { $0.toTrack() })
                }
                if let top100 = discovery.top100Global {
                    freshTracks.append(contentsOf: top100.map { $0.toTrack() })
                }
                if let picks = discovery.topPicks {
                    freshTracks.append(contentsOf: picks.map { $0.toTrack() })
                }

                let newUnique = freshTracks.filter {
                    !existingIds.contains($0.id)
                    && $0.id != seedTrackId
                    && !self.sessionEarlySkippedIds.contains($0.id)
                    && !self.trackMatchesBlockedArtists($0)
                }
                if !newUnique.isEmpty {
                    let insertStart = self.queue.count
                    self.queue.append(contentsOf: newUnique)
                    self.queueIndex = insertStart
                    let nextTrack = self.queue[insertStart]
                    self.play(track: nextTrack, from: self.queue, serverURL: serverURL, sourceContext: "autoplay", queueId: self.activeQueueId)
                    return
                }
            }

            // 4. Sauberes Stoppen am Playlist-Ende, falls keine Empfehlungen abrufbar waren (keine zufälligen Downloads einstreuen!)
            self.isPlaying = false
            self.isBuffering = false
            self.updateNowPlayingInfo()
        }
    }

    public func previous(serverURL: String? = nil) {
        if JamManager.shared.isInJam {
            JamManager.shared.previousTrack()
            return
        }
        let activeURL = serverURL ?? currentServerURL ?? SessionManager.shared.serverURL ?? ""
        let now = Date()
        let isQuickConsecutiveTap = (lastPreviousTapTime != nil && now.timeIntervalSince(lastPreviousTapTime!) < 2.0)
        lastPreviousTapTime = now

        if currentTime > 3.0 && !isQuickConsecutiveTap {
            seek(to: 0)
            return
        }

        if SessionManager.shared.isOfflineMode || !SessionManager.shared.allowsOnlineRequests {
            var idx = queueIndex - 1
            while idx >= 0 && idx < queue.count {
                if localPlaybackFileURL(for: queue[idx].id) != nil {
                    self.queueIndex = idx
                    self.isNavigatingBackward = true
                    startPlayback(
                        track: queue[idx],
                        from: queue,
                        serverURL: activeURL,
                        startAt: nil,
                        qualityOverride: nil,
                        isQualityRetry: false,
                        sourceContext: activeSourceContext,
                        queueId: activeQueueId,
                        preferredQueueIndex: idx
                    )
                    self.isNavigatingBackward = false
                    return
                }
                idx -= 1
            }

            if let prevPastIdx = pastTracks.lastIndex(where: { localPlaybackFileURL(for: $0.id) != nil }) {
                let prevTrack = pastTracks.remove(at: prevPastIdx)
                let targetIdx: Int
                if let existingIdx = self.queue.firstIndex(where: { $0.id == prevTrack.id }) {
                    targetIdx = existingIdx
                } else {
                    self.queue.insert(prevTrack, at: 0)
                    targetIdx = 0
                }
                self.queueIndex = targetIdx
                self.isNavigatingBackward = true
                startPlayback(
                    track: prevTrack,
                    from: queue,
                    serverURL: activeURL,
                    startAt: nil,
                    qualityOverride: nil,
                    isQualityRetry: false,
                    sourceContext: activeSourceContext,
                    queueId: activeQueueId,
                    preferredQueueIndex: targetIdx
                )
                self.isNavigatingBackward = false
                return
            }

            if let prevRecent = recentTracks.first(where: {
                $0.id != currentTrack?.id && localPlaybackFileURL(for: $0.id) != nil
            }) {
                let targetIdx: Int
                if let existingIdx = self.queue.firstIndex(where: { $0.id == prevRecent.id }) {
                    targetIdx = existingIdx
                } else {
                    self.queue.insert(prevRecent, at: 0)
                    targetIdx = 0
                }
                self.queueIndex = targetIdx
                self.isNavigatingBackward = true
                startPlayback(
                    track: prevRecent,
                    from: queue,
                    serverURL: activeURL,
                    startAt: nil,
                    qualityOverride: nil,
                    isQualityRetry: false,
                    sourceContext: activeSourceContext,
                    queueId: activeQueueId,
                    preferredQueueIndex: targetIdx
                )
                self.isNavigatingBackward = false
                return
            }

            seek(to: 0)
            return
        }

        let prevIndex = queueIndex - 1
        if prevIndex >= 0 && prevIndex < queue.count {
            self.queueIndex = prevIndex
            let prevTrack = queue[prevIndex]
            self.isNavigatingBackward = true
            startPlayback(
                track: prevTrack,
                from: queue,
                serverURL: activeURL,
                startAt: nil,
                qualityOverride: nil,
                isQualityRetry: false,
                sourceContext: activeSourceContext,
                queueId: activeQueueId,
                preferredQueueIndex: prevIndex
            )
            self.isNavigatingBackward = false
            return
        }

        if queue.count > 1 {
            seek(to: 0)
            return
        }

        if !pastTracks.isEmpty {
            let prevTrack = pastTracks.removeLast()
            let targetIdx: Int
            if let existingIdx = self.queue.firstIndex(where: { $0.id == prevTrack.id }) {
                targetIdx = existingIdx
            } else {
                self.queue.insert(prevTrack, at: 0)
                targetIdx = 0
            }
            self.queueIndex = targetIdx
            self.isNavigatingBackward = true
            startPlayback(
                track: prevTrack,
                from: queue,
                serverURL: activeURL,
                startAt: nil,
                qualityOverride: nil,
                isQualityRetry: false,
                sourceContext: activeSourceContext,
                queueId: activeQueueId,
                preferredQueueIndex: targetIdx
            )
            self.isNavigatingBackward = false
            return
        }

        if recentTracks.count > 1 {
            let prevTrack = recentTracks[1]
            let targetIdx: Int
            if let existingIdx = self.queue.firstIndex(where: { $0.id == prevTrack.id }) {
                targetIdx = existingIdx
            } else {
                self.queue.insert(prevTrack, at: 0)
                targetIdx = 0
            }
            self.queueIndex = targetIdx
            self.isNavigatingBackward = true
            startPlayback(
                track: prevTrack,
                from: queue,
                serverURL: activeURL,
                startAt: nil,
                qualityOverride: nil,
                isQualityRetry: false,
                sourceContext: activeSourceContext,
                queueId: activeQueueId,
                preferredQueueIndex: targetIdx
            )
            self.isNavigatingBackward = false
            return
        }

        seek(to: 0)
    }

    public func seek(to targetSeconds: Double) {
        if JamManager.shared.isInJam {
            JamManager.shared.seek(to: targetSeconds)
            return
        }
        let maxDur = duration > 1.0 ? duration : 3600.0
        let clamped = max(0.0, min(targetSeconds, maxDur))
        self.currentTime = clamped
        if clamped < maxDur - 1.5 {
            handledEndForCurrentItem = false
        }

        if var sess = activeListenSession, sess.track.id == currentTrack?.id {
            sess.lastObservedPlayerSec = clamped
            activeListenSession = sess
        }
        engine.seek(to: clamped, generation: latestEngineGeneration)
    }

    private func rearmNextTrackPrebufferAfterQueueMutation() {
        let effUrl = currentServerURL ?? SessionManager.shared.serverURL ?? ""
        guard !effUrl.isEmpty else { return }
        prepareNextTrackPrebufferIfNeeded(serverURL: effUrl, forceForDataSaverWindow: false)
    }

    public func toggleShuffle() {
        let nextShuffle = !isShuffle
        isShuffle = nextShuffle

        if queue.count > 1, queueIndex >= 0, queueIndex < queue.count {
            let current = queue[queueIndex]
            if nextShuffle {
                // Echte deterministische Shuffle-Reihenfolge: Verlauf + aktueller Song bleiben fix,
                // nur der kommende Teil wird einmalig gemischt (Zurück -> Vor liefert wieder denselben Song).
                if unshuffledQueue.isEmpty {
                    unshuffledQueue = queue
                }
                let playedPrefix = Array(queue.prefix(queueIndex))
                let upcoming = Array(queue.suffix(from: queueIndex + 1))
                let shuffledUpcoming = upcoming.shuffled()
                queue = playedPrefix + [current] + shuffledUpcoming
            } else {
                // Originalreihenfolge sauber wiederherstellen, aktueller Song bleibt aktiv
                if !unshuffledQueue.isEmpty {
                    let restored = unshuffledQueue
                    unshuffledQueue = []
                    if let curIdx = restored.firstIndex(where: { $0.id == current.id }) {
                        queue = restored
                        queueIndex = curIdx
                    } else {
                        queue = [current] + restored.filter { $0.id != current.id }
                        queueIndex = 0
                    }
                }
            }
        } else if !nextShuffle {
            unshuffledQueue = []
        }

        clearPreloadedItems(keepOfflineOnly: false)
        rearmNextTrackPrebufferAfterQueueMutation()
    }

    public func toggleRepeat() {
        isRepeat.toggle()
        clearPreloadedItems(keepOfflineOnly: false)
        rearmNextTrackPrebufferAfterQueueMutation()
    }

    // MARK: - Queue Management
    public func playNext(track: Track) {
        if queue.isEmpty {
            let activeURL = currentServerURL ?? SessionManager.shared.serverURL ?? ""
            play(track: track, from: [track], serverURL: activeURL)
            return
        }
        let insertIndex = min(queueIndex + 1, queue.count)
        queue.insert(track, at: insertIndex)
        clearPreloadedItems(keepOfflineOnly: false)
        if !track.isDeviceLocal,
           let activeURL = currentServerURL ?? SessionManager.shared.serverURL,
           SessionManager.shared.allowsOnlineRequests,
           !SessionManager.shared.isDataSaverActive {
            MusicService.shared.prefetchStream(for: track, serverURL: activeURL)
            prepareNextTrackPrebufferIfNeeded(serverURL: activeURL, forceForDataSaverWindow: false)
        }
        if JamManager.shared.isInJam && !track.isDeviceLocal {
            JamManager.shared.syncQueue(queue.filter { !$0.isDeviceLocal })
        }
    }

    public func playNext(tracks: [Track], serverURL: String? = nil) {
        guard !tracks.isEmpty else { return }
        if queue.isEmpty {
            playAll(tracks: tracks, shuffle: false, serverURL: serverURL)
            return
        }
        let insertIndex = min(queueIndex + 1, queue.count)
        queue.insert(contentsOf: tracks, at: insertIndex)
        clearPreloadedItems(keepOfflineOnly: false)
        rearmNextTrackPrebufferAfterQueueMutation()
        if JamManager.shared.isInJam {
            JamManager.shared.syncQueue(queue.filter { !$0.isDeviceLocal })
        }
    }

    public func addToQueue(track: Track) {
        if queue.isEmpty {
            let activeURL = currentServerURL ?? SessionManager.shared.serverURL ?? ""
            play(track: track, from: [track], serverURL: activeURL)
            return
        }
        queue.append(track)
        if let activeURL = currentServerURL ?? SessionManager.shared.serverURL {
            if !PortNetworkFirewall.shared.isDataSaverActive {
                prepareNextTrackPrebufferIfNeeded(serverURL: activeURL, forceForDataSaverWindow: false)
            }
        }
        if JamManager.shared.isInJam && !track.isDeviceLocal {
            JamManager.shared.syncQueue(queue.filter { !$0.isDeviceLocal })
        }
    }

    public func moveUpcomingQueueItem(fromOffsets: IndexSet, toOffset: Int) {
        let startIdx = queueIndex + 1
        guard startIdx < queue.count else { return }
        var upcoming = Array(queue[startIdx...])
        upcoming.move(fromOffsets: fromOffsets, toOffset: toOffset)
        queue.replaceSubrange(startIdx..<queue.count, with: upcoming)
        clearPreloadedItems(keepOfflineOnly: false)
        rearmNextTrackPrebufferAfterQueueMutation()
        if JamManager.shared.isInJam {
            JamManager.shared.syncQueue(queue.filter { !$0.isDeviceLocal })
        }
    }

    public func removeUpcomingQueueItem(at queueArrayIndex: Int) {
        guard queueArrayIndex > queueIndex, queueArrayIndex < queue.count else { return }
        queue.remove(at: queueArrayIndex)
        clearPreloadedItems(keepOfflineOnly: false)
        rearmNextTrackPrebufferAfterQueueMutation()
        if JamManager.shared.isInJam {
            JamManager.shared.syncQueue(queue.filter { !$0.isDeviceLocal })
        }
    }

    public func pruneQueueToDownloadedOnly() {
        clearPreloadedItems(keepOfflineOnly: false)
        let downloader = OfflineDownloadManager.shared
        let filtered = queue.filter { downloader.isDownloaded(trackId: $0.id) || $0.isDeviceLocal }
        if filtered.isEmpty {
            let allOffline = downloader.allDownloadedTracks()
            self.queue = allOffline
            if let cur = currentTrack, let idx = allOffline.firstIndex(where: { $0.id == cur.id }) {
                self.queueIndex = idx
            } else {
                self.queueIndex = 0
            }
            return
        }
        self.queue = filtered
        if let cur = currentTrack, let idx = filtered.firstIndex(where: { $0.id == cur.id }) {
            self.queueIndex = idx
        } else {
            self.queueIndex = 0
        }
    }

    public func playAll(
        tracks: [Track],
        shuffle: Bool = false,
        serverURL: String? = nil,
        sourceContext: String? = nil,
        queueId: String? = nil
    ) {
        guard !tracks.isEmpty else { return }
        let activeURL = serverURL ?? currentServerURL ?? SessionManager.shared.serverURL ?? ""
        var targetQueue = tracks
        self.isShuffle = shuffle
        if shuffle && targetQueue.count > 1 {
            self.unshuffledQueue = tracks
            targetQueue.shuffle()
        } else {
            self.unshuffledQueue = []
        }
        let first = targetQueue[0]
        if JamManager.shared.isInJam {
            if first.isLive {
                JamManager.shared.leaveJam()
            } else {
                JamManager.shared.playTrackInJam(first, queue: targetQueue)
                return
            }
        }
        play(track: first, from: targetQueue, serverURL: activeURL, sourceContext: sourceContext, queueId: queueId)
    }

    // MARK: - Player Observers & Engine Callbacks
    private func onEnginePlaybackActivated(
        generation: Int,
        trackId: String,
        isLive: Bool,
        isOffline: Bool,
        isReady: Bool,
        likelyKeepUp: Bool,
        durationSeconds: Double,
        error: Error?,
        engineMs: Double
    ) {
        guard generation == self.latestEngineGeneration, self.currentTrack?.id == trackId else { return }
        if engineMs >= 15.0 {
            DebugLogStore.shared.log(
                tag: "skip:timing",
                category: .stream,
                message: "controlQueue=\(String(format: "%.1f", engineMs))ms trackId=\(trackId) offline=\(isOffline)"
            )
        }
        self.isEngineItemActivated = true
        self.lastEngineItemError = error
        self.isEngineItemLikelyToKeepUp = isOffline || isReady || likelyKeepUp

        if isOffline || isReady || likelyKeepUp {
            self.bufferingGraceWorkItem?.cancel()
            self.bufferingGraceWorkItem = nil
            if self.isBuffering { self.isBuffering = false }
        }

        if isReady && !isLive {
            let resolved = resolveAuthoritativeDuration(knownTrack: self.currentTrack, audioDuration: durationSeconds)
            if resolved > 0 && (self.duration <= 0 || self.duration > resolved * 1.7) {
                self.duration = resolved
                self.updateNowPlayingInfo()
            }
            if let seekTarget = self.pendingSeekTime {
                self.pendingSeekTime = nil
                self.seek(to: seekTarget)
            }
        }

        if !isOffline && !isLive, let track = self.currentTrack {
            self.armSkipTimeoutIfNeeded(for: track, generation: generation)
        }
    }

    private func onEngineItemStatusChanged(
        generation: Int,
        status: AVPlayerItem.Status,
        durationSeconds: Double,
        error: Error?
    ) {
        guard generation == self.latestEngineGeneration else { return }
        self.lastEngineItemError = error
        switch status {
        case .readyToPlay:
            self.skipTimerWorkItem?.cancel()
            self.skipTimerWorkItem = nil
            self.bufferingGraceWorkItem?.cancel()
            self.bufferingGraceWorkItem = nil
            self.consecutiveFailureSkips = 0
            self.isEngineItemLikelyToKeepUp = true
            self.isBuffering = false
            if self.currentTrack?.isLive != true {
                let resolved = self.resolveAuthoritativeDuration(knownTrack: self.currentTrack, audioDuration: durationSeconds)
                if resolved > 0 && (self.duration <= 0 || self.duration > resolved * 1.7) {
                    self.duration = resolved
                }
            }
            if let seekTarget = self.pendingSeekTime {
                self.pendingSeekTime = nil
                self.seek(to: seekTarget)
            }
            self.updateNowPlayingInfo()
            let effUrl = self.currentServerURL ?? SessionManager.shared.serverURL ?? ""
            if !PortNetworkFirewall.shared.isDataSaverActive,
               self.prebufferDebounceWorkItem == nil,
               !self.engine.hasPreloadedNextItems {
                self.scheduleDeferredPrebufferAndPrefetch(serverURL: effUrl, delay: 0.35)
            }
        case .failed:
            self.skipTimerWorkItem?.cancel()
            self.skipTimerWorkItem = nil
            self.isBuffering = false
            print("AudioPlayerManager: Item failed to play: \(String(describing: error))")
            guard self.isPlaying, let failedTrack = self.currentTrack else { return }
            self.handlePlaybackFailure(failedTrack: failedTrack, error: error)
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func onEngineItemDurationChanged(generation: Int, durationSeconds: Double) {
        guard generation == self.latestEngineGeneration else { return }
        let resolved = self.resolveAuthoritativeDuration(knownTrack: self.currentTrack, audioDuration: durationSeconds)
        if resolved > 0 && (self.duration <= 0 || self.duration > resolved * 1.7) {
            self.duration = resolved
            self.updateNowPlayingInfo()
        }
    }

    private func onEngineItemBufferChanged(generation: Int, likelyToKeepUp: Bool, status: AVPlayerItem.Status) {
        guard generation == self.latestEngineGeneration else { return }
        self.isEngineItemLikelyToKeepUp = likelyToKeepUp || (status == .readyToPlay)
        let wasBuffering = self.isBuffering
        if likelyToKeepUp {
            self.bufferingGraceWorkItem?.cancel()
            self.bufferingGraceWorkItem = nil
            self.isBuffering = false
            let effUrl = self.currentServerURL ?? SessionManager.shared.serverURL ?? ""
            if !PortNetworkFirewall.shared.isDataSaverActive,
               self.prebufferDebounceWorkItem == nil,
               !self.engine.hasPreloadedNextItems {
                self.scheduleDeferredPrebufferAndPrefetch(serverURL: effUrl, delay: 0.35)
            }
        } else if self.isPlaying {
            self.scheduleBufferingIndicatorIfNeeded(forGeneration: generation)
        }
        if self.isBuffering != wasBuffering {
            self.updateNowPlayingInfo()
        }
    }

    private func onEngineTimeControlStatusChanged(
        generation: Int,
        status: AVPlayer.TimeControlStatus,
        reason: AVPlayer.WaitingReason?
    ) {
        guard generation == self.latestEngineGeneration else { return }
        let wasBuffering = self.isBuffering
        switch status {
        case .waitingToPlayAtSpecifiedRate:
            if self.isPlaying && reason != .noItemToPlay {
                self.isEngineItemLikelyToKeepUp = false
                if self.isEngineItemActivated && self.currentTime > 1.0 {
                    // Mitten im Song gestoppt -> Lockscreen-Timer & Anzeige sofort pausieren
                    self.bufferingGraceWorkItem?.cancel()
                    self.bufferingGraceWorkItem = nil
                    self.isBuffering = true
                } else if !self.isBuffering && self.bufferingGraceWorkItem == nil {
                    // Bei schnellem Track-Wechsel keinen kurzen Spinner-Flash anzeigen
                    self.scheduleBufferingIndicatorIfNeeded(forGeneration: generation)
                }
            }
        case .playing:
            self.bufferingGraceWorkItem?.cancel()
            self.bufferingGraceWorkItem = nil
            self.isBuffering = false
            self.isEngineItemLikelyToKeepUp = true
            self.lastClockSampleSongTime = AudioPlayerProgress.shared.currentTime
            self.lastClockSampleHostTime = ProcessInfo.processInfo.systemUptime
            let effUrl = self.currentServerURL ?? SessionManager.shared.serverURL ?? ""
            if !PortNetworkFirewall.shared.isDataSaverActive,
               self.prebufferDebounceWorkItem == nil,
               !self.engine.hasPreloadedNextItems {
                self.scheduleDeferredPrebufferAndPrefetch(serverURL: effUrl, delay: 0.35)
            }
        case .paused:
            if !self.isPlaying {
                self.bufferingGraceWorkItem?.cancel()
                self.bufferingGraceWorkItem = nil
                self.isBuffering = false
            }
        @unknown default:
            break
        }
        if self.isBuffering != wasBuffering {
            self.updateNowPlayingInfo()
        }
    }

    private func handlePeriodicTimeTick(seconds sec: Double) {
        guard self.isEngineItemActivated, !sec.isNaN else { return }
        self.currentTime = sec
        if var sess = self.activeListenSession, sess.track.id == self.currentTrack?.id {
            if self.isPlaying && !self.isBuffering {
                let delta = sec - sess.lastObservedPlayerSec
                if delta > 0.0 && delta <= 1.5 {
                    sess.activeListenedSec += delta
                }
                sess.lastObservedPlayerSec = sec

                if !sess.track.isLive && !sess.hasPromotedToRecent && sess.activeListenedSec >= 30.0 {
                    sess.hasPromotedToRecent = true
                    sess.lastCheckpointSentSec = sess.activeListenedSec
                    self.activeListenSession = sess
                    self.promoteTrackToRecentHistory(sess.track)
                    self.lastQualifiedSeedTrack = sess.track
                    self.sessionEarlySkippedIds.remove(sess.track.id)
                    self.consecutiveEarlySkips = 0
                    self.recentEarlySkipArtists.removeAll()
                    self.enqueueSessionEvent(sess, isComplete: false, syncIfOnline: true)
                } else if sess.activeListenedSec >= 30.0 && (sess.activeListenedSec - sess.lastCheckpointSentSec >= 30.0) {
                    sess.lastCheckpointSentSec = sess.activeListenedSec
                    self.activeListenSession = sess
                    self.enqueueSessionEvent(sess, isComplete: false, syncIfOnline: true)
                } else {
                    self.activeListenSession = sess
                }

                // Data-Saver-Prebuffering: erst 12s vor Songende (oder nach >= 30s bei fehlender Gesamtdauer)
                if PortNetworkFirewall.shared.isDataSaverActive,
                   !self.engine.hasPreloadedNextItems,
                   let cur = self.currentTrack, !cur.isLive {
                    let inLateWindow = (self.duration > 15.0 && (self.duration - sec) <= 12.0)
                        || (self.duration <= 15.0 && sess.activeListenedSec >= 30.0)
                    if inLateWindow {
                        let effUrl = self.currentServerURL ?? SessionManager.shared.serverURL ?? ""
                        self.prepareNextTrackPrebufferIfNeeded(serverURL: effUrl, forceForDataSaverWindow: true)
                    }
                }
            } else {
                sess.lastObservedPlayerSec = sec
                self.activeListenSession = sess
            }
        }
        if let track = self.currentTrack, self.isPlaying {
            PodcastProgressStore.shared.recordProgress(
                track: track,
                positionSeconds: sec,
                durationSeconds: self.duration
            )
        }
        // Automatischer Übergang zum nächsten Track exakt einmalig beim Songende (kein Mehrfach-Trigger beim Autoplay-Laden)
        if !self.handledEndForCurrentItem && self.isPlaying && self.currentTrack?.isLive != true && self.duration > 1.0 && self.currentTime >= self.duration - 0.35 {
            self.handleNaturalTrackEnd(
                generation: self.latestEngineGeneration,
                capturedPosition: self.currentTime,
                capturedItemDuration: self.duration,
                itemError: nil
            )
        }
    }

    private func armSkipTimeoutIfNeeded(for track: Track, generation: Int) {
        skipTimerWorkItem?.cancel()
        skipTimerWorkItem = nil
        guard !isPlayingOffline, !track.isLive else { return }
        let skipSec = configuredSkipTimeoutSeconds
        guard skipSec > 0 else { return }

        let targetId = track.id
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self = self,
                      self.latestEngineGeneration == generation,
                      self.isPlaying,
                      self.currentTrack?.id == targetId else {
                    return
                }
                let playedSec = self.currentTime
                if self.isEngineItemLikelyToKeepUp && playedSec > 0.5 && !self.isBuffering {
                    return
                }
                self.handlePlaybackFailure(failedTrack: track, error: self.lastEngineItemError)
            }
        }
        skipTimerWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(skipSec), execute: work)
    }

    private func handlePlaybackFailure(failedTrack: Track, error: Error?) {
        // 1. Verbindungsfehler sofort erkennen (kein unnötiger quality=low-Retry und kein stummer Offline-Sprung)
        if !isPlayingOffline && isConnectionFailureError(error) {
            let isLocalPlayable = !failedTrack.isLive && localPlaybackFileURL(for: failedTrack.id) != nil
            SessionManager.shared.reportSuspectedConnectionFailure(
                error,
                failedTrack: isLocalPlayable ? nil : failedTrack
            )
            if !isLocalPlayable {
                self.isPlaying = false
                self.isBuffering = false
                self.updateNowPlayingInfo()
                return
            }
        }

        // 2. Einmaliger AAC/MP4-Codec-Fallback (quality=low), falls High-Quality auf älterem Server WebM geliefert hat
        if !isPlayingOffline && !failedTrack.isLive && !SessionManager.shared.isOfflineMode && !didAttemptQualityFallbackForCurrentTrack {
            let resumePos = currentTime
            startPlayback(
                track: failedTrack,
                from: [],
                serverURL: currentServerURL,
                startAt: resumePos > 1.0 ? resumePos : nil,
                qualityOverride: "low",
                isQualityRetry: true
            )
            return
        }

        // 3. Benutzer-Einstellung "Defekte Songs überspringen" ("playback_skip_timeout") respektieren:
        // Wert 0 ("Aus") stoppt sauber am aktuellen Song, statt andere Titel durchzuskippen.
        guard configuredSkipTimeoutSeconds > 0 else {
            self.isPlaying = false
            self.isBuffering = false
            self.updateNowPlayingInfo()
            return
        }

        // 4. Endlos-Skip-Kaskade auf maximal 3 Versuche begrenzen
        guard consecutiveFailureSkips < 3 else {
            self.consecutiveFailureSkips = 0
            self.isPlaying = false
            self.isBuffering = false
            self.updateNowPlayingInfo()
            return
        }

        let downloader = OfflineDownloadManager.shared
        let hasOfflineNextInQueue = queue.contains(where: { $0.id != failedTrack.id && localPlaybackFileURL(for: $0.id) != nil })
        if !SessionManager.shared.isOfflineMode || hasOfflineNextInQueue {
            consecutiveFailureSkips += 1
            isAdvancingAfterFailure = true
            next()
            isAdvancingAfterFailure = false
        } else {
            self.isPlaying = false
            self.isBuffering = false
            self.updateNowPlayingInfo()
        }
    }

    private func scheduleBufferingIndicatorIfNeeded(forGeneration generation: Int, delay: TimeInterval = 0.90) {
        bufferingGraceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.latestEngineGeneration == generation,
                      self.isPlaying,
                      !self.isEngineItemLikelyToKeepUp else { return }
                if !self.isBuffering {
                    self.isBuffering = true
                    self.updateNowPlayingInfo()
                }
            }
        }
        bufferingGraceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func clearPreloadedItems(keepOfflineOnly: Bool) {
        engine.clearPreloadedItems(keepOfflineOnly: keepOfflineOnly)
    }

    private func scheduleDeferredPrebufferAndPrefetch(serverURL: String, delay: TimeInterval = 0.85) {
        prebufferDebounceWorkItem?.cancel()
        let scheduledTrackId = currentTrack?.id
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.prebufferDebounceWorkItem = nil
                guard let cur = self.currentTrack, cur.id == scheduledTrackId else { return }
                let offline = self.localPlaybackFileURL(for: cur.id) != nil
                if !offline {
                    guard self.isEngineItemActivated,
                          self.isEngineItemLikelyToKeepUp,
                          !self.isBuffering else {
                        return
                    }
                }
                if offline || !PortNetworkFirewall.shared.isDataSaverActive {
                    self.prepareNextTrackPrebufferIfNeeded(serverURL: serverURL, forceForDataSaverWindow: false)
                }
                self.prefetchUpcomingQueueTracks(serverURL: serverURL)
            }
        }
        prebufferDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Nächster regulärer Titel in der Warteschlange für visuelle Vorschauen (z. B. 10s-Cover-Übergang im Vollbild-Player).
    public var upcomingPreviewTrack: Track? {
        guard !JamManager.shared.isInJam,
              currentTrack?.isLive != true,
              !queue.isEmpty else {
            return nil
        }

        let isOfflineRestricted = SessionManager.shared.isOfflineMode || !SessionManager.shared.allowsOnlineRequests

        if isOfflineRestricted {
            if queueIndex + 1 < queue.count {
                for idx in (queueIndex + 1)..<queue.count {
                    let candidate = queue[idx]
                    if candidate.id != currentTrack?.id,
                       !candidate.isLive,
                       localPlaybackFileURL(for: candidate.id) != nil {
                        return candidate
                    }
                }
            }
            if isRepeat && queue.count > 1 {
                for idx in 0..<min(queueIndex, queue.count) {
                    let candidate = queue[idx]
                    if candidate.id != currentTrack?.id,
                       !candidate.isLive,
                       localPlaybackFileURL(for: candidate.id) != nil {
                        return candidate
                    }
                }
            }
            return nil
        }

        let nextIdx: Int
        if queueIndex + 1 < queue.count {
            nextIdx = queueIndex + 1
        } else if isRepeat && queue.count > 1 {
            nextIdx = 0
        } else {
            return nil
        }

        let nextTrack = queue[nextIdx]
        guard !nextTrack.isLive, nextTrack.id != currentTrack?.id else { return nil }
        return nextTrack
    }

    private func prepareNextTrackPrebufferIfNeeded(serverURL: String, forceForDataSaverWindow: Bool) {
        guard !JamManager.shared.isInJam, !queue.isEmpty else { return }

        let nextIdx: Int
        if queueIndex + 1 < queue.count {
            nextIdx = queueIndex + 1
        } else if isRepeat && queue.count > 1 {
            nextIdx = 0
        } else {
            return
        }

        let nextTrack = queue[nextIdx]
        guard !nextTrack.isLive, nextTrack.id != currentTrack?.id else { return }

        let localURL = localPlaybackFileURL(for: nextTrack.id)
        let isOffline = (localURL != nil)
        let isDataSaver = PortNetworkFirewall.shared.isDataSaverActive

        // Im Data-Saver-Modus nicht beim Songstart vorladen, sondern erst im späten 12s-/30s-Fenster
        if !isOffline && isDataSaver && !forceForDataSaverWindow {
            return
        }

        let targetURL: URL
        if let localURL {
            targetURL = localURL
        } else if !serverURL.isEmpty,
                  SessionManager.shared.allowsOnlineRequests,
                  let streamURL = MusicService.shared.streamURL(for: nextTrack, serverURL: serverURL, qualityOverride: isDataSaver ? "low" : nil) {
            targetURL = streamURL
        } else {
            return
        }

        let targetQuality = isDataSaver ? "low" : PortNetworkFirewall.shared.effectiveAudioQuality
        engine.prebufferNextTrack(
            trackId: nextTrack.id,
            isOffline: isOffline,
            targetURL: targetURL,
            targetQuality: targetQuality,
            isDataSaver: isDataSaver,
            allowsCellular: PortNetworkFirewall.shared.allowsCellularTraffic,
            generation: latestEngineGeneration
        )
    }

    private func prefetchUpcomingQueueTracks(serverURL: String) {
        guard !serverURL.isEmpty,
              SessionManager.shared.allowsOnlineRequests else { return }
        let isDataSaver = PortNetworkFirewall.shared.isDataSaverActive
        let startIdx = max(0, queueIndex + 1)
        guard startIdx < queue.count else { return }
        let lookahead = isDataSaver ? 0 : 2
        let upperBound = min(queue.count, startIdx + lookahead)
        for idx in startIdx..<upperBound {
            let upcoming = queue[idx]
            if !upcoming.isLive && !upcoming.isDeviceLocal && !prefetchedStreamIds.contains(upcoming.id) {
                if prefetchedStreamIds.count > 200 {
                    prefetchedStreamIds.removeAll()
                }
                prefetchedStreamIds.insert(upcoming.id)
                MusicService.shared.prefetchStream(for: upcoming, serverURL: serverURL)
            }
        }

        if !isDataSaver {
            let artUpper = min(queue.count, startIdx + 2)
            let upcomingForArt = Array(queue[startIdx..<artUpper])
            prefetchUpcomingArtworks(for: upcomingForArt, serverURL: serverURL)
        }
    }

    private func prefetchUpcomingArtworks(for tracks: [Track], serverURL: String) {
        guard !tracks.isEmpty else { return }
        let backdropCache = self.backdropMemoryCache
        for upcoming in tracks {
            let tid = upcoming.id
            if backdropCache.object(forKey: tid as NSString) != nil { continue }
            if let localCover = localPlaybackCoverURL(for: tid) {
                Task.detached(priority: .utility) {
                    guard let img = UIImage(contentsOfFile: localCover.path),
                          let blurred = Self.makeBlurredBackdrop(from: img) else { return }
                    backdropCache.setObject(blurred, forKey: tid as NSString)
                    await MainActor.run {
                        PortImageCache.shared.storeImage(img, for: localCover)
                    }
                }
                continue
            }
            guard !upcoming.isDeviceLocal else { continue }
            if let remoteURL = resolveCoverURL(upcoming.coverUrl, serverURL: serverURL) {
                Task.detached(priority: .utility) {
                    guard let img = await PortImageCache.shared.loadImage(for: remoteURL),
                          let blurred = Self.makeBlurredBackdrop(from: img) else { return }
                    backdropCache.setObject(blurred, forKey: tid as NSString)
                }
            }
        }
    }

    private func handleNaturalTrackEnd(
        generation: Int,
        capturedPosition: Double?,
        capturedItemDuration: Double?,
        itemError: Error?
    ) {
        guard generation == self.latestEngineGeneration else { return }
        guard self.isPlaying else {
            print("AudioPlayerManager: Item ended while paused, skipping ignored")
            return
        }
        guard !self.handledEndForCurrentItem else { return }

        let pos = max(self.currentTime, capturedPosition ?? 0.0)
        let itemDur = (capturedItemDuration ?? 0.0) > 1.0 ? capturedItemDuration! : 0.0
        let expectedDur = self.duration > 5.0 ? self.duration : itemDur

        // Wenn AVPlayerItem selbst sein echtes Medien-EOF erreicht hat (z. B. Metadaten-Dauer leicht länger als Stream),
        // zählt das regulär als Songende statt fälschlich zu hängen.
        let reachedMediaEOF = itemDur > 5.0 && (capturedPosition ?? 0.0) >= (itemDur - 1.5) && pos >= (expectedDur * 0.85)

        if expectedDur > 5.0 && pos < expectedDur - 3.0 && !reachedMediaEOF {
            // Timescale-Verdopplungs-Bug abfangen: Wenn AVPlayer den Song bei ca. der Hälfte der Spieldauer regulär beendet
            if pos > 30.0 && pos >= (expectedDur * 0.42) && pos <= (expectedDur * 0.58) {
                self.handledEndForCurrentItem = true
                print("AudioPlayerManager: fMP4-Timescale-Verdopplung bei EOF erkannt (\(pos)/\(expectedDur)). Dauer korrigiert, springe zum nächsten Titel.")
                self.duration = pos
                self.finalizeActiveListenSession(isComplete: true, syncIfOnline: true)
                if let track = self.currentTrack {
                    PodcastProgressStore.shared.recordProgress(
                        track: track,
                        positionSeconds: self.duration,
                        durationSeconds: self.duration,
                        isCompleted: true,
                        forcePersist: true
                    )
                }
                self.next()
                return
            }
            print("AudioPlayerManager: Premature stream end at \(pos)/\(expectedDur)")
            if let track = self.currentTrack, !track.isLive {
                self.handlePlaybackFailure(failedTrack: track, error: itemError)
            } else {
                self.isPlaying = false
                self.isBuffering = false
                self.updateNowPlayingInfo()
            }
            return
        }
        self.handledEndForCurrentItem = true
        self.finalizeActiveListenSession(isComplete: true, syncIfOnline: true)
        if let track = self.currentTrack {
            PodcastProgressStore.shared.recordProgress(
                track: track,
                positionSeconds: self.duration > 0 ? self.duration : pos,
                durationSeconds: self.duration > 0 ? self.duration : pos,
                isCompleted: true,
                forcePersist: true
            )
        }
        self.next()
    }

    private func handleStreamFailedToEnd(
        generation: Int,
        capturedPosition: Double?,
        error failError: Error?
    ) {
        guard generation == self.latestEngineGeneration else { return }
        if !self.isPlayingOffline && self.isConnectionFailureError(failError) {
            SessionManager.shared.reportSuspectedConnectionFailure(failError)
        }
        guard self.isPlaying else {
            print("AudioPlayerManager: Stream failed while paused, skipping ignored")
            return
        }
        let pos = max(self.currentTime, capturedPosition ?? 0.0)
        if self.duration > 5.0 && pos < self.duration - 3.0 {
            if pos > 30.0 && pos >= (self.duration * 0.42) && pos <= (self.duration * 0.58) {
                print("AudioPlayerManager: fMP4-Timescale-Verdopplung bei Stream-Ende erkannt (\(pos)/\(self.duration)). Korrigiere und springe weiter.")
                self.duration = pos
                if let track = self.currentTrack {
                    PodcastProgressStore.shared.recordProgress(
                        track: track,
                        positionSeconds: self.duration,
                        durationSeconds: self.duration,
                        isCompleted: true,
                        forcePersist: true
                    )
                }
                self.next()
                return
            }
            if SessionManager.shared.isOfflineMode && !self.isPlayingOffline && self.configuredSkipTimeoutSeconds > 0 {
                print("AudioPlayerManager: Verbindung während Wiedergabe unterbrochen, wechsle auf nächsten Offline-Song.")
                if let track = self.currentTrack {
                    PodcastProgressStore.shared.recordProgress(
                        track: track,
                        positionSeconds: pos,
                        durationSeconds: self.duration,
                        isCompleted: false,
                        forcePersist: true
                    )
                }
                self.isAdvancingAfterFailure = true
                self.next()
                self.isAdvancingAfterFailure = false
                return
            }
            print("AudioPlayerManager: Premature stream failure at \(pos)/\(self.duration)")
            if let track = self.currentTrack {
                PodcastProgressStore.shared.recordProgress(
                    track: track,
                    positionSeconds: pos,
                    durationSeconds: self.duration,
                    isCompleted: false,
                    forcePersist: true
                )
                self.handlePlaybackFailure(failedTrack: track, error: failError)
            } else {
                self.isPlaying = false
                self.isBuffering = false
                self.updateNowPlayingInfo()
            }
            return
        }
        let genuinelyCompleted = (self.duration > 5.0 && pos >= self.duration - 3.0)
        if let track = self.currentTrack {
            PodcastProgressStore.shared.recordProgress(
                track: track,
                positionSeconds: genuinelyCompleted ? self.duration : pos,
                durationSeconds: self.duration,
                isCompleted: genuinelyCompleted,
                forcePersist: true
            )
        }
        if genuinelyCompleted {
            self.next()
        } else if let track = self.currentTrack {
            self.handlePlaybackFailure(failedTrack: track, error: failError)
        } else {
            self.isPlaying = false
            self.isBuffering = false
            self.updateNowPlayingInfo()
        }
    }

    private func isConnectionFailureError(_ error: Error?) -> Bool {
        guard let nsErr = error as NSError? else { return false }
        let offlineCodes: Set<Int> = [
            NSURLErrorNotConnectedToInternet,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorTimedOut,
            NSURLErrorCannotConnectToHost,
            NSURLErrorCannotFindHost,
            NSURLErrorDNSLookupFailed,
            NSURLErrorDataNotAllowed,
            NSURLErrorInternationalRoamingOff
        ]
        if nsErr.domain == NSURLErrorDomain, offlineCodes.contains(nsErr.code) {
            return true
        }
        if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isConnectionFailureError(underlying)
        }
        return false
    }

    // MARK: - Lock Screen & Control Center (MPNowPlayingInfoCenter)
    private func setupRemoteCommandCenter() {
        UIApplication.shared.beginReceivingRemoteControlEvents()
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resume()
            }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pause()
            }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.togglePlayPause()
            }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.next()
            }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.previous()
            }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor [weak self] in
                self?.seek(to: posEvent.positionTime)
            }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        nowPlayingWorkItem?.cancel()
        guard let track = currentTrack else {
            let work = DispatchWorkItem {
                let center = MPNowPlayingInfoCenter.default()
                center.playbackState = .stopped
                center.nowPlayingInfo = nil
            }
            nowPlayingWorkItem = work
            nowPlayingQueue.async(execute: work)
            return
        }

        let liveElapsed = max(0, currentTime)
        let effectiveDuration = max(duration, liveElapsed)
        let trackTitle = track.title
        let trackArtist = track.artist
        let trackAlbum = track.album
        let trackIsLive = track.isLive
        let playing = isPlaying && !isBuffering
        let artwork = nowPlayingArtwork

        let work = DispatchWorkItem {
            var info: [String: Any] = [
                MPMediaItemPropertyTitle: trackTitle,
                MPMediaItemPropertyArtist: trackArtist,
                MPNowPlayingInfoPropertyElapsedPlaybackTime: liveElapsed,
                MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
                MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
                MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
            ]

            if !trackIsLive && effectiveDuration > 0 {
                info[MPMediaItemPropertyPlaybackDuration] = effectiveDuration
            }

            if trackIsLive {
                info[MPNowPlayingInfoPropertyIsLiveStream] = true
            }

            if let album = trackAlbum, !album.isEmpty {
                info[MPMediaItemPropertyAlbumTitle] = album
            }

            if let image = artwork {
                let baseSize = (image.size.width > 0 && image.size.height > 0) ? image.size : CGSize(width: 600, height: 600)
                info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: baseSize) { requestedSize in
                    let targetW = max(1, min(requestedSize.width, baseSize.width))
                    let targetH = max(1, min(requestedSize.height, baseSize.height))
                    if targetW >= baseSize.width - 1 && targetH >= baseSize.height - 1 {
                        return image
                    }
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 1
                    return UIGraphicsImageRenderer(size: CGSize(width: targetW, height: targetH), format: format).image { _ in
                        image.draw(in: CGRect(x: 0, y: 0, width: targetW, height: targetH))
                    }
                }
            }

            let center = MPNowPlayingInfoCenter.default()
            center.nowPlayingInfo = info
            center.playbackState = playing ? .playing : .paused
        }
        nowPlayingWorkItem = work
        nowPlayingQueue.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    nonisolated private static func makeBlurredBackdrop(from image: UIImage) -> UIImage? {
        let targetSize = CGSize(width: 96, height: 96)
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let downsampled = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        guard let ciInput = CIImage(image: downsampled) else { return downsampled }
        let clamped = ciInput.clampedToExtent()
        guard let blur = CIFilter(name: "CIGaussianBlur") else { return downsampled }
        blur.setValue(clamped, forKey: kCIInputImageKey)
        blur.setValue(12.0, forKey: kCIInputRadiusKey)
        guard let output = blur.outputImage,
              let cgImage = sharedBackdropCIContext.createCGImage(output, from: ciInput.extent) else {
            return downsampled
        }
        return UIImage(cgImage: cgImage)
    }

    private func loadArtwork(from urlString: String?, deferNetworkAndDisk: Bool = false, targetGeneration: Int? = nil) {
        let targetId = currentTrack?.id
        let isDeviceLocalTrack = currentTrack?.isDeviceLocal == true
        let cachedBlur = targetId.flatMap { backdropMemoryCache.object(forKey: $0 as NSString) }
        let localCoverURL = targetId.flatMap { localPlaybackCoverURL(for: $0) }
        let resolvedURL = localCoverURL ?? (isDeviceLocalTrack ? nil : resolveCoverURL(urlString, serverURL: currentServerURL ?? SessionManager.shared.serverURL ?? ""))

        // 0. Synchroner Memory-Hit (kein dunkler Frame-Flash zwischen Songs!)
        if let url = resolvedURL, let memImg = PortImageCache.shared.imageFromMemory(for: url) {
            if self.nowPlayingArtwork !== memImg {
                self.nowPlayingArtwork = memImg
            }
            if let cachedBlur {
                if self.nowPlayingBlurredBackdrop !== cachedBlur {
                    self.nowPlayingBlurredBackdrop = cachedBlur
                }
                self.updateNowPlayingInfo()
                return
            }
            self.updateNowPlayingInfo()
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let blurred = Self.makeBlurredBackdrop(from: memImg) else { return }
                await MainActor.run {
                    if let tid = targetId {
                        self?.backdropMemoryCache.setObject(blurred, forKey: tid as NSString)
                    }
                    if self?.currentTrack?.id == targetId {
                        self?.nowPlayingBlurredBackdrop = blurred
                    }
                }
            }
            return
        }

        if self.nowPlayingArtwork != nil {
            self.nowPlayingArtwork = nil
        }
        if self.nowPlayingBlurredBackdrop !== cachedBlur {
            self.nowPlayingBlurredBackdrop = cachedBlur
        }

        let startAsyncArtworkLoad: () -> Void = { [weak self] in
            guard let self else { return }
            if let targetGeneration, self.latestEngineGeneration != targetGeneration { return }
            guard self.currentTrack?.id == targetId else { return }

            // 1. Lokales Offline-Cover asynchron von Flash dekodieren (kein Main-Thread-I/O)
            if let localCoverURL {
                Task.detached(priority: .userInitiated) { [weak self] in
                    guard let localImage = UIImage(contentsOfFile: localCoverURL.path) else { return }
                    let blurred = Self.makeBlurredBackdrop(from: localImage)
                    await MainActor.run {
                        PortImageCache.shared.storeImage(localImage, for: localCoverURL)
                        if let tid = targetId, let blurred {
                            self?.backdropMemoryCache.setObject(blurred, forKey: tid as NSString)
                        }
                        if self?.currentTrack?.id == targetId {
                            self?.nowPlayingArtwork = localImage
                            if let blurred { self?.nowPlayingBlurredBackdrop = blurred }
                            self?.updateNowPlayingInfo()
                        }
                    }
                }
                return
            }

            // 2. Falls Audiodatei lokal vorliegt, eingebettetes Artwork aus der M4A/MP3-Datei extrahieren
            if let tid = targetId, self.localPlaybackFileURL(for: tid) != nil {
                Task { [weak self] in
                    let embedded: UIImage?
                    if isDeviceLocalTrack {
                        embedded = await DeviceAudioManager.shared.extractAndCacheArtwork(for: tid)
                    } else {
                        embedded = await OfflineDownloadManager.shared.extractAndCacheArtwork(for: tid)
                    }
                    if let embedded {
                        let blurred = await Task.detached(priority: .userInitiated) {
                            Self.makeBlurredBackdrop(from: embedded)
                        }.value
                        await MainActor.run {
                            if let blurred {
                                self?.backdropMemoryCache.setObject(blurred, forKey: tid as NSString)
                            }
                            if self?.currentTrack?.id == tid {
                                self?.nowPlayingArtwork = embedded
                                if let blurred { self?.nowPlayingBlurredBackdrop = blurred }
                                self?.updateNowPlayingInfo()
                            }
                        }
                        return
                    }
                }
            }

            guard let url = resolvedURL else {
                self.updateNowPlayingInfo()
                return
            }

            Task { [weak self] in
                if let image = await PortImageCache.shared.loadImage(for: url) {
                    let blurred = await Task.detached(priority: .userInitiated) {
                        Self.makeBlurredBackdrop(from: image)
                    }.value
                    await MainActor.run {
                        if let tid = targetId, let blurred {
                            self?.backdropMemoryCache.setObject(blurred, forKey: tid as NSString)
                        }
                        if self?.currentTrack?.id == targetId {
                            self?.nowPlayingArtwork = image
                            if let blurred { self?.nowPlayingBlurredBackdrop = blurred }
                            self?.updateNowPlayingInfo()
                        }
                    }
                }
            }
        }

        if deferNetworkAndDisk {
            self.deferredArtworkTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
                startAsyncArtworkLoad()
            }
        } else {
            startAsyncArtworkLoad()
        }
    }
}
