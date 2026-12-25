// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit

/// Builds native NSMenu dropdowns for each Menu Bar Activity widget, including
/// lazy recursive submenus for Finder Folders.
extension MenuBarActivitiesService {
    func populateMenu(_ menu: NSMenu, context: MenuContext) {
        menu.removeAllItems()
        let strings = FeatureStrings.menuBarActivities(L10n.shared.language)

        switch context.kind {
        case .folderSubmenu(let url, let depth, let visited, let config):
            populateFolderMenu(
                menu,
                url: url,
                depth: depth,
                visitedCanonicalPaths: visited,
                config: config,
                strings: strings
            )

        case .activity(let id):
            guard let item = items.first(where: { $0.id == id }) else { return }
            populateActivityMenu(menu, item: item, includeFooter: true, strings: strings)
        }
    }

    private func populateActivityMenu(_ menu: NSMenu,
                                      item: MenuBarActivityItem,
                                      includeFooter: Bool,
                                      strings: MenuBarActivitiesStrings) {
        switch item.kind {
        case .finderFolder:
            let config = item.folder ?? MenuBarFolderConfig()
            let canonical = config.url.resolvingSymlinksInPath().standardizedFileURL.path
            populateFolderMenu(
                menu,
                url: config.url,
                depth: includeFooter ? 0 : 1,
                visitedCanonicalPaths: [canonical],
                config: config,
                strings: strings
            )
        case .aiAgents:
            populateAIAgentsMenu(menu, item: item, includeFooter: includeFooter, strings: strings)
        case .calendarEvent:
            populateCalendarMenu(menu, item: item, includeFooter: includeFooter, strings: strings)
        case .timer:
            populateTimerMenu(menu, item: item, includeFooter: includeFooter, strings: strings)
        case .listeningPorts:
            populatePortsMenu(menu, item: item, includeFooter: includeFooter, strings: strings)
        case .worldClock:
            populateWorldClockMenu(menu, item: item, includeFooter: includeFooter, strings: strings)
        case .peripheralBattery:
            populatePeripheralBatteryMenu(menu, item: item, includeFooter: includeFooter, strings: strings)
        case .rotating:
            populateRotatingMenu(menu, item: item, strings: strings)
        }
    }

    // MARK: - 1. Finder Folder (with lazy recursive hover submenus)

    private func populateFolderMenu(_ menu: NSMenu,
                                    url: URL,
                                    depth: Int,
                                    visitedCanonicalPaths: Set<String>,
                                    config: MenuBarFolderConfig,
                                    strings: MenuBarActivitiesStrings) {
        let listing = MenuBarActivitiesSupport.listDirectory(
            at: url,
            showHidden: config.showHidden,
            foldersFirst: config.foldersFirst,
            sortOrder: config.sortOrder
        )

        let openFolderItem = NSMenuItem(
            title: strings.openInFinder,
            action: #selector(openFolderInFinder(_:)),
            keyEquivalent: ""
        )
        openFolderItem.target = self
        openFolderItem.representedObject = url
        openFolderItem.image = Self.menuSymbolImage(named: "folder")
        openFolderItem.isEnabled = listing.failure != .notFound && listing.failure != .notDirectory
        menu.addItem(openFolderItem)

        menu.addItem(.separator())

        if let failure = listing.failure {
            let message: String
            switch failure {
            case .notFound: message = strings.folderNotFound
            case .notDirectory: message = strings.folderUnreadable
            case .permissionDenied: message = strings.folderPermissionDenied
            case .unreadable: message = strings.folderUnreadable
            }
            menu.addItem(disabledInfoItem(message))
        } else if listing.entries.isEmpty {
            menu.addItem(disabledInfoItem(strings.emptyFolder))
        } else {
            for entry in listing.entries {
                addFolderEntryItems(
                    for: entry,
                    to: menu,
                    depth: depth,
                    visitedCanonicalPaths: visitedCanonicalPaths,
                    config: config,
                    strings: strings
                )
            }
            if listing.truncatedCount > 0 {
                menu.addItem(disabledInfoItem(String(format: strings.moreItemsFormat, listing.truncatedCount)))
            }
        }

        if depth == 0 {
            addConfigureFooter(to: menu, strings: strings)
        }
    }

    private func addFolderEntryItems(for entry: MenuBarFolderEntry,
                                     to menu: NSMenu,
                                     depth: Int,
                                     visitedCanonicalPaths: Set<String>,
                                     config: MenuBarFolderConfig,
                                     strings: MenuBarActivitiesStrings) {
        let icon = Self.workspaceIcon(for: entry.url)

        let item = NSMenuItem(
            title: entry.name,
            action: #selector(openEntry(_:)),
            keyEquivalent: ""
        )
        item.target = self
        item.representedObject = entry.url
        item.image = icon

        if entry.isBrowsableFolder,
           MenuBarActivitiesSupport.canDescend(
               into: entry.url,
               depth: depth,
               visitedCanonicalPaths: visitedCanonicalPaths
           ) {
            let submenu = NSMenu(title: entry.name)
            submenu.delegate = self
            submenu.autoenablesItems = false
            let canonical = entry.url.resolvingSymlinksInPath().standardizedFileURL.path
            var nextVisited = visitedCanonicalPaths
            nextVisited.insert(canonical)
            menuContexts.setObject(
                MenuContext(kind: .folderSubmenu(
                    url: entry.url,
                    depth: depth + 1,
                    visitedCanonicalPaths: nextVisited,
                    config: config
                )),
                forKey: submenu
            )
            item.submenu = submenu
            menu.addItem(item)
        } else {
            menu.addItem(item)

            // Holding Option on any file reveals it in Finder instead of opening it.
            let revealItem = NSMenuItem(
                title: "\(entry.name) — \(strings.revealInFinder)",
                action: #selector(revealEntryInFinder(_:)),
                keyEquivalent: ""
            )
            revealItem.target = self
            revealItem.representedObject = entry.url
            revealItem.image = icon
            revealItem.isAlternate = true
            revealItem.keyEquivalentModifierMask = [.option]
            menu.addItem(revealItem)
        }
    }

    // MARK: - 2. AI Agents Usage & Resets

    private func populateAIAgentsMenu(_ menu: NSMenu,
                                      item: MenuBarActivityItem,
                                      includeFooter: Bool,
                                      strings: MenuBarActivitiesStrings) {
        let config = item.aiAgents ?? MenuBarAIAgentsConfig()
        let now = Date()
        let summary = MenuBarActivitiesSupport.summarizeAgentUsage(
            snapshot: latestAgentSnapshot,
            config: config,
            now: now
        )

        if summary.providers.isEmpty {
            menu.addItem(disabledInfoItem(strings.agentsNoData))
        } else {
            for (index, row) in summary.providers.enumerated() {
                if index > 0 { menu.addItem(.separator()) }
                let headerTitle = row.isWorking
                    ? "\(row.provider.displayName) · \(strings.agentsWorkingBadge)"
                    : row.provider.displayName
                let header = disabledHeaderItem(headerTitle, symbol: row.provider.symbol)
                menu.addItem(header)

                if let session = row.sessionWindow {
                    menu.addItem(disabledInfoItem(
                        formatAgentWindowLine(
                            label: strings.agentsSessionLabel,
                            window: session,
                            showRemaining: config.showRemaining,
                            now: now,
                            strings: strings
                        )
                    ))
                }
                if let weekly = row.weeklyWindow {
                    menu.addItem(disabledInfoItem(
                        formatAgentWindowLine(
                            label: strings.agentsWeeklyLabel,
                            window: weekly,
                            showRemaining: config.showRemaining,
                            now: now,
                            strings: strings
                        )
                    ))
                }
                let todayLine = String(
                    format: strings.agentsTodayFormat,
                    MenuBarActivitiesSupport.formatTokenCount(row.todayTokens),
                    MenuBarActivitiesSupport.formatCurrency(row.todayCost)
                )
                menu.addItem(disabledInfoItem("  \(todayLine)"))
            }
        }

        menu.addItem(.separator())
        let refresh = NSMenuItem(
            title: strings.refreshNow,
            action: #selector(refreshAgentsAction(_:)),
            keyEquivalent: ""
        )
        refresh.target = self
        refresh.image = Self.menuSymbolImage(named: "arrow.clockwise")
        menu.addItem(refresh)

        if includeFooter { addConfigureFooter(to: menu, strings: strings) }
    }

    private func formatAgentWindowLine(label: String,
                                       window: AgentLimitWindow,
                                       showRemaining: Bool,
                                       now: Date,
                                       strings: MenuBarActivitiesStrings) -> String {
        let pct = MenuBarActivitiesSupport.displayPercent(for: window, showRemaining: showRemaining)
        let suffix = showRemaining ? strings.agentsLeftSuffix : strings.agentsUsedSuffix
        var line = "  \(label): \(pct)% \(suffix)"
        if let resetDate = window.resetsAt ?? window.estimatedResetsAt, resetDate > now {
            let countdown = MenuBarActivitiesSupport.formatCountdown(resetDate.timeIntervalSince(now))
            line += " · " + String(format: strings.agentsResetsInFormat, countdown)
        }
        return line
    }

    // MARK: - 3. Next Calendar Event

    private func populateCalendarMenu(_ menu: NSMenu,
                                      item: MenuBarActivityItem,
                                      includeFooter: Bool,
                                      strings: MenuBarActivitiesStrings) {
        let config = item.calendar ?? MenuBarCalendarConfig()
        let now = Date()

        if !calendarHasAccess {
            menu.addItem(disabledInfoItem(strings.calendarPermissionNeeded))
            let grant = NSMenuItem(
                title: strings.calendarGrantAccess,
                action: #selector(grantCalendarAccessAction(_:)),
                keyEquivalent: ""
            )
            grant.target = self
            grant.image = Self.menuSymbolImage(named: "calendar.badge.plus")
            menu.addItem(grant)
            if includeFooter { addConfigureFooter(to: menu, strings: strings) }
            return
        }

        let summary = MenuBarActivitiesSupport.summarizeCalendar(
            events: calendarEvents,
            config: config,
            now: now,
            nowLabel: strings.calendarNowLabel,
            emptyLabel: strings.calendarNoEvents
        )

        if let highlighted = summary.highlightedEvent, let meetingURL = highlighted.meetingURL {
            let joinItem = NSMenuItem(
                title: "\(strings.calendarJoinMeeting): \(MenuBarActivitiesSupport.truncatedTitle(highlighted.title, maxLength: 32))",
                action: #selector(openURLAction(_:)),
                keyEquivalent: ""
            )
            joinItem.target = self
            joinItem.representedObject = meetingURL
            joinItem.image = Self.menuSymbolImage(named: "video.fill")
            menu.addItem(joinItem)
            menu.addItem(.separator())
        }

        if summary.todayEvents.isEmpty {
            menu.addItem(disabledInfoItem(strings.calendarNoEvents))
        } else {
            let formatter = Self.calendarShortTimeFormatter

            for event in summary.todayEvents.prefix(15) {
                let timePrefix = event.allDay
                    ? strings.calendarAllDay
                    : "\(formatter.string(from: event.start))–\(formatter.string(from: event.end))"
                let title = "\(timePrefix)  \(event.title)"

                if let meetingURL = event.meetingURL {
                    let row = NSMenuItem(
                        title: title,
                        action: #selector(openURLAction(_:)),
                        keyEquivalent: ""
                    )
                    row.target = self
                    row.representedObject = meetingURL
                    row.image = Self.menuSymbolImage(named: "video")
                    menu.addItem(row)
                } else {
                    let row = NSMenuItem(
                        title: title,
                        action: #selector(openCalendarAppAction(_:)),
                        keyEquivalent: ""
                    )
                    row.target = self
                    row.image = Self.menuSymbolImage(named: "calendar")
                    menu.addItem(row)
                }
            }
        }

        menu.addItem(.separator())

        let openCalendar = NSMenuItem(
            title: strings.calendarOpenApp,
            action: #selector(openCalendarAppAction(_:)),
            keyEquivalent: ""
        )
        openCalendar.target = self
        openCalendar.image = Self.menuSymbolImage(named: "calendar")
        menu.addItem(openCalendar)

        let refresh = NSMenuItem(
            title: strings.refreshNow,
            action: #selector(refreshCalendarAction(_:)),
            keyEquivalent: ""
        )
        refresh.target = self
        refresh.image = Self.menuSymbolImage(named: "arrow.clockwise")
        menu.addItem(refresh)

        if includeFooter { addConfigureFooter(to: menu, strings: strings) }
    }

    // MARK: - 4. Timer / Pomodoro

    private func populateTimerMenu(_ menu: NSMenu,
                                   item: MenuBarActivityItem,
                                   includeFooter: Bool,
                                   strings: MenuBarActivitiesStrings) {
        let config = item.timer ?? MenuBarTimerConfig()
        let state = timerStates[item.id] ?? MenuBarActivityTimerState()
        let now = Date()

        if state.isActive {
            let modeName: String
            switch state.mode {
            case .idle: modeName = strings.timerIdleLabel
            case .pomodoroWork: modeName = strings.timerFocusMode
            case .pomodoroBreak: modeName = strings.timerBreakMode
            case .countdown: modeName = strings.timerCountdownMode
            case .stopwatch: modeName = strings.timerStopwatchMode
            }
            let clock = state.completed ? strings.timerFinishedTitle : (state.displayClock(at: now) ?? "00:00")
            menu.addItem(disabledHeaderItem("\(modeName) · \(clock)", symbol: "timer"))

            if !state.completed {
                let toggleItem = NSMenuItem(
                    title: state.isRunning ? strings.timerPause : strings.timerResume,
                    action: #selector(pauseOrResumeTimerAction(_:)),
                    keyEquivalent: ""
                )
                toggleItem.target = self
                toggleItem.representedObject = item.id
                toggleItem.image = Self.menuSymbolImage(named: state.isRunning ? "pause.fill" : "play.fill")
                menu.addItem(toggleItem)
            }

            let resetItem = NSMenuItem(
                title: strings.timerReset,
                action: #selector(resetTimerAction(_:)),
                keyEquivalent: ""
            )
            resetItem.target = self
            resetItem.representedObject = item.id
            resetItem.image = Self.menuSymbolImage(named: "arrow.counterclockwise")
            menu.addItem(resetItem)

            let stopItem = NSMenuItem(
                title: strings.timerStop,
                action: #selector(stopTimerAction(_:)),
                keyEquivalent: ""
            )
            stopItem.target = self
            stopItem.representedObject = item.id
            stopItem.image = Self.menuSymbolImage(named: "stop.fill")
            menu.addItem(stopItem)

            menu.addItem(.separator())
        }

        let focusItem = NSMenuItem(
            title: String(format: strings.timerStartPomodoroFormat, config.pomodoroMinutes),
            action: #selector(startTimerAction(_:)),
            keyEquivalent: ""
        )
        focusItem.target = self
        focusItem.representedObject = TimerActionPayload(
            itemID: item.id,
            minutes: config.pomodoroMinutes,
            mode: .pomodoroWork
        )
        focusItem.image = Self.menuSymbolImage(named: "flame.fill")
        menu.addItem(focusItem)

        let breakItem = NSMenuItem(
            title: String(format: strings.timerStartBreakFormat, config.breakMinutes),
            action: #selector(startTimerAction(_:)),
            keyEquivalent: ""
        )
        breakItem.target = self
        breakItem.representedObject = TimerActionPayload(
            itemID: item.id,
            minutes: config.breakMinutes,
            mode: .pomodoroBreak
        )
        breakItem.image = Self.menuSymbolImage(named: "cup.and.saucer.fill")
        menu.addItem(breakItem)

        let quickMenu = NSMenu(title: strings.timerQuickCountdown)
        quickMenu.autoenablesItems = false
        for minutes in [1, 5, 10, 15, 20, 30, 45, 60] {
            let preset = NSMenuItem(
                title: String(format: strings.timerMinutesFormat, minutes),
                action: #selector(startTimerAction(_:)),
                keyEquivalent: ""
            )
            preset.target = self
            preset.representedObject = TimerActionPayload(itemID: item.id, minutes: minutes, mode: .countdown)
            quickMenu.addItem(preset)
        }
        let quickParent = NSMenuItem(title: strings.timerQuickCountdown, action: nil, keyEquivalent: "")
        quickParent.image = Self.menuSymbolImage(named: "timer")
        quickParent.submenu = quickMenu
        menu.addItem(quickParent)

        let stopwatchItem = NSMenuItem(
            title: strings.timerStartStopwatch,
            action: #selector(startTimerAction(_:)),
            keyEquivalent: ""
        )
        stopwatchItem.target = self
        stopwatchItem.representedObject = TimerActionPayload(itemID: item.id, mode: .stopwatch)
        stopwatchItem.image = Self.menuSymbolImage(named: "stopwatch")
        menu.addItem(stopwatchItem)

        if includeFooter { addConfigureFooter(to: menu, strings: strings) }
    }

    // MARK: - 5. Listening Ports

    private func populatePortsMenu(_ menu: NSMenu,
                                   item: MenuBarActivityItem,
                                   includeFooter: Bool,
                                   strings: MenuBarActivitiesStrings) {
        let config = item.ports ?? MenuBarPortsConfig()
        let summary = MenuBarActivitiesSupport.summarizePorts(entries: listeningPorts, config: config)

        if summary.entries.isEmpty {
            menu.addItem(disabledInfoItem(strings.portsNoneListening))
        } else {
            for entry in summary.entries.prefix(40) {
                let row = NSMenuItem(
                    title: ":\(entry.port)  \(entry.processName) (PID \(entry.pid))",
                    action: nil,
                    keyEquivalent: ""
                )
                row.image = Self.menuSymbolImage(named: "network")

                let sub = NSMenu()
                sub.autoenablesItems = false

                if let browserURL = URL(string: "http://localhost:\(entry.port)") {
                    let openBrowser = NSMenuItem(
                        title: strings.portsOpenInBrowser,
                        action: #selector(openURLAction(_:)),
                        keyEquivalent: ""
                    )
                    openBrowser.target = self
                    openBrowser.representedObject = browserURL
                    openBrowser.image = Self.menuSymbolImage(named: "safari")
                    sub.addItem(openBrowser)
                }

                let copyPort = NSMenuItem(
                    title: strings.portsCopyPort,
                    action: #selector(copyStringAction(_:)),
                    keyEquivalent: ""
                )
                copyPort.target = self
                copyPort.representedObject = "\(entry.port)"
                copyPort.image = Self.menuSymbolImage(named: "doc.on.doc")
                sub.addItem(copyPort)

                let copyAddr = NSMenuItem(
                    title: strings.portsCopyAddress,
                    action: #selector(copyStringAction(_:)),
                    keyEquivalent: ""
                )
                copyAddr.target = self
                copyAddr.representedObject = "\(entry.address):\(entry.port)"
                copyAddr.image = Self.menuSymbolImage(named: "link")
                sub.addItem(copyAddr)

                if entry.startedAt != nil {
                    sub.addItem(.separator())
                    let terminate = NSMenuItem(
                        title: strings.portsTerminateProcess,
                        action: #selector(terminatePortProcessAction(_:)),
                        keyEquivalent: ""
                    )
                    terminate.target = self
                    terminate.representedObject = entry
                    terminate.image = Self.menuSymbolImage(named: "xmark.octagon")
                    sub.addItem(terminate)
                }

                row.submenu = sub
                menu.addItem(row)
            }
        }

        menu.addItem(.separator())
        let refresh = NSMenuItem(
            title: strings.refreshNow,
            action: #selector(refreshPortsAction(_:)),
            keyEquivalent: ""
        )
        refresh.target = self
        refresh.image = Self.menuSymbolImage(named: "arrow.clockwise")
        menu.addItem(refresh)

        if includeFooter { addConfigureFooter(to: menu, strings: strings) }
    }

    // MARK: - 6. World Clock

    private func populateWorldClockMenu(_ menu: NSMenu,
                                        item: MenuBarActivityItem,
                                        includeFooter: Bool,
                                        strings: MenuBarActivitiesStrings) {
        let config = item.worldClock ?? MenuBarWorldClockConfig()
        let now = Date()
        let localTime = MenuBarActivitiesSupport.formattedClockTime(
            now,
            timeZone: .current,
            use24Hour: config.use24Hour,
            showSeconds: config.showSeconds
        )
        let localRow = NSMenuItem(
            title: "\(strings.worldClockLocalLabel) — \(localTime)",
            action: #selector(copyStringAction(_:)),
            keyEquivalent: ""
        )
        localRow.target = self
        localRow.representedObject = localTime
        localRow.image = Self.menuSymbolImage(named: "clock.fill")
        menu.addItem(localRow)

        menu.addItem(.separator())

        let reading = MenuBarActivitiesSupport.formatWorldClock(
            config: config,
            customLabel: item.label,
            now: now
        )
        for entry in reading.entries {
            let suffix = entry.dayOffsetText.map { " (\($0))" } ?? ""
            let row = NSMenuItem(
                title: "\(entry.label) — \(entry.timeText)\(suffix)",
                action: #selector(copyStringAction(_:)),
                keyEquivalent: ""
            )
            row.target = self
            row.representedObject = "\(entry.label): \(entry.timeText)\(suffix)"
            row.image = Self.menuSymbolImage(named: "globe")
            menu.addItem(row)
        }

        menu.addItem(.separator())
        menu.addItem(disabledInfoItem(strings.worldClockCopyHint))
        if includeFooter { addConfigureFooter(to: menu, strings: strings) }
    }

    // MARK: - 7. Peripheral Battery

    private func populatePeripheralBatteryMenu(_ menu: NSMenu,
                                               item: MenuBarActivityItem,
                                               includeFooter: Bool,
                                               strings: MenuBarActivitiesStrings) {
        let config = item.peripheralBattery ?? MenuBarPeripheralBatteryConfig()
        let summary = MenuBarActivitiesSupport.summarizePeripheralBattery(
            devices: peripheralDevices,
            config: config
        )

        if summary.devices.isEmpty {
            menu.addItem(disabledInfoItem(strings.peripheralNoneConnected))
        } else {
            for device in summary.devices {
                let row = NSMenuItem(
                    title: "\(device.name) — \(device.percent)%",
                    action: nil,
                    keyEquivalent: ""
                )
                row.isEnabled = false
                row.image = Self.menuSymbolImage(named: MenuBarActivitiesSupport.symbolName(for: device.kind))
                menu.addItem(row)
            }
        }

        menu.addItem(.separator())
        let refresh = NSMenuItem(
            title: strings.refreshNow,
            action: #selector(refreshPeripheralsAction(_:)),
            keyEquivalent: ""
        )
        refresh.target = self
        refresh.image = Self.menuSymbolImage(named: "arrow.clockwise")
        menu.addItem(refresh)

        if includeFooter { addConfigureFooter(to: menu, strings: strings) }
    }

    // MARK: - 8. Rotating Loop

    private func populateRotatingMenu(_ menu: NSMenu,
                                      item: MenuBarActivityItem,
                                      strings: MenuBarActivitiesStrings) {
        let now = Date()
        let slots = item.rotating?.enabledSlots ?? []
        let state = rotatingStates[item.id] ?? RotatingRuntimeState()

        if let resolved = activeRotatingSlot(for: item, now: now) {
            let slotName = slotDisplayName(resolved.slot, strings: strings)
            let header = String(format: strings.rotatingShowingFormat, resolved.index + 1, resolved.totalCount, slotName)
            menu.addItem(disabledHeaderItem(header, symbol: "arrow.triangle.2.circlepath"))

            if slots.count > 1 {
                let nextItem = NSMenuItem(
                    title: strings.rotatingNextItem,
                    action: #selector(advanceRotatingAction(_:)),
                    keyEquivalent: ""
                )
                nextItem.target = self
                nextItem.representedObject = item.id
                nextItem.image = Self.menuSymbolImage(named: "forward.fill")
                menu.addItem(nextItem)

                let pauseItem = NSMenuItem(
                    title: state.isPaused ? strings.rotatingResume : strings.rotatingPause,
                    action: #selector(togglePauseRotatingAction(_:)),
                    keyEquivalent: ""
                )
                pauseItem.target = self
                pauseItem.representedObject = item.id
                pauseItem.image = Self.menuSymbolImage(named: state.isPaused ? "play.fill" : "pause.fill")
                menu.addItem(pauseItem)

                let switchMenu = NSMenu(title: strings.rotatingSwitchTo)
                switchMenu.autoenablesItems = false
                for (index, slot) in slots.enumerated() {
                    let choice = NSMenuItem(
                        title: slotDisplayName(slot, strings: strings),
                        action: #selector(selectRotatingSlotAction(_:)),
                        keyEquivalent: ""
                    )
                    choice.target = self
                    choice.representedObject = RotatingSwitchPayload(rotatingItemID: item.id, targetIndex: index)
                    choice.image = Self.menuSymbolImage(named: slot.effectiveSymbolName)
                    choice.state = index == resolved.index ? .on : .off
                    switchMenu.addItem(choice)
                }
                let switchParent = NSMenuItem(title: strings.rotatingSwitchTo, action: nil, keyEquivalent: "")
                switchParent.image = Self.menuSymbolImage(named: "list.bullet")
                switchParent.submenu = switchMenu
                menu.addItem(switchParent)
            }

            menu.addItem(.separator())
            populateActivityMenu(menu, item: resolved.slot, includeFooter: false, strings: strings)
        } else {
            menu.addItem(disabledInfoItem(strings.rotatingEmptySlotsHint))
        }

        addConfigureFooter(to: menu, strings: strings)
    }

    private func slotDisplayName(_ slot: MenuBarActivityItem, strings: MenuBarActivitiesStrings) -> String {
        let custom = MenuBarActivitiesSupport.sanitizedLabel(slot.label)
        if !custom.isEmpty { return custom }
        switch slot.kind {
        case .finderFolder: return slot.folder?.folderName ?? strings.kindFinderFolder
        case .aiAgents: return strings.kindAIAgents
        case .calendarEvent: return strings.kindCalendar
        case .timer: return strings.kindTimer
        case .listeningPorts: return strings.kindListeningPorts
        case .worldClock:
            let tz = slot.worldClock?.timeZoneIdentifier ?? "UTC"
            return MenuBarActivitiesSupport.curatedWorldClockTimeZones.first(where: { $0.id == tz })?.name ?? tz
        case .peripheralBattery: return strings.kindPeripheralBattery
        case .rotating: return strings.kindRotating
        }
    }

    // MARK: - Shared Menu Helpers

    private static let calendarShortTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    private func disabledHeaderItem(_ title: String, symbol: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.image = Self.menuSymbolImage(named: symbol)
        item.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]
        )
        return item
    }

    private func disabledInfoItem(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func addConfigureFooter(to menu: NSMenu, strings: MenuBarActivitiesStrings) {
        menu.addItem(.separator())
        let configure = NSMenuItem(
            title: strings.configureMenuItem,
            action: #selector(openSettingsAction(_:)),
            keyEquivalent: ""
        )
        configure.target = self
        configure.image = Self.menuSymbolImage(named: "gearshape")
        menu.addItem(configure)
    }
}
