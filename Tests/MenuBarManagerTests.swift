// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

enum MenuBarManagerTests {
    static func run(_ suite: TestSuite) {
        testControlRolesAndStyles(suite)
        testSystemItemsAndIDs(suite)
        testValidateControlOrder(suite)
        testClassifyItems(suite)
        testSecondaryBar(suite)
        testMoveTargetPoint(suite)
        testSearchAndRanking(suite)
        testMoveHistory(suite)
        testConflictsEmptySpaceAndClamping(suite)
    }

    private static func raw(_ wid: CGWindowID, pid: pid_t = 100, owner: String, bundle: String? = nil,
                            title: String? = nil, x: CGFloat, w: CGFloat = 24, onScreen: Bool = true) -> MenuBarRawWindow {
        MenuBarRawWindow(windowID: wid, ownerPID: pid, ownerName: owner, bundleIdentifier: bundle,
                         title: title, frame: CGRect(x: x, y: 0, width: w, height: 24), isOnScreen: onScreen)
    }

    private static func snap(_ id: String, owner: String, bundle: String? = nil, title: String? = nil,
                             x: CGFloat = 1000, w: CGFloat = 24, movable: Bool = true,
                             section: MenuBarSectionID = .visible) -> MenuBarItemSnapshot {
        MenuBarItemSnapshot(id: id, windowID: 1, ownerPID: 100, ownerName: owner, bundleIdentifier: bundle,
                            title: title, frame: CGRect(x: x, y: 0, width: w, height: 24),
                            isOnScreen: true, isMovable: movable, section: section)
    }

    private static func testControlRolesAndStyles(_ suite: TestSuite) {
        let roles = MenuBarControlRole.allCases
        suite.expect(roles.count == 3 && Set(roles.map(\.autosaveName)).count == 3
                     && Set(roles.map(\.preferredPositionKey)).count == 3,
                     "MenuBarControlRole has 3 unique deterministic roles")
        for role in roles {
            suite.expect(!role.autosaveName.isEmpty
                         && role.preferredPositionKey == "NSStatusItem Preferred Position \(role.autosaveName)",
                         "\(role) uses AppKit preferredPositionKey format")
            for legacy in ["VorssaintMenuBarItem", "VorssaintMetric", "VorssaintClipboardPreview"] {
                suite.expect(!role.autosaveName.hasPrefix(legacy), "\(role.autosaveName) avoids \(legacy)")
            }
        }
        suite.expect(MenuBarControlRole.toggle.defaultPreferredPosition > 0
                     && MenuBarControlRole.toggle.defaultPreferredPosition < MenuBarControlRole.hiddenSeparator.defaultPreferredPosition
                     && MenuBarControlRole.hiddenSeparator.defaultPreferredPosition < MenuBarControlRole.alwaysHiddenSeparator.defaultPreferredPosition,
                     "defaultPreferredPosition strictly increases: toggle < hidden < alwaysHidden")

        let name = "com.vorssaint.tests.menu-bar-manager.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        for role in roles { defaults.set(role.defaultPreferredPosition, forKey: role.preferredPositionKey) }
        for role in roles {
            suite.expectClose(defaults.double(forKey: role.preferredPositionKey), role.defaultPreferredPosition,
                              "persisted preferred position for \(role)")
        }

        suite.expect(!MenuBarToggleIconStyle.allCases.isEmpty, "MenuBarToggleIconStyle has styles")
        for style in MenuBarToggleIconStyle.allCases {
            suite.expect(!style.symbolName(expanded: true).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                         && !style.symbolName(expanded: false).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                         "\(style) provides non-empty SF Symbols")
        }
        for style in [MenuBarToggleIconStyle.chevron, .dot, .eye] {
            suite.expect(style.symbolName(expanded: true) != style.symbolName(expanded: false),
                         "\(style) distinguishes expanded vs collapsed")
        }
    }

    private static func testSystemItemsAndIDs(_ suite: TestSuite) {
        let immovable: [(String?, String, String?)] = [
            ("com.apple.controlcenter", "Control Center", "Clock"),
            (nil, "Control Center", "  clock  "),
            ("com.apple.menuextra.clock", "SystemUIServer", nil),
            ("com.apple.controlcenter", "Control Center", "BentoBox"),
            ("com.apple.controlcenter", "Control Center", "BentoBox-0"),
            ("com.apple.Siri", "Siri", "Siri"),
            ("com.apple.systemuiserver", "SystemUIServer", "Siri"),
            (nil, "Window Server", nil),
            (nil, "WindowServer", "Menubar"),
            ("com.apple.controlcenter", "Control Center", "AudioVideoModule"),
        ]
        for (b, o, t) in immovable {
            suite.expect(MenuBarManagerSupport.isImmovableSystemItem(bundleIdentifier: b, ownerName: o, title: t),
                         "\(o)/\(t ?? "") is immovable")
        }

        for t in ["WiFi", "Bluetooth", "Battery", "Sound", "FocusModes", "NowPlaying"] {
            suite.expect(!MenuBarManagerSupport.isImmovableSystemItem(
                bundleIdentifier: "com.apple.controlcenter", ownerName: "Control Center", title: t
            ), "Control Center \(t) is movable")
        }
        for (b, o, t) in [
            ("com.tinyspeck.slackmacgap", "Slack", "Slack" as String?),
            ("com.raycast.macos", "Raycast", nil),
            ("com.vorssaint.utils", "Vorssaint", "VorssaintMenuBarItem"),
            ("com.example.worldclock", "WorldClock", "Clock"),
        ] {
            suite.expect(!MenuBarManagerSupport.isImmovableSystemItem(bundleIdentifier: b, ownerName: o, title: t),
                         "\(o) is movable")
        }

        let id0 = MenuBarManagerSupport.stableItemID(bundleIdentifier: "com.raycast.macos", ownerName: "Raycast", title: "Item-0", occurrenceIndex: 0)
        let id1 = MenuBarManagerSupport.stableItemID(bundleIdentifier: "com.raycast.macos", ownerName: "Raycast", title: "Item-0", occurrenceIndex: 1)
        let id2 = MenuBarManagerSupport.stableItemID(bundleIdentifier: "com.raycast.macos", ownerName: "Raycast", title: "Item-0", occurrenceIndex: 2)
        suite.expect(id0 == "com.raycast.macos|Item-0" && id1 == "com.raycast.macos|Item-0#1" && id2 == "com.raycast.macos|Item-0#2",
                     "stableItemID disambiguates occurrences deterministically")
        suite.expect(MenuBarManagerSupport.stableItemID(bundleIdentifier: "com.tinyspeck.slackmacgap", ownerName: "Slack", title: nil, occurrenceIndex: 0) == "com.tinyspeck.slackmacgap|"
                     && MenuBarManagerSupport.stableItemID(bundleIdentifier: "com.tinyspeck.slackmacgap", ownerName: "Slack", title: nil, occurrenceIndex: 1) == "com.tinyspeck.slackmacgap|#1",
                     "nil titles disambiguate cleanly")
        suite.expect(MenuBarManagerSupport.stableItemID(bundleIdentifier: "   ", ownerName: "  Stats  ", title: "  CPU  ", occurrenceIndex: 0) == "Stats|CPU"
                     && MenuBarManagerSupport.stableItemID(bundleIdentifier: nil, ownerName: "", title: nil, occurrenceIndex: -1) == "unknown|",
                     "stableItemID trims whitespace and falls back to owner or unknown")

        for junk in [nil, "   ", "Item-0", "Item-42", "NSStatusItem", "StatusItem", "Window"] {
            suite.expect(MenuBarManagerSupport.meaningfulTitle(junk) == nil, "meaningfulTitle strips placeholder")
        }
        suite.expect(MenuBarManagerSupport.meaningfulTitle("  WiFi  ") == "WiFi", "meaningfulTitle keeps real titles")

        let labelCases: [(MenuBarItemSnapshot, String, String?)] = [
            (snap("a", owner: "Control Center", bundle: "com.apple.controlcenter", title: "WiFi"), "Wi-Fi", "Control Center"),
            (snap("b", owner: "Control Center", bundle: "com.apple.controlcenter", title: "BentoBox-0"), "Control Center", nil),
            (snap("c", owner: "SystemUIServer", bundle: "com.apple.systemuiserver", title: "Siri"), "Siri", nil),
            (snap("d", owner: "Slack", bundle: "com.tinyspeck.slackmacgap", title: "Slack"), "Slack", nil),
            (snap("e", owner: "Tunnel", bundle: "com.example.vpn", title: "Connected"), "Tunnel", "Connected"),
        ]
        for (item, name, sub) in labelCases {
            suite.expect(item.displayName == name && item.subtitle == sub, "snapshot labels match for \(name)")
        }
    }

    private static func testValidateControlOrder(_ suite: TestSuite) {
        let toggle = CGRect(x: 1100, y: 0, width: 24, height: 24)
        let expH = CGRect(x: 900, y: 0, width: 18, height: 24)
        let expAH = CGRect(x: 700, y: 0, width: 18, height: 24)
        let colH = CGRect(x: 918 - 10_000, y: 0, width: 10_000, height: 24)
        let colAH = CGRect(x: -9_200 - 10_000, y: 0, width: 10_000, height: 24)

        let cases: [(CGRect?, CGRect?, CGRect?, Bool, Bool, String)] = [
            (toggle, expH, expAH, true, true, "valid expanded 3-control order"),
            (toggle, expH, nil, false, true, "valid expanded 2-control order"),
            (toggle, colH, colAH, true, true, "valid collapsed 10_000pt 3-control order"),
            (toggle, colH, nil, false, true, "valid collapsed 2-control order"),
            (toggle, CGRect(x: 1140, y: 0, width: 18, height: 24), expAH, true, false, "hidden right of toggle fails"),
            (toggle, expH, CGRect(x: 960, y: 0, width: 18, height: 24), true, false, "alwaysHidden right of hidden fails"),
            (toggle, expH, CGRect(x: 960, y: 0, width: 18, height: 24), false, true, "alwaysHidden ignored when disabled"),
            (toggle, nil, CGRect(x: 1150, y: 0, width: 18, height: 24), true, false, "alwaysHidden right of toggle fails when hidden nil"),
            (toggle, .zero, .null, true, true, "empty/null separator frames ignored"),
        ]
        for (t, h, ah, enabled, expected, msg) in cases {
            suite.expect(MenuBarManagerSupport.validateControlOrder(toggleFrame: t, hiddenFrame: h,
                                                                    alwaysHiddenFrame: ah, alwaysHiddenEnabled: enabled) == expected, msg)
        }
    }

    private static func testClassifyItems(_ suite: TestSuite) {
        let toggle = CGRect(x: 1100, y: 0, width: 24, height: 24)
        let expH = CGRect(x: 900, y: 0, width: 18, height: 24)
        let expAH = CGRect(x: 700, y: 0, width: 18, height: 24)

        let rawExpanded = [
            raw(10, pid: 10, owner: "Control Center", bundle: "com.apple.controlcenter", title: "Clock", x: 1300),
            raw(11, pid: 11, owner: "Slack", bundle: "com.tinyspeck.slackmacgap", title: "Slack", x: 820),
            raw(12, pid: 12, owner: "Dropbox", bundle: "com.getdropbox.dropbox", title: "Dropbox", x: 620),
            raw(13, pid: 13, owner: "Raycast", bundle: "com.raycast.macos", title: nil, x: 960),
            raw(14, pid: 14, owner: "Docker", bundle: "com.docker.docker", title: "Docker", x: 760),
            raw(15, pid: 15, owner: "Tailscale", bundle: "io.tailscale.ipn.macos", title: "Tailscale", x: 560),
            raw(16, pid: 10, owner: "Control Center", bundle: "com.apple.controlcenter", title: "WiFi", x: 1220),
        ]
        let exp = MenuBarManagerSupport.classifyItems(rawExpanded, hiddenSeparatorFrame: expH,
                                                      alwaysHiddenSeparatorFrame: expAH, alwaysHiddenEnabled: true,
                                                      toggleFrame: toggle, previousSections: [:])
        suite.expect(exp.controlOrderValid
                     && exp.alwaysHidden.map(\.ownerName) == ["Tailscale", "Dropbox"]
                     && exp.hidden.map(\.ownerName) == ["Docker", "Slack"]
                     && exp.visible.map(\.displayName) == ["Raycast", "Wi-Fi", "Clock"]
                     && exp.allItems.count == rawExpanded.count
                     && exp.visible.last?.isMovable == false && exp.visible.first?.isMovable == true,
                     "expanded 3-section classification sorts left-to-right and marks immovable Clock")

        let nb = exp.neighbors(of: "com.docker.docker|Docker")
        suite.expect(exp.section(forItemID: "com.docker.docker|Docker") == .hidden
                     && nb.left == nil && nb.right?.id == "com.tinyspeck.slackmacgap|Slack",
                     "neighbors(of:) returns intra-section neighbors")

        let noAH = MenuBarManagerSupport.classifyItems(rawExpanded, hiddenSeparatorFrame: expH,
                                                       alwaysHiddenSeparatorFrame: expAH, alwaysHiddenEnabled: false,
                                                       toggleFrame: toggle, previousSections: [:])
        suite.expect(noAH.alwaysHidden.isEmpty
                     && noAH.hidden.map(\.ownerName) == ["Tailscale", "Dropbox", "Docker", "Slack"]
                     && noAH.visible.map(\.displayName) == ["Raycast", "Wi-Fi", "Clock"],
                     "disabling alwaysHidden folds off-left items into hidden")

        let colH = CGRect(x: 918 - 10_000, y: 0, width: 10_000, height: 24)
        let colAH = CGRect(x: -9_100 - 10_000, y: 0, width: 10_000, height: 24)
        let rawCol = [
            raw(20, pid: 20, owner: "Tailscale", bundle: "io.tailscale.ipn.macos", title: "Tailscale", x: -19_400, onScreen: false),
            raw(21, pid: 21, owner: "Dropbox", bundle: "com.getdropbox.dropbox", title: "Dropbox", x: -12_000, onScreen: false),
            raw(22, pid: 22, owner: "Slack", bundle: "com.tinyspeck.slackmacgap", title: "Slack", x: -11_000, onScreen: false),
            raw(23, pid: 23, owner: "Raycast", bundle: "com.raycast.macos", title: nil, x: 960, onScreen: true),
        ]
        let prev: [String: MenuBarSectionID] = [
            "io.tailscale.ipn.macos|Tailscale": .alwaysHidden, "com.getdropbox.dropbox|Dropbox": .alwaysHidden,
            "com.tinyspeck.slackmacgap|Slack": .hidden, "com.raycast.macos|": .visible,
        ]
        let col = MenuBarManagerSupport.classifyItems(rawCol, hiddenSeparatorFrame: colH, alwaysHiddenSeparatorFrame: colAH,
                                                      alwaysHiddenEnabled: true, toggleFrame: toggle, previousSections: prev)
        suite.expect(col.controlOrderValid && col.visible.map(\.ownerName) == ["Raycast"]
                     && col.alwaysHidden.map(\.ownerName) == ["Tailscale", "Dropbox"]
                     && col.hidden.map(\.ownerName) == ["Slack"],
                     "collapsed layout preserves ambiguous off-screen sections")

        let missingSep = MenuBarManagerSupport.classifyItems(rawCol, hiddenSeparatorFrame: nil, alwaysHiddenSeparatorFrame: nil,
                                                             alwaysHiddenEnabled: true, toggleFrame: toggle, previousSections: prev)
        suite.expect(missingSep.allItems.count == 4 && missingSep.visible.map(\.ownerName) == ["Raycast"]
                     && missingSep.hidden.map(\.ownerName) == ["Slack"]
                     && missingSep.alwaysHidden.map(\.ownerName) == ["Tailscale", "Dropbox"],
                     "missing hiddenSeparatorFrame restores prior off-screen sections without dropping items")

        let missingNoAH = MenuBarManagerSupport.classifyItems(rawCol, hiddenSeparatorFrame: nil, alwaysHiddenSeparatorFrame: nil,
                                                              alwaysHiddenEnabled: false, toggleFrame: toggle, previousSections: prev)
        suite.expect(missingNoAH.alwaysHidden.isEmpty && missingNoAH.hidden.count == 3 && missingNoAH.visible.count == 1,
                     "missing separator with alwaysHidden disabled folds prior alwaysHidden into hidden")

        let dupA = [
            raw(30, pid: 300, owner: "Stats", bundle: "eu.exelban.Stats", x: 1080),
            raw(31, pid: 300, owner: "Stats", bundle: "eu.exelban.Stats", x: 1020),
            raw(32, pid: 300, owner: "Stats", bundle: "eu.exelban.Stats", x: 1050),
        ]
        let layA = MenuBarManagerSupport.classifyItems(dupA, hiddenSeparatorFrame: expH, alwaysHiddenSeparatorFrame: nil,
                                                       alwaysHiddenEnabled: false, toggleFrame: toggle, previousSections: [:])
        let layB = MenuBarManagerSupport.classifyItems(Array(dupA.reversed()), hiddenSeparatorFrame: expH, alwaysHiddenSeparatorFrame: nil,
                                                       alwaysHiddenEnabled: false, toggleFrame: toggle, previousSections: [:])
        suite.expect(layA.visible.map(\.id) == ["eu.exelban.Stats|", "eu.exelban.Stats|#1", "eu.exelban.Stats|#2"]
                     && layA.visible.map(\.id) == layB.visible.map(\.id)
                     && layA.visible.map(\.windowID) == [31, 32, 30],
                     "duplicate nil-title items receive order-independent deterministic IDs")

        // Negative-X secondary display spanning [-1920, 0].
        let negMinX: CGFloat = -1_920
        let negToggle = CGRect(x: -100, y: 0, width: 24, height: 24)
        let negColH = CGRect(x: -300 - 10_000, y: 0, width: 10_000, height: 24)
        let negColAH = CGRect(x: -10_500 - 10_000, y: 0, width: 10_000, height: 24)
        let negRaw = [
            raw(40, pid: 40, owner: "Raycast", bundle: "com.raycast.macos", x: -200, onScreen: true),
            raw(41, pid: 41, owner: "Slack", bundle: "com.tinyspeck.slackmacgap", title: "Slack", x: -11_200, onScreen: false),
            raw(42, pid: 42, owner: "Tailscale", bundle: "io.tailscale.ipn.macos", title: "Tailscale", x: -21_000, onScreen: false),
        ]
        let negPrev: [String: MenuBarSectionID] = [
            "com.raycast.macos|": .hidden, "com.tinyspeck.slackmacgap|Slack": .hidden, "io.tailscale.ipn.macos|Tailscale": .alwaysHidden,
        ]
        let negNil = MenuBarManagerSupport.classifyItems(negRaw, hiddenSeparatorFrame: nil, alwaysHiddenSeparatorFrame: nil,
                                                         alwaysHiddenEnabled: true, toggleFrame: negToggle,
                                                         previousSections: negPrev, screenMinX: negMinX)
        suite.expect(negNil.visible.map(\.ownerName) == ["Raycast"]
                     && negNil.hidden.map(\.ownerName) == ["Slack"]
                     && negNil.alwaysHidden.map(\.ownerName) == ["Tailscale"],
                     "negative-X display keeps on-screen item visible even when frame.maxX < 0")
        let negCol = MenuBarManagerSupport.classifyItems(negRaw, hiddenSeparatorFrame: negColH, alwaysHiddenSeparatorFrame: negColAH,
                                                         alwaysHiddenEnabled: true, toggleFrame: negToggle,
                                                         previousSections: negPrev, screenMinX: negMinX)
        suite.expect(negCol.controlOrderValid && negCol.visible.map(\.ownerName) == ["Raycast"]
                     && negCol.hidden.map(\.ownerName) == ["Slack"]
                     && negCol.alwaysHidden.map(\.ownerName) == ["Tailscale"],
                     "collapsed controls classify negative-X display items accurately")
    }

    private static func testSecondaryBar(_ suite: TestSuite) {
        suite.expect(MenuBarManagerSupport.shouldUseSecondaryBar(mode: .automatic, hasNotch: true)
                     && !MenuBarManagerSupport.shouldUseSecondaryBar(mode: .automatic, hasNotch: false)
                     && MenuBarManagerSupport.shouldUseSecondaryBar(mode: .always, hasNotch: false)
                     && !MenuBarManagerSupport.shouldUseSecondaryBar(mode: .never, hasNotch: true),
                     "secondary bar policy honors automatic/always/never")

        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982), vis = CGRect(x: 0, y: 0, width: 1512, height: 944)
        let size = CGSize(width: 240, height: 36), barRect = CGRect(x: 0, y: 944, width: 1512, height: 38)
        let c = MenuBarManagerSupport.secondaryBarFrame(contentSize: size, anchorMidX: 900, screenFrame: screen, visibleFrame: vis, menuBarHeight: 38, notchRect: nil)
        suite.expectClose(Double(c.midX), 900, "secondary bar centers on anchorMidX")
        suite.expectClose(Double(c.maxY), Double(barRect.minY - 6), "secondary bar sits 6pt below menu bar")
        suite.expect(!c.intersects(barRect) && c.size == size, "secondary bar preserves size without overlapping bar")

        let left = MenuBarManagerSupport.secondaryBarFrame(contentSize: size, anchorMidX: 20, screenFrame: screen, visibleFrame: vis, menuBarHeight: 38, notchRect: nil)
        let right = MenuBarManagerSupport.secondaryBarFrame(contentSize: size, anchorMidX: 1500, screenFrame: screen, visibleFrame: vis, menuBarHeight: 38, notchRect: nil)
        suite.expectClose(Double(left.minX), 8, "secondary bar clamps left edge")
        suite.expectClose(Double(right.maxX), 1504, "secondary bar clamps right edge")

        let notch = CGRect(x: 656, y: 938, width: 200, height: 44)
        let below = MenuBarManagerSupport.secondaryBarFrame(contentSize: size, anchorMidX: 756, screenFrame: screen, visibleFrame: vis, menuBarHeight: 34, notchRect: notch)
        suite.expectClose(Double(below.maxY), Double(notch.minY - 6), "secondary bar clears deeper notch")
        suite.expect(!below.intersects(notch) && !below.intersects(barRect), "secondary bar avoids notch overlap")

        let ext = MenuBarManagerSupport.secondaryBarFrame(
            contentSize: size, anchorMidX: 1590,
            screenFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1580, y: 0, width: 1852, height: 1055), menuBarHeight: 25, notchRect: nil
        )
        suite.expectClose(Double(ext.minX), 1588, "secondary bar respects non-zero visibleFrame origin")
    }

    private static func testMoveTargetPoint(_ suite: TestSuite) {
        let ahSep = CGRect(x: 700, y: 0, width: 18, height: 24), hSep = CGRect(x: 900, y: 0, width: 18, height: 24)
        let layout = MenuBarLayoutState(
            visible: [snap("visA", owner: "Raycast", x: 960), snap("visClock", owner: "Control Center", bundle: "com.apple.controlcenter", title: "Clock", x: 1200, w: 60, movable: false)],
            hidden: [snap("hidA", owner: "Docker", x: 760, section: .hidden), snap("hidB", owner: "Slack", x: 840, section: .hidden)],
            alwaysHidden: [snap("ahA", owner: "Tailscale", x: 620, section: .alwaysHidden), snap("ahB", owner: "Dropbox", x: 660, section: .alwaysHidden)],
            controlOrderValid: true
        )
        let pt: (MenuBarMoveDestination, MenuBarLayoutState, CGRect?, CGRect?) -> CGPoint? = {
            MenuBarManagerSupport.moveTargetPoint(for: $0, layout: $1, hiddenSeparatorFrame: $2, alwaysHiddenSeparatorFrame: $3)
        }
        let cases: [(MenuBarMoveDestination, MenuBarLayoutState, CGRect?, CGRect?, CGPoint?, String)] = [
            (.leftOf(itemID: "hidB"), layout, hSep, ahSep, CGPoint(x: 840, y: 12), ".leftOf targets minX"),
            (.rightOf(itemID: "hidB"), layout, hSep, ahSep, CGPoint(x: 864, y: 12), ".rightOf targets maxX"),
            (.leftOf(itemID: "missing"), layout, hSep, ahSep, nil, "unknown itemID returns nil"),
            (.intoSection(.visible, atStart: true), layout, hSep, ahSep, CGPoint(x: hSep.maxX + 2, y: 12), "visible start"),
            (.intoSection(.visible, atStart: false), layout, hSep, ahSep, CGPoint(x: 984, y: 12), "visible end skips immovable Clock"),
            (.intoSection(.hidden, atStart: true), layout, hSep, ahSep, CGPoint(x: ahSep.maxX + 2, y: 12), "hidden start"),
            (.intoSection(.hidden, atStart: false), layout, hSep, ahSep, CGPoint(x: hSep.minX - 2, y: 12), "hidden end"),
            (.intoSection(.alwaysHidden, atStart: true), layout, hSep, ahSep, CGPoint(x: 620, y: 12), "alwaysHidden start"),
            (.intoSection(.alwaysHidden, atStart: false), layout, hSep, ahSep, CGPoint(x: ahSep.minX - 2, y: 12), "alwaysHidden end"),
            (.intoSection(.visible, atStart: true), .empty, hSep, ahSep, CGPoint(x: hSep.maxX + 4, y: 12), "empty visible"),
            (.intoSection(.hidden, atStart: false), .empty, hSep, ahSep, CGPoint(x: (ahSep.maxX + hSep.minX) / 2, y: 12), "empty hidden midpoint"),
            (.intoSection(.alwaysHidden, atStart: true), .empty, hSep, ahSep, CGPoint(x: ahSep.minX - 4, y: 12), "empty alwaysHidden"),
            (.intoSection(.visible, atStart: true), .empty, nil, nil, nil, "empty layout with nil separators returns nil"),
        ]
        for (dest, lay, h, ah, expected, msg) in cases { suite.expect(pt(dest, lay, h, ah) == expected, msg) }
    }

    private static func testSearchAndRanking(_ suite: TestSuite) {
        let exact = snap("ray", owner: "Ray", bundle: "com.example.ray")
        let prefix = snap("raycast", owner: "Raycast", bundle: "com.raycast.macos")
        let word = snap("xray-tool", owner: "Super Ray", bundle: "com.example.super")
        let sub = snap("array", owner: "ArrayList", bundle: "com.example.array")
        let cafe = snap("cafe", owner: "Café", bundle: "com.example.cafe")
        let slack = snap("slack", owner: "Slack", bundle: "com.tinyspeck.slackmacgap")
        let all = [slack, sub, word, prefix, exact, cafe]

        suite.expect(MenuBarManagerSupport.searchScore(query: "", item: exact) == 0
                     && MenuBarManagerSupport.filterAndRank(items: all, query: "  \t ") == all,
                     "empty/whitespace query scores 0 and preserves order")
        if let e = MenuBarManagerSupport.searchScore(query: "ray", item: exact),
           let p = MenuBarManagerSupport.searchScore(query: "ray", item: prefix),
           let w = MenuBarManagerSupport.searchScore(query: "ray", item: word),
           let s = MenuBarManagerSupport.searchScore(query: "ray", item: sub) {
            suite.expect(e > p && p > w && w > s, "exact > prefix > word-boundary > substring")
        } else {
            suite.expect(false, "all ray variants should score")
        }
        suite.expect(MenuBarManagerSupport.filterAndRank(items: all, query: "RAY").map(\.id) == ["ray", "raycast", "xray-tool", "array"]
                     && MenuBarManagerSupport.searchScore(query: "cafe", item: cafe) != nil
                     && MenuBarManagerSupport.filterAndRank(items: all, query: "CAFÉ").map(\.id) == ["cafe"]
                     && MenuBarManagerSupport.searchScore(query: "zzzzzz", item: exact) == nil
                     && MenuBarManagerSupport.filterAndRank(items: all, query: "zzzzzz").isEmpty,
                     "case/diacritic insensitive search excludes non-matches")
    }

    private static func testMoveHistory(_ suite: TestSuite) {
        let rBoth = MenuBarMoveRecord(itemID: "i", previousSection: .hidden, previousRightNeighborID: "R", previousLeftNeighborID: "L", appliedDestination: .intoSection(.visible, atStart: true))
        let rLeft = MenuBarMoveRecord(itemID: "i", previousSection: .hidden, previousRightNeighborID: nil, previousLeftNeighborID: "L", appliedDestination: .intoSection(.visible, atStart: true))
        let rNone = MenuBarMoveRecord(itemID: "i", previousSection: .alwaysHidden, previousRightNeighborID: nil, previousLeftNeighborID: nil, appliedDestination: .intoSection(.visible, atStart: false))
        suite.expect(rBoth.inverseDestination == .leftOf(itemID: "R")
                     && rLeft.inverseDestination == .rightOf(itemID: "L")
                     && rNone.inverseDestination == .intoSection(.alwaysHidden, atStart: false),
                     "inverseDestination prefers right neighbor, then left neighbor, then section")

        var hist = MenuBarMoveHistory(maxDepth: 3)
        suite.expect(!hist.canUndo && !hist.canRedo && hist.popUndo() == nil && hist.popRedo() == nil, "fresh history is empty")
        let rec: (Int) -> MenuBarMoveRecord = {
            MenuBarMoveRecord(itemID: "item-\($0)", previousSection: .visible, previousRightNeighborID: nil,
                              previousLeftNeighborID: nil, appliedDestination: .intoSection(.hidden, atStart: false))
        }
        let (r1, r2, r3, r4, r5) = (rec(1), rec(2), rec(3), rec(4), rec(5))
        hist.record(r1); hist.record(r2)
        suite.expect(hist.canUndo && !hist.canRedo && hist.popUndo() == r2 && hist.canRedo && hist.popRedo() == r2,
                     "push/undo/redo round-trip")
        _ = hist.popUndo(); hist.record(r3)
        suite.expect(!hist.canRedo && hist.undoStack == [r1, r3], "new record clears redoStack")
        hist.record(r4); hist.record(r5)
        suite.expect(hist.undoStack == [r3, r4, r5], "bounded maxDepth evicts oldest")
        hist.clear()
        suite.expect(!hist.canUndo && !hist.canRedo, "clear empties stacks")

        var minHist = MenuBarMoveHistory(maxDepth: 0)
        minHist.record(r1); minHist.record(r2)
        suite.expect(minHist.maxDepth == 1 && minHist.undoStack == [r2], "non-positive maxDepth clamps to 1")
    }

    private static func testConflictsEmptySpaceAndClamping(_ suite: TestSuite) {
        let conflicts = [
            ("com.jordanbaird.Ice", "Ice"), ("com.stonerl.Thaw", "Thaw"), ("com.thaw-app.Thaw", "Thaw"),
            ("com.surteesstudios.Bartender", "Bartender"), ("com.surteesstudios.Bartender5", "Bartender"),
            ("com.dwarvesv.minimalbar", "Hidden Bar"), ("com.mortenjust.Dozer", "Dozer"),
        ]
        for (bundle, name) in conflicts {
            suite.expect(MenuBarManagerSupport.detectConflictingManager(runningBundleIDs: ["com.apple.finder", "  \(bundle)  "]) == name,
                         "detects \(name)")
        }
        suite.expect(MenuBarManagerSupport.detectConflictingManager(runningBundleIDs: ["com.vorssaint.utils", "com.apple.finder"]) == nil
                     && MenuBarManagerSupport.detectConflictingManager(runningBundleIDs: []) == nil,
                     "ignores Vorssaint and ordinary apps")

        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let notch = CGRect(x: 656, y: 0, width: 200, height: 38)
        let occ = [CGRect(x: 1100, y: 0, width: 24, height: 38), CGRect(x: 1200, y: 0, width: 32, height: 38)]
        let emptyAt: (CGPoint, CGRect, CGFloat) -> Bool = { p, s, h in
            MenuBarManagerSupport.isPointInEmptyMenuBarSpace(p, screenCGFrame: s, menuBarHeight: h,
                                                             occupiedItemFrames: occ, leftMenuMaxX: 420, notchRectCG: notch)
        }
        suite.expect(emptyAt(CGPoint(x: 520, y: 18), screen, 38)
                     && emptyAt(CGPoint(x: 960, y: 12), screen, 38)
                     && !emptyAt(CGPoint(x: 520, y: 40), screen, 38)
                     && !emptyAt(CGPoint(x: 200, y: 18), screen, 38)
                     && !emptyAt(CGPoint(x: 420, y: 18), screen, 38)
                     && !emptyAt(CGPoint(x: 1112, y: 18), screen, 38)
                     && !emptyAt(CGPoint(x: 750, y: 18), screen, 38)
                     && !emptyAt(CGPoint(x: 520, y: 10), screen, 0)
                     && !emptyAt(CGPoint(x: 520, y: 10), .zero, 38),
                     "isPointInEmptyMenuBarSpace handles gaps, menus, notch, items, and degenerate inputs")

        suite.expectClose(MenuBarManagerSupport.clampRehideDelay(-5), MenuBarManagerSupport.minRehideDelay, "rehide min")
        suite.expectClose(MenuBarManagerSupport.clampRehideDelay(12.5), 12.5, "rehide mid")
        suite.expectClose(MenuBarManagerSupport.clampRehideDelay(60), MenuBarManagerSupport.maxRehideDelay, "rehide max")
        suite.expectClose(MenuBarManagerSupport.clampHoverDelay(0.01), MenuBarManagerSupport.minHoverDelay, "hover min")
        suite.expectClose(MenuBarManagerSupport.clampHoverDelay(0.35), 0.35, "hover mid")
        suite.expectClose(MenuBarManagerSupport.clampHoverDelay(5.0), MenuBarManagerSupport.maxHoverDelay, "hover max")
        for nf in [Double.nan, .infinity, -.infinity] {
            suite.expectClose(MenuBarManagerSupport.clampRehideDelay(nf), MenuBarManagerSupport.defaultRehideDelay, "rehide non-finite")
            suite.expectClose(MenuBarManagerSupport.clampHoverDelay(nf), MenuBarManagerSupport.defaultHoverDelay, "hover non-finite")
        }
        suite.expect(MenuBarManagerSupport.clampItemSpacing(-10) == 0
                     && MenuBarManagerSupport.clampItemSpacing(8) == 8
                     && MenuBarManagerSupport.clampItemSpacing(50) == 24,
                     "clampItemSpacing bounds [0, 24]")

        // macOS 27 spacer chunking stays under MenuBarAgent's 1000pt single-item cap and fits within available gap.
        let narrow = MenuBarManagerSupport.macOS27SpacerLengths(availableGap: 680)
        let wide = MenuBarManagerSupport.macOS27SpacerLengths(availableGap: 1860)
        suite.expect(narrow.count == 1 && narrow[0] <= MenuBarManagerSupport.macOS27MaxSingleSpacerLength && narrow[0] >= 600,
                     "narrow notch display uses single macOS 27 spacer")
        suite.expect(wide.count == 2 && wide.allSatisfy { $0 <= MenuBarManagerSupport.macOS27MaxSingleSpacerLength }
                     && wide.reduce(0, +) + CGFloat(wide.count) * MenuBarManagerSupport.macOS27SlotPadding <= 1860,
                     "wide display splits macOS 27 spacer across two chunks fitting inside gap")
        suite.expect(MenuBarManagerSupport.isImmovableSystemItem(
            bundleIdentifier: "com.apple.menuextra.controlcenter", ownerName: "Control Center", title: "Control Center"
        ), "macOS 27 Control Center menuextra is immovable")
        suite.expect(snap("pw", owner: "PasswordsMenuBarExtra", title: nil).displayName == "Passwords"
                     && snap("ss", owner: "SSMenuAgent", title: nil).displayName == "Screen Sharing",
                     "humanizes macOS 27 PasswordsMenuBarExtra and SSMenuAgent names")

        let spacingDomain = "MenuBarManagerFullTests." + UUID().uuidString
        let spacingDefaults = UserDefaults(suiteName: spacingDomain)!
        defer { spacingDefaults.removePersistentDomain(forName: spacingDomain) }
        var resetCalls = 0
        suite.expect(!MenuBarManagerSupport.restoreSystemSpacingIfManaged(in: spacingDefaults) { resetCalls += 1 }
                     && resetCalls == 0,
                     "uninstall never clears global menu bar spacing when Vorssaint did not write it")
        spacingDefaults.set(true, forKey: DefaultsKey.menuBarSpacingManagedByApp)
        suite.expect(MenuBarManagerSupport.restoreSystemSpacingIfManaged(in: spacingDefaults) { resetCalls += 1 }
                     && resetCalls == 1
                     && !spacingDefaults.bool(forKey: DefaultsKey.menuBarSpacingManagedByApp)
                     && SettingsBackupSupport.machineStateKeys.contains(DefaultsKey.menuBarSpacingManagedByApp),
                     "uninstall restores global menu bar spacing when Vorssaint modified it and keeps the flag local")
    }
}
