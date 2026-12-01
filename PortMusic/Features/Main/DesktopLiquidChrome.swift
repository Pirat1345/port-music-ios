import SwiftUI
import UIKit

// MARK: - Nahtloser Desktop-Hintergrundverlauf (über Sidebar & Detailbereich hinweg)

public struct DesktopAmbientBackdropView: UIViewRepresentable {
    public let initialSpec: PortAmbientSpec?

    public init(initialSpec: PortAmbientSpec?) {
        self.initialSpec = initialSpec
    }

    public func makeUIView(context: Context) -> DesktopAmbientBackdropUIView {
        let view = DesktopAmbientBackdropUIView()
        PortWindowLayoutState.shared.desktopBackdropView = view
        PortWindowLayoutState.shared.syncAmbient(spec: initialSpec, animated: false)
        return view
    }

    public func updateUIView(_ uiView: DesktopAmbientBackdropUIView, context: Context) {
        if PortWindowLayoutState.shared.desktopBackdropView !== uiView {
            PortWindowLayoutState.shared.desktopBackdropView = uiView
        }
    }
}

// MARK: - iPad Desktop Navigation-Transition & Swipe-Back Bridge

public struct PortDesktopNavigationConfigurator: UIViewRepresentable {
    public let isEnabled: Bool
    public let isActiveTab: Bool

    public init(isEnabled: Bool, isActiveTab: Bool) {
        self.isEnabled = isEnabled
        self.isActiveTab = isActiveTab
    }

    public func makeUIView(context: Context) -> PortDesktopNavHookView {
        let view = PortDesktopNavHookView()
        view.isDesktopEnabled = isEnabled
        view.isActiveTab = isActiveTab
        return view
    }

    public func updateUIView(_ uiView: PortDesktopNavHookView, context: Context) {
        uiView.isDesktopEnabled = isEnabled
        uiView.isActiveTab = isActiveTab
        uiView.ensureConfigured()
    }
}

public final class PortDesktopNavHookView: UIView {
    var isDesktopEnabled: Bool = false
    var isActiveTab: Bool = false

    private let proxy = PortDesktopNavDelegateProxy()
    private weak var configuredNavController: UINavigationController?
    private weak var desktopPanGesture: UIPanGestureRecognizer?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        ensureConfigured()
        DispatchQueue.main.async { [weak self] in
            self?.ensureConfigured()
        }
    }

    func ensureConfigured() {
        proxy.isEnabled = isDesktopEnabled
        proxy.isActiveTab = isActiveTab

        guard let nav = findNavigationController() else { return }
        if configuredNavController !== nav {
            configuredNavController = nav
            proxy.navigationController = nav
        }

        if isDesktopEnabled {
            nav.view.clipsToBounds = true
            nav.interactivePopGestureRecognizer?.isEnabled = false
            attachPanIfNeeded(to: nav)
            desktopPanGesture?.isEnabled = true

            if nav.delegate !== proxy {
                if let current = nav.delegate, current !== proxy {
                    proxy.swiftUIDelegate = current
                }
                nav.delegate = proxy
            }
        } else {
            nav.view.clipsToBounds = false
            desktopPanGesture?.isEnabled = false
            nav.interactivePopGestureRecognizer?.isEnabled = true
        }
    }

    private func attachPanIfNeeded(to nav: UINavigationController) {
        if let existing = desktopPanGesture, existing.view === nav.view {
            return
        }
        let pan = UIPanGestureRecognizer(target: proxy, action: #selector(PortDesktopNavDelegateProxy.handleDesktopPan(_:)))
        pan.delegate = proxy
        pan.maximumNumberOfTouches = 1
        nav.view.addGestureRecognizer(pan)
        desktopPanGesture = pan
    }

    private func findNavigationController() -> UINavigationController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let nav = current as? UINavigationController {
                return nav
            }
            if let vc = current as? UIViewController, let nav = vc.navigationController {
                return nav
            }
            responder = current.next
        }
        return nil
    }
}

@MainActor
final class PortDesktopNavDelegateProxy: NSObject, UINavigationControllerDelegate, UIGestureRecognizerDelegate {
    weak var swiftUIDelegate: UINavigationControllerDelegate?
    weak var navigationController: UINavigationController?
    var isEnabled: Bool = false
    var isActiveTab: Bool = false

    private var interactionController: UIPercentDrivenInteractiveTransition?

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return swiftUIDelegate?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if super.responds(to: aSelector) { return self }
        return swiftUIDelegate
    }

    func navigationController(
        _ navigationController: UINavigationController,
        willShow viewController: UIViewController,
        animated: Bool
    ) {
        swiftUIDelegate?.navigationController?(navigationController, willShow: viewController, animated: animated)
    }

    func navigationController(
        _ navigationController: UINavigationController,
        didShow viewController: UIViewController,
        animated: Bool
    ) {
        swiftUIDelegate?.navigationController?(navigationController, didShow: viewController, animated: animated)
        if isEnabled && isActiveTab && PortWindowLayoutState.shared.activeNavTransitionCount == 0 {
            let spec = PortAmbientRegistry.spec(for: viewController)
            PortWindowLayoutState.shared.syncAmbient(spec: spec, animated: false)
        }
    }

    func navigationController(
        _ navigationController: UINavigationController,
        animationControllerFor operation: UINavigationController.Operation,
        from fromVC: UIViewController,
        to toVC: UIViewController
    ) -> UIViewControllerAnimatedTransitioning? {
        guard isEnabled else {
            return swiftUIDelegate?.navigationController?(navigationController, animationControllerFor: operation, from: fromVC, to: toVC)
        }
        if let custom = swiftUIDelegate?.navigationController?(navigationController, animationControllerFor: operation, from: fromVC, to: toVC) {
            return custom
        }
        guard operation == .push || operation == .pop else { return nil }
        return PortDesktopNavAnimator(
            operation: operation,
            isInteractive: interactionController != nil,
            syncSidebarBackdrop: isActiveTab
        )
    }

    func navigationController(
        _ navigationController: UINavigationController,
        interactionControllerFor animationController: UIViewControllerAnimatedTransitioning
    ) -> UIViewControllerInteractiveTransitioning? {
        guard isEnabled else {
            return swiftUIDelegate?.navigationController?(navigationController, interactionControllerFor: animationController)
        }
        if let ic = interactionController {
            return ic
        }
        return swiftUIDelegate?.navigationController?(navigationController, interactionControllerFor: animationController)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard isEnabled,
              let nav = navigationController,
              nav.viewControllers.count > 1,
              nav.transitionCoordinator == nil else {
            return false
        }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        let location = pan.location(in: nav.view)
        let velocity = pan.velocity(in: nav.view)
        guard location.x <= 110 else { return false }
        guard velocity.x > 0 && velocity.x > abs(velocity.y) * 1.35 else { return false }
        if hasActiveHorizontalScroll(at: location, in: nav.view) {
            return false
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
              let nav = navigationController,
              let otherView = otherGestureRecognizer.view,
              otherView.isDescendant(of: nav.view) else {
            return false
        }
        let loc = pan.location(in: nav.view)
        return loc.x <= 110 && otherGestureRecognizer is UIPanGestureRecognizer
    }

    private func hasActiveHorizontalScroll(at point: CGPoint, in rootView: UIView) -> Bool {
        var current: UIView? = rootView.hitTest(point, with: nil)
        while let view = current, view !== rootView {
            if let scroll = view as? UIScrollView,
               scroll.isScrollEnabled,
               scroll.contentSize.width > scroll.bounds.width + 2,
               scroll.contentOffset.x > 2 {
                return true
            }
            current = view.superview
        }
        return false
    }

    @objc func handleDesktopPan(_ gesture: UIPanGestureRecognizer) {
        guard let view = gesture.view else { return }
        let width = max(1, view.bounds.width)
        let translationX = gesture.translation(in: view).x
        let progress = max(0, min(1, translationX / width))

        switch gesture.state {
        case .began:
            let ic = UIPercentDrivenInteractiveTransition()
            ic.completionCurve = .easeOut
            ic.completionSpeed = 1.15
            interactionController = ic
            navigationController?.popViewController(animated: true)
        case .changed:
            interactionController?.update(progress)
        case .ended, .cancelled, .failed:
            let velocityX = gesture.velocity(in: view).x
            let shouldComplete = (gesture.state == .ended) && (progress > 0.30 || velocityX > 420)
            if shouldComplete {
                interactionController?.finish()
            } else {
                interactionController?.cancel()
            }
            interactionController = nil
        default:
            break
        }
    }
}

@MainActor
private final class PortDesktopNavAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let operation: UINavigationController.Operation
    private let isInteractive: Bool
    private let syncSidebarBackdrop: Bool
    private var propertyAnimator: UIViewPropertyAnimator?

    init(
        operation: UINavigationController.Operation,
        isInteractive: Bool,
        syncSidebarBackdrop: Bool
    ) {
        self.operation = operation
        self.isInteractive = isInteractive
        self.syncSidebarBackdrop = syncSidebarBackdrop
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        0.38
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        let animator = interruptibleAnimator(using: transitionContext)
        animator.startAnimation()
    }

    func interruptibleAnimator(using transitionContext: UIViewControllerContextTransitioning) -> UIViewImplicitlyAnimating {
        if let existing = propertyAnimator {
            return existing
        }

        let container = transitionContext.containerView
        guard let fromVC = transitionContext.viewController(forKey: .from),
              let toVC = transitionContext.viewController(forKey: .to),
              let fromView = transitionContext.view(forKey: .from),
              let toView = transitionContext.view(forKey: .to) else {
            let fallback = UIViewPropertyAnimator(duration: 0.01, curve: .linear)
            fallback.addCompletion { _ in
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            }
            propertyAnimator = fallback
            return fallback
        }

        let bounds = container.bounds
        let finalToFrame = transitionContext.finalFrame(for: toVC)
        let targetFrame = finalToFrame.isEmpty ? bounds : finalToFrame

        if operation == .push {
            container.addSubview(toView)
            toView.frame = targetFrame
            toView.setNeedsLayout()
            toView.layoutIfNeeded()
        } else {
            container.insertSubview(toView, belowSubview: fromView)
            toView.frame = targetFrame
            toView.setNeedsLayout()
            toView.layoutIfNeeded()
        }

        let fromSpec = PortAmbientRegistry.spec(for: fromVC)
        let toSpec = PortAmbientRegistry.spec(for: toVC)
            ?? (operation == .push ? PortWindowLayoutState.shared.pendingRouteAmbientSpec : nil)
        let backdropView = syncSidebarBackdrop ? PortWindowLayoutState.shared.desktopBackdropView : nil

        PortWindowLayoutState.shared.activeNavTransitionCount += 1

        let underlyingView = (operation == .push) ? fromView : toView
        let slidingView = (operation == .push) ? toView : fromView

        // Weicher Dim-Schleier über dem unteren Screen (ohne Parallax-Versatz nach links)
        let dimmingView = UIView(frame: bounds)
        dimmingView.backgroundColor = .black
        dimmingView.isUserInteractionEnabled = false
        container.insertSubview(dimmingView, aboveSubview: underlyingView)

        // Nahtlose Ambient-Brücke über dem unteren Screen (läuft 1:1 mit der Sidebar-Leiste)
        var ambientVeilView: UIView? = nil
        if operation == .push, fromSpec == nil, let spec = toSpec {
            let veil = makeAmbientVeil(spec: spec, bounds: bounds, topSafeInset: container.safeAreaInsets.top)
            veil.alpha = 0.0
            container.insertSubview(veil, aboveSubview: dimmingView)
            ambientVeilView = veil
        } else if operation == .pop, toSpec == nil, let spec = fromSpec {
            let veil = makeAmbientVeil(spec: spec, bounds: bounds, topSafeInset: container.safeAreaInsets.top)
            veil.alpha = 1.0
            container.insertSubview(veil, aboveSubview: dimmingView)
            ambientVeilView = veil
        }

        // Subtiler Kartenschatten links neben der gleitenden Detail-Ansicht
        let shadowView = UIView(frame: bounds)
        shadowView.backgroundColor = .black
        shadowView.isUserInteractionEnabled = false
        shadowView.layer.cornerRadius = 16
        shadowView.layer.shadowColor = UIColor.black.cgColor
        shadowView.layer.shadowOpacity = 0.48
        shadowView.layer.shadowRadius = 22
        shadowView.layer.shadowOffset = CGSize(width: -6, height: 0)
        shadowView.layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: 16).cgPath
        container.insertSubview(shadowView, belowSubview: slidingView)

        slidingView.layer.cornerRadius = 16
        slidingView.layer.masksToBounds = true

        // Startzustände setzen
        if operation == .push {
            let offscreen = targetFrame.offsetBy(dx: bounds.width, dy: 0)
            slidingView.frame = offscreen
            shadowView.frame = offscreen
            dimmingView.alpha = 0.0
            underlyingView.transform = .identity

            if let spec = toSpec {
                backdropView?.prepareGradient(spec: spec)
                if fromSpec == nil {
                    backdropView?.setTargetAlpha(0.0)
                }
            }
        } else {
            slidingView.frame = bounds
            shadowView.frame = bounds
            dimmingView.alpha = 0.42
            underlyingView.transform = CGAffineTransform(scaleX: 0.975, y: 0.975)

            if let spec = fromSpec {
                backdropView?.prepareGradient(spec: spec)
                backdropView?.setTargetAlpha(1.0)
            } else if let spec = toSpec {
                backdropView?.prepareGradient(spec: spec)
                backdropView?.setTargetAlpha(0.0)
            }
        }

        let animator: UIViewPropertyAnimator
        if isInteractive {
            animator = UIViewPropertyAnimator(duration: 0.36, curve: .linear)
        } else {
            let timing = UISpringTimingParameters(dampingRatio: 0.94, initialVelocity: .zero)
            animator = UIViewPropertyAnimator(duration: 0.38, timingParameters: timing)
        }

        animator.addAnimations {
            if self.operation == .push {
                slidingView.frame = targetFrame
                shadowView.frame = targetFrame
                dimmingView.alpha = 0.42
                underlyingView.transform = CGAffineTransform(scaleX: 0.975, y: 0.975)
                ambientVeilView?.alpha = 1.0
                if toSpec != nil {
                    backdropView?.setTargetAlpha(1.0)
                } else if fromSpec != nil {
                    backdropView?.setTargetAlpha(0.0)
                }
            } else {
                let offscreen = targetFrame.offsetBy(dx: bounds.width, dy: 0)
                slidingView.frame = offscreen
                shadowView.frame = offscreen
                dimmingView.alpha = 0.0
                underlyingView.transform = .identity
                ambientVeilView?.alpha = 0.0
                if toSpec != nil {
                    if let spec = toSpec { backdropView?.prepareGradient(spec: spec) }
                    backdropView?.setTargetAlpha(1.0)
                } else if fromSpec != nil {
                    backdropView?.setTargetAlpha(0.0)
                }
            }
        }

        animator.addCompletion { _ in
            let cancelled = transitionContext.transitionWasCancelled

            dimmingView.removeFromSuperview()
            ambientVeilView?.removeFromSuperview()
            shadowView.removeFromSuperview()

            fromView.transform = .identity
            fromView.layer.cornerRadius = 0
            fromView.layer.masksToBounds = false

            toView.transform = .identity
            toView.layer.cornerRadius = 0
            toView.layer.masksToBounds = false

            if cancelled {
                toView.removeFromSuperview()
                if let spec = fromSpec {
                    backdropView?.prepareGradient(spec: spec)
                    backdropView?.setTargetAlpha(1.0)
                } else {
                    backdropView?.setTargetAlpha(0.0)
                }
            } else {
                if let spec = toSpec {
                    backdropView?.prepareGradient(spec: spec)
                    backdropView?.setTargetAlpha(1.0)
                } else {
                    backdropView?.setTargetAlpha(0.0)
                }
            }

            PortWindowLayoutState.shared.activeNavTransitionCount = max(
                0,
                PortWindowLayoutState.shared.activeNavTransitionCount - 1
            )
            PortWindowLayoutState.shared.pendingRouteAmbientSpec = nil
            transitionContext.completeTransition(!cancelled)
            self.propertyAnimator = nil
        }

        self.propertyAnimator = animator
        return animator
    }

    private func makeAmbientVeil(spec: PortAmbientSpec, bounds: CGRect, topSafeInset: CGFloat) -> UIView {
        let container = UIView(frame: bounds)
        container.isUserInteractionEnabled = false
        container.backgroundColor = .clear

        let gradHeight = min(bounds.height, 380 + topSafeInset)
        let gradLayer = CAGradientLayer()
        gradLayer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: gradHeight)
        gradLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        gradLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        gradLayer.locations = [0.0, 0.5, 1.0]
        gradLayer.colors = [
            spec.topColor.cgColor,
            spec.midColor.cgColor,
            UIColor.clear.cgColor
        ]
        container.layer.addSublayer(gradLayer)
        return container
    }
}

// MARK: - Taktiler Button-Stil (Saubere Press-Animation ohne Touch-Verlust in Liquid-Glass-Containern)

private struct PortTactileButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.90

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.72), value: configuration.isPressed)
    }
}

// MARK: - iPad Desktop Liquid Glass Sidebar (Web-UI-Struktur im Apple-Liquid-Glass-Stil)

public struct DesktopLiquidSidebarView: View {
    public let serverURL: String
    public let user: UserProfile
    public let tabs: [LiquidTabID]
    public let activeTab: LiquidTabID
    public let topExtraInset: CGFloat
    public let sidebarWidth: CGFloat
    public let onSelectTab: (LiquidTabID) -> Void
    public let onNavigateRoute: (AppRoute) -> Void
    public let onOpenProfile: () -> Void
    public let onOpenNavbarSettings: () -> Void

    public init(
        serverURL: String,
        user: UserProfile,
        tabs: [LiquidTabID],
        activeTab: LiquidTabID,
        topExtraInset: CGFloat,
        sidebarWidth: CGFloat = 244,
        onSelectTab: @escaping (LiquidTabID) -> Void,
        onNavigateRoute: @escaping (AppRoute) -> Void,
        onOpenProfile: @escaping () -> Void,
        onOpenNavbarSettings: @escaping () -> Void
    ) {
        self.serverURL = serverURL
        self.user = user
        self.tabs = tabs
        self.activeTab = activeTab
        self.topExtraInset = topExtraInset
        self.sidebarWidth = sidebarWidth
        self.onSelectTab = onSelectTab
        self.onNavigateRoute = onNavigateRoute
        self.onOpenProfile = onOpenProfile
        self.onOpenNavbarSettings = onOpenNavbarSettings
    }

    @ObservedObject private var session = SessionManager.shared
    @ObservedObject private var favoritesManager = FavoritesManager.shared
    @ObservedObject private var offlineManager = OfflineDownloadManager.shared

    @State private var collections = LibraryCollectionsData()
    @State private var hasLoadedCollections: Bool = false
    @State private var showCreatePlaylistModal: Bool = false
    @State private var showImportPlaylistModal: Bool = false
    @Namespace private var sidebarTabNamespace

    private var activeUser: UserProfile {
        session.currentUser ?? user
    }

    private var pinnedPlaylistItems: [DiscoveryPlaylist] {
        let byId = Dictionary(collections.playlists.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let explicitlyPinned = collections.pinnedPlaylists.compactMap { byId[$0] }
        if !explicitlyPinned.isEmpty {
            return explicitlyPinned
        }
        return Array(collections.playlists.prefix(6))
    }

    private var pinnedFolderItems: [LibraryFolder] {
        let byId = Dictionary(collections.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return collections.pinnedFolders.compactMap { byId[$0] }
    }

    private var favoriteCount: Int {
        max(collections.favorites.count, favoritesManager.favoritedTrackIds.count)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Markenkopf (PortLogo + Titel)
            HStack(spacing: 10) {
                Image("PortLogo")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                Text("Port Music")
                    .font(.system(size: 17.5, weight: .bold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 16 + topExtraInset)
            .padding(.bottom, 14)

            // Hauptnavigation (schlicht, gut lesbar, sanft animierte Auswahl & Long-Press für Reihenfolge)
            VStack(spacing: 4) {
                ForEach(tabs) { tab in
                    let isSelected = (activeTab == tab)
                    Button {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                            onSelectTab(tab)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: tab.iconName(isSelected: isSelected))
                                .font(.system(size: 16, weight: isSelected ? .bold : .medium))
                                .foregroundColor(isSelected ? .white : Color.white.opacity(0.68))
                                .frame(width: 22)

                            Text(tab.title)
                                .font(.system(size: 15, weight: isSelected ? .semibold : .medium))
                                .foregroundColor(isSelected ? .white : Color.white.opacity(0.72))
                                .lineLimit(1)

                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(Color.white.opacity(0.14))
                                    .matchedGeometryEffect(id: "sidebar_active_tab_pill", in: sidebarTabNamespace)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            .padding(.horizontal, 10)
            .animation(.spring(response: 0.30, dampingFraction: 0.82), value: activeTab)
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.42)
                    .onEnded { _ in
                        let generator = UIImpactFeedbackGenerator(style: .medium)
                        generator.impactOccurred()
                        onOpenNavbarSettings()
                    }
            )

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.6)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

            // Angepinnte Sammlungen (wie in der Desktop-Web-UI)
            HStack(spacing: 6) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.50))

                Text("Angepinnt")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.55))

                Spacer()

                Menu {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showCreatePlaylistModal = true
                    } label: {
                        Label("Neue Playlist", systemImage: "music.note.list")
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showImportPlaylistModal = true
                    } label: {
                        Label("Playlist importieren", systemImage: "square.and.arrow.down")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color.white.opacity(0.65))
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PortTactileButtonStyle(pressedScale: 0.92))
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 4) {
                    // Lieblingssongs immer direkt griffbereit
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onNavigateRoute(.likedSongs)
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                LinearGradient(
                                    colors: [Color(hex: "#6366f1"), Color(hex: "#a855f7")],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(.white)
                            }
                            .frame(width: 34, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                            VStack(alignment: .leading, spacing: 1.5) {
                                Text("Lieblingssongs")
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text("Playlist · \(favoriteCount) Songs")
                                    .font(.system(size: 11))
                                    .foregroundColor(Color.white.opacity(0.50))
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(PortTactileButtonStyle(pressedScale: 0.97))

                    // Angepinnte Ordner
                    ForEach(pinnedFolderItems) { folder in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onNavigateRoute(.playlistFolder(folderId: folder.id, title: folder.name, parentTrail: []))
                        } label: {
                            HStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color.white.opacity(0.10))
                                    Image(systemName: "folder.fill")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundColor(Color.white.opacity(0.85))
                                }
                                .frame(width: 34, height: 34)

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(folder.name)
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Text("Ordner")
                                        .font(.system(size: 11))
                                        .foregroundColor(Color.white.opacity(0.50))
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(PortTactileButtonStyle(pressedScale: 0.97))
                    }

                    // Angepinnte / aktuelle Playlists
                    ForEach(pinnedPlaylistItems) { pl in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onNavigateRoute(.playlist(id: pl.id, title: pl.title, coverUrl: pl.cover))
                        } label: {
                            HStack(spacing: 10) {
                                PlaylistArtworkView(
                                    coverUrl: pl.cover,
                                    trackCovers: pl.trackCovers,
                                    cornerRadius: 7,
                                    iconSize: 15,
                                    serverURL: serverURL
                                )
                                .frame(width: 34, height: 34)

                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(pl.title)
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Text("Playlist · \(pl.nbTracks ?? 0) Songs")
                                        .font(.system(size: 11))
                                        .foregroundColor(Color.white.opacity(0.50))
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(PortTactileButtonStyle(pressedScale: 0.97))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 10)
            }

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.6)
                .padding(.horizontal, 14)

            // Profil-Zeile unten in der Sidebar (öffnet direkt Apple Settings beim Antippen, ohne separates Zahnrad)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onOpenProfile()
            } label: {
                HStack(spacing: 10) {
                    PortUserAvatarView(
                        rawAvatar: activeUser.avatar,
                        username: activeUser.username,
                        serverURL: serverURL,
                        size: 32
                    )
                    .clipShape(Circle())

                    VStack(alignment: .leading, spacing: 1) {
                        Text(activeUser.displayName?.isEmpty == false ? (activeUser.displayName ?? activeUser.username) : activeUser.username)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                        Text("@\(activeUser.username)")
                            .font(.system(size: 11))
                            .foregroundColor(Color.white.opacity(0.50))
                            .lineLimit(1)
                    }

                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(PortTactileButtonStyle(pressedScale: 0.97))
        }
        .frame(width: sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.clear)
                .portLiquidGlassRoundedRect(cornerRadius: 26, interactive: false)
        )
        .padding(.leading, 12)
        .padding(.vertical, 12)
        .task {
            if !hasLoadedCollections {
                await reloadSidebarCollections()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .portMusicDidReconnect)) { _ in
            Task { await reloadSidebarCollections() }
        }
        .onChange(of: offlineManager.downloadedTrackIds) { _ in
            collections.playlists = offlineManager.mergeOfflinePlaylists(with: collections.playlists)
        }
        .portTranslucentPlaylistCover(isPresented: $showCreatePlaylistModal) {
            CreatePlaylistSheet(serverURL: serverURL) { created in
                collections.playlists.insert(created, at: 0)
            }
        }
        .portTranslucentPlaylistCover(isPresented: $showImportPlaylistModal) {
            ImportPlaylistSheet(serverURL: serverURL) { imported in
                collections.playlists.insert(imported, at: 0)
                Task { await reloadSidebarCollections() }
            }
        }
    }

    private func reloadSidebarCollections() async {
        let fetched = await MusicService.shared.fetchLibraryCollections(
            serverURL: serverURL,
            token: SessionManager.shared.currentToken
        )
        await MainActor.run {
            self.collections = fetched
            self.hasLoadedCollections = true
        }
    }
}

// MARK: - iPad Desktop Liquid Glass Player Bar (unten wie in der Web-UI)

public struct DesktopLiquidPlayerBar: View {
    public let serverURL: String
    public let availableWidth: CGFloat
    public let onOpenFullscreen: (FullscreenPlayerView.SidePanelMode) -> Void
    public let onNavigateArtist: (String) -> Void

    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var offlineManager = OfflineDownloadManager.shared
    @ObservedObject private var favoritesManager = FavoritesManager.shared
    @ObservedObject private var volumeManager = SystemVolumeManager.shared

    @State private var volume: Float = 0.7

    public init(
        serverURL: String,
        availableWidth: CGFloat = 900,
        onOpenFullscreen: @escaping (FullscreenPlayerView.SidePanelMode) -> Void,
        onNavigateArtist: @escaping (String) -> Void
    ) {
        self.serverURL = serverURL
        self.availableWidth = availableWidth
        self.onOpenFullscreen = onOpenFullscreen
        self.onNavigateArtist = onNavigateArtist
    }

    public var body: some View {
        if let track = player.currentTrack {
            let isLive = track.isLive
            let isFav = favoritesManager.isFavorite(trackId: track.id)
            let isCompactDesktopBar = availableWidth < 680

            HStack(spacing: isCompactDesktopBar ? 8 : 14) {
                // LINKS: Cover + Titel (öffnet Big Picture) + Interpret + Favorit
                HStack(spacing: 10) {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onOpenFullscreen(.none)
                    } label: {
                        HStack(spacing: 10) {
                            desktopArtwork(track: track)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)

                                Text(track.artist)
                                    .font(.system(size: 12))
                                    .foregroundColor(Color.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PortTactileButtonStyle(pressedScale: 0.96))

                    if !isLive {
                        Button {
                            let generator = UIImpactFeedbackGenerator(style: .medium)
                            generator.impactOccurred()
                            let target = !isFav
                            FavoritesManager.shared.enqueueMutation(track: track, isFavorite: target)
                            Task {
                                _ = await MusicService.shared.toggleFavorite(
                                    track: track,
                                    desiredState: target,
                                    serverURL: serverURL,
                                    token: SessionManager.shared.currentToken
                                )
                            }
                        } label: {
                            Image(systemName: isFav ? "heart.fill" : "heart")
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundColor(isFav ? Color(hex: "#fc3c44") : Color.white.opacity(0.72))
                                .frame(width: 34, height: 34)
                                .contentShape(Circle())
                        }
                        .buttonStyle(PortTactileButtonStyle(pressedScale: 0.85))
                    }
                }
                .frame(minWidth: isCompactDesktopBar ? 115 : 165, maxWidth: isCompactDesktopBar ? 190 : 265, alignment: .leading)

                Spacer(minLength: 4)

                // MITTE: Transport + Isolierter Scrubber
                VStack(spacing: 4) {
                    HStack(spacing: isCompactDesktopBar ? 4 : 10) {
                        Button {
                            guard !isLive else { return }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.toggleShuffle()
                        } label: {
                            Image(systemName: "shuffle")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(!isLive && player.isShuffle ? .white : Color.white.opacity(isLive ? 0.25 : 0.58))
                                .frame(width: 30, height: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PortTactileButtonStyle())
                        .disabled(isLive)

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.previous(serverURL: serverURL)
                        } label: {
                            Image(systemName: "backward.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 34, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PortTactileButtonStyle())

                        Button {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            player.togglePlayPause()
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 32, height: 32)
                                if player.isBuffering {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle(tint: .black))
                                        .scaleEffect(0.72)
                                } else {
                                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundColor(.black)
                                        .offset(x: player.isPlaying ? 0 : 1)
                                }
                            }
                            .frame(width: 36, height: 34)
                            .contentShape(Circle())
                        }
                        .buttonStyle(PortTactileButtonStyle(pressedScale: 0.90))

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.next(serverURL: serverURL)
                        } label: {
                            Image(systemName: "forward.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 34, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PortTactileButtonStyle())

                        Button {
                            guard !isLive else { return }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            player.toggleRepeat()
                        } label: {
                            Image(systemName: !isLive && player.isRepeat ? "repeat.1" : "repeat")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(!isLive && player.isRepeat ? .white : Color.white.opacity(isLive ? 0.25 : 0.58))
                                .frame(width: 30, height: 30)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PortTactileButtonStyle())
                        .disabled(isLive)
                    }

                    DesktopLiquidScrubberView(isLive: isLive)
                }
                .frame(maxWidth: isCompactDesktopBar ? 250 : 420)

                Spacer(minLength: 4)

                // RECHTS: Lyrics, Queue, Lautstärke (ab 680pt), Big Picture Vollbild
                HStack(spacing: isCompactDesktopBar ? 4 : 6) {
                    Button {
                        guard !isLive else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onOpenFullscreen(.lyrics)
                    } label: {
                        Image(systemName: "quote.bubble")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundColor(Color.white.opacity(isLive ? 0.25 : 0.78))
                            .frame(width: 32, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PortTactileButtonStyle())
                    .disabled(isLive)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onOpenFullscreen(.queue)
                    } label: {
                        Image(systemName: "list.bullet")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.78))
                            .frame(width: 32, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PortTactileButtonStyle())

                    if !isCompactDesktopBar {
                        HStack(spacing: 6) {
                            Image(systemName: volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 12))
                                .foregroundColor(Color.white.opacity(0.60))

                            GeometryReader { vGeo in
                                let w = max(1, vGeo.size.width)
                                let pct = CGFloat(max(0, min(1, volume)))
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white.opacity(0.20))
                                        .frame(height: 4)
                                    Capsule()
                                        .fill(Color.white.opacity(0.88))
                                        .frame(width: w * pct, height: 4)
                                }
                                .frame(height: 22)
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { val in
                                            let next = Float(max(0, min(1, val.location.x / w)))
                                            volume = next
                                            volumeManager.setVolume(next)
                                            player.setVolume(next)
                                        }
                                )
                            }
                            .frame(width: 68, height: 22)
                        }
                    }

                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        onOpenFullscreen(.none)
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.82))
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PortTactileButtonStyle())
                }
                .frame(minWidth: isCompactDesktopBar ? 102 : 185, maxWidth: isCompactDesktopBar ? 136 : 255, alignment: .trailing)
            }
            .padding(.horizontal, isCompactDesktopBar ? 14 : 18)
            .frame(height: 68)
            .frame(maxWidth: min(960, max(320, availableWidth)))
            // Wichtig: Liquid Glass als reinen Hintergrund ohne interactive()-Wrapper auf Container-Ebene,
            // damit alle inneren Buttons/Gesten unter iOS 26 verzögerungsfrei auslösen!
            .background(
                Capsule()
                    .fill(Color.clear)
                    .portLiquidGlassCapsule(interactive: false)
            )
            .onAppear {
                volumeManager.syncVolume()
                volume = volumeManager.volume
            }
        }
    }

    @ViewBuilder
    private func desktopArtwork(track: Track) -> some View {
        if let artwork = player.nowPlayingArtwork {
            Image(uiImage: artwork)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            let offlineCover = offlineManager.localCoverFileURL(for: track.id)
            let resolved = offlineCover ?? resolveCoverURL(track.coverUrl, serverURL: serverURL)
            PortCachedAsyncImage(url: resolved) { img in
                img
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } placeholder: {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.12))
                    .frame(width: 44, height: 44)
                    .overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: 14))
                            .foregroundColor(Color.white.opacity(0.45))
                    )
            }
        }
    }
}

private struct DesktopLiquidScrubberView: View {
    let isLive: Bool

    @ObservedObject private var player = AudioPlayerManager.shared
    @ObservedObject private var progress = AudioPlayerProgress.shared
    @State private var isScrubbing: Bool = false
    @State private var scrubPosition: Double = 0

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    var body: some View {
        if isLive {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(hex: "#ff3b30"))
                    .frame(width: 6, height: 6)
                Text("LIVE")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundColor(.white.opacity(0.85))
            }
            .frame(height: 14)
        } else {
            let active = isScrubbing ? scrubPosition : progress.currentTime
            let maxDur = max(player.duration, 1.0)
            let pct = min(1.0, max(0.0, active / maxDur))

            HStack(spacing: 8) {
                Text(formatTime(active))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.55))
                    .frame(minWidth: 34, alignment: .trailing)

                GeometryReader { geo in
                    let w = max(1, geo.size.width)
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.20))
                            .frame(height: isScrubbing ? 6 : 4)
                        Capsule()
                            .fill(Color.white.opacity(0.90))
                            .frame(width: w * CGFloat(pct), height: isScrubbing ? 6 : 4)
                    }
                    .frame(height: 16)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { val in
                                isScrubbing = true
                                let ratio = max(0, min(1, Double(val.location.x / w)))
                                scrubPosition = ratio * maxDur
                            }
                            .onEnded { val in
                                let ratio = max(0, min(1, Double(val.location.x / w)))
                                player.seek(to: ratio * maxDur)
                                isScrubbing = false
                            }
                    )
                }
                .frame(height: 16)

                Text("-" + formatTime(max(0, player.duration - active)))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.55))
                    .frame(minWidth: 40, alignment: .leading)
            }
            .frame(height: 16)
        }
    }
}
