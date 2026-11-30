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
