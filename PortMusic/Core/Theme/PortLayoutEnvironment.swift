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

/// Live-Status des Hauptfensters (aktualisiert Sheets wie Einstellungen beim Verkleinern/Vergrößern sofort mit)
@MainActor
public final class PortWindowLayoutState: ObservableObject {
    public static let shared = PortWindowLayoutState()
    @Published public var isDesktopSidebarMode: Bool = false
    @Published public var ambientSourceId: String = ""
    @Published public var ambientTopColor: Color = .clear
    @Published public var ambientMidColor: Color = .clear

    private init() {}

    public func setAmbientBackdrop(id: String, top: Color, mid: Color) {
        ambientSourceId = id
        ambientTopColor = top
        ambientMidColor = mid
    }

    public func clearAmbientBackdrop(id: String) {
        guard ambientSourceId == id else { return }
        ambientSourceId = ""
        ambientTopColor = .clear
        ambientMidColor = .clear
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
