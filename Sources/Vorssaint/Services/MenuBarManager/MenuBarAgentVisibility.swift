// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices

/// Reads macOS 27's unified `MenuBarAgent` primary window layout and provides lightweight AX helpers.
enum MenuBarAgentLayout {
    struct Snapshot: Sendable {
        var positions: [MenuBarOwner: CGFloat] = [:]
        var controls: [MenuBarControlRole: CGFloat] = [:]
        var clockWidth: CGFloat?
    }

    private static let systemIDs: [String: Int] = [
        "battery": 0, "bluetooth": 1, "display": 3, "keyboard-brightness": 4,
        "sound": 5, "wifi": 6, "screen-mirroring": 7,
    ]
    private static let rolesByID = Dictionary(uniqueKeysWithValues: MenuBarControlRole.allCases.map { ($0.autosaveName, $0) })
    private static let extraPrefix = "com.apple.menuextra."

    static func read() -> Snapshot? {
        guard AXIsProcessTrusted(),
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first
        else { return nil }
        let agentPID = agent.processIdentifier
        let root = AXUIElementCreateApplication(agentPID)
        AXUIElementSetMessagingTimeout(root, 0.15)

        var primary: (AXUIElement, CGRect)?, menuBars: [AXUIElement] = []
        for el in children(root) {
            guard let role = attribute(el, kAXRoleAttribute) as? String else { continue }
            if role == kAXWindowRole, primary == nil, let r = frame(el), r.origin == .zero { primary = (el, r) }
            else if role == kAXMenuBarRole { menuBars.append(el) }
        }
        guard let (window, bounds) = primary else { return nil }

        let ownPID = ProcessInfo.processInfo.processIdentifier, ownBundle = Bundle.main.bundleIdentifier
        var bundleByPID: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let bid = app.bundleIdentifier { bundleByPID[app.processIdentifier] = bid }
        }

        var result = Snapshot(), sawControl = false
        for group in children(window) {
            guard let rect = frame(group), bounds.contains(CGPoint(x: rect.midX, y: rect.midY)),
                  let child = children(group).first else { continue }
            var pid: pid_t = 0
            guard AXUIElementGetPid(child, &pid) == .success, pid != agentPID else { continue }
            if pid == ownPID {
                sawControl = true
                if let id = attribute(child, kAXIdentifierAttribute) as? String, let role = rolesByID[id] {
                    result.controls[role] = rect.midX
                }
                continue
            }
            guard let bid = bundleByPID[pid] ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                  bid != ownBundle else { continue }
            let key = MenuBarOwner.application(bid)
            result.positions[key] = min(result.positions[key] ?? rect.midX, rect.midX)
        }
        guard sawControl else { return nil }

        for bar in menuBars {
            for group in children(bar) {
                guard let child = children(group).first, let id = attribute(child, kAXIdentifierAttribute) as? String,
                      let rect = frame(group) else { continue }
                if id == "com.apple.menuextra.clock" {
                    result.clockWidth = bounds.maxX - rect.minX + 8
                } else if id.hasPrefix(extraPrefix), let code = systemIDs[String(id.dropFirst(extraPrefix.count))] {
                    result.positions[.system(code)] = rect.midX
                }
            }
        }
        return result
    }

    static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
    }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let o = attribute(element, kAXPositionAttribute), CFGetTypeID(o) == AXValueGetTypeID(),
              let s = attribute(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeBitCast(o, to: AXValue.self), .cgPoint, &rect.origin),
              AXValueGetValue(unsafeBitCast(s, to: AXValue.self), .cgSize, &rect.size), !rect.isEmpty else { return nil }
        return rect
    }
}

/// Temporary `MenuBarAgent` visibility filter (fail-open on refusal; automatically released on process exit).
@MainActor
final class MenuBarAgentVisibility {
    private struct Bridge {
        let ownBundleID: String, assertion: NSObject.Type, configuration: NSObject.Type
        let alloc = NSSelectorFromString("alloc"), invalidate = NSSelectorFromString("invalidate")
        let activate = NSSelectorFromString("activateWithConfiguration:completionHandler:")
        let configure = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
    }

    private static let bridge: Bridge? = {
        guard Bundle.main.bundleURL.resolvingSymlinksInPath().path.hasPrefix("/Applications/"),
              let ownID = Bundle.main.bundleIdentifier,
              Bundle(path: "/System/Library/PrivateFrameworks/MenuBarClientCore.framework")?.load() == true,
              let a = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type,
              let c = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type
        else { return nil }
        let b = Bridge(ownBundleID: ownID, assertion: a, configuration: c)
        return (a.instancesRespond(to: b.activate) && a.instancesRespond(to: b.invalidate)
                && c.instancesRespond(to: b.configure)) ? b : nil
    }()

    private var active: NSObject?, pending: NSObject?, lastExternal: Set<MenuBarOwner>?
    var isFiltering: Bool { active != nil || pending != nil }

    func clear() {
        lastExternal = nil
        if let b = Self.bridge { _ = pending?.perform(b.invalidate); _ = active?.perform(b.invalidate) }
        pending = nil; active = nil
    }

    func apply(_ hidden: Set<MenuBarOwner>, onFailure: @escaping @MainActor () -> Void) {
        var hiddenApps: Set<String> = [], hiddenSystem: Set<Int> = [], external: Set<MenuBarOwner> = []
        for owner in hidden {
            switch owner {
            case .application(let id): hiddenApps.insert(id); external.insert(owner)
            case .system(let code): hiddenSystem.insert(code); external.insert(owner)
            case .local: break
            }
        }
        guard !external.isEmpty else { clear(); return }
        if isFiltering && lastExternal == external { return }
        guard let b = Self.bridge else { onFailure(); return }

        var allowed = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        allowed.subtract(hiddenApps)
        allowed.formUnion([b.ownBundleID, "com.apple.MenuBarAgent", "com.apple.controlcenter"])
        let allowedSystem = (0...255).filter { !hiddenSystem.contains($0) }

        guard let allocated = (b.configuration as AnyObject).perform(b.alloc)?.takeUnretainedValue(),
              let config = allocated.perform(b.configure, with: allowedSystem as NSArray,
                                             with: allowed.sorted() as NSArray)?.takeRetainedValue()
        else { onFailure(); return }

        _ = pending?.perform(b.invalidate)
        let next = b.assertion.init()
        pending = next; lastExternal = external
        let completion: @convention(block) (NSError?) -> Void = { [weak self, weak next] error in
            DispatchQueue.main.async { [weak self, weak next] in
                guard let self, let next, self.pending === next else { return }
                self.pending = nil
                guard error == nil else { self.lastExternal = nil; _ = next.perform(b.invalidate); onFailure(); return }
                _ = self.active?.perform(b.invalidate)
                self.active = next
            }
        }
        _ = next.perform(b.activate, with: config, with: completion)
    }
}

extension NSStatusItem {
    /// On macOS 27, hiding an item clears its saved position; preserve it so revealed items stay put.
    func setMenuBarSectionVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        let key = autosaveName.map { StatusItemPlacementSupport.preferredPositionKey(for: $0) }
        let pos = key.flatMap { UserDefaults.standard.object(forKey: $0) }
        isVisible = visible
        if !visible, let key, let pos { UserDefaults.standard.set(pos, forKey: key) }
    }
}
