import SwiftUI

// MARK: - On-Device Local Audio Files View (Strictly Isolated From Server & Analytics)
public struct LibraryLocalFilesView: View {
    public let serverURL: String
    @Binding public var searchQuery: String

    private enum LocalSortMode: String, CaseIterable {
        case recent = "Zuletzt hinzugefügt"
        case title = "Titel"
        case artist = "Interpret"
        case album = "Album"
    }

    @Environment(\.portBottomBarReserveHeight) private var bottomReserveHeight
    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var deviceAudio = DeviceAudioManager.shared

    @State private var sortMode: LocalSortMode = .recent
    @State private var showFileImporter: Bool = false
    @State private var showClearAllAlert: Bool = false
    @State private var importBannerText: String? = nil
    @State private var editingTrack: Track? = nil
    @State private var deleteCandidateTrack: Track? = nil

    public init(serverURL: String, searchQuery: Binding<String> = .constant("")) {
        self.serverURL = serverURL
        self._searchQuery = searchQuery
    }

    private var filteredTracks: [Track] {
        var list = deviceAudio.tracks
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            list = list.filter {
                $0.title.lowercased().contains(q)
                || $0.artist.lowercased().contains(q)
                || ($0.album?.lowercased().contains(q) ?? false)
            }
        }
        switch sortMode {
        case .recent:
            break
        case .title:
            list.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist:
            list.sort { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        case .album:
            list.sort { ($0.album ?? "").localizedCaseInsensitiveCompare($1.album ?? "") == .orderedAscending }
        }
        return list
    }

    public var body: some View {
        let tracks = filteredTracks

        Group {
            if deviceAudio.count == 0 && !deviceAudio.isImporting {
                emptyDeviceStateView
            } else {
                List {
                    // Header-Metadaten & Status (ruhige Typo ohne Debug-Pill, kein doppelter CTA)
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 6) {
                                Image(systemName: "iphone")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(Color.white.opacity(0.60))
                                Text("\(deviceAudio.count) Titel · \(deviceAudio.formattedTotalStorage()) · Nur auf diesem iPhone")
                                    .font(.subheadline)
                                    .foregroundColor(Color.white.opacity(0.62))
                                    .lineLimit(1)
                            }

                            if deviceAudio.isImporting {
                                HStack(spacing: 10) {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                        .scaleEffect(0.85)
                                    Text("Audiodateien werden importiert...")
                                        .font(.subheadline)
                                        .foregroundColor(Color.white.opacity(0.85))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.white.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            } else if let banner = importBannerText {
                                HStack(spacing: 8) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 14))
                                        .foregroundColor(Color(hex: "#30d158"))
                                    Text(banner)
                                        .font(.subheadline)
                                        .foregroundColor(.white)
                                    Spacer()
                                    Button {
                                        withAnimation(.spring(response: 0.28, dampingFraction: 1.0)) {
                                            importBannerText = nil
                                        }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 12, weight: .bold))
                                            .foregroundColor(Color.white.opacity(0.55))
                                            .frame(width: 28, height: 28)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                    .accessibilityLabel("Hinweis schließen")
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.08))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }

                            if !tracks.isEmpty {
                                playbackActionButtons(tracks: tracks)
                            }
                        }
                        .padding(.top, 4)
                        .padding(.bottom, 6)
                        .listRowBackground(Color.black)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))
                    }

                    if tracks.isEmpty {
                        Section {
                            VStack(spacing: 10) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 32, weight: .medium))
                                    .foregroundColor(Color.white.opacity(0.32))
                                Text("Keine Treffer für \"\(searchQuery)\"")
                                    .font(.headline)
                                    .foregroundColor(.white)
                                Text("Prüfe die Schreibweise oder lade weitere Titel über + hinzu.")
                                    .font(.subheadline)
                                    .foregroundColor(Color.white.opacity(0.55))
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                            .listRowBackground(Color.black)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        }
                    } else {
                        Section {
                            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                                TrackRowView(
                                    track: track,
                                    index: index,
                                    contextQueue: tracks,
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
                                    },
                                    useFlatListRowStyle: true
                                )
                                .listRowBackground(Color.black)
                                .listRowSeparatorTint(Color.white.opacity(0.11))
                                .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        deleteCandidateTrack = track
                                    } label: {
                                        Label("Löschen", systemImage: "trash")
                                    }
                                    Button {
                                        editingTrack = track
                                    } label: {
                                        Label("Bearbeiten", systemImage: "pencil")
                                    }
                                    .tint(Color(white: 0.28))
                                }
                            }
                        }
                    }

                    Section {
                        Color.clear
                            .frame(height: bottomReserveHeight)
                            .listRowBackground(Color.black)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets())
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .background(Color.black.ignoresSafeArea())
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
                .accessibilityLabel("Audiodateien hinzufügen")

                Menu {
                    Picker("Sortieren nach", selection: $sortMode) {
                        ForEach(LocalSortMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    Divider()

                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Dateien oder Ordner importieren", systemImage: "folder.badge.plus")
                    }

                    if deviceAudio.count > 0 {
                        Divider()

                        Button(role: .destructive) {
                            showClearAllAlert = true
                        } label: {
                            Label("Alle lokalen Dateien löschen", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Optionen für lokale Dateien")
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

    private var emptyDeviceStateView: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 78, height: 78)
                    Image(systemName: "iphone")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                }
                .padding(.top, 48)

                Text("Noch keine Handy-Musik")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)

                Text("Importiere MP3-, M4A-, FLAC- oder WAV-Dateien direkt vom iPhone. Diese Musik bleibt strikt auf deinem Gerät – ohne Server-Sync und ohne Hörverlauf.")
                    .font(.subheadline)
                    .foregroundColor(Color.white.opacity(0.60))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    showFileImporter = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 15, weight: .semibold))
                        Text("Dateien vom iPhone laden")
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 13)
                    .background(Color.white)
                    .clipShape(Capsule())
                }
                .buttonStyle(PortTactileButtonStyle(pressedScale: 0.97))
                .padding(.top, 6)

                Spacer(minLength: bottomReserveHeight)
            }
            .frame(maxWidth: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
    }

    private func playbackActionButtons(tracks: [Track]) -> some View {
        HStack(spacing: 12) {
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                if let first = tracks.first {
                    player.play(
                        track: first,
                        from: tracks,
                        serverURL: serverURL,
                        sourceContext: "device_local",
                        queueId: "device-local"
                    )
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 14, weight: .bold))
                    Text("Abspielen")
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundColor(.black)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(PortTactileButtonStyle(pressedScale: 0.97))

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                let shuffled = tracks.shuffled()
                if let first = shuffled.first {
                    player.play(
                        track: first,
                        from: shuffled,
                        serverURL: serverURL,
                        sourceContext: "device_local",
                        queueId: "device-local"
                    )
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 14, weight: .bold))
                    Text("Zufallswiedergabe")
                        .font(.system(size: 15, weight: .semibold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(Color.white.opacity(0.11))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
            }
            .buttonStyle(PortTactileButtonStyle(pressedScale: 0.97))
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
                        parts.append("\(summary.importedCount) Titel importiert")
                    }
                    if summary.duplicateCount > 0 {
                        parts.append("\(summary.duplicateCount) \(summary.duplicateCount == 1 ? "Duplikat" : "Duplikate") übersprungen")
                    }
                    if summary.failedCount > 0 && summary.importedCount == 0 {
                        parts.append("\(summary.failedCount) fehlgeschlagen")
                    }
                    if !parts.isEmpty {
                        withAnimation(.spring(response: 0.30, dampingFraction: 1.0)) {
                            importBannerText = parts.joined(separator: " · ")
                        }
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
