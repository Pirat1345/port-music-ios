import SwiftUI

public struct OnboardingArtistsView: View {
    public let serverURL: String
    public let onFinished: () -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var player = AudioPlayerManager.shared

    private enum Step {
        case artists
        case mix
    }

    private struct ArtistGridSlot: Identifiable, Equatable {
        let id: String
        let artist: DiscoveryArtist?
        let isSkeleton: Bool
        let fromParent: String?

        static func real(_ artist: DiscoveryArtist, fromParent: String? = nil) -> ArtistGridSlot {
            ArtistGridSlot(
                id: "art:\(artist.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())",
                artist: artist,
                isSkeleton: false,
                fromParent: fromParent
            )
        }

        static func skeleton(group: String, index: Int) -> ArtistGridSlot {
            ArtistGridSlot(
                id: "__skel__:\(group):\(index)",
                artist: nil,
                isSkeleton: true,
                fromParent: nil
            )
        }
    }

    @State private var step: Step = .artists
    @State private var query: String = ""
    @State private var slots: [ArtistGridSlot] = []
    @State private var searchResults: [DiscoveryArtist] = []
    @State private var selectedArtists: [DiscoveryArtist] = []
    @State private var expandedArtistKeys: Set<String> = []
    @State private var isEditingExisting: Bool = false
    @State private var isLoadingInitial: Bool = true
    @State private var isSearching: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var isSkipping: Bool = false
    @State private var skeletonPulse: Bool = false
    @State private var starterMix: SmartPlaylistItem? = nil
    @State private var isSavingMix: Bool = false
    @State private var mixSaved: Bool = false
    @State private var errorMessage: String? = nil
    @State private var searchTask: Task<Void, Never>? = nil

    public init(serverURL: String, onFinished: @escaping () -> Void = {}) {
        self.serverURL = serverURL
        self.onFinished = onFinished
    }

    private func normalizedKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func isSelected(_ artist: DiscoveryArtist) -> Bool {
        let key = normalizedKey(artist.name)
        return selectedArtists.contains { normalizedKey($0.name) == key }
    }

    public var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let isWide = width >= 680
            let columnsCount: Int = width >= 760 ? 6 : (width >= 520 ? 5 : 3)
            let gridColumns = Array(
                repeating: GridItem(.flexible(), spacing: 14),
                count: columnsCount
            )
            let searchColumns = Array(
                repeating: GridItem(.flexible(), spacing: 14),
                count: width >= 680 ? 6 : 3
            )

            ZStack {
                Color(hex: "#0b0b0d")
                    .ignoresSafeArea()

                // Subtiles Top-Glow-Highlight passend zur Dark-Glass-Ästhetik
                LinearGradient(
                    colors: [Color(hex: "#1ed760").opacity(0.11), Color.clear],
                    startPoint: .top,
                    endPoint: .center
                )
                .ignoresSafeArea()

                VStack(spacing: 0) {
                    topBar(isWide: isWide)

                    if step == .artists {
                        artistsStepView(
                            isWide: isWide,
                            gridColumns: gridColumns,
                            searchColumns: searchColumns
                        )
                    } else {
                        starterMixStepView(isWide: isWide)
                    }
                }
                .frame(maxWidth: isWide ? 840 : .infinity, maxHeight: .infinity)
                .frame(maxWidth: .infinity)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                skeletonPulse = true
            }
        }
        .task {
            await loadInitialArtists()
        }
        .onDisappear {
            searchTask?.cancel()
        }
    }

    // MARK: - Top Progress & Skip Bar (1:1 Kernl fx()-Anordnung: Pills links, Skip/Schließen rechts)
    private func topBar(isWide: Bool) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                if step == .mix {
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            step = .artists
                        }
                    }) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white.opacity(0.78))
                            .padding(.trailing, 4)
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                Capsule()
                    .fill(step == .artists ? Color.white : Color.white.opacity(0.20))
                    .frame(width: step == .artists ? 22 : 6, height: 6)
                Capsule()
                    .fill(step == .mix ? Color.white : Color.white.opacity(0.20))
                    .frame(width: step == .mix ? 22 : 6, height: 6)
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: step)

            Spacer()

            if step == .artists {
                Button(action: handleSkip) {
                    Text(isSkipping ? "..." : (isEditingExisting ? "Schließen" : "Überspringen"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                .disabled(isSkipping || isSubmitting)
                .buttonStyle(PlainButtonStyle())
            } else {
                Button(action: finishAndClose) {
                    Text("Schließen")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                .buttonStyle(PlainButtonStyle())
            }
        }
        .padding(.horizontal, isWide ? 28 : 16)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    // MARK: - Step 1: Artists Selection
    private func artistsStepView(
        isWide: Bool,
        gridColumns: [GridItem],
        searchColumns: [GridItem]
    ) -> some View {
        ZStack(alignment: .bottom) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Wen hörst du?")
                            .font(.system(size: isWide ? 30 : 28, weight: .heavy))
                            .foregroundColor(.white)

                        Text("Wähle mindestens 3 Künstler. Jede Wahl bringt ähnliche Künstler direkt dazu.")
                            .font(.system(size: 14))
                            .foregroundColor(.white.opacity(0.60))
                    }

                    // Search Bar (wie Kernl sx())
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15))
                            .foregroundColor(.white.opacity(0.45))
                        TextField("Nach einem Künstler suchen", text: $query)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .foregroundColor(.white)
                            .font(.system(size: 14))
                        if isSearching {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                .scaleEffect(0.75)
                        } else if !query.isEmpty {
                            Button(action: { query = "" }) {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 15))
                                    .foregroundColor(.white.opacity(0.45))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(Color(hex: "#181818"))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.10), lineWidth: 1))
                    .onChange(of: query) { newValue in
                        scheduleSearch(newValue)
                    }

                    // Desktop / iPad Selected Chips Bar
                    if isWide && !selectedArtists.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(selectedArtists) { artist in
                                    Button(action: { toggleArtist(artist) }) {
                                        HStack(spacing: 7) {
                                            PortCoverImage(
                                                coverUrl: artist.picture,
                                                serverURL: serverURL,
                                                placeholderIcon: "person.fill"
                                            )
                                            .frame(width: 22, height: 22)
                                            .clipShape(Circle())

                                            Text(artist.name)
                                                .font(.system(size: 12.5, weight: .semibold))
                                                .foregroundColor(.white)

                                            Image(systemName: "xmark")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundColor(.white.opacity(0.60))
                                        }
                                        .padding(.leading, 5)
                                        .padding(.trailing, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.white.opacity(0.12))
                                        .clipShape(Capsule())
                                        .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                }
                            }
                        }
                    }

                    // Live Search Strip oberhalb des Haupt-Rasters (exakt wie Kernl sx())
                    if !searchResults.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            LazyVGrid(columns: searchColumns, spacing: 18) {
                                ForEach(searchResults.prefix(6)) { artist in
                                    artistGridCell(artist, fromParent: nil) {
                                        toggleArtist(artist, prependIfMissing: true)
                                        query = ""
                                        searchResults = []
                                    }
                                }
                            }
                            Divider()
                                .background(Color.white.opacity(0.12))
                        }
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        Text(errorMessage)
                            .font(.system(size: 13))
                            .foregroundColor(Color(hex: "#ff6961"))
                    }

                    if isLoadingInitial && slots.isEmpty {
                        LazyVGrid(columns: gridColumns, spacing: 18) {
                            ForEach(0..<12, id: \.self) { _ in
                                artistSkeletonCell
                            }
                        }
                    } else if slots.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "person.2.slash")
                                .font(.system(size: 28))
                                .foregroundColor(.white.opacity(0.30))
                            Text("Keine Künstler geladen")
                                .font(.system(size: 14))
                                .foregroundColor(.white.opacity(0.60))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 48)
                    } else {
                        LazyVGrid(columns: gridColumns, spacing: 18) {
                            ForEach(slots) { slot in
                                if slot.isSkeleton {
                                    artistSkeletonCell
                                } else if let artist = slot.artist {
                                    artistGridCell(artist, fromParent: slot.fromParent) {
                                        toggleArtist(artist, prependIfMissing: false)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, isWide ? 28 : 16)
                .padding(.top, 6)
                .padding(.bottom, 108)
            }

            // Sticky Bottom Pill CTA
            VStack {
                let remaining = max(0, 3 - selectedArtists.count)
                let ready = selectedArtists.count >= 3
                Button(action: handleContinue) {
                    HStack(spacing: 8) {
                        if isSubmitting {
                            ProgressView()
                                .progressViewStyle(CircularProgressViewStyle(tint: .black))
                                .scaleEffect(0.85)
                            Text("Baue deinen Start-Mix...")
                                .font(.system(size: 14, weight: .bold))
                        } else if ready {
                            Text("Weiter mit \(selectedArtists.count)")
                                .font(.system(size: 14, weight: .bold))
                        } else {
                            Text("Noch \(remaining) wählen")
                                .font(.system(size: 14, weight: .bold))
                        }
                    }
                    .foregroundColor(ready ? .black : .white.opacity(0.45))
                    .frame(minWidth: 230)
                    .frame(height: 46)
                    .padding(.horizontal, 26)
                    .background(ready ? Color.white : Color.white.opacity(0.15))
                    .clipShape(Capsule())
                    .shadow(color: Color.black.opacity(0.42), radius: 14, y: 4)
                }
                .disabled(!ready || isSubmitting)
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.top, 18)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(
                    colors: [Color(hex: "#0b0b0d").opacity(0.0), Color(hex: "#0b0b0d").opacity(0.92), Color(hex: "#0b0b0d")],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .bottom)
            )
        }
    }

    private func artistGridCell(
        _ artist: DiscoveryArtist,
        fromParent: String?,
        action: @escaping () -> Void
    ) -> some View {
        let selected = isSelected(artist)
        return Button(action: action) {
            VStack(spacing: 8) {
                ZStack {
                    PortCoverImage(
                        coverUrl: artist.picture,
                        serverURL: serverURL,
                        placeholderIcon: "music.mic"
                    )
                    .scaleEffect(selected ? 1.05 : 1.0)
                    .aspectRatio(1, contentMode: .fill)
                    .clipShape(Circle())

                    if selected {
                        Circle()
                            .fill(Color.black.opacity(0.45))
                        ZStack {
                            Circle()
                                .fill(Color.white)
                                .frame(width: 34, height: 34)
                                .shadow(color: Color.black.opacity(0.35), radius: 6, y: 2)
                            Image(systemName: "checkmark")
                                .font(.system(size: 17, weight: .bold))
                                .foregroundColor(.black)
                        }
                    }
                }
                .aspectRatio(1, contentMode: .fit)
                .overlay(
                    // Exakte Kernl ring-[3px] ring-white ring-offset-2 Nachbildung
                    Circle()
                        .stroke(Color.white, lineWidth: selected ? 3 : 0)
                        .padding(-4)
                )
                .padding(4)
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: selected)

                Text(artist.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)

                if let fromParent, !fromParent.isEmpty {
                    Text("Ähnlich wie \(fromParent)")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.45))
                        .lineLimit(1)
                        .padding(.top, -4)
                }
            }
        }
        .buttonStyle(PlainButtonStyle())
    }

    private var artistSkeletonCell: some View {
        VStack(spacing: 8) {
            Circle()
                .fill(Color.white.opacity(skeletonPulse ? 0.14 : 0.06))
                .aspectRatio(1, contentMode: .fit)
                .padding(4)
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.white.opacity(skeletonPulse ? 0.14 : 0.06))
                .frame(height: 12)
                .padding(.horizontal, 12)
        }
    }

    // MARK: - Step 2: Starter Mix Preview (1:1 Kernl ux())
    private func starterMixStepView(isWide: Bool) -> some View {
        let mix = starterMix
        let mixTracks = mix?.tracks.map { $0.toTrack() } ?? []
        let trackColumns = isWide
            ? [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
            : [GridItem(.flexible())]

        return ZStack(alignment: .bottom) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .center, spacing: 16) {
                        PlaylistArtworkView(
                            coverUrl: mix?.cover,
                            trackCovers: mix?.covers,
                            cornerRadius: 14,
                            iconSize: 38,
                            serverURL: serverURL
                        )
                        .frame(width: isWide ? 112 : 88, height: isWide ? 112 : 88)
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.12), lineWidth: 1))

                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 11, weight: .bold))
                                Text("PERSONALISIERT FÜR DICH")
                                    .font(.system(size: 11, weight: .bold))
                                    .tracking(0.8)
                            }
                            .foregroundColor(Color(hex: "#30d158"))

                            Text(mix?.name ?? "Dein Start-Mix")
                                .font(.system(size: isWide ? 28 : 24, weight: .heavy))
                                .foregroundColor(.white)

                            Text(mix?.description ?? "Songs der Künstler, die du gewählt hast.")
                                .font(.system(size: 13.5))
                                .foregroundColor(.white.opacity(0.62))
                                .lineLimit(2)

                            if let dur = mix?.durationFormatted, !dur.isEmpty {
                                Text("\(mixTracks.count) Songs · \(dur)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.white.opacity(0.48))
                            }
                        }
                    }

                    // Mix Actions ("Mix abspielen" + "Als Playlist speichern")
                    HStack(spacing: 10) {
                        Button(action: { playStarterMix(tracks: mixTracks, startIndex: 0) }) {
                            HStack(spacing: 7) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 13, weight: .bold))
                                Text("Mix abspielen")
                                    .font(.system(size: 14, weight: .bold))
                            }
                            .foregroundColor(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .background(Color.white)
                            .clipShape(Capsule())
                        }
                        .disabled(mixTracks.isEmpty)
                        .buttonStyle(PlainButtonStyle())

                        Button(action: saveStarterMix) {
                            HStack(spacing: 7) {
                                if isSavingMix {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                        .scaleEffect(0.75)
                                } else {
                                    Image(systemName: mixSaved ? "checkmark.circle.fill" : "plus")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(mixSaved ? Color(hex: "#30d158") : .white)
                                }
                                Text(mixSaved ? "Gespeichert" : "Als Playlist speichern")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
                        }
                        .disabled(isSavingMix || mixSaved || mix == nil)
                        .buttonStyle(PlainButtonStyle())
                    }

                    LazyVGrid(columns: trackColumns, spacing: 8) {
                        ForEach(Array(mixTracks.enumerated()), id: \.element.id) { index, track in
                            Button(action: { playStarterMix(tracks: mixTracks, startIndex: index) }) {
                                HStack(spacing: 12) {
                                    PortCoverImage(
                                        coverUrl: track.coverUrl,
                                        serverURL: serverURL,
                                        placeholderIcon: "music.note",
                                        trackId: track.id
                                    )
                                    .frame(width: 42, height: 42)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(track.title)
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundColor(.white)
                                            .lineLimit(1)
                                        Text(track.artist)
                                            .font(.system(size: 12))
                                            .foregroundColor(.white.opacity(0.55))
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 6)

                                    Text(track.duration)
                                        .font(.system(size: 12))
                                        .foregroundColor(.white.opacity(0.45))
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 7)
                                .background(Color.white.opacity(0.04))
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }
                }
                .padding(.horizontal, isWide ? 28 : 16)
                .padding(.top, 6)
                .padding(.bottom, 108)
            }

            // Sticky Bottom CTA
            VStack {
                Button(action: {
                    if player.currentTrack == nil, let first = mixTracks.first {
                        player.play(
                            track: first,
                            from: mixTracks,
                            serverURL: serverURL,
                            sourceContext: "discovery",
                            queueId: nil
                        )
                    }
                    finishAndClose()
                }) {
                    Text("Jetzt loshören")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.black)
                        .frame(minWidth: 230)
                        .frame(height: 46)
                        .padding(.horizontal, 26)
                        .background(Color.white)
                        .clipShape(Capsule())
                        .shadow(color: Color.black.opacity(0.42), radius: 14, y: 4)
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.top, 18)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(
                    colors: [Color(hex: "#0b0b0d").opacity(0.0), Color(hex: "#0b0b0d").opacity(0.92), Color(hex: "#0b0b0d")],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea(edges: .bottom)
            )
        }
    }

    // MARK: - Data & Actions
    private func loadInitialArtists() async {
        await MainActor.run {
            isLoadingInitial = true
            errorMessage = nil
        }
        let token = SessionManager.shared.currentToken
        let decoded = await MusicService.shared.fetchOnboardingArtistsResponse(
            query: "",
            serverURL: serverURL,
            token: token
        )
        let starter = decoded?.artists ?? []
        let preSelected = decoded?.selectedArtists ?? []

        await MainActor.run {
            var combined: [ArtistGridSlot] = []
            var seenKeys = Set<String>()

            if !preSelected.isEmpty {
                self.isEditingExisting = true
                self.selectedArtists = preSelected
                let starterKeys = Set(starter.map { normalizedKey($0.name) })
                for sel in preSelected {
                    let k = normalizedKey(sel.name)
                    if !starterKeys.contains(k), seenKeys.insert(k).inserted {
                        combined.append(.real(sel))
                    }
                }
            }

            for art in starter {
                let k = normalizedKey(art.name)
                if seenKeys.insert(k).inserted {
                    combined.append(.real(art))
                }
            }

            self.slots = combined
            self.isLoadingInitial = false
        }
    }

    private func scheduleSearch(_ text: String) {
        searchTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 2 {
            searchResults = []
            isSearching = false
            return
        }
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { isSearching = true }
            let token = SessionManager.shared.currentToken
            let fetched = await MusicService.shared.fetchOnboardingArtists(query: trimmed, serverURL: serverURL, token: token)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.searchResults = Array(fetched.prefix(6))
                self.isSearching = false
            }
        }
    }

    private func toggleArtist(_ artist: DiscoveryArtist, prependIfMissing: Bool = false) {
        let key = normalizedKey(artist.name)
        guard !key.isEmpty else { return }

        let wasSelected: Bool
        if let idx = selectedArtists.firstIndex(where: { normalizedKey($0.name) == key }) {
            selectedArtists.remove(at: idx)
            wasSelected = true
        } else {
            selectedArtists.append(artist)
            wasSelected = false
        }

        if prependIfMissing {
            if !slots.contains(where: { !$0.isSkeleton && $0.artist.map { normalizedKey($0.name) == key } == true }) {
                slots.insert(.real(artist), at: 0)
            }
        }

        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()

        // Kernl sx()-Muster: 3 Skeleton-Platzhalter DIREKT hinter dem gewählten Künstler einfügen
        guard !wasSelected, !expandedArtistKeys.contains(key) else { return }
        expandedArtistKeys.insert(key)

        let skelPrefix = "__skel__:\(key):"
        let skels = (0..<3).map { ArtistGridSlot.skeleton(group: key, index: $0) }
        insertAfterPicked(artist: artist, key: key, skelPrefix: skelPrefix, insertion: skels)

        let parentName = artist.name
        Task {
            let token = SessionManager.shared.currentToken
            let related = await MusicService.shared.fetchOnboardingRelatedArtists(
                artist: parentName,
                serverURL: serverURL,
                token: token
            )
            await MainActor.run {
                let realSlots = related.prefix(6).map { ArtistGridSlot.real($0, fromParent: parentName) }
                withAnimation(.easeOut(duration: 0.18)) {
                    self.insertAfterPicked(artist: artist, key: key, skelPrefix: skelPrefix, insertion: realSlots)
                }
            }
        }
    }

    private func insertAfterPicked(
        artist: DiscoveryArtist,
        key: String,
        skelPrefix: String,
        insertion: [ArtistGridSlot]
    ) {
        let base = slots.filter { !$0.id.hasPrefix(skelPrefix) }
        let existingKeys = Set(base.compactMap { $0.artist.map { normalizedKey($0.name) } })
        let fresh = insertion.filter { slot in
            if slot.isSkeleton { return true }
            guard let name = slot.artist?.name else { return false }
            return !existingKeys.contains(normalizedKey(name))
        }

        if let pos = base.firstIndex(where: { !$0.isSkeleton && $0.artist.map { normalizedKey($0.name) == key } == true }) {
            slots = Array(base[...pos]) + fresh + Array(base[(pos + 1)...])
        } else {
            slots = [.real(artist)] + fresh + base
        }
    }

    private func handleContinue() {
        guard selectedArtists.count >= 3, !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        Task {
            let token = SessionManager.shared.currentToken
            let res = await MusicService.shared.completeOnboarding(
                artists: selectedArtists,
                skipped: false,
                serverURL: serverURL,
                token: token
            )
            await MainActor.run {
                self.isSubmitting = false
                NotificationCenter.default.post(name: .portMusicSmartMixesUpdated, object: nil)
                if let mix = res?.starterMix {
                    self.starterMix = mix
                    withAnimation(.easeInOut(duration: 0.24)) {
                        self.step = .mix
                    }
                } else {
                    self.finishAndClose()
                }
            }
        }
    }

    private func handleSkip() {
        if isEditingExisting {
            finishAndClose()
            return
        }
        guard !isSkipping else { return }
        isSkipping = true
        Task {
            let token = SessionManager.shared.currentToken
            _ = await MusicService.shared.completeOnboarding(
                artists: [],
                skipped: true,
                serverURL: serverURL,
                token: token
            )
            await MainActor.run {
                self.isSkipping = false
                NotificationCenter.default.post(name: .portMusicSmartMixesUpdated, object: nil)
                self.finishAndClose()
            }
        }
    }

    private func playStarterMix(tracks: [Track], startIndex: Int) {
        guard tracks.indices.contains(startIndex) else { return }
        let target = tracks[startIndex]
        player.play(
            track: target,
            from: tracks,
            serverURL: serverURL,
            sourceContext: "discovery",
            queueId: nil
        )
    }

    private func saveStarterMix() {
        guard let mix = starterMix, !isSavingMix, !mixSaved else { return }
        isSavingMix = true
        Task {
            let token = SessionManager.shared.currentToken
            let saved = await MusicService.shared.saveSmartPlaylist(
                id: mix.id,
                name: mix.name,
                description: mix.description,
                serverURL: serverURL,
                token: token
            )
            await MainActor.run {
                self.isSavingMix = false
                if saved?.success == true {
                    self.mixSaved = true
                }
            }
        }
    }

    private func finishAndClose() {
        onFinished()
        dismiss()
    }
}
