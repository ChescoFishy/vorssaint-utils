// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MenuBarActivitiesSettingsView: View {
    private static let reorderType = UTType(exportedAs: "com.vorssaint.utils.menubar-activities.reorder")

    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = MenuBarActivitiesService.shared

    @AppStorage(DefaultsKey.menuBarActivitiesEnabled) private var enabled = false
    @AppStorage(DefaultsKey.menuBarActivitiesLiquidGlass) private var liquidGlass = true

    @State private var editingItem: MenuBarActivityItem?
    @State private var isCreatingNew = false
    @State private var draggingID: UUID?
    @State private var missingFolderIDs: Set<UUID> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var s: MenuBarActivitiesStrings { FeatureStrings.menuBarActivities(l10n.language) }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { enabled },
            set: { newValue in
                enabled = newValue
                service.syncWithPreferences()
            }
        )
    }

    private var canAddMore: Bool {
        service.items.count < MenuBarActivitiesSupport.maximumItems
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(s.pageTitle)
                        .font(.title2.bold())
                    Text(s.pageCaption)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 2)

                SettingsCard {
                    SettingsRow(
                        symbol: AppFeature.menuBarActivities.symbolName,
                        title: s.enableTitle,
                        caption: s.enableCaption
                    ) {
                        Toggle(s.enableTitle, isOn: enabledBinding)
                            .labelsHidden()
                    }
#if compiler(>=6.2)
                    if #available(macOS 26.0, *) {
                        Divider()
                        SettingsRow(
                            symbol: "sparkles",
                            title: s.liquidGlassTitle,
                            caption: s.liquidGlassCaption
                        ) {
                            Toggle(s.liquidGlassTitle, isOn: $liquidGlass)
                                .labelsHidden()
                        }
                    }
#endif
                }

                activitiesListCard
                widgetCatalogCard
            }
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
            .padding(22)
        }
        .toggleStyle(.switch)
        .onAppear {
            service.syncWithPreferences()
            refreshMissingFolders()
        }
        .onChange(of: service.items) { _, _ in refreshMissingFolders() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshMissingFolders()
        }
        .onDisappear { draggingID = nil }
        .sheet(item: $editingItem) { item in
            MenuBarActivityEditorSheet(
                draft: item,
                isNew: isCreatingNew,
                strings: s
            ) { saved in
                service.upsert(saved)
                editingItem = nil
                isCreatingNew = false
            } cancel: {
                editingItem = nil
                isCreatingNew = false
            }
        }
    }

    // MARK: - Active items list

    private var activitiesListCard: some View {
        SettingsCard {
            HStack(alignment: .center, spacing: 12) {
                Text(s.activitiesSectionTitle)
                    .font(.headline)
                Spacer(minLength: 8)
                Menu {
                    ForEach(MenuBarActivityKind.allCases) { kind in
                        Button {
                            beginAdding(kind)
                        } label: {
                            Label(kindTitle(kind), systemImage: kind.defaultSymbolName)
                        }
                    }
                } label: {
                    Label(s.addActivity, systemImage: "plus")
                }
                .menuStyle(.borderedButton)
                .fixedSize()
                .disabled(!canAddMore)
            }

            if service.items.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.emptyTitle)
                        .font(.callout.weight(.medium))
                    Text(s.emptyCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(service.items) { item in
                        activityRow(item)
                            .onDrop(
                                of: [Self.reorderType],
                                delegate: MenuBarActivityOrderDropDelegate(
                                    target: item.id,
                                    dragging: $draggingID,
                                    move: moveActivity
                                )
                            )
                        if item.id != service.items.last?.id {
                            Divider().padding(.leading, 24)
                        }
                    }
                }
            }

            if !canAddMore {
                Text(s.maximumReachedCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func activityRow(_ item: MenuBarActivityItem) -> some View {
        let folderMissing = missingFolderIDs.contains(item.id)

        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 14)
                .contentShape(Rectangle())
                .onDrag {
                    draggingID = item.id
                    let provider = NSItemProvider()
                    provider.registerDataRepresentation(
                        forTypeIdentifier: Self.reorderType.identifier,
                        visibility: .ownProcess
                    ) { completion in
                        completion(Data(item.id.uuidString.utf8), nil)
                        return nil
                    }
                    return provider
                }

            MenuBarActivityBadgePreview(item: item, strings: s, compact: true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(rowTitle(for: item))
                        .lineLimit(1)
                    if folderMissing {
                        Text(s.missingBadge)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.orange.opacity(0.14)))
                    }
                }
                Text(rowSubtitle(for: item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if item.kind == .finderFolder, let url = item.folder?.url {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(folderMissing)
                .help(s.openInFinder)
                .accessibilityLabel(s.openInFinder)
                .frame(width: 20)
            }

            Button {
                isCreatingNew = false
                editingItem = item
            } label: {
                Image(systemName: "pencil")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(l10n.s.menuEdit)
            .accessibilityLabel(l10n.s.menuEdit)
            .frame(width: 20)

            Button {
                service.remove(id: item.id)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(l10n.s.actionRemove)
            .accessibilityLabel(l10n.s.actionRemove)
            .frame(width: 20)

            Toggle(isOn: Binding(
                get: { item.isEnabled },
                set: { service.setEnabled(id: item.id, isEnabled: $0) }
            )) {
                Text(rowTitle(for: item))
            }
            .labelsHidden()
            .controlSize(.small)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    // MARK: - Quick-add widget gallery

    private var widgetCatalogCard: some View {
        SettingsCard(title: s.addActivity) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(MenuBarActivityKind.allCases) { kind in
                    Button {
                        beginAdding(kind)
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: kind.defaultSymbolName)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 28, height: 28)
                                .background(Color.accentColor.opacity(0.12),
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kindTitle(kind))
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(kindCaption(kind))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "plus.circle")
                                .font(.system(size: 13))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .menuBarActivityGlassSurface(enabled: liquidGlass, cornerRadius: 10, interactive: true)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canAddMore)
                }
            }
        }
    }

    // MARK: - Actions & Labels

    private func beginAdding(_ kind: MenuBarActivityKind) {
        guard canAddMore else { return }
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
            isCreatingNew = true
            editingItem = MenuBarActivityItem(
                kind: .finderFolder,
                displayStyle: .icon,
                symbolName: symbol,
                label: "",
                folder: MenuBarFolderConfig(path: path)
            )
        } else {
            isCreatingNew = true
            editingItem = MenuBarActivityItem(kind: kind)
        }
    }

    private func moveActivity(_ source: UUID, _ target: UUID) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.12)) {
            service.move(source: source, to: target)
        }
    }

    private func refreshMissingFolders() {
        let fm = FileManager.default
        missingFolderIDs = Set(service.items.compactMap { item in
            guard item.kind == .finderFolder, let path = item.folder?.path else { return nil }
            return fm.fileExists(atPath: path) ? nil : item.id
        })
    }

    private func kindTitle(_ kind: MenuBarActivityKind) -> String {
        switch kind {
        case .finderFolder: return s.kindFinderFolder
        case .aiAgents: return s.kindAIAgents
        case .calendarEvent: return s.kindCalendar
        case .timer: return s.kindTimer
        case .listeningPorts: return s.kindListeningPorts
        case .worldClock: return s.kindWorldClock
        case .peripheralBattery: return s.kindPeripheralBattery
        case .rotating: return s.kindRotating
        }
    }

    private func kindCaption(_ kind: MenuBarActivityKind) -> String {
        switch kind {
        case .finderFolder: return s.kindFinderFolderCaption
        case .aiAgents: return s.kindAIAgentsCaption
        case .calendarEvent: return s.kindCalendarCaption
        case .timer: return s.kindTimerCaption
        case .listeningPorts: return s.kindListeningPortsCaption
        case .worldClock: return s.kindWorldClockCaption
        case .peripheralBattery: return s.kindPeripheralBatteryCaption
        case .rotating: return s.kindRotatingCaption
        }
    }

    private func rowTitle(for item: MenuBarActivityItem) -> String {
        let custom = MenuBarActivitiesSupport.sanitizedLabel(item.label)
        if !custom.isEmpty { return custom }
        switch item.kind {
        case .finderFolder:
            return item.folder?.folderName ?? s.kindFinderFolder
        case .worldClock:
            let tz = item.worldClock?.timeZoneIdentifier ?? "UTC"
            return MenuBarActivitiesSupport.curatedWorldClockTimeZones.first(where: { $0.id == tz })?.name ?? tz
        default:
            return kindTitle(item.kind)
        }
    }

    private func rowSubtitle(for item: MenuBarActivityItem) -> String {
        switch item.kind {
        case .finderFolder:
            let path = MenuBarActivitiesSupport.abbreviatedPath(item.folder?.path ?? "")
            return "\(s.kindFinderFolder) · \(path)"
        case .aiAgents:
            let config = item.aiAgents ?? MenuBarAIAgentsConfig()
            let provider = config.providerFilter.agentProvider?.displayName ?? s.providerAuto
            return "\(s.kindAIAgents) · \(provider)"
        case .calendarEvent:
            let hours = item.calendar?.leadHours ?? 12
            return "\(s.kindCalendar) · \(hours)h"
        case .timer:
            let cfg = item.timer ?? MenuBarTimerConfig()
            return "\(s.kindTimer) · \(cfg.pomodoroMinutes)/\(cfg.breakMinutes) min"
        case .listeningPorts:
            let cfg = item.ports ?? MenuBarPortsConfig()
            if cfg.portFilter.isEmpty {
                return "\(s.kindListeningPorts) · \(cfg.refreshIntervalSeconds)s"
            }
            return "\(s.kindListeningPorts) · \(cfg.portFilter)"
        case .worldClock:
            let tz = item.worldClock?.timeZoneIdentifier ?? "UTC"
            return "\(s.kindWorldClock) · \(tz)"
        case .peripheralBattery:
            let cfg = item.peripheralBattery ?? MenuBarPeripheralBatteryConfig()
            if cfg.deviceNameFilter.isEmpty {
                return "\(s.kindPeripheralBattery) · \(cfg.refreshIntervalSeconds)s"
            }
            return "\(s.kindPeripheralBattery) · \(cfg.deviceNameFilter)"
        case .rotating:
            let cfg = item.rotating ?? MenuBarRotatingConfig()
            let count = cfg.enabledSlots.count
            let summary = String(format: s.rotatingSummaryFormat, count, cfg.rotationIntervalSeconds)
            let slotNames = cfg.enabledSlots.prefix(3).map { slot in
                let custom = MenuBarActivitiesSupport.sanitizedLabel(slot.label)
                if !custom.isEmpty { return custom }
                if slot.kind == .finderFolder { return slot.folder?.folderName ?? s.kindFinderFolder }
                return kindTitle(slot.kind)
            }.joined(separator: ", ")
            return slotNames.isEmpty ? summary : "\(summary) · \(slotNames)"
        }
    }
}

// MARK: - Live Menu Bar Badge Preview

struct MenuBarActivityBadgePreview: View {
    let item: MenuBarActivityItem
    let strings: MenuBarActivitiesStrings
    var compact = false
    @AppStorage(DefaultsKey.menuBarActivitiesLiquidGlass) private var liquidGlass = true
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var drawableSymbol: String {
        if item.kind == .rotating, let first = item.rotating?.enabledSlots.first {
            let candidate = first.effectiveSymbolName
            if MenuBarActivitiesService.symbolExists(candidate) {
                return candidate
            }
            return first.kind.defaultSymbolName
        }
        let candidate = item.effectiveSymbolName
        if MenuBarActivitiesService.symbolExists(candidate) {
            return candidate
        }
        return item.kind.defaultSymbolName
    }

    private var sampleText: String {
        sampleText(for: item)
    }

    private func sampleText(for target: MenuBarActivityItem) -> String {
        let custom = MenuBarActivitiesSupport.sanitizedLabel(target.label)
        switch target.kind {
        case .finderFolder:
            return target.effectiveLabel
        case .aiAgents:
            let metric = (target.aiAgents ?? MenuBarAIAgentsConfig()).metric
            let value: String
            switch metric {
            case .limitAndReset: value = "64% · 1h 42m"
            case .limitPercent: value = "64%"
            case .resetCountdown: value = "1h 42m"
            case .todayCost: value = "$4.20"
            case .todayTokens: value = "1.4M"
            }
            return custom.isEmpty ? value : "\(custom) \(value)"
        case .calendarEvent:
            let sample = "Standup · 14m"
            return custom.isEmpty ? sample : "\(custom) · \(sample)"
        case .timer:
            let sample = "24:59"
            return custom.isEmpty ? sample : "\(custom) \(sample)"
        case .listeningPorts:
            let value = target.displayStyle == .text && custom.isEmpty ? String(format: strings.portsCountFormat, 3) : "3"
            return custom.isEmpty ? value : "\(custom) \(value)"
        case .worldClock:
            let cfg = target.worldClock ?? MenuBarWorldClockConfig()
            return MenuBarActivitiesSupport.formatWorldClockMenuBarText(config: cfg, customLabel: target.label, now: Date())
        case .peripheralBattery:
            return custom.isEmpty ? "82%" : "\(custom) 82%"
        case .rotating:
            guard let first = target.rotating?.enabledSlots.first else {
                return custom.isEmpty ? strings.kindRotating : custom
            }
            let inner = sampleText(for: first)
            return custom.isEmpty ? inner : "\(custom) · \(inner)"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            if item.kind == .rotating {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }
            if item.displayStyle == .icon || item.displayStyle == .iconAndText {
                Image(systemName: drawableSymbol)
                    .font(.system(size: compact ? 12 : 13, weight: .regular))
            }
            if item.displayStyle == .text || item.displayStyle == .iconAndText {
                Text(sampleText)
                    .font(.system(size: compact ? 11.5 : 13, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, compact ? 9 : 11)
        .frame(minWidth: compact ? 28 : 32, minHeight: compact ? 22 : 24)
        .background {
#if compiler(>=6.2)
            if #available(macOS 26.0, *),
               MenuBarActivitiesSupport.usesLiquidGlass(enabled: liquidGlass, reduceTransparency: reduceTransparency) {
                Capsule()
                    .fill(Color.black.opacity(0.45))
                    .glassEffect(.regular, in: Capsule())
            } else {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.black.opacity(0.82))
            }
#else
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.black.opacity(0.82))
#endif
        }
    }
}

// MARK: - Drag Reordering

private struct MenuBarActivityOrderDropDelegate: DropDelegate {
    let target: UUID
    @Binding var dragging: UUID?
    let move: (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let source = dragging, source != target else { return }
        move(source, target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}
