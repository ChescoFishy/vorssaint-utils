// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

enum MenuBarManagerTests {
    static func run(_ suite: TestSuite) {
        testRolesAndStyles(suite)
        testDividerOrderValidation(suite)
        testSections(suite)
        testPositionMigration(suite)
        testConflictsHoverAndClamping(suite)
    }

    private static func testRolesAndStyles(_ suite: TestSuite) {
        let roles = MenuBarControlRole.allCases
        suite.expect(roles.count == 3
                     && Set(roles.map(\.autosaveName)).count == 3
                     && Set(roles.map(\.preferredPositionKey)).count == 3,
                     "MenuBarControlRole has 3 unique deterministic roles")
        for role in roles {
            suite.expect(role.autosaveName.hasPrefix(MenuBarControlRole.identifierPrefix)
                         && role.preferredPositionKey == "NSStatusItem Preferred Position \(role.autosaveName)",
                         "role \(role.rawValue) has deterministic autosaveName and preferredPositionKey")
        }
        suite.expect(MenuBarControlRole.toggle.defaultPreferredPosition > 0
                     && MenuBarControlRole.toggle.defaultPreferredPosition < MenuBarControlRole.hiddenSeparator.defaultPreferredPosition
                     && MenuBarControlRole.hiddenSeparator.defaultPreferredPosition < MenuBarControlRole.alwaysHiddenSeparator.defaultPreferredPosition,
                     "default preferred positions place toggle rightmost, hiddenSeparator immediately left, alwaysHidden leftmost")
        suite.expect(MenuBarControlRole.hiddenSeparator.defaultPreferredPosition - MenuBarControlRole.toggle.defaultPreferredPosition <= 2,
                     "hiddenSeparator sits immediately adjacent to toggle by default")

        for style in MenuBarToggleIconStyle.allCases {
            let collapsed = style.symbolName(expanded: false)
            let expanded = style.symbolName(expanded: true)
            suite.expect(!collapsed.isEmpty && !expanded.isEmpty,
                         "toggle icon style \(style.rawValue) provides valid SF Symbols")
        }
        suite.expect(MenuBarToggleIconStyle.chevron.symbolName(expanded: false) == "chevron.left"
                     && MenuBarToggleIconStyle.chevron.symbolName(expanded: true) == "chevron.right",
                     "single chevron uses chevron.left / chevron.right")
        suite.expect(MenuBarToggleIconStyle.doubleChevron.symbolName(expanded: false) == "chevron.left.2"
                     && MenuBarToggleIconStyle.doubleChevron.symbolName(expanded: true) == "chevron.right.2",
                     "double chevron uses chevron.left.2 / chevron.right.2")
    }

    private static func testDividerOrderValidation(_ suite: TestSuite) {
        let toggle = CGRect(x: 1100, y: 0, width: 24, height: 24)
        let hidden = CGRect(x: 1080, y: 0, width: 16, height: 24)
        let alwaysHidden = CGRect(x: 920, y: 0, width: 16, height: 24)

        suite.expect(MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle, hiddenFrame: hidden, alwaysHiddenFrame: alwaysHidden, alwaysHiddenEnabled: true
        ), "valid left-to-right divider order passes")

        suite.expect(!MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle, hiddenFrame: CGRect(x: 1140, y: 0, width: 16, height: 24),
            alwaysHiddenFrame: alwaysHidden, alwaysHiddenEnabled: true
        ), "hidden separator right of toggle fails validation")

        suite.expect(!MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle, hiddenFrame: hidden,
            alwaysHiddenFrame: CGRect(x: 1090, y: 0, width: 16, height: 24), alwaysHiddenEnabled: true
        ), "always-hidden separator right of hidden fails validation")

        suite.expect(MenuBarManagerSupport.validateControlOrder(
            toggleFrame: toggle, hiddenFrame: hidden,
            alwaysHiddenFrame: CGRect(x: 1200, y: 0, width: 16, height: 24), alwaysHiddenEnabled: false
        ), "always-hidden frame ignored when disabled")

        suite.expect(MenuBarManagerSupport.validateControlOrder(
            toggleFrame: nil, hiddenFrame: nil, alwaysHiddenFrame: nil, alwaysHiddenEnabled: true
        ), "missing frames default to valid")
    }

    private static func testSections(_ suite: TestSuite) {
        let app = MenuBarOwner.application("test")
        let cpu = MenuBarOwner.local("cpu")
        let ram = MenuBarOwner.local("ram")
        let sound = MenuBarOwner.system(5)
        let positions: [MenuBarOwner: CGFloat] = [app: 810, cpu: 900, ram: 970, sound: 1050]
        let layout = MenuBarSections(positions: positions, toggle: 950, always: 850)
        suite.expect(layout?.concealed(expanded: false, alwaysExpanded: false) == [app, cpu],
                     "collapse hides both sections and preserves visible items")
        suite.expect(layout?.concealed(expanded: true, alwaysExpanded: false) == [app],
                     "ordinary click keeps the always-hidden items out of the bar")
        suite.expect(layout?.concealed(expanded: true, alwaysExpanded: true) == [],
                     "Option-click reveals both sections")
        suite.expect(MenuBarSections(positions: positions, toggle: 1100, always: nil)?.hidden == [app, cpu, ram, sound],
                     "without the second divider everything left of the chevron hides")
        suite.expect(MenuBarSections(positions: positions, toggle: 800, always: 900) == nil,
                     "an inverted divider fails open")
        suite.expect(MenuBarSections(positions: positions, toggle: 810, always: nil)?.hidden.isEmpty == true,
                     "an empty section needs no visibility restriction")
        for language in AppLanguage.allCases {
            let strings = FeatureStrings.menuBarManager(language)
            let titles = MenuBarToggleIconStyle.allCases.map { strings.title(for: $0) }
            suite.expect(titles.count == 7 && Set(titles).count == 7 && !titles.contains("")
                         && !strings.unavailable.isEmpty && !strings.agentHint.isEmpty,
                         "shared menu and Settings picker has seven localized choices for \(language)")
        }
    }

    private static func testPositionMigration(_ suite: TestSuite) {
        let domain = "MenuBarManagerTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let toggle = MenuBarControlRole.toggle.preferredPositionKey
        let divider = MenuBarControlRole.hiddenSeparator.preferredPositionKey
        let filler = "NSStatusItem Preferred Position VorssaintMenuBarManager.filler.2"
        let other = "NSStatusItem Preferred Position VorssaintMenuBarItem"
        defaults.set(95, forKey: toggle)
        defaults.set(260, forKey: divider)
        defaults.set(261, forKey: filler)
        defaults.set(414, forKey: other)
        MenuBarManagerSupport.preparePositions(in: defaults)
        suite.expect(defaults.double(forKey: toggle) == 200 && defaults.double(forKey: divider) == 201
                     && defaults.object(forKey: filler) == nil && defaults.integer(forKey: other) == 414,
                     "migration repairs split controls and removes only manager filler positions")
        defaults.set(470, forKey: toggle)
        MenuBarManagerSupport.preparePositions(in: defaults)
        suite.expect(defaults.double(forKey: toggle) == 470, "migration preserves a subsequent native drag")
        MenuBarManagerSupport.preparePositions(in: defaults, reset: true)
        suite.expect(defaults.double(forKey: toggle) == 200 && defaults.integer(forKey: other) == 414,
                     "explicit reset restores just the manager controls")
    }

    private static func testConflictsHoverAndClamping(_ suite: TestSuite) {
        let conflicts: [(String, String)] = [
            ("com.jordanbaird.Ice", "Ice"), ("com.stonerl.Thaw", "Thaw"), ("com.thaw-app.Thaw", "Thaw"),
            ("com.surteesstudios.Bartender", "Bartender"), ("com.surteesstudios.Bartender-setapp", "Bartender"),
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
        let emptyAt: (CGPoint, CGRect, CGFloat) -> Bool = { p, s, h in
            MenuBarManagerSupport.isPointInEmptyMenuBarSpace(
                p, screenCGFrame: s, menuBarHeight: h,
                leftMenuMaxX: 420, rightBoundaryMinX: 1100, notchRectCG: notch
            )
        }
        suite.expect(emptyAt(CGPoint(x: 520, y: 18), screen, 38)
                     && emptyAt(CGPoint(x: 960, y: 12), screen, 38)
                     && !emptyAt(CGPoint(x: 520, y: 40), screen, 38)
                     && !emptyAt(CGPoint(x: 200, y: 18), screen, 38)
                     && !emptyAt(CGPoint(x: 420, y: 18), screen, 38)
                     && !emptyAt(CGPoint(x: 1100, y: 18), screen, 38)
                     && !emptyAt(CGPoint(x: 750, y: 18), screen, 38)
                     && !emptyAt(CGPoint(x: 520, y: 10), screen, 0)
                     && !emptyAt(CGPoint(x: 520, y: 10), .zero, 38),
                     "isPointInEmptyMenuBarSpace handles gaps, menus, notch, toggle boundary, and degenerate inputs")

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
    }
}
