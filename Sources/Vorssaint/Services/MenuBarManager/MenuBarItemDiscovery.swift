// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit

enum MenuBarItemDiscovery {
    struct ScreenContext: Sendable {
        let screenFrame: CGRect
        let visibleFrame: CGRect
        let primaryTop: CGFloat
        let menuBarHeight: CGFloat
        let cgScreenFrame: CGRect
        let otherScreenCGFrames: [CGRect]
        let notchRectCG: CGRect?
        let backingScaleFactor: CGFloat
        let isPrimaryScreen: Bool

        @MainActor
        init(screen: NSScreen) {
            let screens = NSScreen.screens
            let primaryTop = screens.first?.frame.maxY ?? screen.frame.maxY
            let height = MenuBarItemDiscovery.menuBarHeight(on: screen)
            let toCG: (NSScreen) -> CGRect = {
                CGRect(x: $0.frame.minX, y: primaryTop - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height)
            }
            self.screenFrame = screen.frame
            self.visibleFrame = screen.visibleFrame
            self.primaryTop = primaryTop
            self.menuBarHeight = height
            self.cgScreenFrame = toCG(screen)
            self.otherScreenCGFrames = screens.filter { $0 != screen }.map(toCG)
            self.notchRectCG = MenuBarItemDiscovery.notchRectCG(on: screen, primaryTop: primaryTop, menuBarHeight: height)
            self.backingScaleFactor = max(1, screen.backingScaleFactor)
            self.isPrimaryScreen = (screen == screens.first) || screen.frame.origin == .zero
        }
    }

    private struct RunningAppInfo { let bundleIdentifier: String?, localizedName: String? }

    @MainActor
    static func menuBarHeight(on screen: NSScreen) -> CGFloat {
        let visibleInset = screen.frame.maxY - screen.visibleFrame.maxY
        if visibleInset > 1 { return visibleInset }
        if screen.safeAreaInsets.top > 1 { return screen.safeAreaInsets.top }
        return max(NSStatusBar.system.thickness, 24)
    }

    @MainActor
    static func hasNotch(on screen: NSScreen) -> Bool {
        guard let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea else { return false }
        return r.minX > l.maxX
    }

    @MainActor
    static func notchRectAppKit(on screen: NSScreen) -> CGRect? {
        guard let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea, r.minX > l.maxX else { return nil }
        let h = menuBarHeight(on: screen)
        return CGRect(x: l.maxX, y: screen.frame.maxY - h, width: r.minX - l.maxX, height: h)
    }

    @MainActor
    static func notchRectCG(on screen: NSScreen, primaryTop: CGFloat? = nil, menuBarHeight: CGFloat? = nil) -> CGRect? {
        guard let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea, r.minX > l.maxX else { return nil }
        let top = primaryTop ?? NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let h = menuBarHeight ?? self.menuBarHeight(on: screen)
        return CGRect(x: l.maxX, y: top - screen.frame.maxY, width: r.minX - l.maxX, height: h)
    }

    @MainActor
    static func discoverRawWindows(on screen: NSScreen, excludingWindowIDs: Set<CGWindowID>, ownPID: pid_t) -> [MenuBarRawWindow] {
        discoverRawWindows(context: ScreenContext(screen: screen), excludingWindowIDs: excludingWindowIDs, ownPID: ownPID)
    }

    static func discoverRawWindows(context: ScreenContext, excludingWindowIDs: Set<CGWindowID>, ownPID: pid_t) -> [MenuBarRawWindow] {
        _ = ownPID
        var appsByPID: [pid_t: RunningAppInfo] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            appsByPID[app.processIdentifier] = RunningAppInfo(bundleIdentifier: app.bundleIdentifier, localizedName: app.localizedName)
        }
        let cg = discoverViaCGWindowList(context: context, excludingWindowIDs: excludingWindowIDs, appsByPID: appsByPID)
        var results = cg.windows
        let augmentAX: Bool = {
            if #available(macOS 27, *) { return true }
            return results.count < 2
        }()
        if augmentAX, AXIsProcessTrusted() {
            results.append(contentsOf: discoverViaAXExtras(context: context, occupied: results.map(\.frame) + cg.excludedFrames, appsByPID: appsByPID))
        }
        return results
    }

    private static func isHorizontallyForScreen(_ bounds: CGRect, context: ScreenContext) -> (accepted: Bool, onScreen: Bool) {
        let f = context.cgScreenFrame
        let onScreen = bounds.midX >= f.minX - 2 && bounds.midX <= f.maxX + 2
        if onScreen { return (true, true) }
        guard bounds.maxX < f.minX + 2 else { return (false, false) }
        let onOther = context.otherScreenCGFrames.contains { o in
            bounds.midX >= o.minX - 2 && bounds.midX <= o.maxX + 2
                && bounds.minY >= o.minY - 4 && bounds.minY <= o.minY + context.menuBarHeight + 6
        }
        return (!onOther, false)
    }

    private static func isValidBarSlot(_ frame: CGRect, context: ScreenContext) -> (valid: Bool, onScreen: Bool) {
        let f = context.cgScreenFrame, h = context.menuBarHeight
        guard frame.width > 0, frame.width < f.width - 2, frame.height > 0, frame.height <= h + 6,
              frame.minY >= f.minY - 4, frame.minY <= f.minY + h + 4 else { return (false, false) }
        let horiz = isHorizontallyForScreen(frame, context: context)
        return (horiz.accepted, horiz.onScreen)
    }

    private static func discoverViaCGWindowList(context: ScreenContext, excludingWindowIDs: Set<CGWindowID>,
                                                appsByPID: [pid_t: RunningAppInfo]) -> (windows: [MenuBarRawWindow], excludedFrames: [CGRect]) {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return ([], []) }
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        var discovered: [MenuBarRawWindow] = [], excluded: [CGRect] = []

        for info in list {
            guard let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value, wid != 0 else { continue }
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
            if excludingWindowIDs.contains(wid) {
                if let bounds, !bounds.isNull, bounds.width > 0, bounds.height > 0 { excluded.append(bounds) }
                continue
            }
            guard let bounds, let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer >= statusLevel, layer <= statusLevel + 1 else { continue }
            let slot = isValidBarSlot(bounds, context: context)
            guard slot.valid else { continue }

            let pid = pid_t((info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0)
            let rawOwner = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let lower = rawOwner.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if (lower == "window server" || lower == "windowserver") && alpha <= 0 { continue }

            let appInfo = appsByPID[pid] ?? (pid > 0 ? NSRunningApplication(processIdentifier: pid).map {
                RunningAppInfo(bundleIdentifier: $0.bundleIdentifier, localizedName: $0.localizedName)
            } : nil)
            let rawOnScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true
            discovered.append(MenuBarRawWindow(
                windowID: wid, ownerPID: pid,
                ownerName: rawOwner.isEmpty ? (appInfo?.localizedName ?? "") : rawOwner,
                bundleIdentifier: appInfo?.bundleIdentifier,
                title: info[kCGWindowName as String] as? String,
                frame: bounds, isOnScreen: rawOnScreen && slot.onScreen && alpha > 0
            ))
        }
        return (discovered, excluded)
    }

    // MARK: - macOS 27+ / AX Extras Augmentation

    private static func discoverViaAXExtras(context: ScreenContext, occupied initialOccupied: [CGRect],
                                            appsByPID: [pid_t: RunningAppInfo]) -> [MenuBarRawWindow] {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        var augmented: [MenuBarRawWindow] = [], occupied = initialOccupied

        func appendIfNew(element: AXUIElement, pid: pid_t, ownerFallback: String, bundleFallback: String?) {
            guard ProcessInfo.processInfo.systemUptime < deadline,
                  let frame = readAXFrameCG(element, deadline: deadline) else { return }
            let slot = isValidBarSlot(frame, context: context)
            guard slot.valid, !occupied.contains(where: {
                (abs($0.minX - frame.minX) <= 4 && abs($0.maxX - frame.maxX) <= 4)
                    || (abs($0.midX - frame.midX) <= 4 && $0.intersects(frame))
            }) else { return }
            let info = appsByPID[pid]
            let title = (copyAX(element, kAXTitleAttribute, deadline) as? String)
                ?? (copyAX(element, kAXDescriptionAttribute, deadline) as? String)
            occupied.append(frame)
            augmented.append(MenuBarRawWindow(
                windowID: 0, ownerPID: pid,
                ownerName: info?.localizedName ?? ownerFallback,
                bundleIdentifier: info?.bundleIdentifier ?? bundleFallback,
                title: title, frame: frame, isOnScreen: slot.onScreen
            ))
        }

        for host in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent") where !host.isTerminated {
            guard ProcessInfo.processInfo.systemUptime < deadline,
                  let windows = axChildren(AXUIElementCreateApplication(host.processIdentifier), kAXWindowsAttribute, deadline),
                  windows.count <= 32 else { continue }
            for win in windows where ProcessInfo.processInfo.systemUptime < deadline {
                guard let slots = axChildren(win, kAXChildrenAttribute, deadline), slots.count <= 128 else { continue }
                for slot in slots {
                    var slotPID = host.processIdentifier
                    if AXUIElementGetPid(slot, &slotPID) != .success { slotPID = host.processIdentifier }
                    appendIfNew(element: slot, pid: slotPID, ownerFallback: host.localizedName ?? "MenuBarAgent", bundleFallback: nil)
                }
            }
        }

        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            let pid = app.processIdentifier
            guard let bar = axElement(AXUIElementCreateApplication(pid), kAXExtrasMenuBarAttribute, deadline),
                  let children = axChildren(bar, kAXChildrenAttribute, deadline), children.count <= 64 else { continue }
            for child in children {
                appendIfNew(element: child, pid: pid, ownerFallback: app.localizedName ?? "", bundleFallback: app.bundleIdentifier)
            }
        }
        return augmented
    }

    // MARK: - Live Window Bounds & Icon Capture

    static func liveFrame(forWindowID windowID: CGWindowID) -> CGRect? {
        guard windowID != 0 else { return nil }
        for opts: CGWindowListOption in [[.optionIncludingWindow], [.optionAll]] {
            let wid = opts.contains(.optionIncludingWindow) ? windowID : kCGNullWindowID
            guard let list = CGWindowListCopyWindowInfo(opts, wid) as? [[String: Any]] else { continue }
            for info in list {
                if let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value, num == windowID,
                   let dict = info[kCGWindowBounds as String] as? NSDictionary,
                   let r = CGRect(dictionaryRepresentation: dict), !r.isNull, r.width > 0, r.height > 0 {
                    return r
                }
            }
        }
        return nil
    }

    static func captureIcons(for items: [MenuBarItemSnapshot], existingCache: [String: NSImage]) async -> [String: NSImage] {
        var cache = existingCache
        let scale: CGFloat = await MainActor.run {
            NSScreen.withMenuBar?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        }
        if CGPreflightScreenCaptureAccess() {
            let eligible = items.filter { $0.isOnScreen && $0.windowID != 0 && $0.frame.width > 1 && $0.frame.height > 1 }
            if !eligible.isEmpty,
               let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
                let byID = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
                for item in eligible.prefix(48) where !Task.isCancelled {
                    guard let win = byID[item.windowID] else { continue }
                    let f = (win.frame.width > 1 && win.frame.height > 1) ? win.frame : item.frame
                    guard f.width > 1, f.height > 1 else { continue }
                    let cfg = SCStreamConfiguration()
                    cfg.width = max(1, Int((f.width * scale).rounded()))
                    cfg.height = max(1, Int((f.height * scale).rounded()))
                    cfg.showsCursor = false
                    cfg.scalesToFit = true
                    if let cg = try? await SCScreenshotManager.captureImage(
                        contentFilter: SCContentFilter(desktopIndependentWindow: win), configuration: cfg
                    ) {
                        cache[item.id] = NSImage(cgImage: cg, size: NSSize(width: f.width, height: f.height))
                    }
                }
            }
        }
        for item in items where cache[item.id] == nil {
            if let fallback = fallbackAppIcon(forPID: item.ownerPID, bundleIdentifier: item.bundleIdentifier, scale: scale) {
                cache[item.id] = fallback
            }
        }
        return cache
    }

    /// Thread-safe 18x18 app icon fallback using `CGContext` (never `NSImage.lockFocus()` off-main).
    static func fallbackAppIcon(forPID pid: pid_t, bundleIdentifier: String?, scale: CGFloat = 2.0) -> NSImage? {
        let raw = (pid > 0 ? NSRunningApplication(processIdentifier: pid)?.icon : nil)
            ?? bundleIdentifier.flatMap { !$0.isEmpty ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) : nil }
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
        guard let source = raw else { return nil }
        let size = NSSize(width: 18, height: 18), s = max(1.0, scale)
        let pw = max(1, Int((size.width * s).rounded())), ph = max(1, Int((size.height * s).rounded()))
        var rect = NSRect(origin: .zero, size: size)
        if let cgSrc = source.cgImage(forProposedRect: &rect, context: nil, hints: nil),
           let cs = CGColorSpace(name: CGColorSpace.sRGB),
           let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                               space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
            ctx.interpolationQuality = .high
            ctx.draw(cgSrc, in: CGRect(x: 0, y: 0, width: pw, height: ph))
            if let img = ctx.makeImage() { return NSImage(cgImage: img, size: size) }
        }
        let copy = source.copy() as? NSImage ?? source
        copy.size = size
        return copy
    }

    // MARK: - Left App Menu Bar Extent & Bounded AX Helpers

    @MainActor
    static func activeAppLeftMenuMaxX(on screen: NSScreen) -> CGFloat {
        activeAppLeftMenuMaxX(screenMinX: screen.frame.minX, screenMaxX: screen.frame.maxX)
    }

    static func activeAppLeftMenuMaxX(screenMinX: CGFloat, screenMaxX: CGFloat) -> CGFloat {
        let fallback = screenMinX + 360
        guard AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication else { return fallback }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.08
        guard let bar = axElement(AXUIElementCreateApplication(front.processIdentifier), kAXMenuBarAttribute, deadline),
              let children = axChildren(bar, kAXChildrenAttribute, deadline), !children.isEmpty else { return fallback }
        var maxX = screenMinX, found = false
        for child in children.prefix(32) where ProcessInfo.processInfo.systemUptime < deadline {
            if let f = readAXFrameCG(child, deadline: deadline), f.minX >= screenMinX - 4, f.maxX <= screenMaxX + 4 {
                maxX = max(maxX, f.maxX); found = true
            }
        }
        return found ? maxX : fallback
    }

    private static func copyAX(_ el: AXUIElement, _ attr: String, _ deadline: TimeInterval) -> CFTypeRef? {
        let rem = deadline - ProcessInfo.processInfo.systemUptime
        guard rem > 0.001 else { return nil }
        AXUIElementSetMessagingTimeout(el, Float(min(0.04, rem)))
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &val) == .success,
              ProcessInfo.processInfo.systemUptime <= deadline + 0.01 else { return nil }
        return val
    }

    private static func axElement(_ parent: AXUIElement, _ attr: String, _ deadline: TimeInterval) -> AXUIElement? {
        guard let raw = copyAX(parent, attr, deadline), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    private static func axChildren(_ parent: AXUIElement, _ attr: String, _ deadline: TimeInterval) -> [AXUIElement]? {
        guard let raw = copyAX(parent, attr, deadline), CFGetTypeID(raw) == CFArrayGetTypeID() else { return nil }
        return raw as? [AXUIElement]
    }

    private static func readAXFrameCG(_ el: AXUIElement, deadline: TimeInterval) -> CGRect? {
        guard let pos = copyAX(el, kAXPositionAttribute, deadline), CFGetTypeID(pos) == AXValueGetTypeID(),
              let sz = copyAX(el, kAXSizeAttribute, deadline), CFGetTypeID(sz) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(pos, to: AXValue.self), .cgPoint, &p),
              AXValueGetValue(unsafeBitCast(sz, to: AXValue.self), .cgSize, &s),
              p.x.isFinite, p.y.isFinite, s.width.isFinite, s.height.isFinite, s.width > 0, s.height > 0 else { return nil }
        return CGRect(origin: p, size: s)
    }
}
