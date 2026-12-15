// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Spotlight-style quick search panel for finding and triggering any menu bar
/// item across Visible, Hidden, and Always-Hidden sections.
@MainActor
final class MenuBarSearchPanelController: NSObject, NSWindowDelegate {
    static let shared = MenuBarSearchPanelController()

    private var panel: KeyableSearchPanel?
    private let viewModel = MenuBarSearchViewModel()
    private var localKeyMonitor: Any?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?

    private static let panelWidth: CGFloat = 460
    private static let panelHeight: CGFloat = 420

    private override init() {
        super.init()
    }

    var isVisible: Bool { panel?.isVisible == true }

    func toggle() {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        viewModel.resetForPresentation()
        MenuBarManagerService.shared.refreshItems(captureIcons: true)

        let panel = ensurePanel()
        position(panel)
        installMonitors()

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        focusSearchField(in: panel)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        removeMonitors()
        guard let panel else { return }
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        if isVisible {
            dismissPanel()
        }
    }

    // MARK: - Panel Setup & Positioning

    private func ensurePanel() -> KeyableSearchPanel {
        if let existing = panel {
            return existing
        }

        let created = KeyableSearchPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.hidesOnDeactivate = false
        created.isMovableByWindowBackground = true
        created.delegate = self

        let rootView = MenuBarSearchView(
            viewModel: viewModel,
            onTrigger: { [weak self] item in
                self?.triggerAndClose(item)
            },
            onClose: { [weak self] in
                self?.dismissPanel()
            }
        )
        let host = NSHostingView(rootView: rootView)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        created.contentView = host

        self.panel = created
        return created
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)

        let x = visible.midX - Self.panelWidth / 2
        let topOffset = visible.height * 0.18
        let idealY = visible.maxY - topOffset - Self.panelHeight
        let y = min(max(idealY, visible.minY + 24), visible.maxY - Self.panelHeight - 24)

        panel.setFrame(NSRect(x: x, y: y, width: Self.panelWidth, height: Self.panelHeight), display: true)
    }

    private func focusSearchField(in window: NSWindow) {
        DispatchQueue.main.async {
            guard window.isVisible else { return }
            window.makeKey()
            window.contentView?.layoutSubtreeIfNeeded()
            if let field = Self.firstEditableTextField(in: window.contentView) {
                window.makeFirstResponder(field)
            }
        }
    }

    private static func firstEditableTextField(in view: NSView?) -> NSTextField? {
        guard let view, !view.isHidden else { return nil }
        if let field = view as? NSTextField, field.isEditable, field.isEnabled {
            return field
        }
        for subview in view.subviews {
            if let found = firstEditableTextField(in: subview) {
                return found
            }
        }
        return nil
    }

    // MARK: - Keyboard & Outside Click Monitors

    private func installMonitors() {
        removeMonitors()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible,
                  event.window === panel || panel.isKeyWindow else {
                return event
            }
            if let textView = panel.firstResponder as? NSTextView, textView.hasMarkedText() {
                return event
            }
            return self.handleKeyDown(event) ? nil : event
        }

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                let point = NSEvent.mouseLocation
                if !panel.frame.contains(point) {
                    self.dismissPanel()
                }
            }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.window !== panel {
                self.dismissPanel()
            }
            return event
        }
    }

    private func removeMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let items = viewModel.filteredItems(from: MenuBarManagerService.shared.layout)
        let hasModifiers = !event.modifierFlags
            .intersection([.command, .option, .control, .shift])
            .isEmpty

        switch Int(event.keyCode) {
        case kVK_Escape:
            dismissPanel()
            return true
        case kVK_DownArrow:
            guard !hasModifiers else { return false }
            guard !items.isEmpty else { return true }
            viewModel.selectedIndex = (viewModel.selectedIndex + 1) % items.count
            return true
        case kVK_UpArrow:
            guard !hasModifiers else { return false }
            guard !items.isEmpty else { return true }
            viewModel.selectedIndex = (viewModel.selectedIndex - 1 + items.count) % items.count
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard !hasModifiers else { return false }
            guard !items.isEmpty else { return true }
            let index = min(max(viewModel.selectedIndex, 0), items.count - 1)
            triggerAndClose(items[index])
            return true
        default:
            return false
        }
    }

    private func triggerAndClose(_ item: MenuBarItemSnapshot) {
        dismissPanel()
        MenuBarManagerService.shared.triggerItem(item, rightClick: false)
    }

    private func dismissPanel() {
        MenuBarManagerService.shared.closeSearchPanel()
        if isVisible {
            hide()
        }
    }
}

// MARK: - Keyable Overlay Panel

private final class KeyableSearchPanel: OverlayPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - View Model

@MainActor
private final class MenuBarSearchViewModel: ObservableObject {
    @Published var query: String = ""
    @Published var selectedIndex: Int = 0
    @Published var focusToken = UUID()

    func resetForPresentation() {
        query = ""
        selectedIndex = 0
        focusToken = UUID()
    }

    func filteredItems(from layout: MenuBarLayoutState) -> [MenuBarItemSnapshot] {
        MenuBarManagerSupport.filterAndRank(items: layout.allItems, query: query)
    }
}

// MARK: - SwiftUI Search View

private struct MenuBarSearchView: View {
    @ObservedObject var viewModel: MenuBarSearchViewModel
    @ObservedObject private var service = MenuBarManagerService.shared
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool

    let onTrigger: (MenuBarItemSnapshot) -> Void
    let onClose: () -> Void

    private var s: MenuBarManagerStrings { FeatureStrings.menuBarManager(l10n.language) }

    private var results: [MenuBarItemSnapshot] {
        viewModel.filteredItems(from: service.layout)
    }

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            Divider().opacity(0.6)
            resultsList
            Divider().opacity(0.6)
            footerBar
        }
        .frame(width: 460, height: 420)
        .background(HUDBackdrop(cornerRadius: 16, contrast: .high))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10),
                    lineWidth: 0.8
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear {
            isSearchFocused = true
        }
        .onChange(of: viewModel.focusToken) { _, _ in
            isSearchFocused = true
        }
        .onChange(of: viewModel.query) { _, _ in
            viewModel.selectedIndex = 0
        }
        .onChange(of: results.count) { _, newCount in
            if newCount == 0 {
                viewModel.selectedIndex = 0
            } else if viewModel.selectedIndex >= newCount {
                viewModel.selectedIndex = newCount - 1
            }
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)

            TextField(s.searchPlaceholder, text: $viewModel.query)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .focused($isSearchFocused)

            if service.isRefreshing {
                ProgressView()
                    .controlSize(.small)
            }

            if !viewModel.query.isEmpty {
                Button {
                    viewModel.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    @ViewBuilder
    private var resultsList: some View {
        if results.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 26))
                    .foregroundStyle(.tertiary)
                Text(s.searchEmptyState)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                            MenuBarSearchResultRow(
                                item: item,
                                icon: service.icon(for: item),
                                sectionTitle: sectionTitle(for: item.section),
                                sectionTint: sectionTint(for: item.section),
                                isSelected: index == viewModel.selectedIndex,
                                onHover: { hovering in
                                    if hovering {
                                        viewModel.selectedIndex = index
                                    }
                                },
                                onSelect: { onTrigger(item) }
                            )
                            .id(item.id)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                }
                .onChange(of: viewModel.selectedIndex) { _, newIndex in
                    guard results.indices.contains(newIndex) else { return }
                    withAnimation(.easeOut(duration: 0.1)) {
                        proxy.scrollTo(results[newIndex].id, anchor: .center)
                    }
                }
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            Text(s.searchHint)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(String(format: s.itemCountFormat, results.count))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.primary.opacity(0.08)))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func sectionTitle(for section: MenuBarSectionID) -> String {
        switch section {
        case .visible: return s.sectionVisible
        case .hidden: return s.sectionHidden
        case .alwaysHidden: return s.sectionAlwaysHidden
        }
    }

    private func sectionTint(for section: MenuBarSectionID) -> Color {
        switch section {
        case .visible: return .green
        case .hidden: return .blue
        case .alwaysHidden: return .purple
        }
    }
}

private struct MenuBarSearchResultRow: View {
    let item: MenuBarItemSnapshot
    let icon: NSImage?
    let sectionTitle: String
    let sectionTint: Color
    let isSelected: Bool
    let onHover: (Bool) -> Void
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isSelected ? 0.14 : 0.06))
                    if let icon {
                        Image(nsImage: icon)
                            .renderingMode(icon.isTemplate ? .template : .original)
                            .interpolation(.high)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 20, height: 20)
                            .foregroundStyle(.primary)
                    } else {
                        Image(systemName: "app.dashed")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isSelected ? .white : .primary)
                        .lineLimit(1)
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(isSelected ? AnyShapeStyle(Color.white.opacity(0.82)) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text(sectionTitle)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white : sectionTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(isSelected ? Color.white.opacity(0.22) : sectionTint.opacity(0.14))
                    )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.accentColor : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
    }
}
