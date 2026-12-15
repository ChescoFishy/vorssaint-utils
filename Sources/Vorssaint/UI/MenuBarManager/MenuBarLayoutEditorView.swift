// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum MenuBarDropPlacement: Equatable {
    case before(String)
    case after(String)
    case section(MenuBarSectionID)
}

@MainActor
final class MenuBarLayoutOrganizerState: ObservableObject {
    @Published var filterText = ""
    @Published var draggingItemID: String?
    @Published var dropPlacement: MenuBarDropPlacement?

    func resetDragState() { draggingItemID = nil; dropPlacement = nil }
}

/// Kept as a lightweight shim so teardown/lifecycle calls remain clean.
@MainActor
final class MenuBarLayoutOrganizerController {
    static let shared = MenuBarLayoutOrganizerController()
    private init() {}
    var isVisible: Bool { false }
    func show() { MenuBarManagerService.shared.openLayoutOrganizer() }
    func hide() {}
}

/// Visual, drag-and-drop Menu Bar Layout organizer embedded directly inside Menu Bar Manager settings.
struct MenuBarInlineLayoutCard: View {
    @StateObject private var state = MenuBarLayoutOrganizerState()
    @ObservedObject private var service = MenuBarManagerService.shared
    @ObservedObject private var permissions = Permissions.shared
    @ObservedObject private var l10n = L10n.shared
    @AppStorage(DefaultsKey.menuBarAlwaysHiddenEnabled) private var alwaysHiddenEnabled = false

    private var s: MenuBarManagerStrings { FeatureStrings.menuBarManager(l10n.language) }

    private var hasAnyItems: Bool { !service.layout.allItems.isEmpty }
    private var isMultiItemOwner: Set<String> {
        var counts: [String: Int] = [:]
        for item in service.layout.allItems { counts[item.displayName, default: 0] += 1 }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    var body: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                headerRow
                if !permissions.accessibility {
                    inlineBanner(symbol: "hand.raised.fill", text: s.accessibilityRequiredToMove) {
                        Button(l10n.s.permissionRequest) { permissions.requestAccessibility() }.controlSize(.small)
                        Button(l10n.s.permissionOpenSettings) { permissions.openAccessibilitySettings() }.controlSize(.small)
                    }
                }
                if service.isActive {
                    sectionLane(.visible, title: s.sectionVisible, symbol: "eye", tint: .green)
                    sectionLane(.hidden, title: s.sectionHidden, symbol: "eye.slash", tint: .blue)
                    if alwaysHiddenEnabled {
                        sectionLane(.alwaysHidden, title: s.sectionAlwaysHidden, symbol: "eye.slash.circle", tint: .purple)
                    }
                    if service.isMovingItem || service.statusMessage != nil || service.lastErrorMessage != nil {
                        statusRow
                    }
                } else {
                    Text(s.enableCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.03)))
                }
            }
        }
        .onAppear {
            if service.isActive { service.refreshItems(captureIcons: true) }
        }
        .onChange(of: service.isActive) { _, active in
            state.resetDragState()
            if active { service.refreshItems(captureIcons: true) }
        }
    }

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.organizerTitle).font(.subheadline.weight(.semibold))
                    Text(s.organizerSubtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    Button { service.undoLastMove() } label: { Image(systemName: "arrow.uturn.backward") }
                        .help(s.undoButton).accessibilityLabel(s.undoButton)
                        .disabled(!service.isActive || !service.canUndo || service.isMovingItem)
                    Button { service.redoLastMove() } label: { Image(systemName: "arrow.uturn.forward") }
                        .help(s.redoButton).accessibilityLabel(s.redoButton)
                        .disabled(!service.isActive || !service.canRedo || service.isMovingItem)
                }.buttonStyle(.bordered).controlSize(.small)

                Button { service.refreshItems(captureIcons: true) } label: {
                    HStack(spacing: 4) {
                        if service.isRefreshing { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "arrow.clockwise") }
                        Text(s.refreshButton)
                    }
                }.buttonStyle(.bordered).controlSize(.small).disabled(!service.isActive || service.isRefreshing || service.isMovingItem)

                Button { service.openSearchPanel() } label: {
                    Image(systemName: "magnifyingglass")
                }.buttonStyle(.bordered).controlSize(.small).help(s.openSearchButton).accessibilityLabel(s.openSearchButton)
                    .disabled(!service.isActive)
            }

            if service.isActive && hasAnyItems {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 12)).foregroundStyle(.secondary)
                    TextField(s.filterPlaceholder, text: $state.filterText)
                        .textFieldStyle(.plain).font(.system(size: 12))
                    if !state.filterText.isEmpty {
                        Button { state.filterText = "" } label: {
                            Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.75))
            }
        }
    }

    private func inlineBanner<Actions: View>(symbol: String, text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.orange)
            Text(text).font(.caption).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            actions()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.orange.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75))
    }

    private func filteredItems(in section: MenuBarSectionID) -> [MenuBarItemSnapshot] {
        let items = service.layout.items(in: section)
        let q = state.filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        let matched = Set(MenuBarManagerSupport.filterAndRank(items: items, query: q).map(\.id))
        return items.filter { matched.contains($0.id) }
    }

    private func sectionLane(_ section: MenuBarSectionID, title: String, symbol: String, tint: Color) -> some View {
        let all = service.layout.items(in: section)
        let displayed = filteredItems(in: section)
        let multiOwners = isMultiItemOwner
        let isTargeted = state.dropPlacement == .section(section)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Image(systemName: symbol).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(tint)
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.primary)
                Text(String(format: s.itemCountFormat, all.count))
                    .font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(tint)
                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                    .background(Capsule().fill(tint.opacity(0.15)))
                Spacer()
            }

            Group {
                if displayed.isEmpty {
                    Text(s.emptySectionHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.25),
                                              style: StrokeStyle(lineWidth: isTargeted ? 1.5 : 1, dash: [4, 4]))
                                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isTargeted ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.02)))
                        )
                } else {
                    MenuBarFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(displayed) { item in
                            itemChip(for: item, disambiguate: multiOwners.contains(item.displayName))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(isTargeted ? Color.accentColor.opacity(0.07) : Color.primary.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(isTargeted ? Color.accentColor : Color.primary.opacity(0.08),
                                          lineWidth: isTargeted ? 1.75 : 0.75)
                    )
                }
            }
            .onDrop(of: [UTType.plainText], delegate: MenuBarSectionDropDelegate(
                section: section,
                isEnabled: permissions.accessibility && !service.isMovingItem,
                state: state
            ) { draggedID in
                guard service.layout.item(withID: draggedID) != nil else { return }
                service.moveItem(draggedID, to: .intoSection(section, atStart: false))
            })
        }
    }

    @ViewBuilder
    private func itemChip(for item: MenuBarItemSnapshot, disambiguate: Bool) -> some View {
        let canInteract = permissions.accessibility && !service.isMovingItem
        let canDrag = item.isMovable && canInteract
        let insertBefore = state.dropPlacement == .before(item.id)
        let insertAfter = state.dropPlacement == .after(item.id)

        let chip = MenuBarLayoutItemChip(
            item: item,
            label: chipLabel(for: item, disambiguate: disambiguate),
            icon: service.icon(for: item),
            immovableBadge: s.immovableBadge,
            quickMoveSymbol: quickToggleSymbol(for: item),
            quickMoveTooltip: quickToggleTooltip(for: item),
            canQuickMove: canDrag,
            isDragging: state.draggingItemID == item.id,
            insertBefore: insertBefore,
            insertAfter: insertAfter,
            onQuickMove: { quickToggleSection(for: item) }
        )
        .contextMenu { itemContextMenu(for: item) }
        .onDrop(of: [UTType.plainText], delegate: MenuBarItemDropDelegate(
            targetItem: item,
            isEnabled: canInteract,
            state: state
        ) { draggedID, placeBefore in
            performDrop(draggedID: draggedID, onto: item, placeBefore: placeBefore)
        })

        if canDrag {
            chip.onDrag {
                state.draggingItemID = item.id
                return NSItemProvider(object: item.id as NSString)
            }
        } else {
            chip
        }
    }

    private func chipLabel(for item: MenuBarItemSnapshot, disambiguate: Bool) -> String {
        guard disambiguate, let sub = item.subtitle, !sub.isEmpty else { return item.displayName }
        let cleaned = sub.replacingOccurrences(of: "\(item.displayName): ", with: "", options: .caseInsensitive)
        return cleaned.count <= 18 ? "\(item.displayName) · \(cleaned)" : item.displayName
    }

    private func quickToggleSymbol(for item: MenuBarItemSnapshot) -> String {
        item.section == .visible ? "eye.slash" : "eye"
    }

    private func quickToggleTooltip(for item: MenuBarItemSnapshot) -> String {
        item.section == .visible ? s.moveToHidden : s.moveToVisible
    }

    private func quickToggleSection(for item: MenuBarItemSnapshot) {
        let dest: MenuBarSectionID = item.section == .visible ? .hidden : .visible
        service.moveItem(item, to: .intoSection(dest, atStart: false))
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

    private func performDrop(draggedID: String, onto target: MenuBarItemSnapshot, placeBefore: Bool) {
        guard draggedID != target.id, service.layout.item(withID: draggedID) != nil else { return }
        if !target.isMovable {
            service.moveItem(draggedID, to: .leftOf(itemID: target.id))
            return
        }
        service.moveItem(draggedID, to: placeBefore ? .leftOf(itemID: target.id) : .rightOf(itemID: target.id))
    }

    private var statusRow: some View {
        HStack(spacing: 7) {
            if service.isMovingItem { ProgressView().controlSize(.mini) }
            else if service.lastErrorMessage != nil { Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange) }
            else { Image(systemName: "info.circle").font(.caption).foregroundStyle(.secondary) }
            if let error = service.lastErrorMessage { Text(error).font(.caption).foregroundStyle(.orange).lineLimit(2) }
            else if let status = service.statusMessage { Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }
}

private struct MenuBarLayoutItemChip: View {
    let item: MenuBarItemSnapshot
    let label: String
    let icon: NSImage?
    let immovableBadge: String
    let quickMoveSymbol: String
    let quickMoveTooltip: String
    let canQuickMove: Bool
    let isDragging: Bool
    let insertBefore: Bool
    let insertAfter: Bool
    let onQuickMove: () -> Void
    @State private var isHovered = false

    private var tooltip: String {
        ([item.displayName] + (item.subtitle.flatMap { $0.isEmpty ? nil : [$0] } ?? [])
            + (item.isMovable ? [] : ["(\(immovableBadge))"])).joined(separator: " — ")
    }

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                if let icon {
                    Image(nsImage: icon)
                        .renderingMode(icon.isTemplate ? .template : .original)
                        .interpolation(.high)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 26, maxHeight: 20)
                        .foregroundStyle(.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                } else {
                    Image(systemName: "app.dashed")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 20, maxWidth: 28, minHeight: 20, maxHeight: 20)

            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 118, alignment: .leading)

            if !item.isMovable {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            } else if isHovered && canQuickMove {
                Button(action: onQuickMove) {
                    Image(systemName: quickMoveSymbol)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .help(quickMoveTooltip)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.11 : 0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(isHovered ? 0.24 : 0.10), lineWidth: 0.75)
        )
        .overlay(alignment: .leading) {
            if insertBefore {
                Capsule().fill(Color.accentColor).frame(width: 2.5).padding(.vertical, 2).offset(x: -4)
            }
        }
        .overlay(alignment: .trailing) {
            if insertAfter {
                Capsule().fill(Color.accentColor).frame(width: 2.5).padding(.vertical, 2).offset(x: 4)
            }
        }
        .opacity(isDragging ? 0.45 : 1)
        .onHover { isHovered = $0 }
        .help(tooltip)
    }
}

private struct MenuBarItemDropDelegate: DropDelegate {
    let targetItem: MenuBarItemSnapshot
    let isEnabled: Bool
    let state: MenuBarLayoutOrganizerState
    let onDropItem: (String, Bool) -> Void

    private func isBefore(_ info: DropInfo) -> Bool {
        if !targetItem.isMovable { return true }
        return info.location.x < 56
    }

    func validateDrop(info: DropInfo) -> Bool {
        isEnabled && (state.draggingItemID != nil || info.hasItemsConforming(to: [UTType.plainText]))
    }

    func dropEntered(info: DropInfo) {
        guard isEnabled, state.draggingItemID != targetItem.id else { return }
        state.dropPlacement = isBefore(info) ? .before(targetItem.id) : .after(targetItem.id)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard isEnabled, state.draggingItemID != targetItem.id else { return DropProposal(operation: .cancel) }
        state.dropPlacement = isBefore(info) ? .before(targetItem.id) : .after(targetItem.id)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if state.dropPlacement == .before(targetItem.id) || state.dropPlacement == .after(targetItem.id) {
            state.dropPlacement = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        let placeBefore = isBefore(info)
        let syncID = state.draggingItemID
        state.resetDragState()
        guard isEnabled else { return false }
        if let syncID, !syncID.isEmpty {
            onDropItem(syncID, placeBefore)
            return true
        }
        guard let provider = info.itemProviders(for: [UTType.plainText]).first else { return false }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let id = object as? String, !id.isEmpty else { return }
            Task { @MainActor in onDropItem(id, placeBefore) }
        }
        return true
    }
}

private struct MenuBarSectionDropDelegate: DropDelegate {
    let section: MenuBarSectionID
    let isEnabled: Bool
    let state: MenuBarLayoutOrganizerState
    let onDropItemID: (String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        isEnabled && (state.draggingItemID != nil || info.hasItemsConforming(to: [UTType.plainText]))
    }

    func dropEntered(info: DropInfo) {
        guard isEnabled else { return }
        if case .before = state.dropPlacement { return }
        if case .after = state.dropPlacement { return }
        state.dropPlacement = .section(section)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard isEnabled else { return DropProposal(operation: .forbidden) }
        if state.dropPlacement == nil { state.dropPlacement = .section(section) }
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if state.dropPlacement == .section(section) { state.dropPlacement = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let syncID = state.draggingItemID
        state.resetDragState()
        guard isEnabled else { return false }
        if let syncID, !syncID.isEmpty {
            onDropItemID(syncID)
            return true
        }
        guard let provider = info.itemProviders(for: [UTType.plainText]).first else { return false }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let id = object as? String, !id.isEmpty else { return }
            Task { @MainActor in onDropItemID(id) }
        }
        return true
    }
}

private struct MenuBarFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6, verticalSpacing: CGFloat = 6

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
