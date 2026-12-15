// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

enum MenuBarControlRole: String, CaseIterable, Codable, Hashable, Sendable {
    case toggle, hiddenSeparator, alwaysHiddenSeparator

    static let identifierPrefix = "VorssaintMenuBarManager."

    var autosaveName: String {
        switch self {
        case .toggle: return "\(Self.identifierPrefix)toggle"
        case .hiddenSeparator: return "\(Self.identifierPrefix)hiddenSeparator"
        case .alwaysHiddenSeparator: return "\(Self.identifierPrefix)alwaysHiddenSeparator"
        }
    }

    var preferredPositionKey: String { "NSStatusItem Preferred Position \(autosaveName)" }

    /// Distance from the right edge of the menu bar.
    /// `hiddenSeparator` sits immediately to the left of `toggle` so zero icons are trapped between them.
    var defaultPreferredPosition: Double {
        switch self {
        case .toggle: return 200
        case .hiddenSeparator: return 201
        case .alwaysHiddenSeparator: return 360
        }
    }
}

enum MenuBarToggleIconStyle: String, CaseIterable, Codable, Hashable, Sendable {
    case chevron, doubleChevron, dots, dot, lines, snowflake, eye

    func symbolName(expanded: Bool) -> String {
        switch self {
        case .chevron: return expanded ? "chevron.right" : "chevron.left"
        case .doubleChevron: return expanded ? "chevron.right.2" : "chevron.left.2"
        case .dots: return "ellipsis.circle"
        case .dot: return expanded ? "circle.fill" : "circle"
        case .lines: return "line.3.horizontal.decrease"
        case .snowflake: return "snowflake"
        case .eye: return expanded ? "eye" : "eye.slash"
        }
    }
}

enum MenuBarRehideStrategy: String, CaseIterable, Codable, Hashable, Sendable {
    case smart, timed, manual
}

enum MenuBarManagerSupport {
    static let collapsedSeparatorLength: CGFloat = 10_000
    static let expandedSeparatorLength: CGFloat = 16
    static let toggleItemLength: CGFloat = 24
    static let macOS27MaxSingleSpacerLength: CGFloat = 940
    static let macOS27SlotPadding: CGFloat = 16

    static let minRehideDelay: Double = 2
    static let maxRehideDelay: Double = 30
    static let defaultRehideDelay: Double = 5
    static let minHoverDelay: Double = 0.05
    static let maxHoverDelay: Double = 1.0
    static let defaultHoverDelay: Double = 0.2
    static let minItemSpacing = 0
    static let maxItemSpacing = 24

    private static let orderTolerance: CGFloat = 2
    private static let conflictingManagers: [(prefix: String, exact: Bool, name: String)] = [
        ("com.jordanbaird.ice", true, "Ice"),
        ("com.stonerl.thaw", true, "Thaw"),
        ("com.thaw-app.thaw", true, "Thaw"),
        ("com.surteesstudios.bartender", false, "Bartender"),
        ("com.dwarvesv.minimalbar", true, "Hidden Bar"),
        ("com.mortenjust.dozer", true, "Dozer"),
    ]

    /// Splits the available menu bar gap into `1...3` spacer lengths that stay under macOS 27
    /// `MenuBarAgent`'s per-item 1000pt cap and fit cleanly between the left app menus and the toggle.
    static func macOS27SpacerLengths(availableGap: CGFloat) -> [CGFloat] {
        let usable = max(120, availableGap.rounded(.down))
        let maxSlot = macOS27MaxSingleSpacerLength + macOS27SlotPadding
        let count = min(3, max(1, Int(ceil(usable / maxSlot))))
        let perSlot = (usable / CGFloat(count)).rounded(.down)
        let length = min(macOS27MaxSingleSpacerLength, max(100, perSlot - macOS27SlotPadding))
        return Array(repeating: length, count: count)
    }

    static func validateControlOrder(toggleFrame: CGRect?, hiddenFrame: CGRect?,
                                     alwaysHiddenFrame: CGRect?, alwaysHiddenEnabled: Bool) -> Bool {
        let toggle = usableFrame(toggleFrame), hidden = usableFrame(hiddenFrame), ah = usableFrame(alwaysHiddenFrame)
        if let hidden, let toggle, hidden.maxX > toggle.minX + orderTolerance { return false }
        if alwaysHiddenEnabled, let ah {
            if let hidden, ah.maxX > hidden.minX + orderTolerance { return false }
            if hidden == nil, let toggle, ah.maxX > toggle.minX + orderTolerance { return false }
        }
        return true
    }

    static func detectConflictingManager(runningBundleIDs: [String]) -> String? {
        let normalized = runningBundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        for entry in conflictingManagers {
            if normalized.contains(where: { entry.exact ? $0 == entry.prefix : $0.hasPrefix(entry.prefix) }) {
                return entry.name
            }
        }
        return nil
    }

    static func isPointInEmptyMenuBarSpace(_ pointCG: CGPoint, screenCGFrame: CGRect, menuBarHeight: CGFloat,
                                           leftMenuMaxX: CGFloat, rightBoundaryMinX: CGFloat, notchRectCG: CGRect?) -> Bool {
        guard menuBarHeight > 0, !screenCGFrame.isNull, screenCGFrame.width > 0 else { return false }
        let bar = CGRect(x: screenCGFrame.minX, y: screenCGFrame.minY, width: screenCGFrame.width, height: menuBarHeight)
        guard bar.contains(pointCG) else { return false }
        if pointCG.x <= leftMenuMaxX + 8 || pointCG.x >= rightBoundaryMinX - 4 { return false }
        if let notch = notchRectCG, !notch.isNull, notch.width > 0, notch.contains(pointCG) { return false }
        return true
    }

    static func clampRehideDelay(_ seconds: Double) -> Double {
        seconds.isFinite ? min(max(seconds, minRehideDelay), maxRehideDelay) : defaultRehideDelay
    }

    static func clampHoverDelay(_ seconds: Double) -> Double {
        seconds.isFinite ? min(max(seconds, minHoverDelay), maxHoverDelay) : defaultHoverDelay
    }

    static func clampItemSpacing(_ spacing: Int) -> Int {
        min(max(spacing, minItemSpacing), maxItemSpacing)
    }

    private static func usableFrame(_ frame: CGRect?) -> CGRect? {
        guard let frame, !frame.isNull, frame.width > 0 else { return nil }
        return frame
    }
}
