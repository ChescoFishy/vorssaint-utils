// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation

/// Runtime coordinator for Vorssaint's Menu Bar Manager.
///
/// Owns the control `NSStatusItem`s (toggle, hidden separator, optional always-hidden separator),
/// coordinates inline expansion and the floating secondary bar, executes serialized `Cmd+Drag`
/// moves and click forwarding, manages hover/scroll triggers and auto-rehide, registers global
/// shortcuts, and writes system menu bar spacing preferences.
@MainActor
final class MenuBarManagerService: ObservableObject {
    nonisolated static let shared: MenuBarManagerService = {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { MenuBarManagerService() }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { MenuBarManagerService() }
        }
    }()

    // MARK: - Published State

    @Published private(set) var isActive: Bool = false
    @Published private(set) var isHiddenSectionExpanded: Bool = false
    @Published private(set) var isAlwaysHiddenSectionExpanded: Bool = false
    @Published private(set) var isSecondaryBarVisible: Bool = false
    @Published private(set) var secondaryBarSection: MenuBarSectionID = .hidden
    @Published private(set) var layout: MenuBarLayoutState = .empty
    @Published private(set) var itemImages: [String: NSImage] = [:]
    @Published private(set) var isRefreshing: Bool = false
    @Published private(set) var isMovingItem: Bool = false
    @Published private(set) var statusMessage: String? = nil
    @Published private(set) var lastErrorMessage: String? = nil
    @Published private(set) var canUndo: Bool = false
    @Published private(set) var canRedo: Bool = false
    @Published private(set) var conflictingManagerName: String? = nil
    @Published private(set) var currentItemSpacing: Int? = nil
    @Published private(set) var allowanceState: MenuBarAllowanceSupport.Allowance = .unknown

    // MARK: - Control Status Items

    private var toggleItem: NSStatusItem?
    private var hiddenSeparatorItem: NSStatusItem?
    private var alwaysHiddenSeparatorItem: NSStatusItem?

    // MARK: - Dependencies & State

    private let mover = MenuBarItemMover()
    private var moveHistory = MenuBarMoveHistory(maxDepth: 30)

    private let toggleHiddenHotkey = QuickToolHotkey(id: 84)
    private let toggleAlwaysHiddenHotkey = QuickToolHotkey(id: 85)
    private let searchHotkey = QuickToolHotkey(id: 86)
    private let layoutEditorHotkey = QuickToolHotkey(id: 87)

    private var defaultsObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?
    private var languageCancellable: AnyCancellable?
    private var globalEventMonitor: Any?
    private var localEventMonitor: Any?

    private var refreshTask: Task<Void, Never>?
    private var delayedRefreshTask: Task<Void, Never>?
    private var triggerTask: Task<Void, Never>?
    private var moveTask: Task<Void, Never>?
    private var popupRestoreTask: Task<Void, Never>?
    private var activeMoveToken: UUID?

    private var hoverDwellTimer: Timer?
    private var smartLeaveRehideTimer: Timer?
    private var timedRehideTimer: Timer?
    private var popupWatchTimer: Timer?
    private var popupWatchContext: PopupWatchContext?

    private static let popupWatchMaxDuration: TimeInterval = 60.0

    private var lastScrollTriggerUptime: TimeInterval = 0
    private var cachedLeftMenuMaxX: CGFloat = 360
    private var cachedLeftMenuScreenMinX: CGFloat? = nil
    private var lastLeftMenuMeasureUptime: TimeInterval = 0
    private var isMeasuringLeftMenu = false
    private var isWritingInternalDefaults = false
    private var syncScheduled = false

    private struct PopupWatchContext {
        let targetPID: pid_t
        let baselineWindowIDs: Set<CGWindowID>
        let menuBarHeight: CGFloat
        let startedAt: TimeInterval
        let restoreHiddenExpanded: Bool
        let restoreAlwaysHiddenExpanded: Bool
        let tempMovedItemID: String?
        let tempMovedWindowID: CGWindowID
        let tempRestoreDestination: MenuBarMoveDestination?
    }

    private enum MoveHistoryMode {
        case record
        case undoRedo
    }

    // MARK: - Preference Accessors

    private var defaults: UserDefaults { .standard }

    private var featureEnabledInPreferences: Bool {
        AppFeature.menuBarManager.isAvailable && defaults.bool(forKey: DefaultsKey.menuBarManagerEnabled)
    }

    private var alwaysHiddenEnabled: Bool {
        defaults.bool(forKey: DefaultsKey.menuBarAlwaysHiddenEnabled)
    }

    private var toggleIconStyle: MenuBarToggleIconStyle {
        let raw = defaults.string(forKey: DefaultsKey.menuBarToggleIconStyle) ?? ""
        return MenuBarToggleIconStyle(rawValue: raw) ?? .chevron
    }

    private var secondaryBarMode: MenuBarSecondaryBarMode {
        let raw = defaults.string(forKey: DefaultsKey.menuBarSecondaryBarMode) ?? ""
        return MenuBarSecondaryBarMode(rawValue: raw) ?? .automatic
    }

    private var showOnHoverEnabled: Bool {
        defaults.bool(forKey: DefaultsKey.menuBarShowOnHover)
    }

    private var hoverDelaySeconds: Double {
        let stored = defaults.object(forKey: DefaultsKey.menuBarHoverDelay) as? Double
            ?? MenuBarManagerSupport.defaultHoverDelay
        return MenuBarManagerSupport.clampHoverDelay(stored)
    }

    private var showOnScrollEnabled: Bool {
        defaults.bool(forKey: DefaultsKey.menuBarShowOnScroll)
    }

    private var rehideStrategy: MenuBarRehideStrategy {
        let raw = defaults.string(forKey: DefaultsKey.menuBarRehideStrategy) ?? ""
        return MenuBarRehideStrategy(rawValue: raw) ?? .smart
    }

    private var rehideDelaySeconds: Double {
        let stored = defaults.object(forKey: DefaultsKey.menuBarRehideDelay) as? Double
            ?? MenuBarManagerSupport.defaultRehideDelay
        return MenuBarManagerSupport.clampRehideDelay(stored)
    }

    private var isAnySectionVisible: Bool {
        isHiddenSectionExpanded || isAlwaysHiddenSectionExpanded || isSecondaryBarVisible
    }

    // MARK: - Initialization

    private init() {
        refreshEnvironmentStatus()
        configureHotkeys()
    }

    /// Refreshes macOS 27 allowance state, running conflicting menu bar manager detection,
    /// and system menu bar item spacing for Settings UI and runtime status checks.
    func refreshEnvironmentStatus() {
        allowanceState = MenuBarAllowanceSupport.currentAllowance()
        conflictingManagerName = Self.detectRunningConflictingManager()
        currentItemSpacing = Self.readSystemItemSpacing()
    }

    private func configureHotkeys() {
        toggleHiddenHotkey.onPress = { [weak self] in
            Task { @MainActor [weak self] in
                self?.toggleHiddenSection()
            }
        }
        toggleAlwaysHiddenHotkey.onPress = { [weak self] in
            Task { @MainActor [weak self] in
                self?.toggleAlwaysHiddenSection()
            }
        }
        searchHotkey.onPress = { [weak self] in
            Task { @MainActor [weak self] in
                self?.openSearchPanel()
            }
        }
        layoutEditorHotkey.onPress = { [weak self] in
            Task { @MainActor [weak self] in
                self?.openLayoutOrganizer()
            }
        }
    }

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
            let workspaceCenter = NSWorkspace.shared.notificationCenter
            workspaceObservers.append(
                workspaceCenter.addObserver(
                    forName: NSWorkspace.didLaunchApplicationNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleRunningAppsChanged()
                    }
                }
            )
            workspaceObservers.append(
                workspaceCenter.addObserver(
                    forName: NSWorkspace.didTerminateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleRunningAppsChanged()
                    }
                }
            )
            workspaceObservers.append(
                workspaceCenter.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] notification in
                    let activatedApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    let activatedPID = activatedApp?.processIdentifier
                    Task { @MainActor [weak self] in
                        self?.handleApplicationActivated(pid: activatedPID)
                    }
                }
            )
        }

        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isActive else { return }
                    if self.isSecondaryBarVisible {
                        self.closeSecondaryBar()
                    }
                    self.scheduleDelayedRefresh(delaySeconds: 0.2, captureIcons: true)
                }
            }
        }

        if languageCancellable == nil {
            languageCancellable = L10n.shared.$language
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self, self.isActive else { return }
                    self.updateToggleAppearance()
                    self.applySeparatorAppearances()
                }
        }
    }

    private func removeNotificationObservers() {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
            self.defaultsObserver = nil
        }
        if !workspaceObservers.isEmpty {
            let workspaceCenter = NSWorkspace.shared.notificationCenter
            for observer in workspaceObservers {
                workspaceCenter.removeObserver(observer)
            }
            workspaceObservers.removeAll()
        }
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        languageCancellable?.cancel()
        languageCancellable = nil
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

    // MARK: - Lifecycle & Synchronization

    nonisolated func syncWithPreferences() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                syncWithPreferencesOnMain()
            }
        } else {
            Task { @MainActor in
                self.syncWithPreferencesOnMain()
            }
        }
    }

    private func syncWithPreferencesOnMain() {
        guard !isWritingInternalDefaults else { return }

        let shouldBeActive = featureEnabledInPreferences
        refreshEnvironmentStatus()

        syncHotkeys(active: shouldBeActive)

        guard shouldBeActive else {
            if isActive
                || toggleItem != nil
                || hiddenSeparatorItem != nil
                || alwaysHiddenSeparatorItem != nil
                || defaultsObserver != nil
                || !workspaceObservers.isEmpty
                || screenObserver != nil
                || languageCancellable != nil
            {
                tearDownOnMain()
            } else {
                isActive = false
            }
            return
        }

        let wasActive = isActive
        isActive = true

        ensureNotificationObservers()
        ensureControlStatusItems()
        updateToggleAppearance()
        applySeparatorLengths()
        applySeparatorAppearances()
        updateGlobalEventMonitor()
        syncAutoRehideTimers()

        if !wasActive {
            scheduleDelayedRefresh(delaySeconds: 0.18, captureIcons: true)
        }
    }

    nonisolated func tearDown() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                tearDownOnMain()
            }
        } else {
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    tearDownOnMain()
                }
            }
        }
    }

    private func tearDownOnMain() {
        cancelAllTimers()
        refreshTask?.cancel()
        refreshTask = nil
        delayedRefreshTask?.cancel()
        delayedRefreshTask = nil
        triggerTask?.cancel()
        triggerTask = nil
        moveTask?.cancel()
        moveTask = nil
        popupRestoreTask?.cancel()
        popupRestoreTask = nil
        activeMoveToken = nil
        popupWatchContext = nil
        cachedLeftMenuScreenMinX = nil
        lastLeftMenuMeasureUptime = 0

        removeGlobalEventMonitor()
        removeNotificationObservers()
        unregisterAllHotkeys()

        MenuBarSecondaryBarController.shared.hide()
        MenuBarSearchPanelController.shared.hide()
        MenuBarLayoutOrganizerController.shared.hide()

        removeControlStatusItems()

        isActive = false
        isHiddenSectionExpanded = false
        isAlwaysHiddenSectionExpanded = false
        isSecondaryBarVisible = false
        isRefreshing = false
        isMovingItem = false
        statusMessage = nil
        lastErrorMessage = nil
    }

    nonisolated func isHidingStatusItems() -> Bool {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                isHidingStatusItemsOnMain()
            }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                isHidingStatusItemsOnMain()
            }
        }
    }

    private func isHidingStatusItemsOnMain() -> Bool {
        guard isActive else { return false }
        let hidingHidden = hiddenSeparatorItem != nil && !isHiddenSectionExpanded
        let hidingAlwaysHidden = alwaysHiddenEnabled && alwaysHiddenSeparatorItem != nil && !isAlwaysHiddenSectionExpanded
        return hidingHidden || hidingAlwaysHidden
    }

    nonisolated func temporarilyRevealForAppRecovery() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                temporarilyRevealForAppRecoveryOnMain()
            }
        } else {
            Task { @MainActor in
                self.temporarilyRevealForAppRecoveryOnMain()
            }
        }
    }

    private func temporarilyRevealForAppRecoveryOnMain() {
        guard isActive else { return }
        closeSecondaryBar()
        isHiddenSectionExpanded = true
        if alwaysHiddenEnabled {
            isAlwaysHiddenSectionExpanded = true
        }
        applySeparatorLengths()
        applySeparatorAppearances()
        updateToggleAppearance()
        updateGlobalEventMonitor()
        syncAutoRehideTimers()
    }

    // MARK: - Section Visibility & Secondary Bar

    func toggleHiddenSection() {
        guard isActive else { return }
        if isSecondaryBarVisible && secondaryBarSection == .hidden {
            closeSecondaryBar()
            return
        }
        if isHiddenSectionExpanded {
            hideAllSections()
            return
        }
        showSection(.hidden, forceInline: false)
    }

    func toggleAlwaysHiddenSection() {
        guard isActive, alwaysHiddenEnabled else { return }
        if isSecondaryBarVisible && secondaryBarSection == .alwaysHidden {
            closeSecondaryBar()
            return
        }
        if isAlwaysHiddenSectionExpanded {
            isAlwaysHiddenSectionExpanded = false
            applySeparatorLengths()
            applySeparatorAppearances()
            updateToggleAppearance()
            updateGlobalEventMonitor()
            syncAutoRehideTimers()
            return
        }
        showSection(.alwaysHidden, forceInline: false)
    }

    func showSection(_ section: MenuBarSectionID, forceInline: Bool = false) {
        guard isActive else { return }
        guard section != .visible else { return }
        if section == .alwaysHidden && !alwaysHiddenEnabled {
            return
        }

        cancelHoverDwellTimer()

        guard let screen = activeMenuBarScreen() else { return }
        let hasNotch = MenuBarItemDiscovery.hasNotch(on: screen)
        let useSecondary = !forceInline
            && MenuBarManagerSupport.shouldUseSecondaryBar(mode: secondaryBarMode, hasNotch: hasNotch)

        if useSecondary {
            // Keep inline separators collapsed while presenting the secondary bar so items
            // are not shown twice.
            if isHiddenSectionExpanded || isAlwaysHiddenSectionExpanded {
                isHiddenSectionExpanded = false
                isAlwaysHiddenSectionExpanded = false
                applySeparatorLengths()
                applySeparatorAppearances()
            }

            secondaryBarSection = section
            isSecondaryBarVisible = true
            let anchorMidX = toggleAnchorMidXAppKit(on: screen)

            if layout.allItems.isEmpty || layout.items(in: section).isEmpty {
                refreshItems(captureIcons: true)
            }

            MenuBarSecondaryBarController.shared.show(section: section, anchorMidX: anchorMidX, on: screen)
            updateToggleAppearance()
            updateGlobalEventMonitor()
            syncAutoRehideTimers()
            return
        }

        // Inline expansion inside the menu bar.
        if isSecondaryBarVisible {
            isSecondaryBarVisible = false
            MenuBarSecondaryBarController.shared.hide()
        }

        isHiddenSectionExpanded = true
        if section == .alwaysHidden {
            isAlwaysHiddenSectionExpanded = true
        }

        applySeparatorLengths()
        applySeparatorAppearances()
        updateToggleAppearance()
        updateGlobalEventMonitor()
        syncAutoRehideTimers()

        // Capture live icons while the revealed items are on screen.
        scheduleDelayedRefresh(delaySeconds: 0.12, captureIcons: true)
    }

    func hideAllSections() {
        cancelAutoRehideTimers()
        cancelPopupWatcher()

        if isSecondaryBarVisible {
            isSecondaryBarVisible = false
            MenuBarSecondaryBarController.shared.hide()
        }

        if isHiddenSectionExpanded || isAlwaysHiddenSectionExpanded {
            isHiddenSectionExpanded = false
            isAlwaysHiddenSectionExpanded = false
            applySeparatorLengths()
            applySeparatorAppearances()
        }

        updateToggleAppearance()
        updateGlobalEventMonitor()
    }

    func closeSecondaryBar() {
        let wasVisible = isSecondaryBarVisible
        isSecondaryBarVisible = false
        MenuBarSecondaryBarController.shared.hide()
        if wasVisible {
            updateToggleAppearance()
            updateGlobalEventMonitor()
            syncAutoRehideTimers()
        }
    }

    // MARK: - Discovery & Refresh

    func refreshItems(captureIcons: Bool = true) {
        guard let screen = activeMenuBarScreen(preferControlScreen: true) else { return }

        refreshTask?.cancel()
        isRefreshing = true

        let screenContext = MenuBarItemDiscovery.ScreenContext(screen: screen)
        let excludedIDs = controlWindowIDs()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let toggleFrame = controlFrameCG(for: toggleItem, screenContext: screenContext)
        let hiddenFrame = controlFrameCG(for: hiddenSeparatorItem, screenContext: screenContext)
        let alwaysHiddenFrame = alwaysHiddenEnabled
            ? controlFrameCG(for: alwaysHiddenSeparatorItem, screenContext: screenContext)
            : nil
        let alwaysHiddenOn = alwaysHiddenEnabled
        let previousSections = Dictionary(
            layout.allItems.map { ($0.id, $0.section) },
            uniquingKeysWith: { first, _ in first }
        )
        let existingIcons = itemImages

        refreshTask = Task { [weak self] in
            let rawWindows = await Task.detached(priority: .userInitiated) {
                MenuBarItemDiscovery.discoverRawWindows(
                    context: screenContext,
                    excludingWindowIDs: excludedIDs,
                    ownPID: ownPID
                )
            }.value

            guard !Task.isCancelled else { return }

            let classified = MenuBarManagerSupport.classifyItems(
                rawWindows,
                hiddenSeparatorFrame: hiddenFrame,
                alwaysHiddenSeparatorFrame: alwaysHiddenFrame,
                alwaysHiddenEnabled: alwaysHiddenOn,
                toggleFrame: toggleFrame,
                previousSections: previousSections,
                screenMinX: screenContext.cgScreenFrame.minX
            )

            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.layout = classified
                self.conflictingManagerName = Self.detectRunningConflictingManager()
                self.allowanceState = MenuBarAllowanceSupport.currentAllowance()
                if self.isActive && !classified.controlOrderValid {
                    self.applySeparatorLengths()
                    self.applySeparatorAppearances()
                }
                if !captureIcons {
                    self.isRefreshing = false
                }
            }

            guard captureIcons, !Task.isCancelled else { return }

            let updatedIcons = await MenuBarItemDiscovery.captureIcons(
                for: classified.allItems,
                existingCache: existingIcons
            )

            guard !Task.isCancelled else { return }

            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.mergeCapturedIcons(updatedIcons, currentItems: classified.allItems)
                self.isRefreshing = false
            }
        }
    }

    private func mergeCapturedIcons(_ updated: [String: NSImage], currentItems: [MenuBarItemSnapshot]) {
        var merged = itemImages
        for (key, image) in updated {
            merged[key] = image
        }
        // Keep cache bounded while preserving recently collapsed icons across refreshes.
        if merged.count > 120 {
            let activeIDs = Set(currentItems.map(\.id))
            for key in merged.keys where !activeIDs.contains(key) {
                merged.removeValue(forKey: key)
                if merged.count <= 96 { break }
            }
        }
        itemImages = merged
    }

    private func scheduleDelayedRefresh(delaySeconds: TimeInterval, captureIcons: Bool) {
        guard isActive else { return }
        delayedRefreshTask?.cancel()
        delayedRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.01, delaySeconds) * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isActive else { return }
            self.refreshItems(captureIcons: captureIcons)
        }
    }

    /// Runs a quick synchronous/off-main discovery pass without icon capture, used inside
    /// `moveItem` and `triggerItem` immediately after temporary inline expansion to obtain fresh on-screen bounds.
    private func discoverFreshLayoutNow() async -> (
        layout: MenuBarLayoutState,
        hiddenFrame: CGRect?,
        alwaysHiddenFrame: CGRect?
    )? {
        guard let screen = activeMenuBarScreen(preferControlScreen: true) else { return nil }
        let screenContext = MenuBarItemDiscovery.ScreenContext(screen: screen)
        let excludedIDs = controlWindowIDs()
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let toggleFrame = controlFrameCG(for: toggleItem, screenContext: screenContext)
        let hiddenFrame = controlFrameCG(for: hiddenSeparatorItem, screenContext: screenContext)
        let alwaysHiddenFrame = alwaysHiddenEnabled
            ? controlFrameCG(for: alwaysHiddenSeparatorItem, screenContext: screenContext)
            : nil
        let alwaysHiddenOn = alwaysHiddenEnabled
        let previousSections = Dictionary(
            layout.allItems.map { ($0.id, $0.section) },
            uniquingKeysWith: { first, _ in first }
        )

        let rawWindows = await Task.detached(priority: .userInitiated) {
            MenuBarItemDiscovery.discoverRawWindows(
                context: screenContext,
                excludingWindowIDs: excludedIDs,
                ownPID: ownPID
            )
        }.value

        let classified = MenuBarManagerSupport.classifyItems(
            rawWindows,
            hiddenSeparatorFrame: hiddenFrame,
            alwaysHiddenSeparatorFrame: alwaysHiddenFrame,
            alwaysHiddenEnabled: alwaysHiddenOn,
            toggleFrame: toggleFrame,
            previousSections: previousSections,
            screenMinX: screenContext.cgScreenFrame.minX
        )
        return (classified, hiddenFrame, alwaysHiddenFrame)
    }

    // MARK: - Programmatic Moving & Undo / Redo

    func moveItem(_ itemID: String, to destination: MenuBarMoveDestination) {
        guard let item = layout.item(withID: itemID) else { return }
        moveItem(item, to: destination)
    }

    func moveItem(_ item: MenuBarItemSnapshot, to destination: MenuBarMoveDestination) {
        performMove(item: item, to: destination, historyMode: .record)
    }

    func undoLastMove() {
        guard !isMovingItem else { return }
        guard let record = moveHistory.popUndo() else { return }
        syncUndoRedoFlags()
        guard let item = layout.item(withID: record.itemID) else {
            refreshItems(captureIcons: false)
            return
        }
        performMove(item: item, to: record.inverseDestination, historyMode: .undoRedo)
    }

    func redoLastMove() {
        guard !isMovingItem else { return }
        guard let record = moveHistory.popRedo() else { return }
        syncUndoRedoFlags()
        guard let item = layout.item(withID: record.itemID) else {
            refreshItems(captureIcons: false)
            return
        }
        performMove(item: item, to: record.appliedDestination, historyMode: .undoRedo)
    }

    private func performMove(
        item: MenuBarItemSnapshot,
        to destination: MenuBarMoveDestination,
        historyMode: MoveHistoryMode
    ) {
        guard !isMovingItem else { return }
        let strings = FeatureStrings.menuBarManager(L10n.shared.language)

        guard AXIsProcessTrusted() else {
            lastErrorMessage = strings.accessibilityRequiredToMove
            return
        }
        guard item.isMovable else {
            lastErrorMessage = String(format: strings.moveFailedFormat, item.displayName)
            return
        }

        let previousSection = item.section
        let neighbors = layout.neighbors(of: item.id)

        let token = UUID()
        activeMoveToken = token
        isMovingItem = true
        lastErrorMessage = nil
        statusMessage = String(format: strings.movingItemFormat, item.displayName)

        let wasHiddenExpanded = isHiddenSectionExpanded
        let wasAlwaysHiddenExpanded = isAlwaysHiddenSectionExpanded
        let needsExpandHidden = needsSectionExpanded(.hidden, source: previousSection, destination: destination)
        let needsExpandAlwaysHidden = alwaysHiddenEnabled
            && needsSectionExpanded(.alwaysHidden, source: previousSection, destination: destination)

        moveTask?.cancel()
        moveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.activeMoveToken == token {
                    self.activeMoveToken = nil
                    self.statusMessage = nil
                    self.isMovingItem = false
                    if self.isActive {
                        self.isHiddenSectionExpanded = wasHiddenExpanded
                        self.isAlwaysHiddenSectionExpanded = wasAlwaysHiddenExpanded && self.alwaysHiddenEnabled
                        self.applySeparatorLengths()
                        self.applySeparatorAppearances()
                        self.updateToggleAppearance()
                    }
                }
            }

            guard !Task.isCancelled, self.isActive else { return }

            var expandedTemporarily = false
            if needsExpandHidden && !self.isHiddenSectionExpanded {
                self.isHiddenSectionExpanded = true
                expandedTemporarily = true
            }
            if needsExpandAlwaysHidden && !self.isAlwaysHiddenSectionExpanded {
                self.isHiddenSectionExpanded = true
                self.isAlwaysHiddenSectionExpanded = true
                expandedTemporarily = true
            }

            if expandedTemporarily {
                self.applySeparatorLengths()
                self.applySeparatorAppearances()
                try? await Task.sleep(nanoseconds: 70_000_000)
            }

            guard !Task.isCancelled, self.isActive else { return }

            guard let fresh = await self.discoverFreshLayoutNow() else {
                guard !Task.isCancelled, self.isActive else { return }
                self.lastErrorMessage = String(format: strings.moveFailedFormat, item.displayName)
                return
            }

            guard !Task.isCancelled, self.isActive else { return }

            guard let targetPoint = MenuBarManagerSupport.moveTargetPoint(
                for: destination,
                layout: fresh.layout,
                hiddenSeparatorFrame: fresh.hiddenFrame,
                alwaysHiddenSeparatorFrame: fresh.alwaysHiddenFrame
            ) else {
                self.lastErrorMessage = String(format: strings.moveFailedFormat, item.displayName)
                return
            }

            let freshItem = fresh.layout.item(withID: item.id) ?? item
            let outcome = await self.mover.moveItem(
                windowID: freshItem.windowID,
                from: freshItem.frame,
                to: targetPoint
            )

            guard !Task.isCancelled, self.isActive else { return }

            switch outcome {
            case .moved:
                if case .record = historyMode {
                    let record = MenuBarMoveRecord(
                        itemID: item.id,
                        previousSection: previousSection,
                        previousRightNeighborID: neighbors.right?.id,
                        previousLeftNeighborID: neighbors.left?.id,
                        appliedDestination: destination
                    )
                    self.moveHistory.record(record)
                    self.syncUndoRedoFlags()
                }
                self.lastErrorMessage = nil

            case .accessibilityRequired:
                self.lastErrorMessage = strings.accessibilityRequiredToMove

            case .immovableOrUnchanged, .itemNotFound:
                self.lastErrorMessage = String(format: strings.moveFailedFormat, item.displayName)
            }

            self.scheduleDelayedRefresh(delaySeconds: 0.08, captureIcons: true)
        }
    }

    private func needsSectionExpanded(
        _ section: MenuBarSectionID,
        source: MenuBarSectionID,
        destination: MenuBarMoveDestination
    ) -> Bool {
        let destinationSection: MenuBarSectionID?
        switch destination {
        case .intoSection(let targetSection, _):
            destinationSection = targetSection
        case .leftOf(let targetID), .rightOf(let targetID):
            destinationSection = layout.section(forItemID: targetID)
        }

        switch section {
        case .hidden:
            return source != .visible || destinationSection != .visible
        case .alwaysHidden:
            return source == .alwaysHidden || destinationSection == .alwaysHidden
        case .visible:
            return false
        }
    }

    private func syncUndoRedoFlags() {
        canUndo = moveHistory.canUndo
        canRedo = moveHistory.canRedo
    }

    // MARK: - Click Forwarding

    func triggerItem(_ item: MenuBarItemSnapshot, rightClick: Bool = false) {
        closeSearchPanel()
        closeSecondaryBar()
        cancelPopupWatcher()

        let strings = FeatureStrings.menuBarManager(L10n.shared.language)
        guard AXIsProcessTrusted() else {
            lastErrorMessage = strings.accessibilityRequiredToMove
            return
        }

        triggerTask?.cancel()
        triggerTask = Task { @MainActor [weak self] in
            guard let self, self.isActive else { return }

            // Direct click when the item is already visible on-screen.
            if item.section == .visible && item.isOnScreen {
                var resolvedFrame: CGRect? = item.windowID != 0
                    ? MenuBarItemDiscovery.liveFrame(forWindowID: item.windowID)
                    : nil
                if resolvedFrame == nil {
                    if let fresh = await self.discoverFreshLayoutNow(),
                       let refreshed = fresh.layout.item(withID: item.id),
                       refreshed.isOnScreen,
                       !refreshed.frame.isEmpty
                    {
                        resolvedFrame = refreshed.frame
                    }
                }
                guard !Task.isCancelled, self.isActive, let clickFrame = resolvedFrame, !clickFrame.isEmpty else {
                    return
                }
                let clickPt = CGPoint(x: clickFrame.midX, y: clickFrame.midY)
                _ = await self.mover.clickPoint(clickPt, rightClick: rightClick)
                return
            }

            // Avoid racing with an active item move while temporarily expanding/moving.
            guard !self.isMovingItem else { return }

            // Temporarily expand hidden / always-hidden inline to expose the item.
            let wasHiddenExpanded = self.isHiddenSectionExpanded
            let wasAlwaysHiddenExpanded = self.isAlwaysHiddenSectionExpanded
            let needsAlwaysHidden = item.section == .alwaysHidden && self.alwaysHiddenEnabled

            var handedOffToWatcher = false
            var tempMovedInfo: (itemID: String, windowID: CGWindowID, restoreDestination: MenuBarMoveDestination)? = nil
            var tempMoveToken: UUID? = nil

            defer {
                if let token = tempMoveToken, self.activeMoveToken == token {
                    self.activeMoveToken = nil
                    self.isMovingItem = false
                }
                if !handedOffToWatcher {
                    if let moved = tempMovedInfo {
                        self.scheduleTempMoveRestore(
                            itemID: moved.itemID,
                            windowID: moved.windowID,
                            restoreDestination: moved.restoreDestination,
                            restoreHiddenExpanded: wasHiddenExpanded,
                            restoreAlwaysHiddenExpanded: wasAlwaysHiddenExpanded
                        )
                    } else if self.isActive {
                        self.restoreExpansionState(
                            hidden: wasHiddenExpanded,
                            alwaysHidden: wasAlwaysHiddenExpanded
                        )
                    }
                }
            }

            self.isHiddenSectionExpanded = true
            if needsAlwaysHidden {
                self.isAlwaysHiddenSectionExpanded = true
            }
            self.applySeparatorLengths()
            self.applySeparatorAppearances()
            self.updateToggleAppearance()

            try? await Task.sleep(nanoseconds: 65_000_000)
            guard !Task.isCancelled, self.isActive else { return }

            guard let screen = self.activeMenuBarScreen(preferControlScreen: true) else {
                return
            }
            let screenContext = MenuBarItemDiscovery.ScreenContext(screen: screen)

            var resolvedItem = item
            var resolvedFrame: CGRect? = item.windowID != 0
                ? MenuBarItemDiscovery.liveFrame(forWindowID: item.windowID)
                : nil
            if resolvedFrame == nil {
                if let fresh = await self.discoverFreshLayoutNow(),
                   let refreshed = fresh.layout.item(withID: item.id),
                   !refreshed.frame.isEmpty
                {
                    resolvedItem = refreshed
                    resolvedFrame = refreshed.frame
                }
            }
            guard !Task.isCancelled, self.isActive, let liveFrame = resolvedFrame, !liveFrame.isEmpty else {
                return
            }

            let isWithinScreen = liveFrame.minX >= screenContext.cgScreenFrame.minX
                && liveFrame.maxX <= screenContext.cgScreenFrame.maxX
            let isObscuredByNotch = screenContext.notchRectCG?.intersects(liveFrame) == true

            if isWithinScreen && !isObscuredByNotch && liveFrame.width > 0 {
                let baselineWindowIDs = MenuBarItemMover.onScreenWindowIDs(forPID: resolvedItem.ownerPID)
                let clickPt = CGPoint(x: liveFrame.midX, y: liveFrame.midY)
                _ = await self.mover.clickPoint(clickPt, rightClick: rightClick)
                guard !Task.isCancelled, self.isActive else { return }

                if !wasHiddenExpanded || (needsAlwaysHidden && !wasAlwaysHiddenExpanded) {
                    self.startPopupDismissalWatcher(
                        PopupWatchContext(
                            targetPID: resolvedItem.ownerPID,
                            baselineWindowIDs: baselineWindowIDs,
                            menuBarHeight: screenContext.menuBarHeight,
                            startedAt: ProcessInfo.processInfo.systemUptime,
                            restoreHiddenExpanded: wasHiddenExpanded,
                            restoreAlwaysHiddenExpanded: wasAlwaysHiddenExpanded,
                            tempMovedItemID: nil,
                            tempMovedWindowID: 0,
                            tempRestoreDestination: nil
                        )
                    )
                    handedOffToWatcher = true
                }
                return
            }

            // Fallback for notched displays where the item is still pushed off-screen or behind
            // the notch even after inline expansion: temporarily move it to the left edge of
            // `.visible`, click it, then restore it once its popup menu closes.
            guard resolvedItem.isMovable,
                  !self.isMovingItem,
                  let hiddenFrame = self.controlFrameCG(for: self.hiddenSeparatorItem, screenContext: screenContext)
            else {
                return
            }

            let neighbors = self.layout.neighbors(of: resolvedItem.id)
            let restoreDestination: MenuBarMoveDestination
            if let right = neighbors.right {
                restoreDestination = .leftOf(itemID: right.id)
            } else if let left = neighbors.left {
                restoreDestination = .rightOf(itemID: left.id)
            } else {
                restoreDestination = .intoSection(resolvedItem.section, atStart: false)
            }

            let moveToken = UUID()
            self.activeMoveToken = moveToken
            self.isMovingItem = true
            tempMoveToken = moveToken

            let tempTarget = CGPoint(x: hiddenFrame.maxX + 4, y: hiddenFrame.midY)
            let moveOutcome = await self.mover.moveItem(
                windowID: resolvedItem.windowID,
                from: liveFrame,
                to: tempTarget
            )

            guard moveOutcome == .moved else {
                return
            }

            tempMovedInfo = (resolvedItem.id, resolvedItem.windowID, restoreDestination)

            try? await Task.sleep(nanoseconds: 45_000_000)
            guard !Task.isCancelled, self.isActive else { return }

            var resolvedClickFrame: CGRect? = resolvedItem.windowID != 0
                ? MenuBarItemDiscovery.liveFrame(forWindowID: resolvedItem.windowID)
                : nil
            if resolvedClickFrame == nil {
                if let freshAfterMove = await self.discoverFreshLayoutNow(),
                   let refreshedAfterMove = freshAfterMove.layout.item(withID: resolvedItem.id),
                   refreshedAfterMove.isOnScreen,
                   !refreshedAfterMove.frame.isEmpty
                {
                    resolvedItem = refreshedAfterMove
                    resolvedClickFrame = refreshedAfterMove.frame
                }
            }

            guard !Task.isCancelled,
                  self.isActive,
                  let clickFrame = resolvedClickFrame,
                  !clickFrame.isEmpty,
                  clickFrame.minX >= screenContext.cgScreenFrame.minX,
                  clickFrame.maxX <= screenContext.cgScreenFrame.maxX,
                  screenContext.notchRectCG?.intersects(clickFrame) != true
            else {
                return
            }

            let baselineWindowIDs = MenuBarItemMover.onScreenWindowIDs(forPID: resolvedItem.ownerPID)
            _ = await self.mover.clickPoint(CGPoint(x: clickFrame.midX, y: clickFrame.midY), rightClick: rightClick)
            guard !Task.isCancelled, self.isActive else { return }

            self.startPopupDismissalWatcher(
                PopupWatchContext(
                    targetPID: resolvedItem.ownerPID,
                    baselineWindowIDs: baselineWindowIDs,
                    menuBarHeight: screenContext.menuBarHeight,
                    startedAt: ProcessInfo.processInfo.systemUptime,
                    restoreHiddenExpanded: wasHiddenExpanded,
                    restoreAlwaysHiddenExpanded: wasAlwaysHiddenExpanded,
                    tempMovedItemID: resolvedItem.id,
                    tempMovedWindowID: resolvedItem.windowID,
                    tempRestoreDestination: restoreDestination
                )
            )
            handedOffToWatcher = true
        }
    }

    private func startPopupDismissalWatcher(_ context: PopupWatchContext) {
        cancelPopupWatcher()
        popupWatchContext = context
        updateGlobalEventMonitor()

        let timer = Timer(timeInterval: 0.18, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPopupWatcher()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        popupWatchTimer = timer
    }

    private func pollPopupWatcher() {
        guard let context = popupWatchContext else {
            cancelPopupWatcher()
            return
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - context.startedAt
        // Hard timeout so a lingering helper window can never keep sections expanded forever.
        if elapsed >= Self.popupWatchMaxDuration {
            finishPopupWatcher(context)
            return
        }
        // Grace delay so the target status item has time to open its menu or popover.
        guard elapsed >= 0.4 else { return }

        if MenuBarItemMover.hasOpenMenuOrPopover(
            forPID: context.targetPID,
            baselineWindowIDs: context.baselineWindowIDs,
            menuBarHeight: context.menuBarHeight
        ) {
            return
        }

        // Also bail out safely if the menu never opened or was closed.
        finishPopupWatcher(context)
    }

    private func finishPopupWatcher(_ context: PopupWatchContext) {
        cancelPopupWatcher()

        if let restoreDestination = context.tempRestoreDestination,
           let itemID = context.tempMovedItemID
        {
            scheduleTempMoveRestore(
                itemID: itemID,
                windowID: context.tempMovedWindowID,
                restoreDestination: restoreDestination,
                restoreHiddenExpanded: context.restoreHiddenExpanded,
                restoreAlwaysHiddenExpanded: context.restoreAlwaysHiddenExpanded
            )
        } else {
            restoreExpansionState(
                hidden: context.restoreHiddenExpanded,
                alwaysHidden: context.restoreAlwaysHiddenExpanded
            )
        }
    }

    private func scheduleTempMoveRestore(
        itemID: String,
        windowID: CGWindowID,
        restoreDestination: MenuBarMoveDestination,
        restoreHiddenExpanded: Bool,
        restoreAlwaysHiddenExpanded: Bool
    ) {
        guard isActive else { return }
        popupRestoreTask?.cancel()
        popupRestoreTask = Task { @MainActor [weak self] in
            guard let self, self.isActive, !Task.isCancelled else { return }

            let token = UUID()
            let acquiredMoveLock = !self.isMovingItem
            if acquiredMoveLock {
                self.activeMoveToken = token
                self.isMovingItem = true
            }
            defer {
                if acquiredMoveLock && self.activeMoveToken == token {
                    self.activeMoveToken = nil
                    self.isMovingItem = false
                }
            }

            if acquiredMoveLock,
               let fresh = await self.discoverFreshLayoutNow(),
               !Task.isCancelled,
               self.isActive,
               let targetPoint = MenuBarManagerSupport.moveTargetPoint(
                   for: restoreDestination,
                   layout: fresh.layout,
                   hiddenSeparatorFrame: fresh.hiddenFrame,
                   alwaysHiddenSeparatorFrame: fresh.alwaysHiddenFrame
               )
            {
                let refreshedItem = fresh.layout.item(withID: itemID)
                let effectiveWindowID = windowID != 0 ? windowID : (refreshedItem?.windowID ?? 0)
                let startFrame = (effectiveWindowID != 0
                    ? MenuBarItemDiscovery.liveFrame(forWindowID: effectiveWindowID)
                    : nil)
                    ?? refreshedItem?.frame
                    ?? .zero
                if !startFrame.isEmpty {
                    _ = await self.mover.moveItem(
                        windowID: effectiveWindowID,
                        from: startFrame,
                        to: targetPoint
                    )
                }
            }

            guard !Task.isCancelled, self.isActive else { return }
            self.restoreExpansionState(
                hidden: restoreHiddenExpanded,
                alwaysHidden: restoreAlwaysHiddenExpanded
            )
            self.scheduleDelayedRefresh(delaySeconds: 0.1, captureIcons: false)
        }
    }

    private func restoreExpansionState(hidden: Bool, alwaysHidden: Bool) {
        guard isActive else { return }
        isHiddenSectionExpanded = hidden
        isAlwaysHiddenSectionExpanded = alwaysHidden && alwaysHiddenEnabled
        applySeparatorLengths()
        applySeparatorAppearances()
        updateToggleAppearance()
        updateGlobalEventMonitor()
        syncAutoRehideTimers()
    }

    private func cancelPopupWatcher() {
        popupWatchTimer?.invalidate()
        popupWatchTimer = nil
        popupWatchContext = nil
        popupRestoreTask?.cancel()
        popupRestoreTask = nil
    }

    // MARK: - Windows & Panels

    func openLayoutOrganizer() {
        closeSearchPanel()
        closeSecondaryBar()
        MenuBarLayoutOrganizerController.shared.show()
    }

    func openSearchPanel() {
        closeSecondaryBar()
        if MenuBarSearchPanelController.shared.isVisible {
            MenuBarSearchPanelController.shared.hide()
        } else {
            MenuBarSearchPanelController.shared.show()
        }
    }

    func closeSearchPanel() {
        MenuBarSearchPanelController.shared.hide()
    }

    // MARK: - Control Position Reset

    func resetControlPositions() {
        let wasActive = isActive
        closeSecondaryBar()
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

        // Recreate cleanly on the next run-loop turn so AppKit commits the removed slots first.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive else { return }
            self.ensureControlStatusItems()
            self.updateToggleAppearance()
            self.applySeparatorLengths()
            self.applySeparatorAppearances()
            self.updateGlobalEventMonitor()
            self.scheduleDelayedRefresh(delaySeconds: 0.2, captureIcons: true)
        }
    }

    // MARK: - System Menu Bar Item Spacing

    func setItemSpacing(_ spacing: Int) {
        let clamped = MenuBarManagerSupport.clampItemSpacing(spacing)
        let padding = max(2, clamped / 2)

        CFPreferencesSetValue(
            "NSStatusItemSpacing" as CFString,
            clamped as NSNumber,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        CFPreferencesSetValue(
            "NSStatusItemSelectionPadding" as CFString,
            padding as NSNumber,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        currentItemSpacing = clamped
    }

    func resetItemSpacing() {
        CFPreferencesSetValue(
            "NSStatusItemSpacing" as CFString,
            nil,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        CFPreferencesSetValue(
            "NSStatusItemSelectionPadding" as CFString,
            nil,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        CFPreferencesSynchronize(
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        )
        currentItemSpacing = nil
    }

    private static func readSystemItemSpacing() -> Int? {
        guard let raw = CFPreferencesCopyValue(
            "NSStatusItemSpacing" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesCurrentHost
        ) else {
            return nil
        }
        if let number = raw as? NSNumber {
            return number.intValue
        }
        if let string = raw as? String, let parsed = Int(string) {
            return parsed
        }
        return nil
    }

    // MARK: - Icon Lookup

    func icon(for item: MenuBarItemSnapshot) -> NSImage? {
        if let cached = itemImages[item.id] {
            return cached
        }
        return MenuBarItemDiscovery.fallbackAppIcon(
            forPID: item.ownerPID,
            bundleIdentifier: item.bundleIdentifier
        )
    }

    // MARK: - Control Status Items Setup

    private func ensureControlStatusItems() {
        seedPreferredPositionIfMissing(for: .toggle)
        seedPreferredPositionIfMissing(for: .hiddenSeparator)
        if alwaysHiddenEnabled {
            seedPreferredPositionIfMissing(for: .alwaysHiddenSeparator)
        }

        if toggleItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: MenuBarManagerSupport.toggleItemLength)
            item.autosaveName = MenuBarControlRole.toggle.autosaveName
            item.behavior = []
            item.isVisible = true
            if let button = item.button {
                button.target = self
                button.action = #selector(handleToggleClick(_:))
                button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            }
            toggleItem = item
        }

        if hiddenSeparatorItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: MenuBarManagerSupport.expandedSeparatorLength)
            item.autosaveName = MenuBarControlRole.hiddenSeparator.autosaveName
            item.behavior = []
            item.isVisible = true
            if let button = item.button {
                button.target = self
                button.action = #selector(handleHiddenSeparatorClick(_:))
                button.sendAction(on: [.leftMouseUp])
            }
            hiddenSeparatorItem = item
        }

        if alwaysHiddenEnabled {
            if alwaysHiddenSeparatorItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: MenuBarManagerSupport.expandedSeparatorLength)
                item.autosaveName = MenuBarControlRole.alwaysHiddenSeparator.autosaveName
                item.behavior = []
                item.isVisible = true
                if let button = item.button {
                    button.target = self
                    button.action = #selector(handleAlwaysHiddenSeparatorClick(_:))
                    button.sendAction(on: [.leftMouseUp])
                }
                alwaysHiddenSeparatorItem = item
            }
        } else {
            if let existing = alwaysHiddenSeparatorItem {
                NSStatusBar.system.removeStatusItem(existing)
                alwaysHiddenSeparatorItem = nil
            }
            isAlwaysHiddenSectionExpanded = false
            if isSecondaryBarVisible && secondaryBarSection == .alwaysHidden {
                closeSecondaryBar()
            }
        }
    }

    private func seedPreferredPositionIfMissing(for role: MenuBarControlRole) {
        guard defaults.object(forKey: role.preferredPositionKey) == nil else { return }
        isWritingInternalDefaults = true
        defaults.set(role.defaultPreferredPosition, forKey: role.preferredPositionKey)
        isWritingInternalDefaults = false
    }

    private func removeControlStatusItems() {
        if let toggleItem {
            NSStatusBar.system.removeStatusItem(toggleItem)
            self.toggleItem = nil
        }
        if let hiddenSeparatorItem {
            NSStatusBar.system.removeStatusItem(hiddenSeparatorItem)
            self.hiddenSeparatorItem = nil
        }
        if let alwaysHiddenSeparatorItem {
            NSStatusBar.system.removeStatusItem(alwaysHiddenSeparatorItem)
            self.alwaysHiddenSeparatorItem = nil
        }
    }

    private func updateToggleAppearance() {
        guard let button = toggleItem?.button else { return }
        let expanded = isHiddenSectionExpanded || isSecondaryBarVisible
        let symbolName = toggleIconStyle.symbolName(expanded: expanded)
        let strings = FeatureStrings.menuBarManager(L10n.shared.language)

        let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: strings.pageTitle)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        button.image = image
        button.imagePosition = .imageOnly
        button.toolTip = strings.pageTitle
        button.setAccessibilityLabel(strings.pageTitle)
    }

    private func applySeparatorLengths() {
        let canSafelyCollapse: Bool
        if let screen = activeMenuBarScreen(preferControlScreen: true) {
            let screenContext = MenuBarItemDiscovery.ScreenContext(screen: screen)
            let toggleFrame = controlFrameCG(for: toggleItem, screenContext: screenContext)
            let hiddenFrame = controlFrameCG(for: hiddenSeparatorItem, screenContext: screenContext)
            let alwaysHiddenFrame = alwaysHiddenEnabled
                ? controlFrameCG(for: alwaysHiddenSeparatorItem, screenContext: screenContext)
                : nil
            canSafelyCollapse = MenuBarManagerSupport.validateControlOrder(
                toggleFrame: toggleFrame,
                hiddenFrame: hiddenFrame,
                alwaysHiddenFrame: alwaysHiddenFrame,
                alwaysHiddenEnabled: alwaysHiddenEnabled
            )
        } else {
            canSafelyCollapse = true
        }

        if let hiddenSeparatorItem {
            let shouldCollapse = !isHiddenSectionExpanded && canSafelyCollapse
            let target = shouldCollapse
                ? MenuBarManagerSupport.collapsedSeparatorLength
                : MenuBarManagerSupport.expandedSeparatorLength
            if hiddenSeparatorItem.length != target {
                hiddenSeparatorItem.length = target
            }
        }
        if let alwaysHiddenSeparatorItem {
            let shouldCollapse = !isAlwaysHiddenSectionExpanded && canSafelyCollapse
            let target = shouldCollapse
                ? MenuBarManagerSupport.collapsedSeparatorLength
                : MenuBarManagerSupport.expandedSeparatorLength
            if alwaysHiddenSeparatorItem.length != target {
                alwaysHiddenSeparatorItem.length = target
            }
        }
    }

    private func applySeparatorAppearances() {
        let strings = FeatureStrings.menuBarManager(L10n.shared.language)
        let hiddenEffectivelyExpanded = isHiddenSectionExpanded
            || (hiddenSeparatorItem?.length ?? MenuBarManagerSupport.expandedSeparatorLength) < 2_000
        let alwaysHiddenEffectivelyExpanded = isAlwaysHiddenSectionExpanded
            || (alwaysHiddenSeparatorItem?.length ?? MenuBarManagerSupport.expandedSeparatorLength) < 2_000
        configureSeparatorButton(
            hiddenSeparatorItem?.button,
            expanded: hiddenEffectivelyExpanded,
            symbolName: "circle.fill",
            accessibilityLabel: strings.sectionHidden
        )
        configureSeparatorButton(
            alwaysHiddenSeparatorItem?.button,
            expanded: alwaysHiddenEffectivelyExpanded,
            symbolName: "ellipsis",
            accessibilityLabel: strings.sectionAlwaysHidden
        )
    }

    private func configureSeparatorButton(
        _ button: NSStatusBarButton?,
        expanded: Bool,
        symbolName: String,
        accessibilityLabel: String
    ) {
        guard let button else { return }
        // Collapsed 10,000pt separator windows must never intercept clicks, scrolls, or Cmd+Drags.
        button.window?.ignoresMouseEvents = !expanded
        if expanded {
            let config = NSImage.SymbolConfiguration(pointSize: 6.5, weight: .regular)
            let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityLabel)?
                .withSymbolConfiguration(config)
            image?.isTemplate = true
            button.image = image
            button.title = ""
            button.alphaValue = 0.45
            button.isEnabled = true
            button.setAccessibilityLabel(accessibilityLabel)
        } else {
            button.image = nil
            button.title = ""
            button.alphaValue = 1.0
            button.isEnabled = false
            button.appearsDisabled = false
            button.toolTip = nil
        }
    }

    // MARK: - Toggle & Separator Actions

    @objc private func handleToggleClick(_ sender: Any?) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.modifierFlags.contains(.control) == true)

        if isRightClick {
            presentToggleContextMenu()
            return
        }

        if event?.modifierFlags.contains(.option) == true && alwaysHiddenEnabled {
            toggleAlwaysHiddenSection()
            return
        }

        toggleHiddenSection()
    }

    @objc private func handleHiddenSeparatorClick(_ sender: Any?) {
        guard isHiddenSectionExpanded else { return }
        hideAllSections()
    }

    @objc private func handleAlwaysHiddenSeparatorClick(_ sender: Any?) {
        guard isAlwaysHiddenSectionExpanded else { return }
        toggleAlwaysHiddenSection()
    }

    private func presentToggleContextMenu() {
        guard let toggleItem else { return }
        let strings = FeatureStrings.menuBarManager(L10n.shared.language)
        let menu = NSMenu(title: strings.pageTitle)

        let hiddenVisible = isHiddenSectionExpanded || (isSecondaryBarVisible && secondaryBarSection == .hidden)
        let toggleHiddenItem = NSMenuItem(
            title: hiddenVisible ? strings.menuHideHidden : strings.menuShowHidden,
            action: #selector(menuToggleHidden),
            keyEquivalent: ""
        )
        toggleHiddenItem.target = self
        menu.addItem(toggleHiddenItem)

        if alwaysHiddenEnabled {
            let alwaysHiddenVisible = isAlwaysHiddenSectionExpanded
                || (isSecondaryBarVisible && secondaryBarSection == .alwaysHidden)
            let toggleAlwaysHiddenItem = NSMenuItem(
                title: alwaysHiddenVisible ? strings.menuHideAlwaysHidden : strings.menuShowAlwaysHidden,
                action: #selector(menuToggleAlwaysHidden),
                keyEquivalent: ""
            )
            toggleAlwaysHiddenItem.target = self
            menu.addItem(toggleAlwaysHiddenItem)
        }

        menu.addItem(.separator())

        let organizerItem = NSMenuItem(
            title: strings.menuOpenOrganizer,
            action: #selector(menuOpenOrganizer),
            keyEquivalent: ""
        )
        organizerItem.target = self
        menu.addItem(organizerItem)

        let searchItem = NSMenuItem(
            title: strings.menuSearchItems,
            action: #selector(menuOpenSearch),
            keyEquivalent: ""
        )
        searchItem.target = self
        menu.addItem(searchItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: strings.menuOpenSettings,
            action: #selector(menuOpenSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        toggleItem.menu = menu
        toggleItem.button?.performClick(nil)
        DispatchQueue.main.async { [weak self] in
            self?.toggleItem?.menu = nil
        }
    }

    @objc private func menuToggleHidden() {
        toggleHiddenSection()
    }

    @objc private func menuToggleAlwaysHidden() {
        toggleAlwaysHiddenSection()
    }

    @objc private func menuOpenOrganizer() {
        openLayoutOrganizer()
    }

    @objc private func menuOpenSearch() {
        openSearchPanel()
    }

    @objc private func menuOpenSettings() {
        SettingsRouter.shared.request(
            AppFeature.menuBarManager.settingsDestination,
            sidebarFeature: .menuBarManager
        )
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
    }

    // MARK: - Global Hotkeys

    private func syncHotkeys(active: Bool) {
        _ = toggleHiddenHotkey.sync(
            enabled: active && defaults.bool(forKey: DefaultsKey.menuBarToggleHiddenShortcutEnabled),
            shortcut: GlobalShortcutRole.menuBarToggleHidden.savedShortcut,
            storageKey: DefaultsKey.menuBarToggleHiddenShortcut
        )
        _ = toggleAlwaysHiddenHotkey.sync(
            enabled: active
                && alwaysHiddenEnabled
                && defaults.bool(forKey: DefaultsKey.menuBarToggleAlwaysHiddenShortcutEnabled),
            shortcut: GlobalShortcutRole.menuBarToggleAlwaysHidden.savedShortcut,
            storageKey: DefaultsKey.menuBarToggleAlwaysHiddenShortcut
        )
        _ = searchHotkey.sync(
            enabled: active && defaults.bool(forKey: DefaultsKey.menuBarSearchShortcutEnabled),
            shortcut: GlobalShortcutRole.menuBarSearch.savedShortcut,
            storageKey: DefaultsKey.menuBarSearchShortcut
        )
        _ = layoutEditorHotkey.sync(
            enabled: active && defaults.bool(forKey: DefaultsKey.menuBarLayoutEditorShortcutEnabled),
            shortcut: GlobalShortcutRole.menuBarLayoutEditor.savedShortcut,
            storageKey: DefaultsKey.menuBarLayoutEditorShortcut
        )
    }

    private func unregisterAllHotkeys() {
        toggleHiddenHotkey.unregister()
        toggleAlwaysHiddenHotkey.unregister()
        searchHotkey.unregister()
        layoutEditorHotkey.unregister()
    }

    // MARK: - Global Triggers (Hover, Scroll) & Auto-Rehide

    private func updateGlobalEventMonitor() {
        let needsMonitor = isActive && (
            showOnHoverEnabled
                || showOnScrollEnabled
                || isAnySectionVisible
                || popupWatchContext != nil
        )

        if !needsMonitor {
            removeGlobalEventMonitor()
            return
        }

        let mask: NSEvent.EventTypeMask = [.mouseMoved, .scrollWheel, .leftMouseDown, .rightMouseDown]

        if globalEventMonitor == nil {
            globalEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
                // Always ignore synthetic events generated by MenuBarItemMover.
                if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == MenuBarManagerSupport.syntheticEventTag {
                    return
                }
                let eventType = event.type
                let deltaX = event.scrollingDeltaX
                let deltaY = event.scrollingDeltaY
                Task { @MainActor [weak self] in
                    self?.handleGlobalEvent(type: eventType, scrollingDeltaX: deltaX, scrollingDeltaY: deltaY)
                }
            }
        }

        if localEventMonitor == nil {
            localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
                if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == MenuBarManagerSupport.syntheticEventTag {
                    return event
                }
                let eventType = event.type
                let deltaX = event.scrollingDeltaX
                let deltaY = event.scrollingDeltaY
                Task { @MainActor [weak self] in
                    self?.handleGlobalEvent(type: eventType, scrollingDeltaX: deltaX, scrollingDeltaY: deltaY)
                }
                return event
            }
        }
    }

    private func removeGlobalEventMonitor() {
        if let globalEventMonitor {
            NSEvent.removeMonitor(globalEventMonitor)
            self.globalEventMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    private func handleGlobalEvent(
        type: NSEvent.EventType,
        scrollingDeltaX: CGFloat,
        scrollingDeltaY: CGFloat
    ) {
        guard isActive, !isMovingItem else { return }
        guard let screen = activeMenuBarScreen() else { return }

        let mouseAppKit = NSEvent.mouseLocation
        let screenContext = MenuBarItemDiscovery.ScreenContext(screen: screen)
        let mouseCG = CGPoint(x: mouseAppKit.x, y: screenContext.primaryTop - mouseAppKit.y)

        let menuBarRectCG = CGRect(
            x: screenContext.cgScreenFrame.minX,
            y: screenContext.cgScreenFrame.minY,
            width: screenContext.cgScreenFrame.width,
            height: screenContext.menuBarHeight
        )
        let inMenuBar = menuBarRectCG.contains(mouseCG)
        let inSecondaryBar = isPointInsideSecondaryBar(mouseAppKit)

        switch type {
        case .mouseMoved:
            handleMouseMoved(
                mouseCG: mouseCG,
                inMenuBar: inMenuBar,
                inSecondaryBar: inSecondaryBar,
                screenContext: screenContext
            )

        case .scrollWheel:
            handleScrollWheel(
                inMenuBar: inMenuBar,
                deltaX: scrollingDeltaX,
                deltaY: scrollingDeltaY
            )

        case .leftMouseDown, .rightMouseDown:
            handleOutsideMouseDown(inMenuBar: inMenuBar, inSecondaryBar: inSecondaryBar)

        default:
            break
        }
    }

    private func handleMouseMoved(
        mouseCG: CGPoint,
        inMenuBar: Bool,
        inSecondaryBar: Bool,
        screenContext: MenuBarItemDiscovery.ScreenContext
    ) {
        // 1. Hover-to-reveal over empty menu bar space.
        if showOnHoverEnabled && !isHiddenSectionExpanded && !isSecondaryBarVisible {
            if inMenuBar {
                refreshLeftMenuMaxXIfStale(screenContext: screenContext)
                var occupiedFrames = layout.visible.map(\.frame)
                if let toggleFrame = controlFrameCG(for: toggleItem, screenContext: screenContext) {
                    occupiedFrames.append(toggleFrame)
                }

                let inEmptySpace = MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
                    mouseCG,
                    screenCGFrame: screenContext.cgScreenFrame,
                    menuBarHeight: screenContext.menuBarHeight,
                    occupiedItemFrames: occupiedFrames,
                    leftMenuMaxX: cachedLeftMenuMaxX,
                    notchRectCG: screenContext.notchRectCG
                )

                if inEmptySpace {
                    if hoverDwellTimer == nil {
                        let delay = hoverDelaySeconds
                        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                            Task { @MainActor [weak self] in
                                self?.hoverDwellTimer = nil
                                self?.showSection(.hidden, forceInline: false)
                            }
                        }
                        RunLoop.main.add(timer, forMode: .common)
                        hoverDwellTimer = timer
                    }
                } else {
                    cancelHoverDwellTimer()
                }
            } else {
                cancelHoverDwellTimer()
            }
        } else {
            cancelHoverDwellTimer()
        }

        // 2. Auto-rehide tracking when sections or secondary bar are open.
        guard isAnySectionVisible else {
            cancelAutoRehideTimers()
            return
        }

        if inMenuBar || inSecondaryBar {
            smartLeaveRehideTimer?.invalidate()
            smartLeaveRehideTimer = nil
            if rehideStrategy == .timed {
                restartTimedRehideTimer()
            }
        } else {
            switch rehideStrategy {
            case .smart:
                if smartLeaveRehideTimer == nil && popupWatchContext == nil {
                    let timer = Timer(timeInterval: 0.7, repeats: false) { [weak self] _ in
                        Task { @MainActor [weak self] in
                            self?.handleSmartLeaveTimerFired()
                        }
                    }
                    RunLoop.main.add(timer, forMode: .common)
                    smartLeaveRehideTimer = timer
                }
            case .timed:
                if timedRehideTimer == nil {
                    restartTimedRehideTimer()
                }
            case .manual:
                break
            }
        }
    }

    private func handleScrollWheel(inMenuBar: Bool, deltaX: CGFloat, deltaY: CGFloat) {
        guard showOnScrollEnabled, inMenuBar else { return }

        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastScrollTriggerUptime >= 0.25 else { return }

        let revealGesture = deltaY < -1.0 || deltaX < -1.0
        let hideGesture = deltaY > 1.0 || deltaX > 1.0

        if revealGesture {
            lastScrollTriggerUptime = now
            if !isHiddenSectionExpanded && !isSecondaryBarVisible {
                showSection(.hidden, forceInline: false)
            }
        } else if hideGesture {
            lastScrollTriggerUptime = now
            if isAnySectionVisible {
                hideAllSections()
            }
        }
    }

    private func handleOutsideMouseDown(inMenuBar: Bool, inSecondaryBar: Bool) {
        guard !inMenuBar && !inSecondaryBar else { return }

        if let context = popupWatchContext {
            let elapsed = ProcessInfo.processInfo.systemUptime - context.startedAt
            if elapsed >= 0.35
                && !MenuBarItemMover.hasOpenMenuOrPopover(
                    forPID: context.targetPID,
                    baselineWindowIDs: context.baselineWindowIDs,
                    menuBarHeight: context.menuBarHeight
                )
            {
                finishPopupWatcher(context)
            }
            return
        }

        guard isAnySectionVisible, rehideStrategy == .smart else { return }
        guard !hasAnyOpenMenuBarPopup() else { return }
        hideAllSections()
    }

    private func handleSmartLeaveTimerFired() {
        smartLeaveRehideTimer = nil
        guard isActive, isAnySectionVisible, rehideStrategy == .smart, popupWatchContext == nil else { return }
        guard !hasAnyOpenMenuBarPopup() else { return }

        if let screen = activeMenuBarScreen() {
            let mouseAppKit = NSEvent.mouseLocation
            let screenContext = MenuBarItemDiscovery.ScreenContext(screen: screen)
            let mouseCG = CGPoint(x: mouseAppKit.x, y: screenContext.primaryTop - mouseAppKit.y)
            let menuBarRectCG = CGRect(
                x: screenContext.cgScreenFrame.minX,
                y: screenContext.cgScreenFrame.minY,
                width: screenContext.cgScreenFrame.width,
                height: screenContext.menuBarHeight
            )
            if menuBarRectCG.contains(mouseCG) || isPointInsideSecondaryBar(mouseAppKit) {
                return
            }
        }

        hideAllSections()
    }

    private func syncAutoRehideTimers() {
        guard isActive, isAnySectionVisible else {
            cancelAutoRehideTimers()
            return
        }
        switch rehideStrategy {
        case .timed:
            smartLeaveRehideTimer?.invalidate()
            smartLeaveRehideTimer = nil
            restartTimedRehideTimer()
        case .smart, .manual:
            timedRehideTimer?.invalidate()
            timedRehideTimer = nil
        }
    }

    private func restartTimedRehideTimer() {
        timedRehideTimer?.invalidate()
        guard isActive else { return }
        let delay = rehideDelaySeconds
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.timedRehideTimer = nil
                guard self.isActive, self.isAnySectionVisible, self.rehideStrategy == .timed else { return }
                if self.hasAnyOpenMenuBarPopup() {
                    self.restartTimedRehideTimer()
                    return
                }
                self.hideAllSections()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        timedRehideTimer = timer
    }

    private func cancelHoverDwellTimer() {
        hoverDwellTimer?.invalidate()
        hoverDwellTimer = nil
    }

    private func cancelAutoRehideTimers() {
        smartLeaveRehideTimer?.invalidate()
        smartLeaveRehideTimer = nil
        timedRehideTimer?.invalidate()
        timedRehideTimer = nil
    }

    private func cancelAllTimers() {
        cancelHoverDwellTimer()
        cancelAutoRehideTimers()
        cancelPopupWatcher()
    }

    private func refreshLeftMenuMaxXIfStale(screenContext: MenuBarItemDiscovery.ScreenContext) {
        let minX = screenContext.cgScreenFrame.minX
        let maxX = screenContext.cgScreenFrame.maxX
        if cachedLeftMenuScreenMinX != minX {
            cachedLeftMenuScreenMinX = minX
            cachedLeftMenuMaxX = minX + 360
            lastLeftMenuMeasureUptime = 0
        }

        let now = ProcessInfo.processInfo.systemUptime
        guard !isMeasuringLeftMenu, now - lastLeftMenuMeasureUptime >= 0.5 else { return }
        isMeasuringLeftMenu = true
        lastLeftMenuMeasureUptime = now

        Task.detached(priority: .utility) { [weak self] in
            let measured = MenuBarItemDiscovery.activeAppLeftMenuMaxX(screenMinX: minX, screenMaxX: maxX)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.cachedLeftMenuScreenMinX == minX {
                    self.cachedLeftMenuMaxX = measured
                }
                self.isMeasuringLeftMenu = false
            }
        }
    }

    private func handleRunningAppsChanged() {
        conflictingManagerName = Self.detectRunningConflictingManager()
        guard isActive else { return }
        scheduleDelayedRefresh(delaySeconds: 0.35, captureIcons: false)
    }

    private func handleApplicationActivated(pid: pid_t?) {
        // Invalidate cached frontmost app menu extent so hover detection adapts immediately.
        lastLeftMenuMeasureUptime = 0

        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let context = popupWatchContext, let pid, pid != context.targetPID, pid != ownPID {
            finishPopupWatcher(context)
            return
        }

        guard isActive, isAnySectionVisible, rehideStrategy == .smart, popupWatchContext == nil else { return }
        if let pid, pid == ownPID {
            // Do not collapse when Vorssaint itself activates (e.g. clicking the secondary bar or organizer).
            return
        }
        guard !hasAnyOpenMenuBarPopup() else { return }
        hideAllSections()
    }

    // MARK: - Geometry & Status Item Helpers

    private func hasAnyOpenMenuBarPopup() -> Bool {
        if let screen = activeMenuBarScreen() {
            let context = MenuBarItemDiscovery.ScreenContext(screen: screen)
            return MenuBarItemMover.hasAnyOpenPopupMenu(
                menuBarHeight: context.menuBarHeight,
                menuBarTopCG: context.cgScreenFrame.minY
            )
        }
        return MenuBarItemMover.hasAnyOpenPopupMenu()
    }

    private func activeMenuBarScreen(preferControlScreen: Bool = false) -> NSScreen? {
        if !NSScreen.screensHaveSeparateSpaces {
            return NSScreen.withMenuBar ?? NSScreen.screens.first
        }
        if preferControlScreen,
           let controlScreen = toggleItem?.button?.window?.screen
               ?? hiddenSeparatorItem?.button?.window?.screen
        {
            return controlScreen
        }
        return NSScreen.withMouse
            ?? toggleItem?.button?.window?.screen
            ?? NSScreen.main
            ?? NSScreen.withMenuBar
            ?? NSScreen.screens.first
    }

    private func controlWindowIDs() -> Set<CGWindowID> {
        var ids = Set<CGWindowID>()
        for item in [toggleItem, hiddenSeparatorItem, alwaysHiddenSeparatorItem] {
            if let windowNumber = item?.button?.window?.windowNumber, windowNumber > 0 {
                ids.insert(CGWindowID(windowNumber))
            }
        }
        return ids
    }

    private func controlFrameCG(
        for item: NSStatusItem?,
        screenContext: MenuBarItemDiscovery.ScreenContext
    ) -> CGRect? {
        guard let window = item?.button?.window else { return nil }
        let cgFrame: CGRect
        if window.windowNumber > 0,
           let live = MenuBarItemDiscovery.liveFrame(forWindowID: CGWindowID(window.windowNumber))
        {
            cgFrame = live
        } else {
            let appKitFrame = window.frame
            guard appKitFrame.width > 0, appKitFrame.height > 0 else { return nil }
            cgFrame = CGRect(
                x: appKitFrame.minX,
                y: screenContext.primaryTop - appKitFrame.maxY,
                width: appKitFrame.width,
                height: appKitFrame.height
            )
        }

        let cgScreenFrame = screenContext.cgScreenFrame
        let cgScreenTop = cgScreenFrame.minY
        let menuBarHeight = screenContext.menuBarHeight

        // Verify the control lies vertically within this display's menu bar band.
        guard cgFrame.minY >= cgScreenTop - 6,
              cgFrame.minY <= cgScreenTop + menuBarHeight + 6
        else {
            return nil
        }

        let isCollapsed = cgFrame.width >= 2_000
        if !isCollapsed {
            let onThisScreenHorizontally =
                cgFrame.midX >= cgScreenFrame.minX - 4 && cgFrame.midX <= cgScreenFrame.maxX + 4
            if !onThisScreenHorizontally {
                // Allow an always-hidden separator pushed off-left by a collapsed hidden separator,
                // as long as it does not lie on another display.
                let pushedOffLeft = cgFrame.maxX < cgScreenFrame.minX + 2
                guard pushedOffLeft else { return nil }
                let belongsToAnotherScreen = screenContext.otherScreenCGFrames.contains { other in
                    cgFrame.midX >= other.minX - 2
                        && cgFrame.midX <= other.maxX + 2
                        && cgFrame.minY >= other.minY - 6
                        && cgFrame.minY <= other.minY + menuBarHeight + 6
                }
                if belongsToAnotherScreen {
                    return nil
                }
            }
        } else {
            let rightEdgeOnAnotherScreen = screenContext.otherScreenCGFrames.contains { other in
                cgFrame.maxX >= other.minX + 2
                    && cgFrame.maxX <= other.maxX + 4
                    && cgFrame.minY >= other.minY - 6
                    && cgFrame.minY <= other.minY + menuBarHeight + 6
            }
            if rightEdgeOnAnotherScreen {
                return nil
            }
        }

        return cgFrame
    }

    private func toggleAnchorMidXAppKit(on screen: NSScreen) -> CGFloat {
        if let window = toggleItem?.button?.window,
           window.screen == screen,
           window.frame.width > 0
        {
            return window.frame.midX
        }
        return screen.frame.maxX - 180
    }

    private func isPointInsideSecondaryBar(_ screenPointAppKit: NSPoint) -> Bool {
        guard isSecondaryBarVisible,
              let frame = MenuBarSecondaryBarController.shared.panelFrame
        else {
            return false
        }
        return frame.insetBy(dx: -4, dy: -4).contains(screenPointAppKit)
    }

    private static func detectRunningConflictingManager() -> String? {
        let bundleIDs = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        return MenuBarManagerSupport.detectConflictingManager(runningBundleIDs: bundleIDs)
    }
}
