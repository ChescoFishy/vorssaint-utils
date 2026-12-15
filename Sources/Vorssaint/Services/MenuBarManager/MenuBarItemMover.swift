// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Serialized actor that synthesizes `Cmd+Drag` reorder gestures and status-item click
/// forwarding while keeping the physical mouse isolated and always restoring the cursor.
actor MenuBarItemMover {
    enum MoveOutcome: Equatable, Sendable {
        case moved
        case immovableOrUnchanged
        case accessibilityRequired
        case itemNotFound
    }

    private static let attemptPacingsNs: [UInt64] = [
        20_000_000, // 20 ms on attempt 1
        35_000_000, // 35 ms on attempt 2
    ]
    private static let dragInterpolationSteps = 4
    private static let dragStepDelayNs: UInt64 = 10_000_000 // 10 ms
    private static let postReleaseSettleNs: UInt64 = 35_000_000 // 35 ms
    private static let clickHoldDelayNs: UInt64 = 25_000_000 // 25 ms

    // MARK: - Pointer Isolation & Event Synthesis

    /// Detaches hardware mouse movement from the cursor for the duration of `body` and
    /// guarantees cursor position restoration and re-association on every exit path.
    private func withIsolatedPointer<T>(_ body: () async throws -> T) async rethrows -> T {
        // Wait briefly (up to 150ms) if the user is actively holding a mouse button.
        let waitDeadline = ProcessInfo.processInfo.systemUptime + 0.15
        while await MainActor.run(body: { NSEvent.pressedMouseButtons != 0 }),
              ProcessInfo.processInfo.systemUptime < waitDeadline
        {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        let savedPosition = CGEvent(source: nil)?.location
        CGAssociateMouseAndMouseCursorPosition(0)
        defer {
            if let savedPosition {
                CGWarpMouseCursorPosition(savedPosition)
            }
            CGAssociateMouseAndMouseCursorPosition(1)
        }

        return try await body()
    }

    private func makeEvent(
        source: CGEventSource,
        type: CGEventType,
        location: CGPoint,
        button: CGMouseButton,
        flags: CGEventFlags
    ) -> CGEvent? {
        guard let event = CGEvent(
            mouseEventSource: source,
            mouseType: type,
            mouseCursorPosition: location,
            mouseButton: button
        ) else {
            return nil
        }
        event.flags = flags
        event.setIntegerValueField(.eventSourceUserData, value: MenuBarManagerSupport.syntheticEventTag)
        return event
    }

    // MARK: - Programmatic Cmd+Drag Reordering

    /// Moves a status item window via synthetic `Cmd+Drag` from its live bounds to `targetPoint`
    /// (CoreGraphics top-left coordinates), verifying movement with up to 2 attempts.
    func moveItem(
        windowID: CGWindowID,
        from initialStartFrame: CGRect,
        to targetPoint: CGPoint
    ) async -> MoveOutcome {
        guard AXIsProcessTrusted() else {
            return .accessibilityRequired
        }
        guard let source = CGEventSource(stateID: .privateState) else {
            return .immovableOrUnchanged
        }

        if windowID != 0, MenuBarItemDiscovery.liveFrame(forWindowID: windowID) == nil {
            return .itemNotFound
        }

        for pacingNs in Self.attemptPacingsNs {
            guard !Task.isCancelled else {
                return .immovableOrUnchanged
            }

            let currentFrame: CGRect
            if windowID != 0 {
                guard let live = MenuBarItemDiscovery.liveFrame(forWindowID: windowID) else {
                    return .itemNotFound
                }
                currentFrame = live
            } else if !initialStartFrame.isEmpty {
                currentFrame = initialStartFrame
            } else {
                return .itemNotFound
            }

            let start = CGPoint(x: currentFrame.midX, y: currentFrame.midY)
            if abs(start.x - targetPoint.x) < 3 {
                return .moved
            }

            await withIsolatedPointer {
                CGWarpMouseCursorPosition(start)

                if let down = makeEvent(
                    source: source,
                    type: .leftMouseDown,
                    location: start,
                    button: .left,
                    flags: .maskCommand
                ) {
                    down.post(tap: .cghidEventTap)
                }

                try? await Task.sleep(nanoseconds: pacingNs)

                for step in 1...Self.dragInterpolationSteps {
                    let progress = CGFloat(step) / CGFloat(Self.dragInterpolationSteps)
                    let stepPoint = CGPoint(
                        x: start.x + (targetPoint.x - start.x) * progress,
                        y: start.y + (targetPoint.y - start.y) * progress
                    )
                    if let drag = makeEvent(
                        source: source,
                        type: .leftMouseDragged,
                        location: stepPoint,
                        button: .left,
                        flags: .maskCommand
                    ) {
                        drag.post(tap: .cghidEventTap)
                    }
                    try? await Task.sleep(nanoseconds: Self.dragStepDelayNs)
                }

                try? await Task.sleep(nanoseconds: pacingNs)

                if let up = makeEvent(
                    source: source,
                    type: .leftMouseUp,
                    location: targetPoint,
                    button: .left,
                    flags: .maskCommand
                ) {
                    up.post(tap: .cghidEventTap)
                }

                try? await Task.sleep(nanoseconds: Self.postReleaseSettleNs)
            }

            if windowID == 0 {
                return .moved
            }

            if let updatedFrame = MenuBarItemDiscovery.liveFrame(forWindowID: windowID) {
                if abs(updatedFrame.minX - currentFrame.minX) >= 4 {
                    return .moved
                }
            }
        }

        return .immovableOrUnchanged
    }

    // MARK: - Click Forwarding

    /// Synthesizes a clean left or right click at `point` (CoreGraphics top-left coordinates).
    func clickPoint(_ point: CGPoint, rightClick: Bool) async -> Bool {
        guard AXIsProcessTrusted() else {
            return false
        }
        guard let source = CGEventSource(stateID: .privateState) else {
            return false
        }

        let downType: CGEventType = rightClick ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = rightClick ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = rightClick ? .right : .left

        await withIsolatedPointer {
            CGWarpMouseCursorPosition(point)

            if let down = makeEvent(
                source: source,
                type: downType,
                location: point,
                button: button,
                flags: []
            ) {
                down.post(tap: .cghidEventTap)
            }

            try? await Task.sleep(nanoseconds: Self.clickHoldDelayNs)

            if let up = makeEvent(
                source: source,
                type: upType,
                location: point,
                button: button,
                flags: []
            ) {
                up.post(tap: .cghidEventTap)
            }

            try? await Task.sleep(nanoseconds: 15_000_000)
        }

        return true
    }

    // MARK: - Open Popup Menu & Popover Detection

    /// Snapshots all currently on-screen window IDs owned by `pid` so newly presented
    /// popovers (`NSPopover`, Control Center panels, SwiftUI `MenuBarExtra(.window)`)
    /// can be detected reliably after a click.
    static func onScreenWindowIDs(forPID pid: pid_t) -> Set<CGWindowID> {
        guard pid > 0,
              let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else {
            return []
        }

        var ids = Set<CGWindowID>()
        for info in windowList {
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid_t(ownerPID) == pid,
                  let windowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  windowID != 0
            else {
                continue
            }
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0 else { continue }
            ids.insert(windowID)
        }
        return ids
    }

    /// Returns `true` when `pid` currently owns either a popup menu window (`layer >= .popUpMenuWindow`)
    /// or any newly appeared on-screen popover/window not present in `baselineWindowIDs`.
    static func hasOpenMenuOrPopover(
        forPID pid: pid_t,
        baselineWindowIDs: Set<CGWindowID>,
        menuBarHeight: CGFloat
    ) -> Bool {
        guard pid > 0,
              let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else {
            return false
        }

        let popupLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let normalLevel = Int(CGWindowLevelForKey(.normalWindow))
        let minPopoverHeight = max(24, menuBarHeight) + 6

        for info in windowList {
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid_t(ownerPID) == pid,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue
            else {
                continue
            }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0 else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 1,
                  bounds.height > 1
            else {
                continue
            }

            if layer >= popupLevel {
                return true
            }

            if layer >= normalLevel,
               bounds.height > minPopoverHeight,
               let windowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
               windowID != 0,
               !baselineWindowIDs.contains(windowID)
            {
                return true
            }
        }
        return false
    }

    /// Returns `true` when `pid` currently owns an on-screen popup menu window (layer >= `.popUpMenuWindow`).
    static func hasOpenPopupMenu(forPID pid: pid_t) -> Bool {
        guard pid > 0,
              let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else {
            return false
        }

        let popupLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        for info in windowList {
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid_t(ownerPID) == pid,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer >= popupLevel
            else {
                continue
            }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0 else { continue }

            if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
               let bounds = CGRect(dictionaryRepresentation: boundsDict),
               bounds.width > 1,
               bounds.height > 1
            {
                return true
            }
        }
        return false
    }

    /// Returns `true` when any external process currently displays an open menu or
    /// menu-bar-anchored popover (`NSPopover`, Control Center, `MenuBarExtra(.window)`),
    /// while ignoring normal status items and unrelated full-screen HUD overlays.
    static func hasAnyOpenPopupMenu(
        menuBarHeight: CGFloat = 32,
        menuBarTopCG: CGFloat = 0,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> Bool {
        guard let windowList = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else {
            return false
        }

        let floatingLevel = Int(CGWindowLevelForKey(.floatingWindow))
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        let popupLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let maxPopupLevel = popupLevel + 20
        let minHeight = max(24, menuBarHeight) + 6

        for info in windowList {
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pid_t(ownerPID) != excludingPID,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue
            else {
                continue
            }

            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            guard alpha > 0 else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 1,
                  bounds.height > minHeight
            else {
                continue
            }

            // Exclude full-screen HUD overlays and screen-covering panels.
            let isLikelyFullScreenOverlay = bounds.width >= 1_000 && bounds.height >= 650
            if isLikelyFullScreenOverlay {
                continue
            }

            let topNearMenuBar = bounds.minY >= menuBarTopCG - 8
                && bounds.minY <= menuBarTopCG + max(24, menuBarHeight) + 32

            if layer >= popupLevel && layer <= maxPopupLevel {
                if topNearMenuBar || (bounds.width < 900 && bounds.height < 900) {
                    return true
                }
                continue
            }

            if (layer == statusLevel || layer == statusLevel + 1 || layer == floatingLevel),
               topNearMenuBar
            {
                return true
            }
        }
        return false
    }
}
