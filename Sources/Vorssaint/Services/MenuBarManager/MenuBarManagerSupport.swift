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
        case .alwaysHiddenSeparator: return 520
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

    // AppKit removes preferred positions when an item becomes invisible. Only
    // migrate our own controls, once, before creating any of them.
    static func preparePositions(in defaults: UserDefaults, reset: Bool = false) {
        let migrationKey = MenuBarControlRole.identifierPrefix + "positionsV2"
        guard reset || !defaults.bool(forKey: migrationKey) else { return }
        let prefix = MenuBarControlRole.identifierPrefix
        for key in defaults.dictionaryRepresentation().keys {
            for kind in ["Preferred Position", "Visible", "VisibleCC"] {
                let base = "NSStatusItem \(kind) " + prefix
                if key.hasPrefix(base + "filler.") || MenuBarControlRole.allCases.contains(where: { key == base + $0.rawValue }) {
                    defaults.removeObject(forKey: key)
                }
            }
        }
        for role in MenuBarControlRole.allCases {
            defaults.set(role.defaultPreferredPosition, forKey: role.preferredPositionKey)
        }
        defaults.set(true, forKey: migrationKey)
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

/// MenuBarAgent can restrict other applications only as a whole. A bundle
/// straddling a boundary follows its leftmost icon.
enum MenuBarOwner: Hashable, Sendable {
    case application(String)
    case system(Int)
    case local(String)
}

struct MenuBarSections: Equatable, Sendable {
    var hidden: Set<MenuBarOwner> = []
    var alwaysHidden: Set<MenuBarOwner> = []

    init?(positions: [MenuBarOwner: CGFloat], toggle: CGFloat, always: CGFloat?) {
        guard toggle.isFinite, always.map({ $0 < toggle }) ?? true else { return nil }
        for (owner, x) in positions where x < toggle {
            if let always, x < always {
                alwaysHidden.insert(owner)
            } else {
                hidden.insert(owner)
            }
        }
    }

    func concealed(expanded: Bool, alwaysExpanded: Bool) -> Set<MenuBarOwner> {
        if alwaysExpanded { return [] }
        return expanded ? alwaysHidden : hidden.union(alwaysHidden)
    }
}
