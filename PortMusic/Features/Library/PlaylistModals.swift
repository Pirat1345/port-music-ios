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
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
            onDismiss()
        }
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
    func portAddToPlaylistSheetPresentation() -> some View {
        if #available(iOS 16.4, *) {
            self
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
                .presentationBackground(Color(red: 0.08, green: 0.08, blue: 0.095))
                .preferredColorScheme(.dark)
        } else {
            self
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .preferredColorScheme(.dark)
        }
    }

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
    /// Speichert fuer jede Playlist, die diesen Song bereits enthaelt, die exakte Track-ID fuer sauberes Entfernen.
    @State private var containingTrackIdByPlaylist: [String: String] = [:]
    @State private var isLoading: Bool = true
    @State private var busyPlaylistId: String? = nil
    @State private var showNewPlaylistField: Bool = false
    @State private var newPlaylistTitle: String = ""
    @State private var isCreatingAndAdding: Bool = false
    @State private var errorText: String? = nil
    @State private var searchQuery: String = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var newPlaylistFocused: Bool

    public init(track: Track, serverURL: String, excludedPlaylistId: String? = nil) {
        self.track = track
        self.serverURL = serverURL
        self.excludedPlaylistId = excludedPlaylistId
    }

    private var isBusy: Bool {
        busyPlaylistId != nil || isCreatingAndAdding
    }

    private var filteredPlaylists: [DiscoveryPlaylist] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return playlists }
        return playlists.filter { $0.title.lowercased().contains(q) }
    }

    private var sortedFilteredPlaylists: [DiscoveryPlaylist] {
        // Playlists, in denen der Song bereits enthalten ist, dezent oben anzeigen
        filteredPlaylists.enumerated().sorted { lhs, rhs in
            let lIn = containingTrackIdByPlaylist[lhs.element.id] != nil
            let rIn = containingTrackIdByPlaylist[rhs.element.id] != nil
            if lIn != rIn { return lIn && !rIn }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.08, green: 0.08, blue: 0.095)
                    .ignoresSafeArea()

                VStack(spacing: 12) {
                    // Kompakter Song-Header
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
                            Text(track.title)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Text(track.artist)
                                .font(.system(size: 13))
                                .foregroundColor(Color.white.opacity(0.58))
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)

                    if showNewPlaylistField {
                        newPlaylistComposer
                            .padding(.horizontal, 16)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    } else {
                        // Immer sichtbare Suchleiste + "Neue Playlist"
                        VStack(spacing: 10) {
                            if !playlists.isEmpty {
                                HStack(spacing: 8) {
                                    Image(systemName: "magnifyingglass")
                                        .font(.system(size: 14, weight: .medium))
                                        .foregroundColor(Color.white.opacity(0.48))

                                    TextField("Playlists suchen...", text: $searchQuery)
                                        .font(.system(size: 15))
                                        .foregroundColor(.white)
                                        .autocorrectionDisabled()
                                        .focused($searchFocused)

                                    if !searchQuery.isEmpty {
                                        Button {
                                            searchQuery = ""
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 16))
                                                .foregroundColor(Color.white.opacity(0.45))
                                        }
                                        .buttonStyle(PlainButtonStyle())
                                    }
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 40)
                                .background(Color.white.opacity(0.10))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }

                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                    showNewPlaylistField = true
                                    errorText = nil
                                }
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                    newPlaylistFocused = true
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Color.white.opacity(0.12))
                                            .frame(width: 44, height: 44)
                                        Image(systemName: "plus")
                                            .font(.system(size: 18, weight: .semibold))
                                            .foregroundColor(.white)
                                    }
                                    Text("Neue Playlist erstellen")
                                        .font(.system(size: 15.5, weight: .semibold))
                                        .foregroundColor(.white)
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.06))
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .buttonStyle(PlainButtonStyle())
                            .disabled(isBusy)
                        }
                        .padding(.horizontal, 16)
                    }

                    if let err = errorText {
                        Text(err)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(Color(hex: "#fca5a5"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                    }

                    // Playlist-Liste
                    if isLoading {
                        VStack(spacing: 10) {
                            Spacer()
                            ProgressView()
                                .tint(.white)
                            Text("Playlists werden geladen...")
                                .font(.system(size: 13.5))
                                .foregroundColor(Color.white.opacity(0.58))
                            Spacer()
                        }
                    } else if playlists.isEmpty {
                        VStack(spacing: 8) {
                            Spacer()
                            Image(systemName: "music.note.list")
                                .font(.system(size: 28))
                                .foregroundColor(Color.white.opacity(0.32))
                            Text("Noch keine eigenen Playlists.")
                                .font(.system(size: 14))
                                .foregroundColor(Color.white.opacity(0.55))
                            Spacer()
                        }
                    } else if sortedFilteredPlaylists.isEmpty {
                        VStack(spacing: 8) {
                            Spacer()
                            Text("Keine passende Playlist gefunden.")
                                .font(.system(size: 14))
                                .foregroundColor(Color.white.opacity(0.55))
                            Spacer()
                        }
                    } else {
                        ScrollView(showsIndicators: false) {
                            LazyVStack(spacing: 8) {
                                ForEach(sortedFilteredPlaylists) { pl in
                                    playlistRow(pl)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 20)
                        }
                    }
                }
            }
            .navigationTitle("Zu Playlist hinzufügen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Abbrechen") {
                        dismiss()
                    }
                    .foregroundColor(Color.white.opacity(0.75))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") {
                        dismiss()
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                }
            }
            .task {
                await loadPlaylists()
            }
        }
        .preferredColorScheme(.dark)
    }

    private var newPlaylistComposer: some View {
        VStack(spacing: 10) {
            TextField("Name der neuen Playlist", text: $newPlaylistTitle)
                .font(.system(size: 15.5))
                .foregroundColor(.white)
                .focused($newPlaylistFocused)
                .submitLabel(.done)
                .onSubmit {
                    Task { await createAndAdd() }
                }
                .modifier(TranslucentDialogInputModifier(cornerRadius: 14))

            HStack(spacing: 10) {
                Button {
                    newPlaylistFocused = false
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                        showNewPlaylistField = false
                        newPlaylistTitle = ""
                        errorText = nil
                    }
                } label: {
                    Text("Zurück")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.white.opacity(0.11))
                        .clipShape(Capsule())
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(isCreatingAndAdding)

                Button {
                    Task { await createAndAdd() }
                } label: {
                    HStack(spacing: 6) {
                        if isCreatingAndAdding {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.8)
                        }
                        Text(isCreatingAndAdding ? "Lädt..." : "Erstellen & Hinzufügen")
                            .font(.system(size: 14.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        newPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreatingAndAdding
                            ? Color.white.opacity(0.08)
                            : Color(hex: "#30d158").opacity(0.85)
                    )
                    .clipShape(Capsule())
                }
                .buttonStyle(PlainButtonStyle())
                .disabled(newPlaylistTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isCreatingAndAdding)
            }
        }
    }

    private func playlistRow(_ pl: DiscoveryPlaylist) -> some View {
        let isMember = containingTrackIdByPlaylist[pl.id] != nil
        let isRowBusy = (busyPlaylistId == pl.id)

        return Button {
            Task { await toggleTrack(in: pl) }
        } label: {
            HStack(spacing: 12) {
                PlaylistArtworkView(
                    coverUrl: pl.cover,
                    trackCovers: pl.trackCovers,
                    cornerRadius: 10,
                    iconSize: 18,
                    placeholderIcon: "music.note.list",
                    serverURL: serverURL
                )
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    Text(pl.title)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        if let count = pl.nbTracks {
                            Text(count == 1 ? "1 Titel" : "\(count) Titel")
                                .font(.system(size: 12.5))
                                .foregroundColor(Color.white.opacity(0.55))
                        }
                        if isMember {
                            Text("· Enthalten")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(Color(hex: "#30d158"))
                        }
                    }
                }

                Spacer()

                if isRowBusy {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.85)
                } else if isMember {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(Color(red: 0.06, green: 0.06, blue: 0.08), Color(hex: "#30d158"))
                } else {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 21))
                        .foregroundColor(Color.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isMember ? Color(hex: "#30d158").opacity(0.10) : Color.white.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isMember ? Color(hex: "#30d158").opacity(0.32) : Color.clear, lineWidth: 0.8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .disabled(isBusy)
        .animation(.spring(response: 0.28, dampingFraction: 0.85), value: isMember)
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

    private static func normalizedTrackId(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["yt_", "apple_", "dz_", "sp_", "search:"] {
            if trimmed.hasPrefix(prefix) {
                return String(trimmed.dropFirst(prefix.count))
            }
        }
        return trimmed
    }

    private func matchingTrackId(in tracks: [DiscoveryTrack]) -> String? {
        let targetRaw = track.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetNorm = Self.normalizedTrackId(track.id)
        let targetTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetArtist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        for candidate in tracks {
            let cid = candidate.id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if cid == targetRaw || (!targetNorm.isEmpty && Self.normalizedTrackId(candidate.id) == targetNorm) {
                return candidate.id
            }
            let cTitle = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let cArtist = candidate.artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !targetTitle.isEmpty && cTitle == targetTitle && cArtist == targetArtist {
                return candidate.id
            }
        }
        return nil
    }

    private func extractCovers(from tracks: [DiscoveryTrack]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for t in tracks {
            guard let raw = t.cover?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  !raw.contains("cover-1."),
                  raw != "/default-cover.svg",
                  !raw.hasSuffix("/default-cover.svg") else {
                continue
            }
            if seen.insert(raw).inserted {
                result.append(raw)
                if result.count >= 4 { break }
            }
        }
        return result
    }

    private func loadPlaylists() async {
        isLoading = true
        let token = SessionManager.shared.currentToken
        async let summaryTask = MusicService.shared.fetchPlaylists(serverURL: serverURL, token: token)
        async let stateTask = MusicService.shared.fetchUserState(serverURL: serverURL, token: token)
        let (summaries, userState) = await (summaryTask, stateTask)

        var stateDetailsById: [String: DiscoveryPlaylistDetailData] = [:]
        for detail in userState.playlists {
            stateDetailsById[detail.id] = detail
        }

        var membership: [String: String] = [:]
        var merged: [DiscoveryPlaylist] = []
        var seenIds = Set<String>()

        for pl in summaries {
            guard !isSystemOrExternalPlaylist(pl), seenIds.insert(pl.id).inserted else { continue }
            if let detail = stateDetailsById[pl.id] {
                if let matchedId = matchingTrackId(in: detail.tracks) {
                    membership[pl.id] = matchedId
                }
                let detailCovers = extractCovers(from: detail.tracks)
                let combinedCovers = (pl.trackCovers?.isEmpty == false) ? pl.trackCovers : (detailCovers.isEmpty ? nil : detailCovers)
                let resolvedCover = !pl.cover.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? pl.cover : (detail.cover ?? "")
                merged.append(DiscoveryPlaylist(
                    id: pl.id,
                    title: pl.title,
                    cover: resolvedCover,
                    nbTracks: detail.nbTracks ?? pl.nbTracks,
                    user: pl.user,
                    folderId: pl.folderId,
                    trackCovers: combinedCovers
                ))
            } else {
                merged.append(pl)
            }
        }

        // Falls /api/state eine Playlist hat, die in /api/playlists fehlte
        for detail in userState.playlists {
            guard !seenIds.contains(detail.id) else { continue }
            let covers = extractCovers(from: detail.tracks)
            let candidate = DiscoveryPlaylist(
                id: detail.id,
                title: detail.title,
                cover: detail.cover ?? "",
                nbTracks: detail.nbTracks,
                user: detail.user,
                folderId: nil,
                trackCovers: covers.isEmpty ? nil : covers
            )
            guard !isSystemOrExternalPlaylist(candidate) else { continue }
            seenIds.insert(candidate.id)
            if let matchedId = matchingTrackId(in: detail.tracks) {
                membership[candidate.id] = matchedId
            }
            merged.append(candidate)
        }

        await MainActor.run {
            self.playlists = merged
            self.containingTrackIdByPlaylist = membership
            self.isLoading = false
        }
    }

    private func toggleTrack(in playlist: DiscoveryPlaylist) async {
        guard !SessionManager.shared.isOfflineMode else {
            errorText = "Im Offline-Modus nicht verfügbar."
            return
        }
        busyPlaylistId = playlist.id
        errorText = nil
        let token = SessionManager.shared.currentToken

        if let existingTrackId = containingTrackIdByPlaylist[playlist.id] {
            let ok = await MusicService.shared.removeTrackFromPlaylist(
                playlistId: playlist.id,
                trackId: existingTrackId,
                serverURL: serverURL,
                token: token
            )
            await MainActor.run {
                busyPlaylistId = nil
                if ok {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    containingTrackIdByPlaylist.removeValue(forKey: playlist.id)
                    if let idx = playlists.firstIndex(where: { $0.id == playlist.id }) {
                        let cur = playlists[idx]
                        playlists[idx] = DiscoveryPlaylist(
                            id: cur.id,
                            title: cur.title,
                            cover: cur.cover,
                            nbTracks: max(0, (cur.nbTracks ?? 1) - 1),
                            user: cur.user,
                            folderId: cur.folderId,
                            trackCovers: cur.trackCovers
                        )
                    }
                } else {
                    errorText = "Song konnte nicht aus der Playlist entfernt werden."
                }
            }
        } else {
            let ok = await MusicService.shared.addTrackToPlaylist(
                playlistId: playlist.id,
                track: track,
                serverURL: serverURL,
                token: token
            )
            await MainActor.run {
                busyPlaylistId = nil
                if ok {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    containingTrackIdByPlaylist[playlist.id] = track.id
                    if let idx = playlists.firstIndex(where: { $0.id == playlist.id }) {
                        let cur = playlists[idx]
                        var updatedCovers = cur.trackCovers ?? []
                        if let cov = track.coverUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !cov.isEmpty,
                           !updatedCovers.contains(cov),
                           updatedCovers.count < 4 {
                            updatedCovers.insert(cov, at: 0)
                        }
                        playlists[idx] = DiscoveryPlaylist(
                            id: cur.id,
                            title: cur.title,
                            cover: cur.cover,
                            nbTracks: (cur.nbTracks ?? 0) + 1,
                            user: cur.user,
                            folderId: cur.folderId,
                            trackCovers: updatedCovers.isEmpty ? nil : updatedCovers
                        )
                    }
                } else {
                    errorText = "Song konnte nicht zur Playlist hinzugefügt werden."
                }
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
            newPlaylistFocused = false
            let initialCovers: [String]? = {
                if let cov = track.coverUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !cov.isEmpty {
                    return [cov]
                }
                return created.trackCovers
            }()
            let newItem = DiscoveryPlaylist(
                id: created.id,
                title: created.title,
                cover: created.cover,
                nbTracks: ok ? 1 : 0,
                user: created.user,
                folderId: created.folderId,
                trackCovers: initialCovers
            )
            playlists.insert(newItem, at: 0)
            if ok {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                containingTrackIdByPlaylist[created.id] = track.id
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showNewPlaylistField = false
                    newPlaylistTitle = ""
                }
            } else {
                errorText = "Playlist erstellt, aber Titel konnte nicht hinzugefügt werden."
            }
        }
    }
}
