// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

enum MenuBarManagerTests {
    static func run(_ suite: TestSuite) {
        testControlRoles(suite)
        testToggleIconStyles(suite)
        testImmovableSystemItems(suite)
        testStableItemID(suite)
        testSnapshotDisplayNameAndSubtitle(suite)
        testValidateControlOrder(suite)
        testClassifyItems(suite)
        testSecondaryBarPolicy(suite)
        testSecondaryBarFrame(suite)
        testMoveTargetPoint(suite)
        testSearchAndRanking(suite)
        testMoveHistoryAndInverseDestination(suite)
        testConflictDetection(suite)
        testEmptyMenuBarHitTesting(suite)
        testClampingHelpers(suite)
    }

    // MARK: - Helpers

    private static func makeRawWindow(
        windowID: CGWindowID,
        ownerPID: pid_t = 100,
        ownerName: String,
        bundleIdentifier: String? = nil,
        title: String? = nil,
        x: CGFloat,
        width: CGFloat = 24,
        y: CGFloat = 0,
        height: CGFloat = 24,
        isOnScreen: Bool = true
    ) -> MenuBarRawWindow {
        MenuBarRawWindow(
            windowID: windowID,
            ownerPID: ownerPID,
            ownerName: ownerName,
            bundleIdentifier: bundleIdentifier,
            title: title,
            frame: CGRect(x: x, y: y, width: width, height: height),
            isOnScreen: isOnScreen
        )
    }

    private static func makeSnapshot(
        id: String,
        windowID: CGWindowID = 1,
        ownerPID: pid_t = 100,
        ownerName: String,
        bundleIdentifier: String? = nil,
        title: String? = nil,
        frame: CGRect = CGRect(x: 1000, y: 0, width: 24, height: 24),
        isOnScreen: Bool = true,
        isMovable: Bool = true,
        section: MenuBarSectionID = .visible
    ) -> MenuBarItemSnapshot {
        MenuBarItemSnapshot(
            id: id,
            windowID: windowID,
            ownerPID: ownerPID,
            ownerName: ownerName,
            bundleIdentifier: bundleIdentifier,
            title: title,
            frame: frame,
            isOnScreen: isOnScreen,
            isMovable: isMovable,
            section: section
        )
    }

    // MARK: - 1. MenuBarControlRole

    private static func testControlRoles(_ suite: TestSuite) {
        let roles = MenuBarControlRole.allCases
        suite.expect(roles.count == 3, "MenuBarControlRole has exactly three roles")

        let autosaveNames = roles.map(\.autosaveName)
        suite.expect(Set(autosaveNames).count == roles.count,
                     "each MenuBarControlRole has a unique autosaveName")
        suite.expect(roles.allSatisfy { $0.autosaveName == $0.autosaveName && !$0.autosaveName.isEmpty },
                     "MenuBarControlRole autosaveNames are deterministic and non-empty")

        let legacyPrefixes = [
            "VorssaintMenuBarItem",
            "VorssaintMetric",
            "VorssaintClipboardPreview"
        ]
        for role in roles {
            for legacy in legacyPrefixes {
                suite.expect(role.autosaveName != legacy && !role.autosaveName.hasPrefix(legacy),
                             "\(role.autosaveName) does not collide with \(legacy)")
            }
            suite.expect(role.preferredPositionKey == "NSStatusItem Preferred Position \(role.autosaveName)",
                         "\(role) preferredPositionKey follows AppKit's NSStatusItem key format")
        }

        let positionKeys = roles.map(\.preferredPositionKey)
        suite.expect(Set(positionKeys).count == roles.count,
                     "each MenuBarControlRole has a unique preferredPositionKey")

        let togglePos = MenuBarControlRole.toggle.defaultPreferredPosition
        let hiddenPos = MenuBarControlRole.hiddenSeparator.defaultPreferredPosition
        let alwaysHiddenPos = MenuBarControlRole.alwaysHiddenSeparator.defaultPreferredPosition
        suite.expect(togglePos > 0 && togglePos < hiddenPos && hiddenPos < alwaysHiddenPos,
                     "defaultPreferredPosition is strictly increasing: toggle < hiddenSeparator < alwaysHiddenSeparator")

        // Verify preferredPositionKeys round-trip cleanly in an isolated test UserDefaults suite.
        let name = "com.vorssaint.tests.menu-bar-manager.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        for role in roles {
            defaults.set(role.defaultPreferredPosition, forKey: role.preferredPositionKey)
        }
        for role in roles {
            suite.expectClose(defaults.double(forKey: role.preferredPositionKey),
                              role.defaultPreferredPosition,
                              "persisted preferred position for \(role)")
        }
    }

    // MARK: - 2. MenuBarToggleIconStyle

    private static func testToggleIconStyles(_ suite: TestSuite) {
        suite.expect(!MenuBarToggleIconStyle.allCases.isEmpty,
                     "MenuBarToggleIconStyle defines icon styles")

        for style in MenuBarToggleIconStyle.allCases {
            let expanded = style.symbolName(expanded: true)
            let collapsed = style.symbolName(expanded: false)
            suite.expect(!expanded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                         "\(style) returns a non-empty SF Symbol name when expanded")
            suite.expect(!collapsed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                         "\(style) returns a non-empty SF Symbol name when collapsed")
        }

        suite.expect(MenuBarToggleIconStyle.chevron.symbolName(expanded: true)
                     != MenuBarToggleIconStyle.chevron.symbolName(expanded: false),
                     "chevron icon distinguishes expanded and collapsed states")
        suite.expect(MenuBarToggleIconStyle.dot.symbolName(expanded: true)
                     != MenuBarToggleIconStyle.dot.symbolName(expanded: false),
                     "dot icon distinguishes expanded and collapsed states")
        suite.expect(MenuBarToggleIconStyle.eye.symbolName(expanded: true)
                     != MenuBarToggleIconStyle.eye.symbolName(expanded: false),
                     "eye icon distinguishes expanded and collapsed states")
    }

    // MARK: - 3. isImmovableSystemItem

    private static func testImmovableSystemItems(_ suite: TestSuite) {
        // Immovable macOS system items.
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: "com.apple.controlcenter",
            ownerName: "Control Center",
            title: "Clock"
        ), "Control Center Clock is immovable")
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: nil,
            ownerName: "Control Center",
            title: "  clock  "
        ), "Control Center Clock detection is case- and whitespace-insensitive")
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: "com.apple.menuextra.clock",
            ownerName: "SystemUIServer",
            title: nil
        ), "legacy clock menu extra is immovable")
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: "com.apple.controlcenter",
            ownerName: "Control Center",
            title: "BentoBox"
        ), "Control Center BentoBox is immovable")
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: "com.apple.controlcenter",
            ownerName: "Control Center",
            title: "BentoBox-0"
        ), "numbered BentoBox variant is immovable")
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: "com.apple.Siri",
            ownerName: "Siri",
            title: "Siri"
        ), "Siri bundle item is immovable")
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: "com.apple.systemuiserver",
            ownerName: "SystemUIServer",
            title: "Siri"
        ), "SystemUIServer Siri item is immovable")
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: nil,
            ownerName: "Window Server",
            title: nil
        ), "Window Server item is immovable")
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: nil,
            ownerName: "WindowServer",
            title: "Menubar"
        ), "compact WindowServer owner name is immovable")
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: "com.apple.controlcenter",
            ownerName: "Control Center",
            title: "AudioVideoModule"
        ), "privacy recording indicator is immovable")

        // Movable Control Center modules.
        for movableTitle in ["WiFi", "Bluetooth", "Battery", "Sound", "FocusModes", "NowPlaying"] {
            suite.expect(!MenuBarManagerSupport.isImmovableSystemItem(
                bundleIdentifier: "com.apple.controlcenter",
                ownerName: "Control Center",
                title: movableTitle
            ), "Control Center \(movableTitle) is movable")
        }

        // Movable third-party apps (including a third-party app with title "Clock").
        let thirdParty: [(String, String, String?)] = [
            ("com.tinyspeck.slackmacgap", "Slack", "Slack"),
            ("com.raycast.macos", "Raycast", nil),
            ("com.vorssaint.utils", "Vorssaint", "VorssaintMenuBarItem"),
            ("com.example.worldclock", "WorldClock", "Clock")
        ]
        for (bundle, owner, title) in thirdParty {
            suite.expect(!MenuBarManagerSupport.isImmovableSystemItem(
                bundleIdentifier: bundle,
                ownerName: owner,
                title: title
            ), "\(owner) is movable")
        }
    }

    // MARK: - 4. stableItemID

    private static func testStableItemID(_ suite: TestSuite) {
        let first = MenuBarManagerSupport.stableItemID(
            bundleIdentifier: "com.raycast.macos",
            ownerName: "Raycast",
            title: "Item-0",
            occurrenceIndex: 0
        )
        let second = MenuBarManagerSupport.stableItemID(
            bundleIdentifier: "com.raycast.macos",
            ownerName: "Raycast",
            title: "Item-0",
            occurrenceIndex: 0
        )
        suite.expect(first == second && first == "com.raycast.macos|Item-0",
                     "stableItemID is deterministic and uses bundleIdentifier|title for first occurrence")

        let duplicate = MenuBarManagerSupport.stableItemID(
            bundleIdentifier: "com.raycast.macos",
            ownerName: "Raycast",
            title: "Item-0",
            occurrenceIndex: 1
        )
        let third = MenuBarManagerSupport.stableItemID(
            bundleIdentifier: "com.raycast.macos",
            ownerName: "Raycast",
            title: "Item-0",
            occurrenceIndex: 2
        )
        suite.expect(duplicate == "com.raycast.macos|Item-0#1"
                     && third == "com.raycast.macos|Item-0#2"
                     && Set([first, duplicate, third]).count == 3,
                     "duplicate titles are disambiguated by occurrenceIndex")

        let nilZero = MenuBarManagerSupport.stableItemID(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            ownerName: "Slack",
            title: nil,
            occurrenceIndex: 0
        )
        let nilOne = MenuBarManagerSupport.stableItemID(
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            ownerName: "Slack",
            title: nil,
            occurrenceIndex: 1
        )
        suite.expect(nilZero == "com.tinyspeck.slackmacgap|"
                     && nilOne == "com.tinyspeck.slackmacgap|#1"
                     && nilZero != nilOne,
                     "nil titles are disambiguated cleanly by occurrenceIndex")

        let fallbackOwner = MenuBarManagerSupport.stableItemID(
            bundleIdentifier: "   ",
            ownerName: "  Stats  ",
            title: "  CPU  ",
            occurrenceIndex: 0
        )
        suite.expect(fallbackOwner == "Stats|CPU",
                     "blank bundleIdentifier falls back to trimmed ownerName and trims title")

        let fallbackUnknown = MenuBarManagerSupport.stableItemID(
            bundleIdentifier: nil,
            ownerName: "",
            title: nil,
            occurrenceIndex: -1
        )
        suite.expect(fallbackUnknown == "unknown|",
                     "missing bundle and owner fall back to unknown and negative index behaves like 0")
    }

    // MARK: - Snapshot Display Name & Subtitle

    private static func testSnapshotDisplayNameAndSubtitle(_ suite: TestSuite) {
        suite.expect(MenuBarManagerSupport.meaningfulTitle(nil) == nil
                     && MenuBarManagerSupport.meaningfulTitle("   ") == nil
                     && MenuBarManagerSupport.meaningfulTitle("Item-0") == nil
                     && MenuBarManagerSupport.meaningfulTitle("Item-42") == nil
                     && MenuBarManagerSupport.meaningfulTitle("NSStatusItem") == nil
                     && MenuBarManagerSupport.meaningfulTitle("StatusItem") == nil
                     && MenuBarManagerSupport.meaningfulTitle("Window") == nil
                     && MenuBarManagerSupport.meaningfulTitle("  WiFi  ") == "WiFi",
                     "meaningfulTitle strips generic AppKit placeholders while keeping real titles")

        let wifi = makeSnapshot(
            id: "com.apple.controlcenter|WiFi",
            ownerName: "Control Center",
            bundleIdentifier: "com.apple.controlcenter",
            title: "WiFi"
        )
        suite.expect(wifi.displayName == "Wi-Fi" && wifi.subtitle == "Control Center",
                     "Control Center WiFi item resolves human displayName and host subtitle")

        let bento = makeSnapshot(
            id: "com.apple.controlcenter|BentoBox-0",
            ownerName: "Control Center",
            bundleIdentifier: "com.apple.controlcenter",
            title: "BentoBox-0"
        )
        suite.expect(bento.displayName == "Control Center" && bento.subtitle == nil,
                     "BentoBox maps to Control Center without duplicating subtitle")

        let siri = makeSnapshot(
            id: "com.apple.systemuiserver|Siri",
            ownerName: "SystemUIServer",
            bundleIdentifier: "com.apple.systemuiserver",
            title: "Siri"
        )
        suite.expect(siri.displayName == "Siri" && siri.subtitle == nil,
                     "Siri resolves cleanly without redundant SystemUIServer subtitle")

        let slack = makeSnapshot(
            id: "com.tinyspeck.slackmacgap|Slack",
            ownerName: "Slack",
            bundleIdentifier: "com.tinyspeck.slackmacgap",
            title: "Slack"
        )
        suite.expect(slack.displayName == "Slack" && slack.subtitle == nil,
                     "third-party app omits subtitle when title duplicates ownerName")

        let vpn = makeSnapshot(
            id: "com.example.vpn|Connected",
            ownerName: "Tunnel",
            bundleIdentifier: "com.example.vpn",
            title: "Connected"
        )
        suite.expect(vpn.displayName == "Tunnel" && vpn.subtitle == "Connected",
                     "third-party app exposes distinct meaningful title as subtitle")
    }

    // MARK: - 5. validateControlOrder

    private static func testValidateControlOrder(_ suite: TestSuite) {
        let toggle = CGRect(x: 1100, y: 0, width: 24, height: 24)
        let expandedHidden = CGRect(x: 900, y: 0, width: 18, height: 24)
        let expandedAlwaysHidden = CGRect(x: 700, y: 0, width: 18, height: 24)

        suite.expect(MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle,
            hiddenFrame: expandedHidden,
            alwaysHiddenFrame: expandedAlwaysHidden,
            alwaysHiddenEnabled: true
        ), "valid expanded 3-control order passes")

        suite.expect(MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle,
            hiddenFrame: expandedHidden,
            alwaysHiddenFrame: nil,
            alwaysHiddenEnabled: false
        ), "valid expanded 2-control order without Always-Hidden passes")

        // Collapsed separators extend 10,000pt to the left while keeping their right edge anchored.
        let collapsedHidden = CGRect(x: 918 - 10_000, y: 0, width: 10_000, height: 24)
        let collapsedAlwaysHidden = CGRect(x: -9_200 - 10_000, y: 0, width: 10_000, height: 24)
        suite.expect(MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle,
            hiddenFrame: collapsedHidden,
            alwaysHiddenFrame: collapsedAlwaysHidden,
            alwaysHiddenEnabled: true
        ), "valid collapsed 3-control order with 10,000pt separators passes")

        suite.expect(MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle,
            hiddenFrame: collapsedHidden,
            alwaysHiddenFrame: nil,
            alwaysHiddenEnabled: false
        ), "valid collapsed 2-control order passes")

        // Inverted: hidden separator sits to the right of toggle.
        let invertedHidden = CGRect(x: 1140, y: 0, width: 18, height: 24)
        suite.expect(!MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle,
            hiddenFrame: invertedHidden,
            alwaysHiddenFrame: expandedAlwaysHidden,
            alwaysHiddenEnabled: true
        ), "hidden separator to the right of toggle fails validation")

        // Inverted: always-hidden separator sits to the right of hidden separator.
        let invertedAlwaysHidden = CGRect(x: 960, y: 0, width: 18, height: 24)
        suite.expect(!MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle,
            hiddenFrame: expandedHidden,
            alwaysHiddenFrame: invertedAlwaysHidden,
            alwaysHiddenEnabled: true
        ), "alwaysHidden separator to the right of hidden separator fails when enabled")

        // When Always-Hidden is disabled, its frame is ignored.
        suite.expect(MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle,
            hiddenFrame: expandedHidden,
            alwaysHiddenFrame: invertedAlwaysHidden,
            alwaysHiddenEnabled: false
        ), "alwaysHidden separator position is ignored when alwaysHiddenEnabled is false")

        // Inverted: always-hidden separator sits to the right of toggle when hiddenFrame is missing.
        let alwaysHiddenRightOfToggle = CGRect(x: 1150, y: 0, width: 18, height: 24)
        suite.expect(!MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle,
            hiddenFrame: nil,
            alwaysHiddenFrame: alwaysHiddenRightOfToggle,
            alwaysHiddenEnabled: true
        ), "alwaysHidden separator to the right of toggle fails when hiddenFrame is nil")

        // Missing or zero-width frames do not falsely fail validation.
        suite.expect(MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle,
            hiddenFrame: .zero,
            alwaysHiddenFrame: .null,
            alwaysHiddenEnabled: true
        ), "empty or null separator frames are ignored gracefully")
    }

    // MARK: - 6. classifyItems

    private static func testClassifyItems(_ suite: TestSuite) {
        let toggle = CGRect(x: 1100, y: 0, width: 24, height: 24)
        let expandedHidden = CGRect(x: 900, y: 0, width: 18, height: 24)
        let expandedAlwaysHidden = CGRect(x: 700, y: 0, width: 18, height: 24)

        // Expanded 3-section bar with intentionally unsorted input.
        let rawExpanded: [MenuBarRawWindow] = [
            makeRawWindow(windowID: 10, ownerPID: 10, ownerName: "Control Center",
                          bundleIdentifier: "com.apple.controlcenter", title: "Clock", x: 1300),
            makeRawWindow(windowID: 11, ownerPID: 11, ownerName: "Slack",
                          bundleIdentifier: "com.tinyspeck.slackmacgap", title: "Slack", x: 820),
            makeRawWindow(windowID: 12, ownerPID: 12, ownerName: "Dropbox",
                          bundleIdentifier: "com.getdropbox.dropbox", title: "Dropbox", x: 620),
            makeRawWindow(windowID: 13, ownerPID: 13, ownerName: "Raycast",
                          bundleIdentifier: "com.raycast.macos", title: nil, x: 960),
            makeRawWindow(windowID: 14, ownerPID: 14, ownerName: "Docker",
                          bundleIdentifier: "com.docker.docker", title: "Docker", x: 760),
            makeRawWindow(windowID: 15, ownerPID: 15, ownerName: "Tailscale",
                          bundleIdentifier: "io.tailscale.ipn.macos", title: "Tailscale", x: 560),
            makeRawWindow(windowID: 16, ownerPID: 10, ownerName: "Control Center",
                          bundleIdentifier: "com.apple.controlcenter", title: "WiFi", x: 1220)
        ]

        let expandedLayout = MenuBarManagerSupport.classifyItems(
            rawExpanded,
            hiddenSeparatorFrame: expandedHidden,
            alwaysHiddenSeparatorFrame: expandedAlwaysHidden,
            alwaysHiddenEnabled: true,
            toggleFrame: toggle,
            previousSections: [:]
        )

        suite.expect(expandedLayout.controlOrderValid,
                     "expanded layout reports valid control order")
        suite.expect(expandedLayout.alwaysHidden.map(\.ownerName) == ["Tailscale", "Dropbox"],
                     "alwaysHidden section contains items left of alwaysHiddenSeparator sorted left-to-right")
        suite.expect(expandedLayout.hidden.map(\.ownerName) == ["Docker", "Slack"],
                     "hidden section contains items between separators sorted left-to-right")
        suite.expect(expandedLayout.visible.map(\.displayName) == ["Raycast", "Wi-Fi", "Clock"],
                     "visible section contains items right of hiddenSeparator sorted left-to-right")
        suite.expect(expandedLayout.allItems.count == rawExpanded.count,
                     "allItems preserves every classified item")
        suite.expect(expandedLayout.visible.last?.isMovable == false
                     && expandedLayout.visible.first?.isMovable == true,
                     "immovable Clock is flagged non-movable while Raycast is movable")

        // Verify layout lookup helpers.
        let dockerID = "com.docker.docker|Docker"
        let slackID = "com.tinyspeck.slackmacgap|Slack"
        let dockerNeighbors = expandedLayout.neighbors(of: dockerID)
        suite.expect(expandedLayout.section(forItemID: dockerID) == .hidden
                     && dockerNeighbors.left == nil
                     && dockerNeighbors.right?.id == slackID,
                     "neighbors(of:) returns exact intra-section neighbors")

        // Always-Hidden disabled folds everything left of hiddenSeparator into .hidden.
        let disabledAHLayout = MenuBarManagerSupport.classifyItems(
            rawExpanded,
            hiddenSeparatorFrame: expandedHidden,
            alwaysHiddenSeparatorFrame: expandedAlwaysHidden,
            alwaysHiddenEnabled: false,
            toggleFrame: toggle,
            previousSections: [:]
        )
        suite.expect(disabledAHLayout.alwaysHidden.isEmpty,
                     "disabling alwaysHidden leaves alwaysHidden section empty")
        suite.expect(disabledAHLayout.hidden.map(\.ownerName) == ["Tailscale", "Dropbox", "Docker", "Slack"],
                     "disabling alwaysHidden folds all items left of hiddenSeparator into hidden, sorted left-to-right")
        suite.expect(disabledAHLayout.visible.map(\.displayName) == ["Raycast", "Wi-Fi", "Clock"],
                     "disabling alwaysHidden leaves visible items intact")

        // Collapsed separators (width 10,000, negative X off-screen items) with ambiguous geometry.
        let collapsedHidden = CGRect(x: 918 - 10_000, y: 0, width: 10_000, height: 24)       // [-9082, 918]
        let collapsedAlwaysHidden = CGRect(x: -9_100 - 10_000, y: 0, width: 10_000, height: 24) // [-19100, -9100]
        let rawCollapsed: [MenuBarRawWindow] = [
            // Clearly left of collapsed alwaysHiddenSeparator.
            makeRawWindow(windowID: 20, ownerPID: 20, ownerName: "Tailscale",
                          bundleIdentifier: "io.tailscale.ipn.macos", title: "Tailscale",
                          x: -19_400, isOnScreen: false),
            // Ambiguously clamped inside the collapsed alwaysHiddenSeparator span [-19100, -9100].
            makeRawWindow(windowID: 21, ownerPID: 21, ownerName: "Dropbox",
                          bundleIdentifier: "com.getdropbox.dropbox", title: "Dropbox",
                          x: -12_000, isOnScreen: false),
            makeRawWindow(windowID: 22, ownerPID: 22, ownerName: "Slack",
                          bundleIdentifier: "com.tinyspeck.slackmacgap", title: "Slack",
                          x: -11_000, isOnScreen: false),
            // Clearly visible right of hiddenSeparator.maxX (918).
            makeRawWindow(windowID: 23, ownerPID: 23, ownerName: "Raycast",
                          bundleIdentifier: "com.raycast.macos", title: nil,
                          x: 960, isOnScreen: true)
        ]
        let previousSections: [String: MenuBarSectionID] = [
            "io.tailscale.ipn.macos|Tailscale": .alwaysHidden,
            "com.getdropbox.dropbox|Dropbox": .alwaysHidden,
            "com.tinyspeck.slackmacgap|Slack": .hidden,
            "com.raycast.macos|": .visible
        ]
        let collapsedLayout = MenuBarManagerSupport.classifyItems(
            rawCollapsed,
            hiddenSeparatorFrame: collapsedHidden,
            alwaysHiddenSeparatorFrame: collapsedAlwaysHidden,
            alwaysHiddenEnabled: true,
            toggleFrame: toggle,
            previousSections: previousSections
        )
        suite.expect(collapsedLayout.controlOrderValid,
                     "collapsed layout reports valid control order")
        suite.expect(collapsedLayout.visible.map(\.ownerName) == ["Raycast"],
                     "visible items right of collapsed hiddenSeparator.maxX stay in visible")
        suite.expect(collapsedLayout.alwaysHidden.map(\.ownerName) == ["Tailscale", "Dropbox"],
                     "collapsed layout keeps clearly off-left items and ambiguous previous alwaysHidden items in alwaysHidden")
        suite.expect(collapsedLayout.hidden.map(\.ownerName) == ["Slack"],
                     "collapsed layout preserves ambiguous previous hidden item in hidden")

        // Missing hiddenSeparatorFrame falls back gracefully without dropping items.
        let missingHiddenSepLayout = MenuBarManagerSupport.classifyItems(
            rawCollapsed,
            hiddenSeparatorFrame: nil,
            alwaysHiddenSeparatorFrame: nil,
            alwaysHiddenEnabled: true,
            toggleFrame: toggle,
            previousSections: previousSections
        )
        suite.expect(missingHiddenSepLayout.allItems.count == rawCollapsed.count,
                     "missing hiddenSeparatorFrame never drops items")
        suite.expect(missingHiddenSepLayout.visible.map(\.ownerName) == ["Raycast"],
                     "missing hiddenSeparatorFrame keeps on-screen item in visible")
        suite.expect(missingHiddenSepLayout.hidden.map(\.ownerName) == ["Slack"],
                     "missing hiddenSeparatorFrame restores off-screen item's previous hidden section")
        suite.expect(missingHiddenSepLayout.alwaysHidden.map(\.ownerName) == ["Tailscale", "Dropbox"],
                     "missing hiddenSeparatorFrame restores off-screen items' previous alwaysHidden section")

        // Missing hiddenSeparatorFrame with alwaysHidden disabled folds previous alwaysHidden into hidden.
        let missingHiddenSepNoAH = MenuBarManagerSupport.classifyItems(
            rawCollapsed,
            hiddenSeparatorFrame: nil,
            alwaysHiddenSeparatorFrame: nil,
            alwaysHiddenEnabled: false,
            toggleFrame: toggle,
            previousSections: previousSections
        )
        suite.expect(missingHiddenSepNoAH.alwaysHidden.isEmpty
                     && missingHiddenSepNoAH.hidden.count == 3
                     && missingHiddenSepNoAH.visible.count == 1,
                     "missing hiddenSeparatorFrame with alwaysHidden disabled folds prior alwaysHidden items into hidden")

        // Multiple items from the same app with title == nil receive distinct deterministic stable IDs.
        let duplicateNilA: [MenuBarRawWindow] = [
            makeRawWindow(windowID: 30, ownerPID: 300, ownerName: "Stats",
                          bundleIdentifier: "eu.exelban.Stats", title: nil, x: 1080),
            makeRawWindow(windowID: 31, ownerPID: 300, ownerName: "Stats",
                          bundleIdentifier: "eu.exelban.Stats", title: nil, x: 1020),
            makeRawWindow(windowID: 32, ownerPID: 300, ownerName: "Stats",
                          bundleIdentifier: "eu.exelban.Stats", title: nil, x: 1050)
        ]
        let duplicateNilB = Array(duplicateNilA.reversed())
        let dupLayoutA = MenuBarManagerSupport.classifyItems(
            duplicateNilA,
            hiddenSeparatorFrame: expandedHidden,
            alwaysHiddenSeparatorFrame: nil,
            alwaysHiddenEnabled: false,
            toggleFrame: toggle,
            previousSections: [:]
        )
        let dupLayoutB = MenuBarManagerSupport.classifyItems(
            duplicateNilB,
            hiddenSeparatorFrame: expandedHidden,
            alwaysHiddenSeparatorFrame: nil,
            alwaysHiddenEnabled: false,
            toggleFrame: toggle,
            previousSections: [:]
        )
        let dupIDs = dupLayoutA.visible.map(\.id)
        suite.expect(dupIDs == ["eu.exelban.Stats|", "eu.exelban.Stats|#1", "eu.exelban.Stats|#2"]
                     && Set(dupIDs).count == 3,
                     "multiple nil-title items from the same app receive distinct stable IDs")
        suite.expect(dupLayoutA.visible.map(\.id) == dupLayoutB.visible.map(\.id)
                     && dupLayoutA.visible.map(\.windowID) == [31, 32, 30],
                     "duplicate nil-title IDs are deterministic regardless of raw window listing order")

        // Negative-X secondary display (left of primary, spanning [-1920, 0]):
        // on-screen items have frame.maxX < 0 and must NOT be treated as off-screen.
        let negScreenMinX: CGFloat = -1_920
        let negToggle = CGRect(x: -100, y: 0, width: 24, height: 24)
        let negCollapsedHidden = CGRect(x: -300 - 10_000, y: 0, width: 10_000, height: 24)       // [-10300, -300]
        let negCollapsedAlwaysHidden = CGRect(x: -10_500 - 10_000, y: 0, width: 10_000, height: 24) // [-20500, -10500]
        let negRawItems: [MenuBarRawWindow] = [
            // On-screen item on the left display: frame.maxX = -176 (< 0), but >= screenMinX (-1920).
            makeRawWindow(windowID: 40, ownerPID: 40, ownerName: "Raycast",
                          bundleIdentifier: "com.raycast.macos", title: nil,
                          x: -200, isOnScreen: true),
            // Off-screen hidden item pushed left past -1920.
            makeRawWindow(windowID: 41, ownerPID: 41, ownerName: "Slack",
                          bundleIdentifier: "com.tinyspeck.slackmacgap", title: "Slack",
                          x: -11_200, isOnScreen: false),
            // Off-screen always-hidden item pushed past collapsed alwaysHiddenSeparator.
            makeRawWindow(windowID: 42, ownerPID: 42, ownerName: "Tailscale",
                          bundleIdentifier: "io.tailscale.ipn.macos", title: "Tailscale",
                          x: -21_000, isOnScreen: false)
        ]
        // Even if Raycast previously belonged to .hidden before being moved on-screen,
        // missing separator frames must keep it .visible when it is on-screen on a negative-X display.
        let negPreviousSections: [String: MenuBarSectionID] = [
            "com.raycast.macos|": .hidden,
            "com.tinyspeck.slackmacgap|Slack": .hidden,
            "io.tailscale.ipn.macos|Tailscale": .alwaysHidden
        ]
        let negMissingSepLayout = MenuBarManagerSupport.classifyItems(
            negRawItems,
            hiddenSeparatorFrame: nil,
            alwaysHiddenSeparatorFrame: nil,
            alwaysHiddenEnabled: true,
            toggleFrame: negToggle,
            previousSections: negPreviousSections,
            screenMinX: negScreenMinX
        )
        suite.expect(negMissingSepLayout.visible.map(\.ownerName) == ["Raycast"],
                     "on-screen item with frame.maxX < 0 on a negative-X display stays visible when separator frame is nil")
        suite.expect(negMissingSepLayout.hidden.map(\.ownerName) == ["Slack"],
                     "off-screen item left of screenMinX restores prior hidden section on a negative-X display")
        suite.expect(negMissingSepLayout.alwaysHidden.map(\.ownerName) == ["Tailscale"],
                     "off-screen item left of screenMinX restores prior alwaysHidden section on a negative-X display")

        let negCollapsedLayout = MenuBarManagerSupport.classifyItems(
            negRawItems,
            hiddenSeparatorFrame: negCollapsedHidden,
            alwaysHiddenSeparatorFrame: negCollapsedAlwaysHidden,
            alwaysHiddenEnabled: true,
            toggleFrame: negToggle,
            previousSections: negPreviousSections,
            screenMinX: negScreenMinX
        )
        suite.expect(negCollapsedLayout.controlOrderValid,
                     "collapsed controls on a negative-X display report valid order")
        suite.expect(negCollapsedLayout.visible.map(\.ownerName) == ["Raycast"]
                     && negCollapsedLayout.hidden.map(\.ownerName) == ["Slack"]
                     && negCollapsedLayout.alwaysHidden.map(\.ownerName) == ["Tailscale"],
                     "collapsed layout classifies negative-X display items accurately across all sections")
    }

    // MARK: - 7. shouldUseSecondaryBar

    private static func testSecondaryBarPolicy(_ suite: TestSuite) {
        suite.expect(MenuBarManagerSupport.shouldUseSecondaryBar(mode: .automatic, hasNotch: true),
                     ".automatic enables secondary bar on notched displays")
        suite.expect(!MenuBarManagerSupport.shouldUseSecondaryBar(mode: .automatic, hasNotch: false),
                     ".automatic uses inline expansion on non-notched displays")
        suite.expect(MenuBarManagerSupport.shouldUseSecondaryBar(mode: .always, hasNotch: true)
                     && MenuBarManagerSupport.shouldUseSecondaryBar(mode: .always, hasNotch: false),
                     ".always enables secondary bar regardless of notch")
        suite.expect(!MenuBarManagerSupport.shouldUseSecondaryBar(mode: .never, hasNotch: true)
                     && !MenuBarManagerSupport.shouldUseSecondaryBar(mode: .never, hasNotch: false),
                     ".never disables secondary bar regardless of notch")
    }

    // MARK: - 8. secondaryBarFrame

    private static func testSecondaryBarFrame(_ suite: TestSuite) {
        let screenFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let menuBarHeight: CGFloat = 38
        let visibleFrame = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let contentSize = CGSize(width: 240, height: 36)

        // Centered below menu bar without notch.
        let centered = MenuBarManagerSupport.secondaryBarFrame(
            contentSize: contentSize,
            anchorMidX: 900,
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            menuBarHeight: menuBarHeight,
            notchRect: nil
        )
        let menuBarRect = CGRect(x: 0, y: screenFrame.maxY - menuBarHeight, width: 1512, height: menuBarHeight)
        suite.expectClose(Double(centered.midX), 900, "centered secondary bar midX aligns with anchorMidX")
        suite.expectClose(Double(centered.maxY), Double(menuBarRect.minY - 6),
                          "secondary bar sits 6pt below menu bar")
        suite.expect(!centered.intersects(menuBarRect),
                     "secondary bar never overlaps the menu bar")
        suite.expect(centered.size == contentSize, "secondary bar preserves contentSize")

        // Clamped at left screen edge.
        let leftClamped = MenuBarManagerSupport.secondaryBarFrame(
            contentSize: contentSize,
            anchorMidX: 20,
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            menuBarHeight: menuBarHeight,
            notchRect: nil
        )
        suite.expectClose(Double(leftClamped.minX), Double(visibleFrame.minX + 8),
                          "secondary bar clamps inside left visibleFrame edge with 8pt margin")
        suite.expect(leftClamped.minX >= visibleFrame.minX && leftClamped.maxX <= visibleFrame.maxX,
                     "left-clamped secondary bar stays strictly within visibleFrame")

        // Clamped at right screen edge.
        let rightClamped = MenuBarManagerSupport.secondaryBarFrame(
            contentSize: contentSize,
            anchorMidX: 1500,
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            menuBarHeight: menuBarHeight,
            notchRect: nil
        )
        suite.expectClose(Double(rightClamped.maxX), Double(visibleFrame.maxX - 8),
                          "secondary bar clamps inside right visibleFrame edge with 8pt margin")
        suite.expect(rightClamped.minX >= visibleFrame.minX && rightClamped.maxX <= visibleFrame.maxX,
                     "right-clamped secondary bar stays strictly within visibleFrame")

        // Notch extending slightly deeper than nominal menuBarHeight.
        let notchRect = CGRect(x: 656, y: 938, width: 200, height: 44)
        let belowNotch = MenuBarManagerSupport.secondaryBarFrame(
            contentSize: contentSize,
            anchorMidX: 756,
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            menuBarHeight: 34,
            notchRect: notchRect
        )
        suite.expectClose(Double(belowNotch.maxY), Double(notchRect.minY - 6),
                          "secondary bar positions 6pt below notch when notch is deeper than menuBarHeight")
        suite.expect(!belowNotch.intersects(notchRect) && !belowNotch.intersects(menuBarRect),
                     "secondary bar never overlaps notch or menu bar")

        // Non-zero origin secondary display with Dock on left.
        let externalScreen = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        let externalVisible = CGRect(x: 1580, y: 0, width: 1852, height: 1055)
        let externalLeft = MenuBarManagerSupport.secondaryBarFrame(
            contentSize: contentSize,
            anchorMidX: 1590,
            screenFrame: externalScreen,
            visibleFrame: externalVisible,
            menuBarHeight: 25,
            notchRect: nil
        )
        suite.expectClose(Double(externalLeft.minX), Double(externalVisible.minX + 8),
                          "secondary bar respects non-zero visibleFrame origin")
    }

    // MARK: - 9. moveTargetPoint

    private static func testMoveTargetPoint(_ suite: TestSuite) {
        let ahSep = CGRect(x: 700, y: 0, width: 18, height: 24)
        let hiddenSep = CGRect(x: 900, y: 0, width: 18, height: 24)

        let ahA = makeSnapshot(id: "ahA", ownerName: "Tailscale",
                               frame: CGRect(x: 620, y: 0, width: 24, height: 24), section: .alwaysHidden)
        let ahB = makeSnapshot(id: "ahB", ownerName: "Dropbox",
                               frame: CGRect(x: 660, y: 0, width: 24, height: 24), section: .alwaysHidden)
        let hidA = makeSnapshot(id: "hidA", ownerName: "Docker",
                                frame: CGRect(x: 760, y: 0, width: 24, height: 24), section: .hidden)
        let hidB = makeSnapshot(id: "hidB", ownerName: "Slack",
                                frame: CGRect(x: 840, y: 0, width: 24, height: 24), section: .hidden)
        let visA = makeSnapshot(id: "visA", ownerName: "Raycast",
                                frame: CGRect(x: 960, y: 0, width: 24, height: 24), isMovable: true, section: .visible)
        let visClock = makeSnapshot(id: "visClock", ownerName: "Control Center",
                                    bundleIdentifier: "com.apple.controlcenter", title: "Clock",
                                    frame: CGRect(x: 1200, y: 0, width: 60, height: 24), isMovable: false, section: .visible)

        let layout = MenuBarLayoutState(
            visible: [visA, visClock],
            hidden: [hidA, hidB],
            alwaysHidden: [ahA, ahB],
            controlOrderValid: true
        )

        // .leftOf and .rightOf
        let leftOfSlack = MenuBarManagerSupport.moveTargetPoint(
            for: .leftOf(itemID: "hidB"),
            layout: layout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(leftOfSlack == CGPoint(x: 840, y: 12),
                     ".leftOf targets target.frame.minX and midY")

        let rightOfSlack = MenuBarManagerSupport.moveTargetPoint(
            for: .rightOf(itemID: "hidB"),
            layout: layout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(rightOfSlack == CGPoint(x: 864, y: 12),
                     ".rightOf targets target.frame.maxX and midY")

        let unknownTarget = MenuBarManagerSupport.moveTargetPoint(
            for: .leftOf(itemID: "missing"),
            layout: layout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(unknownTarget == nil, ".leftOf returns nil for unknown itemID")

        // .intoSection(.visible, atStart: true / false)
        let visibleStart = MenuBarManagerSupport.moveTargetPoint(
            for: .intoSection(.visible, atStart: true),
            layout: layout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(visibleStart == CGPoint(x: hiddenSep.maxX + 2, y: visA.frame.midY),
                     ".intoSection(.visible, atStart: true) lands just right of hiddenSeparator")

        let visibleEnd = MenuBarManagerSupport.moveTargetPoint(
            for: .intoSection(.visible, atStart: false),
            layout: layout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(visibleEnd == CGPoint(x: visA.frame.maxX, y: visA.frame.midY),
                     ".intoSection(.visible, atStart: false) targets rightmost movable visible item, not immovable Clock")

        // .intoSection(.hidden, atStart: true / false)
        let hiddenStart = MenuBarManagerSupport.moveTargetPoint(
            for: .intoSection(.hidden, atStart: true),
            layout: layout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(hiddenStart == CGPoint(x: ahSep.maxX + 2, y: hidA.frame.midY),
                     ".intoSection(.hidden, atStart: true) lands just right of alwaysHiddenSeparator")

        let hiddenEnd = MenuBarManagerSupport.moveTargetPoint(
            for: .intoSection(.hidden, atStart: false),
            layout: layout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(hiddenEnd == CGPoint(x: hiddenSep.minX - 2, y: hidB.frame.midY),
                     ".intoSection(.hidden, atStart: false) lands just left of hiddenSeparator")

        // .intoSection(.alwaysHidden, atStart: true / false)
        let ahStart = MenuBarManagerSupport.moveTargetPoint(
            for: .intoSection(.alwaysHidden, atStart: true),
            layout: layout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(ahStart == CGPoint(x: ahA.frame.minX, y: ahA.frame.midY),
                     ".intoSection(.alwaysHidden, atStart: true) targets leftmost alwaysHidden item")

        let ahEnd = MenuBarManagerSupport.moveTargetPoint(
            for: .intoSection(.alwaysHidden, atStart: false),
            layout: layout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(ahEnd == CGPoint(x: ahSep.minX - 2, y: ahB.frame.midY),
                     ".intoSection(.alwaysHidden, atStart: false) lands just left of alwaysHiddenSeparator")

        // Empty sections fall back to separator anchors cleanly.
        let emptyLayout = MenuBarLayoutState.empty
        let emptyVisibleStart = MenuBarManagerSupport.moveTargetPoint(
            for: .intoSection(.visible, atStart: true),
            layout: emptyLayout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(emptyVisibleStart == CGPoint(x: hiddenSep.maxX + 4, y: hiddenSep.midY),
                     "empty .visible section targets right of hiddenSeparator")

        let emptyHiddenMid = MenuBarManagerSupport.moveTargetPoint(
            for: .intoSection(.hidden, atStart: false),
            layout: emptyLayout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(emptyHiddenMid == CGPoint(x: (ahSep.maxX + hiddenSep.minX) / 2, y: hiddenSep.midY),
                     "empty .hidden section with both separators targets the midpoint between them")

        let emptyAlwaysHidden = MenuBarManagerSupport.moveTargetPoint(
            for: .intoSection(.alwaysHidden, atStart: true),
            layout: emptyLayout,
            hiddenSeparatorFrame: hiddenSep,
            alwaysHiddenSeparatorFrame: ahSep
        )
        suite.expect(emptyAlwaysHidden == CGPoint(x: ahSep.minX - 4, y: ahSep.midY),
                     "empty .alwaysHidden section targets left of alwaysHiddenSeparator")

        let impossibleTarget = MenuBarManagerSupport.moveTargetPoint(
            for: .intoSection(.visible, atStart: true),
            layout: emptyLayout,
            hiddenSeparatorFrame: nil,
            alwaysHiddenSeparatorFrame: nil
        )
        suite.expect(impossibleTarget == nil,
                     "empty layout with nil separators returns nil target point")
    }

    // MARK: - 10. searchScore & filterAndRank

    private static func testSearchAndRanking(_ suite: TestSuite) {
        let exact = makeSnapshot(id: "ray", ownerName: "Ray", bundleIdentifier: "com.example.ray")
        let prefix = makeSnapshot(id: "raycast", ownerName: "Raycast", bundleIdentifier: "com.raycast.macos")
        let wordBoundary = makeSnapshot(id: "xray-tool", ownerName: "Super Ray", bundleIdentifier: "com.example.super")
        let substring = makeSnapshot(id: "array", ownerName: "ArrayList", bundleIdentifier: "com.example.array")
        let diacritic = makeSnapshot(id: "cafe", ownerName: "Café", bundleIdentifier: "com.example.cafe")
        let unrelated = makeSnapshot(id: "slack", ownerName: "Slack", bundleIdentifier: "com.tinyspeck.slackmacgap")

        let all = [unrelated, substring, wordBoundary, prefix, exact, diacritic]

        // Empty / whitespace query returns all items unchanged and scores 0.
        suite.expect(MenuBarManagerSupport.searchScore(query: "", item: exact) == 0
                     && MenuBarManagerSupport.searchScore(query: "   ", item: exact) == 0,
                     "empty or whitespace query scores 0")
        suite.expect(MenuBarManagerSupport.filterAndRank(items: all, query: "") == all
                     && MenuBarManagerSupport.filterAndRank(items: all, query: "  \t ") == all,
                     "empty or whitespace query returns all items unchanged")

        // Ranking hierarchy: exact > prefix > word-boundary > substring.
        let exactScore = MenuBarManagerSupport.searchScore(query: "ray", item: exact)
        let prefixScore = MenuBarManagerSupport.searchScore(query: "ray", item: prefix)
        let wordScore = MenuBarManagerSupport.searchScore(query: "ray", item: wordBoundary)
        let subScore = MenuBarManagerSupport.searchScore(query: "ray", item: substring)
        suite.expect(exactScore != nil && prefixScore != nil && wordScore != nil && subScore != nil,
                     "exact, prefix, word-boundary, and substring candidates all match")
        if let e = exactScore, let p = prefixScore, let w = wordScore, let s = subScore {
            suite.expect(e > p && p > w && w > s,
                         "searchScore strictly ranks exact > prefix > word-boundary > substring")
        }

        let ranked = MenuBarManagerSupport.filterAndRank(items: all, query: "RAY")
        suite.expect(ranked.map(\.id) == ["ray", "raycast", "xray-tool", "array"],
                     "filterAndRank is case-insensitive, excludes non-matches, and sorts strongest-first")

        // Diacritic-insensitive matching works in both directions.
        suite.expect(MenuBarManagerSupport.searchScore(query: "cafe", item: diacritic) != nil,
                     "ASCII query matches accented displayName")
        suite.expect(MenuBarManagerSupport.filterAndRank(items: all, query: "CAFÉ").map(\.id) == ["cafe"],
                     "accented uppercase query matches and excludes non-matching items")

        // Non-matching query excludes everything.
        suite.expect(MenuBarManagerSupport.searchScore(query: "zzzzzz", item: exact) == nil
                     && MenuBarManagerSupport.filterAndRank(items: all, query: "zzzzzz").isEmpty,
                     "non-matching query returns nil score and empty filtered list")
    }

    // MARK: - 11. MenuBarMoveHistory & MenuBarMoveRecord.inverseDestination

    private static func testMoveHistoryAndInverseDestination(_ suite: TestSuite) {
        // inverseDestination priority: leftOf(rightNeighbor) -> rightOf(leftNeighbor) -> intoSection(previousSection)
        let withBothNeighbors = MenuBarMoveRecord(
            itemID: "item",
            previousSection: .hidden,
            previousRightNeighborID: "rightItem",
            previousLeftNeighborID: "leftItem",
            appliedDestination: .intoSection(.visible, atStart: true)
        )
        suite.expect(withBothNeighbors.inverseDestination == .leftOf(itemID: "rightItem"),
                     "inverseDestination prefers leftOf(previousRightNeighborID)")

        let withOnlyLeftNeighbor = MenuBarMoveRecord(
            itemID: "item",
            previousSection: .hidden,
            previousRightNeighborID: nil,
            previousLeftNeighborID: "leftItem",
            appliedDestination: .intoSection(.visible, atStart: true)
        )
        suite.expect(withOnlyLeftNeighbor.inverseDestination == .rightOf(itemID: "leftItem"),
                     "inverseDestination falls back to rightOf(previousLeftNeighborID)")

        let withNoNeighbors = MenuBarMoveRecord(
            itemID: "item",
            previousSection: .alwaysHidden,
            previousRightNeighborID: nil,
            previousLeftNeighborID: nil,
            appliedDestination: .intoSection(.visible, atStart: false)
        )
        suite.expect(withNoNeighbors.inverseDestination == .intoSection(.alwaysHidden, atStart: false),
                     "inverseDestination falls back to intoSection(previousSection, atStart: false)")

        // Push / undo / redo & redo-clearing on new record.
        var history = MenuBarMoveHistory(maxDepth: 3)
        suite.expect(!history.canUndo && !history.canRedo
                     && history.popUndo() == nil && history.popRedo() == nil,
                     "fresh MenuBarMoveHistory is empty")

        func makeRecord(_ n: Int) -> MenuBarMoveRecord {
            MenuBarMoveRecord(
                itemID: "item-\(n)",
                previousSection: .visible,
                previousRightNeighborID: nil,
                previousLeftNeighborID: nil,
                appliedDestination: .intoSection(.hidden, atStart: false)
            )
        }

        let r1 = makeRecord(1)
        let r2 = makeRecord(2)
        let r3 = makeRecord(3)
        let r4 = makeRecord(4)
        let r5 = makeRecord(5)

        history.record(r1)
        history.record(r2)
        suite.expect(history.canUndo && !history.canRedo && history.undoStack == [r1, r2],
                     "recording moves populates undoStack in order")

        suite.expect(history.popUndo() == r2 && history.canUndo && history.canRedo
                     && history.undoStack == [r1] && history.redoStack == [r2],
                     "popUndo moves latest entry onto redoStack")

        suite.expect(history.popRedo() == r2 && history.undoStack == [r1, r2] && !history.canRedo,
                     "popRedo restores undone entry onto undoStack")

        // Recording a new move clears redoStack.
        suite.expect(history.popUndo() == r2 && history.canRedo,
                     "undo populates redoStack before branching")
        history.record(r3)
        suite.expect(!history.canRedo && history.redoStack.isEmpty && history.undoStack == [r1, r3],
                     "recording a new move discards the redo stack")

        // Bounded maxDepth eviction.
        history.record(r4)
        history.record(r5)
        suite.expect(history.undoStack == [r3, r4, r5] && history.undoStack.count == 3,
                     "undoStack evicts oldest entries beyond maxDepth")

        history.clear()
        suite.expect(!history.canUndo && !history.canRedo
                     && history.undoStack.isEmpty && history.redoStack.isEmpty,
                     "clear empties both undo and redo stacks")

        // Non-positive maxDepth clamps to 1.
        var minHistory = MenuBarMoveHistory(maxDepth: 0)
        suite.expect(minHistory.maxDepth == 1, "maxDepth clamps to at least 1")
        minHistory.record(r1)
        minHistory.record(r2)
        suite.expect(minHistory.undoStack == [r2], "min-depth history retains only the latest entry")
    }

    // MARK: - 12. detectConflictingManager

    private static func testConflictDetection(_ suite: TestSuite) {
        let knownConflicts: [(bundleID: String, expectedName: String)] = [
            ("com.jordanbaird.Ice", "Ice"),
            ("com.stonerl.Thaw", "Thaw"),
            ("com.thaw-app.Thaw", "Thaw"),
            ("com.surteesstudios.Bartender", "Bartender"),
            ("com.surteesstudios.Bartender5", "Bartender"),
            ("com.dwarvesv.minimalbar", "Hidden Bar"),
            ("com.mortenjust.Dozer", "Dozer")
        ]

        for (bundleID, expectedName) in knownConflicts {
            let detected = MenuBarManagerSupport.detectConflictingManager(
                runningBundleIDs: ["com.apple.finder", "  \(bundleID)  ", "com.vorssaint.utils"]
            )
            suite.expect(detected == expectedName,
                         "detectConflictingManager identifies \(bundleID) as \(expectedName)")
        }

        let cleanApps = [
            "com.vorssaint.utils",
            "com.vorssaint.Vorssaint",
            "com.apple.finder",
            "com.tinyspeck.slackmacgap",
            "com.raycast.macos"
        ]
        suite.expect(MenuBarManagerSupport.detectConflictingManager(runningBundleIDs: cleanApps) == nil,
                     "detectConflictingManager ignores Vorssaint and ordinary apps")
        suite.expect(MenuBarManagerSupport.detectConflictingManager(runningBundleIDs: []) == nil,
                     "detectConflictingManager returns nil for empty list")
    }

    // MARK: - 13. isPointInEmptyMenuBarSpace

    private static func testEmptyMenuBarHitTesting(_ suite: TestSuite) {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let menuBarHeight: CGFloat = 38
        let leftMenuMaxX: CGFloat = 420
        let notch = CGRect(x: 656, y: 0, width: 200, height: 38)
        let occupied = [
            CGRect(x: 1100, y: 0, width: 24, height: 38),
            CGRect(x: 1200, y: 0, width: 32, height: 38)
        ]

        // Empty gap between app menus and notch.
        suite.expect(MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
            CGPoint(x: 520, y: 18),
            screenCGFrame: screen,
            menuBarHeight: menuBarHeight,
            occupiedItemFrames: occupied,
            leftMenuMaxX: leftMenuMaxX,
            notchRectCG: notch
        ), "point in empty menu bar gap returns true")

        // Empty gap between notch and occupied status items.
        suite.expect(MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
            CGPoint(x: 960, y: 12),
            screenCGFrame: screen,
            menuBarHeight: menuBarHeight,
            occupiedItemFrames: occupied,
            leftMenuMaxX: leftMenuMaxX,
            notchRectCG: notch
        ), "point between notch and status items returns true")

        // Below menu bar.
        suite.expect(!MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
            CGPoint(x: 520, y: 40),
            screenCGFrame: screen,
            menuBarHeight: menuBarHeight,
            occupiedItemFrames: occupied,
            leftMenuMaxX: leftMenuMaxX,
            notchRectCG: notch
        ), "point below menu bar returns false")

        // Over left app menus (and exactly on boundary).
        suite.expect(!MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
            CGPoint(x: 200, y: 18),
            screenCGFrame: screen,
            menuBarHeight: menuBarHeight,
            occupiedItemFrames: occupied,
            leftMenuMaxX: leftMenuMaxX,
            notchRectCG: notch
        ) && !MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
            CGPoint(x: leftMenuMaxX, y: 18),
            screenCGFrame: screen,
            menuBarHeight: menuBarHeight,
            occupiedItemFrames: occupied,
            leftMenuMaxX: leftMenuMaxX,
            notchRectCG: notch
        ), "point over left app menus returns false")

        // Over occupied status item.
        suite.expect(!MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
            CGPoint(x: 1112, y: 18),
            screenCGFrame: screen,
            menuBarHeight: menuBarHeight,
            occupiedItemFrames: occupied,
            leftMenuMaxX: leftMenuMaxX,
            notchRectCG: notch
        ), "point over occupied status item returns false")

        // Over notch.
        suite.expect(!MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
            CGPoint(x: 750, y: 18),
            screenCGFrame: screen,
            menuBarHeight: menuBarHeight,
            occupiedItemFrames: occupied,
            leftMenuMaxX: leftMenuMaxX,
            notchRectCG: notch
        ), "point over display notch returns false")

        // Zero menu bar height or empty screen frame returns false.
        suite.expect(!MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
            CGPoint(x: 520, y: 10),
            screenCGFrame: screen,
            menuBarHeight: 0,
            occupiedItemFrames: [],
            leftMenuMaxX: leftMenuMaxX,
            notchRectCG: nil
        ) && !MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
            CGPoint(x: 520, y: 10),
            screenCGFrame: .zero,
            menuBarHeight: menuBarHeight,
            occupiedItemFrames: [],
            leftMenuMaxX: leftMenuMaxX,
            notchRectCG: nil
        ), "degenerate menuBarHeight or empty screen frame returns false")
    }

    // MARK: - 14. Clamping Helpers

    private static func testClampingHelpers(_ suite: TestSuite) {
        // clampRehideDelay
        suite.expectClose(MenuBarManagerSupport.clampRehideDelay(-5),
                          MenuBarManagerSupport.minRehideDelay, "negative rehide delay clamps to min")
        suite.expectClose(MenuBarManagerSupport.clampRehideDelay(1.5),
                          MenuBarManagerSupport.minRehideDelay, "below-min rehide delay clamps to min")
        suite.expectClose(MenuBarManagerSupport.clampRehideDelay(12.5),
                          12.5, "in-range rehide delay is preserved")
        suite.expectClose(MenuBarManagerSupport.clampRehideDelay(60),
                          MenuBarManagerSupport.maxRehideDelay, "above-max rehide delay clamps to max")
        for nonFinite in [Double.nan, .infinity, -.infinity] {
            suite.expectClose(MenuBarManagerSupport.clampRehideDelay(nonFinite),
                              MenuBarManagerSupport.defaultRehideDelay,
                              "non-finite rehide delay falls back to default")
        }

        // clampHoverDelay
        suite.expectClose(MenuBarManagerSupport.clampHoverDelay(-1),
                          MenuBarManagerSupport.minHoverDelay, "negative hover delay clamps to min")
        suite.expectClose(MenuBarManagerSupport.clampHoverDelay(0.01),
                          MenuBarManagerSupport.minHoverDelay, "below-min hover delay clamps to min")
        suite.expectClose(MenuBarManagerSupport.clampHoverDelay(0.35),
                          0.35, "in-range hover delay is preserved")
        suite.expectClose(MenuBarManagerSupport.clampHoverDelay(5.0),
                          MenuBarManagerSupport.maxHoverDelay, "above-max hover delay clamps to max")
        for nonFinite in [Double.nan, .infinity, -.infinity] {
            suite.expectClose(MenuBarManagerSupport.clampHoverDelay(nonFinite),
                              MenuBarManagerSupport.defaultHoverDelay,
                              "non-finite hover delay falls back to default")
        }

        // clampItemSpacing
        suite.expect(MenuBarManagerSupport.clampItemSpacing(-10) == MenuBarManagerSupport.minItemSpacing
                     && MenuBarManagerSupport.clampItemSpacing(0) == 0
                     && MenuBarManagerSupport.clampItemSpacing(8) == 8
                     && MenuBarManagerSupport.clampItemSpacing(24) == 24
                     && MenuBarManagerSupport.clampItemSpacing(50) == MenuBarManagerSupport.maxItemSpacing,
                     "clampItemSpacing bounds spacing to [minItemSpacing, maxItemSpacing]")
    }
}
