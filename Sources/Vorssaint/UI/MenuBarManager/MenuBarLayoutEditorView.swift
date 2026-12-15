// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MenuBarLayoutOrganizerState: ObservableObject {
    @Published var filterText = ""
    @Published var draggingItemID: String?
    @Published var hoveredItemDropID: String?
    @Published var hoveredSectionDrop: MenuBarSectionID?

    func resetDragAndHoverState() { draggingItemID = nil; hoveredItemDropID = nil; hoveredSectionDrop = nil }
    func resetTransientState() { filterText = ""; resetDragAndHoverState() }
}

@MainActor
final class MenuBarLayoutOrganizerController: NSObject, NSWindowDelegate {
    static let shared = MenuBarLayoutOrganizerController()

    private let state = MenuBarLayoutOrganizerState()
    private var window: NSWindow?
    private var languageCancellable: AnyCancellable?
    private var localKeyMonitor: Any?

    private override init() { super.init() }
    var isVisible: Bool { window?.isVisible == true }

    func show() {
        state.resetDragAndHoverState()
        let window = ensureWindow()
        window.title = FeatureStrings.menuBarManager(L10n.shared.language).organizerTitle
        if !window.isVisible { centerOnActiveScreen(window) }
        installKeyMonitor()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        MenuBarManagerService.shared.refreshItems(captureIcons: true)
    }

    func hide() {
        removeKeyMonitor(); state.resetTransientState(); window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        removeKeyMonitor(); state.resetTransientState()
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = self.window, window.isVisible, event.window === window,
                  !(window.firstResponder is NSText), !ShortcutCapture.isCapturing,
                  event.charactersIgnoringModifiers?.lowercased() == "z" else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).intersection([.command, .shift, .option, .control])
            if mods == .command { MenuBarManagerService.shared.undoLastMove(); return nil }
            if mods == [.command, .shift] { MenuBarManagerService.shared.redoLastMove(); return nil }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window { return existing }
        let created = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
        created.minSize = NSSize(width: 560, height: 380)
        created.titlebarAppearsTransparent = false
        created.isReleasedWhenClosed = false
        created.title = FeatureStrings.menuBarManager(L10n.shared.language).organizerTitle
        created.delegate = self
        created.contentView = NSHostingView(rootView: MenuBarLayoutOrganizerView(state: state))
        languageCancellable = L10n.shared.$language.receive(on: DispatchQueue.main).sink { [weak created] lang in
            created?.title = FeatureStrings.menuBarManager(lang).organizerTitle
        }
        self.window = created
        return created
    }

    private func centerOnActiveScreen(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let vis = screen?.visibleFrame else { window.center(); return }
        let sz = window.frame.size
        window.setFrameOrigin(NSPoint(x: vis.midX - sz.width / 2, y: vis.midY - sz.height / 2))
    }
}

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
                    sectionCard(.visible, title: s.sectionVisible, symbol: "eye", tint: .green, isEnabled: true)
                    sectionCard(.hidden, title: s.sectionHidden, symbol: "eye.slash", tint: .blue, isEnabled: true)
                    sectionCard(.alwaysHidden, title: s.sectionAlwaysHidden, symbol: "eye.slash.circle", tint: .purple, isEnabled: alwaysHiddenEnabled)
                }.padding(18)
            }
            if service.isMovingItem || service.statusMessage != nil || service.lastErrorMessage != nil {
                Divider()
                statusBar
            }
        }
        .frame(minWidth: 560, minHeight: 380)
        .onAppear { service.refreshItems(captureIcons: true) }
    }

    private var headerToolbar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(s.organizerTitle).font(.headline)
                Text(s.organizerSubtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
                TextField(s.filterPlaceholder, text: $state.filterText)
                    .textFieldStyle(.plain).font(.system(size: 12.5)).frame(width: 145)
                if !state.filterText.isEmpty {
                    Button { state.filterText = "" } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))

            HStack(spacing: 4) {
                Button { service.undoLastMove() } label: { Image(systemName: "arrow.uturn.backward") }
                    .help(s.undoButton).accessibilityLabel(s.undoButton).disabled(!service.canUndo || service.isMovingItem)
                Button { service.redoLastMove() } label: { Image(systemName: "arrow.uturn.forward") }
                    .help(s.redoButton).accessibilityLabel(s.redoButton).disabled(!service.canRedo || service.isMovingItem)
            }.buttonStyle(.bordered).controlSize(.small)

            Button { service.refreshItems(captureIcons: true) } label: {
                HStack(spacing: 5) {
                    if service.isRefreshing { ProgressView().controlSize(.mini) } else { Image(systemName: "arrow.clockwise") }
                    Text(s.refreshButton)
                }
            }.buttonStyle(.bordered).controlSize(.small).disabled(service.isRefreshing || service.isMovingItem)
        }.padding(.horizontal, 18).padding(.vertical, 12)
    }

    @ViewBuilder
    private var warningBanners: some View {
        if !permissions.accessibility {
            banner(symbol: "hand.raised.fill", text: s.accessibilityRequiredToMove) {
                Button(l10n.s.permissionRequest) { permissions.requestAccessibility() }.controlSize(.small)
                Button(l10n.s.permissionOpenSettings) { permissions.openAccessibilitySettings() }.controlSize(.small)
            }
        }
        if !service.layout.controlOrderValid {
            banner(symbol: "exclamationmark.triangle.fill", text: s.controlOrderWarning) {
                Button(s.resetControlPositionsButton) { service.resetControlPositions() }.controlSize(.small)
            }
        }
    }

    private func banner<Actions: View>(symbol: String, text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.orange)
            Text(text).font(.caption).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions()
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75))
    }

    private func filteredItems(in section: MenuBarSectionID) -> [MenuBarItemSnapshot] {
        let items = service.layout.items(in: section)
        let q = state.filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        let matched = Set(MenuBarManagerSupport.filterAndRank(items: items, query: q).map(\.id))
        return items.filter { matched.contains($0.id) }
    }

    private func sectionCard(_ section: MenuBarSectionID, title: String, symbol: String, tint: Color, isEnabled: Bool) -> some View {
        let all = service.layout.items(in: section), displayed = filteredItems(in: section)
        let targeted = isEnabled && state.hoveredSectionDrop == section && state.hoveredItemDropID == nil

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(isEnabled ? tint : Color.secondary.opacity(0.4)).frame(width: 8, height: 8)
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(isEnabled ? tint : .secondary)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(isEnabled ? .primary : .secondary)
                Text(String(format: s.itemCountFormat, all.count))
                    .font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(isEnabled ? tint : .secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill((isEnabled ? tint : Color.secondary).opacity(0.14)))
                Spacer()
            }

            if !isEnabled {
                Text(s.enableAlwaysHiddenHint).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4])).foregroundStyle(Color.secondary.opacity(0.25)))
            } else if displayed.isEmpty {
                Text(s.emptySectionHint).font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(targeted ? Color.accentColor : Color.secondary.opacity(0.28),
                                      style: StrokeStyle(lineWidth: targeted ? 1.5 : 1, dash: [4, 4]))
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(targeted ? Color.accentColor.opacity(0.08) : .clear)))
            } else {
                MenuBarFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(displayed) { itemChip(for: $0) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(isEnabled ? 0.04 : 0.02)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(targeted ? Color.accentColor : Color.primary.opacity(isEnabled ? 0.09 : 0.05), lineWidth: targeted ? 2 : 0.8))
        .opacity(isEnabled ? 1 : 0.65)
        .onDrop(of: [UTType.plainText], delegate: MenuBarDropDelegate(
            targetItemID: nil, section: section,
            isEnabled: isEnabled && permissions.accessibility && !service.isMovingItem,
            draggingItemID: $state.draggingItemID, hoveredItemDropID: $state.hoveredItemDropID,
            hoveredSectionDrop: $state.hoveredSectionDrop
        ) { draggedID in
            if service.layout.item(withID: draggedID) != nil {
                service.moveItem(draggedID, to: .intoSection(section, atStart: false))
            }
        })
    }

    @ViewBuilder
    private func itemChip(for item: MenuBarItemSnapshot) -> some View {
        let canDrag = item.isMovable && permissions.accessibility && !service.isMovingItem
        let chip = MenuBarLayoutItemChip(
            item: item, icon: service.icon(for: item), immovableBadge: s.immovableBadge,
            isDropTargeted: state.hoveredItemDropID == item.id
        )
        .contextMenu { itemContextMenu(for: item) }
        .onDrop(of: [UTType.plainText], delegate: MenuBarDropDelegate(
            targetItemID: item.id, section: nil,
            isEnabled: permissions.accessibility && !service.isMovingItem,
            draggingItemID: $state.draggingItemID, hoveredItemDropID: $state.hoveredItemDropID,
            hoveredSectionDrop: $state.hoveredSectionDrop
        ) { performDrop(draggedID: $0, onto: item) })

        if canDrag {
            chip.onDrag { state.draggingItemID = item.id; return NSItemProvider(object: item.id as NSString) }
        } else {
            chip
        }
    }

    @ViewBuilder
    private func itemContextMenu(for item: MenuBarItemSnapshot) -> some View {
        Button { service.triggerItem(item, rightClick: false) } label: { Label(s.clickItemAction, systemImage: "cursorarrow.click") }
        if item.isMovable && permissions.accessibility {
            let nb = service.layout.neighbors(of: item.id)
            let left = nb.left?.isMovable == true ? nb.left : nil
            let right = nb.right?.isMovable == true ? nb.right : nil
            if left != nil || right != nil {
                Divider()
                if let left { Button { service.moveItem(item, to: .leftOf(itemID: left.id)) } label: { Label(s.moveLeft, systemImage: "arrow.left") } }
                if let right { Button { service.moveItem(item, to: .rightOf(itemID: right.id)) } label: { Label(s.moveRight, systemImage: "arrow.right") } }
            }
            Divider()
            if item.section != .visible { Button { service.moveItem(item, to: .intoSection(.visible, atStart: false)) } label: { Label(s.moveToVisible, systemImage: "eye") } }
            if item.section != .hidden { Button { service.moveItem(item, to: .intoSection(.hidden, atStart: false)) } label: { Label(s.moveToHidden, systemImage: "eye.slash") } }
            if alwaysHiddenEnabled && item.section != .alwaysHidden {
                Button { service.moveItem(item, to: .intoSection(.alwaysHidden, atStart: false)) } label: { Label(s.moveToAlwaysHidden, systemImage: "eye.slash.circle") }
            }
        }
    }

    private func performDrop(draggedID: String, onto target: MenuBarItemSnapshot) {
        guard draggedID != target.id, service.layout.item(withID: draggedID) != nil else { return }
        let items = service.layout.items(in: target.section)
        let dragIdx = items.firstIndex(where: { $0.id == draggedID }), targetIdx = items.firstIndex(where: { $0.id == target.id })
        if !target.isMovable {
            if target.section == .visible, let di = dragIdx, let ti = targetIdx {
                var trail = items.count
                while trail > 0, !items[trail - 1].isMovable { trail -= 1 }
                if (ti >= trail && di + 1 == trail) || di + 1 == ti { return }
            }
            service.moveItem(draggedID, to: .leftOf(itemID: target.id))
            return
        }
        let dest: MenuBarMoveDestination = (dragIdx != nil && targetIdx != nil && dragIdx! < targetIdx!)
            ? .rightOf(itemID: target.id) : .leftOf(itemID: target.id)
        service.moveItem(draggedID, to: dest)
    }

    private var statusBar: some View {
        HStack(spacing: 8) {
            if service.isMovingItem { ProgressView().controlSize(.small) }
            else if service.lastErrorMessage != nil { Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
            else { Image(systemName: "info.circle").font(.caption).foregroundStyle(.secondary) }
            if let error = service.lastErrorMessage { Text(error).font(.caption).foregroundStyle(.orange).lineLimit(2) }
            else if let status = service.statusMessage { Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
        }.padding(.horizontal, 16).padding(.vertical, 8).background(Color.primary.opacity(0.03))
    }
}

private struct MenuBarLayoutItemChip: View {
    let item: MenuBarItemSnapshot
    let icon: NSImage?
    let immovableBadge: String
    let isDropTargeted: Bool
    @State private var isHovered = false

    private var tooltip: String {
        ([item.displayName] + (item.subtitle.flatMap { $0.isEmpty ? nil : [$0] } ?? [])
            + (item.isMovable ? [] : ["(\(immovableBadge))"])).joined(separator: " - ")
    }

    var body: some View {
        HStack(spacing: 6) {
            if let icon {
                Image(nsImage: icon).renderingMode(icon.isTemplate ? .template : .original)
                    .interpolation(.high).resizable().scaledToFit().frame(width: 22, height: 22).foregroundStyle(.primary)
            } else {
                Image(systemName: "app.dashed").font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 22, height: 22)
            }
            Text(item.displayName).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary)
                .lineLimit(1).truncationMode(.tail).frame(maxWidth: 115, alignment: .leading)
            if !item.isMovable {
                Image(systemName: "lock.fill").font(.system(size: 9.5)).foregroundStyle(.secondary).help(immovableBadge)
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(isDropTargeted ? Color.accentColor.opacity(0.14) : Color.primary.opacity(isHovered ? 0.09 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(isDropTargeted ? Color.accentColor : Color.primary.opacity(isHovered ? 0.22 : 0.11),
                          lineWidth: isDropTargeted ? 2 : 0.8))
        .onHover { isHovered = $0 }
        .help(tooltip)
    }
}

/// Unified drop delegate for both item chips (`targetItemID != nil`) and section containers (`section != nil`).
private struct MenuBarDropDelegate: DropDelegate {
    let targetItemID: String?
    let section: MenuBarSectionID?
    let isEnabled: Bool
    @Binding var draggingItemID: String?
    @Binding var hoveredItemDropID: String?
    @Binding var hoveredSectionDrop: MenuBarSectionID?
    let onDropItemID: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool { isEnabled && info.hasItemsConforming(to: [UTType.plainText]) }

    func dropEntered(info: DropInfo) {
        guard isEnabled else { return }
        if let targetItemID {
            hoveredSectionDrop = nil
            if draggingItemID != targetItemID { hoveredItemDropID = targetItemID }
        } else if let section {
            hoveredSectionDrop = section
        }
    }

    func dropExited(info: DropInfo) {
        if let targetItemID, hoveredItemDropID == targetItemID { hoveredItemDropID = nil }
        if let section, hoveredSectionDrop == section { hoveredSectionDrop = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if let targetItemID {
            return DropProposal(operation: (isEnabled && draggingItemID != targetItemID) ? .move : .cancel)
        }
        return DropProposal(operation: isEnabled ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        if targetItemID != nil { hoveredItemDropID = nil }
        hoveredSectionDrop = nil
        let fallbackID = draggingItemID
        draggingItemID = nil
        guard isEnabled else { return false }
        if let provider = info.itemProviders(for: [UTType.plainText]).first {
            provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let id = object as? String, !id.isEmpty else { return }
                Task { @MainActor in onDropItemID(id) }
            }
            return true
        }
        if let fallbackID { onDropItemID(fallbackID); return true }
        return false
    }
}

private struct MenuBarFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8, verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, usedW: CGFloat = 0
        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > maxW { x = 0; y += rowH + verticalSpacing; rowH = 0 }
            usedW = max(usedW, x + sz.width); rowH = max(rowH, sz.height); x += sz.width + horizontalSpacing
        }
        return CGSize(width: proposal.width ?? usedW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for sub in subviews {
            let sz = sub.sizeThatFits(.unspecified)
            if x > bounds.minX, x + sz.width > bounds.maxX { x = bounds.minX; y += rowH + verticalSpacing; rowH = 0 }
            sub.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            rowH = max(rowH, sz.height); x += sz.width + horizontalSpacing
        }
    }
}
