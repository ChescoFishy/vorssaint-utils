// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import EventKit
import SwiftUI

struct MenuBarActivityEditorSheet: View {
    @State var draft: MenuBarActivityItem
    let isNew: Bool
    let strings: MenuBarActivitiesStrings
    let save: (MenuBarActivityItem) -> Void
    let cancel: () -> Void

    @ObservedObject private var permissions = Permissions.shared
    @AppStorage(DefaultsKey.menuBarActivitiesLiquidGlass) private var liquidGlass = true
    @State private var customSymbolDraft = ""
    @State private var editingSlot: MenuBarActivityItem?
    @State private var isCreatingSlot = false

    private static let symbols = MenuBarActivitiesSupport.symbolGallery.filter {
        MenuBarActivitiesService.symbolExists($0)
    }

    private var showsIconPicker: Bool {
        draft.kind != .rotating && (draft.displayStyle == .icon || draft.displayStyle == .iconAndText)
    }

    private var showsLabelField: Bool {
        draft.displayStyle == .text || draft.displayStyle == .iconAndText
    }

    private var customSymbolTrimmed: String {
        MenuBarActivitiesSupport.sanitizedSymbolName(customSymbolDraft)
    }

    private var isCustomSymbolUnknown: Bool {
        !customSymbolTrimmed.isEmpty && !MenuBarActivitiesService.symbolExists(customSymbolTrimmed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(isNew ? strings.editorAddTitle : strings.editorEditTitle)
                        .font(.title3.bold())

                    // Live Menu Bar Preview
                    HStack(spacing: 12) {
                        Text(strings.previewLabel)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        MenuBarActivityBadgePreview(item: draft, strings: strings, compact: false)
                    }
                    .padding(10)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                    // Widget-specific configuration
                    widgetSpecificSection

                    Divider()

                    // Menu bar appearance style
                    VStack(alignment: .leading, spacing: 6) {
                        Text(strings.displayStyleLabel)
                            .font(.callout.weight(.medium))
                        Picker(strings.displayStyleLabel, selection: $draft.displayStyle) {
                            Text(strings.styleIcon).tag(MenuBarActivityDisplayStyle.icon)
                            Text(strings.styleText).tag(MenuBarActivityDisplayStyle.text)
                            Text(strings.styleIconAndText).tag(MenuBarActivityDisplayStyle.iconAndText)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }

                    if showsLabelField {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(strings.labelFieldTitle)
                                .font(.callout.weight(.medium))
                            TextField(
                                strings.labelFieldTitle,
                                text: Binding(
                                    get: { draft.label },
                                    set: { draft.label = String($0.prefix(MenuBarActivitiesSupport.maximumLabelLength)) }
                                ),
                                prompt: Text(labelPlaceholder)
                            )
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                        }
                    }

                    if showsIconPicker {
                        iconPickerSection
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }

            Divider()

            HStack {
                Spacer()
                Button(strings.cancelButton, role: .cancel) {
                    cancel()
                }
                .keyboardShortcut(.cancelAction)

                Button(strings.saveButton) {
                    save(MenuBarActivitiesSupport.sanitizedItem(draft))
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!draft.isValid)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 480, height: draft.kind == .rotating ? 600 : 560)
        .onAppear {
            if !Self.symbols.contains(draft.effectiveSymbolName) {
                customSymbolDraft = draft.effectiveSymbolName
            }
        }
        .sheet(item: $editingSlot) { slot in
            MenuBarActivityEditorSheet(
                draft: slot,
                isNew: isCreatingSlot,
                strings: strings
            ) { saved in
                upsertSlot(saved)
                editingSlot = nil
                isCreatingSlot = false
            } cancel: {
                editingSlot = nil
                isCreatingSlot = false
            }
        }
    }

    private var labelPlaceholder: String {
        switch draft.kind {
        case .finderFolder:
            return draft.folder?.folderName ?? strings.labelFieldPlaceholder
        case .worldClock:
            return MenuBarActivitiesSupport.shortTimeZoneLabel(for: draft.worldClock?.timeZoneIdentifier ?? "UTC")
        default:
            return strings.labelFieldPlaceholder
        }
    }

    // MARK: - Icon Picker

    private var iconPickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.iconLabel)
                .font(.callout.weight(.medium))

            FlowLayoutLite(spacing: 6) {
                ForEach(Self.symbols, id: \.self) { symbol in
                    let selected = draft.effectiveSymbolName == symbol
                    Button {
                        draft.symbolName = symbol
                        customSymbolDraft = ""
                    } label: {
                        Image(systemName: symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.06))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(
                                        selected ? Color.accentColor.opacity(0.75) : Color.secondary.opacity(0.13),
                                        lineWidth: selected ? 1.2 : 1
                                    )
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(symbol)
                    .accessibilityLabel(symbol)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            TextField(
                strings.customSymbolPlaceholder,
                text: $customSymbolDraft,
                prompt: Text(strings.customSymbolPlaceholder)
            )
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .autocorrectionDisabled()
            .onChange(of: customSymbolDraft) { _, newValue in
                let trimmed = MenuBarActivitiesSupport.sanitizedSymbolName(newValue)
                if !trimmed.isEmpty, MenuBarActivitiesService.symbolExists(trimmed) {
                    draft.symbolName = trimmed
                }
            }

            if isCustomSymbolUnknown {
                Text(strings.customSymbolUnknown)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Widget-Specific Configuration

    @ViewBuilder
    private var widgetSpecificSection: some View {
        switch draft.kind {
        case .finderFolder:
            folderConfigSection
        case .aiAgents:
            aiAgentsConfigSection
        case .calendarEvent:
            calendarConfigSection
        case .timer:
            timerConfigSection
        case .listeningPorts:
            portsConfigSection
        case .worldClock:
            worldClockConfigSection
        case .peripheralBattery:
            peripheralBatteryConfigSection
        case .rotating:
            rotatingConfigSection
        }
    }

    // 1. Finder Folder
    private var folderConfigSection: some View {
        let binding = Binding<MenuBarFolderConfig>(
            get: { draft.folder ?? MenuBarFolderConfig() },
            set: { draft.folder = $0 }
        )
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.folderPathLabel)
                    .font(.callout.weight(.medium))
                HStack(spacing: 8) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.secondary)
                    Text(MenuBarActivitiesSupport.abbreviatedPath(binding.wrappedValue.path))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(strings.chooseFolder) { chooseFolder() }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack {
                Text(strings.sortOrderTitle)
                Spacer()
                Picker(strings.sortOrderTitle, selection: binding.sortOrder) {
                    Text(strings.sortName).tag(MenuBarFolderSortOrder.name)
                    Text(strings.sortDateModified).tag(MenuBarFolderSortOrder.dateModified)
                    Text(strings.sortDateCreated).tag(MenuBarFolderSortOrder.dateCreated)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            Toggle(strings.foldersFirstTitle, isOn: binding.foldersFirst)
            Toggle(strings.showHiddenTitle, isOn: binding.showHidden)
        }
    }

    // 2. AI Agents
    private var aiAgentsConfigSection: some View {
        let binding = Binding<MenuBarAIAgentsConfig>(
            get: { draft.aiAgents ?? MenuBarAIAgentsConfig() },
            set: { draft.aiAgents = $0 }
        )
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(strings.providerLabel)
                Spacer()
                Picker(strings.providerLabel, selection: binding.providerFilter) {
                    Text(strings.providerAuto).tag(MenuBarAgentProviderFilter.auto)
                    ForEach(AgentProvider.allCases) { provider in
                        if let filter = MenuBarAgentProviderFilter(rawValue: provider.rawValue) {
                            Text(provider.displayName).tag(filter)
                        }
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            HStack {
                Text(strings.metricLabel)
                Spacer()
                Picker(strings.metricLabel, selection: binding.metric) {
                    Text(strings.metricLimitAndReset).tag(MenuBarAgentMetric.limitAndReset)
                    Text(strings.metricLimitPercent).tag(MenuBarAgentMetric.limitPercent)
                    Text(strings.metricResetCountdown).tag(MenuBarAgentMetric.resetCountdown)
                    Text(strings.metricTodayCost).tag(MenuBarAgentMetric.todayCost)
                    Text(strings.metricTodayTokens).tag(MenuBarAgentMetric.todayTokens)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            if [.limitAndReset, .limitPercent, .resetCountdown].contains(binding.wrappedValue.metric) {
                HStack {
                    Text(strings.windowFocusLabel)
                    Spacer()
                    Picker(strings.windowFocusLabel, selection: binding.limitFocus) {
                        Text(strings.focusMostUsed).tag(MenuBarAgentLimitFocus.mostUsed)
                        Text(strings.focusSession).tag(MenuBarAgentLimitFocus.session)
                        Text(strings.focusWeekly).tag(MenuBarAgentLimitFocus.weekly)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }
            }

            if [.limitAndReset, .limitPercent].contains(binding.wrappedValue.metric) {
                Toggle(strings.showRemainingTitle, isOn: binding.showRemaining)
            }
        }
    }

    // 3. Calendar Event
    private var calendarConfigSection: some View {
        let binding = Binding<MenuBarCalendarConfig>(
            get: { draft.calendar ?? MenuBarCalendarConfig() },
            set: { draft.calendar = $0 }
        )
        let hasCalendarAccess = permissions.calendarAccess == .fullAccess
            || EKEventStore.authorizationStatus(for: .event) == .fullAccess

        return VStack(alignment: .leading, spacing: 10) {
            if !hasCalendarAccess {
                HStack(spacing: 10) {
                    Image(systemName: "calendar.badge.exclamationmark")
                        .foregroundStyle(.orange)
                    Text(strings.calendarPermissionNeeded)
                        .font(.callout)
                    Spacer()
                    Button(strings.calendarGrantAccess) {
                        permissions.requestCalendar()
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack {
                Text(strings.calendarLeadHoursLabel)
                Spacer()
                Picker(strings.calendarLeadHoursLabel, selection: binding.leadHours) {
                    ForEach(MenuBarActivitiesSupport.allowedCalendarLeadHours, id: \.self) { hours in
                        Text("\(hours)h").tag(hours)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            Stepper(
                "\(strings.calendarMaxTitleLabel): \(binding.wrappedValue.maxTitleLength)",
                value: binding.maxTitleLength,
                in: 8...40,
                step: 2
            )

            Toggle(strings.calendarIncludeAllDayTitle, isOn: binding.includeAllDay)
        }
    }

    // 4. Timer / Pomodoro
    private var timerConfigSection: some View {
        let binding = Binding<MenuBarTimerConfig>(
            get: { draft.timer ?? MenuBarTimerConfig() },
            set: { draft.timer = $0 }
        )
        return VStack(alignment: .leading, spacing: 10) {
            Stepper(
                "\(strings.timerPomodoroMinutesLabel): \(binding.wrappedValue.pomodoroMinutes)",
                value: binding.pomodoroMinutes,
                in: 5...120,
                step: 5
            )
            Stepper(
                "\(strings.timerBreakMinutesLabel): \(binding.wrappedValue.breakMinutes)",
                value: binding.breakMinutes,
                in: 1...60,
                step: 1
            )
            Toggle(strings.timerPlaySoundTitle, isOn: binding.playSound)
        }
    }

    // 5. Listening Ports
    private var portsConfigSection: some View {
        let binding = Binding<MenuBarPortsConfig>(
            get: { draft.ports ?? MenuBarPortsConfig() },
            set: { draft.ports = $0 }
        )
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(strings.refreshIntervalLabel)
                Spacer()
                Picker(strings.refreshIntervalLabel, selection: binding.refreshIntervalSeconds) {
                    ForEach(MenuBarActivitiesSupport.allowedPortsRefreshIntervals, id: \.self) { sec in
                        Text("\(sec)s").tag(sec)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(strings.portsFilterLabel)
                    .font(.callout.weight(.medium))
                TextField(
                    strings.portsFilterLabel,
                    text: binding.portFilter,
                    prompt: Text(strings.portsFilterPlaceholder)
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    // 6. World Clock
    private var worldClockConfigSection: some View {
        let binding = Binding<MenuBarWorldClockConfig>(
            get: { draft.worldClock ?? MenuBarWorldClockConfig() },
            set: { draft.worldClock = $0 }
        )
        let curatedIDs = Set(MenuBarActivitiesSupport.curatedWorldClockTimeZones.map(\.id))
        let currentID = binding.wrappedValue.timeZoneIdentifier
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(strings.worldClockTimeZoneLabel)
                Spacer()
                Picker(strings.worldClockTimeZoneLabel, selection: binding.timeZoneIdentifier) {
                    ForEach(MenuBarActivitiesSupport.curatedWorldClockTimeZones, id: \.id) { zone in
                        Text(zone.name).tag(zone.id)
                    }
                    if !curatedIDs.contains(currentID) {
                        Divider()
                        Text(currentID).tag(currentID)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            Toggle(strings.worldClock24HourTitle, isOn: binding.use24Hour)
            Toggle(strings.worldClockShowSecondsTitle, isOn: binding.showSeconds)
            Toggle(strings.worldClockShowZoneCodeTitle, isOn: binding.showZoneCode)
        }
    }

    // 7. Peripheral Battery
    private var peripheralBatteryConfigSection: some View {
        let binding = Binding<MenuBarPeripheralBatteryConfig>(
            get: { draft.peripheralBattery ?? MenuBarPeripheralBatteryConfig() },
            set: { draft.peripheralBattery = $0 }
        )
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(strings.refreshIntervalLabel)
                Spacer()
                Picker(strings.refreshIntervalLabel, selection: binding.refreshIntervalSeconds) {
                    ForEach(MenuBarActivitiesSupport.allowedPeripheralRefreshIntervals, id: \.self) { sec in
                        Text(sec >= 60 ? "\(sec / 60)m" : "\(sec)s").tag(sec)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(strings.peripheralFilterLabel)
                    .font(.callout.weight(.medium))
                TextField(
                    strings.peripheralFilterLabel,
                    text: binding.deviceNameFilter,
                    prompt: Text(strings.peripheralFilterPlaceholder)
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
            }
        }
    }

    // 8. Rotating Loop
    private var rotatingConfigSection: some View {
        let binding = Binding<MenuBarRotatingConfig>(
            get: { draft.rotating ?? MenuBarRotatingConfig() },
            set: { draft.rotating = $0 }
        )
        let slots = binding.wrappedValue.slots
        let canAddSlot = slots.count < MenuBarActivitiesSupport.maximumRotatingSlots

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(strings.rotatingIntervalLabel)
                Spacer()
                Picker(strings.rotatingIntervalLabel, selection: binding.rotationIntervalSeconds) {
                    ForEach(MenuBarActivitiesSupport.allowedRotationIntervals, id: \.self) { sec in
                        Text("\(sec)s").tag(sec)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            HStack {
                Text(strings.rotatingAnimationLabel)
                Spacer()
                Picker(strings.rotatingAnimationLabel, selection: binding.transitionAnimation) {
                    Text(strings.rotatingAnimSlideUp).tag(MenuBarRotationAnimation.slideUp)
                    Text(strings.rotatingAnimCrossfade).tag(MenuBarRotationAnimation.crossfade)
                    Text(strings.rotatingAnimSlideLeft).tag(MenuBarRotationAnimation.slideLeft)
                    Text(strings.rotatingAnimNone).tag(MenuBarRotationAnimation.none)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }

            Toggle(strings.rotatingSkipIdleTitle, isOn: binding.skipIdleSlots)

            Divider()

            // Quick-add selector for putting any activity into the loop
            VStack(alignment: .leading, spacing: 7) {
                Text(strings.rotatingQuickAddTitle)
                    .font(.callout.weight(.medium))
                FlowLayoutLite(spacing: 6) {
                    ForEach(MenuBarActivityKind.rotatableCases) { kind in
                        let alreadyInLoop = slots.contains { $0.kind == kind && $0.isEnabled }
                        Button {
                            addSlot(ofKind: kind)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: kind.defaultSymbolName)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(kind == .finderFolder ? strings.rotatingAddFolderSlot : slotKindTitle(kind))
                                    .font(.caption.weight(.medium))
                                Image(systemName: alreadyInLoop ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(alreadyInLoop ? Color.accentColor : Color.secondary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .menuBarActivityGlassSurface(
                                enabled: liquidGlass,
                                cornerRadius: 7,
                                interactive: true,
                                selected: alreadyInLoop
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!canAddSlot)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Ordered loop items
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(strings.rotatingLoopItemsTitle)
                        .font(.callout.weight(.medium))
                    Spacer()
                    Text("\(binding.wrappedValue.enabledSlots.count)/\(MenuBarActivitiesSupport.maximumRotatingSlots)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if slots.isEmpty {
                    Text(strings.rotatingEmptySlotsHint)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                            HStack(spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.system(size: 10, weight: .semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 16)
                                    .background(Circle().fill(Color.secondary.opacity(0.14)))

                                Image(systemName: slot.effectiveSymbolName)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(width: 18)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(slotTitle(slot))
                                        .font(.callout)
                                        .lineLimit(1)
                                    if let detail = slotDetail(slot) {
                                        Text(detail)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }

                                Spacer(minLength: 4)

                                Button { moveSlot(at: index, offset: -1) } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .disabled(index == 0)

                                Button { moveSlot(at: index, offset: 1) } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.system(size: 10, weight: .semibold))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .disabled(index == slots.count - 1)

                                Button {
                                    isCreatingSlot = false
                                    editingSlot = slot
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)

                                Button { removeSlot(id: slot.id) } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)

                                Toggle(isOn: Binding(
                                    get: { slot.isEnabled },
                                    set: { setSlotEnabled(id: slot.id, isEnabled: $0) }
                                )) { EmptyView() }
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.mini)
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 8)
                            if index < slots.count - 1 {
                                Divider().padding(.leading, 32)
                            }
                        }
                    }
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if binding.wrappedValue.enabledSlots.isEmpty && !slots.isEmpty {
                    Text(strings.rotatingEmptySlotsHint)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func addSlot(ofKind kind: MenuBarActivityKind) {
        var config = draft.rotating ?? MenuBarRotatingConfig()
        guard config.slots.count < MenuBarActivitiesSupport.maximumRotatingSlots else { return }
        if kind == .finderFolder {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = false
            NSApp.activate(ignoringOtherApps: true)
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let path = MenuBarActivitiesSupport.standardizedPath(url.path)
            let symbol = MenuBarActivitiesSupport.defaultSymbol(forPath: path)
            config.slots.append(MenuBarActivityItem(
                kind: .finderFolder,
                displayStyle: .iconAndText,
                symbolName: symbol,
                folder: MenuBarFolderConfig(path: path)
            ))
            draft.rotating = config
        } else {
            config.slots.append(MenuBarActivityItem(kind: kind))
            draft.rotating = config
        }
    }

    private func upsertSlot(_ saved: MenuBarActivityItem) {
        var config = draft.rotating ?? MenuBarRotatingConfig()
        let clean = MenuBarActivitiesSupport.sanitizedItem(saved)
        guard clean.kind != .rotating, clean.isValid else { return }
        if let index = config.slots.firstIndex(where: { $0.id == clean.id }) {
            config.slots[index] = clean
        } else if config.slots.count < MenuBarActivitiesSupport.maximumRotatingSlots {
            config.slots.append(clean)
        }
        draft.rotating = config
    }

    private func removeSlot(id: UUID) {
        var config = draft.rotating ?? MenuBarRotatingConfig()
        config.slots.removeAll { $0.id == id }
        draft.rotating = config
    }

    private func setSlotEnabled(id: UUID, isEnabled: Bool) {
        var config = draft.rotating ?? MenuBarRotatingConfig()
        guard let index = config.slots.firstIndex(where: { $0.id == id }) else { return }
        config.slots[index].isEnabled = isEnabled
        draft.rotating = config
    }

    private func moveSlot(at index: Int, offset: Int) {
        var config = draft.rotating ?? MenuBarRotatingConfig()
        let target = index + offset
        guard config.slots.indices.contains(index), config.slots.indices.contains(target) else { return }
        let moved = config.slots.remove(at: index)
        config.slots.insert(moved, at: target)
        draft.rotating = config
    }

    private func slotKindTitle(_ kind: MenuBarActivityKind) -> String {
        switch kind {
        case .finderFolder: return strings.kindFinderFolder
        case .aiAgents: return strings.kindAIAgents
        case .calendarEvent: return strings.kindCalendar
        case .timer: return strings.kindTimer
        case .listeningPorts: return strings.kindListeningPorts
        case .worldClock: return strings.kindWorldClock
        case .peripheralBattery: return strings.kindPeripheralBattery
        case .rotating: return strings.kindRotating
        }
    }

    private func slotTitle(_ slot: MenuBarActivityItem) -> String {
        let custom = MenuBarActivitiesSupport.sanitizedLabel(slot.label)
        if !custom.isEmpty { return custom }
        switch slot.kind {
        case .finderFolder:
            return slot.folder?.folderName ?? strings.kindFinderFolder
        case .worldClock:
            let tz = slot.worldClock?.timeZoneIdentifier ?? "UTC"
            return MenuBarActivitiesSupport.curatedWorldClockTimeZones.first(where: { $0.id == tz })?.name ?? tz
        default:
            return slotKindTitle(slot.kind)
        }
    }

    private func slotDetail(_ slot: MenuBarActivityItem) -> String? {
        switch slot.kind {
        case .finderFolder:
            return MenuBarActivitiesSupport.abbreviatedPath(slot.folder?.path ?? "")
        case .aiAgents:
            let cfg = slot.aiAgents ?? MenuBarAIAgentsConfig()
            return cfg.providerFilter.agentProvider?.displayName ?? strings.providerAuto
        case .worldClock:
            return slot.worldClock?.timeZoneIdentifier
        case .listeningPorts:
            let filter = slot.ports?.portFilter ?? ""
            return filter.isEmpty ? nil : filter
        case .peripheralBattery:
            let filter = slot.peripheralBattery?.deviceNameFilter ?? ""
            return filter.isEmpty ? nil : filter
        default:
            return nil
        }
    }

    // MARK: - Helpers

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        if let path = draft.folder?.path, !path.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
        }
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let newPath = MenuBarActivitiesSupport.standardizedPath(url.path)
        let oldPath = draft.folder?.path ?? ""
        let oldDefault = MenuBarActivitiesSupport.defaultSymbol(forPath: oldPath)
        var folder = draft.folder ?? MenuBarFolderConfig()
        folder.path = newPath
        draft.folder = folder
        if draft.symbolName.isEmpty || draft.symbolName == oldDefault {
            draft.symbolName = MenuBarActivitiesSupport.defaultSymbol(forPath: newPath)
        }
    }
}
