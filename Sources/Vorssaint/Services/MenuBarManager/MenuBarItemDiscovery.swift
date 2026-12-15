// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Discovers macOS menu bar status items via a hybrid CGWindowList + AX Extras pipeline,
/// looks up live CoreGraphics window bounds, measures active app menu bar extent, and
/// captures live item icons via ScreenCaptureKit with clean app-icon fallbacks.
enum MenuBarItemDiscovery {
    /// Snapshot of display geometry captured on the main thread so discovery can run safely off-main.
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
            let cgTop = primaryTop - screen.frame.maxY
            let cgFrame = CGRect(
                x: screen.frame.minX,
                y: cgTop,
                width: screen.frame.width,
                height: screen.frame.height
            )
            let others: [CGRect] = screens.compactMap { other in
                guard other != screen else { return nil }
                let otherTop = primaryTop - other.frame.maxY
                return CGRect(
                    x: other.frame.minX,
                    y: otherTop,
                    width: other.frame.width,
                    height: other.frame.height
                )
            }

            self.screenFrame = screen.frame
            self.visibleFrame = screen.visibleFrame
            self.primaryTop = primaryTop
            self.menuBarHeight = height
            self.cgScreenFrame = cgFrame
            self.otherScreenCGFrames = others
            self.notchRectCG = MenuBarItemDiscovery.notchRectCG(on: screen, primaryTop: primaryTop, menuBarHeight: height)
            self.backingScaleFactor = max(1, screen.backingScaleFactor)
            self.isPrimaryScreen = (screen == screens.first) || screen.frame.origin == .zero
        }
    }

    // MARK: - Display Geometry Helpers

    /// Returns the effective menu bar height for `screen` in points.
    @MainActor
    static func menuBarHeight(on screen: NSScreen) -> CGFloat {
        let visibleInset = screen.frame.maxY - screen.visibleFrame.maxY
        if visibleInset > 1 {
            return visibleInset
        }
        let safeTop = screen.safeAreaInsets.top
        if safeTop > 1 {
            return safeTop
        }
        return max(NSStatusBar.system.thickness, 24)
    }

    /// Returns whether `screen` has a physical camera notch splitting the menu bar.
    @MainActor
    static func hasNotch(on screen: NSScreen) -> Bool {
        guard let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea
        else {
            return false
        }
        return right.minX > left.maxX
    }

    /// Returns the display notch rectangle in AppKit bottom-left screen coordinates, if present.
    @MainActor
    static func notchRectAppKit(on screen: NSScreen) -> CGRect? {
        guard let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea,
              right.minX > left.maxX
        else {
            return nil
        }
        let height = menuBarHeight(on: screen)
        return CGRect(
            x: left.maxX,
            y: screen.frame.maxY - height,
            width: right.minX - left.maxX,
            height: height
        )
    }

    /// Returns the display notch rectangle in CoreGraphics top-left coordinates, if present.
    @MainActor
    static func notchRectCG(
        on screen: NSScreen,
        primaryTop: CGFloat? = nil,
        menuBarHeight: CGFloat? = nil
    ) -> CGRect? {
        guard let left = screen.auxiliaryTopLeftArea,
              let right = screen.auxiliaryTopRightArea,
              right.minX > left.maxX
        else {
            return nil
        }
        let resolvedPrimaryTop = primaryTop ?? NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let resolvedHeight = menuBarHeight ?? self.menuBarHeight(on: screen)
        let cgTop = resolvedPrimaryTop - screen.frame.maxY
        return CGRect(
            x: left.maxX,
            y: cgTop,
            width: right.minX - left.maxX,
            height: resolvedHeight
        )
    }

    // MARK: - Hybrid Status Item Discovery

    /// Discovers raw menu bar windows on `screen`, excluding `excludingWindowIDs` (our own
    /// control items). Vorssaint's non-control status items (main icon, metrics, clipboard preview)
    /// share `ownPID` and remain discoverable as normal movable items.
    @MainActor
    static func discoverRawWindows(
        on screen: NSScreen,
        excludingWindowIDs: Set<CGWindowID>,
        ownPID: pid_t
    ) -> [MenuBarRawWindow] {
        let context = ScreenContext(screen: screen)
        return discoverRawWindows(context: context, excludingWindowIDs: excludingWindowIDs, ownPID: ownPID)
    }

    /// Off-main-safe discovery entry point operating on a pre-captured `ScreenContext`.
    static func discoverRawWindows(
        context: ScreenContext,
        excludingWindowIDs: Set<CGWindowID>,
        ownPID: pid_t
    ) -> [MenuBarRawWindow] {
        _ = ownPID
        let runningAppsByPID = buildRunningAppsIndex()
        let cgResult = discoverViaCGWindowList(
            context: context,
            excludingWindowIDs: excludingWindowIDs,
            runningAppsByPID: runningAppsByPID
        )
        var results = cgResult.windows

        let shouldAugmentWithAX: Bool
        if #available(macOS 27, *) {
            shouldAugmentWithAX = true
        } else {
            shouldAugmentWithAX = results.count < 2
        }

        if shouldAugmentWithAX, AXIsProcessTrusted() {
            let axExtras = discoverViaAXExtras(
                context: context,
                existingWindows: results,
                excludedFrames: cgResult.excludedFrames,
                runningAppsByPID: runningAppsByPID
            )
            results.append(contentsOf: axExtras)
        }

        return results
    }

    private struct RunningAppInfo {
        let bundleIdentifier: String?
        let localizedName: String?
    }

    private static func buildRunningAppsIndex() -> [pid_t: RunningAppInfo] {
        var index: [pid_t: RunningAppInfo] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            index[app.processIdentifier] = RunningAppInfo(
                bundleIdentifier: app.bundleIdentifier,
                localizedName: app.localizedName
            )
        }
        return index
    }

    private static func discoverViaCGWindowList(
        context: ScreenContext,
        excludingWindowIDs: Set<CGWindowID>,
        runningAppsByPID: [pid_t: RunningAppInfo]
    ) -> (windows: [MenuBarRawWindow], excludedFrames: [CGRect]) {
        guard let windowList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return ([], [])
        }

        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        let cgScreenFrame = context.cgScreenFrame
        let cgScreenTop = cgScreenFrame.minY
        let menuBarHeight = context.menuBarHeight

        var discovered: [MenuBarRawWindow] = []
        discovered.reserveCapacity(32)
        var excludedFrames: [CGRect] = []
        excludedFrames.reserveCapacity(excludingWindowIDs.count)

        for info in windowList {
            guard let windowNumber = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  windowNumber != 0
            else {
                continue
            }

            if excludingWindowIDs.contains(windowNumber) {
                if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                   let bounds = CGRect(dictionaryRepresentation: boundsDict),
                   !bounds.isNull,
                   bounds.width > 0,
                   bounds.height > 0
                {
                    excludedFrames.append(bounds)
                }
                continue
            }

            guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  layer >= statusLevel,
                  layer <= statusLevel + 1
            else {
                continue
            }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width > 0,
                  bounds.width < cgScreenFrame.width - 2,
                  bounds.height > 0,
                  bounds.height <= menuBarHeight + 6
            else {
                continue
            }

            let ownerPID = pid_t((info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0)
            let rawOwnerName = (info[kCGWindowOwnerName as String] as? String) ?? ""
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0

            // Exclude Window Server background bar chrome.
            let lowerOwner = rawOwnerName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if (lowerOwner == "window server" || lowerOwner == "windowserver")
                && (bounds.width >= cgScreenFrame.width - 2 || alpha <= 0)
            {
                continue
            }

            // Vertical band check in CoreGraphics top-left coordinates.
            guard bounds.minY >= cgScreenTop - 4,
                  bounds.minY <= cgScreenTop + menuBarHeight + 4
            else {
                continue
            }

            // Horizontal filter for multi-display: accept items on this display, plus off-screen
            // hidden items pushed to the left that do not belong to another attached display.
            let onThisScreenHorizontally =
                bounds.midX >= cgScreenFrame.minX - 2 && bounds.midX <= cgScreenFrame.maxX + 2
            let pushedOffLeft = bounds.maxX < cgScreenFrame.minX + 2
            if !onThisScreenHorizontally {
                guard pushedOffLeft else { continue }
                let belongsToAnotherScreen = context.otherScreenCGFrames.contains { other in
                    bounds.midX >= other.minX - 2
                        && bounds.midX <= other.maxX + 2
                        && bounds.minY >= other.minY - 4
                        && bounds.minY <= other.minY + menuBarHeight + 6
                }
                if belongsToAnotherScreen {
                    continue
                }
            }

            let rawOnScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true
            let isEffectivelyOnScreen = rawOnScreen && onThisScreenHorizontally && alpha > 0

            let appInfo = runningAppsByPID[ownerPID] ?? {
                guard ownerPID > 0, let running = NSRunningApplication(processIdentifier: ownerPID) else {
                    return nil
                }
                return RunningAppInfo(
                    bundleIdentifier: running.bundleIdentifier,
                    localizedName: running.localizedName
                )
            }()

            let ownerName = rawOwnerName.isEmpty ? (appInfo?.localizedName ?? "") : rawOwnerName
            let title = info[kCGWindowName as String] as? String

            discovered.append(
                MenuBarRawWindow(
                    windowID: windowNumber,
                    ownerPID: ownerPID,
                    ownerName: ownerName,
                    bundleIdentifier: appInfo?.bundleIdentifier,
                    title: title,
                    frame: bounds,
                    isOnScreen: isEffectivelyOnScreen
                )
            )
        }

        return (discovered, excludedFrames)
    }

    // MARK: - macOS 27+ / AX Extras Augmentation

    private static let axPerElementTimeout: Float = 0.04
    private static let axTotalBudget: TimeInterval = 0.25

    private static func discoverViaAXExtras(
        context: ScreenContext,
        existingWindows: [MenuBarRawWindow],
        excludedFrames: [CGRect],
        runningAppsByPID: [pid_t: RunningAppInfo]
    ) -> [MenuBarRawWindow] {
        let deadline = ProcessInfo.processInfo.systemUptime + axTotalBudget
        let cgScreenFrame = context.cgScreenFrame

        var augmented: [MenuBarRawWindow] = []
        var occupiedFrames = existingWindows.map(\.frame) + excludedFrames

        // 1. Check com.apple.MenuBarAgent host windows (macOS 27 hosted slots).
        for host in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent")
            where !host.isTerminated
        {
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            let appElement = AXUIElementCreateApplication(host.processIdentifier)
            guard let windows = readAXChildren(appElement, attribute: kAXWindowsAttribute, deadline: deadline),
                  windows.count <= 32
            else { continue }

            for window in windows {
                guard ProcessInfo.processInfo.systemUptime < deadline else { break }
                guard let slots = readAXChildren(window, attribute: kAXChildrenAttribute, deadline: deadline),
                      slots.count <= 128
                else { continue }

                for slot in slots {
                    guard ProcessInfo.processInfo.systemUptime < deadline else { break }
                    guard let frame = readAXFrameCG(slot, deadline: deadline),
                          isValidAXSlotFrame(frame, context: context),
                          !overlapsExisting(frame, existing: occupiedFrames)
                    else { continue }

                    var slotPID: pid_t = host.processIdentifier
                    if AXUIElementGetPid(slot, &slotPID) != .success {
                        slotPID = host.processIdentifier
                    }
                    let appInfo = runningAppsByPID[slotPID]
                    let title = readAXString(slot, attribute: kAXTitleAttribute, deadline: deadline)
                        ?? readAXString(slot, attribute: kAXDescriptionAttribute, deadline: deadline)
                    let ownerName = appInfo?.localizedName ?? host.localizedName ?? "MenuBarAgent"
                    let onScreen = frame.midX >= cgScreenFrame.minX - 2 && frame.midX <= cgScreenFrame.maxX + 2

                    occupiedFrames.append(frame)
                    augmented.append(
                        MenuBarRawWindow(
                            windowID: 0,
                            ownerPID: slotPID,
                            ownerName: ownerName,
                            bundleIdentifier: appInfo?.bundleIdentifier,
                            title: title,
                            frame: frame,
                            isOnScreen: onScreen
                        )
                    )
                }
            }
        }

        // 2. Check running applications' kAXExtrasMenuBarAttribute within the remaining shared budget.
        let runningApps = NSWorkspace.shared.runningApplications
        for app in runningApps where !app.isTerminated {
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            let pid = app.processIdentifier
            let appElement = AXUIElementCreateApplication(pid)

            guard let extrasBar = readAXElement(appElement, attribute: kAXExtrasMenuBarAttribute, deadline: deadline),
                  let children = readAXChildren(extrasBar, attribute: kAXChildrenAttribute, deadline: deadline),
                  children.count <= 64
            else { continue }

            let appInfo = runningAppsByPID[pid]
            let ownerName = appInfo?.localizedName ?? app.localizedName ?? ""

            for child in children {
                guard ProcessInfo.processInfo.systemUptime < deadline else { break }
                guard let frame = readAXFrameCG(child, deadline: deadline),
                      isValidAXSlotFrame(frame, context: context),
                      !overlapsExisting(frame, existing: occupiedFrames)
                else { continue }

                let title = readAXString(child, attribute: kAXTitleAttribute, deadline: deadline)
                    ?? readAXString(child, attribute: kAXDescriptionAttribute, deadline: deadline)
                let onScreen = frame.midX >= cgScreenFrame.minX - 2 && frame.midX <= cgScreenFrame.maxX + 2

                occupiedFrames.append(frame)
                augmented.append(
                    MenuBarRawWindow(
                        windowID: 0,
                        ownerPID: pid,
                        ownerName: ownerName,
                        bundleIdentifier: appInfo?.bundleIdentifier ?? app.bundleIdentifier,
                        title: title,
                        frame: frame,
                        isOnScreen: onScreen
                    )
                )
            }
        }

        return augmented
    }

    private static func isValidAXSlotFrame(
        _ frame: CGRect,
        context: ScreenContext
    ) -> Bool {
        let cgScreenFrame = context.cgScreenFrame
        let cgScreenTop = cgScreenFrame.minY
        let menuBarHeight = context.menuBarHeight

        guard frame.width > 0,
              frame.width < cgScreenFrame.width - 2,
              frame.height > 0,
              frame.height <= menuBarHeight + 6,
              frame.minY >= cgScreenTop - 4,
              frame.minY <= cgScreenTop + menuBarHeight + 4
        else {
            return false
        }

        let onThisScreenHorizontally =
            frame.midX >= cgScreenFrame.minX - 2 && frame.midX <= cgScreenFrame.maxX + 2
        if !onThisScreenHorizontally {
            let pushedOffLeft = frame.maxX < cgScreenFrame.minX + 2
            guard pushedOffLeft else { return false }
            let belongsToAnotherScreen = context.otherScreenCGFrames.contains { other in
                frame.midX >= other.minX - 2
                    && frame.midX <= other.maxX + 2
                    && frame.minY >= other.minY - 4
                    && frame.minY <= other.minY + menuBarHeight + 6
            }
            if belongsToAnotherScreen {
                return false
            }
        }
        return true
    }

    private static func overlapsExisting(_ candidate: CGRect, existing: [CGRect]) -> Bool {
        for rect in existing {
            if abs(rect.minX - candidate.minX) <= 4 && abs(rect.maxX - candidate.maxX) <= 4 {
                return true
            }
            if abs(rect.midX - candidate.midX) <= 4 && rect.intersects(candidate) {
                return true
            }
        }
        return false
    }

    // MARK: - Live Window Bounds Lookup

    /// Fast lookup of the exact current CoreGraphics bounds for `windowID`.
    static func liveFrame(forWindowID windowID: CGWindowID) -> CGRect? {
        guard windowID != 0 else { return nil }

        // Prefer O(1) single-window lookup first; fall back to full list if needed.
        if let single = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
           let rect = extractValidFrame(for: windowID, in: single)
        {
            return rect
        }

        guard let allWindows = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        return extractValidFrame(for: windowID, in: allWindows)
    }

    private static func extractValidFrame(for windowID: CGWindowID, in list: [[String: Any]]) -> CGRect? {
        for info in list {
            guard let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  number == windowID,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  !bounds.isNull,
                  bounds.width > 0,
                  bounds.height > 0
            else {
                continue
            }
            return bounds
        }
        return nil
    }

    // MARK: - Icon Capture

    /// Captures live status-item icons via ScreenCaptureKit when Screen Recording permission is
    /// granted, preserving cached icons for collapsed/off-screen items and falling back to
    /// cleanly resized application icons whenever a live capture is unavailable.
    static func captureIcons(
        for items: [MenuBarItemSnapshot],
        existingCache: [String: NSImage]
    ) async -> [String: NSImage] {
        var cache = existingCache

        let scaleFactor: CGFloat = await MainActor.run {
            NSScreen.withMenuBar?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        }

        if CGPreflightScreenCaptureAccess() {
            let eligible = items.filter { item in
                item.isOnScreen && item.windowID != 0 && item.frame.width > 1 && item.frame.height > 1
            }

            if !eligible.isEmpty,
               let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            {
                let scWindowsByID = Dictionary(
                    content.windows.map { ($0.windowID, $0) },
                    uniquingKeysWith: { first, _ in first }
                )

                // Bound per-pass screenshots so pathological menu bars never stall refresh.
                for item in eligible.prefix(48) {
                    if Task.isCancelled { break }
                    guard let scWindow = scWindowsByID[item.windowID] else { continue }

                    let sourceFrame = (scWindow.frame.width > 1 && scWindow.frame.height > 1)
                        ? scWindow.frame
                        : item.frame
                    guard sourceFrame.width > 1, sourceFrame.height > 1 else { continue }

                    let config = SCStreamConfiguration()
                    config.width = max(1, Int((sourceFrame.width * scaleFactor).rounded()))
                    config.height = max(1, Int((sourceFrame.height * scaleFactor).rounded()))
                    config.showsCursor = false
                    config.scalesToFit = true

                    let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                    if let cgImage = try? await SCScreenshotManager.captureImage(
                        contentFilter: filter,
                        configuration: config
                    ) {
                        let image = NSImage(
                            cgImage: cgImage,
                            size: NSSize(width: sourceFrame.width, height: sourceFrame.height)
                        )
                        cache[item.id] = image
                    }
                }
            }
        }

        for item in items where cache[item.id] == nil {
            if let fallback = fallbackAppIcon(
                forPID: item.ownerPID,
                bundleIdentifier: item.bundleIdentifier,
                scale: scaleFactor
            ) {
                cache[item.id] = fallback
            }
        }

        return cache
    }

    /// Returns a cleanly resized 18x18 application icon for fallback display, rendered off-main
    /// safely via `CGContext` / `NSBitmapImageRep` without ever calling `NSImage.lockFocus()`.
    static func fallbackAppIcon(
        forPID pid: pid_t,
        bundleIdentifier: String?,
        scale: CGFloat = 2.0
    ) -> NSImage? {
        var rawIcon: NSImage?
        if pid > 0, let running = NSRunningApplication(processIdentifier: pid) {
            rawIcon = running.icon
        }
        if rawIcon == nil,
           let bundleIdentifier,
           !bundleIdentifier.isEmpty,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
        {
            rawIcon = NSWorkspace.shared.icon(forFile: appURL.path)
        }
        guard let source = rawIcon else { return nil }
        return resizedIcon(source, to: NSSize(width: 18, height: 18), scale: max(1.0, scale))
    }

    private static func resizedIcon(_ source: NSImage, to size: NSSize, scale: CGFloat = 2.0) -> NSImage {
        let pixelWidth = max(1, Int((size.width * scale).rounded()))
        let pixelHeight = max(1, Int((size.height * scale).rounded()))
        var proposedRect = NSRect(origin: .zero, size: size)

        if let cgSource = source.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil),
           let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
           let cgContext = CGContext(
               data: nil,
               width: pixelWidth,
               height: pixelHeight,
               bitsPerComponent: 8,
               bytesPerRow: 0,
               space: colorSpace,
               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
           )
        {
            cgContext.interpolationQuality = .high
            cgContext.draw(cgSource, in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            if let cgResized = cgContext.makeImage() {
                return NSImage(cgImage: cgResized, size: size)
            }
        }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
            let copy = source.copy() as? NSImage ?? source
            copy.size = size
            return copy
        }

        rep.size = size
        let previousContext = NSGraphicsContext.current
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        source.draw(
            in: NSRect(origin: .zero, size: size),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        context.flushGraphics()
        NSGraphicsContext.current = previousContext

        let resized = NSImage(size: size)
        resized.addRepresentation(rep)
        return resized
    }

    // MARK: - Left App Menu Bar Extent

    /// Reads the rightmost X coordinate (in CoreGraphics top-left coordinates) of the frontmost
    /// application's left-side menu bar items, used for hover-on-empty-menu-bar detection.
    @MainActor
    static func activeAppLeftMenuMaxX(on screen: NSScreen) -> CGFloat {
        let screenFrame = screen.frame
        return activeAppLeftMenuMaxX(screenMinX: screenFrame.minX, screenMaxX: screenFrame.maxX)
    }

    /// Off-main-safe variant accepting pre-captured screen horizontal bounds.
    static func activeAppLeftMenuMaxX(screenMinX: CGFloat, screenMaxX: CGFloat) -> CGFloat {
        let fallback = screenMinX + 360
        guard AXIsProcessTrusted(),
              let frontmost = NSWorkspace.shared.frontmostApplication
        else {
            return fallback
        }

        let deadline = ProcessInfo.processInfo.systemUptime + 0.08
        let appElement = AXUIElementCreateApplication(frontmost.processIdentifier)
        guard let menuBar = readAXElement(appElement, attribute: kAXMenuBarAttribute, deadline: deadline),
              let children = readAXChildren(menuBar, attribute: kAXChildrenAttribute, deadline: deadline),
              !children.isEmpty
        else {
            return fallback
        }

        var maxX = screenMinX
        var foundAny = false
        for child in children.prefix(32) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            guard let frame = readAXFrameCG(child, deadline: deadline) else { continue }
            if frame.minX >= screenMinX - 4 && frame.maxX <= screenMaxX + 4 {
                maxX = max(maxX, frame.maxX)
                foundAny = true
            }
        }

        return foundAny ? maxX : fallback
    }

    // MARK: - Bounded AX Helpers

    private static func copyAXAttribute(
        _ element: AXUIElement,
        attribute: String,
        deadline: TimeInterval
    ) -> CFTypeRef? {
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        guard remaining > 0.001 else { return nil }
        AXUIElementSetMessagingTimeout(element, Float(min(Double(axPerElementTimeout), remaining)))
        var result: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, attribute as CFString, &result)
        guard status == .success, ProcessInfo.processInfo.systemUptime <= deadline + 0.01 else {
            return nil
        }
        return result
    }

    private static func readAXElement(
        _ parent: AXUIElement,
        attribute: String,
        deadline: TimeInterval
    ) -> AXUIElement? {
        guard let raw = copyAXAttribute(parent, attribute: attribute, deadline: deadline),
              CFGetTypeID(raw) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return unsafeBitCast(raw, to: AXUIElement.self)
    }

    private static func readAXChildren(
        _ parent: AXUIElement,
        attribute: String,
        deadline: TimeInterval
    ) -> [AXUIElement]? {
        guard let raw = copyAXAttribute(parent, attribute: attribute, deadline: deadline),
              CFGetTypeID(raw) == CFArrayGetTypeID()
        else {
            return nil
        }
        return raw as? [AXUIElement]
    }

    private static func readAXString(
        _ element: AXUIElement,
        attribute: String,
        deadline: TimeInterval
    ) -> String? {
        copyAXAttribute(element, attribute: attribute, deadline: deadline) as? String
    }

    private static func readAXFrameCG(
        _ element: AXUIElement,
        deadline: TimeInterval
    ) -> CGRect? {
        guard let positionRaw = copyAXAttribute(element, attribute: kAXPositionAttribute, deadline: deadline),
              CFGetTypeID(positionRaw) == AXValueGetTypeID(),
              let sizeRaw = copyAXAttribute(element, attribute: kAXSizeAttribute, deadline: deadline),
              CFGetTypeID(sizeRaw) == AXValueGetTypeID()
        else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeBitCast(positionRaw, to: AXValue.self), .cgPoint, &point),
              AXValueGetValue(unsafeBitCast(sizeRaw, to: AXValue.self), .cgSize, &size),
              point.x.isFinite, point.y.isFinite,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0
        else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }
}
