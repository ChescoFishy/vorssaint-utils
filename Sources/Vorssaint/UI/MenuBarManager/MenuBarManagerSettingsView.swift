// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

struct MenuBarManagerSettingsView: View {
    @ObservedObject private var permissions = Permissions.shared
    @ObservedObject private var l10n = L10n.shared
    @ObservedObject private var service = MenuBarManagerService.shared

    @AppStorage(DefaultsKey.menuBarManagerEnabled) private var enabled = false
    @AppStorage(DefaultsKey.menuBarAlwaysHiddenEnabled) private var alwaysHiddenEnabled = false
    @AppStorage(DefaultsKey.menuBarToggleIconStyle) private var toggleIconStyleRaw = MenuBarToggleIconStyle.chevron.rawValue
    @AppStorage(DefaultsKey.menuBarShowOnHover) private var showOnHover = false
    @AppStorage(DefaultsKey.menuBarHoverDelay) private var hoverDelay = MenuBarManagerSupport.defaultHoverDelay
    @AppStorage(DefaultsKey.menuBarShowOnScroll) private var showOnScroll = false
    @AppStorage(DefaultsKey.menuBarRehideStrategy) private var rehideStrategyRaw = MenuBarRehideStrategy.smart.rawValue
    @AppStorage(DefaultsKey.menuBarRehideDelay) private var rehideDelay = MenuBarManagerSupport.defaultRehideDelay
    @AppStorage(DefaultsKey.menuBarToggleHiddenShortcutEnabled) private var toggleHiddenShortcutEnabled = false
    @AppStorage(DefaultsKey.menuBarToggleAlwaysHiddenShortcutEnabled) private var toggleAlwaysHiddenShortcutEnabled = false

    @State private var spacingDraft: Double = 8
    @State private var isEditingSpacing = false

    private var s: MenuBarManagerStrings { FeatureStrings.menuBarManager(l10n.language) }
    private var rehideStrategy: MenuBarRehideStrategy { MenuBarRehideStrategy(rawValue: rehideStrategyRaw) ?? .smart }
    private var selectedStyle: MenuBarToggleIconStyle { MenuBarToggleIconStyle(rawValue: toggleIconStyleRaw) ?? .chevron }

    private func rawBinding<E: RawRepresentable>(_ storage: Binding<String>, fallback: E) -> Binding<E> where E.RawValue == String {
        Binding(get: { E(rawValue: storage.wrappedValue) ?? fallback }, set: { storage.wrappedValue = $0.rawValue; service.syncWithPreferences() })
    }
    private func clampedBinding(_ storage: Binding<Double>, clamp: @escaping (Double) -> Double) -> Binding<Double> {
        Binding(get: { clamp(storage.wrappedValue) }, set: { storage.wrappedValue = clamp($0); service.syncWithPreferences() })
    }
    private func syncToggle(_ storage: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { storage.wrappedValue }, set: { storage.wrappedValue = $0; service.syncWithPreferences() })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(s.pageTitle).font(.title2.bold())
                    Text(s.pageCaption).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(.bottom, 2)

                warningBanners
                SettingsCard {
                    SettingsRow(symbol: AppFeature.menuBarManager.symbolName, title: s.enableTitle, caption: s.enableCaption) {
                        Toggle(s.enableTitle, isOn: syncToggle($enabled)).labelsHidden()
                    }
                }
                howToUseBanner
                controlsCard
                behaviorCard
                spacingCard
                shortcutsCard
            }
            .frame(maxWidth: 760).frame(maxWidth: .infinity).padding(22)
        }
        .toggleStyle(.switch)
        .onAppear { service.refreshEnvironmentStatus(); syncSpacingDraft() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            service.refreshEnvironmentStatus(); if !isEditingSpacing { syncSpacingDraft() }
        }
        .onChange(of: service.currentItemSpacing) { _, _ in if !isEditingSpacing { syncSpacingDraft() } }
    }

    @ViewBuilder
    private var warningBanners: some View {
        if #available(macOS 27, *), enabled {
            if !permissions.accessibility {
                SettingsCard(title: l10n.s.permissionRequired) {
                    PermissionRow(.accessibility)
                }
            } else if service.visibilityUnavailable {
                warningBanner("exclamationmark.triangle.fill", .orange, s.unavailable)
            }
        }
        if service.allowanceState == .disallowed { warningBanner("exclamationmark.octagon.fill", .red, s.allowanceWarning) }
        if let conflict = service.conflictingManagerName {
            warningBanner("exclamationmark.triangle.fill", .orange, String(format: s.conflictWarningFormat, conflict))
        }
        if service.isActive && !service.controlOrderValid {
            warningBanner("exclamationmark.triangle.fill", .orange, s.controlOrderWarning,
                          actionTitle: s.resetControlPositionsButton) { service.resetControlPositions() }
        }
    }

    private func warningBanner(_ symbol: String, _ tint: Color, _ message: String,
                               actionTitle: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(message).font(.caption).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let actionTitle, let action { Button(actionTitle, action: action).controlSize(.small) }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.28), lineWidth: 0.75))
    }

    private var howToUseBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: selectedStyle.symbolName(expanded: false))
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accentColor)
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.accentColor.opacity(0.14)))
            VStack(alignment: .leading, spacing: 4) {
                Text(s.howToUseHint)
                if #available(macOS 27, *) { Text(s.agentHint) }
            }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75))
    }

    private var controlsCard: some View {
        SettingsCard(title: s.sectionsCardTitle) {
            SettingsMenuRow(symbol: selectedStyle.symbolName(expanded: false), title: s.toggleIconStyleTitle,
                            selection: rawBinding($toggleIconStyleRaw, fallback: MenuBarToggleIconStyle.chevron)) {
                ForEach(MenuBarToggleIconStyle.allCases, id: \.self) { style in
                    Label(s.title(for: style), systemImage: style.symbolName(expanded: false)).tag(style)
                }
            }
            SettingsRow(symbol: "eye.slash", title: s.alwaysHiddenTitle, caption: s.alwaysHiddenCaption) {
                Toggle(s.alwaysHiddenTitle, isOn: syncToggle($alwaysHiddenEnabled)).labelsHidden()
            }
            Divider()
            SettingsRow(symbol: "arrow.counterclockwise", title: s.resetControlPositionsButton, caption: s.resetControlPositionsCaption) {
                Button(l10n.s.shortcutReset) { service.resetControlPositions() }.controlSize(.small)
            }
        }
    }

    private var behaviorCard: some View {
        SettingsCard(title: s.behaviorCardTitle) {
            SettingsRow(symbol: "cursorarrow.motionlines", title: s.showOnHoverTitle, caption: s.showOnHoverCaption) {
                Toggle(s.showOnHoverTitle, isOn: syncToggle($showOnHover)).labelsHidden()
            }
            if showOnHover {
                SettingsRow(symbol: "timer", title: s.hoverDelayTitle) {
                    delaySlider(clampedBinding($hoverDelay, clamp: MenuBarManagerSupport.clampHoverDelay),
                                range: MenuBarManagerSupport.minHoverDelay...MenuBarManagerSupport.maxHoverDelay, step: 0.05)
                }
            }
            SettingsRow(symbol: "scroll", title: s.showOnScrollTitle, caption: s.showOnScrollCaption) {
                Toggle(s.showOnScrollTitle, isOn: syncToggle($showOnScroll)).labelsHidden()
            }
            SettingsChoiceRow(symbol: "eye.trianglebadge.exclamationmark", title: s.rehideStrategyTitle,
                              selection: rawBinding($rehideStrategyRaw, fallback: MenuBarRehideStrategy.smart)) {
                Text(s.rehideSmart).tag(MenuBarRehideStrategy.smart)
                Text(s.rehideTimed).tag(MenuBarRehideStrategy.timed)
                Text(s.rehideManual).tag(MenuBarRehideStrategy.manual)
            }
            if rehideStrategy == .timed {
                SettingsRow(symbol: "clock", title: s.rehideDelayTitle) {
                    delaySlider(clampedBinding($rehideDelay, clamp: MenuBarManagerSupport.clampRehideDelay),
                                range: MenuBarManagerSupport.minRehideDelay...MenuBarManagerSupport.maxRehideDelay, step: 1)
                }
            }
        }
    }

    private func delaySlider(_ binding: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        HStack(spacing: 8) {
            Slider(value: binding, in: range, step: step).frame(width: 140)
            Text(String(format: s.secondsFormat, binding.wrappedValue))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
        }
    }

    private var spacingCard: some View {
        let displayed = isEditingSpacing
            ? String(format: s.spacingValueFormat, Int(spacingDraft.rounded()))
            : (service.currentItemSpacing.map { String(format: s.spacingValueFormat, $0) } ?? s.defaultSpacingLabel)
        let sliderBinding = Binding<Double>(get: { spacingDraft }, set: { val in
            let clamped = Double(MenuBarManagerSupport.clampItemSpacing(Int(val.rounded())))
            spacingDraft = clamped
            if !isEditingSpacing { service.setItemSpacing(Int(clamped)) }
        })
        return SettingsCard(title: s.spacingCardTitle) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsRow(symbol: "arrow.left.and.right", title: s.itemSpacingTitle, caption: s.itemSpacingCaption) {
                    Text(displayed).font(.caption.weight(.medium).monospacedDigit()).foregroundStyle(.secondary)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Capsule().fill(Color.primary.opacity(0.07)))
                }
                HStack(spacing: 10) {
                    Slider(value: sliderBinding,
                           in: Double(MenuBarManagerSupport.minItemSpacing)...Double(MenuBarManagerSupport.maxItemSpacing),
                           step: 1, onEditingChanged: { editing in
                               isEditingSpacing = editing
                               if !editing { service.setItemSpacing(Int(spacingDraft.rounded())) }
                           })
                    Button(s.resetSpacingButton) { service.resetItemSpacing() }.controlSize(.small).disabled(service.currentItemSpacing == nil)
                }.padding(.leading, settingsRowTextInset)
            }
        }
    }

    private var shortcutsCard: some View {
        SettingsCard(title: s.shortcutsCardTitle) {
            shortcutSection(symbol: "eye.slash", title: s.shortcutToggleHidden, isOn: $toggleHiddenShortcutEnabled,
                            role: .menuBarToggleHidden, active: toggleHiddenShortcutEnabled, disabled: false)
            Divider()
            shortcutSection(symbol: "eye.slash.circle", title: s.shortcutToggleAlwaysHidden, isOn: $toggleAlwaysHiddenShortcutEnabled,
                            role: .menuBarToggleAlwaysHidden, active: alwaysHiddenEnabled && toggleAlwaysHiddenShortcutEnabled, disabled: !alwaysHiddenEnabled)
        }
    }

    private func shortcutSection(symbol: String, title: String, isOn: Binding<Bool>, role: GlobalShortcutRole,
                                 active: Bool, disabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsRow(symbol: symbol, title: title) { Toggle(title, isOn: syncToggle(isOn)).labelsHidden().disabled(disabled) }
            ShortcutPreferenceRow(role: role, isEnabled: active) { service.syncWithPreferences() }.padding(.leading, settingsRowTextInset)
        }
    }

    private func syncSpacingDraft() {
        spacingDraft = service.currentItemSpacing.map { Double(MenuBarManagerSupport.clampItemSpacing($0)) } ?? 8
    }
}
