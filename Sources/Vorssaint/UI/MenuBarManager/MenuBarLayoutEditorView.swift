// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Transient organizer UI state owned by `MenuBarLayoutOrganizerController` so
/// closing or reopening the window cleanly resets filter, drag, and hover state.
@MainActor
final class MenuBarLayoutOrganizerState: ObservableObject {
    @Published var filterText = ""
    @Published var draggingItemID: String?
    @Published var hoveredItemDropID: String?
    @Published var hoveredSectionDrop: MenuBarSectionID?

    func resetDragAndHoverState() {
        draggingItemID = nil
        hoveredItemDropID = nil
        hoveredSectionDrop = nil
    }

    func resetTransientState() {
        filterText = ""
        resetDragAndHoverState()
    }
}

/// Controls the pop-out resizable Menu Bar Layout Organizer window where users
/// drag and drop status items across Visible, Hidden, and Always-Hidden sections.
@MainActor
final class MenuBarLayoutOrganizerController: NSObject, NSWindowDelegate {
    static let shared = MenuBarLayoutOrganizerController()

    private let state = MenuBarLayoutOrganizerState()
    private var window: NSWindow?
    private var languageCancellable: AnyCancellable?
    private var localKeyMonitor: Any?

    private static let defaultSize = NSSize(width: 720, height: 480)
    private static let minSize = NSSize(width: 560, height: 380)

    private override init() {
        super.init()
    }

    var isVisible: Bool { window?.isVisible == true }

    func show() {
        state.resetDragAndHoverState()
        let window = ensureWindow()
        window.title = FeatureStrings.menuBarManager(L10n.shared.language).organizerTitle

        if !window.isVisible {
            centerOnActiveScreen(window)
        }

        installKeyMonitor()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        MenuBarManagerService.shared.refreshItems(captureIcons: true)
    }

    func hide() {
        removeKeyMonitor()
        state.resetTransientState()
        window?.orderOut(nil)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        removeKeyMonitor()
        state.resetTransientState()
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let window = self.window,
                  window.isVisible,
                  event.window === window,
                  !(window.firstResponder is NSText),
                  !ShortcutCapture.isCapturing else {
                return event
            }
            let modifiers = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .intersection([.command, .shift, .option, .control])
            guard event.charactersIgnoringModifiers?.lowercased() == "z" else {
                return event
            }
            if modifiers == .command {
                MenuBarManagerService.shared.undoLastMove()
                return nil
            }
            if modifiers == [.command, .shift] {
                MenuBarManagerService.shared.redoLastMove()
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let created = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.minSize = Self.minSize
        created.titlebarAppearsTransparent = false
        created.isReleasedWhenClosed = false
        created.title = FeatureStrings.menuBarManager(L10n.shared.language).organizerTitle
        created.delegate = self

        let host = NSHostingView(rootView: MenuBarLayoutOrganizerView(state: state))
        created.contentView = host

        languageCancellable = L10n.shared.$language
            .receive(on: DispatchQueue.main)
            .sink { [weak created] language in
                created?.title = FeatureStrings.menuBarManager(language).organizerTitle
            }

        self.window = created
        return created
    }

    private func centerOnActiveScreen(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            window.center()
            return
        }
        let size = window.frame.size
        let origin = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2
        )
        window.setFrameOrigin(origin)
    }
}

// MARK: - Organizer Root View

struct MenuBarLayoutOrganizerView: View {
    @ObservedObject var state: MenuBarLayoutOrganizerState
    @ObservedObject private var service = MenuBarManagerService.shared
    @ObservedObject private var permissions = Permissions.shared
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(DefaultsKey.menuBarAlwaysHiddenEnabled) private var alwaysHiddenEnabled = false

    private var s: MenuBarManagerStrings { FeatureStrings.menuBarManager(l10n.language) }

    var body: some View {
        VStack(spacing: 0) {
            headerToolbar
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    warningBanners

                    sectionCard(
                        section: .visible,
                        title: s.sectionVisible,
                        symbol: "eye",
                        tint: .green,
                        isEnabled: true
                    )

                    sectionCard(
                        section: .hidden,
                        title: s.sectionHidden,
                        symbol: "eye.slash",
                        tint: .blue,
                        isEnabled: true
                    )

                    sectionCard(
                        section: .alwaysHidden,
                        title: s.sectionAlwaysHidden,
                        symbol: "eye.slash.circle",
                        tint: .purple,
                        isEnabled: alwaysHiddenEnabled
                    )
                }
                .padding(18)
            }

            if showsStatusBar {
                Divider()
                statusBar
            }
        }
        .frame(minWidth: 560, minHeight: 380)
        .onAppear {
            service.refreshItems(captureIcons: true)
        }
    }

    // MARK: - Header Toolbar

    private var headerToolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.organizerTitle)
                    .font(.headline)
                Text(s.organizerSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(s.filterPlaceholder, text: $state.filterText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .frame(width: 145)
                if !state.filterText.isEmpty {
                    Button {
                        state.filterText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
            )

            HStack(spacing: 4) {
                Button {
                    service.undoLastMove()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .help(s.undoButton)
                .accessibilityLabel(s.undoButton)
                .disabled(!service.canUndo || service.isMovingItem)

                Button {
                    service.redoLastMove()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                }
                .help(s.redoButton)
                .accessibilityLabel(s.redoButton)
                .disabled(!service.canRedo || service.isMovingItem)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                service.refreshItems(captureIcons: true)
            } label: {
                HStack(spacing: 5) {
                    if service.isRefreshing {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(s.refreshButton)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(service.isRefreshing || service.isMovingItem)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: - Warning Banners

    @ViewBuilder
    private var warningBanners: some View {
        if !permissions.accessibility {
            HStack(spacing: 10) {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.orange)
                Text(s.accessibilityRequiredToMove)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(l10n.s.permissionRequest) {
                    permissions.requestAccessibility()
                }
                .controlSize(.small)
                Button(l10n.s.permissionOpenSettings) {
                    permissions.openAccessibilitySettings()
                }
                .controlSize(.small)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.orange.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
            )
        }

        if !service.layout.controlOrderValid {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(s.controlOrderWarning)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(s.resetControlPositionsButton) {
                    service.resetControlPositions()
                }
                .controlSize(.small)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.orange.opacity(0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
            )
        }
    }

    // MARK: - Section Card

    private func filteredItems(in section: MenuBarSectionID) -> [MenuBarItemSnapshot] {
        let items = service.layout.items(in: section)
        let trimmed = state.filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return items }
        let matchedIDs = Set(MenuBarManagerSupport.filterAndRank(items: items, query: trimmed).map(\.id))
        return items.filter { matchedIDs.contains($0.id) }
    }

    @ViewBuilder
    private func sectionCard(
        section: MenuBarSectionID,
        title: String,
        symbol: String,
        tint: Color,
        isEnabled: Bool
    ) -> some View {
        let allInSection = service.layout.items(in: section)
        let displayed = filteredItems(in: section)
        let isDropTargeted = isEnabled && state.hoveredSectionDrop == section && state.hoveredItemDropID == nil

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(isEnabled ? tint : Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isEnabled ? tint : .secondary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isEnabled ? .primary : .secondary)
                Text(String(format: s.itemCountFormat, allInSection.count))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(isEnabled ? tint : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill((isEnabled ? tint : Color.secondary).opacity(0.14))
                    )
                Spacer()
            }

            if !isEnabled {
                Text(s.enableAlwaysHiddenHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .foregroundStyle(Color.secondary.opacity(0.25))
                    )
            } else if displayed.isEmpty {
                Text(s.emptySectionHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .center)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.28),
                                style: StrokeStyle(lineWidth: isDropTargeted ? 1.5 : 1, dash: [4, 4])
                            )
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                            )
                    )
            } else {
                MenuBarFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(displayed) { item in
                        itemChip(for: item)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(isEnabled ? 0.04 : 0.02))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color.primary.opacity(isEnabled ? 0.09 : 0.05),
                    lineWidth: isDropTargeted ? 2 : 0.8
                )
        )
        .opacity(isEnabled ? 1 : 0.65)
        .onDrop(
            of: [UTType.plainText],
            delegate: MenuBarSectionDropDelegate(
                section: section,
                isEnabled: isEnabled && permissions.accessibility && !service.isMovingItem,
                draggingItemID: $state.draggingItemID,
                hoveredSectionDrop: $state.hoveredSectionDrop,
                onDropItemID: { draggedID in
                    guard service.layout.item(withID: draggedID) != nil else { return }
                    service.moveItem(draggedID, to: .intoSection(section, atStart: false))
                }
            )
        )
    }

    // MARK: - Item Chip

    @ViewBuilder
    private func itemChip(for item: MenuBarItemSnapshot) -> some View {
        let isDropTargeted = state.hoveredItemDropID == item.id
        let canDrag = item.isMovable && permissions.accessibility && !service.isMovingItem

        let chip = MenuBarLayoutItemChip(
            item: item,
            icon: service.icon(for: item),
            immovableBadge: s.immovableBadge,
            isDropTargeted: isDropTargeted
        )
        .contextMenu {
            itemContextMenu(for: item)
        }
        .onDrop(
            of: [UTType.plainText],
            delegate: MenuBarItemDropDelegate(
                targetItem: item,
                isEnabled: permissions.accessibility && !service.isMovingItem,
                draggingItemID: $state.draggingItemID,
                hoveredItemDropID: $state.hoveredItemDropID,
                hoveredSectionDrop: $state.hoveredSectionDrop,
                onDropItemID: { draggedID in
                    performDrop(draggedID: draggedID, onto: item)
                }
            )
        )

        if canDrag {
            chip.onDrag {
                state.draggingItemID = item.id
                return NSItemProvider(object: item.id as NSString)
            }
        } else {
            chip
        }
    }

    @ViewBuilder
    private func itemContextMenu(for item: MenuBarItemSnapshot) -> some View {
        Button {
            service.triggerItem(item, rightClick: false)
        } label: {
            Label(s.clickItemAction, systemImage: "cursorarrow.click")
        }

        if item.isMovable && permissions.accessibility {
            let neighbors = service.layout.neighbors(of: item.id)
            let movableLeft = neighbors.left?.isMovable == true ? neighbors.left : nil
            let movableRight = neighbors.right?.isMovable == true ? neighbors.right : nil
            if movableLeft != nil || movableRight != nil {
                Divider()
                if let left = movableLeft {
                    Button {
                        service.moveItem(item, to: .leftOf(itemID: left.id))
                    } label: {
                        Label(s.moveLeft, systemImage: "arrow.left")
                    }
                }
                if let right = movableRight {
                    Button {
                        service.moveItem(item, to: .rightOf(itemID: right.id))
                    } label: {
                        Label(s.moveRight, systemImage: "arrow.right")
                    }
                }
            }

            Divider()

            if item.section != .visible {
                Button {
                    service.moveItem(item, to: .intoSection(.visible, atStart: false))
                } label: {
                    Label(s.moveToVisible, systemImage: "eye")
                }
            }
            if item.section != .hidden {
                Button {
                    service.moveItem(item, to: .intoSection(.hidden, atStart: false))
                } label: {
                    Label(s.moveToHidden, systemImage: "eye.slash")
                }
            }
            if alwaysHiddenEnabled && item.section != .alwaysHidden {
                Button {
                    service.moveItem(item, to: .intoSection(.alwaysHidden, atStart: false))
                } label: {
                    Label(s.moveToAlwaysHidden, systemImage: "eye.slash.circle")
                }
            }
        }
    }

    private func performDrop(draggedID: String, onto target: MenuBarItemSnapshot) {
        guard draggedID != target.id, service.layout.item(withID: draggedID) != nil else { return }
        let targetSectionItems = service.layout.items(in: target.section)
        if !target.isMovable {
            if target.section == .visible,
               let draggedIndex = targetSectionItems.firstIndex(where: { $0.id == draggedID }),
               let targetIndex = targetSectionItems.firstIndex(where: { $0.id == target.id })
            {
                var trailingImmovableStart = targetSectionItems.count
                while trailingImmovableStart > 0, !targetSectionItems[trailingImmovableStart - 1].isMovable {
                    trailingImmovableStart -= 1
                }
                if (targetIndex >= trailingImmovableStart && draggedIndex + 1 == trailingImmovableStart)
                    || draggedIndex + 1 == targetIndex
                {
                    return
                }
            }
            // Drop immediately left of an immovable system item (e.g. Clock / Control Center).
            service.moveItem(draggedID, to: .leftOf(itemID: target.id))
            return
        }

        if let draggedIndex = targetSectionItems.firstIndex(where: { $0.id == draggedID }),
           let targetIndex = targetSectionItems.firstIndex(where: { $0.id == target.id }),
           draggedIndex < targetIndex
        {
            service.moveItem(draggedID, to: .rightOf(itemID: target.id))
        } else {
            service.moveItem(draggedID, to: .leftOf(itemID: target.id))
        }
    }

    // MARK: - Bottom Status Bar

    private var showsStatusBar: Bool {
        service.isMovingItem || service.statusMessage != nil || service.lastErrorMessage != nil
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if service.isMovingItem {
                ProgressView()
                    .controlSize(.small)
            } else if service.lastErrorMessage != nil {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error = service.lastErrorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if let status = service.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.03))
    }
}

// MARK: - Item Chip View

private struct MenuBarLayoutItemChip: View {
    let item: MenuBarItemSnapshot
    let icon: NSImage?
    let immovableBadge: String
    let isDropTargeted: Bool

    @State private var isHovered = false

    private var tooltip: String {
        var parts = [item.displayName]
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            parts.append(subtitle)
        }
        if !item.isMovable {
            parts.append("(\(immovableBadge))")
        }
        return parts.joined(separator: " — ")
    }

    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(nsImage: icon)
                    .renderingMode(icon.isTemplate ? .template : .original)
                    .interpolation(.high)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .foregroundStyle(.primary)
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
            }

            Text(item.displayName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 115, alignment: .leading)

            if !item.isMovable {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .help(immovableBadge)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(chipFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color.primary.opacity(isHovered ? 0.22 : 0.11),
                    lineWidth: isDropTargeted ? 2 : 0.8
                )
        )
        .onHover { isHovered = $0 }
        .help(tooltip)
    }

    private var chipFill: Color {
        if isDropTargeted {
            return Color.accentColor.opacity(0.14)
        }
        if isHovered {
            return Color.primary.opacity(0.09)
        }
        return Color.primary.opacity(0.05)
    }
}

// MARK: - Drop Delegates

private struct MenuBarItemDropDelegate: DropDelegate {
    let targetItem: MenuBarItemSnapshot
    let isEnabled: Bool
    @Binding var draggingItemID: String?
    @Binding var hoveredItemDropID: String?
    @Binding var hoveredSectionDrop: MenuBarSectionID?
    let onDropItemID: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        isEnabled && info.hasItemsConforming(to: [UTType.plainText])
    }

    func dropEntered(info: DropInfo) {
        guard isEnabled else { return }
        hoveredSectionDrop = nil
        guard draggingItemID != targetItem.id else { return }
        hoveredItemDropID = targetItem.id
    }

    func dropExited(info: DropInfo) {
        if hoveredItemDropID == targetItem.id {
            hoveredItemDropID = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: (isEnabled && draggingItemID != targetItem.id) ? .move : .cancel)
    }

    func performDrop(info: DropInfo) -> Bool {
        hoveredItemDropID = nil
        hoveredSectionDrop = nil
        let fallbackID = draggingItemID
        draggingItemID = nil
        guard isEnabled else { return false }

        if let provider = info.itemProviders(for: [UTType.plainText]).first {
            provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let resolvedID = object as? String, !resolvedID.isEmpty else { return }
                Task { @MainActor in
                    onDropItemID(resolvedID)
                }
            }
            return true
        }
        if let fallbackID {
            onDropItemID(fallbackID)
            return true
        }
        return false
    }
}

private struct MenuBarSectionDropDelegate: DropDelegate {
    let section: MenuBarSectionID
    let isEnabled: Bool
    @Binding var draggingItemID: String?
    @Binding var hoveredSectionDrop: MenuBarSectionID?
    let onDropItemID: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        isEnabled && info.hasItemsConforming(to: [UTType.plainText])
    }

    func dropEntered(info: DropInfo) {
        guard isEnabled else { return }
        hoveredSectionDrop = section
    }

    func dropExited(info: DropInfo) {
        if hoveredSectionDrop == section {
            hoveredSectionDrop = nil
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: isEnabled ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        hoveredSectionDrop = nil
        let fallbackID = draggingItemID
        draggingItemID = nil
        guard isEnabled else { return false }

        if let provider = info.itemProviders(for: [UTType.plainText]).first {
            provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let resolvedID = object as? String, !resolvedID.isEmpty else { return }
                Task { @MainActor in
                    onDropItemID(resolvedID)
                }
            }
            return true
        }
        if let fallbackID {
            onDropItemID(fallbackID)
            return true
        }
        return false
    }
}

// MARK: - Wrapping Flow Layout

/// Arranges item chips left-to-right and wraps cleanly onto additional rows
/// inside each section card without requiring horizontal scrolling.
private struct MenuBarFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0, currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, currentX + size.width)
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
        }

        let totalWidth = proposal.width ?? usedWidth
        return CGSize(width: totalWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX, currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            rowHeight = max(rowHeight, size.height)
            currentX += size.width + horizontalSpacing
        }
    }
}
