// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

// MARK: - Reusable Liquid Glass Surface Modifier

struct MenuBarActivityGlassSurfaceModifier: ViewModifier {
    let enabled: Bool
    let cornerRadius: CGFloat
    let interactive: Bool
    let selected: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
#if compiler(>=6.2)
            if #available(macOS 26.0, *),
               MenuBarActivitiesSupport.usesLiquidGlass(enabled: enabled, reduceTransparency: reduceTransparency) {
                content
                    .background(
                        selected ? Color.accentColor.opacity(0.14) : Color.clear,
                        in: shape
                    )
                    .glassEffect(.regular.interactive(interactive), in: shape)
            } else {
                classicSurface(content: content, shape: shape)
            }
#else
            classicSurface(content: content, shape: shape)
#endif
        }
        .overlay {
            if contrast == .increased {
                shape.strokeBorder(Color.primary.opacity(0.45), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
    }

    private func classicSurface(content: Content, shape: RoundedRectangle) -> some View {
        content
            .background(
                shape.fill(selected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
            )
            .overlay(
                shape.strokeBorder(
                    selected ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.13),
                    lineWidth: selected ? 1.1 : 1
                )
            )
    }
}

extension View {
    func menuBarActivityGlassSurface(enabled: Bool,
                                     cornerRadius: CGFloat = 10,
                                     interactive: Bool = false,
                                     selected: Bool = false) -> some View {
        modifier(MenuBarActivityGlassSurfaceModifier(
            enabled: enabled,
            cornerRadius: cornerRadius,
            interactive: interactive,
            selected: selected
        ))
    }
}

// MARK: - Liquid Glass Menu Views (macOS 26+)

/// Interactive glass control strip placed at the top of a Rotating Loop NSMenu.
struct MenuBarRotatingGlassControlsView: View {
    let index: Int
    let totalCount: Int
    let slotName: String
    let isPaused: Bool
    let strings: MenuBarActivitiesStrings
    let onPrevious: () -> Void
    let onTogglePause: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(slotName)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(index + 1) / \(totalCount)")
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            controlButtons
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .menuBarActivityGlassSurface(enabled: true, cornerRadius: 11, interactive: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var controlButtons: some View {
#if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 5) {
                    glassIconButton("backward.fill", help: strings.rotatingNextItem, action: onPrevious)
                    glassIconButton(isPaused ? "play.fill" : "pause.fill",
                                    help: isPaused ? strings.rotatingResume : strings.rotatingPause,
                                    action: onTogglePause)
                    glassIconButton("forward.fill", help: strings.rotatingNextItem, action: onNext)
                }
            }
        } else {
            fallbackButtons
        }
#else
        fallbackButtons
#endif
    }

    private var fallbackButtons: some View {
        HStack(spacing: 5) {
            plainIconButton("backward.fill", action: onPrevious)
            plainIconButton(isPaused ? "play.fill" : "pause.fill", action: onTogglePause)
            plainIconButton("forward.fill", action: onNext)
        }
    }

#if compiler(>=6.2)
    @available(macOS 26.0, *)
    private func glassIconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: Circle())
        .help(help)
    }
#endif

    private func plainIconButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.secondary.opacity(0.16)))
        }
        .buttonStyle(.plain)
    }
}

/// Liquid Glass AI Agents usage card with live limit bars and reset countdowns.
struct MenuBarAgentsGlassMenuView: View {
    let summary: MenuBarAIAgentsSummary
    let showRemaining: Bool
    let now: Date
    let strings: MenuBarActivitiesStrings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(summary.providers.enumerated()), id: \.element.provider) { _, row in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: row.provider.symbol)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(row.provider.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                        if row.isWorking {
                            Text(strings.agentsWorkingBadge)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.green.opacity(0.16)))
                        }
                        Spacer(minLength: 6)
                        Text("\(MenuBarActivitiesSupport.formatTokenCount(row.todayTokens)) · \(MenuBarActivitiesSupport.formatCurrency(row.todayCost))")
                            .font(.system(size: 10.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }

                    if let session = row.sessionWindow {
                        limitRow(label: strings.agentsSessionLabel, window: session)
                    }
                    if let weekly = row.weeklyWindow {
                        limitRow(label: strings.agentsWeeklyLabel, window: weekly)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .menuBarActivityGlassSurface(enabled: true, cornerRadius: 11, interactive: false)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func limitRow(label: String, window: AgentLimitWindow) -> some View {
        let pct = MenuBarActivitiesSupport.displayPercent(for: window, showRemaining: showRemaining)
        let fraction = min(1, max(0, Double(pct) / 100.0))
        let tint: Color = {
            let used = window.usedPercent
            if used >= 90 { return .red }
            if used >= 75 { return .orange }
            return .accentColor
        }()
        let resetText: String? = {
            guard let date = window.resetsAt ?? window.estimatedResetsAt, date > now else { return nil }
            return MenuBarActivitiesSupport.formatCountdown(date.timeIntervalSince(now))
        }()

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(resetText.map { "\(pct)% · \($0)" } ?? "\(pct)%")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.18))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(height: 4.5)
        }
    }
}

/// Liquid Glass peripheral battery meter card.
struct MenuBarBatteryGlassMenuView: View {
    let devices: [PeripheralBatteryDevice]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(devices) { device in
                let fraction = min(1, max(0, Double(device.percent) / 100.0))
                let barColor: Color = device.percent <= 20 ? .orange : .green
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: MenuBarActivitiesSupport.symbolName(for: device.kind))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 15)
                        Text(device.name)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(device.percent)%")
                            .font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(device.percent <= 20 ? .orange : .primary)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.18))
                            Capsule().fill(barColor).frame(width: max(4, geo.size.width * fraction))
                        }
                    }
                    .frame(height: 4.5)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .menuBarActivityGlassSurface(enabled: true, cornerRadius: 11, interactive: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}
