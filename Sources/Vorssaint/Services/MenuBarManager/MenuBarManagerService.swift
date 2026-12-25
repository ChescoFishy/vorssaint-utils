// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation

/// Menu bar hide/unhide coordinator using a chevron boundary (`MenuBarAgent` filter on macOS 27+, spacers on 14–26).
@MainActor
final class MenuBarManagerService: ObservableObject {
    nonisolated static let shared: MenuBarManagerService = onMainSync { MenuBarManagerService() }

    @Published private(set) var isActive = false
    @Published private(set) var isHiddenSectionExpanded = false
    @Published private(set) var isAlwaysHiddenSectionExpanded = false
    @Published private(set) var controlOrderValid = true
    @Published private(set) var visibilityUnavailable = false
    @Published private(set) var conflictingManagerName: String?
    @Published private(set) var currentItemSpacing: Int?
    @Published private(set) var allowanceState: MenuBarAllowanceSupport.Allowance = .unknown

    private enum Expansion { case collapsed, regular, all }
    private enum TimerKind: Hashable, Sendable { case hover, smartLeave, timed }

    private var toggleItem: NSStatusItem?, hiddenSeparatorItem: NSStatusItem?, alwaysHiddenSeparatorItem: NSStatusItem?
    private let visibility = MenuBarAgentVisibility()
    private var layoutTask: Task<Void, Never>?, sections: MenuBarSections?, appliedExpansion: Expansion?
    private var clockWidth: CGFloat?, isOverClock = false

    private let toggleHiddenHotkey = QuickToolHotkey(id: 84), toggleAlwaysHiddenHotkey = QuickToolHotkey(id: 85)
    private var defaultsObserver: NSObjectProtocol?, screenObserver: NSObjectProtocol?, workspaceObservers: [NSObjectProtocol] = []
    private var languageCancellable: AnyCancellable?, permissionCancellable: AnyCancellable?
    private var globalEventMonitor: Any?, localEventMonitor: Any?
    private var timers: [TimerKind: Timer] = [:]

    private var lastScrollTriggerUptime: TimeInterval = 0, cachedLeftMenuMaxX: CGFloat = 380
    private var cachedLeftMenuScreenMinX: CGFloat?, lastLeftMenuMeasureUptime: TimeInterval = 0
    private var isMeasuringLeftMenu = false, isWritingInternalDefaults = false, syncScheduled = false

    private var defaults: UserDefaults { .standard }
    private var statusController: StatusItemController? { (NSApp.delegate as? AppDelegate)?.statusController }
    private var featureEnabled: Bool { AppFeature.menuBarManager.isAvailable && defaults.bool(forKey: DefaultsKey.menuBarManagerEnabled) }
    private var alwaysHiddenEnabled: Bool { defaults.bool(forKey: DefaultsKey.menuBarAlwaysHiddenEnabled) }
    private var toggleIconStyle: MenuBarToggleIconStyle { MenuBarToggleIconStyle(rawValue: defaults.string(forKey: DefaultsKey.menuBarToggleIconStyle) ?? "") ?? .chevron }
    private var showOnHover: Bool { defaults.bool(forKey: DefaultsKey.menuBarShowOnHover) }
    private var hoverDelay: Double { MenuBarManagerSupport.clampHoverDelay(defaults.object(forKey: DefaultsKey.menuBarHoverDelay) as? Double ?? MenuBarManagerSupport.defaultHoverDelay) }
    private var showOnScroll: Bool { defaults.bool(forKey: DefaultsKey.menuBarShowOnScroll) }
    private var rehideStrategy: MenuBarRehideStrategy { MenuBarRehideStrategy(rawValue: defaults.string(forKey: DefaultsKey.menuBarRehideStrategy) ?? "") ?? .smart }
    private var rehideDelay: Double { MenuBarManagerSupport.clampRehideDelay(defaults.object(forKey: DefaultsKey.menuBarRehideDelay) as? Double ?? MenuBarManagerSupport.defaultRehideDelay) }
    private var isAnySectionExpanded: Bool { isHiddenSectionExpanded || isAlwaysHiddenSectionExpanded }
    private var expansion: Expansion { !isHiddenSectionExpanded ? .collapsed : (alwaysHiddenEnabled && !isAlwaysHiddenSectionExpanded ? .regular : .all) }
    private var concealedOwners: Set<MenuBarOwner> { sections?.concealed(expanded: isHiddenSectionExpanded, alwaysExpanded: expansion == .all) ?? [] }

    private nonisolated static func onMainSync<T: Sendable>(_ body: @MainActor () -> T) -> T {
        Thread.isMainThread ? MainActor.assumeIsolated(body) : DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
    }
    private nonisolated func onMainAsync(_ body: @MainActor @escaping (MenuBarManagerService) -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated { body(self) } } else { Task { @MainActor in body(self) } }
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

    // MARK: - Lifecycle

    nonisolated func syncWithPreferences() { onMainAsync { $0.syncWithPreferencesOnMain() } }
    nonisolated func tearDown() { Self.onMainSync { self.tearDownOnMain() } }
    nonisolated func isHidingStatusItems() -> Bool { Self.onMainSync { self.isHidingStatusItemsOnMain() } }
    nonisolated func temporarilyRevealForAppRecovery() { onMainAsync { $0.temporarilyRevealForAppRecoveryOnMain() } }

    private func syncWithPreferencesOnMain() {
        guard !isWritingInternalDefaults else { return }
        let active = featureEnabled
        refreshEnvironmentStatus()
        _ = toggleHiddenHotkey.sync(enabled: active && defaults.bool(forKey: DefaultsKey.menuBarToggleHiddenShortcutEnabled),
                                    shortcut: GlobalShortcutRole.menuBarToggleHidden.savedShortcut, storageKey: DefaultsKey.menuBarToggleHiddenShortcut)
        _ = toggleAlwaysHiddenHotkey.sync(enabled: active && alwaysHiddenEnabled && defaults.bool(forKey: DefaultsKey.menuBarToggleAlwaysHiddenShortcutEnabled),
                                          shortcut: GlobalShortcutRole.menuBarToggleAlwaysHidden.savedShortcut, storageKey: DefaultsKey.menuBarToggleAlwaysHiddenShortcut)
        guard active else {
            if isActive || toggleItem != nil || hiddenSeparatorItem != nil || alwaysHiddenSeparatorItem != nil
                || defaultsObserver != nil || !workspaceObservers.isEmpty || screenObserver != nil || languageCancellable != nil {
                tearDownOnMain()
            } else { isActive = false }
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.isActive else { return }
                self.applySeparatorLengths(); self.applySeparatorAppearances()
            }
        }
    }

    private func tearDownOnMain() {
        cancelAllTimers()
        cachedLeftMenuScreenMinX = nil; lastLeftMenuMeasureUptime = 0
        removeGlobalEventMonitor(); removeNotificationObservers()
        toggleHiddenHotkey.unregister(); toggleAlwaysHiddenHotkey.unregister()
        removeControlStatusItems()
        isActive = false; isHiddenSectionExpanded = false; isAlwaysHiddenSectionExpanded = false; controlOrderValid = true
    }

    private func isHidingStatusItemsOnMain() -> Bool {
        guard isActive else { return false }
        if #available(macOS 27, *) { return visibility.isFiltering || !concealedOwners.isEmpty }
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
        if #available(macOS 27, *) { updateAgentSections() } else { applySeparatorLengths() }
        applySeparatorAppearances(); updateToggleAppearance(); updateGlobalEventMonitor(); syncAutoRehideTimers()
    }

    // MARK: - Section Toggles, Reset & System Spacing

    func toggleHiddenSection() {
        guard isActive else { return }
        cancelTimer(.hover)
        if isHiddenSectionExpanded { hideAllSections() } else { isHiddenSectionExpanded = true; applyControlState() }
    }

    func toggleAlwaysHiddenSection() {
        guard isActive, alwaysHiddenEnabled else { return }
        cancelTimer(.hover)
        isHiddenSectionExpanded = true
        isAlwaysHiddenSectionExpanded.toggle()
        applyControlState()
    }

    func hideAllSections() {
        cancelAutoRehideTimers()
        guard isHiddenSectionExpanded || isAlwaysHiddenSectionExpanded else { return }
        isHiddenSectionExpanded = false; isAlwaysHiddenSectionExpanded = false
        applyControlState()
    }

    func resetControlPositions() {
        let wasActive = isActive
        cancelAllTimers()
        [toggleItem, hiddenSeparatorItem, alwaysHiddenSeparatorItem].forEach { $0?.autosaveName = nil }
        removeControlStatusItems()
        isHiddenSectionExpanded = false; isAlwaysHiddenSectionExpanded = false
        isWritingInternalDefaults = true
        MenuBarManagerSupport.preparePositions(in: defaults, reset: true)
        isWritingInternalDefaults = false
        guard wasActive else { return }
        ensureControlStatusItems(); applyControlState()
    }

    private nonisolated static func writeSystemSpacing(spacing: NSNumber?, padding: NSNumber?) {
        CFPreferencesSetValue("NSStatusItemSpacing" as CFString, spacing, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        CFPreferencesSetValue("NSStatusItemSelectionPadding" as CFString, padding, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }
    func setItemSpacing(_ spacing: Int) {
        let clamped = MenuBarManagerSupport.clampItemSpacing(spacing)
        Self.writeSystemSpacing(spacing: clamped as NSNumber, padding: max(2, clamped / 2) as NSNumber)
        isWritingInternalDefaults = true
        defaults.set(true, forKey: DefaultsKey.menuBarSpacingManagedByApp)
        isWritingInternalDefaults = false
        currentItemSpacing = clamped
    }
    func resetItemSpacing() {
        Self.writeSystemSpacing(spacing: nil, padding: nil)
        isWritingInternalDefaults = true
        defaults.set(false, forKey: DefaultsKey.menuBarSpacingManagedByApp)
        isWritingInternalDefaults = false
        currentItemSpacing = nil
    }

    /// Restores global menu bar item spacing during uninstall if Vorssaint modified it.
    @discardableResult
    nonisolated static func restoreSystemSpacingForUninstall(defaults: UserDefaults = .standard) -> Bool {
        MenuBarManagerSupport.restoreSystemSpacingIfManaged(in: defaults) {
            writeSystemSpacing(spacing: nil, padding: nil)
        }
    }

    private static func readSystemItemSpacing() -> Int? {
        guard let raw = CFPreferencesCopyValue("NSStatusItemSpacing" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) else { return nil }
        return (raw as? NSNumber)?.intValue ?? (raw as? String).flatMap(Int.init)
    }

    // MARK: - Control Status Items & macOS 27 Filter

    private func makeStatusItem(role: MenuBarControlRole, length: CGFloat, action: Selector, mask: NSEvent.EventTypeMask) -> NSStatusItem {
        if defaults.object(forKey: role.preferredPositionKey) == nil {
            isWritingInternalDefaults = true
            defaults.set(role.defaultPreferredPosition, forKey: role.preferredPositionKey)
            isWritingInternalDefaults = false
        }
        let item = NSStatusBar.system.statusItem(withLength: length)
        item.autosaveName = role.autosaveName; item.behavior = []; item.isVisible = true
        if let b = item.button { b.target = self; b.action = action; b.sendAction(on: mask); b.setAccessibilityIdentifier(role.autosaveName) }
        return item
    }

    private func ensureControlStatusItems() {
        if toggleItem == nil {
            toggleItem = makeStatusItem(role: .toggle, length: MenuBarManagerSupport.toggleItemLength,
                                        action: #selector(handleToggleClick(_:)), mask: [.leftMouseUp, .rightMouseUp])
        }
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
                clearAgentSections(); NSStatusBar.system.removeStatusItem(existing); alwaysHiddenSeparatorItem = nil
            }
            isAlwaysHiddenSectionExpanded = false
        }
    }

    private func removeControlStatusItems() {
        clearAgentSections()
        [toggleItem, hiddenSeparatorItem, alwaysHiddenSeparatorItem].compactMap { $0 }.forEach(NSStatusBar.system.removeStatusItem)
        toggleItem = nil; hiddenSeparatorItem = nil; alwaysHiddenSeparatorItem = nil
    }

    private func clearAgentSections() {
        layoutTask?.cancel(); layoutTask = nil
        visibility.clear()
        statusController?.setConcealedItems([])
        alwaysHiddenSeparatorItem?.setMenuBarSectionVisible(true)
        appliedExpansion = nil; sections = nil; visibilityUnavailable = false; isOverClock = false
    }

    private func revealOnFailure(invalidOrder: Bool = false) {
        clearAgentSections()
        controlOrderValid = !invalidOrder; visibilityUnavailable = !invalidOrder
        isHiddenSectionExpanded = true; isAlwaysHiddenSectionExpanded = alwaysHiddenEnabled; appliedExpansion = .all
        updateToggleAppearance(); updateGlobalEventMonitor(); cancelAutoRehideTimers()
    }

    private func updateAgentSections() {
        guard appliedExpansion != expansion else { return }
        let previous = appliedExpansion
        layoutTask?.cancel(); appliedExpansion = expansion
        visibilityUnavailable = false; controlOrderValid = true
        if expansion == .all || (previous == .collapsed && expansion == .regular && sections != nil) {
            applyAgentVisibility(); return
        }
        layoutTask = Task { [weak self] in
            if previous == nil { try? await Task.sleep(for: .milliseconds(200)) }
            guard !Task.isCancelled, let self else { return }
            for attempt in 0..<3 {
                if attempt > 0 { try? await Task.sleep(for: .milliseconds(120)) }
                guard !Task.isCancelled else { return }
                let snap = await Task.detached(priority: .userInitiated) { MenuBarAgentLayout.read() }.value
                guard !Task.isCancelled else { return }
                guard var snap, let toggle = snap.controls[.toggle] ?? self.primaryMidX(self.toggleItem) else { continue }
                let always = snap.controls[.alwaysHiddenSeparator] ?? self.primaryMidX(self.alwaysHiddenSeparatorItem)
                if self.alwaysHiddenEnabled && always == nil { continue }
                for item in self.statusController?.sectionItems ?? [] where item.isVisible {
                    if let name = item.autosaveName, let x = self.primaryMidX(item) { snap.positions[.local(name)] = x }
                }
                guard var layout = MenuBarSections(positions: snap.positions, toggle: toggle, always: always) else {
                    self.revealOnFailure(invalidOrder: true); return
                }
                if previous == .regular, let existing = self.sections { layout.alwaysHidden.formUnion(existing.alwaysHidden) }
                self.sections = layout; self.clockWidth = snap.clockWidth
                self.applyAgentVisibility(); return
            }
            self.revealOnFailure()
        }
    }

    private func applyAgentVisibility() {
        let owners = concealedOwners
        isWritingInternalDefaults = true
        alwaysHiddenSeparatorItem?.setMenuBarSectionVisible(isHiddenSectionExpanded)
        statusController?.setConcealedItems(Set(owners.compactMap { if case .local(let n) = $0 { return n }; return nil }))
        isWritingInternalDefaults = false
        visibility.apply(isOverClock ? [] : owners) { [weak self] in self?.revealOnFailure() }
        updateGlobalEventMonitor()
    }

    private func updateToggleAppearance() {
        guard let button = toggleItem?.button else { return }
        let s = FeatureStrings.menuBarManager(L10n.shared.language)
        let img = NSImage(systemSymbolName: toggleIconStyle.symbolName(expanded: isHiddenSectionExpanded), accessibilityDescription: s.pageTitle)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
        img?.isTemplate = true
        button.image = img; button.toolTip = s.pageTitle; button.setAccessibilityLabel(s.pageTitle)
        if #available(macOS 27, *), isHiddenSectionExpanded {
            button.title = "│"; button.font = .systemFont(ofSize: 12, weight: .light); button.imagePosition = .imageRight
        } else {
            button.title = ""; button.imagePosition = .imageOnly
        }
    }

    private func applySeparatorLengths() {
        let screen = activeMenuBarScreen(preferControlScreen: true)
        let canCollapse = MenuBarManagerSupport.validateControlOrder(
            toggleFrame: screen.flatMap { controlFrameCG(for: toggleItem, on: $0) },
            hiddenFrame: screen.flatMap { controlFrameCG(for: hiddenSeparatorItem, on: $0) },
            alwaysHiddenFrame: alwaysHiddenEnabled ? screen.flatMap { controlFrameCG(for: alwaysHiddenSeparatorItem, on: $0) } : nil,
            alwaysHiddenEnabled: alwaysHiddenEnabled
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
        for (item, stateExpanded, label) in [(hiddenSeparatorItem, isHiddenSectionExpanded, s.sectionHidden),
                                             (alwaysHiddenSeparatorItem, isAlwaysHiddenSectionExpanded, s.sectionAlwaysHidden)] {
            guard let button = item?.button else { continue }
            let expanded = stateExpanded || (item?.length ?? MenuBarManagerSupport.expandedSeparatorLength) < 90
            button.window?.ignoresMouseEvents = !expanded
            button.image = nil; button.isEnabled = expanded
            if expanded {
                button.title = item === alwaysHiddenSeparatorItem ? "⋮" : "│"
                button.font = .systemFont(ofSize: 12, weight: .light); button.alphaValue = 0.45; button.setAccessibilityLabel(label)
            } else {
                button.title = " "; button.alphaValue = 0.001; button.appearsDisabled = false; button.toolTip = nil
            }
        }
    }

    // MARK: - Actions & Context Menu

    @objc private func handleToggleClick(_ sender: Any?) {
        let ev = NSApp.currentEvent
        let flags = NSEvent.modifierFlags.union(ev?.modifierFlags ?? [])
        if ev?.type == .rightMouseUp || flags.contains(.control) { presentToggleContextMenu(); return }
        if flags.contains(.option) && alwaysHiddenEnabled { toggleAlwaysHiddenSection(); return }
        toggleHiddenSection()
    }
    @objc private func handleHiddenSeparatorClick(_ sender: Any?) { if isHiddenSectionExpanded { hideAllSections() } }
    @objc private func handleAlwaysHiddenSeparatorClick(_ sender: Any?) { if isAlwaysHiddenSectionExpanded { toggleAlwaysHiddenSection() } }

    private func presentToggleContextMenu() {
        guard let toggleItem else { return }
        let s = FeatureStrings.menuBarManager(L10n.shared.language), menu = NSMenu(title: s.pageTitle)
        let add: (String, Selector) -> Void = { title, sel in
            let item = menu.addItem(withTitle: title, action: sel, keyEquivalent: ""); item.target = self
        }
        add(isHiddenSectionExpanded ? s.menuHideHidden : s.menuShowHidden, #selector(menuToggleHidden))
        if alwaysHiddenEnabled { add(isAlwaysHiddenSectionExpanded ? s.menuHideAlwaysHidden : s.menuShowAlwaysHidden, #selector(menuToggleAlwaysHidden)) }
        menu.addItem(.separator())
        let picker = NSMenu(title: s.toggleIconStyleTitle)
        for style in MenuBarToggleIconStyle.allCases {
            let c = picker.addItem(withTitle: s.title(for: style), action: #selector(selectStyle(_:)), keyEquivalent: "")
            c.target = self; c.representedObject = style.rawValue; c.state = style == toggleIconStyle ? .on : .off
            c.image = NSImage(systemSymbolName: style.symbolName(expanded: false), accessibilityDescription: nil)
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
        defaults.set(value, forKey: DefaultsKey.menuBarToggleIconStyle); updateToggleAppearance()
    }
    @objc private func menuToggleHidden() { toggleHiddenSection() }
    @objc private func menuToggleAlwaysHidden() { toggleAlwaysHiddenSection() }
    @objc private func menuResetDividers() { resetControlPositions() }
    @objc private func menuOpenSettings() {
        SettingsRouter.shared.request(AppFeature.menuBarManager.settingsDestination, sidebarFeature: .menuBarManager)
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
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
                    guard let self, !self.isWritingInternalDefaults, !self.syncScheduled else { return }
                    self.syncScheduled = true
                    DispatchQueue.main.async { [weak self] in self?.syncScheduled = false; self?.syncWithPreferences() }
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
            screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isActive else { return }
                    self.cachedLeftMenuScreenMinX = nil; self.applyControlState()
                }
            }
        }
        if languageCancellable == nil {
            languageCancellable = L10n.shared.$language.receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self, self.isActive else { return }
                self.updateToggleAppearance(); self.applySeparatorAppearances()
            }
        }
    }

    private func removeNotificationObservers() {
        if let o = defaultsObserver { NotificationCenter.default.removeObserver(o); defaultsObserver = nil }
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver); workspaceObservers.removeAll()
        if let o = screenObserver { NotificationCenter.default.removeObserver(o); screenObserver = nil }
        languageCancellable?.cancel(); languageCancellable = nil
        permissionCancellable?.cancel(); permissionCancellable = nil
    }

    private func updateGlobalEventMonitor() {
        guard isActive && (showOnHover || showOnScroll || isAnySectionExpanded || visibility.isFiltering || isOverClock) else {
            removeGlobalEventMonitor(); return
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .scrollWheel, .leftMouseDown, .rightMouseDown]
        let forward: (NSEvent) -> Void = { [weak self] ev in
            let type = ev.type, dx = type == .scrollWheel ? ev.scrollingDeltaX : 0, dy = type == .scrollWheel ? ev.scrollingDeltaY : 0
            if Thread.isMainThread { MainActor.assumeIsolated { self?.handleGlobalEvent(type: type, dx: dx, dy: dy) } }
            else { Task { @MainActor [weak self] in self?.handleGlobalEvent(type: type, dx: dx, dy: dy) } }
        }
        if globalEventMonitor == nil { globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: forward) }
        if localEventMonitor == nil { localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { ev in forward(ev); return ev } }
    }

    private func removeGlobalEventMonitor() {
        if let m = globalEventMonitor { NSEvent.removeMonitor(m); globalEventMonitor = nil }
        if let m = localEventMonitor { NSEvent.removeMonitor(m); localEventMonitor = nil }
    }

    private func handleGlobalEvent(type: NSEvent.EventType, dx: CGFloat, dy: CGFloat) {
        guard isActive else { return }
        let mouseAppKit = NSEvent.mouseLocation
        if type == .mouseMoved, !isOverClock, !isAnySectionExpanded, timers[.hover] == nil,
           !NSScreen.screens.contains(where: { mouseAppKit.x >= $0.frame.minX && mouseAppKit.x <= $0.frame.maxX && mouseAppKit.y >= $0.frame.maxY - 48 && mouseAppKit.y <= $0.frame.maxY + 2 }) {
            return
        }
        guard let screen = activeMenuBarScreen() else { return }
        let sf = cgScreenFrame(for: screen), barH = menuBarHeight(on: screen)
        let mouseCG = CGPoint(x: mouseAppKit.x, y: primaryTopY() - mouseAppKit.y)
        let inBar = CGRect(x: sf.minX, y: sf.minY, width: sf.width, height: barH).contains(mouseCG)

        switch type {
        case .mouseMoved: handleMouseMoved(mouseCG: mouseCG, inMenuBar: inBar, screen: screen, sf: sf, barH: barH)
        case .scrollWheel:
            guard showOnScroll, inBar else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastScrollTriggerUptime >= 0.25 else { return }
            if dy < -1 || dx < -1 {
                lastScrollTriggerUptime = now; if !isHiddenSectionExpanded { isHiddenSectionExpanded = true; applyControlState() }
            } else if dy > 1 || dx > 1 {
                lastScrollTriggerUptime = now; if isAnySectionExpanded { hideAllSections() }
            }
        case .leftMouseDown, .rightMouseDown:
            if !inBar, isAnySectionExpanded, rehideStrategy == .smart, !Self.hasAnyOpenPopupMenu(menuBarHeight: barH, menuBarTopCG: sf.minY) {
                hideAllSections()
            }
        default: break
        }
    }

    private func handleMouseMoved(mouseCG: CGPoint, inMenuBar: Bool, screen: NSScreen, sf: CGRect, barH: CGFloat) {
        if let clockWidth, visibility.isFiltering || isOverClock {
            let over = inMenuBar && mouseCG.x >= sf.maxX - clockWidth
            if over != isOverClock {
                isOverClock = over
                if over { visibility.clear() } else { visibility.apply(concealedOwners) { [weak self] in self?.revealOnFailure() } }
            }
        }
        if showOnHover && !isHiddenSectionExpanded && inMenuBar {
            refreshLeftMenuMaxXIfStale(screenMinX: sf.minX, screenMaxX: sf.maxX)
            let rightMinX: CGFloat = {
                if #available(macOS 27, *), let w = toggleItem?.button?.window, let host = w.screen { return sf.maxX - (host.frame.maxX - w.frame.minX) }
                return controlFrameCG(for: toggleItem, on: screen)?.minX ?? (sf.maxX - 220)
            }()
            if MenuBarManagerSupport.isPointInEmptyMenuBarSpace(mouseCG, screenCGFrame: sf, menuBarHeight: barH,
                                                                leftMenuMaxX: cachedLeftMenuMaxX, rightBoundaryMinX: rightMinX, notchRectCG: notchRectCG(on: screen)) {
                if timers[.hover] == nil {
                    scheduleTimer(.hover, delay: hoverDelay) {
                        if !self.isHiddenSectionExpanded { self.isHiddenSectionExpanded = true; self.applyControlState() }
                    }
                }
            } else { cancelTimer(.hover) }
        } else { cancelTimer(.hover) }

        guard isAnySectionExpanded, controlOrderValid, !visibilityUnavailable else { cancelAutoRehideTimers(); return }
        if inMenuBar {
            cancelTimer(.smartLeave)
            if rehideStrategy == .timed { restartTimedRehideTimer() }
        } else if rehideStrategy == .smart && timers[.smartLeave] == nil {
            scheduleTimer(.smartLeave, delay: 0.7) {
                guard self.isAnySectionExpanded, self.rehideStrategy == .smart, !self.hasOpenPopupOnActiveScreen() else { return }
                if let s = self.activeMenuBarScreen() {
                    let f = self.cgScreenFrame(for: s), pt = NSEvent.mouseLocation
                    if CGRect(x: f.minX, y: f.minY, width: f.width, height: self.menuBarHeight(on: s)).contains(CGPoint(x: pt.x, y: self.primaryTopY() - pt.y)) { return }
                }
                self.hideAllSections()
            }
        } else if rehideStrategy == .timed && timers[.timed] == nil {
            restartTimedRehideTimer()
        }
    }

    private func syncAutoRehideTimers() {
        guard isActive, isAnySectionExpanded, controlOrderValid, !visibilityUnavailable else { cancelAutoRehideTimers(); return }
        if rehideStrategy == .timed { cancelTimer(.smartLeave); restartTimedRehideTimer() } else { cancelTimer(.timed) }
    }

    private func restartTimedRehideTimer() {
        scheduleTimer(.timed, delay: rehideDelay) {
            guard self.isAnySectionExpanded, self.rehideStrategy == .timed else { return }
            if self.hasOpenPopupOnActiveScreen() { self.restartTimedRehideTimer(); return }
            self.hideAllSections()
        }
    }

    private func scheduleTimer(_ kind: TimerKind, delay: Double, action: @escaping @MainActor () -> Void) {
        timers.removeValue(forKey: kind)?.invalidate()
        guard isActive else { return }
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.timers.removeValue(forKey: kind)
                guard self.isActive else { return }
                action()
            }
        }
        RunLoop.main.add(t, forMode: .common); timers[kind] = t
    }
    private func cancelTimer(_ kind: TimerKind) { timers.removeValue(forKey: kind)?.invalidate() }
    private func cancelAutoRehideTimers() { cancelTimer(.smartLeave); cancelTimer(.timed) }
    private func cancelAllTimers() { timers.values.forEach { $0.invalidate() }; timers.removeAll() }

    private func handleApplicationActivated(pid: pid_t?) {
        lastLeftMenuMeasureUptime = 0
        if isActive, isAnySectionExpanded, rehideStrategy == .smart, pid != ProcessInfo.processInfo.processIdentifier, !hasOpenPopupOnActiveScreen() {
            hideAllSections()
        }
    }

    // MARK: - Geometry & Window Helpers

    private func primaryTopY() -> CGFloat { NSScreen.screens.first?.frame.maxY ?? NSScreen.main?.frame.maxY ?? 0 }
    private func cgScreenFrame(for s: NSScreen) -> CGRect { CGRect(x: s.frame.minX, y: primaryTopY() - s.frame.maxY, width: s.frame.width, height: s.frame.height) }
    private func menuBarHeight(on s: NSScreen) -> CGFloat {
        let inset = s.frame.maxY - s.visibleFrame.maxY
        return inset > 1 ? inset : (s.safeAreaInsets.top > 1 ? s.safeAreaInsets.top : max(NSStatusBar.system.thickness, 24))
    }
    private func notchRectCG(on s: NSScreen) -> CGRect? {
        guard let l = s.auxiliaryTopLeftArea, let r = s.auxiliaryTopRightArea, r.minX > l.maxX else { return nil }
        return CGRect(x: l.maxX, y: primaryTopY() - s.frame.maxY, width: r.minX - l.maxX, height: menuBarHeight(on: s))
    }
    private func activeMenuBarScreen(preferControlScreen: Bool = false) -> NSScreen? {
        if !NSScreen.screensHaveSeparateSpaces { return NSScreen.withMenuBar ?? NSScreen.screens.first }
        if preferControlScreen, let s = toggleItem?.button?.window?.screen ?? hiddenSeparatorItem?.button?.window?.screen { return s }
        return NSScreen.withMouse ?? toggleItem?.button?.window?.screen ?? NSScreen.main ?? NSScreen.withMenuBar ?? NSScreen.screens.first
    }
    private func primaryMidX(_ item: NSStatusItem?) -> CGFloat? {
        guard let w = item?.button?.window, let s = w.screen, let p = NSScreen.screens.first,
              w.frame.width > 0, abs(w.frame.maxY - s.frame.maxY) < 8 else { return nil }
        return p.frame.width - (s.frame.maxX - w.frame.midX)
    }
    private func controlFrameCG(for item: NSStatusItem?, on screen: NSScreen) -> CGRect? {
        guard let win = item?.button?.window else { return nil }
        let sf = cgScreenFrame(for: screen), h = menuBarHeight(on: screen)
        let live: CGRect? = (win.windowNumber > 0 ? CGWindowID(exactly: win.windowNumber) : nil).flatMap { wid in
            guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], wid) as? [[String: Any]],
                  let d = list.first?[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: d), !r.isNull, r.width > 0, r.height > 0 else { return nil }
            return r
        }
        let cg = live ?? {
            let f = win.frame
            return (f.width > 0 && f.height > 0) ? CGRect(x: f.minX, y: primaryTopY() - f.maxY, width: f.width, height: f.height) : .null
        }()
        guard !cg.isNull, cg.minY >= sf.minY - 6, cg.minY <= sf.minY + h + 6 else { return nil }
        return cg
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
        guard let rawBar = MenuBarAgentLayout.attribute(app, kAXMenuBarAttribute),
              CFGetTypeID(rawBar) == AXUIElementGetTypeID() else { return fallback }
        let children = MenuBarAgentLayout.children(unsafeBitCast(rawBar, to: AXUIElement.self))
        var maxX = screenMinX, found = false
        for child in children.prefix(32) {
            if let r = MenuBarAgentLayout.frame(child), r.minX >= screenMinX - 4, r.maxX <= screenMaxX + 4 {
                maxX = max(maxX, r.maxX); found = true
            }
        }
        return found ? maxX : fallback
    }

    private func hasOpenPopupOnActiveScreen() -> Bool {
        let s = activeMenuBarScreen()
        return Self.hasAnyOpenPopupMenu(menuBarHeight: s.map(menuBarHeight(on:)) ?? 30,
                                        menuBarTopCG: s.map { cgScreenFrame(for: $0).minY } ?? 0)
    }

    private static func hasAnyOpenPopupMenu(menuBarHeight: CGFloat, menuBarTopCG: CGFloat) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        let ownPID = ProcessInfo.processInfo.processIdentifier, minH = max(24, menuBarHeight) + 6
        let floating = Int(CGWindowLevelForKey(.floatingWindow)), status = Int(CGWindowLevelForKey(.statusWindow)), popup = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return list.contains { info in
            guard ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0) > 0,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid_t(pid) != ownPID,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: dict), b.width > 1, b.height > minH,
                  !(b.width >= 1_000 && b.height >= 650) else { return false }
            let nearBar = b.minY >= menuBarTopCG - 8 && b.minY <= menuBarTopCG + max(24, menuBarHeight) + 32
            return (layer >= popup && layer <= popup + 20) ? (nearBar || (b.width < 900 && b.height < 900))
                : (nearBar && (layer == status || layer == status + 1 || layer == floating))
        }
    }
}
