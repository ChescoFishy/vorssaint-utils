// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Supported widget types in Menu Bar Activities.
enum MenuBarActivityKind: String, Codable, CaseIterable, Identifiable {
    case finderFolder
    case aiAgents
    case calendarEvent
    case timer
    case listeningPorts
    case worldClock
    case peripheralBattery
    case rotating

    var id: String { rawValue }

    /// Kinds that can be placed inside a rotating loop (everything except rotating itself).
    static var rotatableCases: [MenuBarActivityKind] {
        allCases.filter { $0 != .rotating }
    }

    var defaultSymbolName: String {
        switch self {
        case .finderFolder: return "folder.fill"
        case .aiAgents: return "sparkles"
        case .calendarEvent: return "calendar"
        case .timer: return "timer"
        case .listeningPorts: return "network"
        case .worldClock: return "globe"
        case .peripheralBattery: return "battery.75percent"
        case .rotating: return "arrow.triangle.2.circlepath"
        }
    }

    var defaultDisplayStyle: MenuBarActivityDisplayStyle {
        switch self {
        case .finderFolder: return .icon
        case .aiAgents, .calendarEvent, .timer, .listeningPorts, .worldClock, .peripheralBattery, .rotating:
            return .iconAndText
        }
    }

    var isPeriodic: Bool {
        self != .finderFolder
    }
}

/// How an activity renders in the macOS menu bar.
enum MenuBarActivityDisplayStyle: String, Codable, CaseIterable, Identifiable {
    case icon
    case text
    case iconAndText

    var id: String { rawValue }

    static func sanitized(_ rawValue: String?) -> Self {
        rawValue.flatMap(Self.init(rawValue:)) ?? .iconAndText
    }
}

/// Sort order for entries inside a Finder Folder dropdown menu.
enum MenuBarFolderSortOrder: String, Codable, CaseIterable, Identifiable {
    case name
    case dateModified
    case dateCreated

    var id: String { rawValue }

    static func sanitized(_ rawValue: String?) -> Self {
        rawValue.flatMap(Self.init(rawValue:)) ?? .name
    }
}

/// Provider filter for the AI Agents activity.
enum MenuBarAgentProviderFilter: String, Codable, CaseIterable, Identifiable {
    case auto
    case claude
    case codex
    case opencode
    case copilot
    case cursor

    var id: String { rawValue }

    var agentProvider: AgentProvider? {
        switch self {
        case .auto: return nil
        case .claude: return .claude
        case .codex: return .codex
        case .opencode: return .opencode
        case .copilot: return .copilot
        case .cursor: return .cursor
        }
    }
}

/// Primary metric shown in the menu bar for AI Agents.
enum MenuBarAgentMetric: String, Codable, CaseIterable, Identifiable {
    case limitAndReset
    case limitPercent
    case resetCountdown
    case todayCost
    case todayTokens

    var id: String { rawValue }
}

/// Which usage limit window to highlight for AI Agents.
enum MenuBarAgentLimitFocus: String, Codable, CaseIterable, Identifiable {
    case mostUsed
    case session
    case weekly

    var id: String { rawValue }
}

/// Visual transition played when a Rotating Loop switches to the next activity.
enum MenuBarRotationAnimation: String, Codable, CaseIterable, Identifiable {
    case slideUp
    case crossfade
    case slideLeft
    case none

    var id: String { rawValue }

    static func sanitized(_ rawValue: String?) -> Self {
        rawValue.flatMap(Self.init(rawValue:)) ?? .slideUp
    }
}

// MARK: - Per-widget configuration structs

struct MenuBarFolderConfig: Codable, Equatable {
    var path: String
    var sortOrder: MenuBarFolderSortOrder
    var foldersFirst: Bool
    var showHidden: Bool

    init(path: String = "",
         sortOrder: MenuBarFolderSortOrder = .name,
         foldersFirst: Bool = true,
         showHidden: Bool = false) {
        self.path = MenuBarActivitiesSupport.standardizedPath(path)
        self.sortOrder = sortOrder
        self.foldersFirst = foldersFirst
        self.showHidden = showHidden
    }

    var url: URL {
        URL(fileURLWithPath: path, isDirectory: true)
    }

    var folderName: String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed == "/" { return "/" }
        let name = (trimmed as NSString).lastPathComponent
        return name.isEmpty ? trimmed : name
    }
}

struct MenuBarAIAgentsConfig: Codable, Equatable {
    var providerFilter: MenuBarAgentProviderFilter
    var metric: MenuBarAgentMetric
    var limitFocus: MenuBarAgentLimitFocus
    var showRemaining: Bool

    init(providerFilter: MenuBarAgentProviderFilter = .auto,
         metric: MenuBarAgentMetric = .limitAndReset,
         limitFocus: MenuBarAgentLimitFocus = .mostUsed,
         showRemaining: Bool = false) {
        self.providerFilter = providerFilter
        self.metric = metric
        self.limitFocus = limitFocus
        self.showRemaining = showRemaining
    }
    var needsCountdownTick: Bool {
        metric == .limitAndReset || metric == .resetCountdown
    }
}

struct MenuBarCalendarConfig: Codable, Equatable {
    var leadHours: Int
    var maxTitleLength: Int
    var includeAllDay: Bool

    init(leadHours: Int = 12,
         maxTitleLength: Int = 18,
         includeAllDay: Bool = false) {
        self.leadHours = MenuBarActivitiesSupport.sanitizedCalendarLeadHours(leadHours)
        self.maxTitleLength = MenuBarActivitiesSupport.sanitizedCalendarTitleLength(maxTitleLength)
        self.includeAllDay = includeAllDay
    }
}

struct MenuBarTimerConfig: Codable, Equatable {
    var pomodoroMinutes: Int
    var breakMinutes: Int
    var playSound: Bool

    init(pomodoroMinutes: Int = 25,
         breakMinutes: Int = 5,
         playSound: Bool = true) {
        self.pomodoroMinutes = min(max(pomodoroMinutes, 5), 120)
        self.breakMinutes = min(max(breakMinutes, 1), 60)
        self.playSound = playSound
    }
}

struct MenuBarPortsConfig: Codable, Equatable {
    var refreshIntervalSeconds: Int
    var portFilter: String

    init(refreshIntervalSeconds: Int = 10, portFilter: String = "") {
        self.refreshIntervalSeconds = MenuBarActivitiesSupport.sanitizedPortsRefreshInterval(refreshIntervalSeconds)
        self.portFilter = MenuBarActivitiesSupport.sanitizedPortFilter(portFilter)
    }

    var filteredPorts: Set<Int> {
        MenuBarActivitiesSupport.parsePortFilter(portFilter)
    }
}

struct MenuBarWorldClockConfig: Codable, Equatable {
    var timeZoneIdentifier: String
    var use24Hour: Bool
    var showSeconds: Bool
    var showZoneCode: Bool
    var extraTimeZones: [String]

    init(timeZoneIdentifier: String = "UTC",
         use24Hour: Bool = true,
         showSeconds: Bool = false,
         showZoneCode: Bool = true,
         extraTimeZones: [String] = MenuBarActivitiesSupport.defaultWorldClockTimeZones) {
        self.timeZoneIdentifier = MenuBarActivitiesSupport.sanitizedTimeZoneIdentifier(timeZoneIdentifier)
        self.use24Hour = use24Hour
        self.showSeconds = showSeconds
        self.showZoneCode = showZoneCode
        self.extraTimeZones = extraTimeZones
            .map(MenuBarActivitiesSupport.sanitizedTimeZoneIdentifier)
            .filter { !$0.isEmpty }
    }
}

struct MenuBarPeripheralBatteryConfig: Codable, Equatable {
    var refreshIntervalSeconds: Int
    var deviceNameFilter: String

    init(refreshIntervalSeconds: Int = 60, deviceNameFilter: String = "") {
        self.refreshIntervalSeconds = MenuBarActivitiesSupport.sanitizedPeripheralRefreshInterval(refreshIntervalSeconds)
        self.deviceNameFilter = deviceNameFilter.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct MenuBarRotatingConfig: Codable, Equatable {
    var rotationIntervalSeconds: Int
    var skipIdleSlots: Bool
    var transitionAnimation: MenuBarRotationAnimation
    var slots: [MenuBarActivityItem]

    enum CodingKeys: String, CodingKey {
        case rotationIntervalSeconds
        case skipIdleSlots
        case transitionAnimation
        case slots
    }

    init(rotationIntervalSeconds: Int = 5,
         skipIdleSlots: Bool = true,
         transitionAnimation: MenuBarRotationAnimation = .slideUp,
         slots: [MenuBarActivityItem] = MenuBarActivitiesSupport.defaultRotatingSlots()) {
        self.rotationIntervalSeconds = MenuBarActivitiesSupport.sanitizedRotationInterval(rotationIntervalSeconds)
        self.skipIdleSlots = skipIdleSlots
        self.transitionAnimation = transitionAnimation
        self.slots = MenuBarActivitiesSupport.sanitizedRotatingSlots(slots)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let interval = try container.decodeIfPresent(Int.self, forKey: .rotationIntervalSeconds) ?? 5
        let skipIdle = try container.decodeIfPresent(Bool.self, forKey: .skipIdleSlots) ?? true
        let animation = try container.decodeIfPresent(MenuBarRotationAnimation.self, forKey: .transitionAnimation) ?? .slideUp
        let decodedSlots = try container.decodeIfPresent([MenuBarActivityItem].self, forKey: .slots) ?? []
        self.init(
            rotationIntervalSeconds: interval,
            skipIdleSlots: skipIdle,
            transitionAnimation: animation,
            slots: decodedSlots
        )
    }

    var enabledSlots: [MenuBarActivityItem] {
        slots.filter { $0.isEnabled && $0.isValid && $0.kind != .rotating }
    }
}

// MARK: - Unified Activity Item

struct MenuBarActivityItem: Codable, Identifiable, Equatable {
    let id: UUID
    var kind: MenuBarActivityKind
    var displayStyle: MenuBarActivityDisplayStyle
    var symbolName: String
    var label: String
    var isEnabled: Bool

    var folder: MenuBarFolderConfig?
    var aiAgents: MenuBarAIAgentsConfig?
    var calendar: MenuBarCalendarConfig?
    var timer: MenuBarTimerConfig?
    var ports: MenuBarPortsConfig?
    var worldClock: MenuBarWorldClockConfig?
    var peripheralBattery: MenuBarPeripheralBatteryConfig?
    var rotating: MenuBarRotatingConfig?

    init(id: UUID = UUID(),
         kind: MenuBarActivityKind,
         displayStyle: MenuBarActivityDisplayStyle? = nil,
         symbolName: String? = nil,
         label: String = "",
         isEnabled: Bool = true,
         folder: MenuBarFolderConfig? = nil,
         aiAgents: MenuBarAIAgentsConfig? = nil,
         calendar: MenuBarCalendarConfig? = nil,
         timer: MenuBarTimerConfig? = nil,
         ports: MenuBarPortsConfig? = nil,
         worldClock: MenuBarWorldClockConfig? = nil,
         peripheralBattery: MenuBarPeripheralBatteryConfig? = nil,
         rotating: MenuBarRotatingConfig? = nil) {
        self.id = id
        self.kind = kind
        self.displayStyle = displayStyle ?? kind.defaultDisplayStyle
        self.symbolName = MenuBarActivitiesSupport.sanitizedSymbolName(symbolName ?? kind.defaultSymbolName)
        self.label = MenuBarActivitiesSupport.sanitizedLabel(label)
        self.isEnabled = isEnabled
        self.folder = kind == .finderFolder ? (folder ?? MenuBarFolderConfig()) : nil
        self.aiAgents = kind == .aiAgents ? (aiAgents ?? MenuBarAIAgentsConfig()) : nil
        self.calendar = kind == .calendarEvent ? (calendar ?? MenuBarCalendarConfig()) : nil
        self.timer = kind == .timer ? (timer ?? MenuBarTimerConfig()) : nil
        self.ports = kind == .listeningPorts ? (ports ?? MenuBarPortsConfig()) : nil
        self.worldClock = kind == .worldClock ? (worldClock ?? MenuBarWorldClockConfig()) : nil
        self.peripheralBattery = kind == .peripheralBattery ? (peripheralBattery ?? MenuBarPeripheralBatteryConfig()) : nil
        self.rotating = kind == .rotating ? (rotating ?? MenuBarRotatingConfig()) : nil
    }

    var effectiveSymbolName: String {
        let cleaned = MenuBarActivitiesSupport.sanitizedSymbolName(symbolName)
        return cleaned.isEmpty ? kind.defaultSymbolName : cleaned
    }

    var effectiveLabel: String {
        let cleaned = MenuBarActivitiesSupport.sanitizedLabel(label)
        if !cleaned.isEmpty { return cleaned }
        switch kind {
        case .finderFolder:
            return folder?.folderName ?? ""
        case .worldClock:
            return MenuBarActivitiesSupport.shortTimeZoneLabel(for: worldClock?.timeZoneIdentifier ?? "UTC")
        default:
            return ""
        }
    }

    var autosaveName: String {
        "com.vorssaint.utils.menubar-activity.\(id.uuidString)"
    }

    var isValid: Bool {
        switch kind {
        case .finderFolder:
            return !(folder?.path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        case .rotating:
            return !(rotating?.enabledSlots.isEmpty ?? true)
        default:
            return true
        }
    }
}

// MARK: - Computed Summaries & Directory Listing Types

struct MenuBarFolderEntry: Equatable {
    let url: URL
    let name: String
    let isBrowsableFolder: Bool
    let isSymbolicLink: Bool
    let modificationDate: Date?
    let creationDate: Date?
}

struct MenuBarFolderListing: Equatable {
    enum Failure: Equatable {
        case notFound
        case notDirectory
        case permissionDenied
        case unreadable
    }

    let entries: [MenuBarFolderEntry]
    let truncatedCount: Int
    let failure: Failure?

    static func failed(_ failure: Failure) -> Self {
        Self(entries: [], truncatedCount: 0, failure: failure)
    }
}

struct MenuBarAgentProviderSummary: Equatable {
    let provider: AgentProvider
    let sessionWindow: AgentLimitWindow?
    let weeklyWindow: AgentLimitWindow?
    let primaryWindow: AgentLimitWindow?
    let todayTokens: Int
    let todayCost: Double
    let isWorking: Bool
}

struct MenuBarAIAgentsSummary: Equatable {
    let menuBarText: String
    let activeProvider: AgentProvider?
    let providers: [MenuBarAgentProviderSummary]
}

struct MenuBarCalendarSummary: Equatable {
    let menuBarText: String
    let highlightedEvent: NotchCalendarEvent?
    let isOngoing: Bool
    let todayEvents: [NotchCalendarEvent]
}

struct MenuBarWorldClockEntry: Equatable {
    let identifier: String
    let label: String
    let timeText: String
    let dayOffsetText: String?
}

struct MenuBarWorldClockReading: Equatable {
    let menuBarText: String
    let entries: [MenuBarWorldClockEntry]
}

struct MenuBarPortsSummary: Equatable {
    let menuBarText: String
    let entries: [PortManagerEntry]
}

struct MenuBarPeripheralBatterySummary: Equatable {
    let menuBarText: String
    let symbolName: String
    let highlightedDevice: PeripheralBatteryDevice?
    let devices: [PeripheralBatteryDevice]
}

/// Pure timer state machine for a Timer / Pomodoro / Stopwatch activity.
struct MenuBarActivityTimerState: Equatable {
    enum Mode: String, Equatable {
        case idle
        case pomodoroWork
        case pomodoroBreak
        case countdown
        case stopwatch
    }

    var mode: Mode = .idle
    var isPaused: Bool = false
    var totalDuration: TimeInterval = 0
    var deadline: Date?
    var remainingWhenPaused: TimeInterval = 0
    var stopwatchStart: Date?
    var elapsedWhenPaused: TimeInterval = 0
    var completed: Bool = false

    var isActive: Bool { mode != .idle }
    var isRunning: Bool { isActive && !isPaused && !completed }

    mutating func startCountdown(seconds: TimeInterval, mode: Mode = .countdown, now: Date) {
        let clamped = max(1, seconds)
        self.mode = mode
        self.isPaused = false
        self.completed = false
        self.totalDuration = clamped
        self.deadline = now.addingTimeInterval(clamped)
        self.remainingWhenPaused = clamped
        self.stopwatchStart = nil
        self.elapsedWhenPaused = 0
    }

    mutating func startStopwatch(now: Date) {
        self.mode = .stopwatch
        self.isPaused = false
        self.completed = false
        self.totalDuration = 0
        self.deadline = nil
        self.remainingWhenPaused = 0
        self.stopwatchStart = now
        self.elapsedWhenPaused = 0
    }

    mutating func pause(now: Date) {
        guard isRunning else { return }
        if mode == .stopwatch {
            elapsedWhenPaused = elapsed(at: now)
            stopwatchStart = nil
        } else {
            remainingWhenPaused = remaining(at: now)
            deadline = nil
        }
        isPaused = true
    }

    mutating func resume(now: Date) {
        guard isActive, isPaused, !completed else { return }
        if mode == .stopwatch {
            stopwatchStart = now.addingTimeInterval(-elapsedWhenPaused)
        } else {
            deadline = now.addingTimeInterval(max(1, remainingWhenPaused))
        }
        isPaused = false
    }

    mutating func reset(now: Date) {
        guard isActive else { return }
        completed = false
        if mode == .stopwatch {
            startStopwatch(now: now)
        } else {
            startCountdown(seconds: max(60, totalDuration), mode: mode, now: now)
        }
    }

    mutating func stop() {
        self = MenuBarActivityTimerState()
    }

    /// Returns true on the transition into completion.
    mutating func tick(now: Date) -> Bool {
        guard isRunning, mode != .stopwatch, let deadline else { return false }
        if now >= deadline {
            self.deadline = nil
            self.remainingWhenPaused = 0
            self.completed = true
            return true
        }
        return false
    }

    func remaining(at now: Date) -> TimeInterval {
        guard mode != .idle, mode != .stopwatch else { return 0 }
        if completed { return 0 }
        if isPaused { return max(0, remainingWhenPaused) }
        guard let deadline else { return 0 }
        return max(0, deadline.timeIntervalSince(now))
    }

    func elapsed(at now: Date) -> TimeInterval {
        guard mode == .stopwatch else { return 0 }
        if isPaused { return max(0, elapsedWhenPaused) }
        guard let stopwatchStart else { return 0 }
        return max(0, now.timeIntervalSince(stopwatchStart))
    }

    func displayClock(at now: Date) -> String? {
        switch mode {
        case .idle:
            return nil
        case .stopwatch:
            return MenuBarActivitiesSupport.formatTimerClock(elapsed(at: now))
        case .pomodoroWork, .pomodoroBreak, .countdown:
            if completed { return "00:00" }
            return MenuBarActivitiesSupport.formatTimerClock(ceil(remaining(at: now)))
        }
    }
}

// MARK: - Pure Support Helpers

enum MenuBarActivitiesSupport {
    static let maximumItems = 16
    static let maximumRotatingSlots = 10
    static let maximumLabelLength = 32
    static let maximumDirectoryEntries = 100
    static let maximumSubmenuDepth = 12

    static let allowedCalendarLeadHours = [2, 4, 8, 12, 24]
    static let allowedPortsRefreshIntervals = [5, 10, 30, 60]
    static let allowedPeripheralRefreshIntervals = [30, 60, 120, 300]
    static let allowedRotationIntervals = [3, 5, 8, 10, 15, 30, 60]

    static let defaultWorldClockTimeZones: [String] = [
        "UTC",
        "America/New_York",
        "America/Los_Angeles",
        "America/Argentina/Buenos_Aires",
        "Europe/London",
        "Europe/Madrid",
        "Asia/Tokyo",
    ]

    static let curatedWorldClockTimeZones: [(id: String, name: String)] = [
        ("UTC", "UTC"),
        ("America/New_York", "New York (ET)"),
        ("America/Chicago", "Chicago (CT)"),
        ("America/Los_Angeles", "San Francisco / LA (PT)"),
        ("America/Argentina/Buenos_Aires", "Buenos Aires (ART)"),
        ("America/Sao_Paulo", "São Paulo (BRT)"),
        ("America/Mexico_City", "Mexico City (CST)"),
        ("Europe/London", "London (GMT/BST)"),
        ("Europe/Madrid", "Madrid (CET)"),
        ("Europe/Paris", "Paris (CET)"),
        ("Europe/Berlin", "Berlin (CET)"),
        ("Asia/Dubai", "Dubai (GST)"),
        ("Asia/Kolkata", "India (IST)"),
        ("Asia/Singapore", "Singapore (SGT)"),
        ("Asia/Tokyo", "Tokyo (JST)"),
        ("Australia/Sydney", "Sydney (AEST)"),
    ]

    static let symbolGallery: [String] = [
        "arrow.triangle.2.circlepath",
        "folder.fill",
        "folder",
        "arrow.down.circle.fill",
        "doc.fill",
        "desktopcomputer",
        "house.fill",
        "square.grid.2x2.fill",
        "sparkles",
        "sparkle",
        "cpu",
        "calendar",
        "timer",
        "stopwatch",
        "network",
        "globe",
        "clock.fill",
        "battery.75percent",
        "headphones",
        "keyboard",
        "computermouse",
        "terminal.fill",
        "hammer.fill",
        "star.fill",
        "tray.full.fill",
        "archivebox.fill",
        "photo.fill",
        "music.note",
        "film.fill",
        "briefcase.fill",
        "bookmark.fill",
        "cloud.fill",
        "bolt.fill",
    ]

    // MARK: - Persistence & Sanitization

    static func encode(_ items: [MenuBarActivityItem]) -> Data {
        let sanitized = items.prefix(maximumItems).map(sanitizedItem)
        return (try? JSONEncoder().encode(sanitized)) ?? Data()
    }

    static func decode(_ data: Data?) -> [MenuBarActivityItem] {
        guard let data, !data.isEmpty,
              let decoded = try? JSONDecoder().decode([MenuBarActivityItem].self, from: data)
        else { return [] }
        var seen = Set<UUID>()
        return decoded.compactMap { item in
            let clean = sanitizedItem(item)
            guard clean.isValid, seen.insert(clean.id).inserted else { return nil }
            return clean
        }.prefix(maximumItems).map { $0 }
    }

    static func sanitizedItem(_ item: MenuBarActivityItem) -> MenuBarActivityItem {
        MenuBarActivityItem(
            id: item.id,
            kind: item.kind,
            displayStyle: item.displayStyle,
            symbolName: item.symbolName,
            label: item.label,
            isEnabled: item.isEnabled,
            folder: item.folder.map {
                MenuBarFolderConfig(
                    path: $0.path,
                    sortOrder: $0.sortOrder,
                    foldersFirst: $0.foldersFirst,
                    showHidden: $0.showHidden
                )
            },
            aiAgents: item.aiAgents,
            calendar: item.calendar.map {
                MenuBarCalendarConfig(
                    leadHours: $0.leadHours,
                    maxTitleLength: $0.maxTitleLength,
                    includeAllDay: $0.includeAllDay
                )
            },
            timer: item.timer.map {
                MenuBarTimerConfig(
                    pomodoroMinutes: $0.pomodoroMinutes,
                    breakMinutes: $0.breakMinutes,
                    playSound: $0.playSound
                )
            },
            ports: item.ports.map {
                MenuBarPortsConfig(
                    refreshIntervalSeconds: $0.refreshIntervalSeconds,
                    portFilter: $0.portFilter
                )
            },
            worldClock: item.worldClock.map {
                MenuBarWorldClockConfig(
                    timeZoneIdentifier: $0.timeZoneIdentifier,
                    use24Hour: $0.use24Hour,
                    showSeconds: $0.showSeconds,
                    showZoneCode: $0.showZoneCode,
                    extraTimeZones: $0.extraTimeZones
                )
            },
            peripheralBattery: item.peripheralBattery.map {
                MenuBarPeripheralBatteryConfig(
                    refreshIntervalSeconds: $0.refreshIntervalSeconds,
                    deviceNameFilter: $0.deviceNameFilter
                )
            },
            rotating: item.rotating.map {
                MenuBarRotatingConfig(
                    rotationIntervalSeconds: $0.rotationIntervalSeconds,
                    skipIdleSlots: $0.skipIdleSlots,
                    transitionAnimation: $0.transitionAnimation,
                    slots: $0.slots
                )
            }
        )
    }

    static func defaultRotatingSlots() -> [MenuBarActivityItem] {
        [
            MenuBarActivityItem(kind: .aiAgents),
            MenuBarActivityItem(kind: .calendarEvent),
            MenuBarActivityItem(kind: .worldClock),
            MenuBarActivityItem(kind: .peripheralBattery),
        ]
    }

    static func sanitizedRotationInterval(_ seconds: Int) -> Int {
        allowedRotationIntervals.contains(seconds) ? seconds : 5
    }

    static func sanitizedRotatingSlots(_ slots: [MenuBarActivityItem]) -> [MenuBarActivityItem] {
        var seen = Set<UUID>()
        return slots.compactMap { slot in
            guard slot.kind != .rotating else { return nil }
            let clean = sanitizedItem(slot)
            guard clean.isValid, seen.insert(clean.id).inserted else { return nil }
            return clean
        }.prefix(maximumRotatingSlots).map { $0 }
    }

    /// Expands enabled top-level items plus any enabled slots nested inside
    /// enabled rotating activities so providers and permission checks see every
    /// active leaf widget.
    static func effectiveActiveLeafItems(from items: [MenuBarActivityItem]) -> [MenuBarActivityItem] {
        var result: [MenuBarActivityItem] = []
        for item in items where item.isEnabled {
            if item.kind == .rotating {
                if let slots = item.rotating?.enabledSlots {
                    result.append(contentsOf: slots)
                }
            } else {
                result.append(item)
            }
        }
        return result
    }

    /// Picks the next eligible slot index in a rotating loop, wrapping around.
    /// Falls back to index 0 (or the first eligible index) when out of bounds.
    static func nextRotatingIndex(current: Int,
                                  slotCount: Int,
                                  eligibleIndices: [Int]) -> Int? {
        guard slotCount > 0 else { return nil }
        let pool = eligibleIndices.filter { $0 >= 0 && $0 < slotCount }
        let candidates = pool.isEmpty ? Array(0..<slotCount) : pool
        if let next = candidates.first(where: { $0 > current }) {
            return next
        }
        return candidates.first
    }

    /// Resolves the currently displayed slot index, snapping to the first
    /// eligible slot if the current one became idle/disabled/removed.
    static func resolvedRotatingIndex(current: Int,
                                      slotCount: Int,
                                      eligibleIndices: [Int]) -> Int? {
        guard slotCount > 0 else { return nil }
        let pool = eligibleIndices.filter { $0 >= 0 && $0 < slotCount }
        let candidates = pool.isEmpty ? Array(0..<slotCount) : pool
        if candidates.contains(current) { return current }
        return candidates.first
    }

    // MARK: - Consistent Fixed Menu Bar Length

    static let iconOnlyStatusLength: CGFloat = 28
    static let iconOnlyGlassStatusLength: CGFloat = 32
    static let minimumTextStatusLength: CGFloat = 40
    static let maximumStatusLength: CGFloat = 176
    static let statusIconFootprint: CGFloat = 19
    static let statusHorizontalPadding: CGFloat = 14
    static let statusGlassHorizontalPadding: CGFloat = 20

    /// Worst-case representative string for a leaf activity so its status item
    /// keeps a rock-solid constant width across live updates and rotations.
    static func referenceStatusText(for item: MenuBarActivityItem,
                                    effectiveStyle: MenuBarActivityDisplayStyle,
                                    portsCountFormat: String = "%d ports") -> String {
        let customLabel = sanitizedLabel(item.label)
        switch item.kind {
        case .finderFolder:
            return item.effectiveLabel
        case .aiAgents:
            let metric = (item.aiAgents ?? MenuBarAIAgentsConfig()).metric
            let sample: String
            switch metric {
            case .limitAndReset: sample = "100% · 23h 59m"
            case .limitPercent: sample = "100%"
            case .resetCountdown: sample = "23h 59m"
            case .todayCost: sample = "$999.99"
            case .todayTokens: sample = "999.9M"
            }
            return customLabel.isEmpty ? sample : "\(customLabel) \(sample)"
        case .calendarEvent:
            let cfg = item.calendar ?? MenuBarCalendarConfig()
            let titleSample = String(repeating: "n", count: cfg.maxTitleLength)
            let sample = "\(titleSample) · 59m"
            return customLabel.isEmpty ? sample : "\(customLabel) · \(sample)"
        case .timer:
            let cfg = item.timer ?? MenuBarTimerConfig()
            let clockSample = cfg.pomodoroMinutes >= 60 ? "1:00:00" : "00:00"
            return customLabel.isEmpty ? clockSample : "\(customLabel) \(clockSample)"
        case .listeningPorts:
            let sample: String
            if !customLabel.isEmpty {
                sample = "\(customLabel) 99"
            } else if effectiveStyle == .text {
                sample = String(format: portsCountFormat, 99)
            } else {
                sample = "99"
            }
            return sample
        case .worldClock:
            let cfg = item.worldClock ?? MenuBarWorldClockConfig()
            let timeSample: String
            if cfg.use24Hour {
                timeSample = cfg.showSeconds ? "23:59:59" : "23:59"
            } else {
                timeSample = cfg.showSeconds ? "12:59:59 PM" : "12:59 PM"
            }
            let prefix = !customLabel.isEmpty ? customLabel : shortTimeZoneLabel(for: cfg.timeZoneIdentifier)
            return cfg.showZoneCode ? "\(prefix) \(timeSample)" : timeSample
        case .peripheralBattery:
            return customLabel.isEmpty ? "100%" : "\(customLabel) 100%"
        case .rotating:
            return customLabel
        }
    }

    static func usesMonospacedDigits(for kind: MenuBarActivityKind) -> Bool {
        kind != .finderFolder
    }

    /// Computes a deterministic fixed NSStatusItem length for any activity.
    /// Rotating activities lock to the widest enabled slot in their loop so
    /// switching slots never shifts neighboring menu bar icons.
    static func fixedStatusItemLength(for item: MenuBarActivityItem,
                                      liquidGlass: Bool = false,
                                      portsCountFormat: String = "%d ports",
                                      measureText: (String, Bool) -> CGFloat) -> CGFloat {
        let iconWidth = liquidGlass ? iconOnlyGlassStatusLength : iconOnlyStatusLength
        if item.displayStyle == .icon {
            return iconWidth
        }

        if item.kind == .rotating {
            let slots = item.rotating?.enabledSlots ?? []
            guard !slots.isEmpty else {
                return iconWidth
            }
            let parentPrefix = sanitizedLabel(item.label)
            let widest = slots.map { slot -> CGFloat in
                let rawRef = referenceStatusText(
                    for: slot,
                    effectiveStyle: item.displayStyle,
                    portsCountFormat: portsCountFormat
                )
                let combined: String
                if parentPrefix.isEmpty {
                    combined = rawRef
                } else {
                    combined = rawRef.isEmpty ? parentPrefix : "\(parentPrefix) · \(rawRef)"
                }
                return measuredLength(
                    text: combined,
                    style: item.displayStyle,
                    liquidGlass: liquidGlass,
                    monospacedDigits: usesMonospacedDigits(for: slot.kind),
                    measureText: measureText
                )
            }.max() ?? minimumTextStatusLength
            return widest
        }

        let ref = referenceStatusText(
            for: item,
            effectiveStyle: item.displayStyle,
            portsCountFormat: portsCountFormat
        )
        return measuredLength(
            text: ref,
            style: item.displayStyle,
            liquidGlass: liquidGlass,
            monospacedDigits: usesMonospacedDigits(for: item.kind),
            measureText: measureText
        )
    }

    private static func measuredLength(text: String,
                                       style: MenuBarActivityDisplayStyle,
                                       liquidGlass: Bool,
                                       monospacedDigits: Bool,
                                       measureText: (String, Bool) -> CGFloat) -> CGFloat {
        let iconWidth = liquidGlass ? iconOnlyGlassStatusLength : iconOnlyStatusLength
        guard !text.isEmpty else { return iconWidth }
        let textWidth = measureText(text, monospacedDigits)
        let iconSpace: CGFloat = style == .iconAndText ? statusIconFootprint : 0
        let padding = liquidGlass ? statusGlassHorizontalPadding : statusHorizontalPadding
        let total = ceil(textWidth + iconSpace + padding)
        return min(maximumStatusLength, max(minimumTextStatusLength, total))
    }

    static func reordered(_ items: [MenuBarActivityItem], moving source: UUID, to target: UUID) -> [MenuBarActivityItem] {
        guard source != target,
              let fromIndex = items.firstIndex(where: { $0.id == source }),
              let toIndex = items.firstIndex(where: { $0.id == target })
        else { return items }
        var updated = items
        let moved = updated.remove(at: fromIndex)
        updated.insert(moved, at: toIndex)
        return updated
    }

    static func sanitizedSymbolName(_ rawValue: String?) -> String {
        rawValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func sanitizedLabel(_ rawValue: String?) -> String {
        guard let rawValue else { return "" }
        let singleLine = rawValue
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard singleLine.count > maximumLabelLength else { return singleLine }
        return String(singleLine.prefix(maximumLabelLength))
    }

    /// Whether Menu Bar Activities should draw macOS 26 Liquid Glass chrome.
    /// Defaults to on when available and always defers to Reduce Transparency.
    static func usesLiquidGlass(enabled: Bool, reduceTransparency: Bool) -> Bool {
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            return enabled && !reduceTransparency
        }
#endif
        return false
    }

    static func sanitizedCalendarLeadHours(_ hours: Int) -> Int {
        allowedCalendarLeadHours.contains(hours) ? hours : 12
    }

    static func sanitizedCalendarTitleLength(_ length: Int) -> Int {
        min(max(length, 8), 40)
    }

    static func sanitizedPortsRefreshInterval(_ seconds: Int) -> Int {
        allowedPortsRefreshIntervals.contains(seconds) ? seconds : 10
    }

    static func sanitizedPeripheralRefreshInterval(_ seconds: Int) -> Int {
        allowedPeripheralRefreshIntervals.contains(seconds) ? seconds : 60
    }

    static func sanitizedPortFilter(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parsePortFilter(_ raw: String) -> Set<Int> {
        let tokens = raw.split { $0 == "," || $0 == " " || $0 == ";" }
        return Set(tokens.compactMap { token in
            guard let port = Int(token), (1...65_535).contains(port) else { return nil }
            return port
        })
    }

    static func sanitizedTimeZoneIdentifier(_ identifier: String) -> String {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, TimeZone(identifier: trimmed) != nil {
            return trimmed
        }
        return "UTC"
    }

    static func shortTimeZoneLabel(for identifier: String) -> String {
        if identifier == "UTC" || identifier == "GMT" { return identifier }
        let city = identifier.split(separator: "/").last.map {
            String($0).replacingOccurrences(of: "_", with: " ")
        } ?? identifier
        switch city {
        case "New York": return "NYC"
        case "Los Angeles": return "LA"
        case "Buenos Aires": return "BA"
        case "San Francisco": return "SF"
        case "London": return "LDN"
        case "Madrid": return "MAD"
        case "Paris": return "PAR"
        case "Berlin": return "BER"
        case "Tokyo": return "TYO"
        case "Sydney": return "SYD"
        case "Singapore": return "SGP"
        case "Dubai": return "DXB"
        case "Chicago": return "CHI"
        case "Sao Paulo": return "SP"
        default:
            return String(city.prefix(3)).uppercased()
        }
    }

    // MARK: - Path & Finder Folder Listing

    static func standardizedPath(_ rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    static func abbreviatedPath(_ path: String, homeDirectory: String = NSHomeDirectory()) -> String {
        let standardized = standardizedPath(path)
        let home = standardizedPath(homeDirectory)
        guard !home.isEmpty else { return standardized }
        if standardized == home { return "~" }
        let prefix = home.hasSuffix("/") ? home : home + "/"
        if standardized.hasPrefix(prefix) {
            return "~/" + standardized.dropFirst(prefix.count)
        }
        return standardized
    }

    static func defaultSymbol(forPath path: String, homeDirectory: String = NSHomeDirectory()) -> String {
        let standardized = standardizedPath(path)
        let home = standardizedPath(homeDirectory)
        if standardized == home { return "house.fill" }
        if standardized == "/Applications" || standardized == home + "/Applications" {
            return "square.grid.2x2.fill"
        }
        switch standardized {
        case home + "/Desktop": return "desktopcomputer"
        case home + "/Downloads": return "arrow.down.circle.fill"
        case home + "/Documents": return "doc.fill"
        case home + "/Pictures": return "photo.fill"
        case home + "/Movies": return "film.fill"
        case home + "/Music": return "music.note"
        default:
            let lowerName = (standardized as NSString).lastPathComponent.lowercased()
            if lowerName == "desktop" { return "desktopcomputer" }
            if lowerName == "downloads" { return "arrow.down.circle.fill" }
            if lowerName == "documents" { return "doc.fill" }
            if lowerName.contains("code") || lowerName.contains("dev") || lowerName.contains("projects") {
                return "terminal.fill"
            }
            return MenuBarActivityKind.finderFolder.defaultSymbolName
        }
    }

    static func canDescend(into url: URL, depth: Int, visitedCanonicalPaths: Set<String>) -> Bool {
        guard depth < maximumSubmenuDepth else { return false }
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
        return !visitedCanonicalPaths.contains(canonical)
    }

    static func listDirectory(at url: URL,
                              showHidden: Bool,
                              foldersFirst: Bool,
                              sortOrder: MenuBarFolderSortOrder,
                              maxEntries: Int = maximumDirectoryEntries,
                              fileManager: FileManager = .default) -> MenuBarFolderListing {
        let resolvedURL = url.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: resolvedURL.path, isDirectory: &isDir) else {
            return .failed(.notFound)
        }
        guard isDir.boolValue else {
            return .failed(.notDirectory)
        }

        var keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isPackageKey,
            .isSymbolicLinkKey,
            .isHiddenKey,
            .localizedNameKey,
        ]
        switch sortOrder {
        case .name:
            break
        case .dateModified:
            keys.append(.contentModificationDateKey)
        case .dateCreated:
            keys.append(.creationDateKey)
        }
        let keySet = Set(keys)
        let options: FileManager.DirectoryEnumerationOptions = showHidden ? [] : [.skipsHiddenFiles]

        let rawURLs: [URL]
        do {
            rawURLs = try fileManager.contentsOfDirectory(
                at: resolvedURL,
                includingPropertiesForKeys: keys,
                options: options
            )
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
                return .failed(.permissionDenied)
            }
            if error.domain == NSPOSIXErrorDomain && (error.code == Int(EACCES) || error.code == Int(EPERM)) {
                return .failed(.permissionDenied)
            }
            return .failed(.unreadable)
        }

        var entries: [MenuBarFolderEntry] = []
        entries.reserveCapacity(rawURLs.count)
        let symlinkTargetKeys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey]

        for entryURL in rawURLs {
            let values = try? entryURL.resourceValues(forKeys: keySet)
            let isHidden = values?.isHidden ?? entryURL.lastPathComponent.hasPrefix(".")
            if !showHidden && isHidden { continue }

            let isSymlink = values?.isSymbolicLink ?? false
            var isDirectory = values?.isDirectory ?? false
            var isPackage = values?.isPackage ?? false

            if isSymlink {
                let target = entryURL.resolvingSymlinksInPath()
                let targetValues = try? target.resourceValues(forKeys: symlinkTargetKeys)
                isDirectory = targetValues?.isDirectory ?? false
                isPackage = targetValues?.isPackage ?? false
            }

            let displayName = values?.localizedName ?? entryURL.lastPathComponent
            entries.append(MenuBarFolderEntry(
                url: entryURL,
                name: displayName,
                isBrowsableFolder: isDirectory && !isPackage,
                isSymbolicLink: isSymlink,
                modificationDate: sortOrder == .dateModified ? values?.contentModificationDate : nil,
                creationDate: sortOrder == .dateCreated ? values?.creationDate : nil
            ))
        }

        let sorted = sortFolderEntries(entries, foldersFirst: foldersFirst, sortOrder: sortOrder)
        let boundedLimit = max(1, maxEntries)
        if sorted.count > boundedLimit {
            return MenuBarFolderListing(
                entries: Array(sorted.prefix(boundedLimit)),
                truncatedCount: sorted.count - boundedLimit,
                failure: nil
            )
        }
        return MenuBarFolderListing(entries: sorted, truncatedCount: 0, failure: nil)
    }

    static func sortFolderEntries(_ entries: [MenuBarFolderEntry],
                                  foldersFirst: Bool,
                                  sortOrder: MenuBarFolderSortOrder) -> [MenuBarFolderEntry] {
        entries.sorted { lhs, rhs in
            if foldersFirst && lhs.isBrowsableFolder != rhs.isBrowsableFolder {
                return lhs.isBrowsableFolder
            }
            switch sortOrder {
            case .name:
                return compareNames(lhs.name, rhs.name)
            case .dateModified:
                let leftDate = lhs.modificationDate ?? .distantPast
                let rightDate = rhs.modificationDate ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return compareNames(lhs.name, rhs.name)
            case .dateCreated:
                let leftDate = lhs.creationDate ?? .distantPast
                let rightDate = rhs.creationDate ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return compareNames(lhs.name, rhs.name)
            }
        }
    }

    // MARK: - Formatting Helpers

    static func formatCountdown(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0m" }
        let totalSeconds = Int(seconds.rounded(.up))
        if totalSeconds < 60 { return "<1m" }
        let totalMinutes = totalSeconds / 60
        if totalMinutes < 60 { return "\(totalMinutes)m" }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours < 24 {
            return minutes == 0 ? "\(hours)h" : "\(hours)h \(minutes)m"
        }
        let days = hours / 24
        let remHours = hours % 24
        return remHours == 0 ? "\(days)d" : "\(days)d \(remHours)h"
    }

    static func formatTimerClock(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.isFinite ? seconds : 0))
        let hours = clamped / 3600
        let minutes = (clamped % 3600) / 60
        let secs = clamped % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func formatTokenCount(_ count: Int) -> String {
        let value = max(0, count)
        if value < 1_000 { return "\(value)" }
        if value < 1_000_000 {
            let k = Double(value) / 1_000
            return k >= 100 ? String(format: "%.0fK", k) : String(format: "%.1fK", k)
        }
        if value < 1_000_000_000 {
            let m = Double(value) / 1_000_000
            return m >= 100 ? String(format: "%.0fM", m) : String(format: "%.1fM", m)
        }
        let b = Double(value) / 1_000_000_000
        return String(format: "%.1fB", b)
    }

    static func formatCurrency(_ amount: Double) -> String {
        guard amount.isFinite, amount >= 0 else { return "$0.00" }
        if amount >= 100 {
            return String(format: "$%.0f", amount)
        }
        return String(format: "$%.2f", amount)
    }

    static func truncatedTitle(_ text: String, maxLength: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength, maxLength >= 4 else { return trimmed }
        return String(trimmed.prefix(maxLength - 1)) + "…"
    }

    // MARK: - AI Agents Summary

    static func summarizeAgentUsage(snapshot: AgentUsageSnapshot,
                                    config: MenuBarAIAgentsConfig,
                                    now: Date) -> MenuBarAIAgentsSummary {
        let today = snapshot.usage(.today)

        var rows: [MenuBarAgentProviderSummary] = []
        let candidateProviders: [AgentProvider]
        if let specific = config.providerFilter.agentProvider {
            candidateProviders = [specific]
        } else {
            let activeSet = snapshot.seen
                .union(snapshot.limits.keys)
                .union(today.byProvider.keys)
                .union(snapshot.live.map(\.provider))
            candidateProviders = AgentProvider.allCases.filter { activeSet.contains($0) }
        }

        for provider in candidateProviders {
            let windows = activeWindows(for: provider, in: snapshot, now: now)
            let session = windows.first { $0.kind == .session }
            let weekly = windows.first { $0.kind == .weekly }
            let primary = pickWindow(from: windows, focus: config.limitFocus)
            let totals = today.byProvider[provider] ?? AgentTotals()
            let working = snapshot.live.contains { $0.provider == provider }
            rows.append(MenuBarAgentProviderSummary(
                provider: provider,
                sessionWindow: session,
                weeklyWindow: weekly,
                primaryWindow: primary,
                todayTokens: totals.tokens.total,
                todayCost: totals.cost,
                isWorking: working
            ))
        }

        let selectedRow: MenuBarAgentProviderSummary? = {
            if let specific = config.providerFilter.agentProvider {
                return rows.first { $0.provider == specific }
            }
            // Prefer a working agent with a limit window, else the highest-used limit window, else highest today spend/tokens.
            if let working = rows.first(where: { $0.isWorking && $0.primaryWindow != nil }) {
                return working
            }
            if let highestLimit = rows
                .filter({ $0.primaryWindow != nil })
                .max(by: { ($0.primaryWindow?.usedPercent ?? -1) < ($1.primaryWindow?.usedPercent ?? -1) }) {
                return highestLimit
            }
            return rows.max(by: {
                if $0.todayCost != $1.todayCost { return $0.todayCost < $1.todayCost }
                return $0.todayTokens < $1.todayTokens
            })
        }()

        let menuText = formatAgentMenuText(
            selectedRow: selectedRow,
            todayTotal: config.providerFilter == .auto ? today.total : nil,
            config: config,
            now: now
        )

        return MenuBarAIAgentsSummary(
            menuBarText: menuText,
            activeProvider: selectedRow?.provider,
            providers: rows
        )
    }

    private static func activeWindows(for provider: AgentProvider,
                                      in snapshot: AgentUsageSnapshot,
                                      now: Date) -> [AgentLimitWindow] {
        guard let limits = snapshot.limits[provider] else { return [] }
        return limits.windows.map { window in
            if let resetsAt = window.resetsAt, resetsAt <= now {
                return AgentLimitWindow(
                    id: window.id,
                    kind: window.kind,
                    minutes: window.minutes,
                    scope: window.scope,
                    usedPercent: 0,
                    resetsAt: nil,
                    estimatedResetsAt: nil
                )
            }
            return window
        }
    }

    private static func pickWindow(from windows: [AgentLimitWindow],
                                   focus: MenuBarAgentLimitFocus) -> AgentLimitWindow? {
        switch focus {
        case .session:
            return windows.first { $0.kind == .session } ?? windows.first
        case .weekly:
            return windows.first { $0.kind == .weekly } ?? windows.first
        case .mostUsed:
            return windows.max { $0.usedPercent < $1.usedPercent }
        }
    }

    private static func formatAgentMenuText(selectedRow: MenuBarAgentProviderSummary?,
                                            todayTotal: AgentTotals?,
                                            config: MenuBarAIAgentsConfig,
                                            now: Date) -> String {
        switch config.metric {
        case .todayCost:
            let cost = todayTotal?.cost ?? selectedRow?.todayCost ?? 0
            return formatCurrency(cost)
        case .todayTokens:
            let tokens = todayTotal?.tokens.total ?? selectedRow?.todayTokens ?? 0
            return formatTokenCount(tokens)
        case .limitPercent:
            guard let window = selectedRow?.primaryWindow else { return "—" }
            let pct = displayPercent(for: window, showRemaining: config.showRemaining)
            return "\(pct)%"
        case .resetCountdown:
            guard let window = selectedRow?.primaryWindow,
                  let resetDate = window.resetsAt ?? window.estimatedResetsAt,
                  resetDate > now else { return "—" }
            return formatCountdown(resetDate.timeIntervalSince(now))
        case .limitAndReset:
            guard let window = selectedRow?.primaryWindow else {
                if let cost = todayTotal?.cost ?? selectedRow?.todayCost, cost > 0 {
                    return formatCurrency(cost)
                }
                return "—"
            }
            let pct = displayPercent(for: window, showRemaining: config.showRemaining)
            if let resetDate = window.resetsAt ?? window.estimatedResetsAt, resetDate > now {
                return "\(pct)% · \(formatCountdown(resetDate.timeIntervalSince(now)))"
            }
            return "\(pct)%"
        }
    }

    static func displayPercent(for window: AgentLimitWindow, showRemaining: Bool) -> Int {
        let raw = showRemaining ? (100.0 - window.usedPercent) : window.usedPercent
        return min(100, max(0, Int(raw.rounded())))
    }

    // MARK: - Calendar Summary

    static func summarizeCalendar(events: [NotchCalendarEvent],
                                  config: MenuBarCalendarConfig,
                                  now: Date,
                                  nowLabel: String = "Now",
                                  emptyLabel: String = "No events") -> MenuBarCalendarSummary {
        let filtered = events
            .filter { config.includeAllDay || !$0.allDay }
            .sorted { lhs, rhs in
                if lhs.start != rhs.start { return lhs.start < rhs.start }
                return compareNames(lhs.title, rhs.title)
            }

        let ongoing = filtered.first { !$0.allDay && $0.start <= now && $0.end > now }
        let horizon = now.addingTimeInterval(TimeInterval(config.leadHours) * 3600)
        let upcoming = filtered.first { !$0.allDay && $0.start > now && $0.start <= horizon }

        if let ongoing {
            let title = truncatedTitle(ongoing.title, maxLength: config.maxTitleLength)
            let remaining = formatCountdown(ongoing.end.timeIntervalSince(now))
            return MenuBarCalendarSummary(
                menuBarText: "\(nowLabel) · \(title) (\(remaining))",
                highlightedEvent: ongoing,
                isOngoing: true,
                todayEvents: filtered
            )
        }

        if let upcoming {
            let title = truncatedTitle(upcoming.title, maxLength: config.maxTitleLength)
            let untilStart = formatCountdown(upcoming.start.timeIntervalSince(now))
            return MenuBarCalendarSummary(
                menuBarText: "\(title) · \(untilStart)",
                highlightedEvent: upcoming,
                isOngoing: false,
                todayEvents: filtered
            )
        }

        return MenuBarCalendarSummary(
            menuBarText: emptyLabel,
            highlightedEvent: nil,
            isOngoing: false,
            todayEvents: filtered
        )
    }

    // MARK: - World Clock Formatting

    /// Lightweight menu-bar-only clock string (avoids computing all dropdown time zones on ticks).
    static func formatWorldClockMenuBarText(config: MenuBarWorldClockConfig,
                                            customLabel: String,
                                            now: Date) -> String {
        let primaryID = sanitizedTimeZoneIdentifier(config.timeZoneIdentifier)
        let primaryZone = TimeZone(identifier: primaryID) ?? .gmt
        let primaryTime = formattedClockTime(now, timeZone: primaryZone, use24Hour: config.use24Hour, showSeconds: config.showSeconds)
        let trimmedCustom = sanitizedLabel(customLabel)
        let prefix = !trimmedCustom.isEmpty ? trimmedCustom : shortTimeZoneLabel(for: primaryID)
        return config.showZoneCode ? "\(prefix) \(primaryTime)" : primaryTime
    }

    /// Delay until the next whole minute boundary (with a tiny buffer) so minute-only
    /// clocks wake once per minute right on time instead of polling every 15 seconds.
    static func nextMinuteAlignmentDelay(from date: Date) -> TimeInterval {
        let epoch = date.timeIntervalSince1970
        let remainder = epoch.truncatingRemainder(dividingBy: 60)
        let positiveRemainder = remainder >= 0 ? remainder : remainder + 60
        let wait = 60.0 - positiveRemainder
        return max(0.1, wait + 0.05)
    }

    static func formatWorldClock(config: MenuBarWorldClockConfig,
                                 customLabel: String,
                                 now: Date,
                                 localTimeZone: TimeZone = .current) -> MenuBarWorldClockReading {
        let primaryID = sanitizedTimeZoneIdentifier(config.timeZoneIdentifier)
        let menuBarText = formatWorldClockMenuBarText(config: config, customLabel: customLabel, now: now)

        var zoneIDs: [String] = [primaryID]
        for id in config.extraTimeZones where !zoneIDs.contains(id) {
            zoneIDs.append(id)
        }

        let localComponents = clockCalendarComponents(for: now, timeZone: localTimeZone)

        let entries: [MenuBarWorldClockEntry] = zoneIDs.compactMap { id in
            guard let tz = TimeZone(identifier: id) else { return nil }
            let comps = clockCalendarComponents(for: now, timeZone: tz)
            let time = formatClockComponents(comps, use24Hour: config.use24Hour, showSeconds: config.showSeconds)
            let offsetText = dayOffsetLabel(target: comps, local: localComponents)
            let displayName = curatedWorldClockTimeZones.first(where: { $0.id == id })?.name
                ?? id.replacingOccurrences(of: "_", with: " ")
            return MenuBarWorldClockEntry(
                identifier: id,
                label: displayName,
                timeText: time,
                dayOffsetText: offsetText
            )
        }

        return MenuBarWorldClockReading(menuBarText: menuBarText, entries: entries)
    }

    private static let gregorianCalendar = Calendar(identifier: .gregorian)

    private static func clockCalendarComponents(for date: Date, timeZone: TimeZone) -> DateComponents {
        gregorianCalendar.dateComponents(in: timeZone, from: date)
    }

    private static func dayOffsetLabel(target: DateComponents, local: DateComponents) -> String? {
        guard let ty = target.year, let tm = target.month, let td = target.day,
              let ly = local.year, let lm = local.month, let ld = local.day else { return nil }
        let targetTuple = (ty, tm, td)
        let localTuple = (ly, lm, ld)
        if targetTuple == localTuple { return nil }
        return targetTuple > localTuple ? "+1d" : "-1d"
    }

    static func formattedClockTime(_ date: Date,
                                   timeZone: TimeZone,
                                   use24Hour: Bool,
                                   showSeconds: Bool) -> String {
        let comps = clockCalendarComponents(for: date, timeZone: timeZone)
        return formatClockComponents(comps, use24Hour: use24Hour, showSeconds: showSeconds)
    }

    private static func formatClockComponents(_ comps: DateComponents,
                                              use24Hour: Bool,
                                              showSeconds: Bool) -> String {
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0
        if use24Hour {
            return showSeconds
                ? String(format: "%02d:%02d:%02d", hour, minute, second)
                : String(format: "%02d:%02d", hour, minute)
        }
        let period = hour >= 12 ? "PM" : "AM"
        let hour12 = hour % 12 == 0 ? 12 : hour % 12
        return showSeconds
            ? String(format: "%d:%02d:%02d %@", hour12, minute, second, period)
            : String(format: "%d:%02d %@", hour12, minute, period)
    }

    // MARK: - Listening Ports Summary

    static func summarizePorts(entries: [PortManagerEntry],
                               config: MenuBarPortsConfig) -> MenuBarPortsSummary {
        let filter = config.filteredPorts
        let matching = filter.isEmpty ? entries : entries.filter { filter.contains($0.port) }
        let sorted = matching.sorted { lhs, rhs in
            if lhs.port != rhs.port { return lhs.port < rhs.port }
            return compareNames(lhs.processName, rhs.processName)
        }
        return MenuBarPortsSummary(
            menuBarText: "\(sorted.count)",
            entries: sorted
        )
    }

    // MARK: - Peripheral Battery Summary

    static func summarizePeripheralBattery(devices: [PeripheralBatteryDevice],
                                           config: MenuBarPeripheralBatteryConfig) -> MenuBarPeripheralBatterySummary {
        let filter = config.deviceNameFilter.lowercased()
        let sorted = devices.sorted { lhs, rhs in
            if lhs.percent != rhs.percent { return lhs.percent < rhs.percent }
            return compareNames(lhs.name, rhs.name)
        }
        let highlighted: PeripheralBatteryDevice?
        if filter.isEmpty {
            highlighted = sorted.first
        } else {
            highlighted = sorted.first { $0.name.lowercased().contains(filter) }
        }

        guard let highlighted else {
            return MenuBarPeripheralBatterySummary(
                menuBarText: "—",
                symbolName: MenuBarActivityKind.peripheralBattery.defaultSymbolName,
                highlightedDevice: nil,
                devices: sorted
            )
        }

        return MenuBarPeripheralBatterySummary(
            menuBarText: "\(highlighted.percent)%",
            symbolName: symbolName(for: highlighted.kind),
            highlightedDevice: highlighted,
            devices: sorted
        )
    }

    static func symbolName(for kind: PeripheralBatteryKind) -> String {
        switch kind {
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse"
        case .trackpad: return "rectangle.and.hand.point.up.left.filled"
        case .audio: return "headphones"
        case .device: return "battery.75percent"
        }
    }

    private static func compareNames(_ lhs: String, _ rhs: String) -> Bool {
        let order = lhs.localizedStandardCompare(rhs)
        if order != .orderedSame { return order == .orderedAscending }
        return lhs < rhs
    }
}
