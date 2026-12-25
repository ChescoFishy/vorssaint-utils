// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

enum MenuBarSectionID: String, CaseIterable, Codable, Hashable, Sendable {
    case visible, hidden, alwaysHidden
}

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

    var defaultPreferredPosition: Double {
        switch self {
        case .toggle: return 95
        case .hiddenSeparator: return 260
        case .alwaysHiddenSeparator: return 460
        }
    }
}

enum MenuBarToggleIconStyle: String, CaseIterable, Codable, Hashable, Sendable {
    case chevron, dots, dot, lines, snowflake, eye

    func symbolName(expanded: Bool) -> String {
        switch self {
        case .chevron: return expanded ? "chevron.right" : "chevron.left"
        case .dots: return "ellipsis.circle"
        case .dot: return expanded ? "circle.fill" : "circle"
        case .lines: return "line.3.horizontal.decrease"
        case .snowflake: return "snowflake"
        case .eye: return expanded ? "eye" : "eye.slash"
        }
    }
}

enum MenuBarSecondaryBarMode: String, CaseIterable, Codable, Hashable, Sendable {
    case automatic, always, never
}

enum MenuBarRehideStrategy: String, CaseIterable, Codable, Hashable, Sendable {
    case smart, timed, manual
}

struct MenuBarRawWindow: Hashable, Sendable {
    let windowID: CGWindowID
    let ownerPID: pid_t
    let ownerName: String
    let bundleIdentifier: String?
    let title: String?
    let frame: CGRect
    let isOnScreen: Bool

    init(windowID: CGWindowID, ownerPID: pid_t, ownerName: String,
         bundleIdentifier: String? = nil, title: String? = nil,
         frame: CGRect, isOnScreen: Bool = true) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.frame = frame
        self.isOnScreen = isOnScreen
    }
}

struct MenuBarItemSnapshot: Identifiable, Hashable, Sendable {
    let id: String
    let windowID: CGWindowID
    let ownerPID: pid_t
    let ownerName: String
    let bundleIdentifier: String?
    let title: String?
    let frame: CGRect
    let isOnScreen: Bool
    let isMovable: Bool
    let section: MenuBarSectionID

    var displayName: String {
        let owner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let meaningful = MenuBarManagerSupport.meaningfulTitle(title)
        if MenuBarManagerSupport.isControlCenterOwner(bundleIdentifier: bundleIdentifier, ownerName: owner) {
            return MenuBarManagerSupport.humanControlCenterTitle(meaningful)
                ?? meaningful ?? (owner.isEmpty ? "Control Center" : owner)
        }
        if MenuBarManagerSupport.isSystemUIServerOwner(bundleIdentifier: bundleIdentifier, ownerName: owner) {
            return MenuBarManagerSupport.humanSystemUIServerTitle(meaningful)
                ?? meaningful ?? (owner.isEmpty ? "SystemUIServer" : owner)
        }
        if !owner.isEmpty {
            if owner.caseInsensitiveCompare("PasswordsMenuBarExtra") == .orderedSame { return "Passwords" }
            if owner.caseInsensitiveCompare("SSMenuAgent") == .orderedSame { return "Screen Sharing" }
            return owner
        }
        if let meaningful { return meaningful }
        if let tail = bundleIdentifier?.split(separator: ".").last.map(String.init), !tail.isEmpty { return tail }
        return "Menu Bar Item"
    }

    var subtitle: String? {
        let owner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let primary = displayName
        if MenuBarManagerSupport.isControlCenterOwner(bundleIdentifier: bundleIdentifier, ownerName: owner) {
            let host = owner.isEmpty ? "Control Center" : owner
            return primary.caseInsensitiveCompare(host) == .orderedSame ? nil : host
        }
        if MenuBarManagerSupport.isSystemUIServerOwner(bundleIdentifier: bundleIdentifier, ownerName: owner) {
            let host = owner.isEmpty ? "SystemUIServer" : owner
            return (primary.caseInsensitiveCompare(host) == .orderedSame
                || primary.caseInsensitiveCompare("Siri") == .orderedSame) ? nil : host
        }
        guard let meaningful = MenuBarManagerSupport.meaningfulTitle(title),
              meaningful.caseInsensitiveCompare(primary) != .orderedSame else { return nil }
        return meaningful
    }
}

enum MenuBarMoveDestination: Equatable, Hashable, Sendable {
    case leftOf(itemID: String)
    case rightOf(itemID: String)
    case intoSection(MenuBarSectionID, atStart: Bool)
}

struct MenuBarMoveRecord: Equatable, Hashable, Sendable {
    let itemID: String
    let previousSection: MenuBarSectionID
    let previousRightNeighborID: String?
    let previousLeftNeighborID: String?
    let appliedDestination: MenuBarMoveDestination

    var inverseDestination: MenuBarMoveDestination {
        if let right = previousRightNeighborID { return .leftOf(itemID: right) }
        if let left = previousLeftNeighborID { return .rightOf(itemID: left) }
        return .intoSection(previousSection, atStart: false)
    }
}

struct MenuBarLayoutState: Equatable, Sendable {
    let visible: [MenuBarItemSnapshot]
    let hidden: [MenuBarItemSnapshot]
    let alwaysHidden: [MenuBarItemSnapshot]
    let controlOrderValid: Bool

    static let empty = MenuBarLayoutState(visible: [], hidden: [], alwaysHidden: [], controlOrderValid: true)
    var allItems: [MenuBarItemSnapshot] { alwaysHidden + hidden + visible }

    func items(in section: MenuBarSectionID) -> [MenuBarItemSnapshot] {
        switch section {
        case .visible: return visible
        case .hidden: return hidden
        case .alwaysHidden: return alwaysHidden
        }
    }

    func item(withID id: String) -> MenuBarItemSnapshot? { allItems.first { $0.id == id } }

    func section(forItemID id: String) -> MenuBarSectionID? {
        if visible.contains(where: { $0.id == id }) { return .visible }
        if hidden.contains(where: { $0.id == id }) { return .hidden }
        if alwaysHidden.contains(where: { $0.id == id }) { return .alwaysHidden }
        return nil
    }

    func neighbors(of itemID: String) -> (left: MenuBarItemSnapshot?, right: MenuBarItemSnapshot?) {
        guard let sec = section(forItemID: itemID) else { return (nil, nil) }
        let list = items(in: sec)
        guard let i = list.firstIndex(where: { $0.id == itemID }) else { return (nil, nil) }
        return (i > 0 ? list[i - 1] : nil, i + 1 < list.count ? list[i + 1] : nil)
    }
}

struct MenuBarMoveHistory: Equatable, Sendable {
    let maxDepth: Int
    private(set) var undoStack: [MenuBarMoveRecord] = []
    private(set) var redoStack: [MenuBarMoveRecord] = []

    init(maxDepth: Int = 30) { self.maxDepth = max(1, maxDepth) }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    mutating func record(_ entry: MenuBarMoveRecord) {
        redoStack.removeAll()
        undoStack.append(entry)
        trim()
    }

    mutating func popUndo() -> MenuBarMoveRecord? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append(entry)
        return entry
    }

    mutating func popRedo() -> MenuBarMoveRecord? {
        guard let entry = redoStack.popLast() else { return nil }
        undoStack.append(entry)
        trim()
        return entry
    }

    mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private mutating func trim() {
        if undoStack.count > maxDepth { undoStack.removeFirst(undoStack.count - maxDepth) }
    }
}

enum MenuBarManagerSupport {
    static let collapsedSeparatorLength: CGFloat = 10_000
    static let expandedSeparatorLength: CGFloat = 18
    static let toggleItemLength: CGFloat = 24
    static let macOS27MaxSingleSpacerLength: CGFloat = 950
    static let macOS27SlotPadding: CGFloat = 16
    static let syntheticEventTag: Int64 = 0x5653_4D42 // "VSMB"

    /// Splits the available menu bar gap into `1...3` spacer lengths that stay under macOS 27
    /// `MenuBarAgent`'s per-item 1000pt cap and never overflow past the left app menu boundary.
    static func macOS27SpacerLengths(availableGap: CGFloat) -> [CGFloat] {
        let usable = max(140, availableGap.rounded(.down))
        let maxSlot = macOS27MaxSingleSpacerLength + macOS27SlotPadding
        let count = min(3, max(1, Int(ceil(usable / maxSlot))))
        let perSlot = (usable / CGFloat(count)).rounded(.down)
        let length = min(macOS27MaxSingleSpacerLength, max(120, perSlot - macOS27SlotPadding))
        return Array(repeating: length, count: count)
    }

    static let minRehideDelay: Double = 2
    static let maxRehideDelay: Double = 30
    static let defaultRehideDelay: Double = 5
    static let minHoverDelay: Double = 0.05
    static let maxHoverDelay: Double = 1.0
    static let defaultHoverDelay: Double = 0.2
    static let minItemSpacing = 0
    static let maxItemSpacing = 24

    private static let collapsedWidthThreshold: CGFloat = 2_000
    private static let orderTolerance: CGFloat = 2
    private static let controlCenterTitles: [String: String] = [
        "wifi": "Wi-Fi", "bluetooth": "Bluetooth", "battery": "Battery", "sound": "Sound",
        "clock": "Clock", "focusmodes": "Focus", "nowplaying": "Now Playing", "display": "Display",
        "screenmirroring": "Screen Mirroring", "keyboardbrightness": "Keyboard Brightness",
        "userswitcher": "Fast User Switching", "accessibilityshortcuts": "Accessibility Shortcuts",
        "hearing": "Hearing", "audiovideomodule": "Recording Indicator",
    ]
    private static let immovableBundles: Set<String> = [
        "com.apple.siri", "com.apple.siri.agent", "com.apple.menuextra.clock",
        "com.apple.menuextra.controlcenter", "com.apple.screencaptureui",
    ]
    private static let immovableOwners: Set<String> = ["window server", "windowserver", "siri", "systemstatus"]
    private static let immovableTitlePrefixes = ["bentobox", "audiovideomodule", "systemstatus", "privacyindicator"]
    private static let conflictingManagers: [(prefix: String, exact: Bool, name: String)] = [
        ("com.jordanbaird.ice", true, "Ice"),
        ("com.stonerl.thaw", true, "Thaw"),
        ("com.thaw-app.thaw", true, "Thaw"),
        ("com.surteesstudios.bartender", false, "Bartender"),
        ("com.dwarvesv.minimalbar", true, "Hidden Bar"),
        ("com.mortenjust.dozer", true, "Dozer"),
    ]

    static func isImmovableSystemItem(bundleIdentifier: String?, ownerName: String, title: String?) -> Bool {
        let bundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let owner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let t = title?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if immovableOwners.contains(owner) || immovableBundles.contains(bundle) { return true }
        if let t {
            if t == "siri" || immovableTitlePrefixes.contains(where: { t == $0 || t.hasPrefix($0) }) { return true }
            if t == "clock" && isControlCenterOwner(bundleIdentifier: bundleIdentifier, ownerName: ownerName) { return true }
        }
        return false
    }

    static func stableItemID(bundleIdentifier: String?, ownerName: String, title: String?, occurrenceIndex: Int) -> String {
        let bundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let owner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let appKey = !bundle.isEmpty ? bundle : (!owner.isEmpty ? owner : "unknown")
        let titleKey = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return occurrenceIndex <= 0 ? "\(appKey)|\(titleKey)" : "\(appKey)|\(titleKey)#\(occurrenceIndex)"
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

    static func classifyItems(_ rawWindows: [MenuBarRawWindow],
                              hiddenSeparatorFrame: CGRect?, alwaysHiddenSeparatorFrame: CGRect?,
                              alwaysHiddenEnabled: Bool, toggleFrame: CGRect?,
                              previousSections: [String: MenuBarSectionID],
                              screenMinX: CGFloat = 0) -> MenuBarLayoutState {
        let ordered = rawWindows.sorted {
            $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX
                : ($0.ownerPID != $1.ownerPID ? $0.ownerPID < $1.ownerPID : $0.windowID < $1.windowID)
        }
        let validHidden = usableFrame(hiddenSeparatorFrame), validAH = usableFrame(alwaysHiddenSeparatorFrame)
        var counts: [String: Int] = [:]
        var visible: [MenuBarItemSnapshot] = [], hidden: [MenuBarItemSnapshot] = [], alwaysHidden: [MenuBarItemSnapshot] = []

        for raw in ordered {
            let base = stableItemID(bundleIdentifier: raw.bundleIdentifier, ownerName: raw.ownerName, title: raw.title, occurrenceIndex: 0)
            let index = counts[base, default: 0]
            counts[base] = index + 1
            let id = stableItemID(bundleIdentifier: raw.bundleIdentifier, ownerName: raw.ownerName, title: raw.title, occurrenceIndex: index)
            let sec = resolveSection(for: raw, itemID: id, hiddenFrame: validHidden, alwaysHiddenFrame: validAH,
                                     alwaysHiddenEnabled: alwaysHiddenEnabled, previousSections: previousSections, screenMinX: screenMinX)
            let snap = MenuBarItemSnapshot(
                id: id, windowID: raw.windowID, ownerPID: raw.ownerPID, ownerName: raw.ownerName,
                bundleIdentifier: raw.bundleIdentifier, title: raw.title, frame: raw.frame, isOnScreen: raw.isOnScreen,
                isMovable: !isImmovableSystemItem(bundleIdentifier: raw.bundleIdentifier, ownerName: raw.ownerName, title: raw.title),
                section: sec
            )
            switch sec {
            case .visible: visible.append(snap)
            case .hidden: hidden.append(snap)
            case .alwaysHidden: alwaysHidden.append(snap)
            }
        }

        let byX: (MenuBarItemSnapshot, MenuBarItemSnapshot) -> Bool = {
            $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.id < $1.id
        }
        return MenuBarLayoutState(
            visible: visible.sorted(by: byX),
            hidden: hidden.sorted(by: byX),
            alwaysHidden: alwaysHidden.sorted(by: byX),
            controlOrderValid: validateControlOrder(toggleFrame: toggleFrame, hiddenFrame: hiddenSeparatorFrame,
                                                    alwaysHiddenFrame: alwaysHiddenSeparatorFrame,
                                                    alwaysHiddenEnabled: alwaysHiddenEnabled)
        )
    }

    static func shouldUseSecondaryBar(mode: MenuBarSecondaryBarMode, hasNotch: Bool) -> Bool {
        mode == .always || (mode == .automatic && hasNotch)
    }

    static func secondaryBarFrame(contentSize: CGSize, anchorMidX: CGFloat, screenFrame: CGRect,
                                  visibleFrame: CGRect, menuBarHeight: CGFloat, notchRect: CGRect?) -> CGRect {
        let w = max(0, contentSize.width), h = max(0, contentSize.height)
        let barBottom = screenFrame.maxY - max(0, menuBarHeight)
        let topBoundary = (notchRect.flatMap { $0.isEmpty ? nil : $0 }).map { min(barBottom, $0.minY) } ?? barBottom
        let y = max(visibleFrame.minY + 8, topBoundary - 6 - h)
        let minX = visibleFrame.minX + 8, maxX = visibleFrame.maxX - 8 - w
        let x = maxX >= minX ? min(max(anchorMidX - w / 2, minX), maxX) : visibleFrame.midX - w / 2
        return CGRect(x: x, y: y, width: w, height: h)
    }

    static func moveTargetPoint(for destination: MenuBarMoveDestination, layout: MenuBarLayoutState,
                                hiddenSeparatorFrame: CGRect?, alwaysHiddenSeparatorFrame: CGRect?) -> CGPoint? {
        let hSep = usableFrame(hiddenSeparatorFrame), ahSep = usableFrame(alwaysHiddenSeparatorFrame)
        switch destination {
        case .leftOf(let id):
            guard let t = layout.item(withID: id), !t.frame.isNull else { return nil }
            return CGPoint(x: t.frame.minX, y: t.frame.midY)
        case .rightOf(let id):
            guard let t = layout.item(withID: id), !t.frame.isNull else { return nil }
            return CGPoint(x: t.frame.maxX, y: t.frame.midY)
        case .intoSection(let section, let atStart):
            return sectionTargetPoint(section: section, atStart: atStart, layout: layout, hiddenSep: hSep, alwaysHiddenSep: ahSep)
        }
    }

    static func searchScore(query: String, item: MenuBarItemSnapshot) -> Int? {
        let q = foldForSearch(query)
        if q.isEmpty { return 0 }
        var candidates: [(String, Int)] = [(item.displayName, 40)]
        if let sub = item.subtitle { candidates.append((sub, 20)) }
        if item.ownerName.caseInsensitiveCompare(item.displayName) != .orderedSame { candidates.append((item.ownerName, 20)) }
        if let raw = meaningfulTitle(item.title) { candidates.append((raw, 10)) }
        if let bid = item.bundleIdentifier, !bid.isEmpty { candidates.append((bid, 0)) }
        return candidates.compactMap { text, weight in scoreCandidate(text, query: q).map { $0 + weight } }.max()
    }

    static func filterAndRank(items: [MenuBarItemSnapshot], query: String) -> [MenuBarItemSnapshot] {
        let q = foldForSearch(query)
        if q.isEmpty { return items }
        return items.compactMap { item in searchScore(query: q, item: item).map { (item, $0) } }
            .sorted {
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                let cmp = $0.0.displayName.localizedCaseInsensitiveCompare($1.0.displayName)
                return cmp != .orderedSame ? cmp == .orderedAscending : $0.0.id < $1.0.id
            }
            .map(\.0)
    }

    static func detectConflictingManager(runningBundleIDs: [String]) -> String? {
        for raw in runningBundleIDs {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let hit = conflictingManagers.first(where: { $0.exact ? id == $0.prefix : id.hasPrefix($0.prefix) }) {
                return hit.name
            }
        }
        return nil
    }

    static func clampRehideDelay(_ seconds: Double) -> Double {
        seconds.isFinite ? min(max(seconds, minRehideDelay), maxRehideDelay) : defaultRehideDelay
    }

    static func clampHoverDelay(_ seconds: Double) -> Double {
        seconds.isFinite ? min(max(seconds, minHoverDelay), maxHoverDelay) : defaultHoverDelay
    }

    static func clampItemSpacing(_ spacing: Int) -> Int { min(max(spacing, minItemSpacing), maxItemSpacing) }

    static func isPointInEmptyMenuBarSpace(_ pointCG: CGPoint, screenCGFrame: CGRect, menuBarHeight: CGFloat,
                                           occupiedItemFrames: [CGRect], leftMenuMaxX: CGFloat,
                                           notchRectCG: CGRect?) -> Bool {
        guard menuBarHeight > 0, !screenCGFrame.isEmpty else { return false }
        let bar = CGRect(x: screenCGFrame.minX, y: screenCGFrame.minY, width: screenCGFrame.width, height: menuBarHeight)
        guard bar.contains(pointCG), pointCG.x > leftMenuMaxX else { return false }
        if let notchRectCG, !notchRectCG.isEmpty, notchRectCG.contains(pointCG) { return false }
        return !occupiedItemFrames.contains { !$0.isEmpty && $0.contains(pointCG) }
    }

    static func isControlCenterOwner(bundleIdentifier: String?, ownerName: String) -> Bool {
        bundleIdentifier?.lowercased() == "com.apple.controlcenter"
            || ownerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "control center"
    }

    static func isSystemUIServerOwner(bundleIdentifier: String?, ownerName: String) -> Bool {
        bundleIdentifier?.lowercased() == "com.apple.systemuiserver"
            || ownerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "systemuiserver"
    }

    static func meaningfulTitle(_ title: String?) -> String? {
        guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower == "nsstatusitem" || lower == "statusitem" || lower == "window" { return nil }
        if lower.hasPrefix("item-") {
            let suffix = lower.dropFirst(5)
            if !suffix.isEmpty, suffix.allSatisfy(\.isNumber) { return nil }
        }
        return trimmed
    }

    static func humanControlCenterTitle(_ title: String?) -> String? {
        guard let lower = title?.lowercased() else { return nil }
        if lower == "bentobox" || lower.hasPrefix("bentobox-") { return "Control Center" }
        return controlCenterTitles[lower]
    }

    static func humanSystemUIServerTitle(_ title: String?) -> String? {
        guard let lower = title?.lowercased() else { return nil }
        if lower == "siri" { return "Siri" }
        if lower.contains("timemachine") { return "Time Machine" }
        if lower.contains("vpn") { return "VPN" }
        return nil
    }

    // MARK: Private Helpers

    private static func usableFrame(_ frame: CGRect?) -> CGRect? {
        guard let frame, !frame.isNull, frame.width > 0 else { return nil }
        return frame
    }

    private static func resolveSection(for raw: MenuBarRawWindow, itemID: String, hiddenFrame: CGRect?,
                                       alwaysHiddenFrame: CGRect?, alwaysHiddenEnabled: Bool,
                                       previousSections: [String: MenuBarSectionID], screenMinX: CGFloat) -> MenuBarSectionID {
        let isOffScreen = !raw.isOnScreen || raw.frame.maxX < screenMinX
        guard let hiddenFrame else {
            guard isOffScreen, let prev = previousSections[itemID] else { return .visible }
            return (prev == .alwaysHidden && !alwaysHiddenEnabled) ? .hidden : prev
        }
        if raw.frame.midX >= hiddenFrame.maxX - 1 { return .visible }
        guard alwaysHiddenEnabled else { return .hidden }
        guard let ah = alwaysHiddenFrame else {
            if isOffScreen, let prev = previousSections[itemID], prev != .visible { return prev }
            return .hidden
        }
        let ahCollapsed = ah.width >= collapsedWidthThreshold
        if raw.frame.midX <= ah.minX + 1 || (ahCollapsed && raw.frame.maxX <= ah.minX + orderTolerance) {
            return .alwaysHidden
        }
        if isOffScreen, ahCollapsed, raw.frame.midX < ah.maxX - 1, let prev = previousSections[itemID], prev != .visible {
            return prev
        }
        return .hidden
    }

    private static func sectionTargetPoint(section: MenuBarSectionID, atStart: Bool, layout: MenuBarLayoutState,
                                           hiddenSep: CGRect?, alwaysHiddenSep: CGRect?) -> CGPoint? {
        func rightOfSep(_ sep: CGRect, first: MenuBarItemSnapshot?) -> CGPoint {
            guard let first else { return CGPoint(x: sep.maxX + 4, y: sep.midY) }
            let x = max(sep.maxX + 1, min(sep.maxX + 2, (sep.maxX + first.frame.midX) / 2))
            return CGPoint(x: x, y: first.frame.midY)
        }
        func leftOfSep(_ sep: CGRect, last: MenuBarItemSnapshot?) -> CGPoint {
            guard let last else { return CGPoint(x: sep.minX - 4, y: sep.midY) }
            let x = min(sep.minX - 1, max(sep.minX - 2, (last.frame.midX + sep.minX) / 2))
            return CGPoint(x: x, y: last.frame.midY)
        }
        switch (section, atStart) {
        case (.visible, true):
            if let hiddenSep { return rightOfSep(hiddenSep, first: layout.visible.first) }
            return layout.visible.first.map { CGPoint(x: $0.frame.minX, y: $0.frame.midY) }
        case (.visible, false):
            if let last = layout.visible.last(where: \.isMovable) { return CGPoint(x: last.frame.maxX, y: last.frame.midY) }
            if let first = layout.visible.first { return CGPoint(x: first.frame.minX, y: first.frame.midY) }
            return hiddenSep.map { CGPoint(x: $0.maxX + 4, y: $0.midY) }
        case (.hidden, true):
            if let ah = alwaysHiddenSep {
                if layout.hidden.isEmpty, let h = hiddenSep, ah.maxX < h.minX {
                    return CGPoint(x: (ah.maxX + h.minX) / 2, y: h.midY)
                }
                return rightOfSep(ah, first: layout.hidden.first)
            }
            if let first = layout.hidden.first { return CGPoint(x: first.frame.minX, y: first.frame.midY) }
            return hiddenSep.map { CGPoint(x: $0.minX - 4, y: $0.midY) }
        case (.hidden, false):
            if let h = hiddenSep {
                if layout.hidden.isEmpty, let ah = alwaysHiddenSep, ah.maxX < h.minX {
                    return CGPoint(x: (ah.maxX + h.minX) / 2, y: h.midY)
                }
                return leftOfSep(h, last: layout.hidden.last)
            }
            return layout.hidden.last.map { CGPoint(x: $0.frame.maxX, y: $0.frame.midY) }
        case (.alwaysHidden, true):
            if let first = layout.alwaysHidden.first { return CGPoint(x: first.frame.minX, y: first.frame.midY) }
            return alwaysHiddenSep.map { CGPoint(x: $0.minX - 4, y: $0.midY) }
        case (.alwaysHidden, false):
            if let ah = alwaysHiddenSep { return leftOfSep(ah, last: layout.alwaysHidden.last) }
            return layout.alwaysHidden.last.map { CGPoint(x: $0.frame.maxX, y: $0.frame.midY) }
        }
    }

    private static func foldForSearch(_ string: String) -> String {
        string.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func isSeparatorChar(_ c: Character) -> Bool {
        c.isWhitespace || c == "-" || c == "_" || c == "." || c == "/"
    }

    private static func scoreCandidate(_ rawCandidate: String, query: String) -> Int? {
        let candidate = foldForSearch(rawCandidate)
        guard !candidate.isEmpty else { return nil }
        if candidate == query { return 1_000 }
        if candidate.hasPrefix(query) { return 800 - min(100, max(0, candidate.count - query.count)) }
        for (i, token) in wordBoundaryTokens(from: rawCandidate).enumerated() where token.hasPrefix(query) {
            return 650 - min(80, i * 12) - min(60, max(0, token.count - query.count))
        }
        if let range = candidate.range(of: query) {
            return 500 - min(120, candidate.distance(from: candidate.startIndex, to: range.lowerBound) * 4)
        }
        let candChars = Array(candidate), rawChars = Array(rawCandidate.trimmingCharacters(in: .whitespacesAndNewlines)), qChars = Array(query)
        var qi = 0, lastIdx: Int?, score = 200
        for (ci, ch) in candChars.enumerated() where qi < qChars.count {
            guard ch == qChars[qi] else { continue }
            if ci == 0 { score += 25 }
            else if isSeparatorChar(candChars[ci - 1]) || (ci < rawChars.count && rawChars[ci].isUppercase && rawChars[ci - 1].isLowercase) { score += 20 }
            if let prev = lastIdx {
                let gap = ci - prev - 1
                score += gap == 0 ? 15 : -min(20, gap * 2)
            } else {
                score -= min(30, ci)
            }
            lastIdx = ci
            qi += 1
        }
        return qi == qChars.count ? max(1, score) : nil
    }

    private static func wordBoundaryTokens(from raw: String) -> [String] {
        let chars = Array(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        var tokens: [String] = [], current = ""
        for (i, ch) in chars.enumerated() {
            if isSeparatorChar(ch) {
                if !current.isEmpty { tokens.append(foldForSearch(current)); current.removeAll(keepingCapacity: true) }
                continue
            }
            if i > 0, ch.isUppercase, chars[i - 1].isLowercase, !current.isEmpty {
                tokens.append(foldForSearch(current)); current.removeAll(keepingCapacity: true)
            }
            current.append(ch)
        }
        if !current.isEmpty { tokens.append(foldForSearch(current)) }
        return tokens
    }

    /// Restores global menu bar spacing only when this app wrote it, leaving a user's
    /// own pre-existing `NSStatusItemSpacing` customization untouched.
    @discardableResult
    static func restoreSystemSpacingIfManaged(in defaults: UserDefaults, reset: () -> Void) -> Bool {
        guard defaults.bool(forKey: DefaultsKey.menuBarSpacingManagedByApp) else { return false }
        reset()
        defaults.set(false, forKey: DefaultsKey.menuBarSpacingManagedByApp)
        return true
    }
}
