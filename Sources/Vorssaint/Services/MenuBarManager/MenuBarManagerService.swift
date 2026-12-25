// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation

/// Runtime coordinator for Vorssaint's Menu Bar Manager.
@MainActor
final class MenuBarManagerService: ObservableObject {
    nonisolated static let shared: MenuBarManagerService = onMainSync { MenuBarManagerService() }

    @Published private(set) var isActive = false
    @Published private(set) var isHiddenSectionExpanded = false
    @Published private(set) var isAlwaysHiddenSectionExpanded = false
    @Published private(set) var isSecondaryBarVisible = false
    @Published private(set) var secondaryBarSection: MenuBarSectionID = .hidden
    @Published private(set) var layout: MenuBarLayoutState = .empty
    @Published private(set) var itemImages: [String: NSImage] = [:]
    @Published private(set) var isRefreshing = false
    @Published private(set) var isMovingItem = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var conflictingManagerName: String?
    @Published private(set) var currentItemSpacing: Int?
    @Published private(set) var allowanceState: MenuBarAllowanceSupport.Allowance = .unknown

    private var toggleItem: NSStatusItem?
    private var hiddenSeparatorItem: NSStatusItem?
    private var alwaysHiddenSeparatorItem: NSStatusItem?
    private var macOS27FillerItems: [NSStatusItem] = []
    private var cachedHiddenItems: [MenuBarItemSnapshot] = []
    private var cachedAlwaysHiddenItems: [MenuBarItemSnapshot] = []
    private var cachedControlSlotFrames: [String: CGRect] = [:]
    private var isPerformingInitialBootstrap = false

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

    private var lastScrollTriggerUptime: TimeInterval = 0
    private var cachedLeftMenuMaxX: CGFloat = 360
    private var cachedLeftMenuScreenMinX: CGFloat?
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

    private var defaults: UserDefaults { .standard }
    private var featureEnabledInPreferences: Bool { AppFeature.menuBarManager.isAvailable && defaults.bool(forKey: DefaultsKey.menuBarManagerEnabled) }
    private var alwaysHiddenEnabled: Bool { defaults.bool(forKey: DefaultsKey.menuBarAlwaysHiddenEnabled) }
    private var toggleIconStyle: MenuBarToggleIconStyle { MenuBarToggleIconStyle(rawValue: defaults.string(forKey: DefaultsKey.menuBarToggleIconStyle) ?? "") ?? .chevron }
    private var secondaryBarMode: MenuBarSecondaryBarMode { MenuBarSecondaryBarMode(rawValue: defaults.string(forKey: DefaultsKey.menuBarSecondaryBarMode) ?? "") ?? .automatic }
    private var showOnHoverEnabled: Bool { defaults.bool(forKey: DefaultsKey.menuBarShowOnHover) }
    private var hoverDelaySeconds: Double { MenuBarManagerSupport.clampHoverDelay(defaults.object(forKey: DefaultsKey.menuBarHoverDelay) as? Double ?? MenuBarManagerSupport.defaultHoverDelay) }
    private var showOnScrollEnabled: Bool { defaults.bool(forKey: DefaultsKey.menuBarShowOnScroll) }
    private var rehideStrategy: MenuBarRehideStrategy { MenuBarRehideStrategy(rawValue: defaults.string(forKey: DefaultsKey.menuBarRehideStrategy) ?? "") ?? .smart }
    private var rehideDelaySeconds: Double { MenuBarManagerSupport.clampRehideDelay(defaults.object(forKey: DefaultsKey.menuBarRehideDelay) as? Double ?? MenuBarManagerSupport.defaultRehideDelay) }
    private var isAnySectionVisible: Bool { isHiddenSectionExpanded || isAlwaysHiddenSectionExpanded || isSecondaryBarVisible }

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
        let bindings: [(QuickToolHotkey, @MainActor (MenuBarManagerService) -> Void)] = [
            (toggleHiddenHotkey, { $0.toggleHiddenSection() }),
            (toggleAlwaysHiddenHotkey, { $0.toggleAlwaysHiddenSection() }),
            (searchHotkey, { $0.openSearchPanel() }),
            (layoutEditorHotkey, { $0.openLayoutOrganizer() }),
        ]
        for (hotkey, action) in bindings {
            hotkey.onPress = { [weak self] in Task { @MainActor [weak self] in if let self { action(self) } } }
        }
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
                || defaultsObserver != nil || !workspaceObservers.isEmpty || screenObserver != nil || languageCancellable != nil
            if hasResources { tearDownOnMain() } else { isActive = false }
            return
        }

        let wasActive = isActive
        isActive = true
        ensureNotificationObservers()
        ensureControlStatusItems()
        if !wasActive {
            if #available(macOS 27, *) {
                // Keep separators expanded briefly on first activation so we capture all visible + hidden icons before collapsing.
                isPerformingInitialBootstrap = true
                isHiddenSectionExpanded = true
                if alwaysHiddenEnabled { isAlwaysHiddenSectionExpanded = true }
                applyControlState()
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 260_000_000)
                    guard let self, self.isActive else { return }
                    await self.refreshItemsNow(captureIcons: true)
                    guard self.isActive else { return }
                    self.isPerformingInitialBootstrap = false
                    self.isHiddenSectionExpanded = false
                    self.isAlwaysHiddenSectionExpanded = false
                    self.applyControlState()
                }
            } else {
                applyControlState()
                scheduleDelayedRefresh(delaySeconds: 0.18, captureIcons: true)
            }
        } else if !isPerformingInitialBootstrap {
            applyControlState()
        }
    }

    private func tearDownOnMain() {
        cancelAllTimers()
        [refreshTask, delayedRefreshTask, triggerTask, moveTask, popupRestoreTask].forEach { $0?.cancel() }
        refreshTask = nil; delayedRefreshTask = nil; triggerTask = nil; moveTask = nil; popupRestoreTask = nil
        activeMoveToken = nil; popupWatchContext = nil
        cachedLeftMenuScreenMinX = nil; lastLeftMenuMeasureUptime = 0

        removeGlobalEventMonitor()
        removeNotificationObservers()
        [toggleHiddenHotkey, toggleAlwaysHiddenHotkey, searchHotkey, layoutEditorHotkey].forEach { $0.unregister() }

        MenuBarSecondaryBarController.shared.hide()
        MenuBarSearchPanelController.shared.hide()
        MenuBarLayoutOrganizerController.shared.hide()
        removeControlStatusItems()

        isActive = false; isHiddenSectionExpanded = false; isAlwaysHiddenSectionExpanded = false
        isSecondaryBarVisible = false; isRefreshing = false; isMovingItem = false
        isPerformingInitialBootstrap = false
        cachedHiddenItems = []; cachedAlwaysHiddenItems = []; cachedControlSlotFrames = [:]
        statusMessage = nil; lastErrorMessage = nil
    }

    private func isHidingStatusItemsOnMain() -> Bool {
        guard isActive else { return false }
        return (hiddenSeparatorItem != nil && !isHiddenSectionExpanded)
            || (alwaysHiddenEnabled && alwaysHiddenSeparatorItem != nil && !isAlwaysHiddenSectionExpanded)
    }

    private func temporarilyRevealForAppRecoveryOnMain() {
        guard isActive else { return }
        closeSecondaryBar()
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
                    Task { @MainActor [weak self] in self?.handleRunningAppsChanged() }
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
                    if self.isSecondaryBarVisible { self.closeSecondaryBar() }
                    self.scheduleDelayedRefresh(delaySeconds: 0.2, captureIcons: true)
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

    // MARK: - Section Visibility & Secondary Bar

    func toggleHiddenSection() {
        guard isActive else { return }
        if isSecondaryBarVisible && secondaryBarSection == .hidden { closeSecondaryBar(); return }
        if isHiddenSectionExpanded { hideAllSections(); return }
        showSection(.hidden, forceInline: false)
    }

    func toggleAlwaysHiddenSection() {
        guard isActive, alwaysHiddenEnabled else { return }
        if isSecondaryBarVisible && secondaryBarSection == .alwaysHidden { closeSecondaryBar(); return }
        if isAlwaysHiddenSectionExpanded {
            isAlwaysHiddenSectionExpanded = false
            applyControlState()
            return
        }
        showSection(.alwaysHidden, forceInline: false)
    }

    func showSection(_ section: MenuBarSectionID, forceInline: Bool = false) {
        guard isActive, section != .visible, !(section == .alwaysHidden && !alwaysHiddenEnabled) else { return }
        cancelHoverDwellTimer()
        guard let screen = activeMenuBarScreen() else { return }
        let useSecondary = !forceInline && MenuBarManagerSupport.shouldUseSecondaryBar(
            mode: secondaryBarMode, hasNotch: MenuBarItemDiscovery.hasNotch(on: screen)
        )
        if useSecondary {
            if isHiddenSectionExpanded || isAlwaysHiddenSectionExpanded {
                isHiddenSectionExpanded = false; isAlwaysHiddenSectionExpanded = false
                applySeparatorLengths(); applySeparatorAppearances()
            }
            secondaryBarSection = section
            isSecondaryBarVisible = true
            if layout.allItems.isEmpty || layout.items(in: section).isEmpty { refreshItems(captureIcons: true) }
            MenuBarSecondaryBarController.shared.show(section: section, anchorMidX: toggleAnchorMidXAppKit(on: screen), on: screen)
            updateToggleAppearance(); updateGlobalEventMonitor(); syncAutoRehideTimers()
            return
        }

        if isSecondaryBarVisible { isSecondaryBarVisible = false; MenuBarSecondaryBarController.shared.hide() }
        isHiddenSectionExpanded = true
        if section == .alwaysHidden { isAlwaysHiddenSectionExpanded = true }
        applyControlState()
        scheduleDelayedRefresh(delaySeconds: 0.12, captureIcons: true)
    }

    func hideAllSections() {
        cancelAutoRehideTimers(); cancelPopupWatcher()
        if isSecondaryBarVisible { isSecondaryBarVisible = false; MenuBarSecondaryBarController.shared.hide() }
        if isHiddenSectionExpanded || isAlwaysHiddenSectionExpanded {
            isHiddenSectionExpanded = false; isAlwaysHiddenSectionExpanded = false
            applySeparatorLengths(); applySeparatorAppearances()
        }
        updateToggleAppearance(); updateGlobalEventMonitor()
    }

    func closeSecondaryBar() {
        let wasVisible = isSecondaryBarVisible
        isSecondaryBarVisible = false
        MenuBarSecondaryBarController.shared.hide()
        if wasVisible { updateToggleAppearance(); updateGlobalEventMonitor(); syncAutoRehideTimers() }
    }

    // MARK: - Discovery & Refresh

    private func discoverLayoutSnapshot() async -> (layout: MenuBarLayoutState, hiddenFrame: CGRect?, alwaysHiddenFrame: CGRect?, context: MenuBarItemDiscovery.ScreenContext)? {
        guard let screen = activeMenuBarScreen(preferControlScreen: true) else { return nil }
        let ctx = MenuBarItemDiscovery.ScreenContext(screen: screen)
        let excludedIDs = controlWindowIDs(), ownPID = ProcessInfo.processInfo.processIdentifier
        let ahOn = alwaysHiddenEnabled
        let prev = Dictionary(layout.allItems.map { ($0.id, $0.section) }, uniquingKeysWith: { a, _ in a })

        let (raw, slotFrames) = await Task.detached(priority: .userInitiated) {
            let slots = MenuBarItemDiscovery.controlSlotFramesCG(ownPID: ownPID, context: ctx)
            let raw = MenuBarItemDiscovery.discoverRawWindows(
                context: ctx, excludingWindowIDs: excludedIDs, ownPID: ownPID,
                excludingFrames: Array(slots.values)
            )
            return (raw, slots)
        }.value

        if !slotFrames.isEmpty { cachedControlSlotFrames = slotFrames }
        let toggleFrame = slotFrames[MenuBarControlRole.toggle.autosaveName]
            ?? controlFrameCG(for: toggleItem, role: .toggle, screenContext: ctx)
        let hiddenFrame = slotFrames[MenuBarControlRole.hiddenSeparator.autosaveName]
            ?? controlFrameCG(for: hiddenSeparatorItem, role: .hiddenSeparator, screenContext: ctx)
        let ahFrame = ahOn
            ? (slotFrames[MenuBarControlRole.alwaysHiddenSeparator.autosaveName]
               ?? controlFrameCG(for: alwaysHiddenSeparatorItem, role: .alwaysHiddenSeparator, screenContext: ctx))
            : nil

        var classified = MenuBarManagerSupport.classifyItems(
            raw, hiddenSeparatorFrame: hiddenFrame, alwaysHiddenSeparatorFrame: ahFrame,
            alwaysHiddenEnabled: ahOn, toggleFrame: toggleFrame, previousSections: prev, screenMinX: ctx.cgScreenFrame.minX
        )

        // On macOS 27+, MenuBarAgent removes hidden items from the visible slot list while collapsed.
        // Cache discovered hidden/always-hidden items when expanded and preserve live apps while collapsed.
        let runningPIDs = Set(NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }.map(\.processIdentifier))
        if isHiddenSectionExpanded || !classified.hidden.isEmpty {
            cachedHiddenItems = classified.hidden
        }
        if ahOn && (isAlwaysHiddenSectionExpanded || !classified.alwaysHidden.isEmpty) {
            cachedAlwaysHiddenItems = classified.alwaysHidden
        }
        if !isHiddenSectionExpanded && classified.hidden.isEmpty && !cachedHiddenItems.isEmpty {
            let liveVisibleIDs = Set(classified.visible.map(\.id))
            let mergedHidden = cachedHiddenItems.filter { !liveVisibleIDs.contains($0.id) && ($0.ownerPID <= 0 || runningPIDs.contains($0.ownerPID)) }
            let mergedAH = ahOn && !isAlwaysHiddenSectionExpanded && classified.alwaysHidden.isEmpty
                ? cachedAlwaysHiddenItems.filter { !liveVisibleIDs.contains($0.id) && ($0.ownerPID <= 0 || runningPIDs.contains($0.ownerPID)) }
                : classified.alwaysHidden
            classified = MenuBarLayoutState(
                visible: classified.visible, hidden: mergedHidden, alwaysHidden: mergedAH,
                controlOrderValid: classified.controlOrderValid
            )
        }
        return (classified, hiddenFrame, ahFrame, ctx)
    }

    func refreshItems(captureIcons: Bool = true) {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            await self?.refreshItemsNow(captureIcons: captureIcons)
        }
    }

    private func refreshItemsNow(captureIcons: Bool) async {
        isRefreshing = true
        let existingIcons = itemImages
        guard let snap = await discoverLayoutSnapshot(), !Task.isCancelled else {
            isRefreshing = false
            return
        }
        layout = snap.layout
        conflictingManagerName = MenuBarManagerSupport.detectConflictingManager(
            runningBundleIDs: NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        )
        allowanceState = MenuBarAllowanceSupport.currentAllowance()
        if isActive && !snap.layout.controlOrderValid && !isPerformingInitialBootstrap {
            applySeparatorLengths(); applySeparatorAppearances()
        }
        guard captureIcons else { isRefreshing = false; return }

        let updated = await MenuBarItemDiscovery.captureIcons(
            for: snap.layout.allItems, existingCache: existingIcons, screenContext: snap.context
        )
        guard !Task.isCancelled else { return }
        var merged = itemImages
        for (k, v) in updated { merged[k] = v }
        if merged.count > 120 {
            let liveIDs = Set(snap.layout.allItems.map(\.id))
            for k in merged.keys where !liveIDs.contains(k) {
                merged.removeValue(forKey: k)
                if merged.count <= 96 { break }
            }
        }
        itemImages = merged
        isRefreshing = false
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

    // MARK: - Programmatic Moving & Undo / Redo

    func moveItem(_ itemID: String, to destination: MenuBarMoveDestination) {
        guard let item = layout.item(withID: itemID) else { return }
        moveItem(item, to: destination)
    }

    func moveItem(_ item: MenuBarItemSnapshot, to destination: MenuBarMoveDestination) {
        performMove(item: item, to: destination, recordHistory: true)
    }

    func undoLastMove() {
        guard !isMovingItem, let rec = moveHistory.popUndo() else { return }
        syncUndoRedoFlags()
        guard let item = layout.item(withID: rec.itemID) else { refreshItems(captureIcons: false); return }
        performMove(item: item, to: rec.inverseDestination, recordHistory: false)
    }

    func redoLastMove() {
        guard !isMovingItem, let rec = moveHistory.popRedo() else { return }
        syncUndoRedoFlags()
        guard let item = layout.item(withID: rec.itemID) else { refreshItems(captureIcons: false); return }
        performMove(item: item, to: rec.appliedDestination, recordHistory: false)
    }

    private func performMove(item: MenuBarItemSnapshot, to destination: MenuBarMoveDestination, recordHistory: Bool) {
        guard !isMovingItem else { return }
        let s = FeatureStrings.menuBarManager(L10n.shared.language)
        guard AXIsProcessTrusted() else { lastErrorMessage = s.accessibilityRequiredToMove; return }
        guard item.isMovable else { lastErrorMessage = String(format: s.moveFailedFormat, item.displayName); return }

        let prevSection = item.section, neighbors = layout.neighbors(of: item.id)
        let destSection: MenuBarSectionID? = {
            switch destination {
            case .intoSection(let sec, _): return sec
            case .leftOf(let id), .rightOf(let id): return layout.section(forItemID: id)
            }
        }()
        let needsHidden = prevSection != .visible || destSection != .visible
        let needsAH = alwaysHiddenEnabled && (prevSection == .alwaysHidden || destSection == .alwaysHidden)
        let wasH = isHiddenSectionExpanded, wasAH = isAlwaysHiddenSectionExpanded
        let token = UUID()

        activeMoveToken = token; isMovingItem = true; lastErrorMessage = nil
        statusMessage = String(format: s.movingItemFormat, item.displayName)
        moveTask?.cancel()
        moveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.activeMoveToken == token {
                    self.activeMoveToken = nil; self.statusMessage = nil; self.isMovingItem = false
                    if self.isActive {
                        self.isHiddenSectionExpanded = wasH
                        self.isAlwaysHiddenSectionExpanded = wasAH && self.alwaysHiddenEnabled
                        self.applySeparatorLengths(); self.applySeparatorAppearances(); self.updateToggleAppearance()
                    }
                }
            }
            guard !Task.isCancelled, self.isActive else { return }
            if (needsHidden && !self.isHiddenSectionExpanded) || (needsAH && !self.isAlwaysHiddenSectionExpanded) {
                self.isHiddenSectionExpanded = true
                if needsAH { self.isAlwaysHiddenSectionExpanded = true }
                self.applySeparatorLengths(); self.applySeparatorAppearances()
                try? await Task.sleep(nanoseconds: 160_000_000)
            }
            guard !Task.isCancelled, self.isActive,
                  let fresh = await self.discoverLayoutSnapshot(), !Task.isCancelled, self.isActive,
                  let target = MenuBarManagerSupport.moveTargetPoint(
                      for: destination, layout: fresh.layout,
                      hiddenSeparatorFrame: fresh.hiddenFrame, alwaysHiddenSeparatorFrame: fresh.alwaysHiddenFrame
                  ) else {
                if !Task.isCancelled && self.isActive { self.lastErrorMessage = String(format: s.moveFailedFormat, item.displayName) }
                return
            }

            let freshItem = fresh.layout.item(withID: item.id) ?? item
            let ctx = fresh.context
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let excludedIDs = self.controlWindowIDs()
            let targetItemID = freshItem.id
            let targetHidden = fresh.hiddenFrame
            let targetAH = fresh.alwaysHiddenFrame
            let ahOn = self.alwaysHiddenEnabled
            let liveProvider: @Sendable () -> CGRect? = {
                let slots = MenuBarItemDiscovery.controlSlotFramesCG(ownPID: ownPID, context: ctx)
                let raw = MenuBarItemDiscovery.discoverRawWindows(
                    context: ctx, excludingWindowIDs: excludedIDs, ownPID: ownPID,
                    excludingFrames: Array(slots.values)
                )
                let state = MenuBarManagerSupport.classifyItems(
                    raw, hiddenSeparatorFrame: targetHidden, alwaysHiddenSeparatorFrame: targetAH,
                    alwaysHiddenEnabled: ahOn, toggleFrame: nil, previousSections: [:], screenMinX: ctx.cgScreenFrame.minX
                )
                return state.item(withID: targetItemID)?.frame
            }
            let outcome = await self.mover.moveItem(
                windowID: freshItem.windowID, from: freshItem.frame, to: target,
                liveFrameProvider: freshItem.windowID == 0 ? liveProvider : nil
            )
            guard !Task.isCancelled, self.isActive else { return }
            switch outcome {
            case .moved:
                if recordHistory {
                    self.moveHistory.record(MenuBarMoveRecord(
                        itemID: item.id, previousSection: prevSection,
                        previousRightNeighborID: neighbors.right?.id, previousLeftNeighborID: neighbors.left?.id,
                        appliedDestination: destination
                    ))
                    self.syncUndoRedoFlags()
                }
                self.lastErrorMessage = nil
                // Refresh layout while sections are still expanded so cached hidden items update immediately.
                await self.refreshItemsNow(captureIcons: true)
            case .accessibilityRequired:
                self.lastErrorMessage = s.accessibilityRequiredToMove
            case .immovableOrUnchanged, .itemNotFound:
                self.lastErrorMessage = String(format: s.moveFailedFormat, item.displayName)
            }
        }
    }

    private func syncUndoRedoFlags() { canUndo = moveHistory.canUndo; canRedo = moveHistory.canRedo }

    // MARK: - Click Forwarding

    private func resolveLiveItem(_ item: MenuBarItemSnapshot, requireOnScreen: Bool) async -> (MenuBarItemSnapshot, CGRect)? {
        if item.windowID != 0, let live = MenuBarItemDiscovery.liveFrame(forWindowID: item.windowID), !live.isEmpty {
            return (item, live)
        }
        guard let fresh = await discoverLayoutSnapshot(),
              let refreshed = fresh.layout.item(withID: item.id),
              !refreshed.frame.isEmpty,
              (!requireOnScreen || refreshed.isOnScreen) else { return nil }
        return (refreshed, refreshed.frame)
    }

    func triggerItem(_ item: MenuBarItemSnapshot, rightClick: Bool = false) {
        closeSearchPanel(); closeSecondaryBar(); cancelPopupWatcher()
        guard AXIsProcessTrusted() else {
            lastErrorMessage = FeatureStrings.menuBarManager(L10n.shared.language).accessibilityRequiredToMove
            return
        }
        triggerTask?.cancel()
        triggerTask = Task { @MainActor [weak self] in
            guard let self, self.isActive else { return }
            if item.section == .visible && item.isOnScreen {
                guard let (_, frame) = await self.resolveLiveItem(item, requireOnScreen: true),
                      !Task.isCancelled, self.isActive else { return }
                _ = await self.mover.clickPoint(CGPoint(x: frame.midX, y: frame.midY), rightClick: rightClick)
                return
            }

            guard !self.isMovingItem else { return }
            let wasH = self.isHiddenSectionExpanded, wasAH = self.isAlwaysHiddenSectionExpanded
            let needsAH = item.section == .alwaysHidden && self.alwaysHiddenEnabled
            var handedOff = false
            var tempMoved: (id: String, wid: CGWindowID, dest: MenuBarMoveDestination)?
            var tempToken: UUID?

            defer {
                if let t = tempToken, self.activeMoveToken == t { self.activeMoveToken = nil; self.isMovingItem = false }
                if !handedOff {
                    if let m = tempMoved {
                        self.scheduleTempMoveRestore(itemID: m.id, windowID: m.wid, restoreDestination: m.dest,
                                                     restoreHiddenExpanded: wasH, restoreAlwaysHiddenExpanded: wasAH)
                    } else if self.isActive {
                        self.restoreExpansionState(hidden: wasH, alwaysHidden: wasAH)
                    }
                }
            }

            self.isHiddenSectionExpanded = true
            if needsAH { self.isAlwaysHiddenSectionExpanded = true }
            self.applySeparatorLengths(); self.applySeparatorAppearances(); self.updateToggleAppearance()
            try? await Task.sleep(nanoseconds: 65_000_000)
            guard !Task.isCancelled, self.isActive, let screen = self.activeMenuBarScreen(preferControlScreen: true) else { return }
            let ctx = MenuBarItemDiscovery.ScreenContext(screen: screen)
            guard let initialResolved = await self.resolveLiveItem(item, requireOnScreen: false),
                  !Task.isCancelled, self.isActive else { return }
            var resolved = initialResolved.0
            let liveFrame = initialResolved.1

            let isAccessible: (CGRect) -> Bool = {
                !$0.isEmpty && $0.minX >= ctx.cgScreenFrame.minX && $0.maxX <= ctx.cgScreenFrame.maxX
                    && ctx.notchRectCG?.intersects($0) != true
            }
            if isAccessible(liveFrame) {
                let baseline = MenuBarItemMover.onScreenWindowIDs(forPID: resolved.ownerPID)
                _ = await self.mover.clickPoint(CGPoint(x: liveFrame.midX, y: liveFrame.midY), rightClick: rightClick)
                guard !Task.isCancelled, self.isActive else { return }
                if !wasH || (needsAH && !wasAH) {
                    self.startPopupWatcher(PopupWatchContext(
                        targetPID: resolved.ownerPID, baselineWindowIDs: baseline, menuBarHeight: ctx.menuBarHeight,
                        startedAt: ProcessInfo.processInfo.systemUptime, restoreHiddenExpanded: wasH,
                        restoreAlwaysHiddenExpanded: wasAH, tempMovedItemID: nil, tempMovedWindowID: 0, tempRestoreDestination: nil
                    ))
                    handedOff = true
                }
                return
            }

            // Notched display fallback: temporarily drag the single item to visible start, click, then restore.
            guard resolved.isMovable, !self.isMovingItem,
                  let hiddenFrame = self.controlFrameCG(for: self.hiddenSeparatorItem, role: .hiddenSeparator, screenContext: ctx) else { return }
            let nb = self.layout.neighbors(of: resolved.id)
            let restoreDest: MenuBarMoveDestination = nb.right.map { .leftOf(itemID: $0.id) }
                ?? nb.left.map { .rightOf(itemID: $0.id) } ?? .intoSection(resolved.section, atStart: false)

            let token = UUID(); self.activeMoveToken = token; self.isMovingItem = true; tempToken = token
            let outcome = await self.mover.moveItem(windowID: resolved.windowID, from: liveFrame,
                                                    to: CGPoint(x: hiddenFrame.maxX + 4, y: hiddenFrame.midY))
            guard outcome == .moved else { return }
            tempMoved = (resolved.id, resolved.windowID, restoreDest)

            try? await Task.sleep(nanoseconds: 45_000_000)
            guard !Task.isCancelled, self.isActive,
                  let (afterItem, clickFrame) = await self.resolveLiveItem(resolved, requireOnScreen: true),
                  !Task.isCancelled, self.isActive, isAccessible(clickFrame) else { return }
            resolved = afterItem
            let baseline = MenuBarItemMover.onScreenWindowIDs(forPID: resolved.ownerPID)
            _ = await self.mover.clickPoint(CGPoint(x: clickFrame.midX, y: clickFrame.midY), rightClick: rightClick)
            guard !Task.isCancelled, self.isActive else { return }
            self.startPopupWatcher(PopupWatchContext(
                targetPID: resolved.ownerPID, baselineWindowIDs: baseline, menuBarHeight: ctx.menuBarHeight,
                startedAt: ProcessInfo.processInfo.systemUptime, restoreHiddenExpanded: wasH,
                restoreAlwaysHiddenExpanded: wasAH, tempMovedItemID: resolved.id,
                tempMovedWindowID: resolved.windowID, tempRestoreDestination: restoreDest
            ))
            handedOff = true
        }
    }

    private func startPopupWatcher(_ context: PopupWatchContext) {
        cancelPopupWatcher()
        popupWatchContext = context
        updateGlobalEventMonitor()
        let t = Timer(timeInterval: 0.18, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.pollPopupWatcher() }
        }
        RunLoop.main.add(t, forMode: .common)
        popupWatchTimer = t
    }

    private func pollPopupWatcher() {
        guard let ctx = popupWatchContext else { cancelPopupWatcher(); return }
        let elapsed = ProcessInfo.processInfo.systemUptime - ctx.startedAt
        if elapsed >= 60.0 { finishPopupWatcher(ctx); return }
        guard elapsed >= 0.4 else { return }
        if !MenuBarItemMover.hasOpenMenuOrPopover(forPID: ctx.targetPID, baselineWindowIDs: ctx.baselineWindowIDs, menuBarHeight: ctx.menuBarHeight) {
            finishPopupWatcher(ctx)
        }
    }

    private func finishPopupWatcher(_ ctx: PopupWatchContext) {
        cancelPopupWatcher()
        if let dest = ctx.tempRestoreDestination, let id = ctx.tempMovedItemID {
            scheduleTempMoveRestore(itemID: id, windowID: ctx.tempMovedWindowID, restoreDestination: dest,
                                    restoreHiddenExpanded: ctx.restoreHiddenExpanded, restoreAlwaysHiddenExpanded: ctx.restoreAlwaysHiddenExpanded)
        } else {
            restoreExpansionState(hidden: ctx.restoreHiddenExpanded, alwaysHidden: ctx.restoreAlwaysHiddenExpanded)
        }
    }

    private func scheduleTempMoveRestore(itemID: String, windowID: CGWindowID, restoreDestination: MenuBarMoveDestination,
                                         restoreHiddenExpanded: Bool, restoreAlwaysHiddenExpanded: Bool) {
        guard isActive else { return }
        popupRestoreTask?.cancel()
        popupRestoreTask = Task { @MainActor [weak self] in
            guard let self, self.isActive, !Task.isCancelled else { return }
            let token = UUID(), locked = !self.isMovingItem
            if locked { self.activeMoveToken = token; self.isMovingItem = true }
            defer { if locked && self.activeMoveToken == token { self.activeMoveToken = nil; self.isMovingItem = false } }

            if locked, let fresh = await self.discoverLayoutSnapshot(), !Task.isCancelled, self.isActive,
               let target = MenuBarManagerSupport.moveTargetPoint(for: restoreDestination, layout: fresh.layout,
                                                                  hiddenSeparatorFrame: fresh.hiddenFrame,
                                                                  alwaysHiddenSeparatorFrame: fresh.alwaysHiddenFrame) {
                let ref = fresh.layout.item(withID: itemID)
                let wid = windowID != 0 ? windowID : (ref?.windowID ?? 0)
                let start = (wid != 0 ? MenuBarItemDiscovery.liveFrame(forWindowID: wid) : nil) ?? ref?.frame ?? .zero
                if !start.isEmpty { _ = await self.mover.moveItem(windowID: wid, from: start, to: target) }
            }
            guard !Task.isCancelled, self.isActive else { return }
            self.restoreExpansionState(hidden: restoreHiddenExpanded, alwaysHidden: restoreAlwaysHiddenExpanded)
            self.scheduleDelayedRefresh(delaySeconds: 0.1, captureIcons: false)
        }
    }

    private func restoreExpansionState(hidden: Bool, alwaysHidden: Bool) {
        guard isActive else { return }
        isHiddenSectionExpanded = hidden
        isAlwaysHiddenSectionExpanded = alwaysHidden && alwaysHiddenEnabled
        applyControlState()
    }

    private func cancelPopupWatcher() {
        popupWatchTimer?.invalidate(); popupWatchTimer = nil; popupWatchContext = nil
        popupRestoreTask?.cancel(); popupRestoreTask = nil
    }

    // MARK: - Windows, Control Reset, Spacing & Icons

    func openLayoutOrganizer() {
        closeSearchPanel(); closeSecondaryBar()
        menuOpenSettings()
        refreshItems(captureIcons: true)
    }
    func openSearchPanel() {
        closeSecondaryBar()
        MenuBarSearchPanelController.shared.isVisible
            ? MenuBarSearchPanelController.shared.hide()
            : MenuBarSearchPanelController.shared.show()
    }
    func closeSearchPanel() { MenuBarSearchPanelController.shared.hide() }

    func resetControlPositions() {
        let wasActive = isActive
        closeSecondaryBar(); cancelAllTimers(); removeControlStatusItems()
        isHiddenSectionExpanded = false; isAlwaysHiddenSectionExpanded = false
        isWritingInternalDefaults = true
        for role in MenuBarControlRole.allCases { defaults.set(role.defaultPreferredPosition, forKey: role.preferredPositionKey) }
        isWritingInternalDefaults = false
        guard wasActive else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isActive else { return }
            self.ensureControlStatusItems()
            self.applyControlState()
            self.scheduleDelayedRefresh(delaySeconds: 0.2, captureIcons: true)
        }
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
        if let n = raw as? NSNumber { return n.intValue }
        if let s = raw as? String { return Int(s) }
        return nil
    }

    func icon(for item: MenuBarItemSnapshot) -> NSImage? {
        itemImages[item.id] ?? MenuBarItemDiscovery.fallbackIcon(for: item)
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
            if let existing = alwaysHiddenSeparatorItem { NSStatusBar.system.removeStatusItem(existing); alwaysHiddenSeparatorItem = nil }
            isAlwaysHiddenSectionExpanded = false
            if isSecondaryBarVisible && secondaryBarSection == .alwaysHidden { closeSecondaryBar() }
        }
    }

    private func removeMacOS27Fillers() {
        for filler in macOS27FillerItems { NSStatusBar.system.removeStatusItem(filler) }
        macOS27FillerItems.removeAll()
    }

    private func syncMacOS27Fillers(extraLengths: [CGFloat], anchorRole: MenuBarControlRole) {
        if extraLengths.isEmpty { removeMacOS27Fillers(); return }
        while macOS27FillerItems.count > extraLengths.count {
            NSStatusBar.system.removeStatusItem(macOS27FillerItems.removeLast())
        }
        let basePos = (defaults.object(forKey: anchorRole.preferredPositionKey) as? Double)
            ?? anchorRole.defaultPreferredPosition
        while macOS27FillerItems.count < extraLengths.count {
            let idx = macOS27FillerItems.count
            let name = "\(MenuBarControlRole.identifierPrefix)filler.\(idx)"
            let key = "NSStatusItem Preferred Position \(name)"
            isWritingInternalDefaults = true
            defaults.set(basePos + Double(idx + 1) * 4.0, forKey: key)
            isWritingInternalDefaults = false
            let filler = NSStatusBar.system.statusItem(withLength: extraLengths[idx])
            filler.autosaveName = name
            filler.behavior = []
            filler.isVisible = true
            if let b = filler.button {
                b.title = ""; b.image = nil; b.isEnabled = false; b.appearsDisabled = false
                b.setAccessibilityIdentifier(name)
                b.window?.ignoresMouseEvents = true
            }
            macOS27FillerItems.append(filler)
        }
        for (idx, len) in extraLengths.enumerated() {
            let filler = macOS27FillerItems[idx]
            if filler.length != len { filler.length = len }
            filler.button?.window?.ignoresMouseEvents = true
        }
    }

    private func removeControlStatusItems() {
        removeMacOS27Fillers()
        for item in [toggleItem, hiddenSeparatorItem, alwaysHiddenSeparatorItem].compactMap({ $0 }) {
            NSStatusBar.system.removeStatusItem(item)
        }
        toggleItem = nil; hiddenSeparatorItem = nil; alwaysHiddenSeparatorItem = nil
    }

    private func updateToggleAppearance() {
        guard let button = toggleItem?.button else { return }
        let s = FeatureStrings.menuBarManager(L10n.shared.language)
        let sym = toggleIconStyle.symbolName(expanded: isHiddenSectionExpanded || isSecondaryBarVisible)
        let img = NSImage(systemSymbolName: sym, accessibilityDescription: s.pageTitle)?
            .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
        img?.isTemplate = true
        button.image = img; button.imagePosition = .imageOnly; button.toolTip = s.pageTitle
        button.setAccessibilityLabel(s.pageTitle)
    }

    private func applySeparatorLengths() {
        let screen = activeMenuBarScreen(preferControlScreen: true)
        let ctx = screen.map { MenuBarItemDiscovery.ScreenContext(screen: $0) }
        let toggleF = ctx.flatMap { controlFrameCG(for: toggleItem, role: .toggle, screenContext: $0) }
        let hiddenF = ctx.flatMap { controlFrameCG(for: hiddenSeparatorItem, role: .hiddenSeparator, screenContext: $0) }
        let ahF = (alwaysHiddenEnabled ? ctx.flatMap { controlFrameCG(for: alwaysHiddenSeparatorItem, role: .alwaysHiddenSeparator, screenContext: $0) } : nil)
        let canCollapse = MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggleF, hiddenFrame: hiddenF, alwaysHiddenFrame: ahF, alwaysHiddenEnabled: alwaysHiddenEnabled
        )

        if #available(macOS 27, *) {
            // macOS 27 MenuBarAgent caps single status items at 1000pt and drops items overflowing the left menu boundary.
            let shouldHideHidden = canCollapse && !isHiddenSectionExpanded && hiddenSeparatorItem != nil
            let shouldHideAH = canCollapse && alwaysHiddenEnabled && !isAlwaysHiddenSectionExpanded && alwaysHiddenSeparatorItem != nil
            let leftBound: CGFloat = {
                guard let ctx else { return 380 }
                let menuEnd = max(cachedLeftMenuMaxX, ctx.cgScreenFrame.minX + 340)
                if let notch = ctx.notchRectCG { return max(menuEnd, notch.maxX + 8) }
                return menuEnd + 16
            }()
            if shouldHideHidden, let hiddenSeparatorItem {
                let rightEdge = hiddenF?.maxX ?? toggleF?.minX ?? ((ctx?.cgScreenFrame.maxX ?? 1920) - 260)
                let lengths = MenuBarManagerSupport.macOS27SpacerLengths(availableGap: rightEdge - leftBound)
                let primary = lengths.first ?? MenuBarManagerSupport.macOS27MaxSingleSpacerLength
                if hiddenSeparatorItem.length != primary { hiddenSeparatorItem.length = primary }
                if let ah = alwaysHiddenSeparatorItem, ah.length != MenuBarManagerSupport.expandedSeparatorLength {
                    ah.length = MenuBarManagerSupport.expandedSeparatorLength
                }
                syncMacOS27Fillers(extraLengths: Array(lengths.dropFirst()), anchorRole: .hiddenSeparator)
            } else if shouldHideAH, let alwaysHiddenSeparatorItem {
                if let h = hiddenSeparatorItem, h.length != MenuBarManagerSupport.expandedSeparatorLength {
                    h.length = MenuBarManagerSupport.expandedSeparatorLength
                }
                let rightEdge = ahF?.maxX ?? hiddenF?.minX ?? ((ctx?.cgScreenFrame.maxX ?? 1920) - 460)
                let lengths = MenuBarManagerSupport.macOS27SpacerLengths(availableGap: rightEdge - leftBound)
                let primary = lengths.first ?? MenuBarManagerSupport.macOS27MaxSingleSpacerLength
                if alwaysHiddenSeparatorItem.length != primary { alwaysHiddenSeparatorItem.length = primary }
                syncMacOS27Fillers(extraLengths: Array(lengths.dropFirst()), anchorRole: .alwaysHiddenSeparator)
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
            (hiddenSeparatorItem, isHiddenSectionExpanded, "circle.fill", s.sectionHidden),
            (alwaysHiddenSeparatorItem, isAlwaysHiddenSectionExpanded, "ellipsis", s.sectionAlwaysHidden),
        ]
        for (item, stateExpanded, sym, label) in specs {
            guard let button = item?.button else { continue }
            let expanded = stateExpanded || (item?.length ?? MenuBarManagerSupport.expandedSeparatorLength) < 100
            button.window?.ignoresMouseEvents = !expanded
            if expanded {
                let img = NSImage(systemSymbolName: sym, accessibilityDescription: label)?
                    .withSymbolConfiguration(.init(pointSize: 6.5, weight: .regular))
                img?.isTemplate = true
                button.image = img; button.title = ""; button.alphaValue = 0.45; button.isEnabled = true
                button.setAccessibilityLabel(label)
            } else {
                button.image = nil; button.title = ""; button.alphaValue = 1.0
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
        let hidVis = isHiddenSectionExpanded || (isSecondaryBarVisible && secondaryBarSection == .hidden)
        add(hidVis ? s.menuHideHidden : s.menuShowHidden, #selector(menuToggleHidden))
        if alwaysHiddenEnabled {
            let ahVis = isAlwaysHiddenSectionExpanded || (isSecondaryBarVisible && secondaryBarSection == .alwaysHidden)
            add(ahVis ? s.menuHideAlwaysHidden : s.menuShowAlwaysHidden, #selector(menuToggleAlwaysHidden))
        }
        menu.addItem(.separator())
        add(s.menuOpenOrganizer, #selector(menuOpenOrganizer))
        add(s.menuSearchItems, #selector(menuOpenSearch))
        menu.addItem(.separator())
        add(s.menuOpenSettings, #selector(menuOpenSettings))

        toggleItem.menu = menu
        toggleItem.button?.performClick(nil)
        DispatchQueue.main.async { [weak self] in self?.toggleItem?.menu = nil }
    }

    @objc private func menuToggleHidden() { toggleHiddenSection() }
    @objc private func menuToggleAlwaysHidden() { toggleAlwaysHiddenSection() }
    @objc private func menuOpenOrganizer() { openLayoutOrganizer() }
    @objc private func menuOpenSearch() { openSearchPanel() }
    @objc private func menuOpenSettings() {
        SettingsRouter.shared.request(AppFeature.menuBarManager.settingsDestination, sidebarFeature: .menuBarManager)
        NSApp.activate(ignoringOtherApps: true)
        (NSApp.delegate as? AppDelegate)?.openSettingsWindow()
    }

    private func syncHotkeys(active: Bool) {
        let specs: [(QuickToolHotkey, Bool, GlobalShortcutRole, String)] = [
            (toggleHiddenHotkey, active && defaults.bool(forKey: DefaultsKey.menuBarToggleHiddenShortcutEnabled),
             .menuBarToggleHidden, DefaultsKey.menuBarToggleHiddenShortcut),
            (toggleAlwaysHiddenHotkey, active && alwaysHiddenEnabled && defaults.bool(forKey: DefaultsKey.menuBarToggleAlwaysHiddenShortcutEnabled),
             .menuBarToggleAlwaysHidden, DefaultsKey.menuBarToggleAlwaysHiddenShortcut),
            (searchHotkey, active && defaults.bool(forKey: DefaultsKey.menuBarSearchShortcutEnabled),
             .menuBarSearch, DefaultsKey.menuBarSearchShortcut),
            (layoutEditorHotkey, active && defaults.bool(forKey: DefaultsKey.menuBarLayoutEditorShortcutEnabled),
             .menuBarLayoutEditor, DefaultsKey.menuBarLayoutEditorShortcut),
        ]
        for (hk, on, role, key) in specs { _ = hk.sync(enabled: on, shortcut: role.savedShortcut, storageKey: key) }
    }

    // MARK: - Event Monitors, Triggers & Auto-Rehide

    private func updateGlobalEventMonitor() {
        guard isActive && (showOnHoverEnabled || showOnScrollEnabled || isAnySectionVisible || popupWatchContext != nil) else {
            removeGlobalEventMonitor(); return
        }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .scrollWheel, .leftMouseDown, .rightMouseDown]
        let forward: (NSEvent) -> Void = { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != MenuBarManagerSupport.syntheticEventTag else { return }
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
        guard isActive, !isMovingItem, let screen = activeMenuBarScreen() else { return }
        let mouseAppKit = NSEvent.mouseLocation
        let ctx = MenuBarItemDiscovery.ScreenContext(screen: screen)
        let mouseCG = CGPoint(x: mouseAppKit.x, y: ctx.primaryTop - mouseAppKit.y)
        let inBar = CGRect(x: ctx.cgScreenFrame.minX, y: ctx.cgScreenFrame.minY,
                           width: ctx.cgScreenFrame.width, height: ctx.menuBarHeight).contains(mouseCG)
        let inSecondary = isPointInsideSecondaryBar(mouseAppKit)

        switch type {
        case .mouseMoved: handleMouseMoved(mouseCG: mouseCG, inMenuBar: inBar, inSecondaryBar: inSecondary, ctx: ctx)
        case .scrollWheel:
            guard showOnScrollEnabled, inBar else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastScrollTriggerUptime >= 0.25 else { return }
            if dy < -1 || dx < -1 {
                lastScrollTriggerUptime = now
                if !isHiddenSectionExpanded && !isSecondaryBarVisible { showSection(.hidden, forceInline: false) }
            } else if dy > 1 || dx > 1 {
                lastScrollTriggerUptime = now
                if isAnySectionVisible { hideAllSections() }
            }
        case .leftMouseDown, .rightMouseDown:
            guard !inBar && !inSecondary else { return }
            if let pc = popupWatchContext {
                if ProcessInfo.processInfo.systemUptime - pc.startedAt >= 0.35
                    && !MenuBarItemMover.hasOpenMenuOrPopover(forPID: pc.targetPID, baselineWindowIDs: pc.baselineWindowIDs, menuBarHeight: pc.menuBarHeight) {
                    finishPopupWatcher(pc)
                }
                return
            }
            if isAnySectionVisible && rehideStrategy == .smart && !hasAnyOpenMenuBarPopup() { hideAllSections() }
        default: break
        }
    }

    private func handleMouseMoved(mouseCG: CGPoint, inMenuBar: Bool, inSecondaryBar: Bool, ctx: MenuBarItemDiscovery.ScreenContext) {
        if showOnHoverEnabled && !isHiddenSectionExpanded && !isSecondaryBarVisible && inMenuBar {
            refreshLeftMenuMaxXIfStale(ctx: ctx)
            var occ = layout.visible.map(\.frame)
            if let tf = controlFrameCG(for: toggleItem, role: .toggle, screenContext: ctx) { occ.append(tf) }
            if MenuBarManagerSupport.isPointInEmptyMenuBarSpace(mouseCG, screenCGFrame: ctx.cgScreenFrame, menuBarHeight: ctx.menuBarHeight,
                                                                occupiedItemFrames: occ, leftMenuMaxX: cachedLeftMenuMaxX, notchRectCG: ctx.notchRectCG) {
                if hoverDwellTimer == nil {
                    let t = Timer(timeInterval: hoverDelaySeconds, repeats: false) { [weak self] _ in
                        Task { @MainActor [weak self] in self?.hoverDwellTimer = nil; self?.showSection(.hidden, forceInline: false) }
                    }
                    RunLoop.main.add(t, forMode: .common); hoverDwellTimer = t
                }
            } else { cancelHoverDwellTimer() }
        } else { cancelHoverDwellTimer() }

        guard isAnySectionVisible else { cancelAutoRehideTimers(); return }
        if inMenuBar || inSecondaryBar {
            smartLeaveRehideTimer?.invalidate(); smartLeaveRehideTimer = nil
            if rehideStrategy == .timed { restartTimedRehideTimer() }
        } else if rehideStrategy == .smart && smartLeaveRehideTimer == nil && popupWatchContext == nil {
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
        guard isActive, isAnySectionVisible, rehideStrategy == .smart, popupWatchContext == nil, !hasAnyOpenMenuBarPopup() else { return }
        if let screen = activeMenuBarScreen() {
            let pt = NSEvent.mouseLocation, ctx = MenuBarItemDiscovery.ScreenContext(screen: screen)
            let bar = CGRect(x: ctx.cgScreenFrame.minX, y: ctx.cgScreenFrame.minY, width: ctx.cgScreenFrame.width, height: ctx.menuBarHeight)
            if bar.contains(CGPoint(x: pt.x, y: ctx.primaryTop - pt.y)) || isPointInsideSecondaryBar(pt) { return }
        }
        hideAllSections()
    }

    private func syncAutoRehideTimers() {
        guard isActive, isAnySectionVisible else { cancelAutoRehideTimers(); return }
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
                guard self.isActive, self.isAnySectionVisible, self.rehideStrategy == .timed else { return }
                if self.hasAnyOpenMenuBarPopup() { self.restartTimedRehideTimer(); return }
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
    private func cancelAllTimers() { cancelHoverDwellTimer(); cancelAutoRehideTimers(); cancelPopupWatcher() }

    private func refreshLeftMenuMaxXIfStale(ctx: MenuBarItemDiscovery.ScreenContext) {
        let minX = ctx.cgScreenFrame.minX, maxX = ctx.cgScreenFrame.maxX
        if cachedLeftMenuScreenMinX != minX {
            cachedLeftMenuScreenMinX = minX; cachedLeftMenuMaxX = minX + 360; lastLeftMenuMeasureUptime = 0
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard !isMeasuringLeftMenu, now - lastLeftMenuMeasureUptime >= 0.5 else { return }
        isMeasuringLeftMenu = true; lastLeftMenuMeasureUptime = now
        Task.detached(priority: .utility) { [weak self] in
            let measured = MenuBarItemDiscovery.activeAppLeftMenuMaxX(screenMinX: minX, screenMaxX: maxX)
            await MainActor.run { [weak self] in
                guard let self else { return }
                if self.cachedLeftMenuScreenMinX == minX { self.cachedLeftMenuMaxX = measured }
                self.isMeasuringLeftMenu = false
            }
        }
    }

    private func handleRunningAppsChanged() {
        conflictingManagerName = MenuBarManagerSupport.detectConflictingManager(
            runningBundleIDs: NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        )
        if isActive { scheduleDelayedRefresh(delaySeconds: 0.35, captureIcons: false) }
    }

    private func handleApplicationActivated(pid: pid_t?) {
        lastLeftMenuMeasureUptime = 0
        let ownPID = ProcessInfo.processInfo.processIdentifier
        if let ctx = popupWatchContext, let pid, pid != ctx.targetPID, pid != ownPID { finishPopupWatcher(ctx); return }
        guard isActive, isAnySectionVisible, rehideStrategy == .smart, popupWatchContext == nil,
              pid != ownPID, !hasAnyOpenMenuBarPopup() else { return }
        hideAllSections()
    }

    // MARK: - Geometry Helpers

    private func hasAnyOpenMenuBarPopup() -> Bool {
        guard let screen = activeMenuBarScreen() else { return MenuBarItemMover.hasAnyOpenPopupMenu() }
        let ctx = MenuBarItemDiscovery.ScreenContext(screen: screen)
        return MenuBarItemMover.hasAnyOpenPopupMenu(menuBarHeight: ctx.menuBarHeight, menuBarTopCG: ctx.cgScreenFrame.minY)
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

    private func controlWindowIDs() -> Set<CGWindowID> {
        Set(([toggleItem, hiddenSeparatorItem, alwaysHiddenSeparatorItem] + macOS27FillerItems).compactMap {
            Self.validWindowID(for: $0?.button?.window)
        })
    }

    private func controlFrameCG(for item: NSStatusItem?, role: MenuBarControlRole? = nil,
                                screenContext ctx: MenuBarItemDiscovery.ScreenContext) -> CGRect? {
        guard let win = item?.button?.window else { return nil }
        let cg: CGRect
        if let wid = Self.validWindowID(for: win), let live = MenuBarItemDiscovery.liveFrame(forWindowID: wid) {
            cg = live
        } else if let role, let slot = cachedControlSlotFrames[role.autosaveName], !slot.isEmpty {
            cg = slot
        } else {
            let f = win.frame
            guard f.width > 0, f.height > 0 else { return nil }
            cg = CGRect(x: f.minX, y: ctx.primaryTop - f.maxY, width: f.width, height: f.height)
        }
        let sf = ctx.cgScreenFrame, h = ctx.menuBarHeight
        guard cg.minY >= sf.minY - 6, cg.minY <= sf.minY + h + 6 else { return nil }
        let onOther: (CGFloat) -> Bool = { x in
            ctx.otherScreenCGFrames.contains { o in
                x >= o.minX - 2 && x <= o.maxX + 4 && cg.minY >= o.minY - 6 && cg.minY <= o.minY + h + 6
            }
        }
        if cg.width >= 2_000 {
            return onOther(cg.maxX) ? nil : cg
        }
        if cg.midX >= sf.minX - 4 && cg.midX <= sf.maxX + 4 { return cg }
        return (cg.maxX < sf.minX + 2 && !onOther(cg.midX)) ? cg : nil
    }

    private func toggleAnchorMidXAppKit(on screen: NSScreen) -> CGFloat {
        if let w = toggleItem?.button?.window, w.screen == screen, w.frame.width > 0 { return w.frame.midX }
        return screen.frame.maxX - 180
    }

    private func isPointInsideSecondaryBar(_ pt: NSPoint) -> Bool {
        isSecondaryBarVisible && (MenuBarSecondaryBarController.shared.panelFrame?.insetBy(dx: -4, dy: -4).contains(pt) == true)
    }
}
