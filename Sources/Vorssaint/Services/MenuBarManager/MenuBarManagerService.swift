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
    private var macOS27FillerItems: [NSStatusItem] = []
    private var spacerGeneration = 0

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
                || !macOS27FillerItems.isEmpty || defaultsObserver != nil || !workspaceObservers.isEmpty
                || screenObserver != nil || languageCancellable != nil
            if hasResources { tearDownOnMain() } else { isActive = false }
            return
        }

        let wasActive = isActive
        isActive = true
        ensureNotificationObservers()
        ensureControlStatusItems()
        applyControlState()

        if !wasActive {
            // Re-apply once status items finish realizing in WindowServer / MenuBarAgent.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
                guard let self, self.isActive else { return }
                self.applyControlState()
            }
        }
    }

    private func tearDownOnMain() {
        spacerGeneration &+= 1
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
        applySeparatorLengths()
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
        removeControlStatusItems()
        isHiddenSectionExpanded = false
        isAlwaysHiddenSectionExpanded = false
        isWritingInternalDefaults = true
        for role in MenuBarControlRole.allCases {
            defaults.set(role.defaultPreferredPosition, forKey: role.preferredPositionKey)
        }
        isWritingInternalDefaults = false
        guard wasActive else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive else { return }
            self.ensureControlStatusItems()
            self.applyControlState()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) { [weak self] in
                guard let self, self.isActive else { return }
                self.applyControlState()
            }
        }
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
        if hiddenSeparatorItem == nil {
            hiddenSeparatorItem = makeStatusItem(role: .hiddenSeparator, length: MenuBarManagerSupport.expandedSeparatorLength,
                                                 action: #selector(handleHiddenSeparatorClick(_:)), mask: [.leftMouseUp])
        }
        if alwaysHiddenEnabled {
            if alwaysHiddenSeparatorItem == nil {
                alwaysHiddenSeparatorItem = makeStatusItem(role: .alwaysHiddenSeparator, length: MenuBarManagerSupport.expandedSeparatorLength,
                                                           action: #selector(handleAlwaysHiddenSeparatorClick(_:)), mask: [.leftMouseUp])
            }
        } else {
            if let existing = alwaysHiddenSeparatorItem {
                existing.length = 0; existing.isVisible = false
                NSStatusBar.system.removeStatusItem(existing)
                alwaysHiddenSeparatorItem = nil
            }
            isAlwaysHiddenSectionExpanded = false
        }
    }

    private func removeMacOS27Fillers() {
        spacerGeneration &+= 1
        for filler in macOS27FillerItems {
            filler.length = 0
            filler.isVisible = false
            NSStatusBar.system.removeStatusItem(filler)
        }
        macOS27FillerItems.removeAll()
    }

    private func applyMacOS27Fillers(extraLengths: [CGFloat], anchorRole: MenuBarControlRole) {
        if extraLengths.isEmpty { removeMacOS27Fillers(); return }
        spacerGeneration &+= 1
        let gen = spacerGeneration

        while macOS27FillerItems.count > extraLengths.count {
            let removed = macOS27FillerItems.removeLast()
            removed.length = 0; removed.isVisible = false
            NSStatusBar.system.removeStatusItem(removed)
        }

        let basePos = (defaults.object(forKey: anchorRole.preferredPositionKey) as? Double)
            ?? anchorRole.defaultPreferredPosition
        var newlyCreated = false
        while macOS27FillerItems.count < extraLengths.count {
            let idx = macOS27FillerItems.count
            let name = "\(MenuBarControlRole.identifierPrefix)filler.\(idx)"
            let key = "NSStatusItem Preferred Position \(name)"
            isWritingInternalDefaults = true
            defaults.set(basePos + Double(idx + 1), forKey: key)
            isWritingInternalDefaults = false
            // Create at small width first with a non-empty invisible title so MenuBarAgent realizes the slot before stretching.
            let filler = NSStatusBar.system.statusItem(withLength: 18)
            filler.autosaveName = name
            filler.behavior = []
            filler.isVisible = true
            if let b = filler.button {
                b.title = " "; b.image = nil; b.alphaValue = 0.001
                b.isEnabled = false; b.appearsDisabled = false
                b.setAccessibilityIdentifier(name)
                b.window?.ignoresMouseEvents = true
            }
            macOS27FillerItems.append(filler)
            newlyCreated = true
        }

        let setLengths: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.isActive, self.spacerGeneration == gen else { return }
            for (idx, len) in extraLengths.enumerated() where idx < self.macOS27FillerItems.count {
                let f = self.macOS27FillerItems[idx]
                f.button?.title = " "
                f.button?.alphaValue = 0.001
                f.button?.window?.ignoresMouseEvents = true
                if f.length != len { f.length = len }
            }
        }
        if newlyCreated {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: setLengths)
        } else {
            setLengths()
        }
    }

    private func removeControlStatusItems() {
        removeMacOS27Fillers()
        for item in [toggleItem, hiddenSeparatorItem, alwaysHiddenSeparatorItem].compactMap({ $0 }) {
            item.length = 0; item.isVisible = false
            NSStatusBar.system.removeStatusItem(item)
        }
        toggleItem = nil; hiddenSeparatorItem = nil; alwaysHiddenSeparatorItem = nil
    }

    private func updateToggleAppearance() {
        guard let button = toggleItem?.button else { return }
        let s = FeatureStrings.menuBarManager(L10n.shared.language)
        let sym = toggleIconStyle.symbolName(expanded: isHiddenSectionExpanded)
        let img = NSImage(systemSymbolName: sym, accessibilityDescription: s.pageTitle)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
        img?.isTemplate = true
        button.image = img; button.imagePosition = .imageOnly; button.toolTip = s.pageTitle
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

        if #available(macOS 27, *) {
            let shouldHideHidden = canCollapse && !isHiddenSectionExpanded && hiddenSeparatorItem != nil
            let shouldHideAH = canCollapse && alwaysHiddenEnabled && !isAlwaysHiddenSectionExpanded && alwaysHiddenSeparatorItem != nil
            let leftBound = macOS27LeftBoundaryCG(on: screen)

            if shouldHideHidden, let hiddenSeparatorItem {
                let rightEdge = hiddenF?.maxX ?? toggleF?.minX ?? ((screen.map { cgScreenFrame(for: $0).maxX } ?? 1920) - 220)
                let lengths = MenuBarManagerSupport.macOS27SpacerLengths(availableGap: rightEdge - leftBound)
                let primary = lengths.first ?? MenuBarManagerSupport.macOS27MaxSingleSpacerLength
                if let b = hiddenSeparatorItem.button {
                    b.image = nil; b.title = " "; b.alphaValue = 0.001; b.window?.ignoresMouseEvents = true
                }
                if hiddenSeparatorItem.length != primary { hiddenSeparatorItem.length = primary }
                if let ah = alwaysHiddenSeparatorItem, ah.length != MenuBarManagerSupport.expandedSeparatorLength {
                    ah.length = MenuBarManagerSupport.expandedSeparatorLength
                }
                applyMacOS27Fillers(extraLengths: Array(lengths.dropFirst()), anchorRole: .hiddenSeparator)
            } else if shouldHideAH, let alwaysHiddenSeparatorItem {
                if let h = hiddenSeparatorItem, h.length != MenuBarManagerSupport.expandedSeparatorLength {
                    h.length = MenuBarManagerSupport.expandedSeparatorLength
                }
                let rightEdge = ahF?.maxX ?? hiddenF?.minX ?? ((screen.map { cgScreenFrame(for: $0).maxX } ?? 1920) - 380)
                let lengths = MenuBarManagerSupport.macOS27SpacerLengths(availableGap: rightEdge - leftBound)
                let primary = lengths.first ?? MenuBarManagerSupport.macOS27MaxSingleSpacerLength
                if let b = alwaysHiddenSeparatorItem.button {
                    b.image = nil; b.title = " "; b.alphaValue = 0.001; b.window?.ignoresMouseEvents = true
                }
                if alwaysHiddenSeparatorItem.length != primary { alwaysHiddenSeparatorItem.length = primary }
                applyMacOS27Fillers(extraLengths: Array(lengths.dropFirst()), anchorRole: .alwaysHiddenSeparator)
            } else {
                removeMacOS27Fillers()
                for item in [hiddenSeparatorItem, alwaysHiddenSeparatorItem].compactMap({ $0 }) {
                    if item.length != MenuBarManagerSupport.expandedSeparatorLength {
                        item.length = MenuBarManagerSupport.expandedSeparatorLength
                    }
                }
            }
            return
        }

        removeMacOS27Fillers()
        for (item, expanded) in [(hiddenSeparatorItem, isHiddenSectionExpanded), (alwaysHiddenSeparatorItem, isAlwaysHiddenSectionExpanded)] {
            guard let item else { continue }
            let target = (!expanded && canCollapse) ? MenuBarManagerSupport.collapsedSeparatorLength : MenuBarManagerSupport.expandedSeparatorLength
            if item.length != target { item.length = target }
        }
    }

    private func applySeparatorAppearances() {
        let s = FeatureStrings.menuBarManager(L10n.shared.language)
        let specs: [(NSStatusItem?, Bool, String, String)] = [
            (hiddenSeparatorItem, isHiddenSectionExpanded, "line.diagonal", s.sectionHidden),
            (alwaysHiddenSeparatorItem, isAlwaysHiddenSectionExpanded, "ellipsis", s.sectionAlwaysHidden),
        ]
        for (item, stateExpanded, _, label) in specs {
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
        if ev?.type == .rightMouseUp || ev?.modifierFlags.contains(.control) == true { presentToggleContextMenu(); return }
        if ev?.modifierFlags.contains(.option) == true && alwaysHiddenEnabled { toggleAlwaysHiddenSection(); return }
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
        add(s.resetControlPositionsButton, #selector(menuResetDividers))
        add(s.menuOpenSettings, #selector(menuOpenSettings))

        toggleItem.menu = menu
        toggleItem.button?.performClick(nil)
        DispatchQueue.main.async { [weak self] in self?.toggleItem?.menu = nil }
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
        guard isActive && (showOnHoverEnabled || showOnScrollEnabled || isAnySectionExpanded) else {
            removeGlobalEventMonitor(); return
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .scrollWheel, .leftMouseDown, .rightMouseDown]
        let forward: (NSEvent) -> Void = { [weak self] event in
            let type = event.type, dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            Task { @MainActor [weak self] in self?.handleGlobalEvent(type: type, dx: dx, dy: dy) }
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
        guard isActive, let screen = activeMenuBarScreen() else { return }
        let sf = cgScreenFrame(for: screen), barH = menuBarHeight(on: screen)
        let mouseAppKit = NSEvent.mouseLocation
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
        if showOnHoverEnabled && !isHiddenSectionExpanded && inMenuBar {
            refreshLeftMenuMaxXIfStale(screenMinX: sf.minX, screenMaxX: sf.maxX)
            let rightMinX = controlFrameCG(for: toggleItem, on: screen)?.minX ?? (sf.maxX - 220)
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

        guard isAnySectionExpanded else { cancelAutoRehideTimers(); return }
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
        guard isActive, isAnySectionExpanded else { cancelAutoRehideTimers(); return }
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
                let barH = self.activeMenuBarScreen().map { self.menuBarHeight(on: $0) } ?? 30
                let topY = self.activeMenuBarScreen().map { self.cgScreenFrame(for: $0).minY } ?? 0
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
            let barH = activeMenuBarScreen().map { menuBarHeight(on: $0) } ?? 30
            let topY = activeMenuBarScreen().map { cgScreenFrame(for: $0).minY } ?? 0
            if !Self.hasAnyOpenPopupMenu(menuBarHeight: barH, menuBarTopCG: topY) { hideAllSections() }
        }
        if #available(macOS 27, *), isActive, !isHiddenSectionExpanded, let screen = activeMenuBarScreen(preferControlScreen: true) {
            let sf = cgScreenFrame(for: screen)
            refreshLeftMenuMaxXIfStale(screenMinX: sf.minX, screenMaxX: sf.maxX, reapplySpacers: true)
        }
    }

    // MARK: - Geometry & Menu Bar Helpers

    private func macOS27LeftBoundaryCG(on screen: NSScreen?) -> CGFloat {
        guard let screen else { return 380 }
        let sf = cgScreenFrame(for: screen)
        let menuEnd = max(cachedLeftMenuMaxX, sf.minX + 360)
        if let notch = notchRectCG(on: screen) { return max(menuEnd, notch.maxX + 8) }
        return menuEnd + 24
    }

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

    private func refreshLeftMenuMaxXIfStale(screenMinX: CGFloat, screenMaxX: CGFloat, reapplySpacers: Bool = false) {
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
                let changed = abs(self.cachedLeftMenuMaxX - measured) >= 24
                if self.cachedLeftMenuScreenMinX == screenMinX { self.cachedLeftMenuMaxX = measured }
                self.isMeasuringLeftMenu = false
                if reapplySpacers && changed && self.isActive && !self.isHiddenSectionExpanded {
                    self.applySeparatorLengths()
                }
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
