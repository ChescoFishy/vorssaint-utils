// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Serialized actor synthesizing `Cmd+Drag` moves and click forwarding with guaranteed cursor & modifier restore.
actor MenuBarItemMover {
    enum MoveOutcome: Equatable, Sendable {
        case moved, immovableOrUnchanged, accessibilityRequired, itemNotFound
    }

    private static let commandKeyCode: CGKeyCode = 55 // Left Command
    private static let attemptPacingsNs: [UInt64] = [35_000_000, 55_000_000]
    private static let dragSteps = 12
    private static let stepIntervalNs: UInt64 = 12_000_000

    private func withIsolatedPointer<T>(_ body: () async throws -> T) async rethrows -> T {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.15
        while await MainActor.run(body: { NSEvent.pressedMouseButtons != 0 }),
              ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        let saved = CGEvent(source: nil)?.location
        CGAssociateMouseAndMouseCursorPosition(0)
        defer {
            if let saved { CGWarpMouseCursorPosition(saved) }
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        return try await body()
    }

    private func postMouse(_ type: CGEventType, at location: CGPoint, button: CGMouseButton,
                           flags: CGEventFlags, source: CGEventSource) {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: location, mouseButton: button) else { return }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: MenuBarManagerSupport.syntheticEventTag)
        event.post(tap: .cghidEventTap)
    }

    private func postCommandKey(down: Bool, source: CGEventSource) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: Self.commandKeyCode, keyDown: down) else { return }
        event.flags = down ? .maskCommand : []
        event.setIntegerValueField(.eventSourceUserData, value: MenuBarManagerSupport.syntheticEventTag)
        event.post(tap: .cghidEventTap)
    }

    func moveItem(windowID: CGWindowID, from initialStartFrame: CGRect, to targetPoint: CGPoint,
                  liveFrameProvider: (@Sendable () -> CGRect?)? = nil) async -> MoveOutcome {
        guard AXIsProcessTrusted() else { return .accessibilityRequired }
        guard let source = CGEventSource(stateID: .hidSystemState) ?? CGEventSource(stateID: .privateState) else {
            return .immovableOrUnchanged
        }

        let resolveFrame: () -> CGRect? = {
            if windowID != 0 { return MenuBarItemDiscovery.liveFrame(forWindowID: windowID) }
            if let provided = liveFrameProvider?() { return provided }
            return initialStartFrame.isEmpty ? nil : initialStartFrame
        }
        if windowID != 0, MenuBarItemDiscovery.liveFrame(forWindowID: windowID) == nil { return .itemNotFound }

        for pacingNs in Self.attemptPacingsNs {
            guard !Task.isCancelled else { return .immovableOrUnchanged }
            guard let currentFrame = resolveFrame(), !currentFrame.isEmpty else { return .itemNotFound }

            let start = CGPoint(x: currentFrame.midX, y: currentFrame.midY)
            if abs(start.x - targetPoint.x) < 3 { return .moved }

            await withIsolatedPointer {
                CGWarpMouseCursorPosition(start)
                postMouse(.mouseMoved, at: start, button: .left, flags: [], source: source)
                try? await Task.sleep(nanoseconds: 20_000_000)

                postCommandKey(down: true, source: source)
                defer { postCommandKey(down: false, source: source) }
                try? await Task.sleep(nanoseconds: 20_000_000)

                postMouse(.leftMouseDown, at: start, button: .left, flags: .maskCommand, source: source)
                try? await Task.sleep(nanoseconds: pacingNs)

                for step in 1...Self.dragSteps {
                    let t = CGFloat(step) / CGFloat(Self.dragSteps)
                    let p = CGPoint(x: start.x + (targetPoint.x - start.x) * t,
                                    y: start.y + (targetPoint.y - start.y) * t)
                    CGWarpMouseCursorPosition(p)
                    postMouse(.leftMouseDragged, at: p, button: .left, flags: .maskCommand, source: source)
                    try? await Task.sleep(nanoseconds: Self.stepIntervalNs)
                }

                try? await Task.sleep(nanoseconds: pacingNs)
                postMouse(.leftMouseUp, at: targetPoint, button: .left, flags: .maskCommand, source: source)
                try? await Task.sleep(nanoseconds: 25_000_000)
            }

            try? await Task.sleep(nanoseconds: 80_000_000)
            if let updated = resolveFrame(), abs(updated.minX - currentFrame.minX) >= 4 {
                return .moved
            }
            if windowID == 0 && liveFrameProvider == nil { return .moved }
        }
        return .immovableOrUnchanged
    }

    func clickPoint(_ point: CGPoint, rightClick: Bool) async -> Bool {
        guard AXIsProcessTrusted(),
              let source = CGEventSource(stateID: .hidSystemState) ?? CGEventSource(stateID: .privateState) else { return false }
        let button: CGMouseButton = rightClick ? .right : .left
        await withIsolatedPointer {
            CGWarpMouseCursorPosition(point)
            postMouse(.mouseMoved, at: point, button: .left, flags: [], source: source)
            try? await Task.sleep(nanoseconds: 15_000_000)
            postMouse(rightClick ? .rightMouseDown : .leftMouseDown, at: point, button: button, flags: [], source: source)
            try? await Task.sleep(nanoseconds: 25_000_000)
            postMouse(rightClick ? .rightMouseUp : .leftMouseUp, at: point, button: button, flags: [], source: source)
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        return true
    }

    // MARK: - Open Popup Menu & Popover Detection

    private struct OnScreenWindow {
        let id: CGWindowID, pid: pid_t, layer: Int, bounds: CGRect
    }

    private static func onScreenWindows() -> [OnScreenWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0,
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.width > 1, bounds.height > 1 else { return nil }
            let id = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            return OnScreenWindow(id: id, pid: pid_t(pid), layer: layer, bounds: bounds)
        }
    }

    static func onScreenWindowIDs(forPID pid: pid_t) -> Set<CGWindowID> {
        guard pid > 0 else { return [] }
        return Set(onScreenWindows().compactMap { $0.pid == pid && $0.id != 0 ? $0.id : nil })
    }

    static func hasOpenMenuOrPopover(forPID pid: pid_t, baselineWindowIDs: Set<CGWindowID>, menuBarHeight: CGFloat) -> Bool {
        guard pid > 0 else { return false }
        let popupLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let normalLevel = Int(CGWindowLevelForKey(.normalWindow))
        let minH = max(24, menuBarHeight) + 6
        return onScreenWindows().contains { w in
            guard w.pid == pid else { return false }
            if w.layer >= popupLevel { return true }
            return w.layer >= normalLevel && w.bounds.height > minH && w.id != 0 && !baselineWindowIDs.contains(w.id)
        }
    }

    static func hasOpenPopupMenu(forPID pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        let popupLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return onScreenWindows().contains { $0.pid == pid && $0.layer >= popupLevel }
    }

    static func hasAnyOpenPopupMenu(menuBarHeight: CGFloat = 32, menuBarTopCG: CGFloat = 0,
                                    excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier) -> Bool {
        let floating = Int(CGWindowLevelForKey(.floatingWindow))
        let status = Int(CGWindowLevelForKey(.statusWindow))
        let popup = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let minH = max(24, menuBarHeight) + 6
        return onScreenWindows().contains { w in
            guard w.pid != excludingPID, w.bounds.height > minH,
                  !(w.bounds.width >= 1_000 && w.bounds.height >= 650) else { return false }
            let topNearBar = w.bounds.minY >= menuBarTopCG - 8 && w.bounds.minY <= menuBarTopCG + max(24, menuBarHeight) + 32
            if w.layer >= popup && w.layer <= popup + 20 {
                return topNearBar || (w.bounds.width < 900 && w.bounds.height < 900)
            }
            return topNearBar && (w.layer == status || w.layer == status + 1 || w.layer == floating)
        }
    }
}
