// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

struct MenuBarManagerSettingsView: View {
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = MenuBarManagerService.shared
    @ObservedObject private var permissions = Permissions.shared

    @AppStorage(DefaultsKey.menuBarManagerEnabled) private var enabled = false
    @AppStorage(DefaultsKey.menuBarAlwaysHiddenEnabled) private var alwaysHiddenEnabled = false
    @AppStorage(DefaultsKey.menuBarToggleIconStyle) private var toggleIconStyleRaw = MenuBarToggleIconStyle.chevron.rawValue
    @AppStorage(DefaultsKey.menuBarSecondaryBarMode) private var secondaryBarModeRaw = MenuBarSecondaryBarMode.automatic.rawValue
    @AppStorage(DefaultsKey.menuBarShowOnHover) private var showOnHover = false
    @AppStorage(DefaultsKey.menuBarHoverDelay) private var hoverDelay = MenuBarManagerSupport.defaultHoverDelay
    @AppStorage(DefaultsKey.menuBarShowOnScroll) private var showOnScroll = false
    @AppStorage(DefaultsKey.menuBarRehideStrategy) private var rehideStrategyRaw = MenuBarRehideStrategy.smart.rawValue
    @AppStorage(DefaultsKey.menuBarRehideDelay) private var rehideDelay = MenuBarManagerSupport.defaultRehideDelay

    @AppStorage(DefaultsKey.menuBarToggleHiddenShortcutEnabled) private var toggleHiddenShortcutEnabled = false
    @AppStorage(DefaultsKey.menuBarToggleAlwaysHiddenShortcutEnabled) private var toggleAlwaysHiddenShortcutEnabled = false
    @AppStorage(DefaultsKey.menuBarSearchShortcutEnabled) private var searchShortcutEnabled = false
    @AppStorage(DefaultsKey.menuBarLayoutEditorShortcutEnabled) private var layoutEditorShortcutEnabled = false

    @State private var spacingDraft: Double = 8
    @State private var isEditingSpacing = false

    private var s: MenuBarManagerStrings { FeatureStrings.menuBarManager(l10n.language) }
    private var rehideStrategy: MenuBarRehideStrategy { MenuBarRehideStrategy(rawValue: rehideStrategyRaw) ?? .smart }

    private func rawBinding<E: RawRepresentable>(_ storage: Binding<String>, fallback: E) -> Binding<E> where E.RawValue == String {
        Binding(get: { E(rawValue: storage.wrappedValue) ?? fallback },
                set: { storage.wrappedValue = $0.rawValue; service.syncWithPreferences() })
    }

    private func clampedBinding(_ storage: Binding<Double>, clamp: @escaping (Double) -> Double) -> Binding<Double> {
        Binding(get: { clamp(storage.wrappedValue) },
                set: { storage.wrappedValue = clamp($0); service.syncWithPreferences() })
    }

    private var spacingSliderBinding: Binding<Double> {
        Binding(get: { spacingDraft }, set: { val in
            let clamped = Double(MenuBarManagerSupport.clampItemSpacing(Int(val.rounded())))
            spacingDraft = clamped
            if !isEditingSpacing { service.setItemSpacing(Int(clamped)) }
        })
    }

    private var displayedSpacingText: String {
        if isEditingSpacing { return String(format: s.spacingValueFormat, Int(spacingDraft.rounded())) }
        return service.currentItemSpacing.map { String(format: s.spacingValueFormat, $0) } ?? s.defaultSpacingLabel
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(s.pageTitle).font(.title2.bold())
                    Text(s.pageCaption).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(.bottom, 2)

                warningBanners
                masterCard
                toolsCard
                sectionsCard
                behaviorCard
                spacingCard
                shortcutsCard
                permissionsCard
            }
            .frame(maxWidth: 760).frame(maxWidth: .infinity).padding(22)
        }
        .toggleStyle(.switch)
        .onAppear { service.refreshEnvironmentStatus(); syncSpacingDraft() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            service.refreshEnvironmentStatus()
            if !isEditingSpacing { syncSpacingDraft() }
        }
        .onChange(of: service.currentItemSpacing) { _, _ in if !isEditingSpacing { syncSpacingDraft() } }
    }

    @ViewBuilder
    private var warningBanners: some View {
        if service.allowanceState == .disallowed {
            warningBanner(symbol: "exclamationmark.octagon.fill", tint: .red, message: s.allowanceWarning)
        }
        if let conflict = service.conflictingManagerName {
            warningBanner(symbol: "exclamationmark.triangle.fill", tint: .orange,
                          message: String(format: s.conflictWarningFormat, conflict))
        }
        if service.isActive && !service.layout.controlOrderValid {
            warningBanner(symbol: "exclamationmark.triangle.fill", tint: .orange,
                          message: s.controlOrderWarning, actionTitle: s.resetControlPositionsButton) {
                service.resetControlPositions()
            }
        }
    }

    private func warningBanner(symbol: String, tint: Color, message: String,
                               actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(message).font(.caption).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let actionTitle, let action { Button(actionTitle, action: action).controlSize(.small) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.28), lineWidth: 0.75))
    }

    private var masterCard: some View {
        SettingsCard {
            SettingsRow(symbol: AppFeature.menuBarManager.symbolName, title: s.enableTitle, caption: s.enableCaption) {
                Toggle(s.enableTitle, isOn: $enabled).labelsHidden()
                    .onChange(of: enabled) { _, _ in service.syncWithPreferences() }
            }
        }
    }

    private var toolsCard: some View {
        SettingsCard(title: s.toolsCardTitle) {
            HStack(spacing: 10) {
                Button { service.openLayoutOrganizer() } label: {
                    Label(s.openLayoutEditorButton, systemImage: "slider.horizontal.3")
                }.buttonStyle(.borderedProminent)
                Button { service.openSearchPanel() } label: {
                    Label(s.openSearchButton, systemImage: "magnifyingglass")
                }.buttonStyle(.bordered)
            }
            SettingsRow(symbol: "arrow.counterclockwise", title: s.resetControlPositionsButton, caption: s.resetControlPositionsCaption) {
                Button(l10n.s.shortcutReset) { service.resetControlPositions() }.controlSize(.small)
            }
        }
    }

    private var sectionsCard: some View {
        SettingsCard(title: s.sectionsCardTitle) {
            SettingsRow(symbol: "eye.slash", title: s.alwaysHiddenTitle, caption: s.alwaysHiddenCaption) {
                Toggle(s.alwaysHiddenTitle, isOn: $alwaysHiddenEnabled).labelsHidden()
                    .onChange(of: alwaysHiddenEnabled) { _, _ in service.syncWithPreferences() }
            }
            SettingsMenuRow(symbol: "sparkles", title: s.toggleIconStyleTitle,
                            selection: rawBinding($toggleIconStyleRaw, fallback: MenuBarToggleIconStyle.chevron)) {
                let styles: [(MenuBarToggleIconStyle, String)] = [
                    (.chevron, s.toggleIconChevron), (.dots, s.toggleIconDots), (.dot, s.toggleIconDot),
                    (.lines, s.toggleIconLines), (.snowflake, s.toggleIconSnowflake), (.eye, s.toggleIconEye),
                ]
                ForEach(styles, id: \.0) { style, label in
                    Label(label, systemImage: style.symbolName(expanded: false)).tag(style)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                SettingsChoiceRow(symbol: "menubar.dock.rectangle", title: s.secondaryBarTitle,
                                  selection: rawBinding($secondaryBarModeRaw, fallback: MenuBarSecondaryBarMode.automatic)) {
                    Text(s.secondaryBarAuto).tag(MenuBarSecondaryBarMode.automatic)
                    Text(s.secondaryBarAlways).tag(MenuBarSecondaryBarMode.always)
                    Text(s.secondaryBarNever).tag(MenuBarSecondaryBarMode.never)
                }
                Text(s.secondaryBarCaption).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.leading, settingsRowTextInset)
            }
        }
    }

    private var behaviorCard: some View {
        let hoverBinding = clampedBinding($hoverDelay, clamp: MenuBarManagerSupport.clampHoverDelay)
        let rehideBinding = clampedBinding($rehideDelay, clamp: MenuBarManagerSupport.clampRehideDelay)
        return SettingsCard(title: s.behaviorCardTitle) {
            SettingsRow(symbol: "cursorarrow.motionlines", title: s.showOnHoverTitle, caption: s.showOnHoverCaption) {
                Toggle(s.showOnHoverTitle, isOn: $showOnHover).labelsHidden()
                    .onChange(of: showOnHover) { _, _ in service.syncWithPreferences() }
            }
            if showOnHover {
                SettingsRow(symbol: "timer", title: s.hoverDelayTitle) {
                    delaySlider(binding: hoverBinding, range: MenuBarManagerSupport.minHoverDelay...MenuBarManagerSupport.maxHoverDelay, step: 0.05)
                }
            }
            SettingsRow(symbol: "scroll", title: s.showOnScrollTitle, caption: s.showOnScrollCaption) {
                Toggle(s.showOnScrollTitle, isOn: $showOnScroll).labelsHidden()
                    .onChange(of: showOnScroll) { _, _ in service.syncWithPreferences() }
            }
            SettingsChoiceRow(symbol: "eye.trianglebadge.exclamationmark", title: s.rehideStrategyTitle,
                              selection: rawBinding($rehideStrategyRaw, fallback: MenuBarRehideStrategy.smart)) {
                Text(s.rehideSmart).tag(MenuBarRehideStrategy.smart)
                Text(s.rehideTimed).tag(MenuBarRehideStrategy.timed)
                Text(s.rehideManual).tag(MenuBarRehideStrategy.manual)
            }
            if rehideStrategy == .timed {
                SettingsRow(symbol: "clock", title: s.rehideDelayTitle) {
                    delaySlider(binding: rehideBinding, range: MenuBarManagerSupport.minRehideDelay...MenuBarManagerSupport.maxRehideDelay, step: 1)
                }
            }
        }
    }

    private func delaySlider(binding: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        HStack(spacing: 8) {
            Slider(value: binding, in: range, step: step).frame(width: 140)
            Text(String(format: s.secondsFormat, binding.wrappedValue))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
        }
    }

    private var spacingCard: some View {
        SettingsCard(title: s.spacingCardTitle) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsRow(symbol: "arrow.left.and.right", title: s.itemSpacingTitle, caption: s.itemSpacingCaption) {
                    Text(displayedSpacingText)
                        .font(.caption.weight(.medium).monospacedDigit()).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                HStack(spacing: 10) {
                    Slider(value: spacingSliderBinding,
                           in: Double(MenuBarManagerSupport.minItemSpacing)...Double(MenuBarManagerSupport.maxItemSpacing),
                           step: 1, onEditingChanged: { editing in
                               isEditingSpacing = editing
                               if !editing { service.setItemSpacing(Int(spacingDraft.rounded())) }
                           })
                    Button(s.resetSpacingButton) { service.resetItemSpacing() }
                        .controlSize(.small).disabled(service.currentItemSpacing == nil)
                }.padding(.leading, settingsRowTextInset)
            }
        }
    }

    private var shortcutsCard: some View {
        SettingsCard(title: s.shortcutsCardTitle) {
            VStack(alignment: .leading, spacing: 8) {
                SettingsRow(symbol: "eye.slash", title: s.shortcutToggleHidden) {
                    Toggle(s.shortcutToggleHidden, isOn: $toggleHiddenShortcutEnabled).labelsHidden()
                        .onChange(of: toggleHiddenShortcutEnabled) { _, _ in service.syncWithPreferences() }
                }
                ShortcutPreferenceRow(role: .menuBarToggleHidden, isEnabled: toggleHiddenShortcutEnabled) { service.syncWithPreferences() }
                    .padding(.leading, settingsRowTextInset)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                SettingsRow(symbol: "eye.slash.circle", title: s.shortcutToggleAlwaysHidden) {
                    Toggle(s.shortcutToggleAlwaysHidden, isOn: $toggleAlwaysHiddenShortcutEnabled).labelsHidden()
                        .disabled(!alwaysHiddenEnabled)
                        .onChange(of: toggleAlwaysHiddenShortcutEnabled) { _, _ in service.syncWithPreferences() }
                }
                ShortcutPreferenceRow(role: .menuBarToggleAlwaysHidden, isEnabled: alwaysHiddenEnabled && toggleAlwaysHiddenShortcutEnabled) {
                    service.syncWithPreferences()
                }.padding(.leading, settingsRowTextInset)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                SettingsRow(symbol: "magnifyingglass", title: s.shortcutSearch) {
                    Toggle(s.shortcutSearch, isOn: $searchShortcutEnabled).labelsHidden()
                        .onChange(of: searchShortcutEnabled) { _, _ in service.syncWithPreferences() }
                }
                ShortcutPreferenceRow(role: .menuBarSearch, isEnabled: searchShortcutEnabled) { service.syncWithPreferences() }
                    .padding(.leading, settingsRowTextInset)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                SettingsRow(symbol: "slider.horizontal.3", title: s.shortcutLayoutEditor) {
                    Toggle(s.shortcutLayoutEditor, isOn: $layoutEditorShortcutEnabled).labelsHidden()
                        .onChange(of: layoutEditorShortcutEnabled) { _, _ in service.syncWithPreferences() }
                }
                ShortcutPreferenceRow(role: .menuBarLayoutEditor, isEnabled: layoutEditorShortcutEnabled) { service.syncWithPreferences() }
                    .padding(.leading, settingsRowTextInset)
            }
        }
    }

    private var permissionsCard: some View {
        SettingsCard(title: s.permissionsCardTitle) {
            VStack(alignment: .leading, spacing: 6) {
                PermissionRow(kind: .accessibility)
                Text(s.accessibilityCaption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                PermissionRow(kind: .screenRecording)
                Text(s.screenRecordingCaption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func syncSpacingDraft() {
        spacingDraft = service.currentItemSpacing.map { Double(MenuBarManagerSupport.clampItemSpacing($0)) } ?? 8
    }
}
