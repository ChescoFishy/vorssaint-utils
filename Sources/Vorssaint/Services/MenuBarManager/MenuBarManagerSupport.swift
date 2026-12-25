// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

enum MenuBarControlRole: String, CaseIterable, Codable, Hashable, Sendable {
    case toggle, hiddenSeparator, alwaysHiddenSeparator
    static let identifierPrefix = "VorssaintMenuBarManager."
    var autosaveName: String { "\(Self.identifierPrefix)\(rawValue)" }
    var preferredPositionKey: String { "NSStatusItem Preferred Position \(autosaveName)" }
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

enum MenuBarOwner: Hashable, Sendable {
    case application(String), system(Int), local(String)
}

struct MenuBarSections: Equatable, Sendable {
    var hidden: Set<MenuBarOwner> = []
    var alwaysHidden: Set<MenuBarOwner> = []

    init?(positions: [MenuBarOwner: CGFloat], toggle: CGFloat, always: CGFloat?) {
        guard toggle.isFinite, always.map({ $0 < toggle }) ?? true else { return nil }
        for (owner, x) in positions where x < toggle {
            if let always, x < always { alwaysHidden.insert(owner) } else { hidden.insert(owner) }
        }
    }

    func concealed(expanded: Bool, alwaysExpanded: Bool) -> Set<MenuBarOwner> {
        alwaysExpanded ? [] : (expanded ? alwaysHidden : hidden.union(alwaysHidden))
    }
}

enum MenuBarManagerSupport {
    static let collapsedSeparatorLength: CGFloat = 10_000
    static let expandedSeparatorLength: CGFloat = 16
    static let toggleItemLength: CGFloat = 24
    static let minRehideDelay: Double = 2, maxRehideDelay: Double = 30, defaultRehideDelay: Double = 5
    static let minHoverDelay: Double = 0.05, maxHoverDelay: Double = 1.0, defaultHoverDelay: Double = 0.2
    static let minItemSpacing = 0, maxItemSpacing = 24

    private static let orderTolerance: CGFloat = 2
    private static let conflictingManagers: [(prefix: String, exact: Bool, name: String)] = [
        ("com.jordanbaird.ice", true, "Ice"), ("com.stonerl.thaw", true, "Thaw"),
        ("com.thaw-app.thaw", true, "Thaw"), ("com.surteesstudios.bartender", false, "Bartender"),
        ("com.dwarvesv.minimalbar", true, "Hidden Bar"), ("com.mortenjust.dozer", true, "Dozer"),
    ]

    static func preparePositions(in defaults: UserDefaults, reset: Bool = false) {
        let prefix = MenuBarControlRole.identifierPrefix, migrationKey = prefix + "positionsV2"
        guard reset || !defaults.bool(forKey: migrationKey) else { return }
        let roleNames = Set(MenuBarControlRole.allCases.map(\.rawValue))
        for key in defaults.dictionaryRepresentation().keys {
            for kind in ["Preferred Position", "Visible", "VisibleCC"] {
                let base = "NSStatusItem \(kind) \(prefix)"
                guard key.hasPrefix(base) else { continue }
                let tail = String(key.dropFirst(base.count))
                if tail.hasPrefix("filler.") || roleNames.contains(tail) { defaults.removeObject(forKey: key) }
            }
        }
        for role in MenuBarControlRole.allCases { defaults.set(role.defaultPreferredPosition, forKey: role.preferredPositionKey) }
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
        let ids = runningBundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return conflictingManagers.first { m in
            ids.contains { m.exact ? $0 == m.prefix : $0.hasPrefix(m.prefix) }
        }?.name
    }

    static func isPointInEmptyMenuBarSpace(_ pointCG: CGPoint, screenCGFrame: CGRect, menuBarHeight: CGFloat,
                                           leftMenuMaxX: CGFloat, rightBoundaryMinX: CGFloat, notchRectCG: CGRect?) -> Bool {
        guard menuBarHeight > 0, !screenCGFrame.isNull, screenCGFrame.width > 0 else { return false }
        let bar = CGRect(x: screenCGFrame.minX, y: screenCGFrame.minY, width: screenCGFrame.width, height: menuBarHeight)
        guard bar.contains(pointCG), pointCG.x > leftMenuMaxX + 8, pointCG.x < rightBoundaryMinX - 4 else { return false }
        return notchRectCG.map { $0.isNull || $0.width <= 0 || !$0.contains(pointCG) } ?? true
    }

    static func clampRehideDelay(_ seconds: Double) -> Double {
        seconds.isFinite ? min(max(seconds, minRehideDelay), maxRehideDelay) : defaultRehideDelay
    }
    static func clampHoverDelay(_ seconds: Double) -> Double {
        seconds.isFinite ? min(max(seconds, minHoverDelay), maxHoverDelay) : defaultHoverDelay
    }
    static func clampItemSpacing(_ spacing: Int) -> Int { min(max(spacing, minItemSpacing), maxItemSpacing) }

    /// Restores global menu bar spacing only when this app wrote it, leaving a user's
    /// own pre-existing `NSStatusItemSpacing` customization untouched.
    @discardableResult
    static func restoreSystemSpacingIfManaged(in defaults: UserDefaults, reset: () -> Void) -> Bool {
        guard defaults.bool(forKey: DefaultsKey.menuBarSpacingManagedByApp) else { return false }
        reset()
        defaults.set(false, forKey: DefaultsKey.menuBarSpacingManagedByApp)
        return true
    }

    private static func usableFrame(_ frame: CGRect?) -> CGRect? {
        guard let frame, !frame.isNull, frame.width > 0 else { return nil }
        return frame
    }
}
