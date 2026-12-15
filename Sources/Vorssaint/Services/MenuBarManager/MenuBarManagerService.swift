// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation

/// Lightweight menu bar hide/unhide coordinator powered by native chevron and divider status items.
@MainActor
final class MenuBarManagerService: ObservableObject {
    nonisolated static let shared: MenuBarManagerService = onMainSync { MenuBarManagerService() }

    @Published private(set) var isActive = false
    @Published private(set) var isHiddenSectionExpanded = false
    @Published private(set) var isAlwaysHiddenSectionExpanded = false
    @Published private(set) var controlOrderValid = true
    @Published private(set) var conflictingManagerName: String?
    @Published private(set) var currentItemSpacing: Int?
    @Published private(set) var allowanceState: MenuBarAllowanceSupport.Allowance = .unknown

    private var toggleItem: NSStatusItem?
    private var hiddenSeparatorItem: NSStatusItem?
    private var alwaysHiddenSeparatorItem: NSStatusItem?
    @Published private(set) var visibilityUnavailable = false
    private let visibility = MenuBarAgentVisibility()
    private var layoutTask: Task<Void, Never>?
    private var sections: MenuBarSections?
    private var appliedExpansion: Expansion?
    private var clockWidth: CGFloat?
    private var isOverClock = false
    private var permissionCancellable: AnyCancellable?
    private var statusController: StatusItemController? { (NSApp.delegate as? AppDelegate)?.statusController }

    private enum Expansion { case collapsed, regular, all }
    private var expansion: Expansion {
        guard isHiddenSectionExpanded else { return .collapsed }
        return alwaysHiddenEnabled && !isAlwaysHiddenSectionExpanded ? .regular : .all
    }

    private let toggleHiddenHotkey = QuickToolHotkey(id: 84)
    private let toggleAlwaysHiddenHotkey = QuickToolHotkey(id: 85)

    private var defaultsObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?
    private var languageCancellable: AnyCancellable?
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?

    private var hoverDwellTimer: Timer?
    private var smartLeaveRehideTimer: Timer?
    private var timedRehideTimer: Timer?
    private var lastScrollTriggerUptime: TimeInterval = 0
    private var cachedLeftMenuMaxX: CGFloat = 380
    private var cachedLeftMenuScreenMinX: CGFloat?
    private var lastLeftMenuMeasureUptime: TimeInterval = 0
    private var isMeasuringLeftMenu = false
    private var isWritingInternalDefaults = false
    private var syncScheduled = false

    private var defaults: UserDefaults { .standard }
    private var featureEnabledInPreferences: Bool { AppFeature.menuBarManager.isAvailable && defaults.bool(forKey: DefaultsKey.menuBarManagerEnabled) }
    private var alwaysHiddenEnabled: Bool { defaults.bool(forKey: DefaultsKey.menuBarAlwaysHiddenEnabled) }
    private var toggleIconStyle: MenuBarToggleIconStyle { MenuBarToggleIconStyle(rawValue: defaults.string(forKey: DefaultsKey.menuBarToggleIconStyle) ?? "") ?? .chevron }
    private var showOnHoverEnabled: Bool { defaults.bool(forKey: DefaultsKey.menuBarShowOnHover) }
    private var hoverDelaySeconds: Double { MenuBarManagerSupport.clampHoverDelay(defaults.object(forKey: DefaultsKey.menuBarHoverDelay) as? Double ?? MenuBarManagerSupport.defaultHoverDelay) }
    private var showOnScrollEnabled: Bool { defaults.bool(forKey: DefaultsKey.menuBarShowOnScroll) }
    private var rehideStrategy: MenuBarRehideStrategy { MenuBarRehideStrategy(rawValue: defaults.string(forKey: DefaultsKey.menuBarRehideStrategy) ?? "") ?? .smart }
    private var rehideDelaySeconds: Double { MenuBarManagerSupport.clampRehideDelay(defaults.object(forKey: DefaultsKey.menuBarRehideDelay) as? Double ?? MenuBarManagerSupport.defaultRehideDelay) }
    private var isAnySectionExpanded: Bool { isHiddenSectionExpanded || isAlwaysHiddenSectionExpanded }

    private nonisolated static func onMainSync<T: Sendable>(_ body: @MainActor () -> T) -> T {
        Thread.isMainThread ? MainActor.assumeIsolated(body) : DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }

    private nonisolated func onMainAsync(_ body: @MainActor @escaping (MenuBarManagerService) -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body(self) }
        } else {
            Task { @MainActor in body(self) }
        }
    }

    private init() {
        refreshEnvironmentStatus()
        toggleHiddenHotkey.onPress = { [weak self] in Task { @MainActor [weak self] in self?.toggleHiddenSection() } }
        toggleAlwaysHiddenHotkey.onPress = { [weak self] in Task { @MainActor [weak self] in self?.toggleAlwaysHiddenSection() } }
    }

    func refreshEnvironmentStatus() {
        allowanceState = MenuBarAllowanceSupport.currentAllowance()
        conflictingManagerName = MenuBarManagerSupport.detectConflictingManager(
            runningBundleIDs: NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        )
        currentItemSpacing = Self.readSystemItemSpacing()
    }

    // MARK: - Lifecycle & Synchronization

    nonisolated func syncWithPreferences() { onMainAsync { $0.syncWithPreferencesOnMain() } }
    nonisolated func tearDown() { Self.onMainSync { self.tearDownOnMain() } }
    nonisolated func isHidingStatusItems() -> Bool { Self.onMainSync { self.isHidingStatusItemsOnMain() } }
    nonisolated func temporarilyRevealForAppRecovery() { onMainAsync { $0.temporarilyRevealForAppRecoveryOnMain() } }

    private func syncWithPreferencesOnMain() {
        guard !isWritingInternalDefaults else { return }
        let shouldBeActive = featureEnabledInPreferences
        refreshEnvironmentStatus()
        syncHotkeys(active: shouldBeActive)

        guard shouldBeActive else {
            let hasResources = isActive || toggleItem != nil || hiddenSeparatorItem != nil || alwaysHiddenSeparatorItem != nil
                || defaultsObserver != nil || !workspaceObservers.isEmpty
                || screenObserver != nil || languageCancellable != nil
            if hasResources { tearDownOnMain() } else { isActive = false }
            return
        }

        let wasActive = isActive
        if !wasActive {
            isWritingInternalDefaults = true
            MenuBarManagerSupport.preparePositions(in: defaults)
            isWritingInternalDefaults = false
        }
        isActive = true
        ensureNotificationObservers()
        ensureControlStatusItems()
        applyControlState()
        if #unavailable(macOS 27), !wasActive {
            // Validate the legacy window order again after AppKit places it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.isActive else { return }
                self.applySeparatorLengths()
                self.applySeparatorAppearances()
            }
        }
    }

    private func tearDownOnMain() {
        cancelAllTimers()
        cachedLeftMenuScreenMinX = nil; lastLeftMenuMeasureUptime = 0
        removeGlobalEventMonitor()
        removeNotificationObservers()
        toggleHiddenHotkey.unregister()
        toggleAlwaysHiddenHotkey.unregister()
        removeControlStatusItems()
        isActive = false
        isHiddenSectionExpanded = false
        isAlwaysHiddenSectionExpanded = false
        controlOrderValid = true
    }

    private func isHidingStatusItemsOnMain() -> Bool {
        guard isActive else { return false }
        if #available(macOS 27, *) {
            return visibility.isFiltering || !concealedOwners.isEmpty
        }
        return (hiddenSeparatorItem != nil && !isHiddenSectionExpanded)
            || (alwaysHiddenEnabled && alwaysHiddenSeparatorItem != nil && !isAlwaysHiddenSectionExpanded)
    }

    private func temporarilyRevealForAppRecoveryOnMain() {
        guard isActive else { return }
        isHiddenSectionExpanded = true
        if alwaysHiddenEnabled { isAlwaysHiddenSectionExpanded = true }
        applyControlState()
    }

    private func applyControlState() {
        if #available(macOS 27, *) {
            updateAgentSections()
        } else {
            applySeparatorLengths()
        }
        applySeparatorAppearances()
        updateToggleAppearance()
        updateGlobalEventMonitor()
        syncAutoRehideTimers()
    }

    // MARK: - Section Toggle

    func toggleHiddenSection() {
        guard isActive else { return }
        cancelHoverDwellTimer()
        if isHiddenSectionExpanded {
            hideAllSections()
        } else {
            isHiddenSectionExpanded = true
            applyControlState()
        }
    }

    func toggleAlwaysHiddenSection() {
        guard isActive, alwaysHiddenEnabled else { return }
        cancelHoverDwellTimer()
        if isAlwaysHiddenSectionExpanded {
            isAlwaysHiddenSectionExpanded = false
            applyControlState()
        } else {
            isHiddenSectionExpanded = true
            isAlwaysHiddenSectionExpanded = true
            applyControlState()
        }
    }

    func hideAllSections() {
        cancelAutoRehideTimers()
        if isHiddenSectionExpanded || isAlwaysHiddenSectionExpanded {
            isHiddenSectionExpanded = false
            isAlwaysHiddenSectionExpanded = false
            applyControlState()
        }
    }

    // MARK: - Control Reset & System Spacing

    func resetControlPositions() {
        let wasActive = isActive
        cancelAllTimers()
        // The context menu can retain the original button through the end
        // of tracking. Don't let its eventual removal erase the new position.
        for item in [toggleItem, hiddenSeparatorItem, alwaysHiddenSeparatorItem] {
            item?.autosaveName = nil
        }
        removeControlStatusItems()
        isHiddenSectionExpanded = false
        isAlwaysHiddenSectionExpanded = false
        isWritingInternalDefaults = true
        MenuBarManagerSupport.preparePositions(in: defaults, reset: true)
        isWritingInternalDefaults = false
        guard wasActive else { return }
        ensureControlStatusItems()
        applyControlState()
    }

    private func writeSystemSpacing(spacing: NSNumber?, padding: NSNumber?) {
        CFPreferencesSetValue("NSStatusItemSpacing" as CFString, spacing, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        CFPreferencesSetValue("NSStatusItemSelectionPadding" as CFString, padding, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }

    func setItemSpacing(_ spacing: Int) {
        let clamped = MenuBarManagerSupport.clampItemSpacing(spacing)
        writeSystemSpacing(spacing: clamped as NSNumber, padding: max(2, clamped / 2) as NSNumber)
        currentItemSpacing = clamped
    }

    func resetItemSpacing() {
        writeSystemSpacing(spacing: nil, padding: nil)
        currentItemSpacing = nil
    }

    private static func readSystemItemSpacing() -> Int? {
        guard let raw = CFPreferencesCopyValue("NSStatusItemSpacing" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) else { return nil }
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s) }
        return nil
    }

    // MARK: - Control Status Items

    private func makeStatusItem(role: MenuBarControlRole, length: CGFloat, action: Selector, mask: NSEvent.EventTypeMask) -> NSStatusItem {
        if defaults.object(forKey: role.preferredPositionKey) == nil {
            isWritingInternalDefaults = true
            defaults.set(role.defaultPreferredPosition, forKey: role.preferredPositionKey)
            isWritingInternalDefaults = false
        }
        let item = NSStatusBar.system.statusItem(withLength: length)
        item.autosaveName = role.autosaveName
        item.behavior = []
        item.isVisible = true
        if let b = item.button {
            b.target = self; b.action = action; b.sendAction(on: mask)
            b.setAccessibilityIdentifier(role.autosaveName)
        }
        return item
    }

    private func ensureControlStatusItems() {
        if toggleItem == nil {
            toggleItem = makeStatusItem(role: .toggle, length: MenuBarManagerSupport.toggleItemLength,
                                        action: #selector(handleToggleClick(_:)), mask: [.leftMouseUp, .rightMouseUp])
        }
        // On 27 the divider is part of the toggle button. A native drag
        // cannot put another icon between the two halves of that boundary.
        if #unavailable(macOS 27), hiddenSeparatorItem == nil {
            hiddenSeparatorItem = makeStatusItem(role: .hiddenSeparator, length: MenuBarManagerSupport.expandedSeparatorLength,
                                                 action: #selector(handleHiddenSeparatorClick(_:)), mask: [.leftMouseUp])
        }
        if alwaysHiddenEnabled {
            if alwaysHiddenSeparatorItem == nil {
                clearAgentSections()
                alwaysHiddenSeparatorItem = makeStatusItem(role: .alwaysHiddenSeparator, length: MenuBarManagerSupport.expandedSeparatorLength,
                                                           action: #selector(handleAlwaysHiddenSeparatorClick(_:)), mask: [.leftMouseUp])
            }
        } else {
            if let existing = alwaysHiddenSeparatorItem {
                clearAgentSections()
                NSStatusBar.system.removeStatusItem(existing)
                alwaysHiddenSeparatorItem = nil
            }
            isAlwaysHiddenSectionExpanded = false
        }
    }

    private func removeControlStatusItems() {
        clearAgentSections()
        for item in [toggleItem, hiddenSeparatorItem, alwaysHiddenSeparatorItem].compactMap({ $0 }) {
            NSStatusBar.system.removeStatusItem(item)
        }
        toggleItem = nil
        hiddenSeparatorItem = nil
        alwaysHiddenSeparatorItem = nil
    }

    private var concealedOwners: Set<MenuBarOwner> {
        sections?.concealed(expanded: isHiddenSectionExpanded, alwaysExpanded: expansion == .all) ?? []
    }

    private func clearAgentSections() {
        layoutTask?.cancel()
        layoutTask = nil
        visibility.clear()
        statusController?.setConcealedItems([])
        alwaysHiddenSeparatorItem?.setMenuBarSectionVisible(true)
        appliedExpansion = nil
        sections = nil
        visibilityUnavailable = false
        isOverClock = false
    }

    private func revealOnFailure(invalidOrder: Bool = false) {
        clearAgentSections()
        controlOrderValid = !invalidOrder
        visibilityUnavailable = !invalidOrder
        isHiddenSectionExpanded = true
        isAlwaysHiddenSectionExpanded = alwaysHiddenEnabled
        appliedExpansion = .all
        updateToggleAppearance()
        updateGlobalEventMonitor()
        cancelAutoRehideTimers()
    }

    private func updateAgentSections() {
        guard appliedExpansion != expansion else { return }
        let previous = appliedExpansion
        layoutTask?.cancel()
        appliedExpansion = expansion
        visibilityUnavailable = false
        controlOrderValid = true
        if expansion == .all || (previous == .collapsed && expansion == .regular && sections != nil) {
            applyAgentVisibility()
            return
        }
        // Read only on collapse. Re-expanding uses the last complete layout,
        // since invisible items are absent from the Accessibility tree.
        layoutTask = Task { [weak self] in
            if previous == nil { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled, let self else { return }
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(120)) }
                guard !Task.isCancelled else { return }
                let snapshot = await Task.detached(priority: .userInitiated) { MenuBarAgentLayout.read() }.value
                guard !Task.isCancelled else { return }
                guard var snapshot,
                      let toggle = snapshot.controls[.toggle] ?? self.primaryMidX(self.toggleItem) else { continue }
                let always = snapshot.controls[.alwaysHiddenSeparator] ?? self.primaryMidX(self.alwaysHiddenSeparatorItem)
                if self.alwaysHiddenEnabled && always == nil { continue }
                for item in self.statusController?.sectionItems ?? [] where item.isVisible {
                    if let name = item.autosaveName, let x = self.primaryMidX(item) {
                        snapshot.positions[.local(name)] = x
                    }
                }
                guard var layout = MenuBarSections(positions: snapshot.positions, toggle: toggle, always: always) else {
                    self.revealOnFailure(invalidOrder: true)
                    return
                }
                if previous == .regular, let sections = self.sections {
                    layout.alwaysHidden.formUnion(sections.alwaysHidden)
                }
                self.sections = layout
                self.clockWidth = snapshot.clockWidth
                self.applyAgentVisibility()
                return
            }
            self.revealOnFailure()
        }
    }

    private func primaryMidX(_ item: NSStatusItem?) -> CGFloat? {
        guard let window = item?.button?.window, let screen = window.screen,
              let primary = NSScreen.screens.first, window.frame.width > 0,
              abs(window.frame.maxY - screen.frame.maxY) < 8 else { return nil }
        return primary.frame.width - (screen.frame.maxX - window.frame.midX)
    }

    private func applyAgentVisibility() {
        let owners = concealedOwners
        isWritingInternalDefaults = true
        alwaysHiddenSeparatorItem?.setMenuBarSectionVisible(isHiddenSectionExpanded)
        statusController?.setConcealedItems(Set(owners.compactMap {
            if case .local(let name) = $0 { return name }
            return nil
        }))
        isWritingInternalDefaults = false
        visibility.apply(isOverClock ? [] : owners) { [weak self] in self?.revealOnFailure() }
        updateGlobalEventMonitor()
    }

    private func updateToggleAppearance() {
        guard let button = toggleItem?.button else { return }
        let s = FeatureStrings.menuBarManager(L10n.shared.language)
        let sym = toggleIconStyle.symbolName(expanded: isHiddenSectionExpanded)
        let img = NSImage(systemSymbolName: sym, accessibilityDescription: s.pageTitle)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
        img?.isTemplate = true
        button.image = img
        button.toolTip = s.pageTitle
        if #available(macOS 27, *), isHiddenSectionExpanded {
            button.title = "│"
            button.font = .systemFont(ofSize: 12, weight: .light)
            button.imagePosition = .imageRight
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
        }
        button.setAccessibilityLabel(s.pageTitle)
    }

    private func applySeparatorLengths() {
        let screen = activeMenuBarScreen(preferControlScreen: true)
        let toggleF = screen.flatMap { controlFrameCG(for: toggleItem, on: $0) }
        let hiddenF = screen.flatMap { controlFrameCG(for: hiddenSeparatorItem, on: $0) }
        let ahF = alwaysHiddenEnabled ? screen.flatMap { controlFrameCG(for: alwaysHiddenSeparatorItem, on: $0) } : nil
        let canCollapse = MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggleF, hiddenFrame: hiddenF, alwaysHiddenFrame: ahF, alwaysHiddenEnabled: alwaysHiddenEnabled
        )
        controlOrderValid = canCollapse

        for (item, expanded) in [(hiddenSeparatorItem, isHiddenSectionExpanded), (alwaysHiddenSeparatorItem, isAlwaysHiddenSectionExpanded)] {
            guard let item else { continue }
            let target = (!expanded && canCollapse) ? MenuBarManagerSupport.collapsedSeparatorLength : MenuBarManagerSupport.expandedSeparatorLength
            if item.length != target { item.length = target }
        }
    }

    private func applySeparatorAppearances() {
        let s = FeatureStrings.menuBarManager(L10n.shared.language)
        let specs: [(NSStatusItem?, Bool, String)] = [
            (hiddenSeparatorItem, isHiddenSectionExpanded, s.sectionHidden),
            (alwaysHiddenSeparatorItem, isAlwaysHiddenSectionExpanded, s.sectionAlwaysHidden),
        ]
        for (item, stateExpanded, label) in specs {
            guard let button = item?.button else { continue }
            let expanded = stateExpanded || (item?.length ?? MenuBarManagerSupport.expandedSeparatorLength) < 90
            button.window?.ignoresMouseEvents = !expanded
            if expanded {
                button.image = nil
                button.title = item === alwaysHiddenSeparatorItem ? "⋮" : "│"
                button.font = NSFont.systemFont(ofSize: 12, weight: .light)
                button.alphaValue = 0.45
                button.isEnabled = true
                button.setAccessibilityLabel(label)
            } else {
                button.image = nil
                button.title = " "
                button.alphaValue = 0.001
                button.isEnabled = false; button.appearsDisabled = false; button.toolTip = nil
            }
        }
    }

    // MARK: - Actions & Context Menu

    @objc private func handleToggleClick(_ sender: Any?) {
        let ev = NSApp.currentEvent
        // MenuBarAgent can forward a button action with empty event flags.
        let flags = NSEvent.modifierFlags.union(ev?.modifierFlags ?? [])
        if ev?.type == .rightMouseUp || flags.contains(.control) { presentToggleContextMenu(); return }
        if flags.contains(.option) && alwaysHiddenEnabled { toggleAlwaysHiddenSection(); return }
        toggleHiddenSection()
    }
    @objc private func handleHiddenSeparatorClick(_ sender: Any?) { if isHiddenSectionExpanded { hideAllSections() } }
    @objc private func handleAlwaysHiddenSeparatorClick(_ sender: Any?) { if isAlwaysHiddenSectionExpanded { toggleAlwaysHiddenSection() } }

    private func presentToggleContextMenu() {
        guard let toggleItem else { return }
        let s = FeatureStrings.menuBarManager(L10n.shared.language)
        let menu = NSMenu(title: s.pageTitle)
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; menu.addItem(item)
        }
        add(isHiddenSectionExpanded ? s.menuHideHidden : s.menuShowHidden, #selector(menuToggleHidden))
        if alwaysHiddenEnabled {
            add(isAlwaysHiddenSectionExpanded ? s.menuHideAlwaysHidden : s.menuShowAlwaysHidden, #selector(menuToggleAlwaysHidden))
        }
        menu.addItem(.separator())
        let picker = NSMenu(title: s.toggleIconStyleTitle)
        for style in MenuBarToggleIconStyle.allCases {
            let choice = picker.addItem(withTitle: s.title(for: style), action: #selector(selectStyle(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = style.rawValue
            choice.image = NSImage(systemSymbolName: style.symbolName(expanded: false), accessibilityDescription: nil)
            choice.state = style == toggleIconStyle ? .on : .off
        }
        menu.addItem(withTitle: picker.title, action: nil, keyEquivalent: "").submenu = picker
        add(s.resetControlPositionsButton, #selector(menuResetDividers))
        add(s.menuOpenSettings, #selector(menuOpenSettings))

        toggleItem.menu = menu
        toggleItem.button?.performClick(nil)
        DispatchQueue.main.async { [weak self] in self?.toggleItem?.menu = nil }
    }

    @objc private func selectStyle(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        defaults.set(value, forKey: DefaultsKey.menuBarToggleIconStyle)
        updateToggleAppearance()
    }

    @objc private func menuToggleHidden() { toggleHiddenSection() }
    @objc private func menuToggleAlwaysHidden() { toggleAlwaysHiddenSection() }
    @objc private func menuResetDividers() { resetControlPositions() }
    @objc private func menuOpenSettings() {
        SettingsRouter.shared.request(AppFeature.menuBarManager.settingsDestination, sidebarFeature: .menuBarManager)
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
    }

    private func syncHotkeys(active: Bool) {
        _ = toggleHiddenHotkey.sync(
            enabled: active && defaults.bool(forKey: DefaultsKey.menuBarToggleHiddenShortcutEnabled),
            shortcut: GlobalShortcutRole.menuBarToggleHidden.savedShortcut,
            storageKey: DefaultsKey.menuBarToggleHiddenShortcut
        )
        _ = toggleAlwaysHiddenHotkey.sync(
            enabled: active && alwaysHiddenEnabled && defaults.bool(forKey: DefaultsKey.menuBarToggleAlwaysHiddenShortcutEnabled),
            shortcut: GlobalShortcutRole.menuBarToggleAlwaysHidden.savedShortcut,
            storageKey: DefaultsKey.menuBarToggleAlwaysHiddenShortcut
        )
    }

    // MARK: - Observers, Triggers & Auto-Rehide

    private func ensureNotificationObservers() {
        if #available(macOS 27, *), permissionCancellable == nil {
            permissionCancellable = Permissions.shared.$accessibility.removeDuplicates().dropFirst()
                .receive(on: DispatchQueue.main).sink { [weak self] granted in
                    guard let self, self.isActive else { return }
                    if granted { self.hideAllSections() } else { self.revealOnFailure() }
                }
        }
        if defaultsObserver == nil {
            defaultsObserver = DefaultsChangeObserver.observe { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, !self.isWritingInternalDefaults else { return }
                    self.scheduleSyncWithPreferences()
                }
            }
        }
        if workspaceObservers.isEmpty {
            let ws = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                workspaceObservers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.refreshEnvironmentStatus() }
                })
            }
            workspaceObservers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                Task { @MainActor [weak self] in self?.handleApplicationActivated(pid: pid) }
            })
        }
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isActive else { return }
                    self.cachedLeftMenuScreenMinX = nil
                    self.applyControlState()
                }
            }
        }
        if languageCancellable == nil {
            languageCancellable = L10n.shared.$language.receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self, self.isActive else { return }
                self.updateToggleAppearance()
                self.applySeparatorAppearances()
            }
        }
    }

    private func removeNotificationObservers() {
        if let o = defaultsObserver { NotificationCenter.default.removeObserver(o); defaultsObserver = nil }
        let ws = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { ws.removeObserver($0) }
        workspaceObservers.removeAll()
        if let o = screenObserver { NotificationCenter.default.removeObserver(o); screenObserver = nil }
        languageCancellable?.cancel(); languageCancellable = nil
        permissionCancellable?.cancel(); permissionCancellable = nil
    }

    private func scheduleSyncWithPreferences() {
        guard !syncScheduled else { return }
        syncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.syncScheduled = false
            self.syncWithPreferences()
        }
    }

    private func updateGlobalEventMonitor() {
        guard isActive && (showOnHoverEnabled || showOnScrollEnabled || isAnySectionExpanded || visibility.isFiltering || isOverClock) else {
            removeGlobalEventMonitor(); return
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .scrollWheel, .leftMouseDown, .rightMouseDown]
        let forward: (NSEvent) -> Void = { [weak self] event in
            let type = event.type
            let dx = type == .scrollWheel ? event.scrollingDeltaX : 0
            let dy = type == .scrollWheel ? event.scrollingDeltaY : 0
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.handleGlobalEvent(type: type, dx: dx, dy: dy) }
            } else {
                Task { @MainActor [weak self] in self?.handleGlobalEvent(type: type, dx: dx, dy: dy) }
            }
        }
        if globalEventMonitor == nil {
            globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: forward)
        }
        if localEventMonitor == nil {
            localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in forward(event); return event }
        }
    }

    private func removeGlobalEventMonitor() {
        if let m = globalEventMonitor { NSEvent.removeMonitor(m); globalEventMonitor = nil }
        if let m = localEventMonitor { NSEvent.removeMonitor(m); localEventMonitor = nil }
    }

    private func handleGlobalEvent(type: NSEvent.EventType, dx: CGFloat, dy: CGFloat) {
        guard isActive else { return }
        let mouseAppKit = NSEvent.mouseLocation
        // Fast path: skip screen/menu-bar math on high-frequency mouse moves far below the bar when idle.
        if type == .mouseMoved, !isOverClock, !isAnySectionExpanded, hoverDwellTimer == nil {
            let nearTopBar = NSScreen.screens.contains { s in
                mouseAppKit.x >= s.frame.minX && mouseAppKit.x <= s.frame.maxX
                    && mouseAppKit.y >= s.frame.maxY - 48 && mouseAppKit.y <= s.frame.maxY + 2
            }
            if !nearTopBar { return }
        }
        guard let screen = activeMenuBarScreen() else { return }
        let sf = cgScreenFrame(for: screen), barH = menuBarHeight(on: screen)
        let mouseCG = CGPoint(x: mouseAppKit.x, y: primaryTopY() - mouseAppKit.y)
        let inBar = CGRect(x: sf.minX, y: sf.minY, width: sf.width, height: barH).contains(mouseCG)

        switch type {
        case .mouseMoved: handleMouseMoved(mouseCG: mouseCG, inMenuBar: inBar, screen: screen, sf: sf, barH: barH)
        case .scrollWheel:
            guard showOnScrollEnabled, inBar else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastScrollTriggerUptime >= 0.25 else { return }
            if dy < -1 || dx < -1 {
                lastScrollTriggerUptime = now
                if !isHiddenSectionExpanded { isHiddenSectionExpanded = true; applyControlState() }
            } else if dy > 1 || dx > 1 {
                lastScrollTriggerUptime = now
                if isAnySectionExpanded { hideAllSections() }
            }
        case .leftMouseDown, .rightMouseDown:
            guard !inBar, isAnySectionExpanded, rehideStrategy == .smart,
                  !Self.hasAnyOpenPopupMenu(menuBarHeight: barH, menuBarTopCG: sf.minY) else { return }
            hideAllSections()
        default: break
        }
    }

    private func handleMouseMoved(mouseCG: CGPoint, inMenuBar: Bool, screen: NSScreen, sf: CGRect, barH: CGFloat) {
        // MenuBarAgent otherwise rejects Notification Center clicks. Lift
        // only our own filter for the clock target on either display.
        if let clockWidth, visibility.isFiltering || isOverClock {
            let over = inMenuBar && mouseCG.x >= sf.maxX - clockWidth
            if over != isOverClock {
                isOverClock = over
                if over {
                    visibility.clear()
                } else {
                    visibility.apply(concealedOwners) { [weak self] in self?.revealOnFailure() }
                }
            }
        }
        if showOnHoverEnabled && !isHiddenSectionExpanded && inMenuBar {
            refreshLeftMenuMaxXIfStale(screenMinX: sf.minX, screenMaxX: sf.maxX)
            let rightMinX: CGFloat
            if #available(macOS 27, *), let window = toggleItem?.button?.window, let host = window.screen {
                rightMinX = sf.maxX - (host.frame.maxX - window.frame.minX)
            } else {
                rightMinX = controlFrameCG(for: toggleItem, on: screen)?.minX ?? (sf.maxX - 220)
            }
            if MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
                mouseCG, screenCGFrame: sf, menuBarHeight: barH,
                leftMenuMaxX: cachedLeftMenuMaxX, rightBoundaryMinX: rightMinX, notchRectCG: notchRectCG(on: screen)
            ) {
                if hoverDwellTimer == nil {
                    let t = Timer(timeInterval: hoverDelaySeconds, repeats: false) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            guard let self, self.isActive else { return }
                            self.hoverDwellTimer = nil
                            if !self.isHiddenSectionExpanded { self.isHiddenSectionExpanded = true; self.applyControlState() }
                        }
                    }
                    RunLoop.main.add(t, forMode: .common); hoverDwellTimer = t
                }
            } else { cancelHoverDwellTimer() }
        } else { cancelHoverDwellTimer() }

        guard isAnySectionExpanded, controlOrderValid, !visibilityUnavailable else { cancelAutoRehideTimers(); return }
        if inMenuBar {
            smartLeaveRehideTimer?.invalidate(); smartLeaveRehideTimer = nil
            if rehideStrategy == .timed { restartTimedRehideTimer() }
        } else if rehideStrategy == .smart && smartLeaveRehideTimer == nil {
            let t = Timer(timeInterval: 0.7, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in self?.handleSmartLeaveTimerFired() }
            }
            RunLoop.main.add(t, forMode: .common); smartLeaveRehideTimer = t
        } else if rehideStrategy == .timed && timedRehideTimer == nil {
            restartTimedRehideTimer()
        }
    }

    private func handleSmartLeaveTimerFired() {
        smartLeaveRehideTimer = nil
        guard isActive, isAnySectionExpanded, rehideStrategy == .smart else { return }
        if let screen = activeMenuBarScreen() {
            let sf = cgScreenFrame(for: screen), barH = menuBarHeight(on: screen)
            if Self.hasAnyOpenPopupMenu(menuBarHeight: barH, menuBarTopCG: sf.minY) { return }
            let pt = NSEvent.mouseLocation
            let bar = CGRect(x: sf.minX, y: sf.minY, width: sf.width, height: barH)
            if bar.contains(CGPoint(x: pt.x, y: primaryTopY() - pt.y)) { return }
        }
        hideAllSections()
    }

    private func syncAutoRehideTimers() {
        guard isActive, isAnySectionExpanded, controlOrderValid, !visibilityUnavailable else { cancelAutoRehideTimers(); return }
        if rehideStrategy == .timed {
            smartLeaveRehideTimer?.invalidate(); smartLeaveRehideTimer = nil
            restartTimedRehideTimer()
        } else {
            timedRehideTimer?.invalidate(); timedRehideTimer = nil
        }
    }

    private func restartTimedRehideTimer() {
        timedRehideTimer?.invalidate()
        guard isActive else { return }
        let t = Timer(timeInterval: rehideDelaySeconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.timedRehideTimer = nil
                guard self.isActive, self.isAnySectionExpanded, self.rehideStrategy == .timed else { return }
                let screen = self.activeMenuBarScreen()
                let barH = screen.map { self.menuBarHeight(on: $0) } ?? 30
                let topY = screen.map { self.cgScreenFrame(for: $0).minY } ?? 0
                if Self.hasAnyOpenPopupMenu(menuBarHeight: barH, menuBarTopCG: topY) { self.restartTimedRehideTimer(); return }
                self.hideAllSections()
            }
        }
        RunLoop.main.add(t, forMode: .common); timedRehideTimer = t
    }

    private func cancelHoverDwellTimer() { hoverDwellTimer?.invalidate(); hoverDwellTimer = nil }
    private func cancelAutoRehideTimers() {
        smartLeaveRehideTimer?.invalidate(); smartLeaveRehideTimer = nil
        timedRehideTimer?.invalidate(); timedRehideTimer = nil
    }
    private func cancelAllTimers() { cancelHoverDwellTimer(); cancelAutoRehideTimers() }

    private func handleApplicationActivated(pid: pid_t?) {
        lastLeftMenuMeasureUptime = 0
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if isActive, isAnySectionExpanded, rehideStrategy == .smart, pid != ownPID {
            let screen = activeMenuBarScreen()
            let barH = screen.map { menuBarHeight(on: $0) } ?? 30
            let topY = screen.map { cgScreenFrame(for: $0).minY } ?? 0
            if !Self.hasAnyOpenPopupMenu(menuBarHeight: barH, menuBarTopCG: topY) { hideAllSections() }
        }
    }

    // MARK: - Geometry & Menu Bar Helpers

    private func primaryTopY() -> CGFloat { NSScreen.screens.first?.frame.maxY ?? NSScreen.main?.frame.maxY ?? 0 }

    private func cgScreenFrame(for screen: NSScreen) -> CGRect {
        let top = primaryTopY()
        return CGRect(x: screen.frame.minX, y: top - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
    }

    private func menuBarHeight(on screen: NSScreen) -> CGFloat {
        let inset = screen.frame.maxY - screen.visibleFrame.maxY
        if inset > 1 { return inset }
        if screen.safeAreaInsets.top > 1 { return screen.safeAreaInsets.top }
        return max(NSStatusBar.system.thickness, 24)
    }

    private func notchRectCG(on screen: NSScreen) -> CGRect? {
        guard let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea, r.minX > l.maxX else { return nil }
        return CGRect(x: l.maxX, y: primaryTopY() - screen.frame.maxY, width: r.minX - l.maxX, height: menuBarHeight(on: screen))
    }

    private func activeMenuBarScreen(preferControlScreen: Bool = false) -> NSScreen? {
        if !NSScreen.screensHaveSeparateSpaces { return NSScreen.withMenuBar ?? NSScreen.screens.first }
        if preferControlScreen, let s = toggleItem?.button?.window?.screen ?? hiddenSeparatorItem?.button?.window?.screen { return s }
        return NSScreen.withMouse ?? toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.withMenuBar ?? NSScreen.screens.first
    }

    private static func validWindowID(for window: NSWindow?) -> CGWindowID? {
        guard let num = window?.windowNumber, num > 0, let wid = CGWindowID(exactly: num) else { return nil }
        return wid
    }

    private func controlFrameCG(for item: NSStatusItem?, on screen: NSScreen) -> CGRect? {
        guard let win = item?.button?.window else { return nil }
        let sf = cgScreenFrame(for: screen), h = menuBarHeight(on: screen)
        let cg: CGRect
        if let wid = Self.validWindowID(for: win), let live = Self.liveCGWindowFrame(for: wid) {
            cg = live
        } else {
            let f = win.frame
            guard f.width > 0, f.height > 0 else { return nil }
            cg = CGRect(x: f.minX, y: primaryTopY() - f.maxY, width: f.width, height: f.height)
        }
        guard cg.minY >= sf.minY - 6, cg.minY <= sf.minY + h + 6 else { return nil }
        return cg
    }

    private static func liveCGWindowFrame(for windowID: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let dict = list.first?[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: dict), !r.isNull, r.width > 0, r.height > 0 else { return nil }
        return r
    }

    private func refreshLeftMenuMaxXIfStale(screenMinX: CGFloat, screenMaxX: CGFloat) {
        if cachedLeftMenuScreenMinX != screenMinX {
            cachedLeftMenuScreenMinX = screenMinX; cachedLeftMenuMaxX = screenMinX + 380; lastLeftMenuMeasureUptime = 0
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard !isMeasuringLeftMenu, now - lastLeftMenuMeasureUptime >= 0.4 else { return }
        isMeasuringLeftMenu = true; lastLeftMenuMeasureUptime = now
        Task.detached(priority: .utility) { [weak self] in
            let measured = Self.measureFrontmostLeftMenuMaxX(screenMinX: screenMinX, screenMaxX: screenMaxX)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.cachedLeftMenuScreenMinX == screenMinX { self.cachedLeftMenuMaxX = measured }
                self.isMeasuringLeftMenu = false
            }
        }
    }

    private nonisolated static func measureFrontmostLeftMenuMaxX(screenMinX: CGFloat, screenMaxX: CGFloat) -> CGFloat {
        let fallback = screenMinX + 380
        guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication else { return fallback }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.05)
        var barVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &barVal) == .success,
              let barRaw = barVal, CFGetTypeID(barRaw) == AXUIElementGetTypeID() else { return fallback }
        let bar = unsafeBitCast(barRaw, to: AXUIElement.self)
        var kidsVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &kidsVal) == .success,
              let children = kidsVal as? [AXUIElement], !children.isEmpty else { return fallback }
        var maxX = screenMinX, found = false
        for child in children.prefix(32) {
            var posVal: CFTypeRef?, sizeVal: CFTypeRef?
            guard AXUIElementCopyAttributeValue(child, kAXPositionAttribute as CFString, &posVal) == .success,
                  AXUIElementCopyAttributeValue(child, kAXSizeAttribute as CFString, &sizeVal) == .success,
                  let posRaw = posVal, CFGetTypeID(posRaw) == AXValueGetTypeID(),
                  let sizeRaw = sizeVal, CFGetTypeID(sizeRaw) == AXValueGetTypeID() else { continue }
            var p = CGPoint.zero, s = CGSize.zero
            if AXValueGetValue(unsafeBitCast(posRaw, to: AXValue.self), .cgPoint, &p),
               AXValueGetValue(unsafeBitCast(sizeRaw, to: AXValue.self), .cgSize, &s),
               p.x >= screenMinX - 4, p.x + s.width <= screenMaxX + 4, s.width > 0 {
                maxX = max(maxX, p.x + s.width); found = true
            }
        }
        return found ? maxX : fallback
    }

    private static func hasAnyOpenPopupMenu(menuBarHeight: CGFloat, menuBarTopCG: CGFloat) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let floating = Int(CGWindowLevelForKey(.floatingWindow))
        let status = Int(CGWindowLevelForKey(.statusWindow))
        let popup = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let minH = max(24, menuBarHeight) + 6
        return list.contains { info in
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid_t(pid) != ownPID,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: dict), b.width > 1, b.height > minH,
                  !(b.width >= 1_000 && b.height >= 650) else { return false }
            let nearBar = b.minY >= menuBarTopCG - 8 && b.minY <= menuBarTopCG + max(24, menuBarHeight) + 32
            if layer >= popup && layer <= popup + 20 { return nearBar || (b.width < 900 && b.height < 900) }
            return nearBar && (layer == status || layer == status + 1 || layer == floating)
        }
    }
}
