// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Spotlight-style quick search panel for finding and triggering any menu bar item.
@MainActor
final class MenuBarSearchPanelController: NSObject, NSWindowDelegate {
    static let shared = MenuBarSearchPanelController()

    private var panel: KeyableSearchPanel?
    private let viewModel = MenuBarSearchViewModel()
    private var monitors: [Any] = []
    private static let panelSize = CGSize(width: 460, height: 420)

    private override init() { super.init() }
    var isVisible: Bool { panel?.isVisible == true }
    func toggle() { isVisible ? hide() : show() }

    func show() {
        viewModel.resetForPresentation()
        MenuBarManagerService.shared.refreshItems(captureIcons: true)

        let panel = ensurePanel()
        position(panel)
        installMonitors()

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.makeKey()
        DispatchQueue.main.async {
            guard panel.isVisible else { return }
            panel.makeKey()
            panel.contentView?.layoutSubtreeIfNeeded()
            if let field = Self.firstEditableTextField(in: panel.contentView) { panel.makeFirstResponder(field) }
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        monitors.forEach { NSEvent.removeMonitor($0) }; monitors.removeAll()
        guard let panel else { return }
        panel.orderOut(nil); panel.alphaValue = 1
    }

    func windowDidResignKey(_ notification: Notification) { if isVisible { dismissPanel() } }

    private func ensurePanel() -> KeyableSearchPanel {
        if let existing = panel { return existing }
        let created = KeyableSearchPanel(contentRect: NSRect(origin: .zero, size: Self.panelSize),
                                         styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        created.isOpaque = false; created.backgroundColor = .clear; created.hasShadow = true
        created.hidesOnDeactivate = false; created.isMovableByWindowBackground = true; created.delegate = self

        let host = NSHostingView(rootView: MenuBarSearchView(viewModel: viewModel) { [weak self] in self?.triggerAndClose($0) })
        host.wantsLayer = true; host.layer?.backgroundColor = NSColor.clear.cgColor
        created.contentView = host
        self.panel = created
        return created
    }

    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let x = vis.midX - Self.panelSize.width / 2
        let y = min(max(vis.maxY - vis.height * 0.18 - Self.panelSize.height, vis.minY + 24), vis.maxY - Self.panelSize.height - 24)
        panel.setFrame(NSRect(x: x, y: y, width: Self.panelSize.width, height: Self.panelSize.height), display: true)
    }

    private static func firstEditableTextField(in view: NSView?) -> NSTextField? {
        guard let view, !view.isHidden else { return nil }
        if let f = view as? NSTextField, f.isEditable, f.isEnabled { return f }
        for sub in view.subviews { if let found = firstEditableTextField(in: sub) { return found } }
        return nil
    }

    private func installMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }; monitors.removeAll()
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] ev in
            guard let self, let panel = self.panel, panel.isVisible, ev.window === panel || panel.isKeyWindow else { return ev }
            if let tv = panel.firstResponder as? NSTextView, tv.hasMarkedText() { return ev }
            return self.handleKeyDown(ev) ? nil : ev
        }) { monitors.append(m) }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let m = NSEvent.addGlobalMonitorForEvents(matching: clicks, handler: { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible, !panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.dismissPanel()
            }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: clicks, handler: { [weak self] ev in
            guard let self, let panel = self.panel, panel.isVisible else { return ev }
            if ev.window !== panel { self.dismissPanel() }
            return ev
        }) { monitors.append(m) }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let items = viewModel.filteredItems(from: MenuBarManagerService.shared.layout)
        let hasMods = !event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        switch Int(event.keyCode) {
        case kVK_Escape: dismissPanel(); return true
        case kVK_DownArrow:
            guard !hasMods else { return false }
            if !items.isEmpty { viewModel.selectedIndex = (viewModel.selectedIndex + 1) % items.count }
            return true
        case kVK_UpArrow:
            guard !hasMods else { return false }
            if !items.isEmpty { viewModel.selectedIndex = (viewModel.selectedIndex - 1 + items.count) % items.count }
            return true
        case kVK_Return, kVK_ANSI_KeypadEnter:
            guard !hasMods else { return false }
            if !items.isEmpty { triggerAndClose(items[min(max(viewModel.selectedIndex, 0), items.count - 1)]) }
            return true
        default: return false
        }
    }

    private func triggerAndClose(_ item: MenuBarItemSnapshot) {
        dismissPanel()
        MenuBarManagerService.shared.triggerItem(item, rightClick: false)
    }

    private func dismissPanel() {
        MenuBarManagerService.shared.closeSearchPanel()
        if isVisible { hide() }
    }
}

private final class KeyableSearchPanel: OverlayPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class MenuBarSearchViewModel: ObservableObject {
    @Published var query = ""
    @Published var selectedIndex = 0
    @Published var focusToken = UUID()

    func resetForPresentation() { query = ""; selectedIndex = 0; focusToken = UUID() }
    func filteredItems(from layout: MenuBarLayoutState) -> [MenuBarItemSnapshot] {
        MenuBarManagerSupport.filterAndRank(items: layout.allItems, query: query)
    }
}

private struct MenuBarSearchView: View {
    @ObservedObject var viewModel: MenuBarSearchViewModel
    @ObservedObject private var service = MenuBarManagerService.shared
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isSearchFocused: Bool
    let onTrigger: (MenuBarItemSnapshot) -> Void

    private var s: MenuBarManagerStrings { FeatureStrings.menuBarManager(l10n.language) }
    private var results: [MenuBarItemSnapshot] { viewModel.filteredItems(from: service.layout) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
                TextField(s.searchPlaceholder, text: $viewModel.query)
                    .textFieldStyle(.plain).font(.system(size: 15)).focused($isSearchFocused)
                if service.isRefreshing { ProgressView().controlSize(.small) }
                if !viewModel.query.isEmpty {
                    Button { viewModel.query = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 16).padding(.vertical, 13)

            Divider().opacity(0.6)
            resultsList
            Divider().opacity(0.6)

            HStack(spacing: 10) {
                Text(s.searchHint).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(String(format: s.itemCountFormat, results.count))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }.padding(.horizontal, 14).padding(.vertical, 9)
        }
        .frame(width: 460, height: 420)
        .background(HUDBackdrop(cornerRadius: 16, contrast: .high))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.10), lineWidth: 0.8))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear { isSearchFocused = true }
        .onChange(of: viewModel.focusToken) { _, _ in isSearchFocused = true }
        .onChange(of: viewModel.query) { _, _ in viewModel.selectedIndex = 0 }
        .onChange(of: results.count) { _, n in
            if n == 0 { viewModel.selectedIndex = 0 } else if viewModel.selectedIndex >= n { viewModel.selectedIndex = n - 1 }
        }
    }

    @ViewBuilder
    private var resultsList: some View {
        if results.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "menubar.rectangle").font(.system(size: 26)).foregroundStyle(.tertiary)
                Text(s.searchEmptyState).font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, maxHeight: .infinity).padding(24)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                            row(item: item, isSelected: index == viewModel.selectedIndex)
                                .id(item.id)
                                .onHover { if $0 { viewModel.selectedIndex = index } }
                        }
                    }.padding(.horizontal, 10).padding(.vertical, 8)
                }
                .onChange(of: viewModel.selectedIndex) { _, idx in
                    guard results.indices.contains(idx) else { return }
                    withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(results[idx].id, anchor: .center) }
                }
            }
        }
    }

    private func row(item: MenuBarItemSnapshot, isSelected: Bool) -> some View {
        let tint: Color = item.section == .visible ? .green : (item.section == .hidden ? .blue : .purple)
        let secTitle = item.section == .visible ? s.sectionVisible : (item.section == .hidden ? s.sectionHidden : s.sectionAlwaysHidden)
        return Button { onTrigger(item) } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(isSelected ? 0.14 : 0.06))
                    if let icon = service.icon(for: item) {
                        Image(nsImage: icon).renderingMode(icon.isTemplate ? .template : .original)
                            .interpolation(.high).resizable().scaledToFit().frame(width: 20, height: 20).foregroundStyle(.primary)
                    } else {
                        Image(systemName: "app.dashed").font(.system(size: 13)).foregroundStyle(.secondary)
                    }
                }.frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 1) {
                    Text(item.displayName).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isSelected ? .white : .primary).lineLimit(1)
                    if let sub = item.subtitle, !sub.isEmpty {
                        Text(sub).font(.caption)
                            .foregroundStyle(isSelected ? AnyShapeStyle(Color.white.opacity(0.82)) : AnyShapeStyle(.secondary))
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(secTitle).font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.white : tint)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Capsule().fill(isSelected ? Color.white.opacity(0.22) : tint.opacity(0.14)))
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(isSelected ? Color.accentColor : .clear))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }.buttonStyle(.plain)
    }
}
