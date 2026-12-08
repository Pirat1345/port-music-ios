import SwiftUI

// MARK: - Server Uploaded Audio Files View (/api/files/audio)
public struct LibraryServerAudioFilesView: View {
    public let serverURL: String
    @Binding public var searchQuery: String

    private enum ServerSortMode: String, CaseIterable {
        case recent = "Standard"
        case title = "Titel"
        case artist = "Interpret"
        case album = "Album"
    }

    @Environment(\.portBottomBarReserveHeight) private var bottomReserveHeight
    @ObservedObject private var player = AudioPlayerManager.shared
    @State private var tracks: [Track] = []
    @State private var isLoading: Bool = true
    @State private var sortMode: ServerSortMode = .recent

    public init(serverURL: String, searchQuery: Binding<String> = .constant("")) {
        self.serverURL = serverURL
        self._searchQuery = searchQuery
    }

    private var filteredTracks: [Track] {
        var list = tracks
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
        let visibleTracks = filteredTracks

        Group {
            if isLoading && tracks.isEmpty {
                VStack(spacing: 12) {
                    ProgressView()
                        .tint(.white)
                    Text("Server-Dateien werden geladen...")
                        .font(.subheadline)
                        .foregroundColor(Color.white.opacity(0.60))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.ignoresSafeArea())
            } else if tracks.isEmpty {
                emptyServerStateView
            } else {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 14) {
                            HStack(spacing: 6) {
                                Image(systemName: "externaldrive.connected.to.line.below")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(Color.white.opacity(0.60))
                                Text("\(tracks.count) Titel · Auf dem Server gespeichert")
                                    .font(.subheadline)
                                    .foregroundColor(Color.white.opacity(0.62))
                                    .lineLimit(1)
                            }

                            if !visibleTracks.isEmpty {
                                playbackActionButtons(tracks: visibleTracks)
                            }
                        }
                        .padding(.top, 4)
                        .padding(.bottom, 6)
                        .listRowBackground(Color.black)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 8, trailing: 20))
                    }

                    if visibleTracks.isEmpty {
                        Section {
                            VStack(spacing: 10) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 32, weight: .medium))
                                    .foregroundColor(Color.white.opacity(0.32))
                                Text("Keine Treffer für \"\(searchQuery)\"")
                                    .font(.headline)
                                    .foregroundColor(.white)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 48)
                            .listRowBackground(Color.black)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        }
                    } else {
                        Section {
                            ForEach(Array(visibleTracks.enumerated()), id: \.element.id) { index, track in
                                TrackRowView(
                                    track: track,
                                    index: index,
                                    contextQueue: visibleTracks,
                                    serverURL: serverURL,
                                    isLiked: FavoritesManager.shared.isFavorite(trackId: track.id),
                                    isDownloaded: false,
                                    showCover: true,
                                    showTrackNumber: false,
                                    useFlatListRowStyle: true
                                )
                                .listRowBackground(Color.black)
                                .listRowSeparatorTint(Color.white.opacity(0.11))
                                .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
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
                .refreshable {
                    await loadFiles()
                }
            }
        }
        .toolbar {
            if !tracks.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sortieren nach", selection: $sortMode) {
                            ForEach(ServerSortMode.allCases, id: \.self) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }

                        Divider()

                        Button {
                            Task { await loadFiles() }
                        } label: {
                            Label("Aktualisieren", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("Optionen für Server-Dateien")
                }
            }
        }
        .task {
            await loadFiles()
        }
    }

    private var emptyServerStateView: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 16) {
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 78, height: 78)
                    Image(systemName: "externaldrive.connected.to.line.below")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundColor(.white.opacity(0.85))
                }
                .padding(.top, 48)

                Text("Keine Server-Dateien")
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)

                Text("Eigene MP3-, FLAC- oder M4A-Dateien, die über das Web-Dashboard auf deinen Port-Music-Server hochgeladen wurden, erscheinen hier.")
                    .font(.subheadline)
                    .foregroundColor(Color.white.opacity(0.60))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                Spacer(minLength: bottomReserveHeight)
            }
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            await loadFiles()
        }
        .background(Color.black.ignoresSafeArea())
    }

    private func playbackActionButtons(tracks: [Track]) -> some View {
        HStack(spacing: 12) {
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                if let first = tracks.first {
                    player.play(track: first, from: tracks, serverURL: serverURL)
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
                    player.play(track: first, from: shuffled, serverURL: serverURL)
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

    private func loadFiles() async {
        isLoading = true
        let token = SessionManager.shared.currentToken
        let items = await MusicService.shared.fetchLocalAudioFiles(serverURL: serverURL, token: token)
        await MainActor.run {
            self.tracks = items
            self.isLoading = false
        }
    }
}
