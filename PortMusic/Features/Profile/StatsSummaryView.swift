import SwiftUI

// MARK: - Native Hörstatistiken & Verlauf (GET /api/stats/summary)
public struct StatsSummaryView: View {
    public let serverURL: String
    public var showsDismissButton: Bool = false

    public enum StatsRangeOption: String, CaseIterable, Identifiable {
        case today = "today"
        case sevenDays = "7d"
        case thirtyDays = "30d"
        case year = "year"
        case all = "all"

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .today: return "Heute"
            case .sevenDays: return "7 Tage"
            case .thirtyDays: return "30 Tage"
            case .year: return "Jahr"
            case .all: return "Gesamt"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var sessionManager = SessionManager.shared
    @ObservedObject private var player = AudioPlayerManager.shared

    @State private var selectedRange: StatsRangeOption = .thirtyDays
    @State private var onlyCurrentDevice: Bool = false
    @State private var includeSkips: Bool = false
    @State private var summary: StatsSummaryResponse? = nil
    @State private var isLoading: Bool = true
    @State private var loadError: String? = nil

    public init(serverURL: String, showsDismissButton: Bool = false) {
        self.serverURL = serverURL
        self.showsDismissButton = showsDismissButton
    }

    public var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 22) {
                    rangeFilterHeader

                    if !sessionManager.allowsOnlineRequests && summary == nil {
                        offlineStatsBanner
                    } else if isLoading && summary == nil {
                        loadingSkeleton
                    } else if let err = loadError, summary == nil {
                        errorBanner(err)
                    } else if let data = summary {
                        if data.kpis.qualifiedPlays == 0 && data.recentHistory.isEmpty && data.kpis.totalListenSec < 1 {
                            emptyStatsView
                        } else {
                            kpiGridSection(kpis: data.kpis)

                            if !data.topGenres.isEmpty {
                                topGenresCard(genres: data.topGenres)
                            }

                            if !data.topArtists.isEmpty {
                                topArtistsCard(artists: data.topArtists)
                            }

                            if let tod = data.timeOfDay, (tod.morningSec + tod.afternoonSec + tod.eveningSec + tod.nightSec) > 0 {
                                timeOfDayCard(tod: tod)
                            }

                            if !data.topTracks.isEmpty {
                                topTracksCard(tracks: data.topTracks)
                            }

                            recentHistoryCard(items: data.recentHistory)
                        }
                    } else {
                        emptyStatsView
                    }

                    Spacer(minLength: 100)
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
            }
            .refreshable {
                await loadStats(showSpinner: false)
            }
        }
        .navigationTitle("Hörstatistiken")
        .navigationBarTitleDisplayMode(.large)
        .preferredColorScheme(.dark)
        .tint(.white)
        .toolbar {
            if showsDismissButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                }
            }
        }
        .task(id: "\(selectedRange.rawValue)-\(onlyCurrentDevice)-\(includeSkips)-\(sessionManager.allowsOnlineRequests)") {
            await loadStats(showSpinner: summary == nil)
        }
    }

    // MARK: - Zeitraum & Geräte-Filter
    private var rangeFilterHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(StatsRangeOption.allCases) { option in
                        let isSelected = (selectedRange == option)
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            selectedRange = option
                        }) {
                            Text(option.title)
                                .font(.system(size: 13, weight: isSelected ? .bold : .medium))
                                .foregroundColor(isSelected ? .black : .white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(isSelected ? Color.white : Color.white.opacity(0.08))
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(Color.white.opacity(isSelected ? 0.0 : 0.12), lineWidth: 1)
                                )
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
            }

            HStack(spacing: 10) {
                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onlyCurrentDevice.toggle()
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: onlyCurrentDevice ? "iphone" : "laptopcomputer.and.iphone")
                            .font(.system(size: 12, weight: .semibold))
                        Text(onlyCurrentDevice ? "Nur dieses Gerät" : "Alle Geräte")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .foregroundColor(onlyCurrentDevice ? .black : Color.white.opacity(0.85))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(onlyCurrentDevice ? Color.white : Color.white.opacity(0.08))
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
                }
                .buttonStyle(PlainButtonStyle())

                Spacer()

                if isLoading && summary != nil {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                        .scaleEffect(0.8)
                }
            }
        }
    }

    // MARK: - KPI Karten
    private func kpiGridSection(kpis: StatsSummaryKPIs) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ]

        return VStack(spacing: 12) {
            LazyVGrid(columns: columns, spacing: 12) {
                kpiCard(
                    icon: "clock.fill",
                    title: "Hörzeit",
                    value: formatListenDuration(kpis.totalListenSec),
                    subtitle: "Ø \(formatListenDuration(kpis.avgActiveDaySec)) pro Tag"
                )
                kpiCard(
                    icon: "checkmark.seal.fill",
                    title: "Wiedergaben",
                    value: "\(kpis.qualifiedPlays)",
                    subtitle: "\(kpis.completePlays) komplett · \(formatPercent(kpis.completionRate))"
                )
                kpiCard(
                    icon: "music.mic",
                    title: "Vielfalt",
                    value: "\(kpis.uniqueArtists) Künstler",
                    subtitle: "\(kpis.uniqueTracks) Songs · \(formatPercent(kpis.discoveryRatio)) neu"
                )
                kpiCard(
                    icon: "flame.fill",
                    title: "Hör-Serie",
                    value: kpis.currentStreakDays == 1 ? "1 Tag" : "\(kpis.currentStreakDays) Tage",
                    subtitle: "Rekord: \(kpis.longestStreakDays) T · Skip: \(formatPercent(kpis.skipRate))"
                )
            }

            if kpis.radioListenSec >= 60 || kpis.podcastListenSec >= 60 {
                HStack(spacing: 16) {
                    if kpis.radioListenSec >= 60 {
                        Label("Radio: \(formatListenDuration(kpis.radioListenSec))", systemImage: "dot.radiowaves.left.and.right")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color.white.opacity(0.75))
                    }
                    if kpis.podcastListenSec >= 60 {
                        Label("Podcasts: \(formatListenDuration(kpis.podcastListenSec))", systemImage: "mic.fill")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(Color.white.opacity(0.75))
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassCard(cornerRadius: 14)
            }
        }
    }

    private func kpiCard(icon: String, title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.65))
                Text(title.uppercased())
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(Color.white.opacity(0.60))
            }

            Text(value)
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(PortColors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)

            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundColor(Color.white.opacity(0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .glassCard(cornerRadius: 18)
    }

    // MARK: - Top Genres
    private func topGenresCard(genres: [StatsSummaryTopGenre]) -> some View {
        let topItems = Array(genres.prefix(6))
        let maxShare = max(topItems.map(\.sharePercent).max() ?? 1.0, 1.0)

        return VStack(alignment: .leading, spacing: 14) {
            Label("TOP GENRES", systemImage: "guitars.fill")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundColor(Color.white.opacity(0.70))

            Divider().background(PortColors.borderGlass)

            VStack(spacing: 12) {
                ForEach(topItems) { genre in
                    let fraction = max(0.06, min(1.0, genre.sharePercent / maxShare))
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(genre.genreLabel)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                            Spacer()
                            Text("\(genre.qualifiedPlays) Plays · \(String(format: "%.0f%%", genre.sharePercent))")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.65))
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.white.opacity(0.08))
                                    .frame(height: 6)
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.white.opacity(0.85))
                                    .frame(width: max(8, geo.size.width * CGFloat(fraction)), height: 6)
                            }
                        }
                        .frame(height: 6)
                    }
                }
            }
        }
        .padding(18)
        .glassCard(cornerRadius: 20)
    }

    // MARK: - Top Künstler (mit PortArtistParser)
    private func topArtistsCard(artists: [StatsSummaryTopArtist]) -> some View {
        let items = Array(artists.prefix(8))

        return VStack(alignment: .leading, spacing: 14) {
            Label("TOP KÜNSTLER", systemImage: "person.2.fill")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundColor(Color.white.opacity(0.70))

            Divider().background(PortColors.borderGlass)

            VStack(spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, artist in
                    let parsedNames = PortArtistParser.split(artist.artistName)
                    let displayName = parsedNames.isEmpty ? artist.artistName : parsedNames.joined(separator: ", ")

                    HStack(spacing: 12) {
                        Text("\(index + 1)")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.45))
                            .frame(width: 22, alignment: .center)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(displayName)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)

                            Text("\(artist.qualifiedPlays) Wiedergaben · \(artist.uniqueTracksPlayed) Songs")
                                .font(.system(size: 12))
                                .foregroundColor(Color.white.opacity(0.55))
                        }

                        Spacer()

                        Text(formatListenDuration(artist.totalListenSec))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.70))
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(18)
        .glassCard(cornerRadius: 20)
    }

    // MARK: - Tageszeiten
    private func timeOfDayCard(tod: StatsSummaryTimeOfDay) -> some View {
        let total = max(tod.morningSec + tod.afternoonSec + tod.eveningSec + tod.nightSec, 1)
        let slots: [(label: String, icon: String, sec: Double)] = [
            ("Morgens", "sunrise.fill", tod.morningSec),
            ("Tagsüber", "sun.max.fill", tod.afternoonSec),
            ("Abends", "sunset.fill", tod.eveningSec),
            ("Nachts", "moon.stars.fill", tod.nightSec)
        ]

        return VStack(alignment: .leading, spacing: 14) {
            Label("AKTIVITÄT NACH TAGESZEIT", systemImage: "clock.badge.checkmark")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundColor(Color.white.opacity(0.70))

            Divider().background(PortColors.borderGlass)

            HStack(spacing: 10) {
                ForEach(slots, id: \.label) { slot in
                    let pct = Int(((slot.sec / total) * 100.0).rounded())
                    VStack(spacing: 6) {
                        Image(systemName: slot.icon)
                            .font(.system(size: 14))
                            .foregroundColor(Color.white.opacity(0.75))
                        Text("\(pct)%")
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                        Text(slot.label)
                            .font(.system(size: 10.5))
                            .foregroundColor(Color.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding(18)
        .glassCard(cornerRadius: 20)
    }

    // MARK: - Top Tracks
    private func topTracksCard(tracks: [StatsSummaryTopTrack]) -> some View {
        let topList = Array(tracks.prefix(10))
        let queue = topList.map { $0.toTrack() }

        return VStack(alignment: .leading, spacing: 14) {
            Label("MEISTGESPIELTE TITEL", systemImage: "music.note.list")
                .font(.system(size: 11, weight: .bold))
                .tracking(1.1)
                .foregroundColor(Color.white.opacity(0.70))

            Divider().background(PortColors.borderGlass)

            VStack(spacing: 10) {
                ForEach(Array(topList.enumerated()), id: \.element.id) { index, item in
                    let mapped = item.toTrack()
                    let isPlayingThis = player.isPlaying && player.currentTrack?.id == mapped.id
                    let artistLabel = PortArtistParser.resolve(displayArtist: item.artist, explicitArtists: item.artists).joined(separator: ", ")

                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.play(
                            track: mapped,
                            from: queue,
                            serverURL: serverURL,
                            sourceContext: "stats_top_tracks",
                            queueId: "stats-top-tracks"
                        )
                    }) {
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundColor(isPlayingThis ? .white : Color.white.opacity(0.45))
                                .frame(width: 22, alignment: .center)

                            PortCachedAsyncImage(url: resolveCoverURL(item.cover, serverURL: serverURL)) { image in
                                image
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 42, height: 42)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            } placeholder: {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.white.opacity(0.08))
                                    .frame(width: 42, height: 42)
                                    .overlay(
                                        Image(systemName: "music.note")
                                            .font(.system(size: 14))
                                            .foregroundColor(Color.white.opacity(0.40))
                                    )
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)

                                Text(artistLabel.isEmpty ? item.artist : artistLabel)
                                    .font(.system(size: 12))
                                    .foregroundColor(Color.white.opacity(0.55))
                                    .lineLimit(1)
                            }

                            Spacer()

                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(item.qualifiedPlays)x")
                                    .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(.white)
                                Text(formatListenDuration(item.totalListenSec))
                                    .font(.system(size: 11))
                                    .foregroundColor(Color.white.opacity(0.50))
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
        }
        .padding(18)
        .glassCard(cornerRadius: 20)
    }

    // MARK: - Qualifizierter Hörverlauf + Skips anzeigen
    private func recentHistoryCard(items: [StatsSummaryHistoryItem]) -> some View {
        let queue = items.map { $0.toTrack() }

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Label("KÜRZLICH GEHÖRT", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.1)
                    .foregroundColor(Color.white.opacity(0.70))

                Spacer()

                Toggle("Skips anzeigen", isOn: $includeSkips)
                    .labelsHidden()
                    .tint(.white)
                    .scaleEffect(0.85)
            }

            HStack {
                Text(includeSkips ? "Alle Sessions inkl. Übersprungen" : "Nur qualifizierte Wiedergaben ab 30 Sek.")
                    .font(.system(size: 11.5))
                    .foregroundColor(Color.white.opacity(0.55))
                Spacer()
                Text("Skips anzeigen")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(Color.white.opacity(0.70))
            }

            Divider().background(PortColors.borderGlass)

            if items.isEmpty {
                Text("Für diesen Filter liegen noch keine Einträge vor.")
                    .font(.system(size: 13))
                    .foregroundColor(Color.white.opacity(0.55))
                    .padding(.vertical, 12)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(items.prefix(40)) { entry in
                        let mapped = entry.toTrack()
                        let isSkip = (entry.outcome == "skip" || !entry.isQualifiedPlay)
                        let artistText = PortArtistParser.resolve(displayArtist: entry.artist, explicitArtists: entry.artists).joined(separator: ", ")

                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.play(
                                track: mapped,
                                from: queue,
                                serverURL: serverURL,
                                sourceContext: "stats_history",
                                queueId: "stats-history"
                            )
                        }) {
                            HStack(spacing: 12) {
                                PortCachedAsyncImage(url: resolveCoverURL(entry.cover, serverURL: serverURL)) { image in
                                    image
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: 40, height: 40)
                                        .clipShape(RoundedRectangle(cornerRadius: 7))
                                } placeholder: {
                                    RoundedRectangle(cornerRadius: 7)
                                        .fill(Color.white.opacity(0.08))
                                        .frame(width: 40, height: 40)
                                        .overlay(
                                            Image(systemName: "music.note")
                                                .font(.system(size: 13))
                                                .foregroundColor(Color.white.opacity(0.40))
                                        )
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(entry.title)
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)

                                        if isSkip {
                                            Text("Übersprungen")
                                                .font(.system(size: 9.5, weight: .bold))
                                                .foregroundColor(Color.white.opacity(0.85))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(PortColors.errorRed.opacity(0.30))
                                                .clipShape(Capsule())
                                        }
                                    }

                                    Text("\(artistText.isEmpty ? entry.artist : artistText) · \(entry.deviceName)")
                                        .font(.system(size: 11.5))
                                        .foregroundColor(Color.white.opacity(0.55))
                                        .lineLimit(1)
                                }

                                Spacer()

                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(formatShortDuration(entry.listenedSec))
                                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                        .foregroundColor(Color.white.opacity(0.75))
                                    Text(formatTimestamp(entry.startedAt))
                                        .font(.system(size: 10.5))
                                        .foregroundColor(Color.white.opacity(0.45))
                                }
                            }
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                }
            }
        }
        .padding(18)
        .glassCard(cornerRadius: 20)
    }

    // MARK: - Zustände
    private var loadingSkeleton: some View {
        VStack(spacing: 14) {
            ForEach(0..<3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 20)
                    .fill(Color.white.opacity(0.05))
                    .frame(height: 110)
            }
        }
    }

    private var offlineStatsBanner: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 32))
                .foregroundColor(Color.white.opacity(0.55))
            Text("Statistiken nur online verfügbar")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
            Text("Verbinde dich mit dem Server, um deinen vollständigen Hörverlauf und deine Auswertungen zu laden.")
                .font(.system(size: 13))
                .foregroundColor(Color.white.opacity(0.55))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .glassCard(cornerRadius: 20)
    }

    private var emptyStatsView: some View {
        VStack(spacing: 12) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 34))
                .foregroundColor(Color.white.opacity(0.55))
            Text("Noch keine qualifizierten Statistiken")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
            Text("Sobald du Titel mindestens 30 Sekunden lang anhörst, erscheinen hier deine Top-Genres, Künstler und dein Hörverlauf.")
                .font(.system(size: 13))
                .foregroundColor(Color.white.opacity(0.55))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .glassCard(cornerRadius: 20)
    }

    private func errorBanner(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 30))
                .foregroundColor(PortColors.errorRed)
            Text("Statistiken konnten nicht geladen werden")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.white)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundColor(Color.white.opacity(0.55))
                .multilineTextAlignment(.center)
            Button("Erneut versuchen") {
                Task { await loadStats(showSpinner: true) }
            }
            .font(.system(size: 13, weight: .bold))
            .foregroundColor(.black)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(PortColors.buttonPrimaryBg)
            .clipShape(Capsule())
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .glassCard(cornerRadius: 20)
    }

    // MARK: - Daten laden & Formatierung
    private func loadStats(showSpinner: Bool) async {
        guard sessionManager.allowsOnlineRequests else {
            await MainActor.run { self.isLoading = false }
            return
        }
        if showSpinner {
            await MainActor.run {
                self.isLoading = true
                self.loadError = nil
            }
        }
        let devFilter = onlyCurrentDevice ? MusicService.shared.currentDeviceId : nil
        let res = await MusicService.shared.fetchStatsSummary(
            range: selectedRange.rawValue,
            deviceId: devFilter,
            includeSkips: includeSkips,
            serverURL: serverURL,
            token: sessionManager.currentToken
        )
        await MainActor.run {
            self.isLoading = false
            if let data = res {
                self.summary = data
                self.loadError = nil
            } else if self.summary == nil {
                self.loadError = "Keine Antwort von \(serverURL)."
            }
        }
    }

    private func formatListenDuration(_ seconds: Double) -> String {
        let totalMins = Int((seconds / 60.0).rounded(.down))
        let hours = totalMins / 60
        let mins = totalMins % 60
        if hours > 0 {
            return "\(hours) Std. \(mins) Min."
        }
        if totalMins > 0 {
            return "\(totalMins) Min."
        }
        let secs = max(0, Int(seconds.rounded()))
        return "\(secs) Sek."
    }

    private func formatShortDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    private func formatPercent(_ ratio: Double) -> String {
        let normalized = ratio > 1.0 ? ratio : ratio * 100.0
        return "\(Int(normalized.rounded()))%"
    }

    private func formatTimestamp(_ epochMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(epochMs) / 1000.0)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        if Calendar.current.isDateInToday(date) {
            formatter.dateFormat = "HH:mm"
        } else {
            formatter.dateFormat = "dd.MM."
        }
        return formatter.string(from: date)
    }
}
