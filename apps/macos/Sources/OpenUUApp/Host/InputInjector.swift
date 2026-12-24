import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

/// Injects remote mouse, scroll, keyboard, and Unicode IME text events into the target macOS window.
final class InputInjector: @unchecked Sendable {
    private var targetWindowID: CGWindowID = 0
    private var targetPID: pid_t = 0
    private var fallbackFrame: CGRect = .zero
    private var virtualDisplayID: CGDirectDisplayID = 0
    private var mobileOnlyVirtualDisplay: Bool = false
    private var mobileTargetWindowID: CGWindowID = 0
    private var scrollRemainderX: Double = 0
    private var scrollRemainderY: Double = 0
    private var lastScrollWindowID: CGWindowID = 0
    private var windowContentInsets: [CGWindowID: CGPoint] = [:]
    private let injectQueue = DispatchQueue(label: "ren.onekb.openuu.input", qos: .userInteractive)
    private let privateEventSource = CGEventSource(stateID: .privateState)
    private var activeInjectedModifiers: CGEventFlags = []
    private var activeModifiersUsedHIDTap: Bool = false
    private var activeModifiersPID: pid_t = 0
    private var savedHostCursorPosition: CGPoint?
    private var lastKnownHostCursorPosition: CGPoint?
    private var pendingCursorRestore: DispatchWorkItem?
    private var isRemoteMouseButtonDown: Bool = false
    private var lastMouseDownPostedAt: CFAbsoluteTime = 0
    private var lastMouseEventPoint: CGPoint?
    private var dragPasteboardBaselineCount: Int = 0
    private var dragOutEmittedForCurrentDrag: Bool = false
    private var suppressedCmdWKeyUpWindowID: CGWindowID = 0
    private var lastHoverTime: CFAbsoluteTime = 0
    private var lastCursorKind: String = ""
    private let clipboardCommitLock = NSLock()
    private let pendingClipboardGroup = DispatchGroup()
    private var pendingClipboardCount: Int = 0
    private var lastClipboardCommittedAt: CFAbsoluteTime = 0
    var silentMode: Bool = true
    var hoverCursorSync: Bool = true
    var onDebugLog: ((String) -> Void)?
    var onCursorKindChanged: ((String) -> Void)?
    var onWindowResized: ((UInt32) -> Void)?
    var onNormalWindowInteracted: ((UInt32) -> Void)?
    var onBeforeCloseWindow: ((CGWindowID) -> Void)?
    var onWindowLeftClickReleased: ((_ windowID: UInt32, _ relX: CGFloat, _ relY: CGFloat, _ winSize: CGSize) -> Void)?
    var onDragOutFilesDetected: (([URL]) -> Void)?
    var onUserInputActivity: (() -> Void)?
    var onWindowUserInput: ((UInt32) -> Void)?

    static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        if prompt {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    func setVirtualDisplayID(_ displayID: CGDirectDisplayID) {
        injectQueue.async { [weak self] in
            self?.virtualDisplayID = displayID
        }
    }

    func setMobileViewportTarget(onlyMobileWindow: Bool, targetWindowID: CGWindowID) {
        injectQueue.async { [weak self] in
            self?.mobileOnlyVirtualDisplay = onlyMobileWindow
            self?.mobileTargetWindowID = targetWindowID
        }
    }

    func setContentInset(for windowID: CGWindowID, inset: CGPoint) {
        injectQueue.async { [weak self] in
            self?.windowContentInsets[windowID] = inset
        }
    }

    func setTargetWindow(_ window: SCWindow?) {
        injectQueue.async { [weak self] in
            guard let self else { return }
            guard let window else {
                self.targetWindowID = 0
                self.targetPID = 0
                self.fallbackFrame = .zero
                return
            }
            self.targetWindowID = window.windowID
            self.targetPID = window.owningApplication?.processID ?? 0
            self.fallbackFrame = window.frame
        }
    }

    /// Dynamically resolve the owning PID, live screen-space frame, and window layer for ANY windowID.
    private func resolveWindowTarget(for windowID: CGWindowID) -> (pid: pid_t, frame: CGRect, layer: Int)? {
        let lookupID = windowID != 0 ? windowID : targetWindowID
        guard lookupID != 0,
              let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], lookupID) as? [[String: Any]],
              let info = infoList.first,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: boundsDict) else {
            if targetPID != 0 {
                return (targetPID, fallbackFrame, 0)
            }
            return nil
        }
        let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? targetPID
        if ownerPID == 0 { return nil }
        let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
        return (pid_t(ownerPID), rect, layer)
    }

    private func activeVirtualDisplayBounds() -> CGRect? {
        guard virtualDisplayID != 0 else { return nil }
        let bounds = CGDisplayBounds(virtualDisplayID)
        guard bounds.width > 0, bounds.height > 0, CGDisplayCopyDisplayMode(virtualDisplayID) != nil else {
            return nil
        }
        return bounds
    }

    private func isPointOnVirtualDisplay(_ point: CGPoint) -> Bool {
        guard let vBounds = activeVirtualDisplayBounds() else { return false }
        return vBounds.contains(point)
    }

    private func captureHostCursorBeforeWarp() {
        pendingCursorRestore?.cancel()
        pendingCursorRestore = nil

        if let cur = CGEvent(source: nil)?.location, !isPointOnVirtualDisplay(cur) {
            lastKnownHostCursorPosition = cur
            if savedHostCursorPosition == nil {
                savedHostCursorPosition = cur
            }
        } else if savedHostCursorPosition == nil {
            let main = CGDisplayBounds(CGMainDisplayID())
            savedHostCursorPosition = lastKnownHostCursorPosition ?? CGPoint(x: main.midX, y: main.midY)
        }
    }

    private func targetAppHasOpenFloatingPopover() -> Bool {
        guard targetPID != 0,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return list.contains { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == targetPID else { return false }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer > 0 && layer <= 1000 else { return false }
            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
                return false
            }
            guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: dict) else { return false }
            if layer >= 100 {
                // Native NSMenu context menus (including single-item Copy/Paste ~52x26pt)
                return rect.width >= 42 && rect.height >= 22 && (rect.width >= 50 || rect.height >= 36)
            }
            // Custom app popovers (e.g. WeChat emoji picker / sticker hover preview); exclude tiny idle
            // placeholder overlays (~50x24pt) kept permanently on-screen at layer 3 by WeChat!
            return rect.width >= 84 && rect.height >= 48
        }
    }

    private func scheduleHostCursorRestore(delayMs: Int = 25, forceEvenIfPopoverOpen: Bool = false) {
        guard silentMode || activeVirtualDisplayBounds() != nil else {
            savedHostCursorPosition = nil
            return
        }
        pendingCursorRestore?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingCursorRestore = nil
            guard !self.isRemoteMouseButtonDown, let target = self.savedHostCursorPosition else { return }
            // If a floating popover (e.g. WeChat emoji picker / sticker hover preview) is currently open,
            // do NOT warp the cursor away yet — warping off the virtual display sends `mouseExited` to the
            // popover and prevents or dismisses the sticker hover preview! Re-check until the popover closes.
            if !forceEvenIfPopoverOpen && self.targetAppHasOpenFloatingPopover() {
                self.scheduleHostCursorRestore(delayMs: 350, forceEvenIfPopoverOpen: false)
                return
            }
            self.savedHostCursorPosition = nil
            CGWarpMouseCursorPosition(target)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        pendingCursorRestore = item
        injectQueue.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: item)
    }

    final class ClipboardCommitToken: @unchecked Sendable {
        private let onComplete: () -> Void
        private let lock = NSLock()
        private var completed = false

        init(_ onComplete: @escaping () -> Void) {
            self.onComplete = onComplete
        }

        func complete() {
            lock.lock()
            let shouldRun = !completed
            completed = true
            lock.unlock()
            if shouldRun {
                onComplete()
            }
        }
    }

    /// Registers an incoming `clipboard_sync` write before its main-actor task runs so any immediately
    /// following paste shortcut (`⌘V`) on `injectQueue` waits deterministically for `NSPasteboard` commit.
    func beginPendingClipboardCommit() -> ClipboardCommitToken {
        clipboardCommitLock.lock()
        pendingClipboardCount += 1
        pendingClipboardGroup.enter()
        clipboardCommitLock.unlock()
        return ClipboardCommitToken { [weak self] in
            guard let self else { return }
            self.clipboardCommitLock.lock()
            self.pendingClipboardCount = max(0, self.pendingClipboardCount - 1)
            self.lastClipboardCommittedAt = CFAbsoluteTimeGetCurrent()
            self.pendingClipboardGroup.leave()
            self.clipboardCommitLock.unlock()
        }
    }

    func awaitPendingClipboardCommits(timeoutMs: Int = 250) {
        clipboardCommitLock.lock()
        let hasPending = pendingClipboardCount > 0
        clipboardCommitLock.unlock()

        if hasPending {
            _ = pendingClipboardGroup.wait(timeout: .now() + .milliseconds(timeoutMs))
        }

        clipboardCommitLock.lock()
        let committedAt = lastClipboardCommittedAt
        clipboardCommitLock.unlock()

        if committedAt > 0 {
            let elapsed = CFAbsoluteTimeGetCurrent() - committedAt
            // Give macOS `pboard` daemon ~8ms after `NSPasteboard` write so target app reads the new generation.
            if elapsed >= 0 && elapsed < 0.008 {
                let remainUS = useconds_t(((0.008 - elapsed) * 1_000_000).rounded())
                if remainUS > 0 {
                    usleep(remainUS)
                }
            }
        }
    }

    func handleControlEvent(_ msg: ControlEventMessage) {
        injectQueue.async { [weak self] in
            self?.processControlEvent(msg)
        }
    }

    /// Pastes one or more received dropped files into the target window via NSPasteboard + Cmd+V.
    func pasteDroppedFiles(windowID: CGWindowID, fileURLs: [URL]) {
        guard !fileURLs.isEmpty else { return }
        injectQueue.async { [weak self] in
            guard let self, AXIsProcessTrusted() else { return }
            guard let resolved = self.resolveWindowTarget(for: windowID) else { return }
            self.targetWindowID = windowID
            self.targetPID = resolved.pid
            self.fallbackFrame = resolved.frame

            let switched = self.bringTargetWindowToFront(
                windowID: windowID,
                rawFrame: resolved.frame,
                windowLayer: resolved.layer,
                clickPoint: nil
            )
            if switched {
                usleep(70_000)
            } else {
                usleep(20_000)
            }

            if let down = CGEvent(keyboardEventSource: self.privateEventSource, virtualKey: 9 /* V */, keyDown: true),
               let up = CGEvent(keyboardEventSource: self.privateEventSource, virtualKey: 9 /* V */, keyDown: false) {
                let useHID = !self.silentMode
                self.transitionInjectedModifiers(to: .maskCommand, useHIDTap: useHID, pid: resolved.pid)
                Self.applyModifierFlags(.maskCommand, to: down)
                Self.applyModifierFlags(.maskCommand, to: up)
                if !useHID {
                    down.postToPid(resolved.pid)
                    usleep(12_000)
                    up.postToPid(resolved.pid)
                } else {
                    down.post(tap: .cghidEventTap)
                    usleep(12_000)
                    up.post(tap: .cghidEventTap)
                }
                self.releaseAllInjectedModifiers()
            }
            let names = fileURLs.map(\.lastPathComponent).joined(separator: ", ")
            self.onDebugLog?(L10n.f("log.input_pasted_files", names))
        }
    }

    private func processControlEvent(_ msg: ControlEventMessage) {
        let isUserInput = msg.type == "mouse" || msg.type == "scroll" || msg.type == "key" || msg.type == "text_commit"
        let inputWinID = UInt32(msg.window_id ?? targetWindowID)
        if isUserInput {
            onUserInputActivity?()
        }
        defer {
            if isUserInput {
                onWindowUserInput?(inputWinID)
            }
        }
        let trusted = AXIsProcessTrusted()
        if !trusted {
            onDebugLog?(L10n.t("log.input_no_ax"))
            return
        }

        let effectiveWinID = CGWindowID(msg.window_id ?? targetWindowID)
        if effectiveWinID == MultiWindowCaptureManager.fullDesktopWindowID {
            processFullDesktopControlEvent(msg)
            return
        }
        guard let resolved = resolveWindowTarget(for: effectiveWinID) else {
            onDebugLog?(L10n.f("log.input_window_missing", effectiveWinID))
            return
        }
        self.targetWindowID = effectiveWinID
        self.targetPID = resolved.pid
        self.fallbackFrame = resolved.frame
        if msg.type == "mouse" && (msg.event_type == 1 || msg.event_type == 2 || msg.event_type == 3) ||
            msg.type == "scroll" || msg.type == "key" || msg.type == "text_commit" {
            let isInteractiveWindow = resolved.layer == 0 ||
                (resolved.layer <= 25 && resolved.frame.width >= 140 && resolved.frame.height >= 120)
            onNormalWindowInteracted?(isInteractiveWindow ? effectiveWinID : 0)
        }
        let inset = windowContentInsets[effectiveWinID] ?? .zero

        switch msg.type {
        case "mouse":
            let relX = CGFloat(msg.x ?? 0)
            let relY = CGFloat(msg.y ?? 0)
            let eventType = msg.event_type ?? 0
            let button = msg.button ?? 0
            let clickCount = Int64(msg.click_count ?? 1)
            let flags = cgFlags(from: msg.modifiers ?? 0)
            injectMouse(
                windowID: effectiveWinID,
                rawFrame: resolved.frame,
                inset: inset,
                windowLayer: resolved.layer,
                relX: relX,
                relY: relY,
                type: eventType,
                button: button,
                clickCount: clickCount,
                flags: flags
            )

        case "scroll":
            let relX = CGFloat(msg.x ?? 0)
            let relY = CGFloat(msg.y ?? 0)
            let prepared = prepareWindowAndClickPoint(
                windowID: effectiveWinID,
                rawFrame: resolved.frame,
                inset: inset,
                windowLayer: resolved.layer,
                relX: relX,
                relY: relY,
                allowRelocate: true
            )
            let point = prepared.point
            let rawDx = Double(msg.delta_x ?? 0)
            let rawDy = Double(msg.delta_y ?? 0)
            let isContinuous = msg.is_continuous ?? true
            let scrollPhase = msg.scroll_phase ?? 0
            let momentumPhase = msg.momentum_phase ?? 0
            let units: CGScrollEventUnit = isContinuous ? .pixel : .line

            let wheelX: Int32
            let wheelY: Int32
            if isContinuous {
                if effectiveWinID != lastScrollWindowID || scrollPhase == 1 {
                    scrollRemainderX = 0
                    scrollRemainderY = 0
                    lastScrollWindowID = effectiveWinID
                }
                scrollRemainderX += rawDx
                scrollRemainderY += rawDy
                let wx = scrollRemainderX.rounded(.towardZero)
                let wy = scrollRemainderY.rounded(.towardZero)
                scrollRemainderX -= wx
                scrollRemainderY -= wy
                if scrollPhase == 4 || momentumPhase == 3 {
                    scrollRemainderX = 0
                    scrollRemainderY = 0
                }
                wheelX = Int32(clamping: Int(wx))
                wheelY = Int32(clamping: Int(wy))
            } else {
                wheelX = Int32(rawDx.rounded())
                wheelY = Int32(rawDy.rounded())
            }

            if wheelX == 0 && wheelY == 0 && scrollPhase == 0 && momentumPhase == 0 {
                return
            }

            captureHostCursorBeforeWarp()
            CGWarpMouseCursorPosition(point)
            CGAssociateMouseAndMouseCursorPosition(1)
            if let ev = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2, wheel1: wheelY, wheel2: wheelX, wheel3: 0) {
                if isContinuous {
                    ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
                    if scrollPhase != 0 || momentumPhase != 0 {
                        ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(scrollPhase))
                        ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: Int64(momentumPhase))
                    }
                    ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: rawDy)
                    ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: rawDx)
                }
                ev.location = point
                ev.post(tap: .cghidEventTap)
            }
            scheduleHostCursorRestore(delayMs: 20)

        case "key":
            let rawModifiers = msg.modifiers ?? 0
            let flags = cgFlags(from: rawModifiers)
            let keyCode = Self.normalizedInjectedKeyCode(CGKeyCode(msg.key_code ?? 0), flags: flags)
            let isDown = msg.is_down ?? true
            let isRepeat = msg.is_repeat ?? false

            // 1. Explicit "Close Remote Window" button (HoverBar 「关对端窗」 / Dock / mobile tab close -> bit 256):
            //    Close ONLY `effectiveWinID` via its own AX Close button (never blindly sending ⌘W to WeChat's main window).
            if (rawModifiers & 256) != 0 && keyCode == 13 /* W */ {
                if isDown {
                    closeSpecificRemoteWindow(
                        windowID: effectiveWinID,
                        pid: resolved.pid,
                        rawFrame: resolved.frame,
                        windowLayer: resolved.layer
                    )
                }
                return
            }

            // 2. Keyboard `⌘W` (`keyCode == 13`, `.maskCommand` without Ctrl/Opt/Shift):
            //    Posting `⌘W` via `postToPid` while an app is inactive (`keyWindow == nil`) or while another window of
            //    the same app is focused causes AppKit/WeChat to route `performClose:` to `mainWindow` (closing WeChat's
            //    main window instead of the image viewer!). Ensure `effectiveWinID` is active & focused first; if a
            //    sibling window still holds focus, close `effectiveWinID` directly via AX Close / Esc instead of `⌘W`.
            let isPlainCmdW = keyCode == 13 /* W */ &&
                flags.contains(.maskCommand) &&
                !flags.contains(.maskShift) &&
                !flags.contains(.maskAlternate) &&
                !flags.contains(.maskControl)
            if isPlainCmdW {
                if !isDown {
                    if suppressedCmdWKeyUpWindowID == effectiveWinID {
                        suppressedCmdWKeyUpWindowID = 0
                        return
                    }
                } else {
                    let hasSibling = AXWindowLookup.hasOtherNormalOnScreenWindow(pid: resolved.pid, excluding: effectiveWinID)
                    let weChatDecision = AXWindowLookup.weChatCloseDecision(
                        windowID: effectiveWinID,
                        pid: resolved.pid,
                        rawFrame: resolved.frame,
                        windowLayer: resolved.layer,
                        hasSibling: hasSibling
                    )
                    if weChatDecision.shouldTryEscFirst {
                        suppressedCmdWKeyUpWindowID = effectiveWinID
                        closeSpecificRemoteWindow(
                            windowID: effectiveWinID,
                            pid: resolved.pid,
                            rawFrame: resolved.frame,
                            windowLayer: resolved.layer
                        )
                        return
                    }
                    let focusedOK = AXWindowLookup.activateAndFocusWindow(
                        windowID: effectiveWinID,
                        pid: resolved.pid,
                        rawFrame: resolved.frame,
                        windowLayer: resolved.layer
                    )
                    if hasSibling && !focusedOK {
                        suppressedCmdWKeyUpWindowID = effectiveWinID
                        closeSpecificRemoteWindow(
                            windowID: effectiveWinID,
                            pid: resolved.pid,
                            rawFrame: resolved.frame,
                            windowLayer: resolved.layer
                        )
                        return
                    }
                }
                postInjectedKeyEvent(
                    keyCode: keyCode,
                    isDown: isDown,
                    isRepeat: isRepeat,
                    flags: flags,
                    useHIDTap: true,
                    pid: resolved.pid
                )
                return
            }

            // Wait deterministically for any in-flight `clipboard_sync` main-thread commit before injecting `⌘V`.
            if isDown && keyCode == 9 /* V */ && flags.contains(.maskCommand) {
                awaitPendingClipboardCommits()
            }
            let isSystemGlobalShortcut =
                (flags.contains(.maskCommand) && (keyCode == 49 /* Space */ || keyCode == 48 /* Tab */)) ||
                (flags.contains(.maskControl) && (keyCode == 123 || keyCode == 124 || keyCode == 125 || keyCode == 126)) ||
                (flags.contains(.maskCommand) && flags.contains(.maskShift) && (keyCode == 20 || keyCode == 21 || keyCode == 23))
            let requiresHIDTap =
                isSystemGlobalShortcut ||
                (keyCode == 53 && (isRemoteMouseButtonDown || targetAppHasOpenFloatingPopover()))
            let useHIDTap = !silentMode || requiresHIDTap
            if !useHIDTap {
                if isDown && !isRepeat {
                    ensureWindowFocusedInsideApp(
                        windowID: effectiveWinID,
                        pid: resolved.pid,
                        rawFrame: resolved.frame,
                        windowLayer: resolved.layer
                    )
                }
            } else if !isRemoteMouseButtonDown && !isSystemGlobalShortcut {
                let changed = bringTargetWindowToFront(windowID: effectiveWinID, rawFrame: resolved.frame, windowLayer: resolved.layer, clickPoint: nil)
                if changed && isDown {
                    usleep(35_000)
                }
            }
            postInjectedKeyEvent(
                keyCode: keyCode,
                isDown: isDown,
                isRepeat: isRepeat,
                flags: flags,
                useHIDTap: useHIDTap,
                pid: targetPID
            )

        case "text_commit":
            guard let text = msg.text, !text.isEmpty else { return }
            onDebugLog?(L10n.f("log.input_injected_text", text))
            releaseAllInjectedModifiers()
            ensureWindowFocusedInsideApp(
                windowID: effectiveWinID,
                pid: resolved.pid,
                rawFrame: resolved.frame,
                windowLayer: resolved.layer
            )
            injectUnicodeText(text, windowLayer: resolved.layer)

        case "resize_window":
            guard let w = msg.width, let h = msg.height, w >= 80, h >= 80 else { return }
            resizeRemoteWindow(
                windowID: effectiveWinID,
                pid: resolved.pid,
                rawFrame: resolved.frame,
                windowLayer: resolved.layer,
                targetWidth: CGFloat(w),
                targetHeight: CGFloat(h)
            )

        default:
            break
        }
    }

    /// Direct full-screen desktop input injection (mouse, scroll, keyboard, Unicode IME) onto the Host main display.
    private func processFullDesktopControlEvent(_ msg: ControlEventMessage) {
        let mainBounds = CGDisplayBounds(CGMainDisplayID())
        let flags = cgFlags(from: msg.modifiers ?? 0)

        switch msg.type {
        case "mouse":
            let type = msg.event_type ?? 0
            guard type != 4 else { return }
            let point = CGPoint(
                x: mainBounds.origin.x + CGFloat(msg.x ?? 0),
                y: mainBounds.origin.y + CGFloat(msg.y ?? 0)
            )
            let button = msg.button ?? 0
            let clickCount = Int64(msg.click_count ?? 1)
            let cgButton: CGMouseButton = button == 1 ? .right : (button == 2 ? .center : .left)
            let cgType: CGEventType
            switch (type, cgButton) {
            case (0, _): cgType = .mouseMoved
            case (1, .right): cgType = .rightMouseDown
            case (2, .right): cgType = .rightMouseUp
            case (3, .right): cgType = .rightMouseDragged
            case (1, .center): cgType = .otherMouseDown
            case (2, .center): cgType = .otherMouseUp
            case (3, .center): cgType = .otherMouseDragged
            case (1, _): cgType = .leftMouseDown
            case (2, _): cgType = .leftMouseUp
            case (3, _): cgType = .leftMouseDragged
            default: cgType = .mouseMoved
            }
            var dx: Int64 = 0
            var dy: Int64 = 0
            if type == 1 {
                lastMouseEventPoint = point
            } else if type == 3 {
                if let prev = lastMouseEventPoint {
                    dx = Int64((point.x - prev.x).rounded())
                    dy = Int64((point.y - prev.y).rounded())
                }
                lastMouseEventPoint = point
            } else if type == 2 {
                lastMouseEventPoint = nil
                if cgButton == .left, let top = topmostWindowAtPoint(point), top.windowID != 0 {
                    if top.layer == 0 || top.layer <= 25 {
                        onNormalWindowInteracted?(top.windowID)
                        if let winBounds = AXWindowLookup.cgBounds(of: top.windowID), winBounds.width >= 140, winBounds.height >= 120 {
                            onWindowLeftClickReleased?(
                                top.windowID,
                                point.x - winBounds.minX,
                                point.y - winBounds.minY,
                                winBounds.size
                            )
                        }
                    }
                }
            }
            if type == 1 && !flags.isEmpty {
                transitionInjectedModifiers(to: flags, useHIDTap: true, pid: 0)
            }
            if let ev = CGEvent(mouseEventSource: privateEventSource, mouseType: cgType, mouseCursorPosition: point, mouseButton: cgButton) {
                ev.setIntegerValueField(.mouseEventClickState, value: clickCount)
                if type == 3 {
                    ev.setIntegerValueField(.mouseEventDeltaX, value: dx)
                    ev.setIntegerValueField(.mouseEventDeltaY, value: dy)
                }
                Self.applyModifierFlags(flags, to: ev)
                ev.post(tap: .cghidEventTap)
            }
            if type == 2 && (!flags.isEmpty || !activeInjectedModifiers.isEmpty) {
                releaseAllInjectedModifiers()
            }
            if type == 0 || type == 1 || type == 2 {
                inspectAndEmitCursorShape()
            }

        case "scroll":
            let point = CGPoint(
                x: mainBounds.origin.x + CGFloat(msg.x ?? 0),
                y: mainBounds.origin.y + CGFloat(msg.y ?? 0)
            )
            let dx = Int32(msg.delta_x ?? 0)
            let dy = Int32(msg.delta_y ?? 0)
            let units: CGScrollEventUnit = (msg.is_continuous ?? true) ? .pixel : .line
            if let ev = CGEvent(scrollWheelEvent2Source: nil, units: units, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) {
                ev.location = point
                ev.post(tap: .cghidEventTap)
            }

        case "key":
            let keyCode = Self.normalizedInjectedKeyCode(CGKeyCode(msg.key_code ?? 0), flags: flags)
            let isDown = msg.is_down ?? true
            let isRepeat = msg.is_repeat ?? false
            if isDown && keyCode == 9 && flags.contains(.maskCommand) {
                awaitPendingClipboardCommits()
            }
            postInjectedKeyEvent(
                keyCode: keyCode,
                isDown: isDown,
                isRepeat: isRepeat,
                flags: flags,
                useHIDTap: true,
                pid: 0
            )

        case "text_commit":
            guard let text = msg.text, !text.isEmpty else { return }
            releaseAllInjectedModifiers()
            let utf16 = Array(text.utf16)
            var idx = 0
            while idx < utf16.count {
                let end = min(idx + 16, utf16.count)
                var slice = Array(utf16[idx..<end])
                if let down = CGEvent(keyboardEventSource: privateEventSource, virtualKey: 0, keyDown: true),
                   let up = CGEvent(keyboardEventSource: privateEventSource, virtualKey: 0, keyDown: false) {
                    Self.applyModifierFlags([], to: down)
                    Self.applyModifierFlags([], to: up)
                    down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                    up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
                idx = end
            }

        default:
            break
        }
    }

    private func resizeRemoteWindow(
        windowID: CGWindowID,
        pid: pid_t,
        rawFrame: CGRect,
        windowLayer: Int,
        targetWidth: CGFloat,
        targetHeight: CGFloat
    ) {
        guard windowLayer <= 25,
              let matched = AXWindowLookup.find(pid: pid, windowID: windowID, frame: rawFrame) else {
            return
        }
        var isSettable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(matched, kAXSizeAttribute as CFString, &isSettable) == .success,
           !isSettable.boolValue {
            return
        }

        let displayBounds = containingDisplayBounds(for: rawFrame)
        let maxW = max(200, displayBounds.width - 12)
        let maxH = max(160, displayBounds.height - 28)
        var desiredSize = CGSize(
            width: max(160, min(targetWidth, maxW)),
            height: max(120, min(targetHeight, maxH))
        )
        if abs(desiredSize.width - rawFrame.width) < 4 && abs(desiredSize.height - rawFrame.height) < 4 {
            return
        }

        // If growing would push the right/bottom edge outside the containing display (e.g. off Virtual Display
        // onto the main display), pull the window origin inside the display first.
        var desiredOrigin = rawFrame.origin
        var needsMove = false
        if desiredOrigin.x + desiredSize.width > displayBounds.maxX - 4 {
            desiredOrigin.x = max(displayBounds.minX + 4, displayBounds.maxX - desiredSize.width - 4)
            needsMove = true
        }
        if desiredOrigin.y + desiredSize.height > displayBounds.maxY - 4 {
            desiredOrigin.y = max(displayBounds.minY + 24, displayBounds.maxY - desiredSize.height - 4)
            needsMove = true
        }
        if needsMove, let posVal = AXValueCreate(.cgPoint, &desiredOrigin) {
            AXUIElementSetAttributeValue(matched, kAXPositionAttribute as CFString, posVal)
        }

        if let sizeVal = AXValueCreate(.cgSize, &desiredSize) {
            AXUIElementSetAttributeValue(matched, kAXSizeAttribute as CFString, sizeVal)
            onWindowResized?(windowID)
            injectQueue.asyncAfter(deadline: .now() + .milliseconds(45)) { [weak self] in
                self?.onWindowResized?(windowID)
            }
        }
    }

    private func containingDisplayBounds(for frame: CGRect) -> CGRect {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if let vBounds = activeVirtualDisplayBounds(), vBounds.contains(center) {
            return vBounds
        }
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        if displayCount > 0 {
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
            CGGetActiveDisplayList(displayCount, &displays, &displayCount)
            for id in displays.prefix(Int(displayCount)) {
                let b = CGDisplayBounds(id)
                if b.contains(center) {
                    return b
                }
            }
        }
        return CGDisplayBounds(CGMainDisplayID())
    }

    /// Ensures the target window lies inside the active Virtual Display (in Scheme C) or inside a reachable physical
    /// display (in Scheme A), then computes the global click point.
    private func prepareWindowAndClickPoint(
        windowID: CGWindowID,
        rawFrame: CGRect,
        inset: CGPoint,
        windowLayer: Int,
        relX: CGFloat,
        relY: CGFloat,
        allowRelocate: Bool
    ) -> (rawFrame: CGRect, contentFrame: CGRect, point: CGPoint) {
        var currentRaw = rawFrame

        let isRelocatableWindow = windowLayer == 0 || (windowLayer <= 25 && currentRaw.width >= 140 && currentRaw.height >= 120)
        let activeVDForThisWindow: CGRect? = {
            guard let vBounds = activeVirtualDisplayBounds() else { return nil }
            if !mobileOnlyVirtualDisplay {
                return vBounds
            }
            if windowID != 0 && windowID == mobileTargetWindowID {
                return vBounds
            }
            if vBounds.insetBy(dx: -8, dy: -8).contains(CGPoint(x: currentRaw.midX, y: currentRaw.midY)) {
                return vBounds
            }
            return nil
        }()
        if allowRelocate, let vBounds = activeVDForThisWindow {
            // Scheme C: normal windows MUST stay completely inside the virtual display so no part of the window
            // overflows onto the adjacent main display (where WindowServer clips it and clicks hit main-screen apps).
            if isRelocatableWindow && !vBounds.insetBy(dx: -2, dy: -2).contains(currentRaw) {
                currentRaw = relocateWindowIntoVirtualDisplay(windowID: windowID, currentRaw: currentRaw, vBounds: vBounds)
            }
        }

        var contentFrame = CGRect(
            x: currentRaw.origin.x + inset.x,
            y: currentRaw.origin.y + inset.y,
            width: currentRaw.width - inset.x,
            height: currentRaw.height - inset.y
        )
        var clickPoint = CGPoint(x: contentFrame.origin.x + relX, y: contentFrame.origin.y + relY)

        if let vBounds = activeVDForThisWindow {
            // Strictly clamp clickPoint inside the virtual display (and ≥2pt above bottom row so bottom Dock never moves).
            let safe = vBounds.insetBy(dx: 2, dy: 2)
            clickPoint.x = min(max(clickPoint.x, safe.minX), safe.maxX)
            clickPoint.y = min(max(clickPoint.y, safe.minY), safe.maxY)
        } else if allowRelocate && isRelocatableWindow && !isPointOnAnyDisplay(clickPoint) {
            let nudged = nudgeWindowIntoDisplayBounds(windowID: windowID, for: clickPoint, rawFrame: currentRaw)
            currentRaw = nudged.rawFrame
            contentFrame = CGRect(
                x: currentRaw.origin.x + inset.x,
                y: currentRaw.origin.y + inset.y,
                width: currentRaw.width - inset.x,
                height: currentRaw.height - inset.y
            )
            clickPoint = CGPoint(x: contentFrame.origin.x + relX, y: contentFrame.origin.y + relY)
        }

        return (currentRaw, contentFrame, clickPoint)
    }

    /// Clamps (and if necessary shrinks) a normal window so it lies completely inside the virtual display.
    private func relocateWindowIntoVirtualDisplay(windowID: CGWindowID, currentRaw: CGRect, vBounds: CGRect) -> CGRect {
        let topMargin: CGFloat = 40
        let sideMargin: CGFloat = 16
        let area = CGRect(
            x: vBounds.minX + sideMargin,
            y: vBounds.minY + topMargin,
            width: vBounds.width - sideMargin * 2,
            height: vBounds.height - topMargin - sideMargin
        )
        guard let axWin = AXWindowLookup.find(pid: targetPID, windowID: windowID, frame: currentRaw) else {
            return currentRaw
        }
        var size = currentRaw.size
        if size.width > area.width || size.height > area.height {
            size = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
            AXWindowLookup.setSize(axWin, size)
            if let actual = AXWindowLookup.frame(of: axWin)?.size {
                size = actual
            }
        }
        var origin = currentRaw.origin
        if !vBounds.contains(CGPoint(x: currentRaw.midX, y: currentRaw.midY)) {
            origin = CGPoint(x: area.minX + 44, y: area.minY + 20)
        }
        origin.x = min(max(origin.x, area.minX), area.maxX - size.width)
        origin.y = min(max(origin.y, area.minY), area.maxY - size.height)
        AXWindowLookup.setPosition(axWin, origin)
        usleep(35_000)
        return AXWindowLookup.cgBounds(of: windowID) ?? AXWindowLookup.frame(of: axWin) ?? CGRect(origin: origin, size: size)
    }

    /// Returns the topmost on-screen normal/popover window at `point` (front-to-back WindowServer Z-order).
    private func topmostWindowAtPoint(_ point: CGPoint) -> (windowID: CGWindowID, pid: pid_t, layer: Int)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer >= 0 && layer <= 105 else { continue }
            if layer >= 20, let owner = info[kCGWindowOwnerName as String] as? String {
                // macOS Notification Center / Control Center / Window Server / Dock maintain full-screen
                // transparent click-through overlay layers (e.g. layer 20/23) that do not actually
                // occlude clicks; treating them as occluders wastes ~130ms on every single click.
                if owner == "Notification Center" || owner == "Window Server" || owner == "Control Center" {
                    continue
                }
                if owner == "Dock",
                   let dict = info[kCGWindowBounds as String] as? NSDictionary,
                   let b = CGRect(dictionaryRepresentation: dict),
                   b.width >= 500 && b.height >= 400 {
                    continue
                }
            }
            if let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.01 {
                continue
            }
            guard let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.contains(point) else {
                continue
            }
            let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
            let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            if wid != 0 && pid != 0 {
                return (wid, pid_t(pid), layer)
            }
        }
        return nil
    }

    /// Brings the target app and specific captured window (`windowID`) to the front using Accessibility API.
    /// Returns `true` if WindowServer focus / Z-order was changed (so caller can wait briefly before clicking).
    @discardableResult
    private func bringTargetWindowToFront(windowID: CGWindowID, rawFrame: CGRect, windowLayer: Int, clickPoint: CGPoint?) -> Bool {
        let pid = targetPID
        let wasActive = NSRunningApplication(processIdentifier: pid)?.isActive ?? false
        let topAtPoint = clickPoint.flatMap { topmostWindowAtPoint($0) }

        // If the click point lands on an already-open floating popover/menu (layer > 0) of the target app,
        // NEVER raise a layer-0 main window (doing so would dismiss the popover right before the click lands!).
        if let top = topAtPoint, top.pid == pid, top.layer > 0 {
            if !wasActive {
                AXWindowLookup.activateProcess(pid, windowID: top.windowID)
                return true
            }
            return false
        }

        // If the target app is already active AND the exact target window is already the topmost window at `clickPoint`,
        // do not re-raise (avoids dismissing open popovers/menus when clicking back inside the window).
        if wasActive, let top = topAtPoint, top.windowID == windowID {
            return false
        }

        // For keyboard / text injection (`clickPoint == nil`), never re-raise a layer-0 main window over an open
        // floating popover (e.g. WeChat inline sticker suggestion or Emoji Picker search field), and avoid redundant
        // `kAXRaiseAction` calls on every keystroke when `windowID` already holds focus inside the active app.
        if clickPoint == nil {
            if windowLayer == 0 && (targetAppHasOpenFloatingPopover() || isFloatingPopoverFocusedInsideApp(pid: pid)) {
                if !wasActive {
                    AXWindowLookup.activateProcess(pid)
                    return true
                }
                return false
            }
            if wasActive && AXWindowLookup.focusedWindowID(pid: pid) == windowID {
                return false
            }
        }

        if !wasActive {
            AXWindowLookup.activateProcess(pid, windowID: windowID)
        }

        // Raise the exact AXWindow matching `windowID` (never blindly raising `windows[0]` when another windowID was clicked).
        var raisedWindow = false
        if windowLayer <= 25,
           let matched = AXWindowLookup.find(pid: pid, windowID: windowID, frame: rawFrame),
           (windowLayer == 0 || AXWindowLookup.isStandardOrDialogWindow(matched)) {
            AXUIElementSetAttributeValue(matched, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementSetAttributeValue(matched, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(matched, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(matched, kAXRaiseAction as CFString)
            raisedWindow = true
        }

        return !wasActive || raisedWindow
    }

    private func isFloatingPopoverFocusedInsideApp(pid: pid_t) -> Bool {
        guard let focusedID = AXWindowLookup.focusedWindowID(pid: pid),
              focusedID != 0,
              let resolved = resolveWindowTarget(for: focusedID) else {
            return false
        }
        return resolved.pid == pid && resolved.layer > 0
    }

    /// Ensures `windowID` is the focused AX window inside `pid` (without stealing global foreground focus in `silentMode`)
    /// so `postToPid` keyboard events (`Esc`, `←/→`, `⌘C`, IME text) hit the right child/chat window rather than `windows[0]`.
    private func ensureWindowFocusedInsideApp(windowID: CGWindowID, pid: pid_t, rawFrame: CGRect, windowLayer: Int) {
        guard windowID != 0, windowLayer <= 25 else { return }
        if AXWindowLookup.focusedWindowID(pid: pid) == windowID {
            return
        }
        // When an interactive floating popover of the same app (e.g. WeChat Emoji Picker search box) currently holds
        // AX keyboard focus, keep focus on that popover instead of raising the layer-0 parent window (which would dismiss it).
        if windowLayer == 0 && isFloatingPopoverFocusedInsideApp(pid: pid) {
            return
        }
        if let matched = AXWindowLookup.find(pid: pid, windowID: windowID, frame: rawFrame),
           (windowLayer == 0 || AXWindowLookup.isStandardOrDialogWindow(matched)) {
            AXWindowLookup.raise(matched)
            usleep(25_000)
        }
    }

    /// Deterministically closes ONLY `windowID` via the unified `AXWindowLookup.closeWindowSafely` pipeline
    /// (with WeChat Esc-first protection and no-fallthrough guard for preview/frameless windows).
    private func closeSpecificRemoteWindow(windowID: CGWindowID, pid: pid_t, rawFrame: CGRect, windowLayer: Int) {
        onBeforeCloseWindow?(windowID)
        AXWindowLookup.closeWindowSafely(
            windowID: windowID,
            pid: pid,
            rawFrame: rawFrame,
            windowLayer: windowLayer,
            sendCmdW: { [weak self] in
                guard let self else { return }
                if let down = CGEvent(keyboardEventSource: self.privateEventSource, virtualKey: 13 /* W */, keyDown: true),
                   let up = CGEvent(keyboardEventSource: self.privateEventSource, virtualKey: 13 /* W */, keyDown: false) {
                    self.transitionInjectedModifiers(to: .maskCommand, useHIDTap: true, pid: 0)
                    Self.applyModifierFlags(.maskCommand, to: down)
                    Self.applyModifierFlags(.maskCommand, to: up)
                    down.post(tap: .cghidEventTap)
                    usleep(12_000)
                    up.post(tap: .cghidEventTap)
                    self.releaseAllInjectedModifiers()
                }
            },
            onLog: { [weak self] msg in
                self?.onDebugLog?(msg)
            }
        )
    }

    private func isPointOnAnyDisplay(_ point: CGPoint) -> Bool {
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        guard displayCount > 0 else { return true }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetActiveDisplayList(displayCount, &displays, &displayCount)
        return displays.prefix(Int(displayCount)).contains { id in
            CGDisplayBounds(id).contains(point)
        }
    }

    /// Shifts a partially off-screen window minimally into its display so the requested click point becomes reachable.
    private func nudgeWindowIntoDisplayBounds(windowID: CGWindowID, for point: CGPoint, rawFrame: CGRect) -> (rawFrame: CGRect, point: CGPoint) {
        let mainBounds = CGDisplayBounds(CGMainDisplayID()).insetBy(dx: 8, dy: 28)
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        if point.x < mainBounds.minX { dx = mainBounds.minX - point.x }
        else if point.x > mainBounds.maxX { dx = mainBounds.maxX - point.x }
        if point.y < mainBounds.minY { dy = mainBounds.minY - point.y }
        else if point.y > mainBounds.maxY { dy = mainBounds.maxY - point.y }

        let newOrigin = CGPoint(x: rawFrame.origin.x + dx, y: rawFrame.origin.y + dy)
        if let matched = AXWindowLookup.find(pid: targetPID, windowID: windowID, frame: rawFrame) {
            AXWindowLookup.setPosition(matched, newOrigin)
            usleep(25_000)
        }
        let updated = AXWindowLookup.cgBounds(of: windowID) ?? CGRect(origin: newOrigin, size: rawFrame.size)
        return (updated, CGPoint(x: point.x + dx, y: point.y + dy))
    }

    private func injectMouse(
        windowID: CGWindowID,
        rawFrame: CGRect,
        inset: CGPoint,
        windowLayer: Int,
        relX: CGFloat,
        relY: CGFloat,
        type: Int32,
        button: UInt32,
        clickCount: Int64,
        flags: CGEventFlags
    ) {
        // Remote cursor exited the Client proxy window (type == 4).
        if type == 4 {
            if !targetAppHasOpenFloatingPopover() {
                scheduleHostCursorRestore(delayMs: 15, forceEvenIfPopoverOpen: true)
            }
            return
        }

        // Handle hover moves (type == 0) for live cursor-shape sync AND floating popover hover tracking
        // (e.g., hovering a sticker inside WeChat's emoji picker to pop up the animated sticker preview).
        if type == 0 {
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastHoverTime < 0.03 { return } // throttle to ~33Hz
            lastHoverTime = now

            let hasOpenPopover = (windowLayer > 0) || targetAppHasOpenFloatingPopover()
            // When no floating popover is open, respect silentMode / Virtual Display cursor isolation so normal
            // mouse movements over the main window never pull the host user's physical cursor away.
            // As soon as a floating popover (like WeChat's emoji panel) IS open, we MUST warp & post `.mouseMoved`
            // so AppKit's `NSTrackingArea` delivers `mouseEntered`/`mouseMoved` to each sticker cell!
            guard hasOpenPopover || (hoverCursorSync && !silentMode && activeVirtualDisplayBounds() == nil) else {
                return
            }

            let isTargetActive = NSRunningApplication(processIdentifier: targetPID)?.isActive ?? false
            if !isTargetActive && hasOpenPopover {
                let appAX = AXUIElementCreateApplication(targetPID)
                AXUIElementSetAttributeValue(appAX, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
                NSRunningApplication(processIdentifier: targetPID)?.activate()
            } else if !isTargetActive {
                return
            }

            let prepared = prepareWindowAndClickPoint(
                windowID: windowID,
                rawFrame: rawFrame,
                inset: inset,
                windowLayer: windowLayer,
                relX: relX,
                relY: relY,
                allowRelocate: false
            )
            if hasOpenPopover {
                captureHostCursorBeforeWarp()
            }
            CGWarpMouseCursorPosition(prepared.point)
            CGAssociateMouseAndMouseCursorPosition(1)
            if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: prepared.point, mouseButton: .left) {
                move.post(tap: .cghidEventTap)
            }
            inspectAndEmitCursorShape()
            if hasOpenPopover {
                scheduleHostCursorRestore(delayMs: 350, forceEvenIfPopoverOpen: false)
            }
            return
        }

        let cgButton: CGMouseButton = button == 1 ? .right : (button == 2 ? .center : .left)
        let cgType: CGEventType
        switch (type, cgButton) {
        case (0, _): cgType = .mouseMoved
        case (1, .right): cgType = .rightMouseDown
        case (2, .right): cgType = .rightMouseUp
        case (3, .right): cgType = .rightMouseDragged
        case (1, .center): cgType = .otherMouseDown
        case (2, .center): cgType = .otherMouseUp
        case (3, .center): cgType = .otherMouseDragged
        case (1, _): cgType = .leftMouseDown
        case (2, _): cgType = .leftMouseUp
        case (3, _): cgType = .leftMouseDragged
        default: cgType = .mouseMoved
        }

        let prepared = prepareWindowAndClickPoint(
            windowID: windowID,
            rawFrame: rawFrame,
            inset: inset,
            windowLayer: windowLayer,
            relX: relX,
            relY: relY,
            allowRelocate: type == 1
        )
        let clickPoint = prepared.point

        var dragDeltaX: Int64 = 0
        var dragDeltaY: Int64 = 0

        if type == 1 {
            // Auto-heal if a previous drag's mouseUp was swallowed so WindowServer/WeChat never stays stuck.
            if isRemoteMouseButtonDown {
                OpenUULogger.shared.warn("INPUT", "auto_heal stuck mouseDown before new click win=\(windowID)")
                if let strayUp = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: lastMouseEventPoint ?? clickPoint, mouseButton: .left) {
                    strayUp.post(tap: .cghidEventTap)
                }
                usleep(10_000)
            }
            isRemoteMouseButtonDown = true
            lastMouseEventPoint = clickPoint
            dragPasteboardBaselineCount = NSPasteboard(name: .drag).changeCount
            dragOutEmittedForCurrentDrag = false
            captureHostCursorBeforeWarp()

            let changedZOrder = bringTargetWindowToFront(
                windowID: windowID,
                rawFrame: prepared.rawFrame,
                windowLayer: windowLayer,
                clickPoint: clickPoint
            )
            onDebugLog?(L10n.f("log.input_injected_click", clickPoint.x, clickPoint.y, windowID))
            if changedZOrder {
                // Give WindowServer 55ms to commit frontmost activation / window raise before hit-testing the click.
                usleep(55_000)
            }
            if let topAfter = topmostWindowAtPoint(clickPoint), topAfter.pid != targetPID {
                AXWindowLookup.activateProcess(targetPID, windowID: windowID)
                if windowLayer <= 25,
                   let matched = AXWindowLookup.find(pid: targetPID, windowID: windowID, frame: prepared.rawFrame) {
                    AXWindowLookup.raise(matched)
                }
                usleep(35_000)
                if let stillTop = topmostWindowAtPoint(clickPoint), stillTop.pid != targetPID {
                    OpenUULogger.shared.warn(
                        "INPUT",
                        "click (\(Int(clickPoint.x)),\(Int(clickPoint.y))) win=\(windowID) pid=\(targetPID) occluded by win=\(stillTop.windowID) pid=\(stillTop.pid) layer=\(stillTop.layer)"
                    )
                }
            }
            // Teleport cursor across display boundaries (required on macOS for secondary/virtual displays!)
            CGWarpMouseCursorPosition(clickPoint)
            CGAssociateMouseAndMouseCursorPosition(1)
            if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: clickPoint, mouseButton: cgButton) {
                move.post(tap: .cghidEventTap)
            }
            usleep(activeVirtualDisplayBounds() != nil ? 15_000 : 8_000)
        } else if type == 3 {
            pendingCursorRestore?.cancel()
            pendingCursorRestore = nil
            if let prev = lastMouseEventPoint {
                dragDeltaX = Int64((clickPoint.x - prev.x).rounded())
                dragDeltaY = Int64((clickPoint.y - prev.y).rounded())
            }
            lastMouseEventPoint = clickPoint
            // Do NOT call CGWarpMouseCursorPosition on every drag tick (it suppresses drag deltas and breaks
            // AppKit/WeChat drag initiation on Virtual Displays!). Only warp if the cursor drifted off-display.
            if isPointOnVirtualDisplay(clickPoint),
               let cur = CGEvent(source: nil)?.location,
               !isPointOnVirtualDisplay(cur) {
                CGWarpMouseCursorPosition(clickPoint)
                CGAssociateMouseAndMouseCursorPosition(1)
            }
        } else if type == 2 {
            isRemoteMouseButtonDown = false
            lastMouseEventPoint = nil
            pendingCursorRestore?.cancel()
            pendingCursorRestore = nil
            // When `mouseDown` slept 55ms+ to activate/raise the window, `mouseUp` is often already queued on
            // `injectQueue` <0.1ms behind it; enforce at least one 16ms runloop turn between down and up so
            // draggable items (such as WeChat image bubbles and web link cards) reliably complete click hit-testing.
            let elapsedSinceDown = CFAbsoluteTimeGetCurrent() - lastMouseDownPostedAt
            if elapsedSinceDown >= 0 && elapsedSinceDown < 0.016 {
                let remainUS = useconds_t(((0.016 - elapsedSinceDown) * 1_000_000).rounded())
                if remainUS > 0 {
                    usleep(remainUS)
                }
            }
            // Only re-warp before mouseUp if the host physical mouse actually drifted away from clickPoint.
            if let cur = CGEvent(source: nil)?.location,
               hypot(cur.x - clickPoint.x, cur.y - clickPoint.y) > 2.0 {
                CGWarpMouseCursorPosition(clickPoint)
                CGAssociateMouseAndMouseCursorPosition(1)
            }
        }

        if type == 1 && !flags.isEmpty {
            transitionInjectedModifiers(to: flags, useHIDTap: true, pid: 0)
        }
        if let ev = CGEvent(mouseEventSource: privateEventSource, mouseType: cgType, mouseCursorPosition: clickPoint, mouseButton: cgButton) {
            ev.setIntegerValueField(.mouseEventClickState, value: clickCount)
            if type == 3 {
                ev.setIntegerValueField(.mouseEventDeltaX, value: dragDeltaX)
                ev.setIntegerValueField(.mouseEventDeltaY, value: dragDeltaY)
            }
            Self.applyModifierFlags(flags, to: ev)
            ev.post(tap: .cghidEventTap)
            if type == 1 {
                lastMouseDownPostedAt = CFAbsoluteTimeGetCurrent()
            }
        }
        if type == 2 && (!flags.isEmpty || !activeInjectedModifiers.isEmpty) {
            releaseAllInjectedModifiers()
        }

        // Detect when the remote app (e.g. WeChat) begins dragging file(s) or an image onto macOS's `.drag`
        // pasteboard so we can proactively stream them to the Client for native drag-out to Client Desktop/Finder!
        if type == 3, !dragOutEmittedForCurrentDrag {
            checkDragPasteboardForDragOut()
            // WeChat often populates `.drag` 15-150ms AFTER receiving `leftMouseDragged`; re-check shortly after
            // so fast drags to the window edge never miss the pasteboard write!
            injectQueue.asyncAfter(deadline: .now() + .milliseconds(35)) { [weak self] in
                self?.checkDragPasteboardForDragOut()
            }
            injectQueue.asyncAfter(deadline: .now() + .milliseconds(90)) { [weak self] in
                self?.checkDragPasteboardForDragOut()
            }
            injectQueue.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self] in
                self?.checkDragPasteboardForDragOut()
            }
        } else if type == 2 {
            dragOutEmittedForCurrentDrag = false
        }

        if type == 1 || type == 2 {
            inspectAndEmitCursorShape()
        }

        if type == 2 {
            if cgButton == .left {
                onWindowLeftClickReleased?(windowID, relX, relY, prepared.contentFrame.size)
            }
            // Wait 180ms AFTER mouseUp so the target app finishes click/double-click dispatch and spawning any
            // child window or popover before checking `targetAppHasOpenFloatingPopover()` and restoring the cursor.
            scheduleHostCursorRestore(delayMs: 180)
        }
    }

    private func inspectAndEmitCursorShape() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let kind = Self.classifySystemCursor()
            if kind != self.lastCursorKind {
                self.lastCursorKind = kind
                self.onCursorKindChanged?(kind)
            }
        }
    }

    @MainActor
    private static func classifySystemCursor() -> String {
        guard let current = NSCursor.currentSystem,
              let curData = current.image.tiffRepresentation else {
            return "arrow"
        }
        let candidates: [(String, NSCursor)] = [
            ("ibeam", .iBeam),
            ("pointing_hand", .pointingHand),
            ("resize_lr", .resizeLeftRight),
            ("resize_ud", .resizeUpDown),
            ("resize_left", .resizeLeft),
            ("resize_right", .resizeRight),
            ("resize_up", .resizeUp),
            ("resize_down", .resizeDown),
            ("open_hand", .openHand),
            ("closed_hand", .closedHand),
            ("crosshair", .crosshair),
            ("arrow", .arrow),
        ]
        for (name, cursor) in candidates {
            if cursor.image.tiffRepresentation == curData {
                return name
            }
        }
        // Heuristic fallback for custom app I-beam/hand cursors based on hotspot geometry
        let hs = current.hotSpot
        let sz = current.image.size
        if sz.width > 0 && sz.height > 0 {
            if abs(hs.x - sz.width / 2) < 3 && abs(hs.y - sz.height / 2) < 3 && sz.height >= sz.width {
                return "ibeam"
            }
        }
        return "arrow"
    }

    private static let modifierKeySequence: [(flag: CGEventFlags, keyCode: CGKeyCode)] = [
        (.maskCommand, 55),
        (.maskControl, 59),
        (.maskAlternate, 58),
        (.maskShift, 56)
    ]

    /// Replaces any flags inherited from `privateEventSource`. Pass `keyCode` only for real key presses, so that
    /// arrow / navigation / function keys keep their intrinsic flags (see `InjectedKeyFlags`).
    private static func applyModifierFlags(_ modifiers: CGEventFlags, to event: CGEvent, keyCode: CGKeyCode? = nil) {
        event.flags = InjectedKeyFlags.resolve(current: event.flags, modifiers: modifiers, keyCode: keyCode)
    }

    private static func modifierFlag(for keyCode: CGKeyCode) -> CGEventFlags {
        switch keyCode {
        case 54, 55: return .maskCommand
        case 56, 60: return .maskShift
        case 58, 61: return .maskAlternate
        case 59, 62: return .maskControl
        default: return []
        }
    }

    private func emitModifierTransitions(
        from current: CGEventFlags,
        to desired: CGEventFlags,
        useHIDTap: Bool,
        pid: pid_t
    ) {
        var running = current
        // Press newly added modifiers first
        for item in Self.modifierKeySequence where !running.contains(item.flag) && desired.contains(item.flag) {
            running.insert(item.flag)
            if let ev = CGEvent(keyboardEventSource: privateEventSource, virtualKey: item.keyCode, keyDown: true) {
                ev.type = .flagsChanged
                Self.applyModifierFlags(running, to: ev)
                if useHIDTap {
                    ev.post(tap: .cghidEventTap)
                } else if pid != 0 {
                    ev.postToPid(pid)
                }
            }
        }
        // Release removed modifiers in reverse order
        for item in Self.modifierKeySequence.reversed() where running.contains(item.flag) && !desired.contains(item.flag) {
            running.remove(item.flag)
            if let ev = CGEvent(keyboardEventSource: privateEventSource, virtualKey: item.keyCode, keyDown: false) {
                ev.type = .flagsChanged
                Self.applyModifierFlags(running, to: ev)
                if useHIDTap {
                    ev.post(tap: .cghidEventTap)
                } else if pid != 0 {
                    ev.postToPid(pid)
                }
            }
        }
    }

    private func transitionInjectedModifiers(to rawDesired: CGEventFlags, useHIDTap: Bool, pid: pid_t) {
        let desired = rawDesired.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
        if !activeInjectedModifiers.isEmpty &&
            (activeModifiersUsedHIDTap != useHIDTap || (!useHIDTap && activeModifiersPID != pid)) {
            emitModifierTransitions(
                from: activeInjectedModifiers,
                to: [],
                useHIDTap: activeModifiersUsedHIDTap,
                pid: activeModifiersPID
            )
            activeInjectedModifiers = []
            activeModifiersUsedHIDTap = false
            activeModifiersPID = 0
        }
        if activeInjectedModifiers == desired {
            return
        }
        emitModifierTransitions(from: activeInjectedModifiers, to: desired, useHIDTap: useHIDTap, pid: pid)
        activeInjectedModifiers = desired
        activeModifiersUsedHIDTap = desired.isEmpty ? false : useHIDTap
        activeModifiersPID = (desired.isEmpty || useHIDTap) ? 0 : pid
    }

    private func releaseAllInjectedModifiers() {
        guard !activeInjectedModifiers.isEmpty else { return }
        emitModifierTransitions(
            from: activeInjectedModifiers,
            to: [],
            useHIDTap: activeModifiersUsedHIDTap,
            pid: activeModifiersPID
        )
        activeInjectedModifiers = []
        activeModifiersUsedHIDTap = false
        activeModifiersPID = 0
    }

    private func postInjectedKeyEvent(
        keyCode: CGKeyCode,
        isDown: Bool,
        isRepeat: Bool,
        flags: CGEventFlags,
        useHIDTap: Bool,
        pid: pid_t
    ) {
        let cleanFlags = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
        if Self.isModifierKeyCode(keyCode) {
            let ownFlag = Self.modifierFlag(for: keyCode)
            let nextFlags = isDown
                ? activeInjectedModifiers.union(cleanFlags).union(ownFlag)
                : cleanFlags.subtracting(ownFlag)
            transitionInjectedModifiers(to: nextFlags, useHIDTap: useHIDTap, pid: pid)
            return
        }

        if isDown {
            transitionInjectedModifiers(to: cleanFlags, useHIDTap: useHIDTap, pid: pid)
        }

        if let ev = CGEvent(keyboardEventSource: privateEventSource, virtualKey: keyCode, keyDown: isDown) {
            Self.applyModifierFlags(cleanFlags, to: ev, keyCode: keyCode)
            if isRepeat {
                ev.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
            }
            if useHIDTap {
                ev.post(tap: .cghidEventTap)
            } else if pid != 0 {
                ev.postToPid(pid)
            }
        }

        if !isDown {
            // Keep Command held across `⌘Tab` keyUp on HID tap so macOS App Switcher stays open until
            // `FullDesktopSystemShortcutTap` sends explicit Left Command (`keyCode == 55`) release.
            let keepCmdForAppSwitcher = useHIDTap && keyCode == 48 /* Tab */ && cleanFlags.contains(.maskCommand)
            if !keepCmdForAppSwitcher && !activeInjectedModifiers.isEmpty {
                releaseAllInjectedModifiers()
            }
        }
    }

    private func injectUnicodeText(_ text: String, windowLayer: Int = 0) {
        let utf16 = Array(text.utf16)
        let chunkSize = 16
        var idx = 0
        while idx < utf16.count {
            let end = min(idx + chunkSize, utf16.count)
            var slice = Array(utf16[idx..<end])
            if let down = CGEvent(keyboardEventSource: privateEventSource, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: privateEventSource, virtualKey: 0, keyDown: false) {
                Self.applyModifierFlags([], to: down)
                Self.applyModifierFlags([], to: up)
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                if silentMode {
                    down.postToPid(targetPID)
                    up.postToPid(targetPID)
                } else {
                    bringTargetWindowToFront(windowID: targetWindowID, rawFrame: fallbackFrame, windowLayer: windowLayer, clickPoint: nil)
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
            }
            idx = end
        }
    }

    private static func isModifierKeyCode(_ keyCode: CGKeyCode) -> Bool {
        switch keyCode {
        case 54, 55, 56, 58, 59, 60, 61, 62:
            return true
        default:
            return false
        }
    }

    private static func normalizedInjectedKeyCode(_ raw: CGKeyCode, flags: CGEventFlags) -> CGKeyCode {
        if raw == 76 /* Keypad Enter */ {
            return 36 /* Return */
        }
        if flags.contains(.maskCommand) || flags.contains(.maskControl) {
            switch raw {
            case 69, 81: return 24 // Keypad + / = -> = (+)
            case 78: return 27     // Keypad -     -> -
            case 75: return 44     // Keypad /     -> /
            case 65: return 47     // Keypad .     -> .
            case 82: return 29     // Keypad 0     -> 0
            case 83: return 18     // Keypad 1     -> 1
            case 84: return 19     // Keypad 2     -> 2
            case 85: return 20     // Keypad 3     -> 3
            case 86: return 21     // Keypad 4     -> 4
            case 87: return 23     // Keypad 5     -> 5
            case 88: return 22     // Keypad 6     -> 6
            case 89: return 26     // Keypad 7     -> 7
            case 91: return 28     // Keypad 8     -> 8
            case 92: return 25     // Keypad 9     -> 9
            default: break
            }
        }
        return raw
    }

    private func cgFlags(from mask: UInt32) -> CGEventFlags {
        var flags: CGEventFlags = []
        if (mask & 1) != 0 { flags.insert(.maskShift) }
        if (mask & 2) != 0 { flags.insert(.maskControl) }
        if (mask & 4) != 0 { flags.insert(.maskAlternate) }
        if (mask & 8) != 0 { flags.insert(.maskCommand) }
        return flags
    }

    private func checkDragPasteboardForDragOut() {
        guard isRemoteMouseButtonDown, !dragOutEmittedForCurrentDrag else { return }
        let dragPB = NSPasteboard(name: .drag)
        guard dragPB.changeCount != dragPasteboardBaselineCount else { return }

        let regularFiles = Self.extractRegularFileURLs(from: dragPB)
        if !regularFiles.isEmpty {
            dragOutEmittedForCurrentDrag = true
            let names = regularFiles.map(\.lastPathComponent).joined(separator: ", ")
            OpenUULogger.shared.info("DRAG", "detected files count=\(regularFiles.count) names=[\(names)]")
            onDragOutFilesDetected?(regularFiles)
            return
        }
        // Fallback: some apps (e.g. WeChat image bubbles) put raw PNG/TIFF image bytes on `.drag` instead of a fileURL.
        if let tempImgURL = Self.extractDraggedImageToTempFile(from: dragPB) {
            dragOutEmittedForCurrentDrag = true
            OpenUULogger.shared.info("DRAG", "detected raw image -> temp=\(tempImgURL.lastPathComponent)")
            onDragOutFilesDetected?([tempImgURL])
            return
        }
        let typeNames = (dragPB.types ?? []).map(\.rawValue).joined(separator: ", ")
        OpenUULogger.shared.debug("DRAG", "dragPB changed count=\(dragPB.changeCount) no file/img types=[\(typeNames)]")
    }

    private static func extractDraggedImageToTempFile(from pb: NSPasteboard) -> URL? {
        var pngData: Data?
        if let rawPNG = pb.data(forType: .png), !rawPNG.isEmpty {
            pngData = rawPNG
        } else if let rawTIFF = pb.data(forType: .tiff), !rawTIFF.isEmpty,
                  let rep = NSBitmapImageRep(data: rawTIFF),
                  let converted = rep.representation(using: .png, properties: [:]) {
            pngData = converted
        }
        guard let data = pngData, data.count <= 32 * 1024 * 1024 else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("openuu-dragout", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ts = Int(Date().timeIntervalSince1970 * 1000)
        let url = dir.appendingPathComponent("image-\(ts).png")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    private static func extractRegularFileURLs(from pb: NSPasteboard) -> [URL] {
        var collected: [URL] = []
        var seen: Set<String> = []
        func appendIfValid(_ url: URL) {
            guard url.isFileURL else { return }
            let path = url.path
            guard seen.insert(path).inserted else { return }
            var isDir: ObjCBool = false
            let fm = FileManager.default
            guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return }
            let maxBytes: Int64 = 512 * 1024 * 1024
            let size = (try? fm.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
            if size > 0 && size <= maxBytes {
                collected.append(url)
            }
        }

        if let paths = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            for p in paths {
                appendIfValid(URL(fileURLWithPath: p))
            }
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            for u in urls {
                appendIfValid(u)
            }
        }
        if let items = pb.pasteboardItems {
            for item in items {
                if let str = item.string(forType: .fileURL), let u = URL(string: str) {
                    appendIfValid(u)
                }
            }
        }
        return collected
    }
}
