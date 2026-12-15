// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import SwiftUI

/// Manages the floating secondary bar ("Thaw bar") shown directly beneath the
/// menu bar for revealing hidden or always-hidden status items — especially on
/// displays with a camera notch where inline expansion runs out of space.
@MainActor
final class MenuBarSecondaryBarController {
    static let shared = MenuBarSecondaryBarController()

    private var panel: OverlayPanel?
    private var hostingView: NSHostingView<MenuBarSecondaryBarView>?
    private let viewModel = MenuBarSecondaryBarViewModel()

    private var lastAnchorMidX: CGFloat = 0
    private weak var lastScreen: NSScreen?

    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localClickMonitor: Any?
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

        let alreadyVisible = panel.isVisible && panel.alphaValue > 0.9
        if alreadyVisible {
            panel.orderFrontRegardless()
            return
        }

        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.14
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        removeDismissObservers()
        guard let panel else { return }
        panel.orderOut(nil)
        panel.alphaValue = 1
    }

    // MARK: - Panel Setup & Geometry

    private func ensurePanel() -> OverlayPanel {
        if let existing = panel {
            return existing
        }

        let created = OverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 40),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        created.level = .popUpMenu
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.hidesOnDeactivate = false
        created.isMovableByWindowBackground = false
        created.becomesKeyOnlyIfNeeded = true

        let rootView = MenuBarSecondaryBarView(viewModel: viewModel)
        let host = NSHostingView(rootView: rootView)
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor.clear.cgColor
        created.contentView = host

        self.panel = created
        self.hostingView = host

        layoutCancellable = MenuBarManagerService.shared.$layout
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleDeferredReposition()
            }

        return created
    }

    private func scheduleDeferredReposition() {
        DispatchQueue.main.async { [weak self] in
            self?.refreshGeometryIfVisible()
        }
    }

    private func refreshGeometryIfVisible() {
        guard let panel, panel.isVisible,
              let screen = lastScreen ?? NSScreen.main ?? NSScreen.screens.first else {
            return
        }
        reposition(panel: panel, anchorMidX: lastAnchorMidX, on: screen)
    }

    private func reposition(panel: OverlayPanel, anchorMidX: CGFloat, on screen: NSScreen) {
        let maxWidth = max(180, screen.visibleFrame.width - 32)
        if viewModel.maxWidth != maxWidth {
            viewModel.maxWidth = maxWidth
        }
        hostingView?.layoutSubtreeIfNeeded()

        let fitted = hostingView?.fittingSize ?? NSSize(width: 220, height: 40)
        let contentSize = CGSize(
            width: min(max(fitted.width, 120), maxWidth),
            height: max(fitted.height, 38)
        )

        let topInset = max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top)
        let menuBarHeight = topInset > 1 ? topInset : NSStatusBar.system.thickness
        let frame = MenuBarManagerSupport.secondaryBarFrame(
            contentSize: contentSize,
            anchorMidX: anchorMidX,
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame,
            menuBarHeight: menuBarHeight,
            notchRect: Self.notchRect(on: screen)
        )
        panel.setFrame(frame, display: true)
    }

    private static func notchRect(on screen: NSScreen) -> CGRect? {
        guard let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea,
              right.minX > left.maxX else {
            return nil
        }
        let height = max(left.height, right.height)
        guard height > 0 else { return nil }
        return CGRect(
            x: left.maxX,
            y: min(left.minY, right.minY),
            width: right.minX - left.maxX,
            height: height
        )
    }

    // MARK: - Dismiss Observers

    private func installDismissObservers() {
        removeDismissObservers()

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.keyCode == 53 else { return event }
            self.dismissFromEnvironment()
            return nil
        }

        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else { return }
                self.dismissFromEnvironment()
            }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            guard event.window !== panel else { return event }

            let mouse = NSEvent.mouseLocation
            if panel.frame.contains(mouse) {
                return event
            }
            let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
                ?? self.lastScreen
                ?? NSScreen.main
                ?? NSScreen.screens.first
            if let screen {
                let topInset = max(screen.frame.maxY - screen.visibleFrame.maxY, screen.safeAreaInsets.top)
                let menuBarHeight = topInset > 1 ? topInset : NSStatusBar.system.thickness
                if mouse.y >= screen.frame.maxY - menuBarHeight {
                    return event
                }
            }
            self.dismissFromEnvironment()
            return event
        }

        let spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismissFromEnvironment()
            }
        }
        workspaceObservers.append(spaceObserver)

        let screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismissFromEnvironment()
            }
        }
        appObservers.append(screenObserver)
    }

    private func removeDismissObservers() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
            self.localClickMonitor = nil
        }
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        for observer in appObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        appObservers.removeAll()
    }

    private func dismissFromEnvironment() {
        MenuBarManagerService.shared.closeSecondaryBar()
        if isVisible {
            hide()
        }
    }
}

// MARK: - View Model

@MainActor
private final class MenuBarSecondaryBarViewModel: ObservableObject {
    @Published var section: MenuBarSectionID = .hidden
    @Published var maxWidth: CGFloat = 900
}

// MARK: - SwiftUI Content

private struct MenuBarSecondaryBarView: View {
    @ObservedObject var viewModel: MenuBarSecondaryBarViewModel
    @ObservedObject private var service = MenuBarManagerService.shared
    @ObservedObject private var l10n = L10n.shared
    @Environment(\.colorScheme) private var colorScheme

    private var s: MenuBarManagerStrings { FeatureStrings.menuBarManager(l10n.language) }

    private var items: [MenuBarItemSnapshot] {
        service.layout.items(in: viewModel.section)
    }

    private var maxItemsScrollWidth: CGFloat {
        max(100, viewModel.maxWidth - 88)
    }

    private var itemsScrollWidth: CGFloat {
        guard !items.isEmpty else { return 0 }
        return min(CGFloat(items.count) * 33 - 3, maxItemsScrollWidth)
    }

    var body: some View {
        HStack(spacing: 6) {
            if items.isEmpty {
                Text(s.secondaryBarEmpty)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(items) { item in
                            SecondaryBarItemTile(
                                item: item,
                                icon: service.icon(for: item),
                                onLeftClick: { service.triggerItem(item, rightClick: false) },
                                onRightClick: { service.triggerItem(item, rightClick: true) }
                            )
                        }
                    }
                    .padding(.vertical, 1)
                }
                .frame(width: itemsScrollWidth, height: 30)
            }

            Rectangle()
                .fill(Color.primary.opacity(0.14))
                .frame(width: 1, height: 18)

            HStack(spacing: 2) {
                SecondaryBarToolButton(
                    symbol: "magnifyingglass",
                    tooltip: s.openSearchButton,
                    action: {
                        service.closeSecondaryBar()
                        service.openSearchPanel()
                    }
                )
                SecondaryBarToolButton(
                    symbol: "slider.horizontal.3",
                    tooltip: s.openLayoutEditorButton,
                    action: {
                        service.closeSecondaryBar()
                        service.openLayoutOrganizer()
                    }
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(HUDBackdrop(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.09),
                    lineWidth: 0.75
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .fixedSize(horizontal: true, vertical: true)
    }
}

private struct SecondaryBarItemTile: View {
    let item: MenuBarItemSnapshot
    let icon: NSImage?
    let onLeftClick: () -> Void
    let onRightClick: () -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    private var tooltip: String {
        if let subtitle = item.subtitle, !subtitle.isEmpty {
            return "\(item.displayName) — \(subtitle)"
        }
        return item.displayName
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(backgroundColor)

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
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 30, height: 28)
        .overlay(
            SecondaryBarClickCatcher(
                tooltip: tooltip,
                onLeftClick: onLeftClick,
                onRightClick: onRightClick,
                onHoverChanged: { isHovered = $0 },
                onPressChanged: { isPressed = $0 }
            )
        )
        .help(tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tooltip)
        .accessibilityAddTraits(.isButton)
    }

    private var backgroundColor: Color {
        if isPressed {
            return Color.primary.opacity(0.18)
        }
        if isHovered {
            return Color.primary.opacity(0.11)
        }
        return .clear
    }
}

private struct SecondaryBarToolButton: View {
    let symbol: String
    let tooltip: String
    let action: () -> Void

    @State private var isHovered = false
    @State private var isPressed = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isPressed ? Color.primary.opacity(0.18) : (isHovered ? Color.primary.opacity(0.11) : .clear))
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? .primary : .secondary)
        }
        .frame(width: 26, height: 26)
        .overlay(
            SecondaryBarClickCatcher(
                tooltip: tooltip,
                onLeftClick: action,
                onRightClick: nil,
                onHoverChanged: { isHovered = $0 },
                onPressChanged: { isPressed = $0 }
            )
        )
        .help(tooltip)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tooltip)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - First-Click Left & Right Mouse Handler

/// Native AppKit click catcher for non-activating panels: accepts first mouse
/// so both left-click and right-click fire immediately without activating the
/// app or requiring a focus click.
private struct SecondaryBarClickCatcher: NSViewRepresentable {
    let tooltip: String
    let onLeftClick: () -> Void
    let onRightClick: (() -> Void)?
    let onHoverChanged: (Bool) -> Void
    let onPressChanged: (Bool) -> Void

    func makeNSView(context: Context) -> ClickCatcherNSView {
        let view = ClickCatcherNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: ClickCatcherNSView, context: Context) {
        apply(to: nsView)
    }

    private func apply(to view: ClickCatcherNSView) {
        view.toolTip = tooltip
        view.onLeftClick = onLeftClick
        view.onRightClick = onRightClick
        view.onHoverChanged = onHoverChanged
        view.onPressChanged = onPressChanged
    }
}

private final class ClickCatcherNSView: NSView {
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    var onHoverChanged: ((Bool) -> Void)?
    var onPressChanged: ((Bool) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var isLeftPressed = false
    private var isRightPressed = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
        onPressChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        isLeftPressed = true
        onPressChanged?(true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isLeftPressed else { return }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        onHoverChanged?(inside)
        onPressChanged?(inside)
    }

    override func mouseUp(with event: NSEvent) {
        guard isLeftPressed else { return }
        isLeftPressed = false
        onPressChanged?(false)
        let location = convert(event.locationInWindow, from: nil)
        if bounds.contains(location) {
            onLeftClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        if onRightClick != nil {
            isRightPressed = true
            onPressChanged?(true)
        } else {
            super.rightMouseDown(with: event)
        }
    }

    override func rightMouseDragged(with event: NSEvent) {
        guard isRightPressed else {
            super.rightMouseDragged(with: event)
            return
        }
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        onHoverChanged?(inside)
        onPressChanged?(inside)
    }

    override func rightMouseUp(with event: NSEvent) {
        guard isRightPressed else {
            super.rightMouseUp(with: event)
            return
        }
        isRightPressed = false
        onPressChanged?(false)
        let location = convert(event.locationInWindow, from: nil)
        if bounds.contains(location) {
            onRightClick?()
        }
    }
}
