import SwiftUI
import UIKit

// MARK: - Translucent Liquid Glass Modal Scaffold (matching "Neuer Ordner" Dialog Style)

private final class ClearHostingBackgroundView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        superview?.backgroundColor = .clear
        superview?.superview?.backgroundColor = .clear
    }
}

private struct ClearModalBackgroundBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = ClearHostingBackgroundView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        uiView.superview?.backgroundColor = .clear
        uiView.superview?.superview?.backgroundColor = .clear
    }
}

private struct PortTranslucentDialogContainer<Content: View>: View {
    public let canDismissOnBackdrop: Bool
    public let onDismiss: () -> Void
    @ViewBuilder public let content: () -> Content

    @State private var appeared: Bool = false

    var body: some View {
        ZStack {
            Color.black.opacity(appeared ? 0.45 : 0.0)
                .ignoresSafeArea()
                .onTapGesture {
                    guard canDismissOnBackdrop else { return }
                    dismissWithAnimation()
                }

            VStack(spacing: 0) {
                content()
            }
            .padding(20)
            .frame(maxWidth: 344)
            .portLiquidGlassRoundedRect(cornerRadius: 28, interactive: false)
            .padding(.horizontal, 24)
            .scaleEffect(appeared ? 1.0 : 0.94)
            .opacity(appeared ? 1.0 : 0.0)
        }
        .background(ClearModalBackgroundBridge())
        .preferredColorScheme(.dark)
        .onAppear {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                appeared = true
            }
        }
    }

    private func dismissWithAnimation() {
        withAnimation(.easeOut(duration: 0.14)) {
            appeared = false
        }
        onDismiss()
    }
}

private struct TranslucentDialogInputModifier: ViewModifier {
    var cornerRadius: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(Color.white.opacity(0.11))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
            )
    }
}

public extension View {
    @ViewBuilder
    func portTranslucentPlaylistCover<ModalContent: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> ModalContent
    ) -> some View {
        self.fullScreenCover(isPresented: isPresented) {
            if #available(iOS 16.4, *) {
                content()
                    .presentationBackground(.clear)
            } else {
                content()
            }
        }
        .transaction { tx in
            tx.disablesAnimations = true
        }
    }
}

// MARK: - Create Playlist Dialog ("Neue Playlist")
public struct CreatePlaylistSheet: View {
    public let serverURL: String
    public var onCreated: (DiscoveryPlaylist) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String = ""
    @State private var description: String = ""
    @State private var isCreating: Bool = false
    @State private var errorText: String? = nil
    @FocusState private var titleFocused: Bool

    public init(serverURL: String, onCreated: @escaping (DiscoveryPlaylist) -> Void) {
        self.serverURL = serverURL
        self.onCreated = onCreated
    }

    private var canSubmit: Bool {
        !isCreating && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        PortTranslucentDialogContainer(
            canDismissOnBackdrop: !isCreating,
            onDismiss: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Neue Playlist")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)

                    Text("Name und optionale Beschreibung für die neue Playlist eingeben.")
                        .font(.system(size: 14))
                        .foregroundColor(Color.white.opacity(0.68))
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(spacing: 10) {
                    TextField("Playlist-Name", text: $title)
                        .font(.system(size: 15))
                        .foregroundColor(.white)
                        .focused($titleFocused)
                        .submitLabel(.next)
                        .modifier(TranslucentDialogInputModifier(cornerRadius: 20))

                    TextField("Beschreibung (optional)", text: $description, axis: .vertical)
                        .lineLimit(2...4)
                        .font(.system(size: 14))
                        .foregroundColor(.white)
                        .modifier(TranslucentDialogInputModifier(cornerRadius: 16))
                }

                if let err = errorText {
                    Text(err)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(hex: "#fca5a5"))
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 10) {
                    Button(action: { dismiss() }) {
                        Text("Abbrechen")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(isCreating)

                    Button(action: {
                        Task { await submit() }
                    }) {
                        HStack(spacing: 6) {
                            if isCreating {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.85)
                            }
                            Text(isCreating ? "Lädt..." : "Erstellen")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .foregroundColor(canSubmit ? .white : Color.white.opacity(0.45))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(canSubmit ? Color.white.opacity(0.24) : Color.white.opacity(0.08))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(!canSubmit)
                }
                .padding(.top, 2)
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                titleFocused = true
            }
        }
    }

    private func submit() async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isCreating = true
        errorText = nil
        let token = SessionManager.shared.currentToken

        if let created = await MusicService.shared.createPlaylist(
            title: trimmed,
            description: description,
            serverURL: serverURL,
            token: token
        ) {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            await MainActor.run {
                isCreating = false
                onCreated(created)
                dismiss()
            }
        } else {
            await MainActor.run {
                isCreating = false
                errorText = "Playlist konnte nicht erstellt werden. Bitte Anmeldung prüfen."
            }
        }
    }
}

// MARK: - Import Playlist Dialog ("Playlist importieren")
public struct ImportPlaylistSheet: View {
    public let serverURL: String
    public var onImported: (DiscoveryPlaylist) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var inputUrl: String = ""
    @State private var customTitle: String = ""
    @State private var isLoadingPreview: Bool = false
    @State private var isImporting: Bool = false
    @State private var importProgress: Double = 0
    @State private var preview: PlaylistImportPreview? = nil
    @State private var errorText: String? = nil
    @FocusState private var urlFocused: Bool

    public init(serverURL: String, onImported: @escaping (DiscoveryPlaylist) -> Void) {
        self.serverURL = serverURL
        self.onImported = onImported
    }

    private var hasUrl: Bool {
        !inputUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var body: some View {
        PortTranslucentDialogContainer(
            canDismissOnBackdrop: !isImporting,
            onDismiss: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Playlist importieren")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)

                    Text("Link von Spotify, Apple Music, Deezer, YouTube Music oder SoundCloud einfügen.")
                        .font(.system(size: 13.5))
                        .foregroundColor(Color.white.opacity(0.68))
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    TextField("https://open.spotify.com/playlist/...", text: $inputUrl)
                        .font(.system(size: 14))
                        .foregroundColor(.white)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .focused($urlFocused)
                        .submitLabel(.go)
                        .onSubmit {
                            if hasUrl && !isLoadingPreview {
                                Task { await loadPreview() }
                            }
                        }

                    Button(action: pasteFromClipboard) {
                        Text("Einfügen")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.15))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(PlainButtonStyle())
                }
                .modifier(TranslucentDialogInputModifier(cornerRadius: 20))

                if let err = errorText {
                    Text(err)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(hex: "#fca5a5"))
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let prev = preview {
                    ScrollView(showsIndicators: false) {
                        previewCard(prev)
                    }
                    .frame(maxHeight: 240)
                }

                HStack(spacing: 10) {
                    Button(action: { dismiss() }) {
                        Text("Schließen")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.14))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(isImporting)

                    if let prev = preview, !prev.tracks.isEmpty {
                        Button(action: {
                            Task { await performImport(prev) }
                        }) {
                            HStack(spacing: 6) {
                                if isImporting {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(0.85)
                                }
                                Text(isImporting ? "Importiert..." : "Importieren")
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.26))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(PlainButtonStyle())
                        .disabled(isImporting)
                    } else {
                        Button(action: {
                            Task { await loadPreview() }
                        }) {
                            HStack(spacing: 6) {
                                if isLoadingPreview {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(0.85)
                                }
                                Text(isLoadingPreview ? "Lädt..." : "Laden")
                                    .font(.system(size: 15, weight: .semibold))
                            }
                            .foregroundColor(hasUrl && !isLoadingPreview ? .white : Color.white.opacity(0.45))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(hasUrl && !isLoadingPreview ? Color.white.opacity(0.24) : Color.white.opacity(0.08))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(PlainButtonStyle())
                        .disabled(isLoadingPreview || !hasUrl)
                    }
                }
                .padding(.top, 2)
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                urlFocused = true
            }
        }
    }

    private func previewCard(_ prev: PlaylistImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 56, height: 56)

                    PortCachedAsyncImage(url: resolveCoverURL(prev.playlistCover, serverURL: serverURL)) { img in
                        img
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: 56, height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } placeholder: {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 22))
                            .foregroundColor(Color.white.opacity(0.40))
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(prev.playlistName)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                    Text("\(prev.trackCount) Songs gefunden")
                        .font(.system(size: 12.5))
                        .foregroundColor(Color.white.opacity(0.68))
                    if let owner = prev.playlistOwner, !owner.isEmpty {
                        Text("von \(owner)")
                            .font(.system(size: 11.5))
                            .foregroundColor(Color.white.opacity(0.48))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }

            TextField("Ziel-Playlistname", text: $customTitle)
                .font(.system(size: 14))
                .foregroundColor(.white)
                .modifier(TranslucentDialogInputModifier(cornerRadius: 14))

            if isImporting {
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: importProgress)
                        .tint(.white)
                    Text("Songs werden gespeichert (\(Int(importProgress * 100))%)...")
                        .font(.system(size: 12))
                        .foregroundColor(Color.white.opacity(0.65))
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 0.6)
        )
    }

    private func pasteFromClipboard() {
        if let str = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !str.isEmpty {
            inputUrl = str
            Task { await loadPreview() }
        }
    }

    private func loadPreview() async {
        let trimmed = inputUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isLoadingPreview = true
        errorText = nil
        preview = nil
        let token = SessionManager.shared.currentToken

        let res = await MusicService.shared.previewImportPlaylist(url: trimmed, serverURL: serverURL, token: token)
        await MainActor.run {
            self.isLoadingPreview = false
            if let p = res.preview {
                self.preview = p
                self.customTitle = p.playlistName
            } else {
                self.errorText = res.error ?? "Vorschau fehlgeschlagen."
            }
        }
    }

    private func performImport(_ prev: PlaylistImportPreview) async {
        isImporting = true
        importProgress = 0
        errorText = nil
        let token = SessionManager.shared.currentToken
        let finalTitle = customTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? prev.playlistName
            : customTitle.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let created = await MusicService.shared.createPlaylist(
            title: finalTitle,
            description: "Importiert von \(inputUrl)",
            serverURL: serverURL,
            token: token
        ) else {
            await MainActor.run {
                isImporting = false
                errorText = "Ziel-Playlist konnte nicht erstellt werden."
            }
            return
        }

        let convertedTracks = prev.tracks.map { $0.toTrack() }
        let total = max(convertedTracks.count, 1)
        for (idx, tr) in convertedTracks.enumerated() {
            _ = await MusicService.shared.addTrackToPlaylist(
                playlistId: created.id,
                track: tr,
                serverURL: serverURL,
                token: token
            )
            await MainActor.run {
                self.importProgress = Double(idx + 1) / Double(total)
            }
        }

        let enriched = DiscoveryPlaylist(
            id: created.id,
            title: created.title,
            cover: prev.playlistCover ?? created.cover,
            nbTracks: convertedTracks.count,
            user: created.user
        )
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        await MainActor.run {
            isImporting = false
            onImported(enriched)
            dismiss()
        }
    }
}

// MARK: - Add Track To Playlist Dialog ("Zu Playlist hinzufügen")
private struct AddToPlaylistScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

public struct AddToPlaylistSheet: View {
    public let track: Track
    public let serverURL: String
    public var excludedPlaylistId: String? = nil

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var offlineManager = OfflineDownloadManager.shared
    @State private var playlists: [DiscoveryPlaylist] = []
    @State private var isLoading: Bool = true
    @State private var addingPlaylistId: String? = nil
    @State private var showNewPlaylistField: Bool = false
    @State private var newPlaylistTitle: String = ""
    @State private var isCreatingAndAdding: Bool = false
    @State private var errorText: String? = nil
    @State private var searchQuery: String = ""
    @State private var showSearchBar: Bool = false
    @FocusState private var searchFocused: Bool

    public init(track: Track, serverURL: String, excludedPlaylistId: String? = nil) {
        self.track = track
        self.serverURL = serverURL
        self.excludedPlaylistId = excludedPlaylistId
    }

    private var isBusy: Bool {
        addingPlaylistId != nil || isCreatingAndAdding
    }

    private var filteredPlaylists: [DiscoveryPlaylist] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return playlists }
        return playlists.filter { $0.title.lowercased().contains(q) }
    }

    public var body: some View {
        PortTranslucentDialogContainer(
            canDismissOnBackdrop: !isBusy,
            onDismiss: { dismiss() }
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    let localCov = offlineManager.localCoverFileURL(for: track.id)
                    let resolvedCov = localCov ?? resolveCoverURL(track.coverUrl, serverURL: serverURL)
                    PortCachedAsyncImage(url: resolvedCov) { img in
                        img.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.10))
                            .overlay(
                                Image(systemName: "music.note")
                                    .font(.system(size: 16))
                                    .foregroundColor(Color.white.opacity(0.45))
                            )
                    }
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Zu Playlist hinzufügen")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(.white)
                        Text("\(track.title) · \(track.artist)")
                            .font(.system(size: 13))
                            .foregroundColor(Color.white.opacity(0.65))
                            .lineLimit(1)
                    }
                }

                if showNewPlaylistField {
                    VStack(spacing: 10) {
                        TextField("Name der neuen Playlist", text: $newPlaylistTitle)
                            .font(.system(size: 15))
                            .foregroundColor(.white)
                            .submitLabel(.done)
                            .onSubmit {
                                Task { await createAndAdd() }
                            }
                            .modifier(TranslucentDialogInputModifier(cornerRadius: 18))

                        HStack(spacing: 8) {
                            Button(action: {
                                showNewPlaylistField = false
                                newPlaylistTitle = ""
                                errorText = nil
                            }) {
                                Text("Zurück")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.white.opacity(0.12))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(PlainButtonStyle())
                            .disabled(isCreatingAndAdding)

                            Button(action: {
                                Task { await createAndAdd() }
                            }) {
                                HStack(spacing: 6) {
                                    if isCreatingAndAdding {
                                        ProgressView()
                                            .tint(.white)
                                            .scaleEffect(0.8)
                                    }
                                    Text(isCreatingAndAdding ? "Lädt..." : "Erstellen & Hinzufügen")
                                        .font(.system(size: 14, weight: .semibold))
                                        .lineLimit(1)
                                }
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(
                                    newPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreatingAndAdding
                                        ? Color.white.opacity(0.08)
                                        : Color.white.opacity(0.24)
                                )
                                .clipShape(Capsule())
                            }
                            .buttonStyle(PlainButtonStyle())
                            .disabled(newPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreatingAndAdding)
                        }
                    }
                } else {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showNewPlaylistField = true
                        errorText = nil
                    }) {
                        HStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.white.opacity(0.14))
                                    .frame(width: 36, height: 36)
                                Image(systemName: "plus")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            Text("Neue Playlist erstellen")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(isBusy)

                    if isLoading {
                        HStack(spacing: 10) {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.85)
                            Text("Playlists werden geladen...")
                                .font(.system(size: 13))
                                .foregroundColor(Color.white.opacity(0.65))
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 18)
                    } else if playlists.isEmpty {
                        Text("Keine weiteren Playlists gefunden.")
                            .font(.system(size: 13))
                            .foregroundColor(Color.white.opacity(0.55))
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 14)
                    } else {
                        if showSearchBar || !searchQuery.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundColor(Color.white.opacity(0.48))

                                TextField("In Playlists suchen...", text: $searchQuery)
                                    .font(.system(size: 14.5))
                                    .foregroundColor(.white)
                                    .autocorrectionDisabled()
                                    .focused($searchFocused)

                                Button(action: {
                                    if !searchQuery.isEmpty {
                                        searchQuery = ""
                                    } else {
                                        searchFocused = false
                                        withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                                            showSearchBar = false
                                        }
                                    }
                                }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 15))
                                        .foregroundColor(Color.white.opacity(0.45))
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(Color.white.opacity(0.11))
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(Color.white.opacity(0.10), lineWidth: 0.6)
                            )
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if filteredPlaylists.isEmpty {
                            Text("Keine passenden Playlists gefunden.")
                                .font(.system(size: 13))
                                .foregroundColor(Color.white.opacity(0.55))
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.vertical, 14)
                        } else {
                            playlistScrollView
                        }
                    }
                }

                if let err = errorText {
                    Text(err)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Color(hex: "#fca5a5"))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button(action: { dismiss() }) {
                    Text("Abbrechen")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.white.opacity(0.14))
                        .clipShape(Capsule())
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(isBusy)
            }
        }
        .task {
            await loadPlaylists()
        }
    }

    @ViewBuilder
    private var playlistScrollView: some View {
        let baseScroll = ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 6) {
                GeometryReader { geo in
                    Color.clear
                        .preference(
                            key: AddToPlaylistScrollOffsetKey.self,
                            value: geo.frame(in: .named("addToPlaylistScroll")).minY
                        )
                }
                .frame(height: 0)

                ForEach(filteredPlaylists) { pl in
                    Button(action: {
                        Task { await addToExisting(pl) }
                    }) {
                        HStack(spacing: 11) {
                            let covUrl = resolveCoverURL(pl.cover, serverURL: serverURL)
                            PortCachedAsyncImage(url: covUrl) { img in
                                img.resizable().aspectRatio(contentMode: .fill)
                            } placeholder: {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.white.opacity(0.10))
                                    .overlay(
                                        Image(systemName: "music.note.list")
                                            .font(.system(size: 14))
                                            .foregroundColor(Color.white.opacity(0.45))
                                    )
                            }
                            .frame(width: 38, height: 38)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(pl.title)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                if let count = pl.nbTracks {
                                    Text("\(count) Titel")
                                        .font(.system(size: 12))
                                        .foregroundColor(Color.white.opacity(0.55))
                                }
                            }

                            Spacer()

                            if addingPlaylistId == pl.id {
                                ProgressView()
                                    .tint(.white)
                                    .scaleEffect(0.8)
                            } else {
                                Image(systemName: "plus.circle")
                                    .font(.system(size: 17))
                                    .foregroundColor(Color.white.opacity(0.65))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(isBusy)
                }
            }
        }
        .coordinateSpace(name: "addToPlaylistScroll")
        .onPreferenceChange(AddToPlaylistScrollOffsetKey.self) { minY in
            if !showSearchBar && minY > 26 {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showSearchBar = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                    searchFocused = true
                }
            }
        }
        .frame(maxHeight: 240)

        if #available(iOS 16.4, *) {
            baseScroll.scrollBounceBehavior(.always)
        } else {
            baseScroll
        }
    }

    private func isSystemOrExternalPlaylist(_ pl: DiscoveryPlaylist) -> Bool {
        let lowerTitle = pl.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if pl.id == "liked_songs" || pl.id == "favorites" || pl.id == "_single_" || lowerTitle == "lieblingssongs" {
            return true
        }
        if let excluded = excludedPlaylistId, pl.id == excluded {
            return true
        }
        return pl.id.hasPrefix("apple:") || pl.id.hasPrefix("dz_") || pl.id.hasPrefix("sp_") || pl.id.hasPrefix("pl.")
    }

    private func loadPlaylists() async {
        isLoading = true
        let token = SessionManager.shared.currentToken
        let fetched = await MusicService.shared.fetchPlaylists(serverURL: serverURL, token: token)
        await MainActor.run {
            self.playlists = fetched.filter { !isSystemOrExternalPlaylist($0) }
            self.isLoading = false
        }
    }

    private func addToExisting(_ playlist: DiscoveryPlaylist) async {
        guard !SessionManager.shared.isOfflineMode else {
            errorText = "Im Offline-Modus nicht verfügbar."
            return
        }
        addingPlaylistId = playlist.id
        errorText = nil
        let token = SessionManager.shared.currentToken
        let ok = await MusicService.shared.addTrackToPlaylist(
            playlistId: playlist.id,
            track: track,
            serverURL: serverURL,
            token: token
        )
        await MainActor.run {
            addingPlaylistId = nil
            if ok {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                dismiss()
            } else {
                errorText = "Song konnte nicht zur Playlist hinzugefügt werden."
            }
        }
    }

    private func createAndAdd() async {
        let trimmed = newPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !SessionManager.shared.isOfflineMode else {
            errorText = "Im Offline-Modus nicht verfügbar."
            return
        }
        isCreatingAndAdding = true
        errorText = nil
        let token = SessionManager.shared.currentToken

        guard let created = await MusicService.shared.createPlaylist(
            title: trimmed,
            description: "",
            serverURL: serverURL,
            token: token
        ) else {
            await MainActor.run {
                isCreatingAndAdding = false
                errorText = "Playlist konnte nicht erstellt werden."
            }
            return
        }

        let ok = await MusicService.shared.addTrackToPlaylist(
            playlistId: created.id,
            track: track,
            serverURL: serverURL,
            token: token
        )
        await MainActor.run {
            isCreatingAndAdding = false
            if ok {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                dismiss()
            } else {
                errorText = "Playlist erstellt, aber Titel konnte nicht hinzugefügt werden."
            }
        }
    }
}
