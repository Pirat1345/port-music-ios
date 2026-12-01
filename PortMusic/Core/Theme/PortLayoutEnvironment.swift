import SwiftUI
import UIKit

private struct PortIsDesktopSidebarModeKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct PortExtraTopInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct PortBottomBarReserveHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 160
}

public extension EnvironmentValues {
    var portIsDesktopSidebarMode: Bool {
        get { self[PortIsDesktopSidebarModeKey.self] }
        set { self[PortIsDesktopSidebarModeKey.self] = newValue }
    }

    var portExtraTopInset: CGFloat {
        get { self[PortExtraTopInsetKey.self] }
        set { self[PortExtraTopInsetKey.self] = newValue }
    }

    var portBottomBarReserveHeight: CGFloat {
        get { self[PortBottomBarReserveHeightKey.self] }
        set { self[PortBottomBarReserveHeightKey.self] = newValue }
    }
}

/// Beschreibt den oberen Ambient-Farbverlauf einer Detailseite (z. B. Playlist oder Lieblingssongs).
public struct PortAmbientSpec: Equatable {
    public let id: String
    public let topColor: UIColor
    public let midColor: UIColor

    public init(id: String, topColor: UIColor, midColor: UIColor) {
        self.id = id
        self.topColor = topColor
        self.midColor = midColor
    }

    public static func playlist(id: String) -> PortAmbientSpec {
        PortAmbientSpec(
            id: "playlist_\(id)",
            topColor: UIColor(Color(hex: "#1e1e24").opacity(0.85)),
            midColor: UIColor(Color(hex: "#121216").opacity(0.40))
        )
    }

    public static let likedSongs = PortAmbientSpec(
        id: "liked_songs",
        topColor: UIColor(Color(hex: "#450af5").opacity(0.45)),
        midColor: UIColor(Color(hex: "#8e8ee5").opacity(0.18))
    )
}

/// UIKit-gestützter Ambient-Hintergrund hinter der iPad-Sidebar, der direkt über UIViewPropertyAnimator
/// frame-genau mit Push-, Pop- und interaktiven Swipe-Back-Gesten mitläuft.
public final class DesktopAmbientBackdropUIView: UIView {
    private let gradientContainer = UIView()
    private let gradientLayer = CAGradientLayer()
    public private(set) var currentSpec: PortAmbientSpec?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        isUserInteractionEnabled = false

        gradientContainer.alpha = 0
        gradientContainer.isUserInteractionEnabled = false
        addSubview(gradientContainer)

        gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        gradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        gradientLayer.locations = [0.0, 0.5, 1.0]
        gradientContainer.layer.addSublayer(gradientLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let gradHeight = min(bounds.height, 380 + safeAreaInsets.top)
        gradientContainer.frame = CGRect(x: 0, y: 0, width: bounds.width, height: gradHeight)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.frame = gradientContainer.bounds
        CATransaction.commit()
    }

    public func prepareGradient(spec: PortAmbientSpec) {
        guard currentSpec != spec else { return }
        currentSpec = spec
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradientLayer.colors = [
            spec.topColor.cgColor,
            spec.midColor.cgColor,
            UIColor.clear.cgColor
        ]
        CATransaction.commit()
    }

    public func setTargetAlpha(_ alpha: CGFloat) {
        gradientContainer.alpha = max(0, min(1, alpha))
    }

    public func animateTo(spec: PortAmbientSpec?, duration: TimeInterval = 0.24) {
        if let spec = spec {
            prepareGradient(spec: spec)
        }
        let target: CGFloat = (spec == nil) ? 0.0 : 1.0
        guard abs(gradientContainer.alpha - target) > 0.005 else {
            gradientContainer.alpha = target
            return
        }
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
            self.gradientContainer.alpha = target
        }
    }
}

/// Schwach referenzierte Zuordnung zwischen gepushten UIViewControllern und ihrem Ambient-Farbverlauf.
@MainActor
public enum PortAmbientRegistry {
    private final class WeakEntry {
        weak var vc: UIViewController?
        let spec: PortAmbientSpec

        init(vc: UIViewController, spec: PortAmbientSpec) {
            self.vc = vc
            self.spec = spec
        }
    }

    private static var entries: [ObjectIdentifier: WeakEntry] = [:]

    public static func register(spec: PortAmbientSpec, for viewController: UIViewController) {
        let key = ObjectIdentifier(viewController)
        entries[key] = WeakEntry(vc: viewController, spec: spec)
        // Verwaiste Referenzen schlank bereinigen
        if entries.count > 48 {
            entries = entries.filter { $0.value.vc != nil }
        }
    }

    public static func spec(for viewController: UIViewController?) -> PortAmbientSpec? {
        guard let vc = viewController else { return nil }
        let key = ObjectIdentifier(vc)
        guard let entry = entries[key], entry.vc != nil else {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.spec
    }
}

/// Bindet eine PortAmbientSpec direkt an den nächsten umschließenden NavigationStack-Kind-ViewController.
public struct PortAmbientTagView: UIViewRepresentable {
    public let spec: PortAmbientSpec

    public init(spec: PortAmbientSpec) {
        self.spec = spec
    }

    public func makeUIView(context: Context) -> TagUIView {
        let view = TagUIView()
        view.spec = spec
        return view
    }

    public func updateUIView(_ uiView: TagUIView, context: Context) {
        uiView.spec = spec
        uiView.registerIfPossible()
    }

    public final class TagUIView: UIView {
        var spec: PortAmbientSpec?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isHidden = true
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        public override func didMoveToWindow() {
            super.didMoveToWindow()
            registerIfPossible()
        }

        func registerIfPossible() {
            guard let spec = spec else { return }
            var responder: UIResponder? = self
            while let current = responder {
                if let vc = current as? UIViewController {
                    var targetVC = vc
                    while let parent = targetVC.parent {
                        if parent is UINavigationController {
                            PortAmbientRegistry.register(spec: spec, for: targetVC)
                            return
                        }
                        targetVC = parent
                    }
                }
                responder = current.next
            }
        }
    }
}

/// Live-Status des Hauptfensters (aktualisiert Sheets wie Einstellungen beim Verkleinern/Vergrößern sofort mit)
@MainActor
public final class PortWindowLayoutState: ObservableObject {
    public static let shared = PortWindowLayoutState()
    @Published public var isDesktopSidebarMode: Bool = false

    public weak var desktopBackdropView: DesktopAmbientBackdropUIView?
    public var pendingRouteAmbientSpec: PortAmbientSpec?
    public var activeNavTransitionCount: Int = 0

    private init() {}

    public func syncAmbient(spec: PortAmbientSpec?, animated: Bool) {
        guard let backdrop = desktopBackdropView else { return }
        if animated {
            backdrop.animateTo(spec: spec)
        } else {
            if let spec = spec {
                backdrop.prepareGradient(spec: spec)
                backdrop.setTargetAlpha(1.0)
            } else {
                backdrop.setTargetAlpha(0.0)
            }
        }
    }
}

/// Hardware-Metriken für Dynamic Island, Notch und iPadOS-Fenstermodus (Stage Manager / Split View)
public enum PortHardwareMetrics {
    public static func activeWindowScene() -> UIWindowScene? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    }

    public static func activeWindow() -> UIWindow? {
        let scene = activeWindowScene()
        return scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first
    }

    /// Erkennt, ob die iPad-App in einem frei schwebenden/verkleinerten Fenster statt im Vollbild läuft
    public static func isFloatingIPadWindow(containerSize: CGSize) -> Bool {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return false }
        let screenSize = activeWindowScene()?.screen.bounds.size ?? UIScreen.main.bounds.size
        let widthDiff = abs(screenSize.width - containerSize.width)
        let heightDiff = abs(screenSize.height - containerSize.height)
        return widthDiff > 8 || heightDiff > 8
    }

    /// Zusätzlicher oberer Abstand für Header unter den iPadOS-Fensterbuttons (Ampel oben links)
    public static func floatingWindowTopExtra(containerSize: CGSize, currentTopSafeArea: CGFloat) -> CGFloat {
        guard isFloatingIPadWindow(containerSize: containerSize) else { return 0 }
        let targetHeaderStartY: CGFloat = 42
        return max(0, targetHeaderStartY - currentTopSafeArea)
    }

    /// Liefert sichere horizontale Ränder für iPhone-Landscape (Dynamic Island links/rechts bzw. Notch)
    public static func phoneLandscapeHorizontalInsets(containerSize: CGSize) -> (leading: CGFloat, trailing: CGFloat) {
        guard UIDevice.current.userInterfaceIdiom != .pad,
              containerSize.width > containerSize.height else {
            return (0, 0)
        }

        let scene = activeWindowScene()
        let window = activeWindow()
        let raw = window?.safeAreaInsets ?? .zero
        var left = raw.left
        var right = raw.right

        let longSide = max(containerSize.width, containerSize.height)
        let shortSide = max(1, min(containerSize.width, containerSize.height))
        if (longSide / shortSide) >= 1.95, left == 0 && right == 0 {
            switch scene?.interfaceOrientation {
            case .landscapeRight:
                left = 64
            case .landscapeLeft:
                right = 64
            default:
                left = 64
                right = 64
            }
        }

        let safeLeading: CGFloat = left >= 36 ? (left + 8) : left
        let safeTrailing: CGFloat = right >= 36 ? (right + 8) : right
        return (safeLeading, safeTrailing)
    }
}

/// Einheitliche adaptive Grid-Spalten für Playlists, Ordner, Alben und Künstler
public enum PortResponsiveGrid {
    public static func mediaColumns(isDesktopSidebarMode: Bool, isPhoneLandscape: Bool, spacing: CGFloat = 14) -> [GridItem] {
        if isDesktopSidebarMode || UIDevice.current.userInterfaceIdiom == .pad {
            return [GridItem(.adaptive(minimum: 156, maximum: 196), spacing: spacing)]
        } else if isPhoneLandscape {
            return Array(repeating: GridItem(.flexible(), spacing: spacing), count: 3)
        } else {
            return Array(repeating: GridItem(.flexible(), spacing: spacing), count: 2)
        }
    }

    public static func artistCircleColumns(isDesktopSidebarMode: Bool, isPhoneLandscape: Bool, spacing: CGFloat = 14) -> [GridItem] {
        if isDesktopSidebarMode || UIDevice.current.userInterfaceIdiom == .pad {
            return [GridItem(.adaptive(minimum: 112, maximum: 144), spacing: spacing)]
        } else if isPhoneLandscape {
            return Array(repeating: GridItem(.flexible(), spacing: spacing), count: 5)
        } else {
            return Array(repeating: GridItem(.flexible(), spacing: spacing), count: 3)
        }
    }
}
