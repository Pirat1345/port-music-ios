import Foundation
import SwiftUI
import Combine
import AVFoundation
import UniformTypeIdentifiers
import CryptoKit

public struct DeviceAudioRecord: Codable, Identifiable, Equatable {
    public var id: String { track.id }
    public var track: Track
    public let localFileName: String
    public let localCoverFileName: String?
    public let sizeBytes: Int64
    public let importedAt: Date
    public let originalFileName: String
    public let fileHash: String?

    public init(
        track: Track,
        localFileName: String,
        localCoverFileName: String? = nil,
        sizeBytes: Int64 = 0,
        importedAt: Date = Date(),
        originalFileName: String,
        fileHash: String? = nil
    ) {
        self.track = track
        self.localFileName = localFileName
        self.localCoverFileName = localCoverFileName
        self.sizeBytes = sizeBytes
        self.importedAt = importedAt
        self.originalFileName = originalFileName
        self.fileHash = fileHash
    }
}

public struct DeviceAudioImportResult: Equatable {
    public let importedCount: Int
    public let duplicateCount: Int
    public let failedCount: Int
}

@MainActor
public final class DeviceAudioManager: ObservableObject {
    public static let shared = DeviceAudioManager()

    @Published public private(set) var items: [DeviceAudioRecord] = []
    @Published public private(set) var isImporting: Bool = false

    private var recordsById: [String: DeviceAudioRecord] = [:]
    private let manifestFileName = "device_audio_manifest.json"
    private let audioSubdir = "DeviceAudio"
    private let coversSubdir = "DeviceAudioCovers"

    public static let supportedContentTypes: [UTType] = {
        var types: [UTType] = [.audio, .mp3, .mpeg4Audio, .wav, .aiff, .folder]
        let extraExtensions = ["flac", "m4a", "aac", "alac", "caf", "ogg", "opus", "wma"]
        for ext in extraExtensions {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }()

    private static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "alac", "caf", "ogg", "opus", "mp4"
    ]

    public var tracks: [Track] {
        items.map(\.track)
    }

    public var count: Int {
        items.count
    }

    private var audioDirectoryURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent(audioSubdir, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var coversDirectoryURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent(coversSubdir, isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var manifestFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent(manifestFileName)
    }

    private init() {
        loadManifest()
    }

    // MARK: - Persistence

    private func loadManifest() {
        let url = manifestFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([DeviceAudioRecord].self, from: data) else {
            self.items = []
            self.recordsById = [:]
            return
        }

        var valid: [DeviceAudioRecord] = []
        var map: [String: DeviceAudioRecord] = [:]
        for record in decoded {
            let fileURL = audioDirectoryURL.appendingPathComponent(record.localFileName)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            var cleanCover = record.localCoverFileName
            if let cov = cleanCover {
                let covURL = coversDirectoryURL.appendingPathComponent(cov)
                if !FileManager.default.fileExists(atPath: covURL.path) {
                    cleanCover = nil
                }
            }
            let sanitized = DeviceAudioRecord(
                track: record.track,
                localFileName: record.localFileName,
                localCoverFileName: cleanCover,
                sizeBytes: record.sizeBytes,
                importedAt: record.importedAt,
                originalFileName: record.originalFileName,
                fileHash: record.fileHash
            )
            valid.append(sanitized)
            map[sanitized.id] = sanitized
        }

        valid.sort { $0.importedAt > $1.importedAt }
        self.items = valid
        self.recordsById = map
    }

    private func saveManifest() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: manifestFileURL, options: .atomic)
    }

    // MARK: - Queries

    public func hasTrack(trackId: String) -> Bool {
        localAudioFileURL(for: trackId) != nil
    }

    public func localAudioFileURL(for trackId: String) -> URL? {
        guard let record = recordsById[trackId] else { return nil }
        let fileURL = audioDirectoryURL.appendingPathComponent(record.localFileName)
        return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
    }

    public func localCoverFileURL(for trackId: String) -> URL? {
        guard let record = recordsById[trackId],
              let coverName = record.localCoverFileName else { return nil }
        let fileURL = coversDirectoryURL.appendingPathComponent(coverName)
        return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
    }

    public func totalStorageBytes() -> Int64 {
        items.reduce(0) { $0 + max(0, $1.sizeBytes) }
    }

    public func formattedTotalStorage() -> String {
        ByteCountFormatter.string(fromByteCount: totalStorageBytes(), countStyle: .file)
    }

    public func extractAndCacheArtwork(for trackId: String) async -> UIImage? {
        if let covURL = localCoverFileURL(for: trackId),
           let img = UIImage(contentsOfFile: covURL.path) {
            return img
        }
        guard let audioURL = localAudioFileURL(for: trackId),
              var record = recordsById[trackId] else {
            return nil
        }
        let meta = await Self.extractMetadata(from: audioURL, fallbackName: record.track.title)
        guard let embedded = meta.artwork,
              let jpeg = embedded.jpegData(compressionQuality: 0.90) else {
            return nil
        }

        let safeName = "\(Self.safeFileKey(for: trackId)).jpg"
        let coverURL = coversDirectoryURL.appendingPathComponent(safeName)
        try? jpeg.write(to: coverURL, options: .atomic)
        PortImageCache.shared.storeImage(embedded, for: coverURL)

        record = DeviceAudioRecord(
            track: record.track,
            localFileName: record.localFileName,
            localCoverFileName: safeName,
            sizeBytes: record.sizeBytes,
            importedAt: record.importedAt,
            originalFileName: record.originalFileName,
            fileHash: record.fileHash
        )
        updateRecordInStore(record)
        return embedded
    }

    // MARK: - Import & Management

    @discardableResult
    public func importAudioFiles(from pickedURLs: [URL]) async -> DeviceAudioImportResult {
        guard !pickedURLs.isEmpty else {
            return DeviceAudioImportResult(importedCount: 0, duplicateCount: 0, failedCount: 0)
        }
        isImporting = true
        defer { isImporting = false }

        var imported = 0
        var duplicates = 0
        var failed = 0
        var existingHashes = Set(items.compactMap(\.fileHash))

        for pickedURL in pickedURLs {
            let scoped = pickedURL.startAccessingSecurityScopedResource()
            defer {
                if scoped { pickedURL.stopAccessingSecurityScopedResource() }
            }

            let candidateFiles = Self.expandAudioFileURLs(from: pickedURL)
            if candidateFiles.isEmpty {
                failed += 1
                continue
            }

            for fileURL in candidateFiles {
                let fileScoped = (fileURL != pickedURL) ? fileURL.startAccessingSecurityScopedResource() : false
                defer {
                    if fileScoped { fileURL.stopAccessingSecurityScopedResource() }
                }

                let ext = fileURL.pathExtension.lowercased()
                guard ext.isEmpty || Self.supportedExtensions.contains(ext) else {
                    continue
                }

                let trackId = Track.deviceLocalPrefix + UUID().uuidString
                let safeExt = ext.isEmpty ? "mp3" : ext
                let localFileName = "\(Self.safeFileKey(for: trackId)).\(safeExt)"
                let destURL = audioDirectoryURL.appendingPathComponent(localFileName)

                do {
                    if FileManager.default.fileExists(atPath: destURL.path) {
                        try FileManager.default.removeItem(at: destURL)
                    }
                    try FileManager.default.copyItem(at: fileURL, to: destURL)

                    let hash = await Task.detached(priority: .utility) {
                        Self.sha256Hex(of: destURL)
                    }.value
                    if let hash, existingHashes.contains(hash) {
                        try? FileManager.default.removeItem(at: destURL)
                        duplicates += 1
                        continue
                    }

                    let attrs = try? FileManager.default.attributesOfItem(atPath: destURL.path)
                    let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    let originalBase = fileURL.deletingPathExtension().lastPathComponent
                    let meta = await Self.extractMetadata(from: destURL, fallbackName: originalBase)

                    var coverFileName: String? = nil
                    if let artwork = meta.artwork,
                       let jpeg = artwork.jpegData(compressionQuality: 0.90) {
                        let covName = "\(Self.safeFileKey(for: trackId)).jpg"
                        let covURL = coversDirectoryURL.appendingPathComponent(covName)
                        try? jpeg.write(to: covURL, options: .atomic)
                        PortImageCache.shared.storeImage(artwork, for: covURL)
                        coverFileName = covName
                    }

                    let durSec = meta.durationSeconds > 0 ? meta.durationSeconds : 0
                    let track = Track(
                        id: trackId,
                        title: meta.title,
                        artist: meta.artist,
                        album: meta.album,
                        duration: Self.formatDuration(durSec),
                        durationSeconds: durSec,
                        coverUrl: nil,
                        isLive: false,
                        isExplicit: false,
                        sourceUrl: nil,
                        genre: meta.genre,
                        mediaType: "device_local"
                    )

                    let record = DeviceAudioRecord(
                        track: track,
                        localFileName: localFileName,
                        localCoverFileName: coverFileName,
                        sizeBytes: sizeBytes,
                        importedAt: Date(),
                        originalFileName: fileURL.lastPathComponent,
                        fileHash: hash
                    )
                    if let hash {
                        existingHashes.insert(hash)
                    }
                    recordsById[record.id] = record
                    items.insert(record, at: 0)
                    imported += 1
                } catch {
                    try? FileManager.default.removeItem(at: destURL)
                    failed += 1
                }
            }
        }

        if imported > 0 {
            saveManifest()
        }
        return DeviceAudioImportResult(importedCount: imported, duplicateCount: duplicates, failedCount: failed)
    }

    @discardableResult
    public func updateMetadata(trackId: String, title: String, artist: String, album: String?) -> Track? {
        guard let existing = recordsById[trackId] else { return nil }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = album?.trimmingCharacters(in: .whitespacesAndNewlines)

        let updatedTrack = Track(
            id: existing.track.id,
            title: cleanTitle.isEmpty ? existing.track.title : cleanTitle,
            artist: cleanArtist.isEmpty ? "Lokale Musik" : cleanArtist,
            album: (cleanAlbum?.isEmpty == false) ? cleanAlbum : nil,
            duration: existing.track.duration,
            durationSeconds: existing.track.durationSeconds,
            coverUrl: nil,
            isLive: false,
            isExplicit: false,
            sourceUrl: nil,
            genre: existing.track.genre,
            mediaType: "device_local"
        )

        let updated = DeviceAudioRecord(
            track: updatedTrack,
            localFileName: existing.localFileName,
            localCoverFileName: existing.localCoverFileName,
            sizeBytes: existing.sizeBytes,
            importedAt: existing.importedAt,
            originalFileName: existing.originalFileName,
            fileHash: existing.fileHash
        )
        updateRecordInStore(updated)
        return updatedTrack
    }

    public func removeTrack(trackId: String) {
        guard let record = recordsById.removeValue(forKey: trackId) else { return }
        items.removeAll { $0.id == trackId }

        let audioURL = audioDirectoryURL.appendingPathComponent(record.localFileName)
        try? FileManager.default.removeItem(at: audioURL)
        if let cov = record.localCoverFileName {
            let covURL = coversDirectoryURL.appendingPathComponent(cov)
            try? FileManager.default.removeItem(at: covURL)
        }
        saveManifest()
    }

    public func removeAllTracks() {
        for record in items {
            let audioURL = audioDirectoryURL.appendingPathComponent(record.localFileName)
            try? FileManager.default.removeItem(at: audioURL)
            if let cov = record.localCoverFileName {
                let covURL = coversDirectoryURL.appendingPathComponent(cov)
                try? FileManager.default.removeItem(at: covURL)
            }
        }
        items.removeAll()
        recordsById.removeAll()
        saveManifest()
    }

    private func updateRecordInStore(_ record: DeviceAudioRecord) {
        recordsById[record.id] = record
        if let idx = items.firstIndex(where: { $0.id == record.id }) {
            items[idx] = record
        }
        saveManifest()
    }

    // MARK: - Helpers

    private static func safeFileKey(for trackId: String) -> String {
        trackId
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "/", with: "_")
    }

    private static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private static func expandAudioFileURLs(from url: URL) -> [URL] {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return []
        }
        if !isDir.boolValue {
            return [url]
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var results: [URL] = []
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey]),
               values.isRegularFile == true,
               supportedExtensions.contains(fileURL.pathExtension.lowercased()) {
                results.append(fileURL)
            }
        }
        return results
    }

    nonisolated private static func sha256Hex(of fileURL: URL) -> String? {
        guard let stream = InputStream(url: fileURL) else { return nil }
        stream.open()
        defer { stream.close() }

        var hasher = SHA256()
        let bufferSize = 64 * 1024
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read < 0 { return nil }
            if read == 0 { break }
            hasher.update(data: Data(bytes: buffer, count: read))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private struct ExtractedAudioMetadata {
        let title: String
        let artist: String
        let album: String?
        let genre: String?
        let durationSeconds: Double
        let artwork: UIImage?
    }

    private static func extractMetadata(from fileURL: URL, fallbackName: String) async -> ExtractedAudioMetadata {
        let asset = AVURLAsset(url: fileURL)
        var durationSeconds: Double = 0
        var title: String?
        var artist: String?
        var album: String?
        var genre: String?
        var artwork: UIImage?

        do {
            if #available(iOS 15.0, *) {
                let dur = try await asset.load(.duration)
                if dur.seconds.isFinite && dur.seconds > 0 {
                    durationSeconds = dur.seconds
                }
                let items = try await asset.load(.commonMetadata)
                for item in items {
                    switch item.commonKey {
                    case .commonKeyTitle:
                        title = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines)
                    case .commonKeyArtist:
                        artist = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines)
                    case .commonKeyAlbumName:
                        album = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines)
                    case .commonKeyType:
                        genre = (try? await item.load(.stringValue))?.trimmingCharacters(in: .whitespacesAndNewlines)
                    case .commonKeyArtwork:
                        if artwork == nil,
                           let data = try? await item.load(.dataValue),
                           let img = UIImage(data: data) {
                            artwork = img
                        }
                    default:
                        break
                    }
                }
            } else {
                let dur = asset.duration
                if dur.seconds.isFinite && dur.seconds > 0 {
                    durationSeconds = dur.seconds
                }
                for item in asset.commonMetadata {
                    switch item.commonKey {
                    case .commonKeyTitle:
                        title = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                    case .commonKeyArtist:
                        artist = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                    case .commonKeyAlbumName:
                        album = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                    case .commonKeyType:
                        genre = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                    case .commonKeyArtwork:
                        if artwork == nil,
                           let data = item.dataValue,
                           let img = UIImage(data: data) {
                            artwork = img
                        }
                    default:
                        break
                    }
                }
            }
        } catch {}

        // Smart filename fallback ("Artist - Title") when ID3/MP4 tags are absent
        var resolvedTitle = (title?.isEmpty == false) ? title! : fallbackName
        var resolvedArtist = (artist?.isEmpty == false) ? artist! : "Lokale Musik"

        if title?.isEmpty != false && artist?.isEmpty != false {
            let parts = fallbackName.components(separatedBy: " - ")
            if parts.count >= 2 {
                let maybeArtist = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let maybeTitle = parts.dropFirst().joined(separator: " - ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !maybeArtist.isEmpty && !maybeTitle.isEmpty {
                    resolvedArtist = maybeArtist
                    resolvedTitle = maybeTitle
                }
            }
        }

        let cleanAlbum = (album?.isEmpty == false) ? album : nil
        let cleanGenre = (genre?.isEmpty == false) ? genre : nil
        return ExtractedAudioMetadata(
            title: resolvedTitle,
            artist: resolvedArtist,
            album: cleanAlbum,
            genre: cleanGenre,
            durationSeconds: durationSeconds,
            artwork: artwork
        )
    }
}
