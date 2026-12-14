import SwiftUI

public struct PortShelfHeader: View {
    public let iconName: String
    public let iconColor: Color
    public let title: String
    public let subtitle: String?
    public let eyebrow: String?
    public let accentTitleFont: Bool
    public let seeAllTitle: String?
    public let seeAllRoute: AppRoute?
    public let onSeeAll: (() -> Void)?

    public init(
        iconName: String,
        iconColor: Color = .white,
        title: String,
        subtitle: String? = nil,
        eyebrow: String? = nil,
        accentTitleFont: Bool = false,
        seeAllTitle: String? = nil,
        seeAllRoute: AppRoute? = nil,
        onSeeAll: (() -> Void)? = nil
    ) {
        self.iconName = iconName
        self.iconColor = iconColor
        self.title = title
        self.subtitle = subtitle
        self.eyebrow = eyebrow
        self.accentTitleFont = accentTitleFont
        self.seeAllTitle = seeAllTitle
        self.seeAllRoute = seeAllRoute
        self.onSeeAll = onSeeAll
    }

    public var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if let eyebrow, !eyebrow.isEmpty {
                    Text(eyebrow.uppercased())
                        .font(.system(size: 10.5, weight: .bold))
                        .tracking(1.2)
                        .foregroundColor(Color.white.opacity(0.55))
                        .lineLimit(1)
                }

                HStack(alignment: .center, spacing: 8) {
                    if eyebrow == nil || eyebrow?.isEmpty == true {
                        Image(systemName: iconName)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(iconColor)
                    }

                    Text(title)
                        .font(accentTitleFont ? .manosque(size: 24) : .system(size: 20, weight: .bold))
                        .foregroundColor(PortColors.textPrimary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.84)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let sub = subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(Color(hex: "#a0a0a0"))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            if let seeAll = seeAllTitle {
                if let route = seeAllRoute {
                    NavigationLink(value: route) {
                        seeAllLabel(seeAll)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                } else if let action = onSeeAll {
                    Button(action: action) {
                        seeAllLabel(seeAll)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }

    private func seeAllLabel(_ text: String) -> some View {
        HStack(spacing: 4) {
            Text(text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Color(hex: "#a0a0a0"))
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Color(hex: "#666666"))
        }
    }
}
