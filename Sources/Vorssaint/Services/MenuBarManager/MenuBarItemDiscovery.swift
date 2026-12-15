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
    static func discoverRawWindows(on screen: NSScreen, excludingWindowIDs: Set<CGWindowID>, ownPID: pid_t,
                                   excludingFrames: [CGRect] = []) -> [MenuBarRawWindow] {
        discoverRawWindows(context: ScreenContext(screen: screen), excludingWindowIDs: excludingWindowIDs,
                           ownPID: ownPID, excludingFrames: excludingFrames)
    }

    static func discoverRawWindows(context: ScreenContext, excludingWindowIDs: Set<CGWindowID>, ownPID: pid_t,
                                   excludingFrames: [CGRect] = []) -> [MenuBarRawWindow] {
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
            results.append(contentsOf: discoverViaAXExtras(
                context: context, ownPID: ownPID,
                occupied: results.map(\.frame) + cg.excludedFrames + excludingFrames,
                appsByPID: appsByPID
            ))
        }
        return results
    }

    /// Reads the live CG slot frames of Vorssaint's own control status items from `MenuBarAgent` on macOS 27+.
    static func controlSlotFramesCG(ownPID: pid_t, context: ScreenContext) -> [String: CGRect] {
        guard AXIsProcessTrusted() else { return [:] }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.15
        var out: [String: CGRect] = [:]
        for win in menuBarAgentWindows(matching: context, deadline: deadline) {
            guard let slots = axChildren(win, kAXChildrenAttribute, deadline), slots.count <= 128 else { continue }
            for slot in slots where ProcessInfo.processInfo.systemUptime < deadline {
                guard let child = axChildren(slot, kAXChildrenAttribute, deadline)?.first else { continue }
                var childPID: pid_t = 0
                guard AXUIElementGetPid(child, &childPID) == .success, childPID == ownPID,
                      let ident = copyAX(child, kAXIdentifierAttribute, deadline) as? String,
                      ident.hasPrefix(MenuBarControlRole.identifierPrefix),
                      let frame = readAXFrameCG(slot, deadline: deadline) else { continue }
                out[ident] = frame
            }
        }
        return out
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

    // MARK: - macOS 27+ MenuBarAgent & AX Extras Discovery

    private static func menuBarAgentWindows(matching context: ScreenContext, deadline: TimeInterval) -> [AXUIElement] {
        let sf = context.cgScreenFrame
        var matched: [AXUIElement] = []
        for host in NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent") where !host.isTerminated {
            guard ProcessInfo.processInfo.systemUptime < deadline,
                  let windows = axChildren(AXUIElementCreateApplication(host.processIdentifier), kAXWindowsAttribute, deadline),
                  windows.count <= 32 else { continue }
            for win in windows where ProcessInfo.processInfo.systemUptime < deadline {
                guard let wf = readAXFrameCG(win, deadline: deadline) else { continue }
                if abs(wf.minX - sf.minX) <= 4 && abs(wf.minY - sf.minY) <= 6 {
                    matched.append(win)
                }
            }
        }
        return matched
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for v in values {
            if let t = v?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        }
        return nil
    }

    private static func cleanSystemExtraLabel(description: String?, identifier: String?) -> String? {
        if let raw = description?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            // Strip live status suffixes like "Wi-Fi, connected, 3 bars" or "Battery, 98%".
            let head = raw.split(separator: ",", maxSplits: 1).first.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? raw
            if !head.isEmpty { return head }
        }
        if let id = identifier?.lowercased() {
            let tail = id.split(separator: ".").last.map(String.init) ?? id
            return MenuBarManagerSupport.humanControlCenterTitle(tail) ?? tail.capitalized
        }
        return nil
    }

    private static func discoverViaAXExtras(context: ScreenContext, ownPID: pid_t, occupied initialOccupied: [CGRect],
                                            appsByPID: [pid_t: RunningAppInfo]) -> [MenuBarRawWindow] {
        let deadline = ProcessInfo.processInfo.systemUptime + 0.35
        var augmented: [MenuBarRawWindow] = [], occupied = initialOccupied

        func isOccupied(_ frame: CGRect) -> Bool {
            occupied.contains {
                (abs($0.minX - frame.minX) <= 4 && abs($0.maxX - frame.maxX) <= 4)
                    || (abs($0.midX - frame.midX) <= 4 && $0.intersects(frame))
            }
        }

        func isOwnControl(pid: pid_t, identifier: String?, frame: CGRect) -> Bool {
            if let identifier, identifier.hasPrefix(MenuBarControlRole.identifierPrefix) { return true }
            if pid == ownPID && frame.width >= 120 { return true }
            return false
        }

        // 1) Primary macOS 27 path: walk MenuBarAgent's screen-matched AXWindow slots and descend into each slot's real owner/system child.
        let agentPIDs = Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").map(\.processIdentifier))
        for win in menuBarAgentWindows(matching: context, deadline: deadline) {
            guard let slots = axChildren(win, kAXChildrenAttribute, deadline), slots.count <= 128 else { continue }
            for slot in slots where ProcessInfo.processInfo.systemUptime < deadline {
                guard let frame = readAXFrameCG(slot, deadline: deadline) else { continue }
                let validity = isValidBarSlot(frame, context: context)
                guard validity.valid, !isOccupied(frame) else { continue }

                guard let child = axChildren(slot, kAXChildrenAttribute, deadline)?.first else { continue }
                var childPID: pid_t = 0
                let hasChildPID = AXUIElementGetPid(child, &childPID) == .success

                if hasChildPID && !agentPIDs.contains(childPID) {
                    // Third-party or non-MenuBarAgent system app status item.
                    let axID = copyAX(child, kAXIdentifierAttribute, deadline) as? String
                    if isOwnControl(pid: childPID, identifier: axID, frame: frame) {
                        occupied.append(frame); continue
                    }
                    let axTitle = copyAX(child, kAXTitleAttribute, deadline) as? String
                    let axDesc = copyAX(child, kAXDescriptionAttribute, deadline) as? String
                    let axHelp = copyAX(child, kAXHelpAttribute, deadline) as? String
                    let info = appsByPID[childPID] ?? NSRunningApplication(processIdentifier: childPID).map {
                        RunningAppInfo(bundleIdentifier: $0.bundleIdentifier, localizedName: $0.localizedName)
                    }
                    let owner = firstNonEmpty(info?.localizedName, axTitle, axDesc) ?? "App"
                    let title = firstNonEmpty(axHelp, axDesc, axTitle, axID)
                    occupied.append(frame)
                    augmented.append(MenuBarRawWindow(
                        windowID: 0, ownerPID: childPID, ownerName: owner,
                        bundleIdentifier: info?.bundleIdentifier ?? axID,
                        title: title, frame: frame, isOnScreen: validity.onScreen
                    ))
                } else {
                    // Apple system item hosted inside MenuBarAgent -> AXHostingView -> AXMenuBarItem (AXMenuExtra).
                    let inner = axChildren(child, kAXChildrenAttribute, deadline)?.first ?? child
                    let axID = copyAX(inner, kAXIdentifierAttribute, deadline) as? String
                    let axDesc = copyAX(inner, kAXDescriptionAttribute, deadline) as? String
                    let axTitle = copyAX(inner, kAXTitleAttribute, deadline) as? String
                    let label = cleanSystemExtraLabel(description: firstNonEmpty(axDesc, axTitle), identifier: axID) ?? "System"
                    let pid = hasChildPID ? childPID : (agentPIDs.first ?? 0)
                    occupied.append(frame)
                    augmented.append(MenuBarRawWindow(
                        windowID: 0, ownerPID: pid, ownerName: label,
                        bundleIdentifier: axID ?? "com.apple.controlcenter",
                        title: label, frame: frame, isOnScreen: validity.onScreen
                    ))
                }
            }
        }

        // 2) Fallback / enrichment: walk each app's kAXExtrasMenuBarAttribute for anything not yet covered.
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated && !agentPIDs.contains(app.processIdentifier) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { break }
            let pid = app.processIdentifier
            guard let bar = axElement(AXUIElementCreateApplication(pid), kAXExtrasMenuBarAttribute, deadline),
                  let children = axChildren(bar, kAXChildrenAttribute, deadline), children.count <= 64 else { continue }
            for child in children where ProcessInfo.processInfo.systemUptime < deadline {
                guard let frame = readAXFrameCG(child, deadline: deadline) else { continue }
                let axID = copyAX(child, kAXIdentifierAttribute, deadline) as? String
                if isOwnControl(pid: pid, identifier: axID, frame: frame) { occupied.append(frame); continue }
                let validity = isValidBarSlot(frame, context: context)
                guard validity.valid, !isOccupied(frame) else { continue }
                let axTitle = copyAX(child, kAXTitleAttribute, deadline) as? String
                let axDesc = copyAX(child, kAXDescriptionAttribute, deadline) as? String
                let axHelp = copyAX(child, kAXHelpAttribute, deadline) as? String
                occupied.append(frame)
                augmented.append(MenuBarRawWindow(
                    windowID: 0, ownerPID: pid,
                    ownerName: firstNonEmpty(app.localizedName, axTitle) ?? "",
                    bundleIdentifier: app.bundleIdentifier,
                    title: firstNonEmpty(axHelp, axDesc, axTitle, axID),
                    frame: frame, isOnScreen: validity.onScreen
                ))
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

    static func captureIcons(for items: [MenuBarItemSnapshot], existingCache: [String: NSImage],
                             screenContext: ScreenContext? = nil) async -> [String: NSImage] {
        var cache = existingCache
        let scale: CGFloat = await MainActor.run {
            screenContext?.backingScaleFactor
                ?? NSScreen.withMenuBar?.backingScaleFactor
                ?? NSScreen.main?.backingScaleFactor ?? 2.0
        }
        if CGPreflightScreenCaptureAccess() {
            let onScreen = items.filter { $0.isOnScreen && $0.frame.width > 1 && $0.frame.height > 1 }
            let windowed = onScreen.filter { $0.windowID != 0 }
            let axOnly = onScreen.filter { $0.windowID == 0 }

            if !onScreen.isEmpty,
               let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
                // macOS 14-26: per-window crisp transparent capture.
                if !windowed.isEmpty {
                    let byID = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
                    for item in windowed.prefix(48) where !Task.isCancelled {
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

                // macOS 27+: fast display menu bar strip capture cropped cleanly to each AX slot.
                if !axOnly.isEmpty, let disp = matchingDisplay(in: content.displays, context: screenContext, items: axOnly) {
                    let df = disp.frame
                    let sorted = axOnly.filter { $0.frame.midX >= df.minX && $0.frame.midX <= df.maxX }
                        .sorted { $0.frame.minX < $1.frame.minX }
                    // Group into <= 1400pt horizontal chunks so pixel width stays well under SC texture limits.
                    var chunkStart = 0
                    while chunkStart < sorted.count && !Task.isCancelled {
                        let minX = max(df.minX, floor(sorted[chunkStart].frame.minX))
                        var chunkEnd = chunkStart
                        while chunkEnd + 1 < sorted.count,
                              ceil(sorted[chunkEnd + 1].frame.maxX) - minX <= 1400 {
                            chunkEnd += 1
                        }
                        let maxX = min(df.maxX, ceil(sorted[chunkEnd].frame.maxX))
                        let barH = max(screenContext?.menuBarHeight ?? 30, sorted[chunkStart...chunkEnd].map(\.frame.maxY).max() ?? 30) - df.minY
                        let chunkW = maxX - minX
                        if chunkW > 1, barH > 1 {
                            let localRect = CGRect(x: minX - df.minX, y: 0, width: chunkW, height: min(44, barH))
                            let cfg = SCStreamConfiguration()
                            cfg.sourceRect = localRect
                            cfg.width = max(1, Int((localRect.width * scale).rounded()))
                            cfg.height = max(1, Int((localRect.height * scale).rounded()))
                            cfg.showsCursor = false
                            cfg.scalesToFit = true
                            if let strip = try? await SCScreenshotManager.captureImage(
                                contentFilter: SCContentFilter(display: disp, excludingWindows: []), configuration: cfg
                            ) {
                                let pxPerPtX = CGFloat(strip.width) / localRect.width
                                let pxPerPtY = CGFloat(strip.height) / localRect.height
                                for item in sorted[chunkStart...chunkEnd] {
                                    let relX = max(0, item.frame.minX - minX)
                                    let relW = min(localRect.width - relX, item.frame.width)
                                    guard relW > 1 else { continue }
                                    let cropRect = CGRect(
                                        x: (relX * pxPerPtX).rounded(),
                                        y: 0,
                                        width: max(1, (relW * pxPerPtX).rounded()),
                                        height: max(1, (min(localRect.height, item.frame.height) * pxPerPtY).rounded())
                                    ).intersection(CGRect(x: 0, y: 0, width: strip.width, height: strip.height))
                                    if !cropRect.isEmpty, let cropped = strip.cropping(to: cropRect) {
                                        cache[item.id] = NSImage(cgImage: cropped, size: NSSize(width: relW, height: localRect.height))
                                    }
                                }
                            }
                        }
                        chunkStart = chunkEnd + 1
                    }
                }
            }
        }
        for item in items where cache[item.id] == nil {
            if let fallback = fallbackIcon(for: item, scale: scale) {
                cache[item.id] = fallback
            }
        }
        return cache
    }

    private static func matchingDisplay(in displays: [SCDisplay], context: ScreenContext?, items: [MenuBarItemSnapshot]) -> SCDisplay? {
        if let sf = context?.cgScreenFrame,
           let exact = displays.first(where: { abs($0.frame.minX - sf.minX) <= 4 && abs($0.frame.minY - sf.minY) <= 4 }) {
            return exact
        }
        if let sample = items.first,
           let containing = displays.first(where: { sample.frame.midX >= $0.frame.minX && sample.frame.midX <= $0.frame.maxX }) {
            return containing
        }
        return displays.first(where: { $0.frame.origin == .zero }) ?? displays.first
    }

    /// Clean symbol fallback for Apple system menu extras, or real app icon for third-party apps.
    static func fallbackIcon(for item: MenuBarItemSnapshot, scale: CGFloat = 2.0) -> NSImage? {
        if let sym = systemExtraSymbol(bundleIdentifier: item.bundleIdentifier, title: item.displayName),
           let img = NSImage(systemSymbolName: sym, accessibilityDescription: item.displayName)?
               .withSymbolConfiguration(.init(pointSize: 13, weight: .medium)) {
            img.isTemplate = true
            return img
        }
        return fallbackAppIcon(forPID: item.ownerPID, bundleIdentifier: item.bundleIdentifier, scale: scale)
    }

    private static func systemExtraSymbol(bundleIdentifier: String?, title: String) -> String? {
        let b = (bundleIdentifier ?? "").lowercased()
        let t = title.lowercased()
        if b.contains("wifi") || t.contains("wi-fi") || t.contains("wi\u{2011}fi") { return "wifi" }
        if b.contains("bluetooth") || t == "bluetooth" { return "wave.3.right" }
        if b.contains("sound") || t == "sound" { return "speaker.wave.2.fill" }
        if b.contains("clock") || t == "clock" { return "clock" }
        if b.contains("controlcenter") || t == "control center" { return "switch.2" }
        if b.contains("battery") || t == "battery" { return "battery.100" }
        if b.contains("spotlight") || t == "spotlight" { return "magnifyingglass" }
        if b.contains("focus") || t == "focus" { return "moon.fill" }
        if b.contains("screensharing") || t == "screen sharing" { return "rectangle.on.rectangle" }
        if b.contains("passwords") || t == "passwords" { return "key.fill" }
        if b.contains("timemachine") || t == "time machine" { return "clock.arrow.circlepath" }
        if b.contains("display") || t == "display" { return "sun.max" }
        if b.contains("nowplaying") || t == "now playing" { return "play.circle" }
        return nil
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
