// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices

/// macOS 27 hosts status items in a single window on each display. The
/// immediate children supply the geometry, their children supply the PID.
/// Read only the primary copy. Inactive displays can report AXApplication
/// instead of a button, with a zero frame.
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
    private static let rolesByAutosaveName: [String: MenuBarControlRole] = Dictionary(
        uniqueKeysWithValues: MenuBarControlRole.allCases.map { ($0.autosaveName, $0) }
    )
    private static let menuExtraPrefix = "com.apple.menuextra."

    static func read() -> Snapshot? {
        guard AXIsProcessTrusted(),
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first
        else { return nil }
        let agentPID = agent.processIdentifier
        let root = AXUIElementCreateApplication(agentPID)
        AXUIElementSetMessagingTimeout(root, 0.15)
        let elements = children(root)

        var primaryWindow: (element: AXUIElement, bounds: CGRect)?
        var menuBars: [AXUIElement] = []
        for element in elements {
            guard let role = attribute(element, kAXRoleAttribute) as? String else { continue }
            if role == kAXWindowRole, primaryWindow == nil,
               let rect = frame(element), rect.origin == .zero {
                primaryWindow = (element, rect)
            } else if role == kAXMenuBarRole {
                menuBars.append(element)
            }
        }
        guard let (window, bounds) = primaryWindow else { return nil }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier
        var bundleByPID: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let bid = app.bundleIdentifier { bundleByPID[app.processIdentifier] = bid }
        }

        var result = Snapshot()
        var sawControl = false
        for group in children(window) {
            guard let rect = frame(group), bounds.contains(CGPoint(x: rect.midX, y: rect.midY)),
                  let child = children(group).first else { continue }
            var pid: pid_t = 0
            guard AXUIElementGetPid(child, &pid) == .success, pid != agentPID else { continue }
            if pid == ownPID {
                sawControl = true
                // A proxy NSWindow can retain its pre-drag frame. Prefer the
                // group containing our identified button when available.
                if let id = attribute(child, kAXIdentifierAttribute) as? String,
                   let role = rolesByAutosaveName[id] {
                    result.controls[role] = rect.midX
                }
                continue
            }
            guard let id = bundleByPID[pid] ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                  id != ownBundleID else { continue }
            let key = MenuBarOwner.application(id)
            // A single hidden icon must not leak when its app also owns a
            // visible one. MenuBarAgent applies one decision to the bundle.
            result.positions[key] = min(result.positions[key] ?? rect.midX, rect.midX)
        }
        guard sawControl else { return nil }

        // Apple controls share a PID. Only map known extras, never the clock
        // or Control Center. No AX requests to third-party applications.
        for bar in menuBars {
            for group in children(bar) {
                guard let child = children(group).first,
                      let id = attribute(child, kAXIdentifierAttribute) as? String,
                      let rect = frame(group) else { continue }
                if id == "com.apple.menuextra.clock" {
                    result.clockWidth = bounds.maxX - rect.minX + 8
                } else if id.hasPrefix(menuExtraPrefix),
                          let code = systemIDs[String(id.dropFirst(menuExtraPrefix.count))] {
                    result.positions[.system(code)] = rect.midX
                }
            }
        }
        return result
    }

    private static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let origin = attribute(element, kAXPositionAttribute), CFGetTypeID(origin) == AXValueGetTypeID(),
              let size = attribute(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeBitCast(origin, to: AXValue.self), .cgPoint, &rect.origin),
              AXValueGetValue(unsafeBitCast(size, to: AXValue.self), .cgSize, &rect.size), !rect.isEmpty else { return nil }
        return rect
    }
}

/// Temporary MenuBarAgent visibility filter. No persistent changes to other
/// applications or Control Center. MenuBarAgent releases it on process exit.
/// This interface is private, so check it at runtime and fail open on refusal.
@MainActor
final class MenuBarAgentVisibility {
    private struct RuntimeBridge {
        let ownBundleID: String
        let assertionClass: NSObject.Type
        let configurationClass: NSObject.Type
        let allocSelector = NSSelectorFromString("alloc")
        let invalidateSelector = NSSelectorFromString("invalidate")
        let activateSelector = NSSelectorFromString("activateWithConfiguration:completionHandler:")
        let configureSelector = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
    }

    private static let runtime: RuntimeBridge? = {
        // MenuBarAgent ignores allowed bundles outside /Applications. Never
        // risk filtering out the one control the user needs to reveal items.
        guard Bundle.main.bundleURL.resolvingSymlinksInPath().path.hasPrefix("/Applications/"),
              let ownID = Bundle.main.bundleIdentifier,
              Bundle(path: "/System/Library/PrivateFrameworks/MenuBarClientCore.framework")?.load() == true,
              let assertion = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type,
              let configuration = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type
        else { return nil }
        let bridge = RuntimeBridge(ownBundleID: ownID, assertionClass: assertion, configurationClass: configuration)
        guard assertion.instancesRespond(to: bridge.activateSelector),
              assertion.instancesRespond(to: bridge.invalidateSelector),
              configuration.instancesRespond(to: bridge.configureSelector)
        else { return nil }
        return bridge
    }()

    private var active: NSObject?
    private var pending: NSObject?
    private var lastRequestedExternal: Set<MenuBarOwner>?

    var isFiltering: Bool { active != nil || pending != nil }

    func clear() {
        lastRequestedExternal = nil
        if let rt = Self.runtime {
            _ = pending?.perform(rt.invalidateSelector)
            _ = active?.perform(rt.invalidateSelector)
        }
        pending = nil
        active = nil
    }

    func apply(_ hidden: Set<MenuBarOwner>, onFailure: @escaping @MainActor () -> Void) {
        var hiddenApps: Set<String> = []
        var hiddenSystem: Set<Int> = []
        var external: Set<MenuBarOwner> = []
        for owner in hidden {
            switch owner {
            case .application(let id):
                hiddenApps.insert(id)
                external.insert(owner)
            case .system(let code):
                hiddenSystem.insert(code)
                external.insert(owner)
            case .local:
                break
            }
        }
        guard !external.isEmpty else { clear(); return }
        if isFiltering && lastRequestedExternal == external { return }
        guard let rt = Self.runtime else { onFailure(); return }

        var allowed = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        allowed.subtract(hiddenApps)
        allowed.formUnion([rt.ownBundleID, "com.apple.MenuBarAgent", "com.apple.controlcenter"])
        let allowedSystem = (0...255).filter { !hiddenSystem.contains($0) }

        guard let allocated = (rt.configurationClass as AnyObject).perform(rt.allocSelector)?.takeUnretainedValue(),
              let config = allocated.perform(
                  rt.configureSelector, with: allowedSystem as NSArray, with: allowed.sorted() as NSArray
              )?.takeRetainedValue()
        else { onFailure(); return }

        _ = pending?.perform(rt.invalidateSelector)
        let next = rt.assertionClass.init()
        pending = next
        lastRequestedExternal = external

        let completion: @convention(block) (NSError?) -> Void = { [weak self, weak next] error in
            DispatchQueue.main.async { [weak self, weak next] in
                guard let self, let next, self.pending === next else { return }
                self.pending = nil
                guard error == nil else {
                    self.lastRequestedExternal = nil
                    _ = next.perform(rt.invalidateSelector)
                    onFailure()
                    return
                }
                // Install the replacement before dropping the old filter so
                // switching sections never flashes the always-hidden items.
                _ = self.active?.perform(rt.invalidateSelector)
                self.active = next
            }
        }
        _ = next.perform(rt.activateSelector, with: config, with: completion)
    }
}

extension NSStatusItem {
    /// On 27, setting isVisible to false removes the saved position. Without
    /// restoring it a revealed item jumps to the far left on every cycle.
    func setMenuBarSectionVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        let key = autosaveName.map { StatusItemPlacementSupport.preferredPositionKey(for: $0) }
        let position = key.flatMap { UserDefaults.standard.object(forKey: $0) }
        isVisible = visible
        if !visible, let key, let position {
            UserDefaults.standard.set(position, forKey: key)
        }
    }
}
