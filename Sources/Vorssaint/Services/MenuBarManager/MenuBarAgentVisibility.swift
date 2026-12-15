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

    private static let systemIDs = [
        "battery": 0, "bluetooth": 1, "display": 3, "keyboard-brightness": 4,
        "sound": 5, "wifi": 6, "screen-mirroring": 7
    ]

    static func read() -> Snapshot? {
        guard AXIsProcessTrusted(),
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first
        else { return nil }
        let root = AXUIElementCreateApplication(agent.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.15)
        let elements = children(root)
        guard let window = elements.first(where: {
            attribute($0, kAXRoleAttribute) as? String == kAXWindowRole && frame($0)?.origin == .zero
        }), let bounds = frame(window) else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var result = Snapshot()
        var sawControl = false
        for group in children(window) {
            guard let rect = frame(group), bounds.contains(CGPoint(x: rect.midX, y: rect.midY)),
                  let child = children(group).first else { continue }
            var pid: pid_t = 0
            guard AXUIElementGetPid(child, &pid) == .success, pid != agent.processIdentifier else { continue }
            if pid == ownPID {
                sawControl = true
                // A proxy NSWindow can retain its pre-drag frame. Prefer the
                // group containing our identified button when available.
                if let id = attribute(child, kAXIdentifierAttribute) as? String,
                   let role = MenuBarControlRole.allCases.first(where: { $0.autosaveName == id }) {
                    result.controls[role] = rect.midX
                }
                continue
            }
            guard let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier else { continue }
            let key = MenuBarOwner.application(id)
            // A single hidden icon must not leak when its app also owns a
            // visible one. MenuBarAgent applies one decision to the bundle.
            result.positions[key] = min(result.positions[key] ?? rect.midX, rect.midX)
        }
        guard sawControl else { return nil }
        // Apple controls share a PID. Only map known extras, never the clock
        // or Control Center. No AX requests to third-party applications.
        for bar in elements where attribute(bar, kAXRoleAttribute) as? String == kAXMenuBarRole {
            for group in children(bar) {
                guard let child = children(group).first,
                      let id = attribute(child, kAXIdentifierAttribute) as? String,
                      let rect = frame(group) else { continue }
                if id == "com.apple.menuextra.clock" {
                    result.clockWidth = bounds.maxX - rect.minX + 8
                } else if id.hasPrefix("com.apple.menuextra."),
                          let code = systemIDs[String(id.dropFirst("com.apple.menuextra.".count))] {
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
        guard AXValueGetValue(origin as! AXValue, .cgPoint, &rect.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &rect.size), !rect.isEmpty else { return nil }
        return rect
    }
}

/// Temporary MenuBarAgent visibility filter. No persistent changes to other
/// applications or Control Center. MenuBarAgent releases it on process exit.
/// This interface is private, so check it at runtime and fail open on refusal.
@MainActor
final class MenuBarAgentVisibility {
    private var active: NSObject?
    private var pending: NSObject?
    private let invalidate = NSSelectorFromString("invalidate")
    private let activate = NSSelectorFromString("activateWithConfiguration:completionHandler:")
    private let configure = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")

    var isFiltering: Bool { active != nil || pending != nil }

    func clear() {
        _ = pending?.perform(invalidate)
        pending = nil
        _ = active?.perform(invalidate)
        active = nil
    }

    func apply(_ hidden: Set<MenuBarOwner>, onFailure: @escaping @MainActor () -> Void) {
        let external = hidden.filter {
            if case .local = $0 { return false }
            return true
        }
        guard !external.isEmpty else { clear(); return }
        // MenuBarAgent ignores allowed bundles outside /Applications. Never
        // risk filtering out the one control the user needs to reveal items.
        guard Bundle.main.bundleURL.resolvingSymlinksInPath().path.hasPrefix("/Applications/"),
              let ownID = Bundle.main.bundleIdentifier,
              Bundle(path: "/System/Library/PrivateFrameworks/MenuBarClientCore.framework")?.load() == true,
              let assertion = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type,
              let configuration = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type,
              assertion.instancesRespond(to: activate), assertion.instancesRespond(to: invalidate),
              configuration.instancesRespond(to: configure)
        else { onFailure(); return }

        var allowed = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        var system = Set(0...255)
        for owner in external {
            switch owner {
            case .application(let id): allowed.remove(id)
            case .system(let code): system.remove(code)
            case .local: break
            }
        }
        allowed.formUnion([ownID, "com.apple.MenuBarAgent", "com.apple.controlcenter"])
        guard let object = (configuration as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let config = object.perform(configure, with: system.sorted() as NSArray,
                                          with: allowed.sorted() as NSArray)?.takeRetainedValue()
        else { onFailure(); return }

        _ = pending?.perform(invalidate)
        let next = assertion.init()
        pending = next
        let completion: @convention(block) (NSError?) -> Void = { [weak self, weak next] error in
            DispatchQueue.main.async { [weak self, weak next] in
                guard let self, let next, self.pending === next else { return }
                self.pending = nil
                guard error == nil else {
                    _ = next.perform(self.invalidate)
                    onFailure()
                    return
                }
                // Install the replacement before dropping the old filter so
                // switching sections never flashes the always-hidden items.
                _ = self.active?.perform(self.invalidate)
                self.active = next
            }
        }
        _ = next.perform(activate, with: config, with: completion)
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
