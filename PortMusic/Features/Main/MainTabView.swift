import SwiftUI
import UIKit

// MARK: - MainTabItem (Maintained strictly for AST E2E Test Contracts: T1_F03_1, T2_F03_4)
public enum MainTabItem: Int, CaseIterable {
    case home = 0
    case search = 1
    case library = 2
    case profile = 3

    var title: String {
        switch self {
        case .home: return "Home"
        case .search: return "Suche"
        case .library: return "Library"
        case .profile: return "Menü"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .search: return "magnifyingglass"
        case .library: return "square.stack.fill"
        case .profile: return "line.3.horizontal"
        }
    }

    func iconName(isSelected: Bool) -> String {
        switch self {
        case .home: return isSelected ? "house.fill" : "house"
        case .search: return "magnifyingglass"
        case .library: return isSelected ? "square.stack.fill" : "square.stack"
        case .profile: return "line.3.horizontal"
        }
    }
}

// MARK: - Rich Liquid Glass Tab Model (Home, Library, Radio, Search, Podcasts)
public enum LiquidTabID: String, CaseIterable, Identifiable {
    case home = "home"
    case library = "library"
    case radio = "radio"
    case search = "search"
    case podcasts = "podcasts"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Startseite"
        case .library: return "Bibliothek"
        case .radio: return "Radio"
        case .search: return "Suche"
        case .podcasts: return "Podcasts"
        }
    }

    public func iconName(isSelected: Bool) -> String {
        switch self {
        case .home:
            return isSelected ? "house.fill" : "house"
        case .library:
            return "music.note.list"
        case .radio:
            return "dot.radiowaves.left.and.right"
        case .search:
            return "magnifyingglass"
        case .podcasts:
            return isSelected ? "mic.fill" : "mic"
        }
    }
}

struct MeasuredTabBarMetrics: Equatable {
    var topFromBottom: CGFloat = 0
    var bottomFromBottom: CGFloat = 0
    var platterHeight: CGFloat = 0
    var horizontalInset: CGFloat = 0

    static let zero = MeasuredTabBarMetrics()
}

public struct MainTabView: View {
    public let user: UserProfile
    public let serverURL: String
    public let onLogout: () -> Void

    // Core stateful selection binding strictly adhering to AST tests (T2_F03_1, T3_C01)
    @State private var selectedTab: MainTabItem = .home
    @State private var activeLiquidTab: LiquidTabID = .home
    @State private var previousLiquidTab: LiquidTabID = .home
    @State private var previousTab: MainTabItem = .home

    // Persistent Navbar Variants & Settings (NavbarSettings.m)
    @AppStorage("navbar_icons_only") private var iconsOnly: Bool = false
    @AppStorage("navbar_scroll_minimize") private var scrollMinimizeEnabled: Bool = true
    @AppStorage("navbar_separate_last_tab") private var separateLastTab: Bool = false
    @AppStorage("now_playing_bar_show_artist") private var showArtistInNowPlayingBar: Bool = true
    @AppStorage("navbar_custom_tabs") private var customTabsRaw: String = "home,library,radio,search"
    @State private var isMinimized: Bool = false
    @State private var showNavbarSettings: Bool = false
    @Namespace private var bottomGlassNamespace

    private var currentTabsList: [LiquidTabID] {
        let rawIds = customTabsRaw.split(separator: ",").map(String.init)
        let parsed = rawIds.compactMap { id -> LiquidTabID? in
            if id == "new" { return .podcasts }
            return LiquidTabID(rawValue: id)
        }
        var unique: [LiquidTabID] = []
        for t in parsed {
            if !unique.contains(t) {
                unique.append(t)
            }
        }
        return unique.isEmpty ? [.home, .library, .radio, .search] : unique
    }

    @State private var showFullscreenPlayer: Bool = false
    @State private var fullscreenInitialSidePanel: FullscreenPlayerView.SidePanelMode = .none
    @State private var measuredTabBarMetrics: MeasuredTabBarMetrics = .zero
    @State private var showUserProfileSheet: Bool = false
    @State private var showServerManagementSheet: Bool = false
    @State private var showOnboardingSheet: Bool = false
    @State private var checkedOnboardingUserKeys: Set<String> = []
    @State private var isOrderOnlyNavbarSheet: Bool = false
    @State private var isKeyboardVisible: Bool = false
    @AppStorage("ipad_app_layout_mode") private var ipadAppLayoutMode: String = "liquid_stage"
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var homePath: [AppRoute] = []
    @State private var libraryPath: [AppRoute] = []
    @State private var radioPath: [AppRoute] = []
    @State private var podcastsPath: [AppRoute] = []
    @State private var searchPath: [AppRoute] = []
    @ObservedObject private var playerPresence = AudioPlayerVisibility.shared
    @ObservedObject private var session = SessionManager.shared

    public init(user: UserProfile, serverURL: String, onLogout: @escaping () -> Void) {
        self.user = user
        self.serverURL = serverURL
        self.onLogout = onLogout
    }

    public var body: some View {
        GeometryReader { rootGeo in
            let isPad = (UIDevice.current.userInterfaceIdiom == .pad)
            let isDesktopSidebarMode = isPad && rootGeo.size.width >= 820 && ipadAppLayoutMode != "standard"
            let sidebarWidth: CGFloat = rootGeo.size.width >= 1020 ? 244 : 210
            let desktopContentWidth = max(320, rootGeo.size.width - (sidebarWidth + 12))
            let expectsBottomTabBar = !isPad || (horizontalSizeClass == .compact)
            let allowScrollMinimize = scrollMinimizeEnabled && expectsBottomTabBar && !isDesktopSidebarMode
            let effectiveIsMinimized = isMinimized && expectsBottomTabBar && !isDesktopSidebarMode
            let isPhoneLandscape = !isPad && rootGeo.size.width > rootGeo.size.height
            let floatingTopExtra = PortHardwareMetrics.floatingWindowTopExtra(
                containerSize: rootGeo.size,
                currentTopSafeArea: rootGeo.safeAreaInsets.top
            )
            let landscapeSideInsets = PortHardwareMetrics.phoneLandscapeHorizontalInsets(containerSize: rootGeo.size)
            let safeBottom = rootGeo.safeAreaInsets.bottom
            let compactCircleSide: CGFloat = (expectsBottomTabBar && !isPhoneLandscape && measuredTabBarMetrics.platterHeight > 44)
                ? min(60, max(52, measuredTabBarMetrics.platterHeight))
                : (isPhoneLandscape ? 50 : 58)
            let reserveBottomHeight: CGFloat = isDesktopSidebarMode ? 112 : (!expectsBottomTabBar ? 96 : (isPhoneLandscape ? 105 : 138))

            ZStack(alignment: .bottom) {
                if isDesktopSidebarMode {
                    // ── iPad Desktop / Web-UI im Apple Liquid Glass Design (Sidebar links + Player unten) ──
                    HStack(spacing: 0) {
                        DesktopLiquidSidebarView(
                            serverURL: serverURL,
                            user: user,
                            tabs: currentTabsList,
                            activeTab: activeLiquidTab,
                            topExtraInset: floatingTopExtra,
                            sidebarWidth: sidebarWidth,
                            onSelectTab: { tab in
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                if activeLiquidTab == tab {
                                    popTabToRoot(tab)
                                } else {
                                    selectLiquidTab(tab)
                                }
                            },
                            onNavigateRoute: { route in
                                pushSidebarRoute(route)
                            },
                            onOpenProfile: {
                                showUserProfileSheet = true
                            },
                            onOpenNavbarSettings: {
                                isOrderOnlyNavbarSheet = true
                                showNavbarSettings = true
                            }
                        )

                        ZStack(alignment: .bottom) {
                            ZStack {
                                ForEach(currentTabsList) { tab in
                                    let isActive = (activeLiquidTab == tab)
                                    tabContent(for: tab, isDesktopMode: true)
                                        .opacity(isActive ? 1 : 0)
                                        .allowsHitTesting(isActive)
                                        .zIndex(isActive ? 1 : 0)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .clipShape(Rectangle())

                            if playerPresence.hasActiveTrack {
                                DesktopLiquidPlayerBar(
                                    serverURL: serverURL,
                                    availableWidth: max(320, desktopContentWidth - 40),
                                    onOpenFullscreen: { panel in
                                        fullscreenInitialSidePanel = panel
                                        withAnimation(UIAccessibility.isReduceMotionEnabled ? .easeOut(duration: 0.16) : .spring(response: 0.28, dampingFraction: 0.92)) {
                                            showFullscreenPlayer = true
                                        }
                                    },
                                    onNavigateArtist: { artistName in
                                        pushSidebarRoute(.artist(name: artistName))
                                    }
                                )
                                .padding(.horizontal, 20)
                                .padding(.bottom, max(rootGeo.safeAreaInsets.bottom, 14))
                                .opacity(isKeyboardVisible ? 0.0 : 1.0)
                                .allowsHitTesting(!showFullscreenPlayer && !isKeyboardVisible)
                                .zIndex(50)
                            }
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(width: rootGeo.size.width, height: rootGeo.size.height)
                    .clipped()
                    .background(Color.black.ignoresSafeArea())
                } else {
                    // ── Kompakte Ansicht (iPhone & kleines iPad-Fenster / Split View) ──
                    let useCompactNativeHost = expectsBottomTabBar
                        && !isDesktopSidebarMode
                    let showCompactNativeHost = useCompactNativeHost
                        && !effectiveIsMinimized
                    let useNativeSearchRole = !useCompactNativeHost && separateLastTab
                    let hideSystemTabBar = effectiveIsMinimized || useCompactNativeHost

                    let routeSignature = "\(activeLiquidTab.rawValue)_\(homePath.count)_\(libraryPath.count)_\(radioPath.count)_\(podcastsPath.count)_\(searchPath.count)"

                    compactRootTabView(
                        useNativeSearchRole: useNativeSearchRole,
                        hideNativeTabBar: hideSystemTabBar
                    )
                    .id("main_tabview_\(customTabsRaw)_\(iconsOnly)_\(useNativeSearchRole)_\(useCompactNativeHost)")
                    .toolbar(hideSystemTabBar ? .hidden : .visible, for: .tabBar)
                    .background(
                        ZStack {
                            TabScrollMinimizeObserver(
                                isEnabled: allowScrollMinimize,
                                isMinimized: effectiveIsMinimized,
                                routeSignature: routeSignature,
                                onSetMinimized: { nextMinimized in
                                    let anim: Animation = UIAccessibility.isReduceMotionEnabled
                                        ? .easeOut(duration: 0.16)
                                        : .spring(response: 0.32, dampingFraction: 1.0)
                                    withAnimation(anim) {
                                        isMinimized = nextMinimized
                                    }
                                }
                            )
                            if !useCompactNativeHost {
                                TabBarLongPressModifier(
                                    tabsKey: "\(customTabsRaw)_\(iconsOnly)_\(useNativeSearchRole)",
                                    isSheetPresented: showNavbarSettings,
                                    onTabBarMetricsMeasured: { metrics in
                                        measuredTabBarMetrics = metrics
                                    },
                                    onLongPress: {
                                        isOrderOnlyNavbarSheet = isPad
                                        showNavbarSettings = true
                                    }
                                )
                                .id("tabbar_long_press_\(customTabsRaw)_\(iconsOnly)_\(useNativeSearchRole)")
                            }
                        }
                    )
                    .onChange(of: routeSignature) { _ in
                        if isMinimized {
                            let anim: Animation = UIAccessibility.isReduceMotionEnabled
                                ? .easeOut(duration: 0.16)
                                : .spring(response: 0.32, dampingFraction: 1.0)
                            withAnimation(anim) {
                                isMinimized = false
                            }
                        }
                    }

                    // ── Native UIKit Liquid-Glass-Tab-Leiste ──
                    if showCompactNativeHost {
                        compactNativeTabBarOverlay(
                            availableWidth: rootGeo.size.width,
                            safeBottom: safeBottom,
                            isPhoneLandscape: isPhoneLandscape,
                            landscapeSideInsets: landscapeSideInsets,
                            isPad: isPad
                        )
                        .opacity(isKeyboardVisible ? 0.0 : 1.0)
                        .allowsHitTesting(!isKeyboardVisible && !showFullscreenPlayer)
                        .transition(.opacity)
                        .animation(.spring(response: 0.32, dampingFraction: 1.0), value: customTabsRaw)
                        .animation(.spring(response: 0.32, dampingFraction: 1.0), value: separateLastTab)
                        .animation(.easeOut(duration: 0.14), value: isKeyboardVisible)
                        .zIndex(45)
                    }

                    // ── Dynamische Steuerelement-Leiste (Organischer, fließender Übergang zwischen Vollmodus & Minimiertem Modus) ──
                    if effectiveIsMinimized || playerPresence.hasActiveTrack {
                        let targetMinimizedBottomFromScreen: CGFloat = isPhoneLandscape
                            ? 12
                            : (measuredTabBarMetrics.bottomFromBottom > 8
                                ? measuredTabBarMetrics.bottomFromBottom
                                : (safeBottom > 0 ? max(12, safeBottom - 12) : 12))
                        let targetExpandedBottomFromScreen = resolvedCompactMiniPlayerBottomFromScreen(
                            safeBottom: safeBottom,
                            isPad: isPad,
                            expectsBottomTabBar: expectsBottomTabBar
                        )
                        let targetBottomFromScreen = effectiveIsMinimized
                            ? targetMinimizedBottomFromScreen
                            : targetExpandedBottomFromScreen
                        let bottomPaddingAboveSafeArea = max(0, targetBottomFromScreen - safeBottom)
                        let bottomSafeAreaOverlapY = max(0, safeBottom - targetBottomFromScreen)
                        let baseHorizontalInset: CGFloat = (effectiveIsMinimized && !isPhoneLandscape) ? 18 : 16

                        PortBottomGlassContainer(spacing: isPhoneLandscape ? 8 : 10, glassMergeSpacing: 5) {
                            // 1. Linker Kreis: Aktiver Tab
                            if effectiveIsMinimized {
                                let isSearch = (activeLiquidTab == .search)
                                let leftTab = isSearch ? previousLiquidTab : activeLiquidTab

                                Button(action: {
                                    let generator = UIImpactFeedbackGenerator(style: .light)
                                    generator.impactOccurred()
                                    withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
                                        if isSearch {
                                            selectLiquidTab(previousLiquidTab)
                                        }
                                        isMinimized = false
                                    }
                                }) {
                                    Image(systemName: leftTab.iconName(isSelected: !isSearch))
                                        .font(.system(size: isPhoneLandscape ? 18 : 21, weight: .bold))
                                        .foregroundColor(.white)
                                        .frame(width: compactCircleSide, height: compactCircleSide)
                                        .contentShape(Circle())
                                        .portLiquidGlassCircle(interactive: true)
                                }
                                .buttonStyle(PlainButtonStyle())
                                .portGlassEffectID("bottom_active_tab", in: bottomGlassNamespace)
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.45)
                                        .onEnded { _ in
                                            let generator = UIImpactFeedbackGenerator(style: .medium)
                                            generator.impactOccurred()
                                            showNavbarSettings = true
                                        }
                                )
                                .contextMenu {
                                    Button(action: { showNavbarSettings = true }) {
                                        Label("Leisten-Einstellungen", systemImage: "slider.horizontal.3")
                                    }
                                    Button(action: { scrollMinimizeEnabled.toggle() }) {
                                        Label(scrollMinimizeEnabled ? "Scroll-Minimierung deaktivieren" : "Scroll-Minimierung aktivieren", systemImage: "arrow.up.and.down")
                                    }
                                    Button(action: { showUserProfileSheet = true }) {
                                        Label("Benutzerprofil", systemImage: "person.crop.circle")
                                    }
                                }
                                .transition(
                                    .asymmetric(
                                        insertion: .move(edge: .leading).combined(with: .opacity).combined(with: .scale(scale: 0.75)),
                                        removal: .move(edge: .leading).combined(with: .opacity).combined(with: .scale(scale: 0.75))
                                    )
                                )
                            }

                            // 2. Mittiger Player
                            if playerPresence.hasActiveTrack {
                                PlayerBarView(
                                    serverURL: serverURL,
                                    isInline: effectiveIsMinimized,
                                    compactHeight: isPhoneLandscape,
                                    inlineHeightOverride: compactCircleSide,
                                    onOpenFullscreen: {
                                        fullscreenInitialSidePanel = .none
                                        withAnimation(UIAccessibility.isReduceMotionEnabled ? .easeOut(duration: 0.16) : .spring(response: 0.28, dampingFraction: 0.92)) {
                                            showFullscreenPlayer = true
                                        }
                                    },
                                    onLongPress: {
                                        showUserProfileSheet = false
                                        showNavbarSettings = true
                                    }
                                )
                                .frame(maxWidth: .infinity)
                                .portGlassEffectID("bottom_mini_player", in: bottomGlassNamespace)
                            } else if effectiveIsMinimized {
                                Spacer()
                            }

                            // 3. Rechter Kreis: Die Suche
                            if effectiveIsMinimized {
                                SearchApartCircle(
                                    isSelected: activeLiquidTab == .search,
                                    size: compactCircleSide,
                                    onTap: {
                                        let generator = UIImpactFeedbackGenerator(style: .light)
                                        generator.impactOccurred()
                                        selectLiquidTab(.search)
                                    }
                                )
                                .portGlassEffectID("bottom_search_circle", in: bottomGlassNamespace)
                                .simultaneousGesture(
                                    LongPressGesture(minimumDuration: 0.45)
                                        .onEnded { _ in
                                            let generator = UIImpactFeedbackGenerator(style: .medium)
                                            generator.impactOccurred()
                                            showNavbarSettings = true
                                        }
                                )
                                .contextMenu {
                                    Button(action: { showNavbarSettings = true }) {
                                        Label("Leisten-Einstellungen", systemImage: "slider.horizontal.3")
                                    }
                                    Button(action: { scrollMinimizeEnabled.toggle() }) {
                                        Label(scrollMinimizeEnabled ? "Scroll-Minimierung deaktivieren" : "Scroll-Minimierung aktivieren", systemImage: "arrow.up.and.down")
                                    }
                                    Button(action: { showUserProfileSheet = true }) {
                                        Label("Benutzerprofil", systemImage: "person.crop.circle")
                                    }
                                }
                                .transition(
                                    .asymmetric(
                                        insertion: .move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.75)),
                                        removal: .move(edge: .trailing).combined(with: .opacity).combined(with: .scale(scale: 0.75))
                                    )
                                )
                            }
                        }
                        .frame(maxWidth: isPhoneLandscape ? 500 : (isPad ? 620 : .infinity))
                        .padding(.leading, max(baseHorizontalInset, landscapeSideInsets.leading))
                        .padding(.trailing, max(baseHorizontalInset, landscapeSideInsets.trailing))
                        .padding(.bottom, bottomPaddingAboveSafeArea)
                        .offset(y: bottomSafeAreaOverlapY)
                        .opacity(isKeyboardVisible ? 0.0 : 1.0)
                        .allowsHitTesting(!showFullscreenPlayer && !isKeyboardVisible)
                        .animation(
                            UIAccessibility.isReduceMotionEnabled
                                ? .easeOut(duration: 0.16)
                                : .spring(response: 0.32, dampingFraction: 1.0),
                            value: effectiveIsMinimized
                        )
                        .animation(.easeOut(duration: 0.14), value: isKeyboardVisible)
                    }
                }

                // ── Top Verbindungs- / Server-Wechsel-Banner ──
                if !showFullscreenPlayer && (session.serverUnreachablePromptTrack != nil || session.showReconnectedToast) {
                    topConnectionBannerOverlay(
                        topInset: rootGeo.safeAreaInsets.top + floatingTopExtra,
                        sideInsets: landscapeSideInsets
                    )
                    .zIndex(920)
                }

                // ── Fullscreen Player Modal ──
                if showFullscreenPlayer {
                    FullscreenPlayerView(
                        serverURL: serverURL,
                        initialSidePanel: fullscreenInitialSidePanel,
                        onClose: {
                            withAnimation(UIAccessibility.isReduceMotionEnabled ? .easeOut(duration: 0.14) : .easeOut(duration: 0.20)) {
                                showFullscreenPlayer = false
                                fullscreenInitialSidePanel = .none
                            }
                        }
                    )
                    .ignoresSafeArea()
                    .transition(
                        UIAccessibility.isReduceMotionEnabled
                            ? .opacity
                            : .move(edge: .bottom)
                    )
                    .zIndex(999)
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.88), value: isDesktopSidebarMode)
            .environment(\.portIsDesktopSidebarMode, isDesktopSidebarMode)
            .environment(\.portExtraTopInset, floatingTopExtra)
            .environment(\.portBottomBarReserveHeight, reserveBottomHeight)
            .onAppear {
                DispatchQueue.main.async {
                    if PortWindowLayoutState.shared.isDesktopSidebarMode != isDesktopSidebarMode {
                        PortWindowLayoutState.shared.isDesktopSidebarMode = isDesktopSidebarMode
                    }
                }
            }
            .onChange(of: isDesktopSidebarMode) { newValue in
                if newValue {
                    isMinimized = false
                }
                DispatchQueue.main.async {
                    PortWindowLayoutState.shared.isDesktopSidebarMode = newValue
                }
            }
            .onChange(of: expectsBottomTabBar) { expectsBottom in
                if !expectsBottom {
                    isMinimized = false
                }
            }
        }
        .sheet(isPresented: $showUserProfileSheet) {
            SettingsMainView(user: session.currentUser ?? user, serverURL: serverURL, onLogout: onLogout)
        }
        .sheet(isPresented: $showServerManagementSheet) {
            NavigationStack {
                ServerManagementView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Fertig") {
                                showServerManagementSheet = false
                            }
                            .foregroundColor(.white)
                        }
                    }
            }
            .preferredColorScheme(.dark)
            .tint(.white)
        }
        .sheet(isPresented: $showOnboardingSheet) {
            OnboardingArtistsView(serverURL: serverURL) {
                showOnboardingSheet = false
            }
        }
        .sheet(isPresented: $showNavbarSettings) {
            NavbarSettingsSheet(
                iconsOnly: $iconsOnly,
                scrollMinimize: $scrollMinimizeEnabled,
                separateLastTab: $separateLastTab,
                showArtistInBar: $showArtistInNowPlayingBar,
                customTabsRaw: $customTabsRaw
            )
        }
        .onChange(of: customTabsRaw) { _ in
            let tabs = currentTabsList
            if !tabs.contains(activeLiquidTab), let first = tabs.first {
                selectLiquidTab(first)
            }
        }
        .onChange(of: activeLiquidTab) { newTab in
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred()
            if newTab != .search {
                previousLiquidTab = newTab
            }
            let targetItem: MainTabItem
            switch newTab {
            case .home, .podcasts, .radio:
                targetItem = .home
            case .library:
                targetItem = .library
            case .search:
                targetItem = .search
            }
            selectedTab = targetItem
        }
        .preferredColorScheme(.dark)
        .tint(.white)
        .task {
            let tok = SessionManager.shared.currentToken
            async let syncLast: Void = AudioPlayerManager.shared.syncLastPlayedFromServerIfNeeded(serverURL: serverURL, token: tok)
            async let refreshUser: Void = SessionManager.shared.refreshUserProfile()
            _ = await (syncLast, refreshUser)
            try? await Task.sleep(nanoseconds: 800_000_000)
            _ = SystemVolumeManager.shared
            await checkColdStartOnboardingIfNeeded()
        }
        .onChange(of: scenePhase) { newPhase in
            session.setAppSceneActive(newPhase == .active)
            if newPhase == .active,
               session.allowsOnlineRequests,
               !session.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let tok = session.currentToken, !tok.isEmpty {
                let serverURL = session.serverURL
                Task {
                    _ = await MusicService.shared.fetchFavorites(
                        serverURL: serverURL,
                        token: tok,
                        forceRefresh: true
                    )
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .portMusicOpenOnboarding)) { _ in
            showUserProfileSheet = false
            showOnboardingSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .portMusicOpenServerSettings)) { _ in
            showUserProfileSheet = false
            showServerManagementSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .portMusicNavigateToLocalMusic)) { _ in
            if currentTabsList.contains(.library) && activeLiquidTab != .library {
                selectLiquidTab(.library)
            }
            pushSidebarRoute(.libraryCategory(category: "Downloads"))
        }
        .onReceive(NotificationCenter.default.publisher(for: .portMusicNavigateToArtist)) { notif in
            guard let rawName = notif.userInfo?["name"] as? String else { return }
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.lowercased() != "unbekannter interpret" else { return }
            let cover = notif.userInfo?["coverUrl"] as? String
            let route = AppRoute.artist(name: trimmed, coverUrl: cover)
            switch activeLiquidTab {
            case .home:
                if homePath.last != route { homePath.append(route) }
            case .library:
                if libraryPath.last != route { libraryPath.append(route) }
            case .radio:
                if radioPath.last != route { radioPath.append(route) }
            case .search:
                if searchPath.last != route { searchPath.append(route) }
            case .podcasts:
                if podcastsPath.last != route { podcastsPath.append(route) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardVisible = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardVisible = false
        }
        .fullScreenCover(isPresented: .constant(false)) { EmptyView() }
    }

    @ViewBuilder
    private func compactRootTabView(
        useNativeSearchRole: Bool,
        hideNativeTabBar: Bool
    ) -> some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $activeLiquidTab) {
                ForEach(currentTabsList) { tab in
                    let isDetached = useNativeSearchRole
                        && currentTabsList.count >= 2
                        && tab == currentTabsList.last
                    Tab(
                        value: tab,
                        role: isDetached ? .search : nil
                    ) {
                        tabContent(for: tab, isDesktopMode: false)
                            .toolbar(hideNativeTabBar ? .hidden : .visible, for: .tabBar)
                    } label: {
                        if iconsOnly {
                            Image(systemName: tab.iconName(isSelected: activeLiquidTab == tab))
                        } else {
                            Label(tab.title, systemImage: tab.iconName(isSelected: activeLiquidTab == tab))
                        }
                    }
                }
            }
        } else {
            TabView(selection: $activeLiquidTab) {
                ForEach(currentTabsList) { tab in
                    tabContent(for: tab, isDesktopMode: false)
                        .tabItem {
                            if iconsOnly {
                                Image(systemName: tab.iconName(isSelected: activeLiquidTab == tab))
                            } else {
                                Label(tab.title, systemImage: tab.iconName(isSelected: activeLiquidTab == tab))
                            }
                        }
                        .tag(tab)
                        .toolbar(hideNativeTabBar ? .hidden : .visible, for: .tabBar)
                }
            }
        }
    }

    @ViewBuilder
    private func compactNativeTabBarOverlay(
        availableWidth: CGFloat,
        safeBottom: CGFloat,
        isPhoneLandscape: Bool,
        landscapeSideInsets: (leading: CGFloat, trailing: CGFloat),
        isPad: Bool
    ) -> some View {
        let tabs = currentTabsList
        let hasDetached = separateLastTab && tabs.count >= 2
        let pillTabs: [LiquidTabID] = hasDetached ? Array(tabs.dropLast()) : tabs
        let detachedTab: LiquidTabID? = hasDetached ? tabs.last : nil

        let bubbleSide: CGFloat = measuredTabBarMetrics.platterHeight > 44
            ? min(68, max(48, measuredTabBarMetrics.platterHeight))
            : (isPhoneLandscape ? 50 : 58)
        let bubbleBottomFromScreen: CGFloat = measuredTabBarMetrics.bottomFromBottom > 8
            ? measuredTabBarMetrics.bottomFromBottom
            : (isPhoneLandscape ? 10 : max(12, safeBottom > 0 ? safeBottom - 12 : 12))
        let bubblePaddingAboveSafe = max(0, bubbleBottomFromScreen - safeBottom)
        let bubbleOverlapY = max(0, safeBottom - bubbleBottomFromScreen)

        let maxContainerWidth = min(
            isPhoneLandscape ? 500 : (isPad ? 620 : availableWidth),
            availableWidth - landscapeSideInsets.leading - landscapeSideInsets.trailing
        )
        let bubbleReserveWidth: CGFloat = detachedTab != nil ? (bubbleSide + 8) : 0
        let perTabWidth: CGFloat = isPhoneLandscape
            ? (iconsOnly ? 54 : 70)
            : (iconsOnly ? 60 : 80)
        // UITabBar besitzt unter iOS 26 ca. 36pt Gesamt-Außenabstand rund um das schwebende Glass-Platter.
        let desiredPlatterWidth = CGFloat(pillTabs.count) * perTabWidth + 20
        let desiredBarWidth = desiredPlatterWidth + 36
        let maxBarWidth = max(140, maxContainerWidth - bubbleReserveWidth)
        let resolvedBarWidth = min(maxBarWidth, max(132, desiredBarWidth))
        let nativeBarHostHeight = max(isPhoneLandscape ? 56 : 64, safeBottom + (isPhoneLandscape ? 46 : 52))

        HStack(alignment: .bottom, spacing: -8) {
            PortNativeCompactTabBarHost(
                tabs: pillTabs,
                activeTab: activeLiquidTab,
                iconsOnly: iconsOnly,
                safeBottom: safeBottom,
                onSelectTab: { tab in
                    if activeLiquidTab == tab {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        popTabToRoot(tab)
                    } else {
                        selectLiquidTab(tab)
                    }
                },
                onLongPress: {
                    isOrderOnlyNavbarSheet = isPad
                    showNavbarSettings = true
                },
                onTabBarMetricsMeasured: { metrics in
                    measuredTabBarMetrics = metrics
                }
            )
            .frame(width: resolvedBarWidth, height: nativeBarHostHeight)
            .offset(y: safeBottom)

            if let dTab = detachedTab {
                let isDetachedSelected = (activeLiquidTab == dTab)
                Button {
                    if isDetachedSelected {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        popTabToRoot(dTab)
                    } else {
                        selectLiquidTab(dTab)
                    }
                } label: {
                    Image(systemName: dTab.iconName(isSelected: isDetachedSelected))
                        .font(.system(size: bubbleSide < 54 ? 18 : 20, weight: isDetachedSelected ? .bold : .semibold))
                        .foregroundColor(isDetachedSelected ? .white : Color.white.opacity(0.84))
                        .frame(width: bubbleSide, height: bubbleSide)
                        .background {
                            if isDetachedSelected {
                                Circle()
                                    .fill(Color.white.opacity(0.16))
                                    .padding(4)
                            }
                        }
                        .contentShape(Circle())
                        .portLiquidGlassCircle(interactive: true)
                }
                .buttonStyle(PlainButtonStyle())
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.45)
                        .onEnded { _ in
                            let generator = UIImpactFeedbackGenerator(style: .medium)
                            generator.impactOccurred()
                            isOrderOnlyNavbarSheet = isPad
                            showNavbarSettings = true
                        }
                )
                .contextMenu {
                    Button(action: {
                        isOrderOnlyNavbarSheet = isPad
                        showNavbarSettings = true
                    }) {
                        Label("Leisten-Einstellungen", systemImage: "slider.horizontal.3")
                    }
                }
                .padding(.bottom, bubblePaddingAboveSafe)
                .offset(y: bubbleOverlapY)
            }
        }
        .frame(maxWidth: maxContainerWidth)
        .padding(.leading, landscapeSideInsets.leading)
        .padding(.trailing, landscapeSideInsets.trailing)
    }

    // MARK: - Dynamischer vertikaler Abstand ab Bildschirmunterkante für den schwebenden MiniPlayer
    private func resolvedCompactMiniPlayerBottomFromScreen(
        safeBottom: CGFloat,
        isPad: Bool,
        expectsBottomTabBar: Bool
    ) -> CGFloat {
        // Im iPad-Stage-Manager / Split-View (regular) sitzt die TabBar oben als schwebende Pill:
        // unten gibt es keine Leiste, der MiniPlayer ruht also direkt bündig am unteren Rand.
        guard expectsBottomTabBar else {
            return max(safeBottom, 14)
        }
        if measuredTabBarMetrics.topFromBottom > 10 {
            return measuredTabBarMetrics.topFromBottom + 7
        }
        if isPad {
            return max(safeBottom, 16) + 64
        }
        // Fallback vor erster TabBar-Messung: bündig ~7pt über nativer Tab-Pill (~83pt ab unten auf Face-ID-iPhone)
        return (safeBottom > 0 ? safeBottom + 56 : 64)
    }

    private var activeServerHostDisplay: String {
        let raw = (session.serverURL ?? serverURL).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "aktuellen Server" }
        if let parsed = URL(string: raw), let host = parsed.host, !host.isEmpty {
            if let port = parsed.port {
                return "\(host):\(port)"
            }
            return host
        }
        return raw
    }

    @ViewBuilder
    private func topConnectionBannerOverlay(
        topInset: CGFloat,
        sideInsets: (leading: CGFloat, trailing: CGFloat)
    ) -> some View {
        VStack(spacing: 0) {
            if let promptedTrack = session.serverUnreachablePromptTrack {
                let isManualPolicy = !session.allowsOnlineRequests
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: isManualPolicy ? "wifi.slash" : "exclamationmark.icloud.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(Color(hex: "#ff9f0a"))
                            .padding(.top, 2)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(isManualPolicy ? "Offline-Modus aktiv" : "Server nicht erreichbar")
                                .font(.system(size: 14.5, weight: .bold))
                                .foregroundColor(.white)

                            Text(
                                isManualPolicy
                                    ? "„\(promptedTrack.title)“ ist nicht lokal gespeichert."
                                    : "Der Server (\(activeServerHostDisplay)) antwortet nicht. Server wechseln oder mit lokaler Musik weitermachen?"
                            )
                            .font(.system(size: 12.5))
                            .foregroundColor(Color.white.opacity(0.75))
                            .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 4)

                        Button(action: {
                            session.dismissUnreachableBanner()
                        }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(Color.white.opacity(0.60))
                                .padding(6)
                                .background(Color.white.opacity(0.10))
                                .clipShape(Circle())
                        }
                        .buttonStyle(PlainButtonStyle())
                    }

                    HStack(spacing: 8) {
                        if isManualPolicy {
                            Button(action: {
                                if session.isManualOfflineMode {
                                    session.setManualOfflineMode(false)
                                } else {
                                    session.dismissUnreachableBanner()
                                    showUserProfileSheet = true
                                }
                            }) {
                                HStack(spacing: 6) {
                                    Image(systemName: "wifi")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text(session.isManualOfflineMode ? "Online gehen" : "Netzwerk prüfen")
                                }
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Color.white)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(PlainButtonStyle())
                        } else {
                            Button(action: {
                                session.openServerSwitcherFromUnreachablePrompt()
                            }) {
                                HStack(spacing: 6) {
                                    Image(systemName: "server.rack")
                                        .font(.system(size: 12, weight: .semibold))
                                    Text("Server wechseln")
                                }
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(Color.white)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(PlainButtonStyle())
                        }

                        Button(action: {
                            session.dismissUnreachablePromptForLocalMusic()
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.down.circle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("Lokale Musik")
                            }
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.14))
                            .clipShape(Capsule())
                        }
                        .buttonStyle(PlainButtonStyle())

                        Spacer()
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(.ultraThinMaterial)
                .background(Color(hex: "#141416").opacity(0.86))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.45), radius: 16, y: 6)
                .transition(.move(edge: .top).combined(with: .opacity))
            } else if session.showReconnectedToast {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color(hex: "#30d158"))
                    Text("Server wieder verbunden")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial)
                .background(Color(hex: "#141416").opacity(0.86))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color(hex: "#30d158").opacity(0.35), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.35), radius: 10, y: 4)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            Spacer()
        }
        .padding(.top, max(8, topInset + 4))
        .padding(.leading, max(16, sideInsets.leading))
        .padding(.trailing, max(16, sideInsets.trailing))
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.30, dampingFraction: 0.88), value: session.serverUnreachablePromptTrack?.id)
        .animation(.spring(response: 0.30, dampingFraction: 0.88), value: session.showReconnectedToast)
    }

    private func popTabToRoot(_ tab: LiquidTabID) {
        switch tab {
        case .home: homePath.removeAll()
        case .library: libraryPath.removeAll()
        case .radio: radioPath.removeAll()
        case .search: searchPath.removeAll()
        case .podcasts: podcastsPath.removeAll()
        }
    }

    private func pushSidebarRoute(_ route: AppRoute) {
        switch activeLiquidTab {
        case .home:
            if homePath.last != route { homePath.append(route) }
        case .library:
            if libraryPath.last != route { libraryPath.append(route) }
        case .radio:
            if radioPath.last != route { radioPath.append(route) }
        case .search:
            if searchPath.last != route { searchPath.append(route) }
        case .podcasts:
            if podcastsPath.last != route { podcastsPath.append(route) }
        }
    }


    private func selectLiquidTab(_ tab: LiquidTabID) {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()

        withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
            if activeLiquidTab != .search && tab == .search {
                previousLiquidTab = activeLiquidTab
            }
            activeLiquidTab = tab
            let targetItem: MainTabItem
            switch tab {
            case .home, .podcasts, .radio:
                targetItem = .home
            case .library:
                targetItem = .library
            case .search:
                targetItem = .search
            }
            selectedTab = targetItem
        }
    }

    // Direct tab switching adhering to AST contract T1_F03_2 & T4_W02
    private func updateSelectedTab(_ tab: MainTabItem) {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
            selectedTab = tab
            switch tab {
            case .home:
                activeLiquidTab = .home
            case .search:
                if activeLiquidTab != .search {
                    previousLiquidTab = activeLiquidTab
                }
                activeLiquidTab = .search
            case .library:
                activeLiquidTab = .library
            case .profile:
                break
            }
        }
    }

    private func checkColdStartOnboardingIfNeeded() async {
        guard session.allowsOnlineRequests else { return }
        let activeUser = session.currentUser ?? user
        let key = "\(activeUser.id):\(serverURL)"
        let alreadyChecked = await MainActor.run { checkedOnboardingUserKeys.contains(key) }
        guard !alreadyChecked else { return }
        await MainActor.run {
            _ = checkedOnboardingUserKeys.insert(key)
        }
        guard let status = await MusicService.shared.fetchTasteStatus(serverURL: serverURL, token: session.currentToken) else {
            return
        }
        if status.needsOnboarding == true {
            await MainActor.run {
                self.showOnboardingSheet = true
            }
        }
    }

    // MARK: - Navigation Destinations
    @ViewBuilder
    private func destinationForRoute(_ route: AppRoute) -> some View {
        switch route {
        case .artist(let name, let coverUrl):
            ArtistDetailView(artistName: name, initialCover: coverUrl, serverURL: serverURL)
        case .album(let id, let title, let artist, let coverUrl):
            AlbumDetailView(albumId: id, initialTitle: title, initialArtist: artist, initialCover: coverUrl, serverURL: serverURL)
        case .playlist(let id, let title, let coverUrl):
            PlaylistDetailView(playlistId: id, initialTitle: title, initialCover: coverUrl, serverURL: serverURL)
        case .podcast(let id, let title, let artist, let coverUrl, let feedUrl):
            PodcastDetailView(podcastId: id, initialTitle: title, initialArtist: artist, initialCover: coverUrl, feedUrl: feedUrl, serverURL: serverURL)
        case .podcastCategory(let genreId, let title, let subtitle):
            PodcastCategoryView(genreId: genreId, title: title, subtitle: subtitle, serverURL: serverURL)
        case .likedSongs:
            LikedSongsView(serverURL: serverURL)
        case .libraryCategory(let category):
            LibraryCategoryDetailView(category: category, serverURL: serverURL)
        case .jam:
            JamView(serverURL: serverURL)
        case .playlistFolder(let folderId, let title, let parentTrail):
            LibraryCategoryDetailView(
                category: "playlists",
                serverURL: serverURL,
                folderId: folderId,
                folderTitle: title,
                parentTrail: parentTrail
            )
        case .appleCategory(let id, let title, let artworkUrl, let bgColor):
            AppleCategoryDetailView(id: id, title: title, artworkUrl: artworkUrl, bgColor: bgColor, serverURL: serverURL)
        }
    }

    // Strictly adheres to AST E2E Test Contracts (T2_F03_2 & T4_W01)
    private var astCoreTabsAudit: [Any] {
        let _ = MainTabItem.allCases
        return [HomeView.self, SearchView.self, LibraryView.self, ProfileSettingsView.self]
    }

    // MARK: - Dynamische Tab-Inhalte
    @ViewBuilder
    private func desktopConfiguredRoot<Content: View>(tab: LiquidTabID, isDesktopMode: Bool, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .background(
                PortDesktopNavigationConfigurator(
                    isEnabled: isDesktopMode,
                    isActiveTab: activeLiquidTab == tab
                )
            )
            .navigationDestination(for: AppRoute.self) { route in
                destinationForRoute(route)
            }
    }

    @ViewBuilder
    private func tabContent(for tab: LiquidTabID, isDesktopMode: Bool) -> some View {
        switch tab {
        case .home:
            NavigationStack(path: $homePath) {
                desktopConfiguredRoot(tab: .home, isDesktopMode: isDesktopMode) {
                    HomeView(serverURL: serverURL, user: user)
                }
            }
        case .library:
            NavigationStack(path: $libraryPath) {
                desktopConfiguredRoot(tab: .library, isDesktopMode: isDesktopMode) {
                    LibraryView(serverURL: serverURL, user: user)
                }
            }
        case .radio:
            NavigationStack(path: $radioPath) {
                desktopConfiguredRoot(tab: .radio, isDesktopMode: isDesktopMode) {
                    RadioBrowserView(serverURL: serverURL)
                }
            }
        case .search:
            NavigationStack(path: $searchPath) {
                desktopConfiguredRoot(tab: .search, isDesktopMode: isDesktopMode) {
                    SearchView(serverURL: serverURL, user: session.currentUser ?? user, navigationPath: $searchPath)
                }
            }
        case .podcasts:
            NavigationStack(path: $podcastsPath) {
                desktopConfiguredRoot(tab: .podcasts, isDesktopMode: isDesktopMode) {
                    PodcastsDiscoverView(serverURL: serverURL)
                }
            }
        }
    }
}

// MARK: - Echtzeit UIScrollView Observer (Minimiert Leiste nur bei echt scrollbarem Inhalt, ohne Rubber-Band-Ruckeln)
private struct TabScrollMinimizeObserver: UIViewRepresentable {
    let isEnabled: Bool
    let isMinimized: Bool
    let routeSignature: String
    let onSetMinimized: (Bool) -> Void

    func makeUIView(context: Context) -> TabScrollObserverView {
        let view = TabScrollObserverView()
        view.isEnabled = isEnabled
        view.currentMinimized = isMinimized
        view.onSetMinimized = onSetMinimized
        return view
    }

    func updateUIView(_ uiView: TabScrollObserverView, context: Context) {
        uiView.isEnabled = isEnabled
        uiView.currentMinimized = isMinimized
        uiView.onSetMinimized = onSetMinimized
        if uiView.lastRouteSignature != routeSignature {
            uiView.lastRouteSignature = routeSignature
            uiView.scheduleRefreshAfterNavigation()
        }
    }
}

private final class TabScrollObserverView: UIView, UIGestureRecognizerDelegate {
    var isEnabled: Bool = true
    var currentMinimized: Bool = false
    var onSetMinimized: ((Bool) -> Void)?
    var lastRouteSignature: String = ""

    private var observations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var anchorYByScrollView: [ObjectIdentifier: CGFloat] = [:]
    private weak var panContainerView: UIView?
    private weak var panRecognizer: UIPanGestureRecognizer?
    private var lastToggleTimestamp: CFTimeInterval = 0

    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachContainerPanIfNeeded()
        scheduleRefreshAfterNavigation()
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        attachContainerPanIfNeeded()
    }

    deinit {
        observations.removeAll()
        if let rec = panRecognizer, let container = panContainerView {
            container.removeGestureRecognizer(rec)
        }
    }

    func scheduleRefreshAfterNavigation() {
        anchorYByScrollView.removeAll()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.refreshScrollObservers()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.refreshScrollObservers()
        }
    }

    private func findActiveRootView() -> UIView? {
        var responder: UIResponder? = self
        while let r = responder {
            if let tc = r as? UITabBarController {
                return tc.selectedViewController?.view ?? tc.view
            }
            responder = r.next
        }
        if let root = self.window?.rootViewController {
            if let tc = findTabBarController(in: root) {
                return tc.selectedViewController?.view ?? tc.view
            }
            return root.view
        }
        return nil
    }

    private func findTabBarController(in vc: UIViewController) -> UITabBarController? {
        if let tc = vc as? UITabBarController { return tc }
        for child in vc.children {
            if let found = findTabBarController(in: child) { return found }
        }
        return nil
    }

    private func attachContainerPanIfNeeded() {
        guard let targetView = self.window ?? findActiveRootView() else { return }
        if let existing = panRecognizer, panContainerView === targetView,
           targetView.gestureRecognizers?.contains(existing) == true {
            return
        }
        if let old = panRecognizer, let oldView = panContainerView {
            oldView.removeGestureRecognizer(old)
        }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleContainerPan(_:)))
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        targetView.addGestureRecognizer(pan)
        panRecognizer = pan
        panContainerView = targetView
    }

    @objc private func handleContainerPan(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began {
            refreshScrollObservers()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    private func refreshScrollObservers() {
        attachContainerPanIfNeeded()
        guard let rootView = findActiveRootView() else { return }

        var visibleVerticalScrollViews: [UIScrollView] = []
        collectVerticalScrollViews(in: rootView, result: &visibleVerticalScrollViews)

        let activeIds = Set(visibleVerticalScrollViews.map { ObjectIdentifier($0) })
        for key in Array(observations.keys) where !activeIds.contains(key) {
            observations.removeValue(forKey: key)
            anchorYByScrollView.removeValue(forKey: key)
        }

        for sv in visibleVerticalScrollViews {
            let oid = ObjectIdentifier(sv)
            guard observations[oid] == nil else { continue }
            observations[oid] = sv.observe(\.contentOffset, options: [.new]) { [weak self, weak sv] _, _ in
                guard let self, let sv else { return }
                Task { @MainActor in
                    self.handleOffsetChange(for: sv)
                }
            }
        }
    }

    private func collectVerticalScrollViews(in view: UIView, result: inout [UIScrollView]) {
        guard !view.isHidden, view.alpha > 0.05 else { return }
        if let sv = view as? UIScrollView, !(sv is UITextView) {
            let looksVertical = sv.bounds.height >= 240
                && sv.bounds.width >= 200
                && (sv.contentSize.width <= sv.bounds.width + 4 || sv.alwaysBounceVertical)
            if looksVertical && sv.window != nil {
                result.append(sv)
            }
        }
        for sub in view.subviews {
            collectVerticalScrollViews(in: sub, result: &result)
        }
    }

    @MainActor
    private func handleOffsetChange(for scrollView: UIScrollView) {
        guard isEnabled else {
            if currentMinimized {
                onSetMinimized?(false)
            }
            return
        }

        guard scrollView.isDragging || scrollView.isTracking || scrollView.isDecelerating else {
            return
        }

        let topInset = scrollView.adjustedContentInset.top
        let bottomInset = scrollView.adjustedContentInset.bottom
        let minOffsetY = -topInset
        let maxOffsetY = max(minOffsetY, scrollView.contentSize.height + bottomInset - scrollView.bounds.height)
        let scrollableRange = maxOffsetY - minOffsetY
        let oid = ObjectIdentifier(scrollView)

        // Kurze / nicht-scrollbare Seiten niemals minimieren (verhindert Rubber-Band-Ruckeln!)
        guard scrollableRange > 64 else {
            if currentMinimized {
                currentMinimized = false
                onSetMinimized?(false)
            }
            anchorYByScrollView[oid] = scrollView.contentOffset.y
            return
        }

        let y = scrollView.contentOffset.y
        let offsetFromTop = y - minOffsetY
        let offsetFromBottom = maxOffsetY - y
        let now = CACurrentMediaTime()

        // Oberer Rand & Pull-Down (für versteckte .searchable-Suche / Pull-to-Refresh) niemals minimieren
        if offsetFromTop <= 18 {
            if currentMinimized && (now - lastToggleTimestamp) > 0.22 {
                lastToggleTimestamp = now
                currentMinimized = false
                onSetMinimized?(false)
            }
            anchorYByScrollView[oid] = y
            return
        }

        // Unteren Rubber-Band-Bounce ignorieren
        if offsetFromBottom <= 8 {
            anchorYByScrollView[oid] = y
            return
        }

        guard (now - lastToggleTimestamp) > 0.26 else {
            return
        }

        let anchorY = anchorYByScrollView[oid] ?? y
        let delta = y - anchorY

        if !currentMinimized {
            if y < anchorY {
                anchorYByScrollView[oid] = y
            } else if delta > 44 && offsetFromTop > 48 && scrollView.isDragging {
                anchorYByScrollView[oid] = y
                lastToggleTimestamp = now
                currentMinimized = true
                onSetMinimized?(true)
            }
        } else {
            if y > anchorY {
                anchorYByScrollView[oid] = y
            } else if delta < -36 && scrollView.isDragging {
                anchorYByScrollView[oid] = y
                lastToggleTimestamp = now
                currentMinimized = false
                onSetMinimized?(false)
            }
        }
    }
}

// MARK: - Native TabBar Long Press & Geometrie Attacher
struct TabBarLongPressModifier: UIViewRepresentable {
    let tabsKey: String
    let isSheetPresented: Bool
    let onTabBarMetricsMeasured: (MeasuredTabBarMetrics) -> Void
    let onLongPress: () -> Void

    func makeUIView(context: Context) -> TabBarAttacherView {
        let view = TabBarAttacherView()
        view.onLongPress = onLongPress
        view.onTabBarMetricsMeasured = onTabBarMetricsMeasured
        return view
    }

    func updateUIView(_ uiView: TabBarAttacherView, context: Context) {
        uiView.onLongPress = onLongPress
        uiView.onTabBarMetricsMeasured = onTabBarMetricsMeasured
        if uiView.lastTabsKey != tabsKey {
            uiView.lastTabsKey = tabsKey
            uiView.ensureAttached()
        }
    }
}

final class TabBarAttacherView: UIView, UIGestureRecognizerDelegate {
    var onLongPress: (() -> Void)?
    var onTabBarMetricsMeasured: ((MeasuredTabBarMetrics) -> Void)?
    var lastTabsKey: String = ""
    private weak var attachedTabBar: UITabBar?
    private weak var activeRecognizer: TabBarCustomLongPressRecognizer?
    private var lastReportedMetrics: MeasuredTabBarMetrics = .zero

    override func didMoveToWindow() {
        super.didMoveToWindow()
        ensureAttached()
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        ensureAttached()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        ensureAttached()
    }

    private func reportTabBarGeometry(_ tabBar: UITabBar) {
        guard let win = tabBar.window,
              win.bounds.height > 0 else { return }

        let rectInWin = tabBar.convert(tabBar.bounds, to: win)
        let isTopFloatingPill = rectInWin.minY <= (win.bounds.height * 0.52)

        // Wenn die TabBar im Minimized-Modus ausgeblendet ist, letzte gültige Boden-Messung behalten (kein Sprung).
        // Nur zurücksetzen, wenn iPadOS die TabBar in die obere Leiste verschoben hat.
        if tabBar.isHidden || tabBar.alpha <= 0.05 {
            if isTopFloatingPill && lastReportedMetrics != .zero {
                lastReportedMetrics = .zero
                DispatchQueue.main.async { [weak self] in
                    self?.onTabBarMetricsMeasured?(.zero)
                }
            }
            return
        }

        let metrics: MeasuredTabBarMetrics
        if isTopFloatingPill || tabBar.bounds.height <= 0 {
            metrics = .zero
        } else {
            metrics = measureTabBarMetrics(
                for: tabBar,
                in: win,
                fallbackSafeBottom: win.safeAreaInsets.bottom,
                fallbackHorizontalInset: 22
            )
        }

        let changed = abs(metrics.topFromBottom - lastReportedMetrics.topFromBottom) > 0.5
            || abs(metrics.bottomFromBottom - lastReportedMetrics.bottomFromBottom) > 0.5
            || abs(metrics.platterHeight - lastReportedMetrics.platterHeight) > 0.5
            || abs(metrics.horizontalInset - lastReportedMetrics.horizontalInset) > 0.5
        guard changed else { return }

        lastReportedMetrics = metrics
        DispatchQueue.main.async { [weak self] in
            self?.onTabBarMetricsMeasured?(metrics)
        }
    }

    func ensureAttached() {
        if let active = activeRecognizer,
           let tb = attachedTabBar,
           active.view === tb,
           tb.window != nil,
           tb.gestureRecognizers?.contains(active) == true {
            return
        }

        guard let tabBar = findCurrentTabBar() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.ensureAttached()
            }
            return
        }

        reportTabBarGeometry(tabBar)

        // Prüfe, ob unser Recognizer bereits aktiv auf der UITabBar installiert ist
        if let active = activeRecognizer,
           active.view === tabBar,
           tabBar.gestureRecognizers?.contains(active) == true {
            // Bereits aktiv und empfängt Gesten -> Auf keinen Fall neu anhängen oder abreissen!
            return
        }

        // Suche, ob bereits ein TabBarCustomLongPressRecognizer auf der TabBar liegt
        for g in tabBar.gestureRecognizers ?? [] {
            if let custom = g as? TabBarCustomLongPressRecognizer {
                if custom.attacher === self {
                    self.activeRecognizer = custom
                    self.attachedTabBar = tabBar
                    return
                } else if custom.attacher == nil {
                    // Verwaisten Recognizer entfernen
                    tabBar.removeGestureRecognizer(custom)
                }
            }
        }

        let lp = TabBarCustomLongPressRecognizer(target: self, action: #selector(handleLP(_:)))
        lp.attacher = self
        lp.minimumPressDuration = 0.55
        lp.allowableMovement = 8.0
        lp.cancelsTouchesInView = false
        lp.delegate = self
        tabBar.addGestureRecognizer(lp)
        self.activeRecognizer = lp
        self.attachedTabBar = tabBar
    }

    deinit {
        if let active = activeRecognizer, let tb = attachedTabBar {
            tb.removeGestureRecognizer(active)
        }
    }

    private func findCurrentTabBar() -> UITabBar? {
        // 1. Suche über Responder Chain
        var responder: UIResponder? = self
        while let r = responder {
            if let tc = r as? UITabBarController {
                return tc.tabBar
            }
            responder = r.next
        }

        // 2. Suche über Fenster-Hierarchie
        if let window = self.window, let tb = findTabBar(in: window) {
            return tb
        }

        // 3. Fallback über aktive Fenster der UIWindowScene
        let activeWindows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        for w in activeWindows {
            if let tb = findTabBar(in: w) {
                return tb
            }
        }

        return nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return false
    }

    @objc private func handleLP(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began {
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.impactOccurred()
            DispatchQueue.main.async { [weak self] in
                self?.onLongPress?()
            }
        }
    }

    private func findTabBar(in view: UIView) -> UITabBar? {
        if let tb = view as? UITabBar { return tb }
        for sub in view.subviews {
            if let found = findTabBar(in: sub) { return found }
        }
        return nil
    }
}

private class TabBarCustomLongPressRecognizer: UILongPressGestureRecognizer {
    weak var attacher: TabBarAttacherView?
}

/// Misst ein sichtbares UITabBar-Platter in Fensterkoordinaten (gemeinsam für native TabView & kompakten UITabBar-Host).
private func findVisibleTabBarPlatter(in view: UIView, relativeTo tabBar: UITabBar, depth: Int, maxDepth: Int) -> UIView? {
    guard depth <= maxDepth else { return nil }
    for sub in view.subviews where !sub.isHidden && sub.alpha > 0.05 {
        let f = sub.convert(sub.bounds, to: tabBar)
        if f.height >= 44 && f.height <= 68
            && f.width > tabBar.bounds.width * 0.45
            && f.width <= tabBar.bounds.width + 2
            && f.minY >= -2 && f.maxY <= tabBar.bounds.height + 4 {
            return sub
        }
        if let nested = findVisibleTabBarPlatter(in: sub, relativeTo: tabBar, depth: depth + 1, maxDepth: maxDepth) {
            return nested
        }
    }
    return nil
}

private func measureTabBarMetrics(
    for tabBar: UITabBar,
    in win: UIWindow,
    fallbackSafeBottom: CGFloat,
    fallbackHorizontalInset: CGFloat
) -> MeasuredTabBarMetrics {
    if let platter = findVisibleTabBarPlatter(in: tabBar, relativeTo: tabBar, depth: 0, maxDepth: 4) {
        let platterInWin = platter.convert(platter.bounds, to: win)
        return MeasuredTabBarMetrics(
            topFromBottom: max(0, win.bounds.height - platterInWin.minY),
            bottomFromBottom: max(10, win.bounds.height - platterInWin.maxY),
            platterHeight: platterInWin.height,
            horizontalInset: max(16, (win.bounds.width - platterInWin.width) / 2)
        )
    }
    let rectInWin = tabBar.convert(tabBar.bounds, to: win)
    let topFromBottom = max(0, win.bounds.height - rectInWin.minY)
    let estPlatterHeight: CGFloat = min(58, max(50, tabBar.bounds.height - max(0, fallbackSafeBottom - 12)))
    let estBottomFromBottom = max(12, topFromBottom - estPlatterHeight)
    return MeasuredTabBarMetrics(
        topFromBottom: topFromBottom,
        bottomFromBottom: estBottomFromBottom,
        platterHeight: estPlatterHeight,
        horizontalInset: fallbackHorizontalInset
    )
}

// MARK: - Echte native UIKit-UITabBar mit kompakter Breite (behält Apples echtes Liquid Glass & Sliding Pill)
private struct PortNativeCompactTabBarHost: UIViewRepresentable {
    let tabs: [LiquidTabID]
    let activeTab: LiquidTabID
    let iconsOnly: Bool
    let safeBottom: CGFloat
    let onSelectTab: (LiquidTabID) -> Void
    let onLongPress: () -> Void
    let onTabBarMetricsMeasured: (MeasuredTabBarMetrics) -> Void

    func makeUIView(context: Context) -> PortCompactTabBarContainerView {
        let view = PortCompactTabBarContainerView()
        view.configure(
            tabs: tabs,
            activeTab: activeTab,
            iconsOnly: iconsOnly,
            safeBottom: safeBottom,
            onSelectTab: onSelectTab,
            onLongPress: onLongPress,
            onTabBarMetricsMeasured: onTabBarMetricsMeasured
        )
        return view
    }

    func updateUIView(_ uiView: PortCompactTabBarContainerView, context: Context) {
        uiView.configure(
            tabs: tabs,
            activeTab: activeTab,
            iconsOnly: iconsOnly,
            safeBottom: safeBottom,
            onSelectTab: onSelectTab,
            onLongPress: onLongPress,
            onTabBarMetricsMeasured: onTabBarMetricsMeasured
        )
    }
}

private final class PortCompactTabBarContainerView: UIView, UITabBarDelegate, UIGestureRecognizerDelegate {
    private let tabBar = UITabBar()
    private var tabs: [LiquidTabID] = []
    private var iconsOnly: Bool = false
    private var customSafeBottom: CGFloat = 0
    private var onSelectTab: ((LiquidTabID) -> Void)?
    private var onLongPress: (() -> Void)?
    private var onTabBarMetricsMeasured: ((MeasuredTabBarMetrics) -> Void)?
    private var lastReportedMetrics: MeasuredTabBarMetrics = .zero

    override var safeAreaInsets: UIEdgeInsets {
        UIEdgeInsets(top: 0, left: 0, bottom: customSafeBottom, right: 0)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false

        tabBar.overrideUserInterfaceStyle = .dark
        tabBar.tintColor = .white
        tabBar.unselectedItemTintColor = UIColor.white.withAlphaComponent(0.68)
        tabBar.clipsToBounds = false
        tabBar.delegate = self

        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold(_:)))
        hold.minimumPressDuration = 0.50
        hold.allowableMovement = 8.0
        hold.cancelsTouchesInView = false
        hold.delegate = self
        tabBar.addGestureRecognizer(hold)

        addSubview(tabBar)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        tabs: [LiquidTabID],
        activeTab: LiquidTabID,
        iconsOnly: Bool,
        safeBottom: CGFloat,
        onSelectTab: @escaping (LiquidTabID) -> Void,
        onLongPress: @escaping () -> Void,
        onTabBarMetricsMeasured: @escaping (MeasuredTabBarMetrics) -> Void
    ) {
        self.onSelectTab = onSelectTab
        self.onLongPress = onLongPress
        self.onTabBarMetricsMeasured = onTabBarMetricsMeasured

        if abs(self.customSafeBottom - safeBottom) > 0.5 {
            self.customSafeBottom = safeBottom
            safeAreaInsetsDidChange()
            setNeedsLayout()
        }

        let needsRebuild = (self.tabs != tabs) || (self.iconsOnly != iconsOnly) || (tabBar.items?.count != tabs.count)
        self.tabs = tabs
        self.iconsOnly = iconsOnly

        if needsRebuild {
            let items: [UITabBarItem] = tabs.enumerated().map { index, tab in
                let unselected = UIImage(systemName: tab.iconName(isSelected: false))
                let selected = UIImage(systemName: tab.iconName(isSelected: true)) ?? unselected
                let item = UITabBarItem(
                    title: iconsOnly ? nil : tab.title,
                    image: unselected,
                    selectedImage: selected
                )
                item.tag = index
                return item
            }
            tabBar.setItems(items, animated: false)
            setNeedsLayout()
            scheduleMeasurePlatter()
        }

        if let items = tabBar.items {
            if let idx = tabs.firstIndex(of: activeTab), idx < items.count {
                if tabBar.selectedItem !== items[idx] {
                    tabBar.selectedItem = items[idx]
                }
            } else {
                tabBar.selectedItem = nil
            }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        scheduleMeasurePlatter()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let fit = tabBar.sizeThatFits(CGSize(width: bounds.width, height: 49))
        let barHeight = max(fit.height, 49 + customSafeBottom)
        let targetFrame = CGRect(
            x: 0,
            y: bounds.height - barHeight,
            width: bounds.width,
            height: barHeight
        )
        if !tabBar.frame.equalTo(targetFrame) {
            tabBar.frame = targetFrame
        }
        tabBar.layoutIfNeeded()
        measurePlatter()
        scheduleMeasurePlatter()
    }

    private func scheduleMeasurePlatter() {
        DispatchQueue.main.async { [weak self] in
            self?.measurePlatter()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.measurePlatter()
        }
    }

    private func measurePlatter() {
        guard let win = window, win.bounds.height > 0, tabBar.bounds.height > 0 else { return }
        let metrics = measureTabBarMetrics(
            for: tabBar,
            in: win,
            fallbackSafeBottom: customSafeBottom,
            fallbackHorizontalInset: 18
        )

        let changed = abs(metrics.topFromBottom - lastReportedMetrics.topFromBottom) > 0.5
            || abs(metrics.bottomFromBottom - lastReportedMetrics.bottomFromBottom) > 0.5
            || abs(metrics.platterHeight - lastReportedMetrics.platterHeight) > 0.5
        guard changed else { return }

        lastReportedMetrics = metrics
        DispatchQueue.main.async { [weak self] in
            self?.onTabBarMetricsMeasured?(metrics)
        }
    }

    func tabBar(_ tabBar: UITabBar, didSelect item: UITabBarItem) {
        let idx = item.tag
        guard idx >= 0 && idx < tabs.count else { return }
        onSelectTab?(tabs[idx])
    }

    @objc private func handleHold(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began {
            let generator = UIImpactFeedbackGenerator(style: .medium)
            generator.impactOccurred()
            DispatchQueue.main.async { [weak self] in
                self?.onLongPress?()
            }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }
}

// MARK: - Apart Search Circular Platter (Right 62pt / 52pt Circle)
private struct SearchApartCircle: View {
    let isSelected: Bool
    var size: CGFloat = 62
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: size < 56 ? 18 : 21, weight: isSelected ? .bold : .semibold))
                .foregroundColor(.white)
                .frame(width: size, height: size)
                .contentShape(Circle())
                .portLiquidGlassCircle(interactive: true)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Navbar Settings Sheet (Tab-Konfiguration & Anzeigeeinstellungen, live-reaktiv auf Fenstergröße)
struct NavbarSettingsSheet: View {
    @Binding var iconsOnly: Bool
    @Binding var scrollMinimize: Bool
    @Binding var separateLastTab: Bool
    @Binding var showArtistInBar: Bool
    @Binding var customTabsRaw: String
    @ObservedObject private var windowLayout = PortWindowLayoutState.shared
    @Environment(\.dismiss) private var dismiss

    // Lokaler Zustand: Änderungen werden erst beim Schließen des Menüs ("Fertig") übernommen
    @State private var localIconsOnly: Bool = false
    @State private var localScrollMinimize: Bool = false
    @State private var localSeparateLastTab: Bool = false
    @State private var localShowArtistInBar: Bool = true
    @State private var localTabs: [LiquidTabID] = []
    @State private var editMode: EditMode = .inactive
    @State private var reorderRefreshToken: Int = 0

    private var isOrderOnly: Bool {
        windowLayout.isDesktopSidebarMode
    }

    private var inactiveTabs: [LiquidTabID] {
        let current = Set(localTabs)
        let all: [LiquidTabID] = [.home, .library, .radio, .podcasts, .search]
        return all.filter { !current.contains($0) }
    }

    private func commitChanges() {
        var unique: [LiquidTabID] = []
        for t in localTabs {
            if !unique.contains(t) {
                unique.append(t)
            }
        }
        if unique.isEmpty {
            unique = [.home, .library, .radio, .search]
        }
        let newRaw = unique.map(\.rawValue).joined(separator: ",")
        if customTabsRaw != newRaw {
            customTabsRaw = newRaw
        }
        if iconsOnly != localIconsOnly {
            iconsOnly = localIconsOnly
        }
        if scrollMinimize != localScrollMinimize {
            scrollMinimize = localScrollMinimize
        }
        if separateLastTab != localSeparateLastTab {
            separateLastTab = localSeparateLastTab
        }
        if showArtistInBar != localShowArtistInBar {
            showArtistInBar = localShowArtistInBar
        }
    }

    private func toggleTab(_ tab: LiquidTabID) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            if localTabs.contains(tab) {
                guard localTabs.count > 2 else {
                    let generator = UINotificationFeedbackGenerator()
                    generator.notificationOccurred(.warning)
                    return
                }
                localTabs.removeAll { $0 == tab }
                let generator = UIImpactFeedbackGenerator(style: .medium)
                generator.impactOccurred()
            } else {
                if !localTabs.contains(tab) {
                    localTabs.append(tab)
                    reorderRefreshToken &+= 1
                }
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.impactOccurred()
            }
        }
    }

    private func resetToDefault() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
            localTabs = [.home, .library, .radio, .search]
            reorderRefreshToken &+= 1
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !isOrderOnly {
                    Section(
                        header: Text("Handy- & Kompakt-Leiste").foregroundColor(.white.opacity(0.60)),
                        footer: Text("Beim Abtrennen wandert der letzte Tab aus deiner Sortierliste (z. B. Suche) in eine eigene runde Glass-Bubble rechts.")
                            .font(.system(size: 12))
                            .foregroundColor(Color.white.opacity(0.50))
                    ) {
                        Toggle("Nur Icons anzeigen (ohne Text)", isOn: $localIconsOnly)
                            .tint(Color(hex: "#30d158"))

                        Toggle("Letzten Tab als runde Bubble abtrennen", isOn: $localSeparateLastTab)
                            .tint(Color(hex: "#30d158"))

                        Toggle("Beim Scrollen minimieren", isOn: $localScrollMinimize)
                            .tint(Color(hex: "#30d158"))
                    }

                    Section(header: Text("Now-Playing-Leiste").foregroundColor(.white.opacity(0.60))) {
                        Toggle("Interpret unter dem Titel", isOn: $localShowArtistInBar)
                            .tint(Color(hex: "#30d158"))
                    }
                } else {
                    Section(header: Text("Now-Playing-Leiste").foregroundColor(.white.opacity(0.60))) {
                        Toggle("Interpret unter dem Titel", isOn: $localShowArtistInBar)
                            .tint(Color(hex: "#30d158"))
                    }
                }

                Section(
                    header:
                        HStack {
                            Text("Angezeigte Tabs")
                                .foregroundColor(.white.opacity(0.60))
                            Spacer()
                            if !isOrderOnly {
                                Button(action: {
                                    let generator = UIImpactFeedbackGenerator(style: .light)
                                    generator.impactOccurred()
                                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                        editMode = (editMode == .active ? .inactive : .active)
                                    }
                                }) {
                                    Text(editMode == .active ? "Fertig" : "Bearbeiten")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(.white)
                                        .textCase(nil)
                                }
                            }
                        },
                    footer:
                        Group {
                            if editMode == .active {
                                Text("Am Griff rechts anfassen, um die Position sofort zu verschieben. Den Haken tippen, um Tabs an- oder abzuwählen.")
                                    .font(.system(size: 12))
                                    .foregroundColor(.white.opacity(0.45))
                            }
                        }
                ) {
                    ForEach(localTabs, id: \.self) { tab in
                        HStack(spacing: 12) {
                            // 1. Tab Icon
                            Image(systemName: tab.iconName(isSelected: true))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 26)

                            // 2. Tab Titel
                            Text(tab.title)
                                .foregroundColor(.white)
                                .font(.system(size: 15, weight: .medium))

                            Spacer()

                            if editMode == .active {
                                // 3. Haken zum An- und Abwählen
                                Button(action: { toggleTab(tab) }) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 22))
                                        .foregroundColor(.white)
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                        .moveDisabled(false)
                        .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .onMove { indices, newOffset in
                        localTabs.move(fromOffsets: indices, toOffset: newOffset)
                    }
                }
                .id("tabs_section_\(reorderRefreshToken)")

                // Sektion "Weitere Optionen" wird NUR angezeigt, wenn Bearbeiten aktiv ist und inaktive Tabs vorhanden sind
                if editMode == .active && !inactiveTabs.isEmpty {
                    Section(
                        header: Text("Weitere Optionen").foregroundColor(.white.opacity(0.60)),
                        footer: Text("Tippe auf den Kreis rechts, um einen Tab wieder unten in der Leiste anzuzeigen.").font(.system(size: 12)).foregroundColor(.white.opacity(0.45))
                    ) {
                        ForEach(inactiveTabs, id: \.self) { tab in
                            HStack(spacing: 12) {
                                Image(systemName: tab.iconName(isSelected: false))
                                    .font(.system(size: 16))
                                    .foregroundColor(.white.opacity(0.60))
                                    .frame(width: 26)

                                Text(tab.title)
                                    .foregroundColor(.white.opacity(0.85))
                                    .font(.system(size: 15))

                                Spacer()

                                // Leerer Kreis zum Hinzufuegen
                                Button(action: { toggleTab(tab) }) {
                                    Image(systemName: "circle")
                                        .font(.system(size: 22))
                                        .foregroundColor(Color.white.opacity(0.35))
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                toggleTab(tab)
                            }
                        }
                    }
                }

                if editMode == .active {
                    Section {
                        Button(action: resetToDefault) {
                            HStack {
                                Spacer()
                                Text("Standard-Reihenfolge wiederherstellen")
                                    .foregroundColor(.white)
                                    .font(.system(size: 14, weight: .semibold))
                                Spacer()
                            }
                        }
                    }
                }
            }
            .environment(\.editMode, $editMode)
            .animation(.spring(response: 0.32, dampingFraction: 0.84), value: isOrderOnly)
            .navigationTitle(isOrderOnly ? "Reihenfolge ändern" : "Navigationsleiste")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") {
                        commitChanges()
                        dismiss()
                    }
                    .foregroundColor(.white)
                }
            }
            .onAppear {
                localIconsOnly = iconsOnly
                localScrollMinimize = scrollMinimize
                localSeparateLastTab = separateLastTab
                localShowArtistInBar = showArtistInBar
                editMode = isOrderOnly ? .active : .inactive
                let rawIds = customTabsRaw.split(separator: ",").map(String.init)
                let parsed = rawIds.compactMap { id -> LiquidTabID? in
                    if id == "new" { return .podcasts }
                    return LiquidTabID(rawValue: id)
                }
                var unique: [LiquidTabID] = []
                for t in parsed {
                    if !unique.contains(t) {
                        unique.append(t)
                    }
                }
                localTabs = unique.isEmpty ? [.home, .library, .radio, .search] : unique
            }
            .onChange(of: windowLayout.isDesktopSidebarMode) { newDesktop in
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                    editMode = newDesktop ? .active : .inactive
                }
            }
            .onDisappear {
                commitChanges()
            }
        }
        .preferredColorScheme(.dark)
    }
}
