// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

// MARK: - Configuration & Domain Enums

/// Logical horizontal partition of the macOS menu bar managed by Vorssaint.
enum MenuBarSectionID: String, CaseIterable, Codable, Hashable, Sendable {
    /// Items kept visible to the right of the hidden separator.
    case visible
    /// Items tucked to the left of the hidden separator when collapsed.
    case hidden
    /// Items tucked to the left of the always-hidden separator.
    case alwaysHidden
}

/// Vorssaint's own `NSStatusItem` roles that anchor section boundaries and the toggle button.
enum MenuBarControlRole: String, CaseIterable, Codable, Hashable, Sendable {
    case toggle
    case hiddenSeparator
    case alwaysHiddenSeparator

    /// Stable `NSStatusItem.autosaveName` persisted by AppKit.
    var autosaveName: String {
        switch self {
        case .toggle:
            return "VorssaintMenuBarManager.toggle"
        case .hiddenSeparator:
            return "VorssaintMenuBarManager.hiddenSeparator"
        case .alwaysHiddenSeparator:
            return "VorssaintMenuBarManager.alwaysHiddenSeparator"
        }
    }

    /// `UserDefaults` key AppKit uses to store the status item's preferred offset from the right edge.
    var preferredPositionKey: String {
        "NSStatusItem Preferred Position \(autosaveName)"
    }

    /// Initial right-edge offset written before AppKit creates the status items so they
    /// start in valid left-to-right order (`alwaysHiddenSeparator` < `hiddenSeparator` < `toggle`).
    var defaultPreferredPosition: Double {
        switch self {
        case .toggle:
            return 95
        case .hiddenSeparator:
            return 260
        case .alwaysHiddenSeparator:
            return 460
        }
    }
}

/// Icon style shown on the menu bar toggle control.
enum MenuBarToggleIconStyle: String, CaseIterable, Codable, Hashable, Sendable {
    case chevron
    case dots
    case dot
    case lines
    case snowflake
    case eye

    /// Returns a macOS 14+ SF Symbol name reflecting whether hidden items are currently expanded.
    func symbolName(expanded: Bool) -> String {
        switch self {
        case .chevron:
            return expanded ? "chevron.right" : "chevron.left"
        case .dots:
            return "ellipsis.circle"
        case .dot:
            return expanded ? "circle.fill" : "circle"
        case .lines:
            return "line.3.horizontal.decrease"
        case .snowflake:
            return "snowflake"
        case .eye:
            return expanded ? "eye" : "eye.slash"
        }
    }
}

/// Policy controlling when hidden items are revealed in a floating bar below the menu bar
/// instead of expanding inline inside the menu bar.
enum MenuBarSecondaryBarMode: String, CaseIterable, Codable, Hashable, Sendable {
    /// Use the secondary bar on notched displays and inline expansion on non-notched displays.
    case automatic
    /// Always use the floating secondary bar.
    case always
    /// Never use the floating secondary bar; always expand inline.
    case never
}

/// Policy controlling how expanded hidden items automatically collapse again.
enum MenuBarRehideStrategy: String, CaseIterable, Codable, Hashable, Sendable {
    /// Collapse when the user clicks outside the menu bar or activates another app.
    case smart
    /// Collapse after a fixed inactivity delay.
    case timed
    /// Stay expanded until the user toggles again.
    case manual
}

// MARK: - Item & Layout Models

/// Raw window metadata captured from the Window Server for a single menu bar status item.
struct MenuBarRawWindow: Hashable, Sendable {
    let windowID: CGWindowID
    let ownerPID: pid_t
    let ownerName: String
    let bundleIdentifier: String?
    let title: String?
    let frame: CGRect
    let isOnScreen: Bool

    init(
        windowID: CGWindowID,
        ownerPID: pid_t,
        ownerName: String,
        bundleIdentifier: String? = nil,
        title: String? = nil,
        frame: CGRect,
        isOnScreen: Bool = true
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.frame = frame
        self.isOnScreen = isOnScreen
    }
}

/// Classified snapshot of a menu bar item at a point in time.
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

    init(
        id: String,
        windowID: CGWindowID,
        ownerPID: pid_t,
        ownerName: String,
        bundleIdentifier: String?,
        title: String?,
        frame: CGRect,
        isOnScreen: Bool,
        isMovable: Bool,
        section: MenuBarSectionID
    ) {
        self.id = id
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.ownerName = ownerName
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.frame = frame
        self.isOnScreen = isOnScreen
        self.isMovable = isMovable
        self.section = section
    }

    /// Clean human-readable label for the item, handling Control Center sub-items and
    /// falling back gracefully when `title` is absent or duplicates `ownerName`.
    var displayName: String {
        let trimmedOwner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let meaningfulTitle = MenuBarManagerSupport.meaningfulTitle(title)

        if MenuBarManagerSupport.isControlCenterOwner(bundleIdentifier: bundleIdentifier, ownerName: trimmedOwner) {
            if let mapped = MenuBarManagerSupport.humanControlCenterTitle(meaningfulTitle) {
                return mapped
            }
            if let meaningfulTitle {
                return meaningfulTitle
            }
            return trimmedOwner.isEmpty ? "Control Center" : trimmedOwner
        }

        if MenuBarManagerSupport.isSystemUIServerOwner(bundleIdentifier: bundleIdentifier, ownerName: trimmedOwner) {
            if let mapped = MenuBarManagerSupport.humanSystemUIServerTitle(meaningfulTitle) {
                return mapped
            }
            if let meaningfulTitle {
                return meaningfulTitle
            }
            return trimmedOwner.isEmpty ? "SystemUIServer" : trimmedOwner
        }

        if !trimmedOwner.isEmpty {
            return trimmedOwner
        }
        if let meaningfulTitle {
            return meaningfulTitle
        }
        if let bundleLast = bundleIdentifier?
            .split(separator: ".")
            .last
            .map(String.init),
            !bundleLast.isEmpty
        {
            return bundleLast
        }
        return "Menu Bar Item"
    }

    /// Optional secondary detail shown when the item has a meaningful title distinct from
    /// `displayName` (or the owning system host for Control Center / SystemUIServer items).
    var subtitle: String? {
        let trimmedOwner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let meaningfulTitle = MenuBarManagerSupport.meaningfulTitle(title)
        let primary = displayName

        if MenuBarManagerSupport.isControlCenterOwner(bundleIdentifier: bundleIdentifier, ownerName: trimmedOwner) {
            let host = trimmedOwner.isEmpty ? "Control Center" : trimmedOwner
            if primary.caseInsensitiveCompare(host) != .orderedSame {
                return host
            }
            return nil
        }

        if MenuBarManagerSupport.isSystemUIServerOwner(bundleIdentifier: bundleIdentifier, ownerName: trimmedOwner) {
            let host = trimmedOwner.isEmpty ? "SystemUIServer" : trimmedOwner
            if primary.caseInsensitiveCompare(host) != .orderedSame,
               primary.caseInsensitiveCompare("Siri") != .orderedSame
            {
                return host
            }
            return nil
        }

        guard let meaningfulTitle else { return nil }
        if meaningfulTitle.caseInsensitiveCompare(primary) == .orderedSame {
            return nil
        }
        return meaningfulTitle
    }
}

/// Target location for moving a menu bar item via synthetic `Cmd+Drag`.
enum MenuBarMoveDestination: Equatable, Hashable, Sendable {
    case leftOf(itemID: String)
    case rightOf(itemID: String)
    /// Move into `section`; `atStart: true` targets the left edge, `false` the right edge.
    case intoSection(MenuBarSectionID, atStart: Bool)
}

/// Recorded move operation supporting deterministic undo/redo.
struct MenuBarMoveRecord: Equatable, Hashable, Sendable {
    let itemID: String
    let previousSection: MenuBarSectionID
    /// Item immediately to the right in `previousSection` before the move, or `nil` if rightmost.
    let previousRightNeighborID: String?
    /// Item immediately to the left in `previousSection` before the move, or `nil` if leftmost.
    let previousLeftNeighborID: String?
    let appliedDestination: MenuBarMoveDestination

    /// Best destination to restore the item back to its original slot.
    var inverseDestination: MenuBarMoveDestination {
        if let rightNeighborID = previousRightNeighborID {
            return .leftOf(itemID: rightNeighborID)
        }
        if let leftNeighborID = previousLeftNeighborID {
            return .rightOf(itemID: leftNeighborID)
        }
        return .intoSection(previousSection, atStart: false)
    }
}

/// Classified snapshot of all menu bar sections sorted left-to-right.
struct MenuBarLayoutState: Equatable, Sendable {
    let visible: [MenuBarItemSnapshot]
    let hidden: [MenuBarItemSnapshot]
    let alwaysHidden: [MenuBarItemSnapshot]
    let controlOrderValid: Bool

    static let empty = MenuBarLayoutState(
        visible: [],
        hidden: [],
        alwaysHidden: [],
        controlOrderValid: true
    )

    /// All classified items ordered left-to-right across sections.
    var allItems: [MenuBarItemSnapshot] {
        alwaysHidden + hidden + visible
    }

    /// Returns the left-to-right items belonging to `section`.
    func items(in section: MenuBarSectionID) -> [MenuBarItemSnapshot] {
        switch section {
        case .visible:
            return visible
        case .hidden:
            return hidden
        case .alwaysHidden:
            return alwaysHidden
        }
    }

    /// Finds an item by its stable identifier across all sections.
    func item(withID id: String) -> MenuBarItemSnapshot? {
        allItems.first { $0.id == id }
    }

    /// Returns the section containing `id`, if present.
    func section(forItemID id: String) -> MenuBarSectionID? {
        if visible.contains(where: { $0.id == id }) { return .visible }
        if hidden.contains(where: { $0.id == id }) { return .hidden }
        if alwaysHidden.contains(where: { $0.id == id }) { return .alwaysHidden }
        return nil
    }

    /// Returns the immediate left and right neighbors of `itemID` within its own section.
    func neighbors(of itemID: String) -> (left: MenuBarItemSnapshot?, right: MenuBarItemSnapshot?) {
        guard let sectionID = section(forItemID: itemID) else {
            return (nil, nil)
        }
        let sectionItems = items(in: sectionID)
        guard let index = sectionItems.firstIndex(where: { $0.id == itemID }) else {
            return (nil, nil)
        }
        let left = index > 0 ? sectionItems[index - 1] : nil
        let right = index + 1 < sectionItems.count ? sectionItems[index + 1] : nil
        return (left, right)
    }
}

// MARK: - Undo / Redo History

/// Bounded undo/redo stack for menu bar item rearrangements.
struct MenuBarMoveHistory: Equatable, Sendable {
    let maxDepth: Int
    private(set) var undoStack: [MenuBarMoveRecord] = []
    private(set) var redoStack: [MenuBarMoveRecord] = []

    init(maxDepth: Int = 30) {
        self.maxDepth = max(1, maxDepth)
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    /// Records a newly applied move, discarding any redo branch and enforcing `maxDepth`.
    mutating func record(_ entry: MenuBarMoveRecord) {
        redoStack.removeAll()
        undoStack.append(entry)
        trimUndoStackIfNeeded()
    }

    /// Pops the most recent move for undo and pushes it onto the redo stack.
    mutating func popUndo() -> MenuBarMoveRecord? {
        guard let entry = undoStack.popLast() else { return nil }
        redoStack.append(entry)
        return entry
    }

    /// Pops the most recently undone move for redo and pushes it back onto the undo stack.
    mutating func popRedo() -> MenuBarMoveRecord? {
        guard let entry = redoStack.popLast() else { return nil }
        undoStack.append(entry)
        trimUndoStackIfNeeded()
        return entry
    }

    /// Empties both undo and redo stacks.
    mutating func clear() {
        undoStack.removeAll()
        redoStack.removeAll()
    }

    private mutating func trimUndoStackIfNeeded() {
        if undoStack.count > maxDepth {
            undoStack.removeFirst(undoStack.count - maxDepth)
        }
    }
}

// MARK: - Pure Logic Support

enum MenuBarManagerSupport {
    // MARK: Constants

    static let collapsedSeparatorLength: CGFloat = 10_000
    static let expandedSeparatorLength: CGFloat = 18
    static let toggleItemLength: CGFloat = 24
    /// Custom `CGEventField.eventSourceUserData` tag ("VSMB") marking synthetic drag events.
    static let syntheticEventTag: Int64 = 0x5653_4D42

    static let minRehideDelay: Double = 2
    static let maxRehideDelay: Double = 30
    static let defaultRehideDelay: Double = 5

    static let minHoverDelay: Double = 0.05
    static let maxHoverDelay: Double = 1.0
    static let defaultHoverDelay: Double = 0.2

    static let minItemSpacing: Int = 0
    static let maxItemSpacing: Int = 24

    private static let collapsedWidthThreshold: CGFloat = 2_000
    private static let orderTolerance: CGFloat = 2
    private static let secondaryBarTopGap: CGFloat = 6
    private static let secondaryBarHorizontalMargin: CGFloat = 8

    // MARK: System Item Classification

    /// Returns `true` for macOS system items that WindowServer refuses to reorder via `Cmd+Drag`.
    /// Movable Control Center modules (Wi-Fi, Bluetooth, Battery, Sound, Focus, Now Playing, etc.)
    /// return `false`.
    static func isImmovableSystemItem(
        bundleIdentifier: String?,
        ownerName: String,
        title: String?
    ) -> Bool {
        let bundle = bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let owner = ownerName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let normalizedTitle = title?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        // Window Server itself cannot be moved.
        if owner == "window server" || owner == "windowserver" {
            return true
        }

        // Siri status item.
        if bundle == "com.apple.siri"
            || bundle == "com.apple.siri.agent"
            || owner == "siri"
            || normalizedTitle == "siri"
        {
            return true
        }

        // Legacy clock bundle or screen-recording indicator host.
        if bundle == "com.apple.menuextra.clock" || bundle == "com.apple.screencaptureui" {
            return true
        }

        // Dedicated system status / privacy indicator process.
        if owner == "systemstatus" {
            return true
        }

        // Control Center button & privacy/recording indicators regardless of bundle presence.
        if let normalizedTitle {
            if normalizedTitle == "bentobox" || normalizedTitle.hasPrefix("bentobox-") {
                return true
            }
            if normalizedTitle == "audiovideomodule"
                || normalizedTitle.hasPrefix("audiovideomodule")
                || normalizedTitle == "systemstatus"
                || normalizedTitle.hasPrefix("systemstatus")
                || normalizedTitle == "privacyindicator"
                || normalizedTitle.hasPrefix("privacyindicator")
            {
                return true
            }
        }

        // Control Center Clock is anchored at the far right edge and cannot be dragged.
        if isControlCenterOwner(bundleIdentifier: bundleIdentifier, ownerName: ownerName) {
            if normalizedTitle == "clock" {
                return true
            }
        }

        return false
    }

    /// Generates a deterministic, refresh-stable identifier for a menu bar item.
    static func stableItemID(
        bundleIdentifier: String?,
        ownerName: String,
        title: String?,
        occurrenceIndex: Int
    ) -> String {
        let trimmedBundle = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedOwner = ownerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let appKey: String
        if !trimmedBundle.isEmpty {
            appKey = trimmedBundle
        } else if !trimmedOwner.isEmpty {
            appKey = trimmedOwner
        } else {
            appKey = "unknown"
        }

        let titleKey = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if occurrenceIndex <= 0 {
            return "\(appKey)|\(titleKey)"
        }
        return "\(appKey)|\(titleKey)#\(occurrenceIndex)"
    }

    // MARK: Control Order & Section Classification

    /// Verifies that Vorssaint's control status items sit in valid left-to-right order:
    /// `alwaysHiddenSeparator` <= `hiddenSeparator` <= `toggle`.
    ///
    /// Handles both expanded (~18pt) and collapsed (~10,000pt) separator geometries: when a
    /// separator expands to `10_000` pt, its `maxX` remains anchored at its right edge while
    /// its `minX` extends far to the left, pushing items to its left further negative.
    static func validateControlOrder(
        toggleFrame: CGRect?,
        hiddenFrame: CGRect?,
        alwaysHiddenFrame: CGRect?,
        alwaysHiddenEnabled: Bool
    ) -> Bool {
        let validToggle = usableFrame(toggleFrame)
        let validHidden = usableFrame(hiddenFrame)
        let validAlwaysHidden = usableFrame(alwaysHiddenFrame)

        if let hidden = validHidden, let toggle = validToggle {
            if hidden.maxX > toggle.minX + orderTolerance {
                return false
            }
        }

        if alwaysHiddenEnabled, let alwaysHidden = validAlwaysHidden {
            if let hidden = validHidden {
                if alwaysHidden.maxX > hidden.minX + orderTolerance {
                    return false
                }
            } else if let toggle = validToggle {
                if alwaysHidden.maxX > toggle.minX + orderTolerance {
                    return false
                }
            }
        }

        return true
    }

    /// Classifies raw menu bar windows into `.visible`, `.hidden`, and `.alwaysHidden` sections,
    /// assigns deterministic stable IDs, and sorts each section left-to-right.
    static func classifyItems(
        _ rawWindows: [MenuBarRawWindow],
        hiddenSeparatorFrame: CGRect?,
        alwaysHiddenSeparatorFrame: CGRect?,
        alwaysHiddenEnabled: Bool,
        toggleFrame: CGRect?,
        previousSections: [String: MenuBarSectionID],
        screenMinX: CGFloat = 0
    ) -> MenuBarLayoutState {
        // Pre-sort deterministically by horizontal position so duplicate items from the same app
        // receive stable occurrence indices regardless of WindowServer listing order.
        let orderedRaw = rawWindows.sorted { lhs, rhs in
            if lhs.frame.minX != rhs.frame.minX {
                return lhs.frame.minX < rhs.frame.minX
            }
            if lhs.ownerPID != rhs.ownerPID {
                return lhs.ownerPID < rhs.ownerPID
            }
            return lhs.windowID < rhs.windowID
        }

        let validHidden = usableFrame(hiddenSeparatorFrame)
        let validAlwaysHidden = usableFrame(alwaysHiddenSeparatorFrame)

        var occurrenceCounts: [String: Int] = [:]
        var visible: [MenuBarItemSnapshot] = []
        var hidden: [MenuBarItemSnapshot] = []
        var alwaysHidden: [MenuBarItemSnapshot] = []

        for raw in orderedRaw {
            let baseKey = stableItemID(
                bundleIdentifier: raw.bundleIdentifier,
                ownerName: raw.ownerName,
                title: raw.title,
                occurrenceIndex: 0
            )
            let occurrenceIndex = occurrenceCounts[baseKey, default: 0]
            occurrenceCounts[baseKey] = occurrenceIndex + 1

            let id = stableItemID(
                bundleIdentifier: raw.bundleIdentifier,
                ownerName: raw.ownerName,
                title: raw.title,
                occurrenceIndex: occurrenceIndex
            )

            let section = resolveSection(
                for: raw,
                itemID: id,
                hiddenFrame: validHidden,
                alwaysHiddenFrame: validAlwaysHidden,
                alwaysHiddenEnabled: alwaysHiddenEnabled,
                previousSections: previousSections,
                screenMinX: screenMinX
            )

            let snapshot = MenuBarItemSnapshot(
                id: id,
                windowID: raw.windowID,
                ownerPID: raw.ownerPID,
                ownerName: raw.ownerName,
                bundleIdentifier: raw.bundleIdentifier,
                title: raw.title,
                frame: raw.frame,
                isOnScreen: raw.isOnScreen,
                isMovable: !isImmovableSystemItem(
                    bundleIdentifier: raw.bundleIdentifier,
                    ownerName: raw.ownerName,
                    title: raw.title
                ),
                section: section
            )

            switch section {
            case .visible:
                visible.append(snapshot)
            case .hidden:
                hidden.append(snapshot)
            case .alwaysHidden:
                alwaysHidden.append(snapshot)
            }
        }

        let sortLeftToRight: (MenuBarItemSnapshot, MenuBarItemSnapshot) -> Bool = { lhs, rhs in
            if lhs.frame.minX != rhs.frame.minX {
                return lhs.frame.minX < rhs.frame.minX
            }
            return lhs.id < rhs.id
        }

        visible.sort(by: sortLeftToRight)
        hidden.sort(by: sortLeftToRight)
        alwaysHidden.sort(by: sortLeftToRight)

        let controlOrderValid = validateControlOrder(
            toggleFrame: toggleFrame,
            hiddenFrame: hiddenSeparatorFrame,
            alwaysHiddenFrame: alwaysHiddenSeparatorFrame,
            alwaysHiddenEnabled: alwaysHiddenEnabled
        )

        return MenuBarLayoutState(
            visible: visible,
            hidden: hidden,
            alwaysHidden: alwaysHidden,
            controlOrderValid: controlOrderValid
        )
    }

    // MARK: Secondary Bar Geometry

    /// Returns whether hidden items should be displayed in the floating secondary bar.
    static func shouldUseSecondaryBar(mode: MenuBarSecondaryBarMode, hasNotch: Bool) -> Bool {
        switch mode {
        case .automatic:
            return hasNotch
        case .always:
            return true
        case .never:
            return false
        }
    }

    /// Computes the secondary bar frame in **AppKit bottom-left screen coordinates**.
    ///
    /// Places the bar 6 pt below the menu bar (and below any notch), horizontally centered on
    /// `anchorMidX`, and clamped inside `visibleFrame` with an 8 pt horizontal margin so it never
    /// clips off-screen.
    static func secondaryBarFrame(
        contentSize: CGSize,
        anchorMidX: CGFloat,
        screenFrame: CGRect,
        visibleFrame: CGRect,
        menuBarHeight: CGFloat,
        notchRect: CGRect?
    ) -> CGRect {
        let width = max(0, contentSize.width)
        let height = max(0, contentSize.height)

        let menuBarBottomY = screenFrame.maxY - max(0, menuBarHeight)
        let topBoundaryY: CGFloat
        if let notchRect, !notchRect.isEmpty {
            topBoundaryY = min(menuBarBottomY, notchRect.minY)
        } else {
            topBoundaryY = menuBarBottomY
        }

        let idealOriginY = topBoundaryY - secondaryBarTopGap - height
        let originY = max(visibleFrame.minY + secondaryBarHorizontalMargin, idealOriginY)

        let minX = visibleFrame.minX + secondaryBarHorizontalMargin
        let maxX = visibleFrame.maxX - secondaryBarHorizontalMargin - width
        let idealOriginX = anchorMidX - width / 2
        let originX: CGFloat
        if maxX >= minX {
            originX = min(max(idealOriginX, minX), maxX)
        } else {
            originX = visibleFrame.midX - width / 2
        }

        return CGRect(x: originX, y: originY, width: width, height: height)
    }

    // MARK: Move Target Geometry

    /// Computes the **CoreGraphics top-left** drop coordinate for a synthetic `Cmd+Drag`
    /// targeting `destination`.
    static func moveTargetPoint(
        for destination: MenuBarMoveDestination,
        layout: MenuBarLayoutState,
        hiddenSeparatorFrame: CGRect?,
        alwaysHiddenSeparatorFrame: CGRect?
    ) -> CGPoint? {
        let validHidden = usableFrame(hiddenSeparatorFrame)
        let validAlwaysHidden = usableFrame(alwaysHiddenSeparatorFrame)

        switch destination {
        case .leftOf(let itemID):
            guard let target = layout.item(withID: itemID), !target.frame.isNull else {
                return nil
            }
            return CGPoint(x: target.frame.minX, y: target.frame.midY)

        case .rightOf(let itemID):
            guard let target = layout.item(withID: itemID), !target.frame.isNull else {
                return nil
            }
            return CGPoint(x: target.frame.maxX, y: target.frame.midY)

        case .intoSection(let section, let atStart):
            return sectionTargetPoint(
                section: section,
                atStart: atStart,
                layout: layout,
                hiddenSep: validHidden,
                alwaysHiddenSep: validAlwaysHidden
            )
        }
    }

    // MARK: Search & Ranking

    /// Scores `item` against `query` using case- and diacritic-insensitive prefix, word-boundary,
    /// substring, and fuzzy subsequence matching. Higher scores indicate stronger matches; returns
    /// `nil` when the item does not match.
    static func searchScore(query: String, item: MenuBarItemSnapshot) -> Int? {
        let normalizedQuery = foldForSearch(query)
        if normalizedQuery.isEmpty {
            return 0
        }

        var candidates: [(text: String, weight: Int)] = [
            (item.displayName, 40)
        ]
        if let subtitle = item.subtitle {
            candidates.append((subtitle, 20))
        }
        if item.ownerName.caseInsensitiveCompare(item.displayName) != .orderedSame {
            candidates.append((item.ownerName, 20))
        }
        if let rawTitle = meaningfulTitle(item.title) {
            candidates.append((rawTitle, 10))
        }
        if let bundleID = item.bundleIdentifier, !bundleID.isEmpty {
            candidates.append((bundleID, 0))
        }

        var bestScore: Int?
        for (text, weight) in candidates {
            guard let fieldScore = scoreCandidate(text, query: normalizedQuery) else { continue }
            let weighted = fieldScore + weight
            if let current = bestScore {
                if weighted > current { bestScore = weighted }
            } else {
                bestScore = weighted
            }
        }
        return bestScore
    }

    /// Filters `items` to those matching `query` and ranks them from strongest to weakest match.
    /// An empty or whitespace-only query returns `items` unchanged.
    static func filterAndRank(
        items: [MenuBarItemSnapshot],
        query: String
    ) -> [MenuBarItemSnapshot] {
        let normalizedQuery = foldForSearch(query)
        if normalizedQuery.isEmpty {
            return items
        }

        return items
            .compactMap { item -> (item: MenuBarItemSnapshot, score: Int)? in
                guard let score = searchScore(query: normalizedQuery, item: item) else {
                    return nil
                }
                return (item, score)
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score {
                    return lhs.score > rhs.score
                }
                let nameOrder = lhs.item.displayName.localizedCaseInsensitiveCompare(rhs.item.displayName)
                if nameOrder != .orderedSame {
                    return nameOrder == .orderedAscending
                }
                return lhs.item.id < rhs.item.id
            }
            .map(\.item)
    }

    // MARK: Conflict Detection

    /// Detects a known third-party menu bar manager among `runningBundleIDs` and returns its
    /// display name, or `nil` when none is running.
    static func detectConflictingManager(runningBundleIDs: [String]) -> String? {
        for rawBundleID in runningBundleIDs {
            let normalized = rawBundleID
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            switch normalized {
            case "com.jordanbaird.ice":
                return "Ice"
            case "com.stonerl.thaw", "com.thaw-app.thaw":
                return "Thaw"
            case "com.surteesstudios.bartender":
                return "Bartender"
            case "com.dwarvesv.minimalbar":
                return "Hidden Bar"
            case "com.mortenjust.dozer":
                return "Dozer"
            default:
                if normalized.hasPrefix("com.surteesstudios.bartender") {
                    return "Bartender"
                }
            }
        }
        return nil
    }

    // MARK: Preference Clamping

    static func clampRehideDelay(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return defaultRehideDelay }
        return min(max(seconds, minRehideDelay), maxRehideDelay)
    }

    static func clampHoverDelay(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return defaultHoverDelay }
        return min(max(seconds, minHoverDelay), maxHoverDelay)
    }

    static func clampItemSpacing(_ spacing: Int) -> Int {
        min(max(spacing, minItemSpacing), maxItemSpacing)
    }

    // MARK: Empty Menu Bar Hover Hit-Testing

    /// Pure geometry check (in **CoreGraphics top-left** coordinates) testing whether `pointCG`
    /// lies in empty menu bar space — inside the menu bar strip, to the right of the active app's
    /// menus, outside the display notch, and not over any occupied status item frame.
    static func isPointInEmptyMenuBarSpace(
        _ pointCG: CGPoint,
        screenCGFrame: CGRect,
        menuBarHeight: CGFloat,
        occupiedItemFrames: [CGRect],
        leftMenuMaxX: CGFloat,
        notchRectCG: CGRect?
    ) -> Bool {
        guard menuBarHeight > 0, !screenCGFrame.isEmpty else {
            return false
        }

        let menuBarRect = CGRect(
            x: screenCGFrame.minX,
            y: screenCGFrame.minY,
            width: screenCGFrame.width,
            height: menuBarHeight
        )
        guard menuBarRect.contains(pointCG) else {
            return false
        }

        if pointCG.x <= leftMenuMaxX {
            return false
        }

        if let notchRectCG, !notchRectCG.isEmpty, notchRectCG.contains(pointCG) {
            return false
        }

        for frame in occupiedItemFrames where !frame.isEmpty {
            if frame.contains(pointCG) {
                return false
            }
        }

        return true
    }

    // MARK: Internal Helpers

    private static func usableFrame(_ frame: CGRect?) -> CGRect? {
        guard let frame, !frame.isNull, frame.width > 0 else { return nil }
        return frame
    }

    private static func resolveSection(
        for raw: MenuBarRawWindow,
        itemID: String,
        hiddenFrame: CGRect?,
        alwaysHiddenFrame: CGRect?,
        alwaysHiddenEnabled: Bool,
        previousSections: [String: MenuBarSectionID],
        screenMinX: CGFloat = 0
    ) -> MenuBarSectionID {
        let isOffScreen = !raw.isOnScreen || raw.frame.maxX < screenMinX

        guard let hiddenFrame else {
            if isOffScreen, let previous = previousSections[itemID] {
                if previous == .alwaysHidden && !alwaysHiddenEnabled {
                    return .hidden
                }
                return previous
            }
            return .visible
        }

        if raw.frame.midX >= hiddenFrame.maxX - 1 {
            return .visible
        }

        guard alwaysHiddenEnabled else {
            return .hidden
        }

        guard let ahFrame = alwaysHiddenFrame else {
            if isOffScreen,
               let previous = previousSections[itemID],
               previous == .hidden || previous == .alwaysHidden
            {
                return previous
            }
            return .hidden
        }

        let isAlwaysHiddenCollapsed = ahFrame.width >= collapsedWidthThreshold
        if raw.frame.midX <= ahFrame.minX + 1
            || (isAlwaysHiddenCollapsed && raw.frame.maxX <= ahFrame.minX + orderTolerance)
        {
            return .alwaysHidden
        }

        // When both separators are collapsed, off-screen item coordinates can occasionally clamp
        // into the collapsed always-hidden separator span; preserve prior section if known.
        if isOffScreen,
           isAlwaysHiddenCollapsed,
           raw.frame.midX < ahFrame.maxX - 1,
           let previous = previousSections[itemID],
           previous == .hidden || previous == .alwaysHidden
        {
            return previous
        }

        return .hidden
    }

    private static func sectionTargetPoint(
        section: MenuBarSectionID,
        atStart: Bool,
        layout: MenuBarLayoutState,
        hiddenSep: CGRect?,
        alwaysHiddenSep: CGRect?
    ) -> CGPoint? {
        switch (section, atStart) {
        case (.visible, true):
            if let hiddenSep {
                if let first = layout.visible.first {
                    let candidateX = min(hiddenSep.maxX + 2, (hiddenSep.maxX + first.frame.midX) / 2)
                    return CGPoint(x: max(hiddenSep.maxX + 1, candidateX), y: first.frame.midY)
                }
                return CGPoint(x: hiddenSep.maxX + 4, y: hiddenSep.midY)
            }
            if let first = layout.visible.first {
                return CGPoint(x: first.frame.minX, y: first.frame.midY)
            }
            return nil

        case (.visible, false):
            if let lastMovable = layout.visible.last(where: \.isMovable) {
                return CGPoint(x: lastMovable.frame.maxX, y: lastMovable.frame.midY)
            }
            if let firstVisible = layout.visible.first {
                return CGPoint(x: firstVisible.frame.minX, y: firstVisible.frame.midY)
            }
            if let hiddenSep {
                return CGPoint(x: hiddenSep.maxX + 4, y: hiddenSep.midY)
            }
            return nil

        case (.hidden, true):
            if let ahSep = alwaysHiddenSep {
                if let first = layout.hidden.first {
                    let candidateX = min(ahSep.maxX + 2, (ahSep.maxX + first.frame.midX) / 2)
                    return CGPoint(x: max(ahSep.maxX + 1, candidateX), y: first.frame.midY)
                }
                if let hiddenSep, ahSep.maxX < hiddenSep.minX {
                    return CGPoint(x: (ahSep.maxX + hiddenSep.minX) / 2, y: hiddenSep.midY)
                }
                return CGPoint(x: ahSep.maxX + 4, y: ahSep.midY)
            }
            if let first = layout.hidden.first {
                return CGPoint(x: first.frame.minX, y: first.frame.midY)
            }
            if let hiddenSep {
                return CGPoint(x: hiddenSep.minX - 4, y: hiddenSep.midY)
            }
            return nil

        case (.hidden, false):
            if let hiddenSep {
                if let last = layout.hidden.last {
                    let candidateX = max(hiddenSep.minX - 2, (last.frame.midX + hiddenSep.minX) / 2)
                    return CGPoint(x: min(hiddenSep.minX - 1, candidateX), y: last.frame.midY)
                }
                if let ahSep = alwaysHiddenSep, ahSep.maxX < hiddenSep.minX {
                    return CGPoint(x: (ahSep.maxX + hiddenSep.minX) / 2, y: hiddenSep.midY)
                }
                return CGPoint(x: hiddenSep.minX - 4, y: hiddenSep.midY)
            }
            if let last = layout.hidden.last {
                return CGPoint(x: last.frame.maxX, y: last.frame.midY)
            }
            return nil

        case (.alwaysHidden, true):
            if let first = layout.alwaysHidden.first {
                return CGPoint(x: first.frame.minX, y: first.frame.midY)
            }
            if let ahSep = alwaysHiddenSep {
                return CGPoint(x: ahSep.minX - 4, y: ahSep.midY)
            }
            return nil

        case (.alwaysHidden, false):
            if let ahSep = alwaysHiddenSep {
                if let last = layout.alwaysHidden.last {
                    let candidateX = max(ahSep.minX - 2, (last.frame.midX + ahSep.minX) / 2)
                    return CGPoint(x: min(ahSep.minX - 1, candidateX), y: last.frame.midY)
                }
                return CGPoint(x: ahSep.minX - 4, y: ahSep.midY)
            }
            if let last = layout.alwaysHidden.last {
                return CGPoint(x: last.frame.maxX, y: last.frame.midY)
            }
            return nil
        }
    }

    static func isControlCenterOwner(bundleIdentifier: String?, ownerName: String) -> Bool {
        if bundleIdentifier?.lowercased() == "com.apple.controlcenter" {
            return true
        }
        return ownerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "control center"
    }

    static func isSystemUIServerOwner(bundleIdentifier: String?, ownerName: String) -> Bool {
        if bundleIdentifier?.lowercased() == "com.apple.systemuiserver" {
            return true
        }
        return ownerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "systemuiserver"
    }

    /// Filters out empty or generic AppKit status item titles such as `"Item-0"`, `"Item-1"`,
    /// `"NSStatusItem"`, and `"StatusItem"`.
    static func meaningfulTitle(_ title: String?) -> String? {
        guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        let lower = trimmed.lowercased()
        if lower == "nsstatusitem" || lower == "statusitem" || lower == "window" {
            return nil
        }
        if lower.hasPrefix("item-") {
            let suffix = lower.dropFirst("item-".count)
            if !suffix.isEmpty, suffix.allSatisfy(\.isNumber) {
                return nil
            }
        }
        return trimmed
    }

    static func humanControlCenterTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let lower = title.lowercased()
        if lower == "bentobox" || lower.hasPrefix("bentobox-") {
            return "Control Center"
        }
        switch lower {
        case "wifi":
            return "Wi-Fi"
        case "bluetooth":
            return "Bluetooth"
        case "battery":
            return "Battery"
        case "sound":
            return "Sound"
        case "clock":
            return "Clock"
        case "focusmodes":
            return "Focus"
        case "nowplaying":
            return "Now Playing"
        case "display":
            return "Display"
        case "screenmirroring":
            return "Screen Mirroring"
        case "keyboardbrightness":
            return "Keyboard Brightness"
        case "userswitcher":
            return "Fast User Switching"
        case "accessibilityshortcuts":
            return "Accessibility Shortcuts"
        case "hearing":
            return "Hearing"
        case "audiovideomodule":
            return "Recording Indicator"
        default:
            return nil
        }
    }

    static func humanSystemUIServerTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let lower = title.lowercased()
        if lower == "siri" {
            return "Siri"
        }
        if lower.contains("timemachine") {
            return "Time Machine"
        }
        if lower.contains("vpn") {
            return "VPN"
        }
        return nil
    }

    private static func foldForSearch(_ string: String) -> String {
        string
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    private static func scoreCandidate(_ rawCandidate: String, query: String) -> Int? {
        let candidate = foldForSearch(rawCandidate)
        guard !candidate.isEmpty else { return nil }

        // 1. Exact match.
        if candidate == query {
            return 1_000
        }

        // 2. Prefix match.
        if candidate.hasPrefix(query) {
            let lengthPenalty = min(100, max(0, candidate.count - query.count))
            return 800 - lengthPenalty
        }

        // 3. Word-boundary prefix match (tokens split on whitespace, punctuation, or camelCase).
        let boundaryTokens = wordBoundaryTokens(from: rawCandidate)
        for (tokenIndex, token) in boundaryTokens.enumerated() {
            if token.hasPrefix(query) {
                let positionPenalty = min(80, tokenIndex * 12)
                let lengthPenalty = min(60, max(0, token.count - query.count))
                return 650 - positionPenalty - lengthPenalty
            }
        }

        // 4. Contiguous substring match.
        if let range = candidate.range(of: query) {
            let offset = candidate.distance(from: candidate.startIndex, to: range.lowerBound)
            let offsetPenalty = min(120, offset * 4)
            return 500 - offsetPenalty
        }

        // 5. Fuzzy subsequence match.
        let candidateChars = Array(candidate)
        let rawChars = Array(rawCandidate.trimmingCharacters(in: .whitespacesAndNewlines))
        let queryChars = Array(query)

        var queryIndex = 0
        var lastMatchIndex: Int?
        var score = 200

        for (candidateIndex, char) in candidateChars.enumerated() {
            guard queryIndex < queryChars.count else { break }
            if char == queryChars[queryIndex] {
                if candidateIndex == 0 {
                    score += 25
                } else if isWordBoundary(at: candidateIndex, in: rawChars, folded: candidateChars) {
                    score += 20
                }
                if let prev = lastMatchIndex {
                    let gap = candidateIndex - prev - 1
                    if gap == 0 {
                        score += 15
                    } else {
                        score -= min(20, gap * 2)
                    }
                } else {
                    score -= min(30, candidateIndex)
                }
                lastMatchIndex = candidateIndex
                queryIndex += 1
            }
        }

        guard queryIndex == queryChars.count else {
            return nil
        }

        return max(1, score)
    }

    private static func wordBoundaryTokens(from raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var tokens: [String] = []
        var current = ""
        let chars = Array(trimmed)

        for (index, char) in chars.enumerated() {
            if char.isWhitespace || char == "-" || char == "_" || char == "." || char == "/" {
                if !current.isEmpty {
                    tokens.append(foldForSearch(current))
                    current.removeAll(keepingCapacity: true)
                }
                continue
            }

            if index > 0, char.isUppercase, chars[index - 1].isLowercase, !current.isEmpty {
                tokens.append(foldForSearch(current))
                current.removeAll(keepingCapacity: true)
            }
            current.append(char)
        }

        if !current.isEmpty {
            tokens.append(foldForSearch(current))
        }
        return tokens
    }

    private static func isWordBoundary(
        at index: Int,
        in rawChars: [Character],
        folded: [Character]
    ) -> Bool {
        guard index > 0 else { return true }
        let prevFolded = folded[index - 1]
        if prevFolded.isWhitespace || prevFolded == "-" || prevFolded == "_" || prevFolded == "." || prevFolded == "/" {
            return true
        }
        if index < rawChars.count, index - 1 < rawChars.count {
            if rawChars[index].isUppercase && rawChars[index - 1].isLowercase {
                return true
            }
        }
        return false
    }
}
