// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

enum MenuBarActivitiesTests {
    static func run(_ suite: TestSuite) {
        // MARK: - Feature catalog, permissions, backup & localization

        suite.expect(AppFeature.menuBarActivities.group == .tools,
                     "Menu Bar Activities belongs to the Tools group")
        suite.expect(!AppFeature.menuBarActivities.installedByDefault,
                     "Menu Bar Activities stays opt-in until installed from Features")
        suite.expect(AppFeature.menuBarActivities.permissions == [.filesAndFolders, .calendar],
                     "Menu Bar Activities declares filesAndFolders and calendar permissions")
        suite.expect(!AppFeature.menuBarActivities.monitorsPermissionChanges(boolFor: { _ in true }),
                     "Menu Bar Activities relies on contextual access rather than background polling")
        suite.expect(AppFeature.menuBarActivities.settingsDestination == FeatureSettingsDestination(.menuBarActivities),
                     "Menu Bar Activities routes to its own Settings page")
        suite.expect(FeatureVisibilitySupport.features(for: .menuBarActivities) == [.menuBarActivities],
                     "Menu Bar Activities Settings page is gated by its own feature")
        suite.expect(ReleaseChangeAliases.features(inBullet: "Add Menu Bar Activities with live widgets and folders", section: "Added")
                     == [.menuBarActivities],
                     "release change aliases match Menu Bar Activities")

        let exportKeys = SettingsBackupSupport.exportKeys()
        suite.expect(SettingsBackupSupport.machineStateKeys.contains(DefaultsKey.menuBarActivitiesItems)
                     && !exportKeys.contains(DefaultsKey.menuBarActivitiesItems),
                     "pinned local folder paths in Menu Bar Activities never travel in portable backups")
        suite.expect(exportKeys.contains(DefaultsKey.menuBarActivitiesEnabled),
                     "Menu Bar Activities enable switch travels in settings backups")
        suite.expect(exportKeys.contains(DefaultsKey.menuBarActivitiesLiquidGlass),
                     "Menu Bar Activities Liquid Glass option travels in settings backups")
        suite.expect((Defaults.registeredDefaults[DefaultsKey.menuBarActivitiesLiquidGlass] as? Bool) == true,
                     "Menu Bar Activities Liquid Glass defaults to on")
        suite.expect(!MenuBarActivitiesSupport.usesLiquidGlass(enabled: false, reduceTransparency: false)
                     && !MenuBarActivitiesSupport.usesLiquidGlass(enabled: true, reduceTransparency: true),
                     "Liquid Glass stays off when disabled or when Reduce Transparency is active")

        let folderItem = MenuBarActivityItem(kind: .finderFolder, folder: MenuBarFolderConfig(path: "/tmp"))
        let calendarItem = MenuBarActivityItem(kind: .calendarEvent)
        let disabledCalendarItem = MenuBarActivityItem(kind: .calendarEvent, isEnabled: false)

        let activeFiles = AppFeature.activeFeatures(
            using: .filesAndFolders,
            isAvailable: { $0 == .menuBarActivities },
            boolFor: { $0 == DefaultsKey.menuBarActivitiesEnabled },
            stringFor: { _ in nil },
            dataFor: { $0 == DefaultsKey.menuBarActivitiesItems ? MenuBarActivitiesSupport.encode([folderItem]) : nil }
        )
        suite.expect(activeFiles == [.menuBarActivities],
                     "filesAndFolders is reported active when an enabled Finder Folder activity exists")

        let activeCalendar = AppFeature.activeFeatures(
            using: .calendar,
            isAvailable: { $0 == .menuBarActivities },
            boolFor: { $0 == DefaultsKey.menuBarActivitiesEnabled },
            stringFor: { _ in nil },
            dataFor: { $0 == DefaultsKey.menuBarActivitiesItems ? MenuBarActivitiesSupport.encode([calendarItem]) : nil }
        )
        suite.expect(activeCalendar == [.menuBarActivities],
                     "calendar is reported active when an enabled Calendar Event activity exists")

        let inactiveCalendar = AppFeature.activeFeatures(
            using: .calendar,
            isAvailable: { $0 == .menuBarActivities },
            boolFor: { $0 == DefaultsKey.menuBarActivitiesEnabled },
            stringFor: { _ in nil },
            dataFor: { $0 == DefaultsKey.menuBarActivitiesItems ? MenuBarActivitiesSupport.encode([folderItem, disabledCalendarItem]) : nil }
        )
        suite.expect(inactiveCalendar.isEmpty,
                     "calendar is not reported active when only disabled calendar items or folders exist")

        let baseStrings = FeatureStrings.menuBarActivities(.enUS)
        for language in AppLanguage.allCases {
            LocalizationTests.check(
                FeatureStrings.menuBarActivities(language),
                against: baseStrings,
                name: "menuBarActivities(\(language.rawValue))",
                suite: suite
            )
        }

        // MARK: - Model sanitization, encoding, reordering & path helpers

        let agentsItem = MenuBarActivityItem(
            kind: .aiAgents,
            displayStyle: .iconAndText,
            symbolName: "sparkles",
            label: "AI",
            aiAgents: MenuBarAIAgentsConfig(providerFilter: .claude, metric: .limitAndReset, limitFocus: .session, showRemaining: false)
        )
        let portsItem = MenuBarActivityItem(
            kind: .listeningPorts,
            ports: MenuBarPortsConfig(refreshIntervalSeconds: 10, portFilter: "3000, 5173")
        )
        let encoded = MenuBarActivitiesSupport.encode([folderItem, agentsItem, portsItem])
        let decoded = MenuBarActivitiesSupport.decode(encoded)
        suite.expect(decoded == [folderItem, agentsItem, portsItem],
                     "MenuBarActivityItem array round-trips cleanly across widget kinds")

        let invalidEmptyFolder = MenuBarActivityItem(kind: .finderFolder, folder: MenuBarFolderConfig(path: "   "))
        suite.expect(!invalidEmptyFolder.isValid, "Finder Folder activity with empty path is rejected")
        suite.expect(MenuBarActivitiesSupport.decode(MenuBarActivitiesSupport.encode([invalidEmptyFolder])).isEmpty,
                     "invalid Finder Folder items are filtered on decode")

        let reordered = MenuBarActivitiesSupport.reordered([folderItem, agentsItem, portsItem], moving: portsItem.id, to: folderItem.id)
        suite.expect(reordered == [portsItem, folderItem, agentsItem], "reordering moves activity to target index")

        suite.expect(MenuBarActivitiesSupport.abbreviatedPath("/Users/alice/Downloads", homeDirectory: "/Users/alice") == "~/Downloads",
                     "abbreviatedPath shortens home directory prefix")
        suite.expect(MenuBarActivitiesSupport.defaultSymbol(forPath: "/Users/alice/Downloads", homeDirectory: "/Users/alice") == "arrow.down.circle.fill",
                     "Downloads picks download symbol by default")

        // MARK: - Widget 1: Finder Folder directory listing, packages, sorting & symlink cycle guard

        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("vorssaint-activities-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        do {
            try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            let subA = tempRoot.appendingPathComponent("Alpha", isDirectory: true)
            let subB = tempRoot.appendingPathComponent("Beta", isDirectory: true)
            let appBundle = tempRoot.appendingPathComponent("Demo.app", isDirectory: true)
            let hiddenFile = tempRoot.appendingPathComponent(".env")
            try fm.createDirectory(at: subA, withIntermediateDirectories: true)
            try fm.createDirectory(at: subB, withIntermediateDirectories: true)
            try fm.createDirectory(at: appBundle, withIntermediateDirectories: true)
            try Data("SECRET=1".utf8).write(to: hiddenFile)
            let file2 = tempRoot.appendingPathComponent("file2.txt")
            let file10 = tempRoot.appendingPathComponent("file10.txt")
            try Data("2".utf8).write(to: file2)
            try Data("10".utf8).write(to: file10)

            let listing = MenuBarActivitiesSupport.listDirectory(
                at: tempRoot,
                showHidden: false,
                foldersFirst: true,
                sortOrder: .name
            )
            suite.expect(listing.failure == nil && listing.entries.map(\.name) == ["Alpha", "Beta", "Demo.app", "file2.txt", "file10.txt"],
                         "Finder folder lists subdirectories first with natural sort and treats .app as file")
            suite.expect(listing.entries.filter(\.isBrowsableFolder).map(\.name) == ["Alpha", "Beta"],
                         "only non-package directories expose browsable submenus")

            let withHidden = MenuBarActivitiesSupport.listDirectory(at: tempRoot, showHidden: true, foldersFirst: true, sortOrder: .name)
            suite.expect(withHidden.entries.contains { $0.name == ".env" },
                         "showHidden reveals dotfiles")

            let loopLink = subA.appendingPathComponent("loop")
            try fm.createSymbolicLink(at: loopLink, withDestinationURL: tempRoot)
            let canonicalRoot = tempRoot.resolvingSymlinksInPath().standardizedFileURL.path
            suite.expect(!MenuBarActivitiesSupport.canDescend(into: loopLink, depth: 1, visitedCanonicalPaths: [canonicalRoot]),
                         "symlink loop back to an ancestor folder is prevented")
            suite.expect(MenuBarActivitiesSupport.canDescend(into: subB, depth: 1, visitedCanonicalPaths: [canonicalRoot]),
                         "valid unvisited subfolder can descend")
            suite.expect(!MenuBarActivitiesSupport.canDescend(into: subB, depth: MenuBarActivitiesSupport.maximumSubmenuDepth, visitedCanonicalPaths: [canonicalRoot]),
                         "submenu depth is bounded")
        } catch {
            suite.expect(false, "temporary folder fixture failed: \(error)")
        }

        // MARK: - Widget 2: AI Agents usage & reset countdowns

        let now = Date(timeIntervalSince1970: 1_750_000_000)
        let sessionWindow = AgentLimitWindow(
            id: "claude.session",
            kind: .session,
            minutes: 300,
            scope: nil,
            usedPercent: 64.2,
            resetsAt: now.addingTimeInterval(102 * 60)
        )
        let weeklyWindow = AgentLimitWindow(
            id: "claude.weekly",
            kind: .weekly,
            minutes: 10_080,
            scope: nil,
            usedPercent: 32.0,
            resetsAt: now.addingTimeInterval(50 * 3600)
        )
        var snapshot = AgentUsageSnapshot()
        snapshot.loaded = true
        snapshot.now = now
        snapshot.seen = [.claude, .codex]
        snapshot.limits[.claude] = AgentLimits(provider: .claude, windows: [sessionWindow, weeklyWindow], observedAt: now, source: .account)
        var todayUsage = AgentPeriodUsage()
        let claudeTotals = AgentTotals(tokens: AgentTokens(input: 500_000, cacheWrite: 0, cacheRead: 900_000, output: 100_000, reasoning: 0), cost: 4.25, savings: 0, requests: 12, unpriced: 0)
        todayUsage.byProvider[.claude] = claudeTotals
        todayUsage.total = claudeTotals
        snapshot.periods[.today] = todayUsage

        let usedSummary = MenuBarActivitiesSupport.summarizeAgentUsage(
            snapshot: snapshot,
            config: MenuBarAIAgentsConfig(providerFilter: .claude, metric: .limitAndReset, limitFocus: .session, showRemaining: false),
            now: now
        )
        suite.expect(usedSummary.menuBarText == "64% · 1h 42m",
                     "AI Agents formats used limit percentage and reset countdown")

        let remainingSummary = MenuBarActivitiesSupport.summarizeAgentUsage(
            snapshot: snapshot,
            config: MenuBarAIAgentsConfig(providerFilter: .claude, metric: .limitAndReset, limitFocus: .session, showRemaining: true),
            now: now
        )
        suite.expect(remainingSummary.menuBarText == "36% · 1h 42m",
                     "AI Agents supports remaining percentage mode")

        let costSummary = MenuBarActivitiesSupport.summarizeAgentUsage(
            snapshot: snapshot,
            config: MenuBarAIAgentsConfig(providerFilter: .auto, metric: .todayCost),
            now: now
        )
        suite.expect(costSummary.menuBarText == "$4.25", "AI Agents formats today's spend")

        let tokenSummary = MenuBarActivitiesSupport.summarizeAgentUsage(
            snapshot: snapshot,
            config: MenuBarAIAgentsConfig(providerFilter: .auto, metric: .todayTokens),
            now: now
        )
        suite.expect(tokenSummary.menuBarText == "1.5M", "AI Agents formats today's token count")
        suite.expect(MenuBarAIAgentsConfig(metric: .limitAndReset).needsCountdownTick
                     && MenuBarAIAgentsConfig(metric: .resetCountdown).needsCountdownTick
                     && !MenuBarAIAgentsConfig(metric: .todayCost).needsCountdownTick
                     && !MenuBarAIAgentsConfig(metric: .todayTokens).needsCountdownTick
                     && !MenuBarAIAgentsConfig(metric: .limitPercent).needsCountdownTick,
                     "only countdown-based AI agent metrics request a periodic 30s tick")

        // MARK: - Widget 3: Next Calendar Event

        let meetingURL = URL(string: "https://meet.google.com/abc-defg-hij")
        let upcomingEvent = NotchCalendarEvent(
            id: "ev-1",
            title: "Daily Standup",
            calendar: "Work",
            start: now.addingTimeInterval(14 * 60),
            end: now.addingTimeInterval(44 * 60),
            allDay: false,
            location: "",
            meetingURL: meetingURL
        )
        let ongoingEvent = NotchCalendarEvent(
            id: "ev-0",
            title: "Architecture Review",
            calendar: "Work",
            start: now.addingTimeInterval(-10 * 60),
            end: now.addingTimeInterval(20 * 60),
            allDay: false,
            location: "",
            meetingURL: meetingURL
        )
        let upcomingCal = MenuBarActivitiesSupport.summarizeCalendar(
            events: [upcomingEvent],
            config: MenuBarCalendarConfig(leadHours: 12, maxTitleLength: 18, includeAllDay: false),
            now: now
        )
        suite.expect(upcomingCal.menuBarText == "Daily Standup · 14m" && !upcomingCal.isOngoing,
                     "Calendar activity formats upcoming event and countdown")

        let ongoingCal = MenuBarActivitiesSupport.summarizeCalendar(
            events: [ongoingEvent, upcomingEvent],
            config: MenuBarCalendarConfig(leadHours: 12, maxTitleLength: 14, includeAllDay: false),
            now: now
        )
        suite.expect(ongoingCal.isOngoing && ongoingCal.menuBarText.hasPrefix("Now · ") && ongoingCal.menuBarText.hasSuffix("(20m)"),
                     "Calendar activity prioritizes ongoing meeting and truncates long titles")

        // MARK: - Widget 4: Timer / Pomodoro / Stopwatch state machine

        var timer = MenuBarActivityTimerState()
        suite.expect(!timer.isActive && timer.displayClock(at: now) == nil, "idle timer has no active clock")
        timer.startCountdown(seconds: 25 * 60, mode: .pomodoroWork, now: now)
        suite.expect(timer.isRunning && timer.displayClock(at: now) == "25:00", "started Pomodoro shows 25:00")
        suite.expect(timer.displayClock(at: now.addingTimeInterval(65)) == "23:55", "running Pomodoro counts down accurately")
        timer.pause(now: now.addingTimeInterval(65))
        suite.expect(timer.isPaused && timer.displayClock(at: now.addingTimeInterval(200)) == "23:55",
                     "paused Pomodoro freezes remaining time")
        timer.resume(now: now.addingTimeInterval(200))
        suite.expect(timer.isRunning && !timer.tick(now: now.addingTimeInterval(300)), "timer does not complete before deadline")
        suite.expect(timer.tick(now: now.addingTimeInterval(200 + 25 * 60)) && timer.completed,
                     "timer transitions into completed state at deadline")

        timer.startStopwatch(now: now)
        suite.expect(timer.displayClock(at: now.addingTimeInterval(3661)) == "1:01:01",
                     "stopwatch formats hours, minutes, and seconds")

        // MARK: - Widget 5: Listening Ports

        let samplePorts = [
            PortManagerEntry(port: 5173, protocolName: "TCP", address: "127.0.0.1", pid: 200, processName: "vite", startedAt: 1),
            PortManagerEntry(port: 3000, protocolName: "TCP", address: "127.0.0.1", pid: 100, processName: "node", startedAt: 1),
            PortManagerEntry(port: 8080, protocolName: "TCP", address: "*", pid: 300, processName: "java", startedAt: 1),
        ]
        let allPorts = MenuBarActivitiesSupport.summarizePorts(entries: samplePorts, config: MenuBarPortsConfig())
        suite.expect(allPorts.menuBarText == "3" && allPorts.entries.map(\.port) == [3000, 5173, 8080],
                     "Listening Ports sorts ascending by port and counts active entries")
        let filteredPorts = MenuBarActivitiesSupport.summarizePorts(
            entries: samplePorts,
            config: MenuBarPortsConfig(portFilter: "3000, 8080")
        )
        suite.expect(filteredPorts.menuBarText == "2" && filteredPorts.entries.map(\.port) == [3000, 8080],
                     "Listening Ports honors optional comma-separated port filter")

        // MARK: - Widget 6: World Clock

        let clockConfig = MenuBarWorldClockConfig(timeZoneIdentifier: "UTC", use24Hour: true, showSeconds: false, showZoneCode: true)
        let utcClock = MenuBarActivitiesSupport.formatWorldClock(
            config: clockConfig,
            customLabel: "",
            now: Date(timeIntervalSince1970: 0),
            localTimeZone: TimeZone(secondsFromGMT: 0)!
        )
        suite.expect(utcClock.menuBarText == "UTC 00:00", "World Clock formats UTC 24-hour clock cleanly")
        suite.expect(MenuBarActivitiesSupport.formatWorldClockMenuBarText(
            config: MenuBarWorldClockConfig(timeZoneIdentifier: "UTC", use24Hour: false, showSeconds: true, showZoneCode: false),
            customLabel: "",
            now: Date(timeIntervalSince1970: 13 * 3600 + 5 * 60 + 9)
        ) == "1:05:09 PM", "World Clock formats 12-hour time with seconds without DateFormatter")
        suite.expect(MenuBarActivitiesSupport.formatWorldClockMenuBarText(
            config: MenuBarWorldClockConfig(timeZoneIdentifier: "UTC", use24Hour: false, showSeconds: false, showZoneCode: false),
            customLabel: "",
            now: Date(timeIntervalSince1970: 0)
        ) == "12:00 AM", "World Clock formats midnight as 12:00 AM in 12-hour mode")
        let minuteDelay = MenuBarActivitiesSupport.nextMinuteAlignmentDelay(from: Date(timeIntervalSince1970: 15))
        suite.expectClose(minuteDelay, 45.05, "minute alignment targets the start of the next minute", tol: 0.01)
        suite.expect(!utcClock.entries.isEmpty && utcClock.entries.first?.identifier == "UTC",
                     "World Clock dropdown includes primary timezone first")

        // MARK: - Widget 7: Peripheral Battery

        let devices = [
            PeripheralBatteryDevice(id: "kb", name: "Magic Keyboard", percent: 78, kind: .keyboard),
            PeripheralBatteryDevice(id: "ap", name: "AirPods Pro", percent: 42, kind: .audio),
        ]
        let lowestBattery = MenuBarActivitiesSupport.summarizePeripheralBattery(
            devices: devices,
            config: MenuBarPeripheralBatteryConfig()
        )
        suite.expect(lowestBattery.menuBarText == "42%" && lowestBattery.highlightedDevice?.name == "AirPods Pro" && lowestBattery.symbolName == "headphones",
                     "Peripheral Battery highlights the lowest battery connected device with matching symbol")
        let filteredBattery = MenuBarActivitiesSupport.summarizePeripheralBattery(
            devices: devices,
            config: MenuBarPeripheralBatteryConfig(deviceNameFilter: "keyboard")
        )
        suite.expect(filteredBattery.menuBarText == "78%" && filteredBattery.symbolName == "keyboard",
                     "Peripheral Battery honors optional device name filter")

        // MARK: - Widget 8: Rotating Loop

        let nestedRotating = MenuBarActivityItem(kind: .rotating)
        let rotatingFolderSlot = MenuBarActivityItem(kind: .finderFolder, folder: MenuBarFolderConfig(path: "/tmp"))
        let rotatingCalendarSlot = MenuBarActivityItem(kind: .calendarEvent)
        let rotatingAgentsSlot = MenuBarActivityItem(kind: .aiAgents)
        let rotatingClockSlot = MenuBarActivityItem(kind: .worldClock)
        let rotatingItem = MenuBarActivityItem(
            kind: .rotating,
            rotating: MenuBarRotatingConfig(
                rotationIntervalSeconds: 8,
                skipIdleSlots: true,
                slots: [rotatingAgentsSlot, rotatingCalendarSlot, rotatingClockSlot, rotatingFolderSlot, nestedRotating]
            )
        )
        suite.expect(rotatingItem.isValid && rotatingItem.rotating?.slots.count == 4,
                     "Rotating activity strips nested rotating items and retains valid slots")
        suite.expect(MenuBarActivitiesSupport.decode(MenuBarActivitiesSupport.encode([rotatingItem])) == [rotatingItem],
                     "Rotating activity and its embedded slots round-trip cleanly through JSON")

        let emptyRotating = MenuBarActivityItem(
            kind: .rotating,
            rotating: MenuBarRotatingConfig(slots: [])
        )
        suite.expect(!emptyRotating.isValid, "Rotating activity with no enabled slots is invalid")

        // Permissions propagate through nested rotating slots
        let nestedCalendarActive = AppFeature.activeFeatures(
            using: .calendar,
            isAvailable: { $0 == .menuBarActivities },
            boolFor: { $0 == DefaultsKey.menuBarActivitiesEnabled },
            stringFor: { _ in nil },
            dataFor: { $0 == DefaultsKey.menuBarActivitiesItems ? MenuBarActivitiesSupport.encode([rotatingItem]) : nil }
        )
        let nestedFolderActive = AppFeature.activeFeatures(
            using: .filesAndFolders,
            isAvailable: { $0 == .menuBarActivities },
            boolFor: { $0 == DefaultsKey.menuBarActivitiesEnabled },
            stringFor: { _ in nil },
            dataFor: { $0 == DefaultsKey.menuBarActivitiesItems ? MenuBarActivitiesSupport.encode([rotatingItem]) : nil }
        )
        suite.expect(nestedCalendarActive == [.menuBarActivities] && nestedFolderActive == [.menuBarActivities],
                     "Permissions portal detects calendar and folder slots nested inside a Rotating Loop")

        // Rotation index advancement, idle skipping, wrap-around, and all-idle fallback
        suite.expect(MenuBarActivitiesSupport.nextRotatingIndex(current: 0, slotCount: 4, eligibleIndices: [0, 2, 3]) == 2,
                     "nextRotatingIndex skips ineligible idle slots")
        suite.expect(MenuBarActivitiesSupport.nextRotatingIndex(current: 3, slotCount: 4, eligibleIndices: [0, 2, 3]) == 0,
                     "nextRotatingIndex wraps back to the first eligible slot")
        suite.expect(MenuBarActivitiesSupport.nextRotatingIndex(current: 1, slotCount: 3, eligibleIndices: []) == 2,
                     "nextRotatingIndex falls back to cycling all slots when every slot is idle")
        suite.expect(MenuBarActivitiesSupport.resolvedRotatingIndex(current: 1, slotCount: 4, eligibleIndices: [0, 2]) == 0,
                     "resolvedRotatingIndex snaps to the first eligible slot when current slot becomes idle")
        suite.expect(MenuBarActivitiesSupport.resolvedRotatingIndex(current: 2, slotCount: 4, eligibleIndices: [0, 2]) == 2,
                     "resolvedRotatingIndex preserves current slot while still eligible")

        // Rotation animation encoding + backward-compatible default
        let animatedRotating = MenuBarActivityItem(
            kind: .rotating,
            rotating: MenuBarRotatingConfig(
                rotationIntervalSeconds: 5,
                skipIdleSlots: true,
                transitionAnimation: .crossfade,
                slots: [rotatingAgentsSlot, rotatingClockSlot]
            )
        )
        let decodedAnimated = MenuBarActivitiesSupport.decode(MenuBarActivitiesSupport.encode([animatedRotating]))
        suite.expect(decodedAnimated.first?.rotating?.transitionAnimation == .crossfade,
                     "Rotating activity preserves its selected switch animation across encode/decode")

        let legacyRotatingJSON = #"{"rotationIntervalSeconds":10,"skipIdleSlots":false,"slots":[]}"#
        let decodedLegacyConfig = try? JSONDecoder().decode(MenuBarRotatingConfig.self, from: Data(legacyRotatingJSON.utf8))
        suite.expect(decodedLegacyConfig?.transitionAnimation == .slideUp,
                     "legacy Rotating configs without transitionAnimation default to slideUp")

        // Consistent fixed status item length across all activities and rotating loops
        let measure: (String, Bool) -> CGFloat = { text, _ in CGFloat(text.count) * 7.0 }
        let iconFolder = MenuBarActivityItem(kind: .finderFolder, displayStyle: .icon, folder: MenuBarFolderConfig(path: "/tmp"))
        let iconBattery = MenuBarActivityItem(kind: .peripheralBattery, displayStyle: .icon)
        suite.expect(MenuBarActivitiesSupport.fixedStatusItemLength(for: iconFolder, measureText: measure)
                     == MenuBarActivitiesSupport.iconOnlyStatusLength
                     && MenuBarActivitiesSupport.fixedStatusItemLength(for: iconBattery, measureText: measure)
                     == MenuBarActivitiesSupport.iconOnlyStatusLength,
                     "all icon-only activities share the exact same consistent menu bar width")

        let agentsLen = MenuBarActivitiesSupport.fixedStatusItemLength(for: rotatingAgentsSlot, measureText: measure)
        let clockLen = MenuBarActivitiesSupport.fixedStatusItemLength(for: rotatingClockSlot, measureText: measure)
        let batterySlot = MenuBarActivityItem(kind: .peripheralBattery)
        let batteryLen = MenuBarActivitiesSupport.fixedStatusItemLength(for: batterySlot, measureText: measure)
        let loopItem = MenuBarActivityItem(
            kind: .rotating,
            displayStyle: .iconAndText,
            rotating: MenuBarRotatingConfig(slots: [batterySlot, rotatingClockSlot, rotatingAgentsSlot])
        )
        let loopLen = MenuBarActivitiesSupport.fixedStatusItemLength(for: loopItem, measureText: measure)
        suite.expect(loopLen == max(agentsLen, max(clockLen, batteryLen))
                     && loopLen >= MenuBarActivitiesSupport.minimumTextStatusLength
                     && loopLen <= MenuBarActivitiesSupport.maximumStatusLength,
                     "Rotating Loop locks to the widest enabled slot so cycling never shifts neighboring menu bar icons")

        let glassIconLen = MenuBarActivitiesSupport.fixedStatusItemLength(for: iconFolder, liquidGlass: true, measureText: measure)
        let glassLoopLen = MenuBarActivitiesSupport.fixedStatusItemLength(for: loopItem, liquidGlass: true, measureText: measure)
        suite.expect(glassIconLen == MenuBarActivitiesSupport.iconOnlyGlassStatusLength
                     && glassLoopLen >= loopLen
                     && glassLoopLen <= MenuBarActivitiesSupport.maximumStatusLength,
                     "Liquid Glass capsule reserves consistent padding for icon-only and rotating status items")
    }
}
