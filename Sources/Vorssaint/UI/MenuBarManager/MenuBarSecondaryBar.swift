// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import SwiftUI

/// Floating secondary bar shown beneath the menu bar for revealing hidden items (ideal for notched displays).
@MainActor
final class MenuBarSecondaryBarController {
    static let shared = MenuBarSecondaryBarController()

    private var panel: OverlayPanel?
    private var hostingView: NSHostingView<MenuBarSecondaryBarView>?
    private let viewModel = MenuBarSecondaryBarViewModel()
    private var lastAnchorMidX: CGFloat = 0
    private weak var lastScreen: NSScreen?

    private var monitors: [Any] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []
    private var layoutCancellable: AnyCancellable?

    private init() {}

    var isVisible: Bool { panel?.isVisible == true }
    var panelFrame: CGRect? { panel?.frame }

    func show(section: MenuBarSectionID, anchorMidX: CGFloat, on screen: NSScreen) {
        viewModel.section = section
        lastAnchorMidX = anchorMidX
        lastScreen = screen

        let panel = ensurePanel()
        reposition(panel: panel, anchorMidX: anchorMidX, on: screen)
        scheduleDeferredReposition()
        installDismissObservers()

        if panel.isVisible && panel.alphaValue > 0.9 {
            panel.orderFrontRegardless(); return
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        removeDismissObservers()
        guard let panel else { return }
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    private func ensurePanel() -> OverlayPanel {
        if let existing = panel { return existing }
        let created = OverlayPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 40),
                                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        created.level = .popUpMenu
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        created.isOpaque = false; created.backgroundColor = .clear; created.hasShadow = true
        created.hidesOnDeactivate = false; created.isMovableByWindowBackground = false; created.becomesKeyOnlyIfNeeded = true

        let host = NSHostingView(rootView: MenuBarSecondaryBarView(viewModel: viewModel))
        host.wantsLayer = true; host.layer?.backgroundColor = NSColor.clear.cgColor
        created.contentView = host
        self.panel = created; self.hostingView = host

        layoutCancellable = MenuBarManagerService.shared.$layout.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.scheduleDeferredReposition()
        }
        return created
    }

    private func scheduleDeferredReposition() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible,
                  let screen = self.lastScreen ?? NSScreen.main ?? NSScreen.screens.first else { return }
            self.reposition(panel: panel, anchorMidX: self.lastAnchorMidX, on: screen)
        }
    }

    private func reposition(panel: OverlayPanel, anchorMidX: CGFloat, on screen: NSScreen) {
        let maxW = max(180, screen.visibleFrame.width - 32)
        if viewModel.maxWidth != maxW { viewModel.maxWidth = maxW }
        hostingView?.layoutSubtreeIfNeeded()
        let fitted = hostingView?.fittingSize ?? NSSize(width: 220, height: 40)
        let size = CGSize(width: min(max(fitted.width, 120), maxW), height: max(fitted.height, 38))
        let topInset = max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top)
        let barHeight = topInset > 1 ? topInset : NSStatusBar.system.thickness
        let notchRect: CGRect? = {
            guard let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea,
                  r.minX > l.maxX, max(l.height, r.height) > 0 else { return nil }
            return CGRect(x: l.maxX, y: min(l.minY, r.minY), width: r.minX - l.maxX, height: max(l.height, r.height))
        }()
        panel.setFrame(MenuBarManagerSupport.secondaryBarFrame(
            contentSize: size, anchorMidX: anchorMidX, screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame, menuBarHeight: barHeight, notchRect: notchRect
        ), display: true)
    }

    private func installDismissObservers() {
        removeDismissObservers()
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] ev in
            guard let self, self.isVisible, ev.keyCode == 53 else { return ev }
            self.dismissFromEnvironment(); return nil
        }) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] ev in
            guard ev.keyCode == 53 else { return }
            Task { @MainActor [weak self] in if self?.isVisible == true { self?.dismissFromEnvironment() } }
        }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] ev in
            guard let self, let panel = self.panel, panel.isVisible, ev.window !== panel else { return ev }
            let mouse = NSEvent.mouseLocation
            if panel.frame.contains(mouse) { return ev }
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? self.lastScreen ?? NSScreen.main ?? NSScreen.screens.first {
                let topInset = max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top)
                if mouse.y >= screen.frame.maxY - (topInset > 1 ? topInset : NSStatusBar.system.thickness) { return ev }
            }
            self.dismissFromEnvironment()
            return ev
        }) { monitors.append(m) }

        workspaceObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor [weak self] in self?.dismissFromEnvironment() } })
        appObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor [weak self] in self?.dismissFromEnvironment() } })
    }

    private func removeDismissObservers() {
        monitors.forEach { NSEvent.removeMonitor($0) }; monitors.removeAll()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }; workspaceObservers.removeAll()
        appObservers.forEach { NotificationCenter.default.removeObserver($0) }; appObservers.removeAll()
    }

    private func dismissFromEnvironment() {
        MenuBarManagerService.shared.closeSecondaryBar()
        if isVisible { hide() }
    }
}

@MainActor
private final class MenuBarSecondaryBarViewModel: ObservableObject {
    @Published var section: MenuBarSectionID = .hidden
    @Published var maxWidth: CGFloat = 900
}

private struct MenuBarSecondaryBarView: View {
    @ObservedObject var viewModel: MenuBarSecondaryBarViewModel
    @ObservedObject private var service = MenuBarManagerService.shared
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.colorScheme) private var colorScheme

    private var s: MenuBarManagerStrings { FeatureStrings.menuBarManager(l10n.language) }
    private var items: [MenuBarItemSnapshot] { service.layout.items(in: viewModel.section) }
    private var itemsScrollWidth: CGFloat {
        items.isEmpty ? 0 : min(CGFloat(items.count) * 33 - 3, max(100, viewModel.maxWidth - 88))
    }

    var body: some View {
        HStack(spacing: 6) {
            if items.isEmpty {
                Text(s.secondaryBarEmpty).font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).frame(height: 28)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(items) { item in
                            SecondaryBarTile(
                                size: CGSize(width: 30, height: 28),
                                tooltip: item.subtitle.flatMap { $0.isEmpty ? nil : "\(item.displayName) - \($0)" } ?? item.displayName,
                                onLeftClick: { service.triggerItem(item, rightClick: false) },
                                onRightClick: { service.triggerItem(item, rightClick: true) }
                            ) { _ in
                                if let icon = service.icon(for: item) {
                                    Image(nsImage: icon).renderingMode(icon.isTemplate ? .template : .original)
                                        .interpolation(.high).resizable().scaledToFit().frame(width: 20, height: 20)
                                        .foregroundStyle(.primary)
                                } else {
                                    Image(systemName: "app.dashed").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }.padding(.vertical, 1)
                }.frame(width: itemsScrollWidth, height: 30)
            }

            Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 18)

            HStack(spacing: 2) {
                SecondaryBarTile(size: CGSize(width: 26, height: 26), tooltip: s.openSearchButton,
                                 onLeftClick: { service.closeSecondaryBar(); service.openSearchPanel() }, onRightClick: nil) { hovered in
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(hovered ? .primary : .secondary)
                }
                SecondaryBarTile(size: CGSize(width: 26, height: 26), tooltip: s.openLayoutEditorButton,
                                 onLeftClick: { service.closeSecondaryBar(); service.openLayoutOrganizer() }, onRightClick: nil) { hovered in
                    Image(systemName: "slider.horizontal.3").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(hovered ? .primary : .secondary)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(HUDBackdrop(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09), lineWidth: 0.75))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .fixedSize(horizontal: true, vertical: true)
    }
}

private struct SecondaryBarTile<Content: View>: View {
    let size: CGSize
    let tooltip: String
    let onLeftClick: () -> Void
    let onRightClick: (() -> Void)?
    @ViewBuilder let content: (Bool) -> Content
    @State private var isHovered = false
    @State private var isPressed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isPressed ? Color.primary.opacity(0.18) : (isHovered ? Color.primary.opacity(0.11) : .clear))
            content(isHovered)
        }
        .frame(width: size.width, height: size.height)
        .overlay(SecondaryBarClickCatcher(tooltip: tooltip, onLeftClick: onLeftClick, onRightClick: onRightClick,
                                          onHoverChanged: { isHovered = $0 }, onPressChanged: { isPressed = $0 }))
        .help(tooltip)
        .accessibilityElement(children: .ignore).accessibilityLabel(tooltip).accessibilityAddTraits(.isButton)
    }
}

private struct SecondaryBarClickCatcher: NSViewRepresentable {
    let tooltip: String
    let onLeftClick: () -> Void
    let onRightClick: (() -> Void)?
    let onHoverChanged: (Bool) -> Void
    let onPressChanged: (Bool) -> Void

    func makeNSView(context: Context) -> ClickCatcherNSView { let v = ClickCatcherNSView(); updateNSView(v, context: context); return v }
    func updateNSView(_ v: ClickCatcherNSView, context: Context) {
        v.toolTip = tooltip; v.onLeftClick = onLeftClick; v.onRightClick = onRightClick
        v.onHoverChanged = onHoverChanged; v.onPressChanged = onPressChanged
    }
}

private final class ClickCatcherNSView: NSView {
    var onLeftClick: (() -> Void)?, onRightClick: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?, onPressChanged: ((Bool) -> Void)?
    private var trackingArea: NSTrackingArea?, isLeftPressed = false, isRightPressed = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); trackingArea = area
    }
    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false); onPressChanged?(false) }
    override func mouseDown(with event: NSEvent) { isLeftPressed = true; onPressChanged?(true) }
    override func mouseDragged(with event: NSEvent) {
        guard isLeftPressed else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        onHoverChanged?(inside); onPressChanged?(inside)
    }
    override func mouseUp(with event: NSEvent) {
        guard isLeftPressed else { return }
        isLeftPressed = false; onPressChanged?(false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onLeftClick?() }
    }
    override func rightMouseDown(with event: NSEvent) {
        if onRightClick != nil { isRightPressed = true; onPressChanged?(true) } else { super.rightMouseDown(with: event) }
    }
    override func rightMouseDragged(with event: NSEvent) {
        guard isRightPressed else { super.rightMouseDragged(with: event); return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        onHoverChanged?(inside); onPressChanged?(inside)
    }
    override func rightMouseUp(with event: NSEvent) {
        guard isRightPressed else { super.rightMouseUp(with: event); return }
        isRightPressed = false; onPressChanged?(false)
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onRightClick?() }
    }
}
