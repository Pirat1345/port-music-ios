import SwiftUI

public enum PortColors {
    public static let background = Color.black
    public static let surface = Color(red: 0.08, green: 0.085, blue: 0.10)
    public static let surfaceGlass = Color.white.opacity(0.08)
    public static let surfaceGlassStrong = Color.white.opacity(0.14)
    public static let borderGlass = Color.white.opacity(0.22)
    public static let borderGlassFocus = Color.white.opacity(0.90)

    // Klar lesbare, rein weisse und kontraststarke Schriftfarben
    public static let textPrimary = Color.white
    public static let textSecondary = Color.white
    public static let textMuted = Color.white.opacity(0.85)

    public static let accentWhite = Color.white
    public static let primaryAccent = Color.white
    public static let accentOrange = Color.white // Aligned to pure white standard
    public static let successGreen = Color(red: 0.13, green: 0.77, blue: 0.45)
    public static let errorRed = Color(red: 0.94, green: 0.27, blue: 0.27)

    public static let buttonPrimaryBg = Color.white
    public static let buttonPrimaryText = Color.black
}

extension Font {
    private static let resolvedManosqueFontName: String? = {
        if UIFont(name: "Manosque-Regular", size: 17) != nil {
            return "Manosque-Regular"
        }
        if UIFont(name: "Manosque", size: 17) != nil {
            return "Manosque"
        }
        return nil
    }()

    public static func manosque(size: CGFloat) -> Font {
        if let name = resolvedManosqueFontName {
            return .custom(name, size: size)
        }
        return .system(size: size, weight: .regular, design: .serif)
    }
}

public struct GlassCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 20

    public func body(content: Content) -> some View {
        content
            .background(PortColors.surfaceGlass)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(PortColors.borderGlass, lineWidth: 1)
            )
    }
}

extension View {
    public func glassCard(cornerRadius: CGFloat = 20) -> some View {
        self.modifier(GlassCardModifier(cornerRadius: cornerRadius))
    }
}
