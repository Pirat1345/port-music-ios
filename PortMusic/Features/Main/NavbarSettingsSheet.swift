import SwiftUI
import UIKit

// MARK: - Navbar Settings Sheet (Chroma SGRNavbarPage + Live Preview + Native UITableView Reorder)

struct NavbarSettingsSheet: View {
    @Binding var iconsOnly: Bool
    @Binding var scrollMinimize: Bool
    @Binding var separateLastTab: Bool
    @Binding var showArtistInBar: Bool
    @Binding var customTabsRaw: String
    @ObservedObject private var windowLayout = PortWindowLayoutState.shared
    @Environment(\.dismiss) private var dismiss

    // Lokale Arbeitskopie (wird bei "Fertig" und beim Schließen uebernommen)
    @State private var localIconsOnly: Bool = false
    @State private var localScrollMinimize: Bool = false
    @State private var localSeparateLastTab: Bool = false
    @State private var localShowArtistInBar: Bool = true

    // Einheitliche sortierbare Liste aller verfuegbaren Tabs + Set der aktiven Tabs
    @State private var orderedTabs: [LiquidTabID] = LiquidTabID.allCases
    @State private var enabledTabIds: Set<LiquidTabID> = [.home, .library, .radio, .search]
    @State private var externalRefreshToken: Int = 0

    private var isOrderOnly: Bool {
        windowLayout.isDesktopSidebarMode
    }

    private var activeTabsOrdered: [LiquidTabID] {
        let active = orderedTabs.filter { enabledTabIds.contains($0) }
        return active.isEmpty ? [.home, .library, .radio, .search] : active
    }

    private func commitChanges() {
        var unique: [LiquidTabID] = []
        for t in orderedTabs where enabledTabIds.contains(t) {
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
        if enabledTabIds.contains(tab) {
            guard enabledTabIds.count > 2 else {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                return
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                enabledTabIds.remove(tab)
            }
        } else {
            // Auf iPhone verhindert das 5-Tab-Limit das Umschalten in Apples "Mehr"-Tab.
            if !isOrderOnly && enabledTabIds.count >= 5 {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                return
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                enabledTabIds.insert(tab)
            }
        }
        externalRefreshToken &+= 1
    }

    private func handleMoved(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex != destinationIndex,
              orderedTabs.indices.contains(sourceIndex),
              orderedTabs.indices.contains(destinationIndex) else {
            return
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.36, dampingFraction: 0.80)) {
            let moved = orderedTabs.remove(at: sourceIndex)
            orderedTabs.insert(moved, at: destinationIndex)
        }
    }

    private func resetToDefault() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let defaults: [LiquidTabID] = [.home, .library, .radio, .search]
        let rest = LiquidTabID.allCases.filter { !defaults.contains($0) }
        withAnimation(.spring(response: 0.36, dampingFraction: 0.80)) {
            orderedTabs = defaults + rest
            enabledTabIds = Set(defaults)
        }
        externalRefreshToken &+= 1
    }

    private func hydrateFromBindings() {
        localIconsOnly = iconsOnly
        localScrollMinimize = scrollMinimize
        localSeparateLastTab = separateLastTab
        localShowArtistInBar = showArtistInBar

        let rawIds = customTabsRaw.split(separator: ",").map(String.init)
        let parsed = rawIds.compactMap { id -> LiquidTabID? in
            if id == "new" { return .podcasts }
            return LiquidTabID(rawValue: id)
        }
        var activeUnique: [LiquidTabID] = []
        for t in parsed where !activeUnique.contains(t) {
            activeUnique.append(t)
        }
        if activeUnique.isEmpty {
            activeUnique = [.home, .library, .radio, .search]
        }
        let inactive = LiquidTabID.allCases.filter { !activeUnique.contains($0) }
        orderedTabs = activeUnique + inactive
        enabledTabIds = Set(activeUnique)
        externalRefreshToken &+= 1
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 0) {
                    // Fixierte, live animierte Tab-Bar-Vorschau (Chroma SGRTabBarPreview)
                    if !isOrderOnly {
                        ChromaTabBarLivePreview(
                            tabs: activeTabsOrdered,
                            iconsOnly: localIconsOnly,
                            separateLastTab: localSeparateLastTab
                        )
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 12)
                        .background(
                            LinearGradient(
                                colors: [Color.black, Color.black.opacity(0.92), Color.black.opacity(0.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }

                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 20) {
                            // Sektion TABS mit nativer UIKit-UITableView (1:1 Chroma Drag & Drop)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("TABS")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(Color.white.opacity(0.55))
                                    .padding(.horizontal, 20)

                                Text("Am Griff rechts ziehen, um die Reihenfolge live zu ändern. Tippe auf einen Tab, um ihn ein- oder auszublenden.")
                                    .font(.system(size: 13))
                                    .foregroundColor(Color.white.opacity(0.45))
                                    .padding(.horizontal, 20)
                                    .padding(.bottom, 2)

                                ChromaTabReorderTableView(
                                    orderedTabs: orderedTabs,
                                    enabledTabIds: enabledTabIds,
                                    refreshToken: externalRefreshToken,
                                    onMove: { from, to in
                                        handleMoved(from: from, to: to)
                                    },
                                    onToggle: { tab in
                                        toggleTab(tab)
                                    }
                                )
                                .frame(height: CGFloat(orderedTabs.count) * ChromaTabReorderTableView.rowHeight)
                                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                                .padding(.horizontal, 16)
                            }
                            .padding(.top, isOrderOnly ? 12 : 2)

                            // Weitere Optionen im selben dunklen Karten-Stil
                            if !isOrderOnly {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("LEISTE & DARSTELLUNG")
                                        .font(.system(size: 13, weight: .semibold))
                                        .foregroundColor(Color.white.opacity(0.55))
                                        .padding(.horizontal, 20)

                                    VStack(spacing: 0) {
                                        settingsToggleRow("Nur Icons anzeigen (ohne Text)", isOn: $localIconsOnly)
                                        cardDivider
                                        settingsToggleRow("Letzten Tab als runde Bubble abtrennen", isOn: $localSeparateLastTab)
                                        cardDivider
                                        settingsToggleRow("Beim Scrollen minimieren", isOn: $localScrollMinimize)
                                    }
                                    .background(Color(red: 0.09, green: 0.09, blue: 0.10))
                                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                                    .padding(.horizontal, 16)

                                    Text("Beim Abtrennen wandert der letzte aktive Tab (z. B. Suche) in eine eigene runde Glass-Bubble rechts.")
                                        .font(.system(size: 12))
                                        .foregroundColor(Color.white.opacity(0.45))
                                        .padding(.horizontal, 20)
                                }
                            }

                            VStack(alignment: .leading, spacing: 8) {
                                Text("NOW-PLAYING-LEISTE")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(Color.white.opacity(0.55))
                                    .padding(.horizontal, 20)

                                VStack(spacing: 0) {
                                    settingsToggleRow("Interpret unter dem Titel", isOn: $localShowArtistInBar)
                                }
                                .background(Color(red: 0.09, green: 0.09, blue: 0.10))
                                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                                .padding(.horizontal, 16)
                            }

                            // Zurücksetzen
                            VStack(spacing: 0) {
                                Button(action: resetToDefault) {
                                    HStack {
                                        Spacer()
                                        Text("Standard-Reihenfolge wiederherstellen")
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundColor(.white)
                                        Spacer()
                                    }
                                    .padding(.vertical, 14)
                                }
                                .buttonStyle(.plain)
                            }
                            .background(Color(red: 0.09, green: 0.09, blue: 0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .padding(.horizontal, 16)
                            .padding(.bottom, 28)
                        }
                    }
                }
            }
            .navigationTitle(isOrderOnly ? "Reihenfolge ändern" : "Navigationsleiste")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Fertig") {
                        commitChanges()
                        dismiss()
                    }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                }
            }
            .onAppear {
                hydrateFromBindings()
            }
            .onDisappear {
                commitChanges()
            }
        }
        .preferredColorScheme(.dark)
    }

    private func settingsToggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: Binding(
            get: { isOn.wrappedValue },
            set: { newVal in
                withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
                    isOn.wrappedValue = newVal
                }
            }
        ))
        .font(.system(size: 15, weight: .medium))
        .foregroundColor(.white)
        .tint(Color.white.opacity(0.42))
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 0.6)
            .padding(.leading, 16)
    }
}

// MARK: - Live Animierte Tab-Bar-Vorschau (Chroma SGRTabBarPreview Pendant)

private struct ChromaTabBarLivePreview: View {
    let tabs: [LiquidTabID]
    let iconsOnly: Bool
    let separateLastTab: Bool

    var body: some View {
        let hasDetached = separateLastTab && tabs.count >= 2
        let pillTabs = hasDetached ? Array(tabs.dropLast()) : tabs
        let detachedTab = hasDetached ? tabs.last : nil

        HStack(spacing: 10) {
            // Haupt-Capsule
            HStack(spacing: 2) {
                ForEach(Array(pillTabs.enumerated()), id: \.element.id) { index, tab in
                    previewItem(tab: tab, isSelected: index == 0, inCircle: false)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.72).combined(with: .opacity),
                            removal: .scale(scale: 0.72).combined(with: .opacity)
                        ))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(red: 0.11, green: 0.11, blue: 0.13).opacity(0.95))
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
            )
            .animation(.spring(response: 0.36, dampingFraction: 0.80), value: pillTabs)
            .animation(.spring(response: 0.34, dampingFraction: 0.82), value: iconsOnly)

            // Abgetrennte Bubble rechts
            if let detached = detachedTab {
                previewItem(tab: detached, isSelected: false, inCircle: true)
                    .frame(width: 56, height: 56)
                    .background(
                        Circle()
                            .fill(Color(red: 0.11, green: 0.11, blue: 0.13).opacity(0.95))
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                            )
                            .shadow(color: Color.black.opacity(0.45), radius: 14, y: 6)
                    )
                    .transition(.scale(scale: 0.65).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.80), value: hasDetached)
    }

    @ViewBuilder
    private func previewItem(tab: LiquidTabID, isSelected: Bool, inCircle: Bool) -> some View {
        let icon = tab.iconName(isSelected: isSelected)
        let title = tab.title

        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: iconsOnly || inCircle ? 19 : 17, weight: isSelected ? .semibold : .medium))
                .foregroundColor(isSelected ? .white : Color.white.opacity(0.62))
                .frame(height: 22)

            if !iconsOnly && !inCircle {
                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? .white : Color.white.opacity(0.60))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: inCircle ? 56 : .infinity)
        .padding(.vertical, inCircle ? 0 : (iconsOnly ? 10 : 6))
        .background {
            if isSelected && !inCircle {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.14))
            }
        }
    }
}

// MARK: - Native UIKit UITableView Reorder (1:1 Chroma SGRNavbarPage / SGRTabCell)

private struct ChromaTabReorderTableView: UIViewRepresentable {
    static let rowHeight: CGFloat = 58.0

    let orderedTabs: [LiquidTabID]
    let enabledTabIds: Set<LiquidTabID>
    let refreshToken: Int
    let onMove: (Int, Int) -> Void
    let onToggle: (LiquidTabID) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UITableView {
        let table = UITableView(frame: .zero, style: .plain)
        table.backgroundColor = UIColor(red: 0.085, green: 0.085, blue: 0.095, alpha: 1.0)
        table.separatorColor = UIColor.white.withAlphaComponent(0.08)
        table.separatorInset = UIEdgeInsets(top: 0, left: 60, bottom: 0, right: 0)
        table.rowHeight = Self.rowHeight
        table.isScrollEnabled = false
        table.showsVerticalScrollIndicator = false
        table.allowsSelectionDuringEditing = true
        table.tableFooterView = UIView(frame: .zero)
        table.register(ChromaTabTableCell.self, forCellReuseIdentifier: ChromaTabTableCell.reuseId)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        // Dauerhafter UIKit-Editing-Modus wie in Chroma (SGRNavbarPage)
        table.setEditing(true, animated: false)
        return table
    }

    func updateUIView(_ uiView: UITableView, context: Context) {
        let coord = context.coordinator
        coord.parent = self

        let dataChanged = (coord.lastOrder != orderedTabs)
            || (coord.lastEnabled != enabledTabIds)
            || (coord.lastRefreshToken != refreshToken)

        if dataChanged && !coord.isInternalMove {
            coord.lastOrder = orderedTabs
            coord.lastEnabled = enabledTabIds
            coord.lastRefreshToken = refreshToken
            uiView.reloadData()
        }
        coord.isInternalMove = false

        if !uiView.isEditing {
            uiView.setEditing(true, animated: false)
        }
    }

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        var parent: ChromaTabReorderTableView
        var lastOrder: [LiquidTabID] = []
        var lastEnabled: Set<LiquidTabID> = []
        var lastRefreshToken: Int = -1
        var isInternalMove: Bool = false

        init(parent: ChromaTabReorderTableView) {
            self.parent = parent
            self.lastOrder = parent.orderedTabs
            self.lastEnabled = parent.enabledTabIds
            self.lastRefreshToken = parent.refreshToken
        }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            lastOrder.count
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: ChromaTabTableCell.reuseId, for: indexPath) as! ChromaTabTableCell
            let tab = lastOrder[indexPath.row]
            let isEnabled = lastEnabled.contains(tab)
            cell.configure(tab: tab, isEnabled: isEnabled)
            cell.onToggleTapped = { [weak self] in
                self?.parent.onToggle(tab)
            }
            return cell
        }

        func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
            true
        }

        func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
            true
        }

        func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
            .none
        }

        func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
            false
        }

        func tableView(
            _ tableView: UITableView,
            targetIndexPathForMoveFromRowAt sourceIndexPath: IndexPath,
            toProposedIndexPath proposedDestinationIndexPath: IndexPath
        ) -> IndexPath {
            proposedDestinationIndexPath
        }

        func tableView(_ tableView: UITableView, moveRowAt sourceIndexPath: IndexPath, to destinationIndexPath: IndexPath) {
            guard sourceIndexPath.row != destinationIndexPath.row,
                  lastOrder.indices.contains(sourceIndexPath.row),
                  lastOrder.indices.contains(destinationIndexPath.row) else {
                return
            }
            let moved = lastOrder.remove(at: sourceIndexPath.row)
            lastOrder.insert(moved, at: destinationIndexPath.row)
            // Verhindert ein reloadData(), das die native Drop-Settle-Animation abbrechen wuerde
            isInternalMove = true
            parent.onMove(sourceIndexPath.row, destinationIndexPath.row)
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            guard lastOrder.indices.contains(indexPath.row) else { return }
            parent.onToggle(lastOrder[indexPath.row])
        }
    }
}

private final class ChromaTabTableCell: UITableViewCell {
    static let reuseId = "ChromaTabTableCell"

    var onToggleTapped: (() -> Void)?

    private let checkButton = UIButton(type: .custom)
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let gripDivider = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        backgroundColor = UIColor(red: 0.085, green: 0.085, blue: 0.095, alpha: 1.0)
        contentView.backgroundColor = .clear
        showsReorderControl = true
        selectionStyle = .default

        let selectedBg = UIView()
        selectedBg.backgroundColor = UIColor.white.withAlphaComponent(0.06)
        selectedBackgroundView = selectedBg

        checkButton.translatesAutoresizingMaskIntoConstraints = false
        checkButton.addTarget(self, action: #selector(handleToggle), for: .touchUpInside)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .white

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = UIFont.systemFont(ofSize: 16.5, weight: .semibold)
        titleLabel.textColor = .white

        gripDivider.translatesAutoresizingMaskIntoConstraints = false
        gripDivider.backgroundColor = UIColor.white.withAlphaComponent(0.10)

        contentView.addSubview(checkButton)
        contentView.addSubview(iconView)
        contentView.addSubview(titleLabel)
        contentView.addSubview(gripDivider)

        NSLayoutConstraint.activate([
            checkButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            checkButton.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            checkButton.widthAnchor.constraint(equalToConstant: 36),
            checkButton.heightAnchor.constraint(equalToConstant: 36),

            iconView.leadingAnchor.constraint(equalTo: checkButton.trailingAnchor, constant: 8),
            iconView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 26),
            iconView.heightAnchor.constraint(equalToConstant: 26),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 14),
            titleLabel.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            gripDivider.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -2),
            gripDivider.topAnchor.constraint(equalTo: contentView.topAnchor),
            gripDivider.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            gripDivider.widthAnchor.constraint(equalToConstant: 0.6),

            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: gripDivider.leadingAnchor, constant: -12)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(tab: LiquidTabID, isEnabled: Bool) {
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 19, weight: .medium)
        iconView.image = UIImage(systemName: tab.iconName(isSelected: isEnabled), withConfiguration: symbolConfig)
        iconView.tintColor = isEnabled ? .white : UIColor.white.withAlphaComponent(0.45)

        titleLabel.text = tab.title
        titleLabel.textColor = isEnabled ? .white : UIColor.white.withAlphaComponent(0.50)

        if isEnabled {
            let checkConfig = UIImage.SymbolConfiguration(pointSize: 24, weight: .regular)
                .applying(UIImage.SymbolConfiguration(paletteColors: [
                    UIColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1.0),
                    UIColor.white
                ]))
            checkButton.setImage(UIImage(systemName: "checkmark.circle.fill", withConfiguration: checkConfig), for: .normal)
        } else {
            let circleConfig = UIImage.SymbolConfiguration(pointSize: 23, weight: .light)
            checkButton.setImage(UIImage(systemName: "circle", withConfiguration: circleConfig), for: .normal)
            checkButton.tintColor = UIColor.white.withAlphaComponent(0.32)
        }
    }

    @objc private func handleToggle() {
        onToggleTapped?()
    }
}
