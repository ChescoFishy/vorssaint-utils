// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import CoreGraphics
import Foundation

enum MenuBarManagerTests {
    static func run(_ suite: TestSuite) {
        let expectedPermissions: [AppPermission]
        if #available(macOS 27, *) {
            expectedPermissions = [.accessibility]
        } else {
            expectedPermissions = []
        }
        suite.expect(AppFeature.menuBarManager.permissions == expectedPermissions
                     && AppFeature.menuBarManager.onboardingPermissions == expectedPermissions
                     && AppFeature.onboardingPermissions(for: [.menuBarManager]) == expectedPermissions,
                     "menu bar manager aligns its runtime and onboarding permissions")

        let roles = MenuBarControlRole.allCases
        suite.expect(roles.count == 3 && Set(roles.map(\.autosaveName)).count == 3 && Set(roles.map(\.preferredPositionKey)).count == 3,
                     "MenuBarControlRole has 3 unique deterministic roles")
        for role in roles {
            suite.expect(role.autosaveName.hasPrefix(MenuBarControlRole.identifierPrefix)
                         && role.preferredPositionKey == "NSStatusItem Preferred Position \(role.autosaveName)",
                         "role \(role.rawValue) has deterministic keys")
        }
        suite.expect(MenuBarControlRole.toggle.defaultPreferredPosition > 0
                     && MenuBarControlRole.toggle.defaultPreferredPosition < MenuBarControlRole.hiddenSeparator.defaultPreferredPosition
                     && MenuBarControlRole.hiddenSeparator.defaultPreferredPosition < MenuBarControlRole.alwaysHiddenSeparator.defaultPreferredPosition
                     && MenuBarControlRole.hiddenSeparator.defaultPreferredPosition - MenuBarControlRole.toggle.defaultPreferredPosition <= 2,
                     "default preferred positions are ordered and adjacent")

        for style in MenuBarToggleIconStyle.allCases {
            suite.expect(!style.symbolName(expanded: false).isEmpty && !style.symbolName(expanded: true).isEmpty,
                         "style \(style.rawValue) has valid SF Symbols")
        }
        suite.expect(MenuBarToggleIconStyle.chevron.symbolName(expanded: false) == "chevron.left"
                     && MenuBarToggleIconStyle.chevron.symbolName(expanded: true) == "chevron.right"
                     && MenuBarToggleIconStyle.doubleChevron.symbolName(expanded: false) == "chevron.left.2"
                     && MenuBarToggleIconStyle.doubleChevron.symbolName(expanded: true) == "chevron.right.2",
                     "single and double chevrons use exact SF Symbols")

        let toggle = CGRect(x: 1100, y: 0, width: 24, height: 24), hidden = CGRect(x: 1080, y: 0, width: 16, height: 24), ah = CGRect(x: 920, y: 0, width: 16, height: 24)
        suite.expect(MenuBarManagerSupport.validateControlOrder(toggleFrame: toggle, hiddenFrame: hidden, alwaysHiddenFrame: ah, alwaysHiddenEnabled: true), "valid order passes")
        suite.expect(!MenuBarManagerSupport.validateControlOrder(toggleFrame: toggle, hiddenFrame: CGRect(x: 1140, y: 0, width: 16, height: 24), alwaysHiddenFrame: ah, alwaysHiddenEnabled: true), "hidden right of toggle fails")
        suite.expect(!MenuBarManagerSupport.validateControlOrder(toggleFrame: toggle, hiddenFrame: hidden, alwaysHiddenFrame: CGRect(x: 1090, y: 0, width: 16, height: 24), alwaysHiddenEnabled: true), "always-hidden right of hidden fails")
        suite.expect(MenuBarManagerSupport.validateControlOrder(toggleFrame: toggle, hiddenFrame: hidden, alwaysHiddenFrame: CGRect(x: 1200, y: 0, width: 16, height: 24), alwaysHiddenEnabled: false), "always-hidden ignored when disabled")
        suite.expect(MenuBarManagerSupport.validateControlOrder(toggleFrame: nil, hiddenFrame: nil, alwaysHiddenFrame: nil, alwaysHiddenEnabled: true), "missing frames default valid")

        let app = MenuBarOwner.application("test"), cpu = MenuBarOwner.local("cpu"), ram = MenuBarOwner.local("ram"), sound = MenuBarOwner.system(5)
        let positions: [MenuBarOwner: CGFloat] = [app: 810, cpu: 900, ram: 970, sound: 1050]
        let layout = MenuBarSections(positions: positions, toggle: 950, always: 850)
        suite.expect(layout?.concealed(expanded: false, alwaysExpanded: false) == [app, cpu], "collapse hides both sections")
        suite.expect(layout?.concealed(expanded: true, alwaysExpanded: false) == [app], "regular expand keeps always-hidden")
        suite.expect(layout?.concealed(expanded: true, alwaysExpanded: true) == [], "Option-click reveals all")
        suite.expect(MenuBarSections(positions: positions, toggle: 1100, always: nil)?.hidden == [app, cpu, ram, sound], "single divider hides everything left")
        suite.expect(MenuBarSections(positions: positions, toggle: 800, always: 900) == nil, "inverted divider fails open")
        suite.expect(MenuBarSections(positions: positions, toggle: 810, always: nil)?.hidden.isEmpty == true, "empty section needs no filter")
        for language in AppLanguage.allCases {
            let s = FeatureStrings.menuBarManager(language), titles = MenuBarToggleIconStyle.allCases.map { s.title(for: $0) }
            suite.expect(titles.count == 7 && Set(titles).count == 7 && !titles.contains("") && !s.unavailable.isEmpty && !s.agentHint.isEmpty,
                         "localized picker strings complete for \(language)")
        }

        let domain = "MenuBarManagerTests." + UUID().uuidString, defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let tKey = MenuBarControlRole.toggle.preferredPositionKey, dKey = MenuBarControlRole.hiddenSeparator.preferredPositionKey
        let fKey = "NSStatusItem Preferred Position VorssaintMenuBarManager.filler.2", oKey = "NSStatusItem Preferred Position VorssaintMenuBarItem"
        defaults.set(95, forKey: tKey); defaults.set(260, forKey: dKey); defaults.set(261, forKey: fKey); defaults.set(414, forKey: oKey)
        MenuBarManagerSupport.preparePositions(in: defaults)
        suite.expect(defaults.double(forKey: tKey) == 200 && defaults.double(forKey: dKey) == 201 && defaults.object(forKey: fKey) == nil && defaults.integer(forKey: oKey) == 414,
                     "migration repairs manager controls and preserves app items")
        defaults.set(470, forKey: tKey); MenuBarManagerSupport.preparePositions(in: defaults)
        suite.expect(defaults.double(forKey: tKey) == 470, "migration preserves native drag")
        MenuBarManagerSupport.preparePositions(in: defaults, reset: true)
        suite.expect(defaults.double(forKey: tKey) == 200 && defaults.integer(forKey: oKey) == 414, "reset restores only manager controls")

        for (bundle, name) in [("com.jordanbaird.Ice", "Ice"), ("com.stonerl.Thaw", "Thaw"), ("com.thaw-app.Thaw", "Thaw"),
                               ("com.surteesstudios.Bartender", "Bartender"), ("com.surteesstudios.Bartender-setapp", "Bartender"),
                               ("com.dwarvesv.minimalbar", "Hidden Bar"), ("com.mortenjust.Dozer", "Dozer")] {
            suite.expect(MenuBarManagerSupport.detectConflictingManager(runningBundleIDs: ["com.apple.finder", "  \(bundle)  "]) == name, "detects \(name)")
        }
        suite.expect(MenuBarManagerSupport.detectConflictingManager(runningBundleIDs: ["com.vorssaint.utils", "com.apple.finder"]) == nil
                     && MenuBarManagerSupport.detectConflictingManager(runningBundleIDs: []) == nil, "ignores ordinary apps")

        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982), notch = CGRect(x: 656, y: 0, width: 200, height: 38)
        let emptyAt: (CGPoint, CGRect, CGFloat) -> Bool = {
            MenuBarManagerSupport.isPointInEmptyMenuBarSpace($0, screenCGFrame: $1, menuBarHeight: $2, leftMenuMaxX: 420, rightBoundaryMinX: 1100, notchRectCG: notch)
        }
        suite.expect(emptyAt(CGPoint(x: 520, y: 18), screen, 38) && emptyAt(CGPoint(x: 960, y: 12), screen, 38)
                     && !emptyAt(CGPoint(x: 520, y: 40), screen, 38) && !emptyAt(CGPoint(x: 200, y: 18), screen, 38)
                     && !emptyAt(CGPoint(x: 420, y: 18), screen, 38) && !emptyAt(CGPoint(x: 1100, y: 18), screen, 38)
                     && !emptyAt(CGPoint(x: 750, y: 18), screen, 38) && !emptyAt(CGPoint(x: 520, y: 10), screen, 0)
                     && !emptyAt(CGPoint(x: 520, y: 10), .zero, 38), "isPointInEmptyMenuBarSpace validates bounds")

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
        suite.expect(MenuBarManagerSupport.clampItemSpacing(-10) == 0 && MenuBarManagerSupport.clampItemSpacing(8) == 8 && MenuBarManagerSupport.clampItemSpacing(50) == 24,
                     "clampItemSpacing bounds")

        var resetCalls = 0
        suite.expect(!MenuBarManagerSupport.restoreSystemSpacingIfManaged(in: defaults) { resetCalls += 1 }
                     && resetCalls == 0,
                     "uninstall never clears global menu bar spacing when Vorssaint did not write it")
        defaults.set(true, forKey: DefaultsKey.menuBarSpacingManagedByApp)
        suite.expect(MenuBarManagerSupport.restoreSystemSpacingIfManaged(in: defaults) { resetCalls += 1 }
                     && resetCalls == 1
                     && !defaults.bool(forKey: DefaultsKey.menuBarSpacingManagedByApp)
                     && SettingsBackupSupport.machineStateKeys.contains(DefaultsKey.menuBarSpacingManagedByApp),
                     "uninstall restores global menu bar spacing when Vorssaint modified it and keeps the flag local")
    }
}
