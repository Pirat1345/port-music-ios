import SwiftUI

// MARK: - On-Device Local Audio Files View (Strictly Isolated From Server & Analytics)
public struct LibraryLocalFilesView: View {
    public let serverURL: String

    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var deviceAudio = DeviceAudioManager.shared

    @State private var searchQuery: String = ""
    @State private var showFileImporter: Bool = false
    @State private var showClearAllAlert: Bool = false
    @State private var importBannerText: String? = nil
    @State private var editingTrack: Track? = nil
    @State private var deleteCandidateTrack: Track? = nil

    public init(serverURL: String) {
        self.serverURL = serverURL
    }

    private var filteredTracks: [Track] {
        let all = deviceAudio.tracks
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.title.lowercased().contains(q)
            || $0.artist.lowercased().contains(q)
            || ($0.album?.lowercased().contains(q) ?? false)
        }
    }

    public var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                // Status- & Abgrenzungs-Leiste + Import-Button
                HStack(spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "iphone")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.75))
                        Text(deviceAudio.count == 0
                             ? "Nur auf diesem Gerät · Kein Server-Sync"
                             : "\(deviceAudio.count) \(deviceAudio.count == 1 ? "Titel" : "Titel") · \(deviceAudio.formattedTotalStorage()) · Nur lokal")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color.white.opacity(0.65))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.07))
                    .clipShape(Capsule())

                    Spacer()

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showFileImporter = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .bold))
                            Text("Hinzufügen")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundColor(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.white)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                if deviceAudio.isImporting {
                    HStack(spacing: 10) {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(0.85)
                        Text("Audiodateien werden importiert...")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Color.white.opacity(0.80))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                } else if let banner = importBannerText {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundColor(Color(hex: "#30d158"))
                        Text(banner)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white)
                        Spacer()
                        Button {
                            importBannerText = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(Color.white.opacity(0.50))
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                // Suchleiste
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14))
                        .foregroundColor(Color.white.opacity(0.40))
                    TextField("Handy-Musik durchsuchen...", text: $searchQuery)
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                        .autocorrectionDisabled()
                    if !searchQuery.isEmpty {
                        Button(action: { searchQuery = "" }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundColor(Color.white.opacity(0.40))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.12), lineWidth: 1))

                if !filteredTracks.isEmpty {
                    HStack(spacing: 12) {
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            if let first = filteredTracks.first {
                                player.play(
                                    track: first,
                                    from: filteredTracks,
                                    serverURL: serverURL,
                                    sourceContext: "device_local",
                                    queueId: "device-local"
                                )
                            }
                        }) {
                            HStack(spacing: 7) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 13, weight: .bold))
                                Text("Abspielen")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.white)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(PlainButtonStyle())

                        Button(action: {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            let shuffled = filteredTracks.shuffled()
                            if let first = shuffled.first {
                                player.play(
                                    track: first,
                                    from: shuffled,
                                    serverURL: serverURL,
                                    sourceContext: "device_local",
                                    queueId: "device-local"
                                )
                            }
                        }) {
                            HStack(spacing: 7) {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 13, weight: .bold))
                                Text("Zufallswiedergabe")
                                    .font(.system(size: 14, weight: .semibold))
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.white.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
                            )
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }

                if filteredTracks.isEmpty {
                    VStack(spacing: 14) {
                        Image(systemName: deviceAudio.count == 0 ? "music.note.house.fill" : "magnifyingglass")
                            .font(.system(size: 40))
                            .foregroundColor(Color.white.opacity(0.30))

                        Text(deviceAudio.count == 0 ? "Noch keine lokale Handy-Musik" : "Keine Treffer")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.85))

                        Text(deviceAudio.count == 0
                             ? "Lade MP3-, M4A-, FLAC- oder WAV-Dateien direkt aus der Dateien-App in Port Music. Diese Dateien bleiben strikt auf deinem iPhone – ohne Server-Sync und ohne Hörverlauf."
                             : "Für \"\(searchQuery)\" wurden keine lokalen Dateien gefunden.")
                            .font(.system(size: 13))
                            .foregroundColor(Color.white.opacity(0.50))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 16)

                        if deviceAudio.count == 0 {
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                showFileImporter = true
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "folder.badge.plus")
                                        .font(.system(size: 14, weight: .semibold))
                                    Text("Audiodateien vom iPhone laden")
                                        .font(.system(size: 14, weight: .semibold))
                                }
                                .foregroundColor(.black)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 12)
                                .background(Color.white)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(PlainButtonStyle())
                            .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 44)
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(filteredTracks.enumerated()), id: \.element.id) { index, track in
                            TrackRowView(
                                track: track,
                                index: index,
                                contextQueue: filteredTracks,
                                serverURL: serverURL,
                                isLiked: false,
                                isDownloaded: false,
                                showCover: true,
                                showTrackNumber: false,
                                sourceContext: "device_local",
                                queueId: "device-local",
                                onEditLocalMetadata: { target in
                                    editingTrack = target
                                },
                                onDeleteLocalTrack: { target in
                                    deleteCandidateTrack = target
                                }
                            )
                        }
                    }
                }

                Spacer(minLength: 120)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showFileImporter = true
                } label: {
                    Image(systemName: "plus")
                }

                if deviceAudio.count > 0 {
                    Menu {
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Audiodateien importieren", systemImage: "folder.badge.plus")
                        }

                        Divider()

                        Button(role: .destructive) {
                            showClearAllAlert = true
                        } label: {
                            Label("Alle lokalen Dateien löschen", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: DeviceAudioManager.supportedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            handleFileImport(result)
        }
        .sheet(item: $editingTrack) { track in
            DeviceAudioEditMetadataSheet(track: track) { title, artist, album in
                if let updated = deviceAudio.updateMetadata(trackId: track.id, title: title, artist: artist, album: album) {
                    player.refreshTrackMetadata(updated)
                }
            }
        }
        .alert("Lokale Datei löschen?", isPresented: Binding(
            get: { deleteCandidateTrack != nil },
            set: { if !$0 { deleteCandidateTrack = nil } }
        )) {
            Button("Abbrechen", role: .cancel) { deleteCandidateTrack = nil }
            Button("Löschen", role: .destructive) {
                if let target = deleteCandidateTrack {
                    if player.currentTrack?.id == target.id {
                        player.pause()
                    }
                    deviceAudio.removeTrack(trackId: target.id)
                }
                deleteCandidateTrack = nil
            }
        } message: {
            Text("Die importierte Kopie von \"\(deleteCandidateTrack?.title ?? "")\" wird aus Port Music entfernt. Deine Originaldatei in der Dateien-App bleibt unverändert.")
        }
        .alert("Alle lokalen Dateien entfernen?", isPresented: $showClearAllAlert) {
            Button("Abbrechen", role: .cancel) {}
            Button("Alle löschen", role: .destructive) {
                if player.currentTrack?.isDeviceLocal == true {
                    player.pause()
                }
                deviceAudio.removeAllTracks()
            }
        } message: {
            Text("Alle \(deviceAudio.count) importierten Audiodateien werden aus Port Music gelöscht. Originale in der Dateien-App bleiben erhalten.")
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            Task {
                let summary = await deviceAudio.importAudioFiles(from: urls)
                await MainActor.run {
                    var parts: [String] = []
                    if summary.importedCount > 0 {
                        parts.append("\(summary.importedCount) \(summary.importedCount == 1 ? "Titel" : "Titel") importiert")
                    }
                    if summary.duplicateCount > 0 {
                        parts.append("\(summary.duplicateCount) \(summary.duplicateCount == 1 ? "Duplikat" : "Duplikate") übersprungen")
                    }
                    if summary.failedCount > 0 && summary.importedCount == 0 {
                        parts.append("\(summary.failedCount) fehlgeschlagen")
                    }
                    if !parts.isEmpty {
                        importBannerText = parts.joined(separator: " · ")
                    }
                }
            }
        case .failure:
            break
        }
    }
}

private struct DeviceAudioEditMetadataSheet: View {
    let track: Track
    let onSave: (String, String, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var artist: String
    @State private var album: String

    init(track: Track, onSave: @escaping (String, String, String?) -> Void) {
        self.track = track
        self.onSave = onSave
        self._title = State(initialValue: track.title)
        self._artist = State(initialValue: track.artist)
        self._album = State(initialValue: track.album ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(header: Text("Metadaten (nur lokal)")) {
                    TextField("Titel", text: $title)
                    TextField("Interpret", text: $artist)
                    TextField("Album (optional)", text: $album)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Titel bearbeiten")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Sichern") {
                        onSave(title, artist, album.isEmpty ? nil : album)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
