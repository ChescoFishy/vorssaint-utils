// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import Combine
import Darwin
import EventKit
import QuartzCore

/// Background EventKit reader owned by MenuBarActivitiesService so the Calendar
/// widget works independently of whether Dynamic Island is installed.
private actor MenuBarActivityCalendarReader {
    private lazy var store = EKEventStore()

    var hasFullAccess: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess
    }

    func readUpcoming(leadHours: Int) -> [NotchCalendarEvent] {
        guard !Task.isCancelled, hasFullAccess else { return [] }
        let now = Date()
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        let endOfToday = cal.date(byAdding: .day, value: 1, to: start) ?? now.addingTimeInterval(86_400)
        let horizon = max(endOfToday, now.addingTimeInterval(TimeInterval(leadHours) * 3600))
        let predicate = store.predicateForEvents(withStart: start, end: horizon, calendars: nil)
        return store.events(matching: predicate).compactMap { event in
            guard event.status != .canceled,
                  event.attendees?.contains(where: { $0.isCurrentUser && $0.participantStatus == .declined }) != true,
                  let identifier = event.eventIdentifier,
                  let startDate = event.startDate,
                  let endDate = event.endDate else { return nil }
            let recurring = event.hasRecurrenceRules || event.isDetached
            let countdownKey = NotchCalendarSupport.countdownKey(
                identifier: identifier,
                occurrence: recurring ? event.occurrenceDate ?? startDate : nil
            )
            return NotchCalendarEvent(
                id: identifier + ":" + String(startDate.timeIntervalSinceReferenceDate),
                title: event.title ?? "",
                calendar: event.calendar.title,
                start: startDate,
                end: endDate,
                allDay: event.isAllDay,
                location: event.location ?? "",
                meetingURL: NotchCalendarSupport.meetingURL(
                    url: event.url,
                    location: event.location ?? "",
                    notes: event.notes
                ),
                calendarItemIdentifier: event.calendarItemIdentifier,
                recurring: recurring,
                countdownKey: countdownKey
            )
        }
    }
}

/// Owns all pinned Menu Bar Activities status items, their on-demand data
/// providers, periodic refresh timers, and native dropdown menus.
final class MenuBarActivitiesService: NSObject, ObservableObject, NSMenuDelegate {
    static let shared = MenuBarActivitiesService()

    @Published private(set) var items: [MenuBarActivityItem] = []

    final class MenuContext {
        enum Kind {
            case activity(UUID)
            case folderSubmenu(url: URL, depth: Int, visitedCanonicalPaths: Set<String>, config: MenuBarFolderConfig)
        }
        let kind: Kind

        init(kind: Kind) {
            self.kind = kind
        }
    }

    private struct ButtonRenderState: Equatable {
        let style: MenuBarActivityDisplayStyle
        let symbolName: String
        let text: String
        let tooltip: String
        let usesMonospacedDigits: Bool
        let length: CGFloat
        let liquidGlass: Bool
    }

    /// Pass-through Liquid Glass capsule hosted inside an NSStatusBarButton on
    /// macOS 26+. Embedding the icon and label inside `NSGlassEffectView.contentView`
    /// gives real Liquid Glass refraction and keeps rotation transitions clipped
    /// cleanly to the glass bounds while letting all clicks and Command-drags pass
    /// directly through to the status item button.
    private final class StatusItemGlassChrome {
        let rootView: NSView
        let contentHost: NSView
        let stackView: NSStackView
        let imageView: NSImageView
        let textField: NSTextField

        static let pillHeight: CGFloat = 20

        init?() {
#if compiler(>=6.2)
            guard #available(macOS 26.0, *) else { return nil }
            let glass = PassThroughGlassEffectView()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.style = .regular
            glass.cornerRadius = Self.pillHeight / 2

            let host = PassThroughContentView()
            host.translatesAutoresizingMaskIntoConstraints = false
            host.wantsLayer = true
            host.layer?.masksToBounds = true

            let imageView = PassThroughImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.imageScaling = .scaleProportionallyDown
            imageView.contentTintColor = .labelColor
            imageView.setContentHuggingPriority(.required, for: .horizontal)
            imageView.setContentCompressionResistancePriority(.required, for: .horizontal)

            let label = PassThroughLabel(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.alignment = .center
            label.textColor = .labelColor
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

            let stack = PassThroughStackView(views: [imageView, label])
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 4

            host.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: host.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: host.centerYAnchor),
                stack.leadingAnchor.constraint(greaterThanOrEqualTo: host.leadingAnchor, constant: 6),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor, constant: -6),
            ])

            glass.contentView = host
            self.rootView = glass
            self.contentHost = host
            self.stackView = stack
            self.imageView = imageView
            self.textField = label
#else
            return nil
#endif
        }

        func install(in button: NSStatusBarButton) {
            guard rootView.superview !== button else { return }
            rootView.removeFromSuperview()
            button.addSubview(rootView)
            NSLayoutConstraint.activate([
                rootView.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 2),
                rootView.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2),
                rootView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                rootView.heightAnchor.constraint(equalToConstant: Self.pillHeight),
            ])
        }

        func uninstall() {
            rootView.removeFromSuperview()
        }

        func apply(style: MenuBarActivityDisplayStyle, image: NSImage?, text: String, font: NSFont) {
            switch style {
            case .icon:
                imageView.image = image
                imageView.isHidden = false
                textField.stringValue = ""
                textField.isHidden = true
            case .text:
                imageView.image = nil
                imageView.isHidden = true
                textField.font = font
                textField.stringValue = text
                textField.isHidden = false
            case .iconAndText:
                imageView.image = image
                imageView.isHidden = false
                textField.font = font
                textField.stringValue = text
                textField.isHidden = false
            }
        }
    }

#if compiler(>=6.2)
    @available(macOS 26.0, *)
    private final class PassThroughGlassEffectView: NSGlassEffectView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
#endif

    private final class PassThroughContentView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private final class PassThroughStackView: NSStackView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private final class PassThroughImageView: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private final class PassThroughLabel: NSTextField {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    // Status items & menu contexts
    private var statusItems: [UUID: NSStatusItem] = [:]
    private var statusGlassChrome: [UUID: StatusItemGlassChrome] = [:]
    private var lastButtonStates: [UUID: ButtonRenderState] = [:]
    private var lastDisplayedRotatingSlotID: [UUID: UUID] = [:]
    let menuContexts = NSMapTable<NSMenu, MenuContext>.weakToStrongObjects()
    private var openMenuIDs = Set<ObjectIdentifier>()

    // Preference diffing cache (prevents JSON decoding on unrelated UserDefaults writes)
    private var lastShouldShow: Bool?
    private var lastEncodedItemsData: Data?
    private var lastLiquidGlass: Bool?
    private var isDisplayAsleep = false

    var isLiquidGlassActive: Bool {
        MenuBarActivitiesSupport.usesLiquidGlass(
            enabled: UserDefaults.standard.bool(forKey: DefaultsKey.menuBarActivitiesLiquidGlass),
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        )
    }

    struct RotatingRuntimeState {
        var currentSlotIndex: Int = 0
        var isPaused: Bool = false
        var lastAdvancedAt: Date = Date()
    }

    // Live cached readings per provider family (only populated while demanded)
    private(set) var latestAgentSnapshot = AgentUsageSnapshot()
    private(set) var calendarEvents: [NotchCalendarEvent] = []
    private(set) var calendarHasAccess = false
    private(set) var timerStates: [UUID: MenuBarActivityTimerState] = [:]
    private(set) var rotatingStates: [UUID: RotatingRuntimeState] = [:]
    private(set) var listeningPorts: [PortManagerEntry] = []
    private(set) var peripheralDevices: [PeripheralBatteryDevice] = []

    // Observers & demand-driven provider resources
    private var defaultsObserver: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var systemClockObservers: [NSObjectProtocol] = []
    private var languageCancellable: AnyCancellable?

    private var agentCancellable: AnyCancellable?
    private var agentDemanded = false
    private var agentTickTimer: Timer?

    private var calendarReader: MenuBarActivityCalendarReader?
    private var calendarTask: Task<Void, Never>?
    private var calendarTickTimer: Timer?
    private var calendarObservers: [NSObjectProtocol] = []
    private var calendarPermCancellable: AnyCancellable?

    private var timerTickTimer: Timer?
    private var rotationTickTimer: Timer?

    private var portsTimer: Timer?
    private var portsRefreshInterval: Int = 0
    private var portsRefreshing = false

    private var clockTimer: Timer?
    private var clockShowsSeconds: Bool?

    private var peripheralSampler: PeripheralBatterySampler?
    private var peripheralTimer: Timer?
    private var peripheralRefreshInterval: Int = 0
    private let peripheralQueue = DispatchQueue(label: "com.vorssaint.menubar-activities.peripherals", qos: .utility)

    // Reusable image & font caches (main thread only)
    private static let emptyStatusImage = NSImage()
    private static var statusBarSymbolCache: [String: NSImage] = [:]
    private static var menuSymbolCache: [String: NSImage] = [:]
    private static var symbolExistenceCache: [String: Bool] = [:]
    private static let finderAppIcon: NSImage? = {
        let path = "/System/Library/CoreServices/Finder.app"
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let raw = NSWorkspace.shared.icon(forFile: path)
        let copy = (raw.copy() as? NSImage) ?? raw
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }()
    private static let workspaceIconCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()
    private static let menuBarRegularFont = NSFont.menuBarFont(ofSize: 0)
    private static let menuBarMonospacedFont = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.menuBarFont(ofSize: 0).pointSize,
        weight: .regular
    )

    private override init() {
        super.init()
        reloadItemsFromDefaults(force: true)

        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            self?.handleDefaultsDidChange()
        }

        languageCancellable = L10n.shared.$language
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                self?.refreshAllButtons()
            }

        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
            workspaceObservers.append(
                wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.handleDisplaySleep()
                }
            )
        }
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            workspaceObservers.append(
                wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.handleDisplayWake()
                }
            )
        }
        workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.refreshAllButtons()
            }
        )

        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange] {
            systemClockObservers.append(
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.handleClockOrTimeZoneChange()
                }
            )
        }
    }

    deinit {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { wsCenter.removeObserver(observer) }
        for observer in systemClockObservers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: - Lifecycle & Persistence

    private func handleDefaultsDidChange() {
        let defaults = UserDefaults.standard
        let shouldShow = AppFeature.menuBarActivities.isAvailable
            && defaults.bool(forKey: DefaultsKey.menuBarActivitiesEnabled)
        let rawData = defaults.data(forKey: DefaultsKey.menuBarActivitiesItems)
        let liquidGlass = defaults.bool(forKey: DefaultsKey.menuBarActivitiesLiquidGlass)
        guard shouldShow != lastShouldShow || rawData != lastEncodedItemsData || liquidGlass != lastLiquidGlass else { return }
        lastLiquidGlass = liquidGlass
        syncWithPreferences()
    }

    private func handleDisplaySleep() {
        guard !isDisplayAsleep else { return }
        isDisplayAsleep = true
        pausePeriodicTimers()
    }

    private func handleDisplayWake() {
        guard isDisplayAsleep else { return }
        isDisplayAsleep = false
        syncWithPreferences()
    }

    private func handleClockOrTimeZoneChange() {
        guard !isDisplayAsleep else { return }
        let clockItems = items.filter { $0.isEnabled && $0.kind == .worldClock }
        guard !clockItems.isEmpty else { return }
        let needsSeconds = clockItems.contains { ($0.worldClock ?? MenuBarWorldClockConfig()).showSeconds }
        stopClockProvider()
        startClockProvider(showSeconds: needsSeconds)
        refreshButtons(matching: .worldClock)
    }

    func syncWithPreferences() {
        reloadItemsFromDefaults(force: false)

        let defaults = UserDefaults.standard
        let shouldShow = AppFeature.menuBarActivities.isAvailable
            && defaults.bool(forKey: DefaultsKey.menuBarActivitiesEnabled)
        lastShouldShow = shouldShow

        guard shouldShow else {
            tearDown()
            return
        }

        let activeItems = items.filter(\.isEnabled)
        let activeIDs = Set(activeItems.map(\.id))

        for staleID in statusItems.keys where !activeIDs.contains(staleID) {
            removeStatusItem(for: staleID)
        }
        let knownTopIDs = Set(items.map(\.id))
        let knownLeafIDs = Set(items.flatMap { item -> [UUID] in
            if item.kind == .rotating, let slots = item.rotating?.slots {
                return [item.id] + slots.map(\.id)
            }
            return [item.id]
        })
        for timerID in timerStates.keys where !knownLeafIDs.contains(timerID) {
            timerStates.removeValue(forKey: timerID)
        }
        for rotID in rotatingStates.keys where !knownTopIDs.contains(rotID) {
            rotatingStates.removeValue(forKey: rotID)
        }

        syncProviders(for: activeItems)

        for item in activeItems {
            let statusItem = statusItems[item.id] ?? installStatusItem(for: item)
            updateButton(statusItem: statusItem, for: item)
        }
    }

    func tearDown() {
        lastShouldShow = nil
        removeAllStatusItems()
        stopAllProviders()
    }

    func save(_ updatedItems: [MenuBarActivityItem]) {
        let clamped = Array(updatedItems.prefix(MenuBarActivitiesSupport.maximumItems))
            .map(MenuBarActivitiesSupport.sanitizedItem)
        let encoded = MenuBarActivitiesSupport.encode(clamped)
        lastEncodedItemsData = encoded
        items = clamped
        UserDefaults.standard.set(encoded, forKey: DefaultsKey.menuBarActivitiesItems)
        syncWithPreferences()
    }

    func upsert(_ item: MenuBarActivityItem) {
        let clean = MenuBarActivitiesSupport.sanitizedItem(item)
        guard clean.isValid else { return }
        var updated = items
        if let index = updated.firstIndex(where: { $0.id == clean.id }) {
            updated[index] = clean
        } else {
            guard updated.count < MenuBarActivitiesSupport.maximumItems else { return }
            updated.append(clean)
        }
        save(updated)
    }

    func remove(id: UUID) {
        timerStates.removeValue(forKey: id)
        rotatingStates.removeValue(forKey: id)
        save(items.filter { $0.id != id })
    }

    func setEnabled(id: UUID, isEnabled: Bool) {
        var updated = items
        guard let index = updated.firstIndex(where: { $0.id == id }) else { return }
        updated[index].isEnabled = isEnabled
        save(updated)
    }

    func move(source: UUID, to target: UUID) {
        let updated = MenuBarActivitiesSupport.reordered(items, moving: source, to: target)
        guard updated != items else { return }
        save(updated)
    }

    private func reloadItemsFromDefaults(force: Bool) {
        let rawData = UserDefaults.standard.data(forKey: DefaultsKey.menuBarActivitiesItems)
        guard force || rawData != lastEncodedItemsData else { return }
        lastEncodedItemsData = rawData
        let decoded = MenuBarActivitiesSupport.decode(rawData)
        if decoded != items {
            items = decoded
        }
    }

    // MARK: - Status Items & Memoized Rendering

    private func installStatusItem(for item: MenuBarActivityItem) -> NSStatusItem {
        let initialLength = fixedLength(for: item)
        let statusItem = NSStatusBar.system.statusItem(withLength: initialLength)
        statusItem.autosaveName = item.autosaveName
        statusItem.behavior = []
        statusItems[item.id] = statusItem
        statusItem.isVisible = true

        let menu = NSMenu(title: item.effectiveLabel)
        menu.delegate = self
        menu.autoenablesItems = false
        menuContexts.setObject(MenuContext(kind: .activity(item.id)), forKey: menu)
        statusItem.menu = menu

        if let button = statusItem.button {
            button.wantsLayer = true
            button.layer?.masksToBounds = true
            button.alignment = .center
            button.cell?.lineBreakMode = .byTruncatingTail
            button.cell?.usesSingleLineMode = true
        }
        return statusItem
    }

    private func removeStatusItem(for id: UUID) {
        lastButtonStates.removeValue(forKey: id)
        lastDisplayedRotatingSlotID.removeValue(forKey: id)
        statusGlassChrome.removeValue(forKey: id)?.uninstall()
        guard let statusItem = statusItems.removeValue(forKey: id) else { return }
        statusItem.menu = nil
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    private func removeAllStatusItems() {
        let existing = statusItems
        statusItems.removeAll()
        lastButtonStates.removeAll()
        lastDisplayedRotatingSlotID.removeAll()
        for (_, chrome) in statusGlassChrome {
            chrome.uninstall()
        }
        statusGlassChrome.removeAll()
        for (_, statusItem) in existing {
            statusItem.menu = nil
            NSStatusBar.system.removeStatusItem(statusItem)
        }
    }

    private func refreshAllButtons() {
        for item in items where item.isEnabled {
            if let statusItem = statusItems[item.id] {
                updateButton(statusItem: statusItem, for: item)
            }
        }
    }

    private func refreshButtons(matching kind: MenuBarActivityKind) {
        let now = Date()
        for item in items where item.isEnabled {
            if item.kind == kind {
                if let statusItem = statusItems[item.id] {
                    updateButton(statusItem: statusItem, for: item)
                }
            } else if item.kind == .rotating,
                      let resolved = activeRotatingSlot(for: item, now: now),
                      resolved.slot.kind == kind,
                      let statusItem = statusItems[item.id] {
                updateButton(statusItem: statusItem, for: item)
            }
        }
    }

    private func refreshButton(for id: UUID) {
        if let item = items.first(where: { $0.id == id && $0.isEnabled }),
           let statusItem = statusItems[id] {
            updateButton(statusItem: statusItem, for: item)
            return
        }
        // Also refresh any parent rotating item containing this slot ID (e.g. a timer slot).
        for item in items where item.isEnabled && item.kind == .rotating {
            if item.rotating?.enabledSlots.contains(where: { $0.id == id }) == true,
               let statusItem = statusItems[item.id] {
                updateButton(statusItem: statusItem, for: item)
            }
        }
    }

    private func updateButton(statusItem: NSStatusItem, for item: MenuBarActivityItem) {
        let glassActive = isLiquidGlassActive
        let fixedLength = fixedLength(for: item, liquidGlass: glassActive)
        if abs(statusItem.length - fixedLength) > 0.5 {
            statusItem.length = fixedLength
        }
        if !statusItem.isVisible {
            statusItem.isVisible = true
        }
        guard let button = statusItem.button else { return }

        let presentation = buttonPresentation(for: item)
        let effectiveStyle: MenuBarActivityDisplayStyle =
            presentation.text.isEmpty ? .icon : item.displayStyle

        let nextState = ButtonRenderState(
            style: effectiveStyle,
            symbolName: presentation.symbolName,
            text: effectiveStyle == .icon ? "" : presentation.text,
            tooltip: presentation.tooltip,
            usesMonospacedDigits: presentation.usesMonospacedDigits,
            length: fixedLength,
            liquidGlass: glassActive
        )

        // Track rotating slot switches so transitions animate only on actual slot changes.
        let currentSlotID: UUID? = item.kind == .rotating
            ? activeRotatingSlot(for: item, now: Date())?.slot.id
            : nil
        let previousSlotID = lastDisplayedRotatingSlotID[item.id]
        let didSwitchRotatingSlot = item.kind == .rotating
            && previousSlotID != nil
            && currentSlotID != nil
            && previousSlotID != currentSlotID
        if let currentSlotID {
            lastDisplayedRotatingSlotID[item.id] = currentSlotID
        }

        guard lastButtonStates[item.id] != nextState else { return }
        lastButtonStates[item.id] = nextState

        button.alignment = .center
        button.toolTip = nextState.tooltip

        if glassActive, let chrome = statusGlassChrome[item.id] ?? StatusItemGlassChrome() {
            statusGlassChrome[item.id] = chrome
            chrome.install(in: button)

            // Clear button's own title/image so only the glass-embedded content draws.
            button.image = Self.emptyStatusImage
            button.imagePosition = .noImage
            button.title = ""

            if didSwitchRotatingSlot,
               let animation = item.rotating?.transitionAnimation {
                Self.applyRotationTransition(animation, to: chrome.contentHost)
            }

            let symbolImage = nextState.style == .text
                ? nil
                : Self.statusBarSymbolImage(named: nextState.symbolName)
            let font = Self.menuBarFont(monospacedDigits: nextState.usesMonospacedDigits)
            chrome.apply(style: nextState.style, image: symbolImage, text: nextState.text, font: font)
            return
        }

        if let chrome = statusGlassChrome.removeValue(forKey: item.id) {
            chrome.uninstall()
        }

        if didSwitchRotatingSlot,
           let animation = item.rotating?.transitionAnimation {
            Self.applyRotationTransition(animation, to: button)
        }

        switch nextState.style {
        case .icon:
            button.image = Self.statusBarSymbolImage(named: nextState.symbolName)
            button.imagePosition = .imageOnly
            button.title = ""
        case .text:
            button.image = Self.emptyStatusImage
            button.imagePosition = .noImage
            button.font = Self.menuBarFont(monospacedDigits: nextState.usesMonospacedDigits)
            button.title = nextState.text
        case .iconAndText:
            button.image = Self.statusBarSymbolImage(named: nextState.symbolName)
            button.imagePosition = .imageLeading
            button.font = Self.menuBarFont(monospacedDigits: nextState.usesMonospacedDigits)
            button.title = nextState.text
        }
    }

    private func fixedLength(for item: MenuBarActivityItem, liquidGlass: Bool? = nil) -> CGFloat {
        let strings = FeatureStrings.menuBarActivities(L10n.shared.language)
        return MenuBarActivitiesSupport.fixedStatusItemLength(
            for: item,
            liquidGlass: liquidGlass ?? isLiquidGlassActive,
            portsCountFormat: strings.portsCountFormat
        ) { text, monospaced in
            let font = Self.menuBarFont(monospacedDigits: monospaced)
            return NSAttributedString(string: text, attributes: [.font: font]).size().width
        }
    }

    private static func applyRotationTransition(_ animation: MenuBarRotationAnimation,
                                                to view: NSView) {
        guard animation != .none,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        layer.masksToBounds = true

        let transition = CATransition()
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        switch animation {
        case .none:
            return
        case .crossfade:
            transition.type = .fade
            transition.duration = 0.22
        case .slideUp:
            transition.type = .push
            transition.subtype = (layer.isGeometryFlipped || view.isFlipped) ? .fromBottom : .fromTop
            transition.duration = 0.24
        case .slideLeft:
            transition.type = .push
            transition.subtype = .fromRight
            transition.duration = 0.24
        }
        layer.add(transition, forKey: "menuBarActivityRotate")
    }

    private struct ButtonPresentation {
        let symbolName: String
        let text: String
        let tooltip: String
        let usesMonospacedDigits: Bool
    }

    private func buttonPresentation(for item: MenuBarActivityItem) -> ButtonPresentation {
        let strings = FeatureStrings.menuBarActivities(L10n.shared.language)
        let now = Date()
        let customLabel = MenuBarActivitiesSupport.sanitizedLabel(item.label)

        switch item.kind {
        case .finderFolder:
            let path = item.folder?.path ?? ""
            let label = item.effectiveLabel
            let abbrev = MenuBarActivitiesSupport.abbreviatedPath(path)
            let tooltip = label == (item.folder?.folderName ?? "") ? abbrev : "\(label) — \(abbrev)"
            return ButtonPresentation(
                symbolName: item.effectiveSymbolName,
                text: label,
                tooltip: tooltip,
                usesMonospacedDigits: false
            )

        case .aiAgents:
            let config = item.aiAgents ?? MenuBarAIAgentsConfig()
            let summary = MenuBarActivitiesSupport.summarizeAgentUsage(
                snapshot: latestAgentSnapshot,
                config: config,
                now: now
            )
            let readout = customLabel.isEmpty ? summary.menuBarText : "\(customLabel) \(summary.menuBarText)"
            let providerTitle = summary.activeProvider?.displayName ?? strings.kindAIAgents
            return ButtonPresentation(
                symbolName: item.effectiveSymbolName,
                text: readout,
                tooltip: "\(providerTitle): \(summary.menuBarText)",
                usesMonospacedDigits: true
            )

        case .calendarEvent:
            let config = item.calendar ?? MenuBarCalendarConfig()
            if !calendarHasAccess {
                return ButtonPresentation(
                    symbolName: item.effectiveSymbolName,
                    text: customLabel.isEmpty ? strings.kindCalendar : customLabel,
                    tooltip: strings.calendarPermissionNeeded,
                    usesMonospacedDigits: false
                )
            }
            let summary = MenuBarActivitiesSupport.summarizeCalendar(
                events: calendarEvents,
                config: config,
                now: now,
                nowLabel: strings.calendarNowLabel,
                emptyLabel: strings.calendarNoEvents
            )
            let readout = customLabel.isEmpty ? summary.menuBarText : "\(customLabel) · \(summary.menuBarText)"
            return ButtonPresentation(
                symbolName: item.effectiveSymbolName,
                text: readout,
                tooltip: summary.highlightedEvent?.title ?? strings.calendarNoEvents,
                usesMonospacedDigits: true
            )

        case .timer:
            let state = timerStates[item.id] ?? MenuBarActivityTimerState()
            let clock = state.displayClock(at: now)
            let text: String
            if let clock {
                if state.completed {
                    text = "\(strings.timerFinishedTitle)!"
                } else {
                    text = customLabel.isEmpty ? clock : "\(customLabel) \(clock)"
                }
            } else {
                text = customLabel
            }
            let tooltip = clock.map { "\(strings.kindTimer): \($0)" } ?? strings.kindTimer
            return ButtonPresentation(
                symbolName: item.effectiveSymbolName,
                text: text,
                tooltip: tooltip,
                usesMonospacedDigits: true
            )

        case .listeningPorts:
            let config = item.ports ?? MenuBarPortsConfig()
            let summary = MenuBarActivitiesSupport.summarizePorts(entries: listeningPorts, config: config)
            let text: String
            if !customLabel.isEmpty {
                text = "\(customLabel) \(summary.menuBarText)"
            } else if item.displayStyle == .text {
                text = String(format: strings.portsCountFormat, summary.entries.count)
            } else {
                text = summary.menuBarText
            }
            return ButtonPresentation(
                symbolName: item.effectiveSymbolName,
                text: text,
                tooltip: "\(strings.kindListeningPorts): \(String(format: strings.portsCountFormat, summary.entries.count))",
                usesMonospacedDigits: true
            )

        case .worldClock:
            let config = item.worldClock ?? MenuBarWorldClockConfig()
            let menuBarText = MenuBarActivitiesSupport.formatWorldClockMenuBarText(
                config: config,
                customLabel: item.label,
                now: now
            )
            return ButtonPresentation(
                symbolName: item.effectiveSymbolName,
                text: menuBarText,
                tooltip: "\(strings.kindWorldClock): \(config.timeZoneIdentifier)",
                usesMonospacedDigits: true
            )

        case .peripheralBattery:
            let config = item.peripheralBattery ?? MenuBarPeripheralBatteryConfig()
            let summary = MenuBarActivitiesSupport.summarizePeripheralBattery(
                devices: peripheralDevices,
                config: config
            )
            let useDynamicSymbol = item.symbolName.isEmpty || item.symbolName == MenuBarActivityKind.peripheralBattery.defaultSymbolName
            let symbol = useDynamicSymbol ? summary.symbolName : item.effectiveSymbolName
            let text = customLabel.isEmpty ? summary.menuBarText : "\(customLabel) \(summary.menuBarText)"
            let tooltip = summary.highlightedDevice.map { "\($0.name): \($0.percent)%" } ?? strings.peripheralNoneConnected
            return ButtonPresentation(
                symbolName: symbol,
                text: text,
                tooltip: tooltip,
                usesMonospacedDigits: true
            )

        case .rotating:
            guard let resolved = activeRotatingSlot(for: item, now: now) else {
                return ButtonPresentation(
                    symbolName: item.effectiveSymbolName,
                    text: customLabel,
                    tooltip: strings.kindRotating,
                    usesMonospacedDigits: false
                )
            }
            let slotPresentation = buttonPresentation(for: resolved.slot)
            let text = customLabel.isEmpty
                ? slotPresentation.text
                : (slotPresentation.text.isEmpty ? customLabel : "\(customLabel) · \(slotPresentation.text)")
            let tooltip = String(
                format: strings.rotatingShowingFormat,
                resolved.index + 1,
                resolved.totalCount,
                slotPresentation.tooltip
            )
            return ButtonPresentation(
                symbolName: slotPresentation.symbolName,
                text: text,
                tooltip: tooltip,
                usesMonospacedDigits: slotPresentation.usesMonospacedDigits
            )
        }
    }

    // MARK: - Rotating Loop Helpers

    func activeRotatingSlot(for item: MenuBarActivityItem, now: Date) -> (slot: MenuBarActivityItem, index: Int, totalCount: Int)? {
        guard item.kind == .rotating, let config = item.rotating else { return nil }
        let slots = config.enabledSlots
        guard !slots.isEmpty else { return nil }
        let state = rotatingStates[item.id] ?? RotatingRuntimeState()
        let eligible = eligibleSlotIndices(for: slots, skipIdle: config.skipIdleSlots, now: now)
        guard let index = MenuBarActivitiesSupport.resolvedRotatingIndex(
            current: state.currentSlotIndex,
            slotCount: slots.count,
            eligibleIndices: eligible
        ) else { return nil }
        return (slots[index], index, slots.count)
    }

    private func eligibleSlotIndices(for slots: [MenuBarActivityItem], skipIdle: Bool, now: Date) -> [Int] {
        guard skipIdle else { return Array(slots.indices) }
        return slots.indices.filter { isSlotNonIdle(slots[$0], now: now) }
    }

    private func isSlotNonIdle(_ slot: MenuBarActivityItem, now: Date) -> Bool {
        switch slot.kind {
        case .finderFolder, .worldClock, .rotating:
            return true
        case .timer:
            return timerStates[slot.id]?.isActive == true
        case .calendarEvent:
            guard calendarHasAccess else { return true }
            let cfg = slot.calendar ?? MenuBarCalendarConfig()
            return MenuBarActivitiesSupport.summarizeCalendar(events: calendarEvents, config: cfg, now: now).highlightedEvent != nil
        case .peripheralBattery:
            let cfg = slot.peripheralBattery ?? MenuBarPeripheralBatteryConfig()
            return MenuBarActivitiesSupport.summarizePeripheralBattery(devices: peripheralDevices, config: cfg).highlightedDevice != nil
        case .listeningPorts:
            let cfg = slot.ports ?? MenuBarPortsConfig()
            return !MenuBarActivitiesSupport.summarizePorts(entries: listeningPorts, config: cfg).entries.isEmpty
        case .aiAgents:
            let cfg = slot.aiAgents ?? MenuBarAIAgentsConfig()
            return !MenuBarActivitiesSupport.summarizeAgentUsage(snapshot: latestAgentSnapshot, config: cfg, now: now).providers.isEmpty
        }
    }

    // MARK: - On-Demand Data Providers

    private func syncProviders(for activeItems: [MenuBarActivityItem]) {
        if isDisplayAsleep {
            pausePeriodicTimers()
            return
        }

        let leafItems = MenuBarActivitiesSupport.effectiveActiveLeafItems(from: activeItems)

        // 1. AI Agents
        let agentItems = leafItems.filter { $0.kind == .aiAgents }
        if !agentItems.isEmpty {
            let needsCountdownTick = agentItems.contains { ($0.aiAgents ?? MenuBarAIAgentsConfig()).needsCountdownTick }
            startAgentsProviderIfNeeded(needsCountdownTick: needsCountdownTick)
        } else {
            stopAgentsProvider()
        }

        // 2. Calendar
        if leafItems.contains(where: { $0.kind == .calendarEvent }) {
            startCalendarProviderIfNeeded()
        } else {
            stopCalendarProvider()
        }

        // 3. Timer
        syncTimerTicker(activeTimerItems: leafItems.filter { $0.kind == .timer })

        // 4. Listening Ports
        let portItems = leafItems.filter { $0.kind == .listeningPorts }
        if !portItems.isEmpty {
            let interval = portItems.map { ($0.ports ?? MenuBarPortsConfig()).refreshIntervalSeconds }.min() ?? 10
            startPortsProvider(intervalSeconds: interval)
        } else {
            stopPortsProvider()
        }

        // 5. World Clock
        let clockItems = leafItems.filter { $0.kind == .worldClock }
        if !clockItems.isEmpty {
            let needsSeconds = clockItems.contains { ($0.worldClock ?? MenuBarWorldClockConfig()).showSeconds }
            startClockProvider(showSeconds: needsSeconds)
        } else {
            stopClockProvider()
        }

        // 6. Peripheral Battery
        let batteryItems = leafItems.filter { $0.kind == .peripheralBattery }
        if !batteryItems.isEmpty {
            let interval = batteryItems.map { ($0.peripheralBattery ?? MenuBarPeripheralBatteryConfig()).refreshIntervalSeconds }.min() ?? 60
            startPeripheralProvider(intervalSeconds: interval)
        } else {
            stopPeripheralProvider()
        }

        // 7. Rotating loops
        syncRotationTicker(activeRotatingItems: activeItems.filter { $0.kind == .rotating })
    }

    private func pausePeriodicTimers() {
        agentTickTimer?.invalidate()
        agentTickTimer = nil
        calendarTickTimer?.invalidate()
        calendarTickTimer = nil
        timerTickTimer?.invalidate()
        timerTickTimer = nil
        rotationTickTimer?.invalidate()
        rotationTickTimer = nil
        portsTimer?.invalidate()
        portsTimer = nil
        portsRefreshInterval = 0
        clockTimer?.invalidate()
        clockTimer = nil
        clockShowsSeconds = nil
        peripheralTimer?.invalidate()
        peripheralTimer = nil
        peripheralRefreshInterval = 0
    }

    private func stopAllProviders() {
        stopAgentsProvider()
        stopCalendarProvider()
        stopTimerTicker()
        stopRotationTicker()
        stopPortsProvider()
        stopClockProvider()
        stopPeripheralProvider()
    }

    // AI Agents Provider
    private func startAgentsProviderIfNeeded(needsCountdownTick: Bool) {
        if !agentDemanded {
            agentDemanded = true
            let service = AgentUsageService.shared
            service.setMenuBarActivitiesDemand(true)
            latestAgentSnapshot = service.snapshot
            agentCancellable = service.$snapshot
                .receive(on: DispatchQueue.main)
                .sink { [weak self] snapshot in
                    self?.latestAgentSnapshot = snapshot
                    self?.refreshButtons(matching: .aiAgents)
                }
        }
        if needsCountdownTick {
            if agentTickTimer == nil {
                let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                    self?.refreshButtons(matching: .aiAgents)
                }
                timer.tolerance = 5
                RunLoop.main.add(timer, forMode: .common)
                agentTickTimer = timer
            }
        } else {
            agentTickTimer?.invalidate()
            agentTickTimer = nil
        }
    }

    private func stopAgentsProvider() {
        agentTickTimer?.invalidate()
        agentTickTimer = nil
        agentCancellable?.cancel()
        agentCancellable = nil
        if agentDemanded {
            agentDemanded = false
            AgentUsageService.shared.setMenuBarActivitiesDemand(false)
        }
    }

    // Calendar Provider
    private func startCalendarProviderIfNeeded() {
        if calendarReader == nil {
            calendarReader = MenuBarActivityCalendarReader()
            for name in [Notification.Name.EKEventStoreChanged, NSApplication.didBecomeActiveNotification,
                         .NSSystemClockDidChange, .NSSystemTimeZoneDidChange, .NSCalendarDayChanged] {
                calendarObservers.append(
                    NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                        self?.refreshCalendarEvents()
                    }
                )
            }
            calendarPermCancellable = Permissions.shared.$calendarAccess
                .removeDuplicates()
                .sink { [weak self] _ in
                    self?.refreshCalendarEvents()
                }
            refreshCalendarEvents()
        }
        if calendarTickTimer == nil {
            let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                self?.refreshButtons(matching: .calendarEvent)
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            calendarTickTimer = timer
        }
    }

    private func stopCalendarProvider() {
        calendarTickTimer?.invalidate()
        calendarTickTimer = nil
        calendarTask?.cancel()
        calendarTask = nil
        calendarPermCancellable?.cancel()
        calendarPermCancellable = nil
        for observer in calendarObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        calendarObservers.removeAll()
        calendarReader = nil
        calendarEvents = []
    }

    func refreshCalendarEvents() {
        guard let reader = calendarReader else { return }
        let maxLeadHours = MenuBarActivitiesSupport.effectiveActiveLeafItems(from: items)
            .filter { $0.kind == .calendarEvent }
            .map { ($0.calendar ?? MenuBarCalendarConfig()).leadHours }
            .max() ?? 12
        calendarTask?.cancel()
        calendarTask = Task { [weak self] in
            let hasAccess = await reader.hasFullAccess
            let events = hasAccess ? await reader.readUpcoming(leadHours: maxLeadHours) : []
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                let changed = self.calendarHasAccess != hasAccess || self.calendarEvents != events
                self.calendarHasAccess = hasAccess
                self.calendarEvents = events
                if changed {
                    self.refreshButtons(matching: .calendarEvent)
                }
            }
        }
    }

    // Timer Ticker
    private func syncTimerTicker(activeTimerItems: [MenuBarActivityItem]) {
        guard !isDisplayAsleep else {
            stopTimerTicker()
            return
        }
        let hasRunning = activeTimerItems.contains { timerStates[$0.id]?.isRunning == true }
        if hasRunning {
            guard timerTickTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.tickTimers()
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            timerTickTimer = timer
        } else {
            stopTimerTicker()
        }
    }

    private func stopTimerTicker() {
        timerTickTimer?.invalidate()
        timerTickTimer = nil
    }

    private func tickTimers() {
        let now = Date()
        var anyRunning = false
        let leafTimers = MenuBarActivitiesSupport.effectiveActiveLeafItems(from: items)
            .filter { $0.kind == .timer }
        for item in leafTimers {
            guard var state = timerStates[item.id] else { continue }
            let didFinish = state.tick(now: now)
            timerStates[item.id] = state
            if didFinish {
                let config = item.timer ?? MenuBarTimerConfig()
                if config.playSound {
                    NSSound(named: NSSound.Name("Glass"))?.play()
                }
            }
            if state.isRunning {
                anyRunning = true
            }
            refreshButton(for: item.id)
        }
        if !anyRunning {
            stopTimerTicker()
        }
    }

    // Rotation Ticker
    private func syncRotationTicker(activeRotatingItems: [MenuBarActivityItem]) {
        guard !isDisplayAsleep else {
            stopRotationTicker()
            return
        }
        let needsTicker = activeRotatingItems.contains { item in
            let slotsCount = item.rotating?.enabledSlots.count ?? 0
            let paused = rotatingStates[item.id]?.isPaused ?? false
            return slotsCount > 1 && !paused
        }
        if needsTicker {
            guard rotationTickTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.tickRotations()
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            rotationTickTimer = timer
        } else {
            stopRotationTicker()
        }
    }

    private func stopRotationTicker() {
        rotationTickTimer?.invalidate()
        rotationTickTimer = nil
    }

    private func tickRotations() {
        let now = Date()
        for item in items where item.isEnabled && item.kind == .rotating {
            guard let config = item.rotating else { continue }
            let slots = config.enabledSlots
            guard slots.count > 1 else { continue }
            var state = rotatingStates[item.id] ?? RotatingRuntimeState(currentSlotIndex: 0, isPaused: false, lastAdvancedAt: now)
            guard !state.isPaused else { continue }
            // Never swap the visible slot while the user is interacting with its menu.
            if let menu = statusItems[item.id]?.menu, openMenuIDs.contains(ObjectIdentifier(menu)) {
                continue
            }
            guard now.timeIntervalSince(state.lastAdvancedAt) >= TimeInterval(config.rotationIntervalSeconds) else {
                if rotatingStates[item.id] == nil {
                    rotatingStates[item.id] = state
                }
                continue
            }
            let eligible = eligibleSlotIndices(for: slots, skipIdle: config.skipIdleSlots, now: now)
            if let nextIndex = MenuBarActivitiesSupport.nextRotatingIndex(
                current: state.currentSlotIndex,
                slotCount: slots.count,
                eligibleIndices: eligible
            ) {
                state.currentSlotIndex = nextIndex
            }
            state.lastAdvancedAt = now
            rotatingStates[item.id] = state
            if let statusItem = statusItems[item.id] {
                updateButton(statusItem: statusItem, for: item)
            }
        }
    }

    // Listening Ports Provider
    private func startPortsProvider(intervalSeconds: Int) {
        if portsTimer != nil, portsRefreshInterval == intervalSeconds { return }
        portsTimer?.invalidate()
        portsRefreshInterval = intervalSeconds
        refreshListeningPorts()
        let timer = Timer(timeInterval: TimeInterval(intervalSeconds), repeats: true) { [weak self] _ in
            self?.refreshListeningPorts()
        }
        timer.tolerance = min(5, TimeInterval(intervalSeconds) * 0.25)
        RunLoop.main.add(timer, forMode: .common)
        portsTimer = timer
    }

    private func stopPortsProvider() {
        portsTimer?.invalidate()
        portsTimer = nil
        portsRefreshInterval = 0
        listeningPorts = []
    }

    func refreshListeningPorts() {
        guard !portsRefreshing else { return }
        portsRefreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let entries = Self.fetchListeningPortsSnapshot()
            DispatchQueue.main.async {
                guard let self else { return }
                self.portsRefreshing = false
                if let entries, entries != self.listeningPorts {
                    self.listeningPorts = entries
                    self.refreshButtons(matching: .listeningPorts)
                }
            }
        }
    }

    private static func fetchListeningPortsSnapshot() -> [PortManagerEntry]? {
        let result = Shell.run("/usr/sbin/lsof", PortManagerSupport.lsofArguments)
        guard result.status >= 0 else { return nil }
        // Deduplicate proc_pidinfo lookups when one process listens on multiple sockets.
        var startTimesByPID: [pid_t: UInt64?] = [:]
        return PortManagerSupport.parseLsof(result.output).map { entry in
            let startedAt: UInt64?
            if let cached = startTimesByPID[entry.pid] {
                startedAt = cached
            } else {
                let fetched = KillProcessService.startTime(for: entry.pid)
                startTimesByPID[entry.pid] = fetched
                startedAt = fetched
            }
            return PortManagerEntry(
                port: entry.port,
                protocolName: entry.protocolName,
                address: entry.address,
                pid: entry.pid,
                processName: entry.processName,
                startedAt: startedAt
            )
        }
    }

    // World Clock Provider (minute-aligned when seconds are hidden)
    private func startClockProvider(showSeconds: Bool) {
        if clockTimer != nil, clockShowsSeconds == showSeconds { return }
        clockTimer?.invalidate()
        clockShowsSeconds = showSeconds
        if showSeconds {
            let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.refreshButtons(matching: .worldClock)
            }
            timer.tolerance = 0.08
            RunLoop.main.add(timer, forMode: .common)
            clockTimer = timer
        } else {
            scheduleNextMinuteAlignedClockTick()
        }
    }

    private func scheduleNextMinuteAlignedClockTick() {
        clockTimer?.invalidate()
        let delay = MenuBarActivitiesSupport.nextMinuteAlignmentDelay(from: Date())
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self, !self.isDisplayAsleep, self.clockShowsSeconds == false else { return }
            self.refreshButtons(matching: .worldClock)
            self.scheduleNextMinuteAlignedClockTick()
        }
        timer.tolerance = 0.25
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    private func stopClockProvider() {
        clockTimer?.invalidate()
        clockTimer = nil
        clockShowsSeconds = nil
    }

    // Peripheral Battery Provider
    private func startPeripheralProvider(intervalSeconds: Int) {
        if peripheralSampler == nil {
            let sampler = PeripheralBatterySampler()
            sampler.onBluetoothRefresh = { [weak self] in
                DispatchQueue.main.async {
                    self?.refreshPeripheralBatteries()
                }
            }
            sampler.setEnabled(true)
            peripheralSampler = sampler
        }
        if peripheralTimer != nil, peripheralRefreshInterval == intervalSeconds { return }
        peripheralTimer?.invalidate()
        peripheralRefreshInterval = intervalSeconds
        refreshPeripheralBatteries()
        let timer = Timer(timeInterval: TimeInterval(intervalSeconds), repeats: true) { [weak self] _ in
            self?.refreshPeripheralBatteries()
        }
        timer.tolerance = min(10, TimeInterval(intervalSeconds) * 0.2)
        RunLoop.main.add(timer, forMode: .common)
        peripheralTimer = timer
    }

    private func stopPeripheralProvider() {
        peripheralTimer?.invalidate()
        peripheralTimer = nil
        peripheralRefreshInterval = 0
        peripheralSampler?.setEnabled(false)
        peripheralSampler = nil
        peripheralDevices = []
    }

    func refreshPeripheralBatteries() {
        guard let sampler = peripheralSampler else { return }
        peripheralQueue.async { [weak self] in
            let sample = sampler.sample(now: ProcessInfo.processInfo.systemUptime)
            DispatchQueue.main.async {
                guard let self else { return }
                guard sample.devices != self.peripheralDevices else { return }
                self.peripheralDevices = sample.devices
                self.refreshButtons(matching: .peripheralBattery)
            }
        }
    }

    // MARK: - NSMenuDelegate

    func menuHasKeyEquivalent(_ menu: NSMenu,
                              for event: NSEvent,
                              target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        // Prevent global keyboard shortcut scans from triggering menu rebuilds.
        false
    }

    func menuWillOpen(_ menu: NSMenu) {
        openMenuIDs.insert(ObjectIdentifier(menu))
    }

    func menuDidClose(_ menu: NSMenu) {
        let id = ObjectIdentifier(menu)
        openMenuIDs.remove(id)
        // Release nested folder submenus and 16x16 icons after the selected
        // item's action completes on the current run loop turn.
        guard let context = menuContexts.object(forKey: menu),
              case .activity = context.kind else { return }
        DispatchQueue.main.async { [weak self, weak menu] in
            guard let self, let menu, !self.openMenuIDs.contains(ObjectIdentifier(menu)) else { return }
            menu.removeAllItems()
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let context = menuContexts.object(forKey: menu) else { return }
        populateMenu(menu, context: context)
    }

    // MARK: - Menu Actions

    @objc func openFolderInFinder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc func openEntry(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc func revealEntryInFinder(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc func refreshAgentsAction(_ sender: NSMenuItem) {
        AgentUsageService.shared.pageDidAppear(preview: true)
    }

    @objc func openURLAction(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc func openCalendarAppAction(_ sender: NSMenuItem) {
        if let url = URL(string: "ical://") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func grantCalendarAccessAction(_ sender: NSMenuItem) {
        Permissions.shared.requestCalendar()
    }

    @objc func refreshCalendarAction(_ sender: NSMenuItem) {
        refreshCalendarEvents()
    }

    @objc func copyStringAction(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(value, forType: .string)
    }

    @objc func refreshPortsAction(_ sender: NSMenuItem) {
        refreshListeningPorts()
    }

    @objc func terminatePortProcessAction(_ sender: NSMenuItem) {
        guard let entry = sender.representedObject as? PortManagerEntry,
              let expectedStart = entry.startedAt else { return }
        guard KillProcessService.startTime(for: entry.pid) == expectedStart else {
            refreshListeningPorts()
            return
        }
        _ = Darwin.kill(entry.pid, SIGTERM)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refreshListeningPorts()
        }
    }

    @objc func refreshPeripheralsAction(_ sender: NSMenuItem) {
        refreshPeripheralBatteries()
    }

    // Timer actions
    final class TimerActionPayload {
        let itemID: UUID
        let minutes: Int
        let mode: MenuBarActivityTimerState.Mode

        init(itemID: UUID, minutes: Int = 0, mode: MenuBarActivityTimerState.Mode = .countdown) {
            self.itemID = itemID
            self.minutes = minutes
            self.mode = mode
        }
    }

    @objc func startTimerAction(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? TimerActionPayload else { return }
        var state = timerStates[payload.itemID] ?? MenuBarActivityTimerState()
        if payload.mode == .stopwatch {
            state.startStopwatch(now: Date())
        } else {
            state.startCountdown(seconds: TimeInterval(max(1, payload.minutes) * 60), mode: payload.mode, now: Date())
        }
        timerStates[payload.itemID] = state
        refreshButton(for: payload.itemID)
        syncTimerTicker(activeTimerItems: MenuBarActivitiesSupport.effectiveActiveLeafItems(from: items).filter { $0.kind == .timer })
    }

    @objc func pauseOrResumeTimerAction(_ sender: NSMenuItem) {
        guard let itemID = sender.representedObject as? UUID,
              var state = timerStates[itemID] else { return }
        let now = Date()
        if state.isRunning {
            state.pause(now: now)
        } else if state.isPaused {
            state.resume(now: now)
        }
        timerStates[itemID] = state
        refreshButton(for: itemID)
        syncTimerTicker(activeTimerItems: MenuBarActivitiesSupport.effectiveActiveLeafItems(from: items).filter { $0.kind == .timer })
    }

    @objc func resetTimerAction(_ sender: NSMenuItem) {
        guard let itemID = sender.representedObject as? UUID,
              var state = timerStates[itemID] else { return }
        state.reset(now: Date())
        timerStates[itemID] = state
        refreshButton(for: itemID)
        syncTimerTicker(activeTimerItems: MenuBarActivitiesSupport.effectiveActiveLeafItems(from: items).filter { $0.kind == .timer })
    }

    @objc func stopTimerAction(_ sender: NSMenuItem) {
        guard let itemID = sender.representedObject as? UUID else { return }
        timerStates[itemID]?.stop()
        refreshButton(for: itemID)
        syncTimerTicker(activeTimerItems: MenuBarActivitiesSupport.effectiveActiveLeafItems(from: items).filter { $0.kind == .timer })
    }

    // Rotating loop actions
    final class RotatingSwitchPayload {
        let rotatingItemID: UUID
        let targetIndex: Int

        init(rotatingItemID: UUID, targetIndex: Int) {
            self.rotatingItemID = rotatingItemID
            self.targetIndex = targetIndex
        }
    }

    func stepRotating(id: UUID, backwards: Bool) {
        guard let item = items.first(where: { $0.id == id && $0.kind == .rotating }),
              let config = item.rotating else { return }
        let slots = config.enabledSlots
        guard !slots.isEmpty else { return }
        let now = Date()
        var state = rotatingStates[id] ?? RotatingRuntimeState()
        let eligible = eligibleSlotIndices(for: slots, skipIdle: config.skipIdleSlots, now: now)
        let pool = eligible.isEmpty ? Array(slots.indices) : eligible
        if backwards {
            if let prev = pool.last(where: { $0 < state.currentSlotIndex }) {
                state.currentSlotIndex = prev
            } else if let last = pool.last {
                state.currentSlotIndex = last
            }
        } else if let next = MenuBarActivitiesSupport.nextRotatingIndex(
            current: state.currentSlotIndex,
            slotCount: slots.count,
            eligibleIndices: eligible
        ) {
            state.currentSlotIndex = next
        }
        state.lastAdvancedAt = now
        rotatingStates[id] = state
        refreshButton(for: id)
    }

    func togglePauseRotating(id: UUID) {
        var state = rotatingStates[id] ?? RotatingRuntimeState()
        state.isPaused.toggle()
        state.lastAdvancedAt = Date()
        rotatingStates[id] = state
        syncRotationTicker(activeRotatingItems: items.filter { $0.isEnabled && $0.kind == .rotating })
    }

    @objc func advanceRotatingAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        stepRotating(id: id, backwards: false)
    }

    @objc func togglePauseRotatingAction(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        togglePauseRotating(id: id)
    }

    @objc func selectRotatingSlotAction(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? RotatingSwitchPayload else { return }
        var state = rotatingStates[payload.rotatingItemID] ?? RotatingRuntimeState()
        state.currentSlotIndex = payload.targetIndex
        state.lastAdvancedAt = Date()
        rotatingStates[payload.rotatingItemID] = state
        refreshButton(for: payload.rotatingItemID)
    }

    @objc func openSettingsAction(_ sender: NSMenuItem) {
        SettingsRouter.shared.request(AppFeature.menuBarActivities.settingsDestination)
        appDelegate()?.openSettingsWindow()
    }

    // MARK: - Cached Visual Helpers

    static func symbolExists(_ name: String) -> Bool {
        guard !name.isEmpty else { return false }
        if let cached = symbolExistenceCache[name] { return cached }
        let exists = NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
        if symbolExistenceCache.count < 256 {
            symbolExistenceCache[name] = exists
        }
        return exists
    }

    static func statusBarSymbolImage(named symbolName: String) -> NSImage? {
        let name = symbolName.isEmpty ? MenuBarActivityKind.finderFolder.defaultSymbolName : symbolName
        if let cached = statusBarSymbolCache[name] { return cached }
        // Match native macOS menu bar glyph weight and optical height.
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let resolved = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: MenuBarActivityKind.finderFolder.defaultSymbolName, accessibilityDescription: nil)
        guard let image = resolved?.withSymbolConfiguration(config) else { return nil }
        image.isTemplate = true
        if statusBarSymbolCache.count < 128 {
            statusBarSymbolCache[name] = image
        }
        return image
    }

    static func finderIconImage() -> NSImage? {
        finderAppIcon ?? menuSymbolImage(named: "folder")
    }

    static func menuSymbolImage(named symbolName: String) -> NSImage? {
        if let cached = menuSymbolCache[symbolName] { return cached }
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        else { return nil }
        image.isTemplate = true
        if menuSymbolCache.count < 128 {
            menuSymbolCache[symbolName] = image
        }
        return image
    }

    static func workspaceIcon(for url: URL) -> NSImage {
        let key = url.path as NSString
        if let cached = workspaceIconCache.object(forKey: key) {
            return cached
        }
        let raw = NSWorkspace.shared.icon(forFile: url.path)
        let copy = (raw.copy() as? NSImage) ?? raw
        copy.size = NSSize(width: 16, height: 16)
        workspaceIconCache.setObject(copy, forKey: key)
        return copy
    }

    private static func menuBarFont(monospacedDigits: Bool) -> NSFont {
        monospacedDigits ? menuBarMonospacedFont : menuBarRegularFont
    }
}
