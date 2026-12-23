import AppKit
import AVFoundation
import Foundation

/// Dedicated `NSWindow` subclass for remote proxy windows so `MainPanelCoordinator` can cleanly distinguish
/// remote app windows from OpenUU's own main control panel window during Dock clicks and app activation.
final class RemoteProxyNSWindow: NSWindow {
    var isFloatingPopover = false

    override var canBecomeKey: Bool { !isFloatingPopover }
    override var canBecomeMain: Bool { !isFloatingPopover }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            MainPanelCoordinator.shared.markRemoteWindowFocusRequested()
        default:
            break
        }
        super.sendEvent(event)
    }
}

enum WindowsQuickKeyAction: Int {
    case ctrlAltDel = 1
    case taskManager = 2
    case altTab = 3
    case altF4 = 4
    case winD = 5
    case winR = 6
    case copy = 7
    case paste = 8
}

/// Native macOS proxy window that renders the remote app like a local Coherence window,
/// forwarding mouse/scroll/keyboard events and supporting native local Chinese IME input.
@MainActor
final class ProxyWindowController: NSWindowController, NSWindowDelegate {
    let renderer: VideoDisplayRenderer
    private let bridge: any ProxyInputSink
    private let interactiveView: ProxyInteractiveView
    private var currentWindowID: UInt32 = 0
    private var hasAutoSized = false
    private var lastReceivedPixelSize: (width: UInt16, height: UInt16)?
    private(set) var isFloatingPopover = false
    private(set) var isOverlayPreview = false
    var hasKnownTopologySpec = true
    var shouldSuppressFocusSteal: (() -> Bool)?
    var hasActiveMarkedText: Bool { interactiveView.hasMarkedText() }
    var remoteLogicalSize: CGSize { interactiveView.remoteLogicalSize }
    private var popoverPlacement: (parentFrame: NSRect, relX: CGFloat, relY: CGFloat, fallbackSize: CGSize)?
    var onWindowClosedByUser: ((UInt32) -> Void)?
    var onWindowMovedByUser: (() -> Void)?
    var onFirstNormalWindowShown: ((UInt32) -> Void)?
    var onVisibilityChanged: (() -> Void)?
    private var wasWindowOccluded = false
    private var lastResignedKeyAt: CFAbsoluteTime = 0
    var onToggleAudioMute: (() -> Void)? {
        get { interactiveView.onToggleAudioMute }
        set { interactiveView.onToggleAudioMute = newValue }
    }
    var onSelectQualityMode: ((StreamQualityMode) -> Void)? {
        get { interactiveView.onSelectQualityMode }
        set { interactiveView.onSelectQualityMode = newValue }
    }
    var onRequestHostScreenOff: ((Bool) -> Void)? {
        get { interactiveView.onRequestHostScreenOff }
        set { interactiveView.onRequestHostScreenOff = newValue }
    }
    var onBeforePasteShortcut: (() -> Void)? {
        get { interactiveView.onBeforePasteShortcut }
        set { interactiveView.onBeforePasteShortcut = newValue }
    }
    var onTelemetrySnapshot: ((VideoStreamTelemetry) -> Void)? {
        get { interactiveView.onTelemetrySnapshot }
        set { interactiveView.onTelemetrySnapshot = newValue }
    }
    private static let detachedBarPrefKey = "openuu.proxyTitlebarDetached"
    private static let captureSystemShortcutsPrefKey = "openuu.fullDesktopCaptureSystemShortcuts"
    private static let detachedBarHeight: CGFloat = 28
    private static let detachedBarGap: CGFloat = 6
    private static let detachedBarTopReserve: CGFloat = detachedBarHeight + detachedBarGap + 4
    private var isTitlebarDetached = false
    private var isSystemShortcutCaptureEnabled = true
    private var systemShortcutTap: FullDesktopSystemShortcutTap?
    private var detachedBarPanel: NSPanel?
    private var detachedBarView: HoverTitlebarView?
    private var currentTitle: String = ""
    private var currentAudioMuted = false
    private var currentQualityMode: StreamQualityMode = .auto
    private var currentLanUnlimitedAvailable = false
    private var currentRemoteHostOS: String = ""
    private var currentHostScreenPower = HostScreenPowerSnapshot()
    private var isClosingProgrammatically = false
    private enum ProportionalResizeDragAxis {
        case unknown
        case horizontalEdge
        case verticalEdge
        case corner
    }

    private struct CapsuleMaximizeSnapshot {
        let restoreFrame: NSRect
        let restoreProportionalScale: CGFloat?
        let wasProportional: Bool
        var maximizedFrame: NSRect
    }

    private var isLiveResizing = false
    private var isProportionalScaleLiveResize = false
    private var proportionalResizeAxis: ProportionalResizeDragAxis = .unknown
    private var proportionalScaleFactor: CGFloat?
    private var capsuleMaximizeSnapshot: CapsuleMaximizeSnapshot?
    private var programmaticFrameDepth = 0
    private var isApplyingProgrammaticFrame: Bool { programmaticFrameDepth > 0 }
    private var lastRemoteResizeSentAt: CFAbsoluteTime = 0
    private var lastUserResizeEndedAt: CFAbsoluteTime = 0
    private var nonLiveResizeTask: Task<Void, Never>?
    private var settleAspectTask: Task<Void, Never>?
    private var remoteSizeOscillationGuard = RemoteFrameSizeOscillationGuard()
    private var displayReadyWatchdogTask: Task<Void, Never>?

    private func withProgrammaticFrame(_ body: () -> Void) {
        programmaticFrameDepth += 1
        defer { programmaticFrameDepth = max(0, programmaticFrameDepth - 1) }
        body()
    }

    init(
        bridge: any ProxyInputSink,
        renderer: VideoDisplayRenderer = VideoDisplayRenderer(),
        title: String = "OpenUU Remote App",
        origin: NSPoint = NSPoint(x: 200, y: 200),
        isFloatingPopover: Bool = false,
        isOverlayPreview: Bool = false,
        onDebugLog: ((String) -> Void)? = nil
    ) {
        self.bridge = bridge
        self.renderer = renderer
        self.isFloatingPopover = isFloatingPopover
        self.isOverlayPreview = isOverlayPreview
        self.interactiveView = ProxyInteractiveView(bridge: bridge, renderer: renderer, onDebugLog: onDebugLog)
        self.interactiveView.isFloatingPopover = isFloatingPopover

        let window = RemoteProxyNSWindow(
            contentRect: NSRect(x: origin.x, y: origin.y, width: 960, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isFloatingPopover = isFloatingPopover
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = isFloatingPopover
        window.level = isFloatingPopover ? (isOverlayPreview ? .popUpMenu : .floating) : .normal
        window.ignoresMouseEvents = isFloatingPopover && isOverlayPreview
        window.isMovableByWindowBackground = false
        window.acceptsMouseMovedEvents = true
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.contentView = interactiveView
        window.initialFirstResponder = interactiveView
        self.currentTitle = title
        self.isTitlebarDetached = !isFloatingPopover && UserDefaults.standard.bool(forKey: Self.detachedBarPrefKey)
        self.isSystemShortcutCaptureEnabled = (UserDefaults.standard.object(forKey: Self.captureSystemShortcutsPrefKey) as? Bool) ?? true
        super.init(window: window)
        window.delegate = self
        window.makeFirstResponder(interactiveView)
        interactiveView.updateTitle(title)
        interactiveView.isHoverBarSuppressed = isTitlebarDetached
        interactiveView.onToggleDockBar = { [weak self] in
            self?.setTitlebarDetached(true)
        }
        interactiveView.onToggleShortcutCapture = { [weak self] in
            self?.toggleSystemShortcutCapture()
        }
        interactiveView.onSendWindowsQuickKey = { [weak self] action in
            self?.sendWindowsQuickKey(action)
        }
        interactiveView.onTitlebarDoubleClicked = { [weak self] proportional in
            self?.toggleCapsuleMaximize(proportional: proportional)
        }
        if renderer.onRequestKeyframe == nil {
            renderer.onRequestKeyframe = { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.currentWindowID != 0 else { return }
                    self.bridge.requestKeyframe(windowID: self.currentWindowID)
                }
            }
        }
    }

    func updateWindowTitle(_ title: String) {
        currentTitle = title
        window?.title = title
        interactiveView.updateTitle(title)
        detachedBarView?.setTitle(title)
    }

    func refreshLocalizedStrings() {
        interactiveView.refreshLocalizedStrings()
        detachedBarView?.refreshLocalizedStrings()
    }

    private func setTitlebarDetached(_ detached: Bool, persist: Bool = true) {
        guard !isFloatingPopover else { return }
        isTitlebarDetached = detached
        if persist {
            UserDefaults.standard.set(detached, forKey: Self.detachedBarPrefKey)
        }
        interactiveView.isHoverBarSuppressed = detached
        if detached {
            ensureDetachedBarAttached()
            repositionDetachedBar()
        } else {
            teardownDetachedBar()
        }
    }

    private func ensureDetachedBarAttached() {
        guard isTitlebarDetached, !isFloatingPopover, let parent = window, parent.isVisible else { return }
        if detachedBarPanel == nil {
            let barView = HoverTitlebarView()
            barView.setDetached(true)
            barView.setTitle(currentTitle)
            barView.setAudioMuted(currentAudioMuted)
            barView.setQualityMode(currentQualityMode)
            barView.setLanUnlimitedAvailable(currentLanUnlimitedAvailable)
            barView.setFullDesktopMode(currentWindowID == MultiWindowCaptureManager.fullDesktopWindowID)
            barView.setRemoteHostOS(currentRemoteHostOS)
            barView.setHostScreenPower(currentHostScreenPower)
            barView.setSystemShortcutCapture(
                enabled: isSystemShortcutCaptureEnabled,
                active: systemShortcutTap?.isRunning == true,
                needsPermission: isSystemShortcutCaptureEnabled && !FullDesktopSystemShortcutTap.hasAccessibilityPermission
            )
            barView.dragTargetWindow = parent
            barView.onCloseClicked = { [weak self] in
                self?.window?.close()
            }
            barView.onCloseRemoteClicked = { [weak self] in
                guard let self, self.currentWindowID != 0,
                      self.currentWindowID != MultiWindowCaptureManager.fullDesktopWindowID else { return }
                self.bridge.sendKey(windowID: self.currentWindowID, keyCode: 13 /* W */, isDown: true, isRepeat: false, modifiers: 8 | 256)
                self.bridge.sendKey(windowID: self.currentWindowID, keyCode: 13 /* W */, isDown: false, isRepeat: false, modifiers: 8 | 256)
            }
            barView.onMuteClicked = { [weak self] in
                self?.onToggleAudioMute?()
            }
            barView.onSelectQualityMode = { [weak self] mode in
                self?.onSelectQualityMode?(mode)
            }
            barView.onRequestHostScreenOff = { [weak self] screenOff in
                self?.onRequestHostScreenOff?(screenOff)
            }
            barView.onToggleDockClicked = { [weak self] in
                self?.setTitlebarDetached(false)
            }
            barView.onToggleShortcutCaptureClicked = { [weak self] in
                self?.toggleSystemShortcutCapture()
            }
            barView.onSendWindowsQuickKey = { [weak self] action in
                self?.sendWindowsQuickKey(action)
            }
            barView.onDoubleClicked = { [weak self] proportional in
                self?.toggleCapsuleMaximize(proportional: proportional)
            }

            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 380, height: 28),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.hidesOnDeactivate = false
            panel.becomesKeyOnlyIfNeeded = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.contentView = barView
            detachedBarView = barView
            detachedBarPanel = panel
        }
        if let panel = detachedBarPanel {
            detachedBarView?.dragTargetWindow = parent
            if panel.parent !== parent {
                parent.addChildWindow(panel, ordered: .above)
            }
            repositionDetachedBar()
            panel.orderFront(nil)
        }
    }

    private func teardownDetachedBar() {
        if let panel = detachedBarPanel {
            if let parent = panel.parent {
                parent.removeChildWindow(panel)
            }
            panel.orderOut(nil)
            panel.close()
        }
        detachedBarPanel = nil
        detachedBarView = nil
    }

    private func effectiveMaximizeBounds(in visible: NSRect) -> NSRect {
        guard isTitlebarDetached, !isFloatingPopover else { return visible }
        let availH = max(120, visible.height - Self.detachedBarTopReserve)
        return NSRect(x: visible.minX, y: visible.minY, width: visible.width, height: availH)
    }

    private func repositionDetachedBar() {
        guard isTitlebarDetached, !isFloatingPopover,
              let parent = window, let panel = detachedBarPanel else { return }
        let barWidth = min(max(396, parent.frame.width * 0.62), 520)
        let barHeight = Self.detachedBarHeight
        let gap = Self.detachedBarGap

        let screen = parent.screen ?? NSScreen.main
        let visible = screen?.visibleFrame
        let isFullScreen = parent.styleMask.contains(.fullScreen)

        var x = parent.frame.midX - barWidth / 2
        var y = parent.frame.maxY + gap

        if let visible {
            x = min(max(x, visible.minX + 6), max(visible.minX + 6, visible.maxX - barWidth - 6))
            if isFullScreen || (y + barHeight > visible.maxY - 2) {
                let belowY = parent.frame.minY - barHeight - gap
                if !isFullScreen && belowY >= visible.minY + 2 {
                    y = belowY
                } else {
                    y = visible.minY + 8
                }
            }
        }

        let targetFrame = NSRect(x: round(x), y: round(y), width: round(barWidth), height: barHeight)
        if abs(panel.frame.minX - targetFrame.minX) > 0.5 ||
           abs(panel.frame.minY - targetFrame.minY) > 0.5 ||
           abs(panel.frame.width - targetFrame.width) > 0.5 ||
           abs(panel.frame.height - targetFrame.height) > 0.5 {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func toggleSystemShortcutCapture() {
        guard !isFloatingPopover, currentWindowID == MultiWindowCaptureManager.fullDesktopWindowID else { return }
        if isSystemShortcutCaptureEnabled && systemShortcutTap?.isRunning != true && !FullDesktopSystemShortcutTap.hasAccessibilityPermission {
            FullDesktopSystemShortcutTap.promptAccessibilityPermission()
            syncSystemShortcutTapState()
            return
        }
        isSystemShortcutCaptureEnabled.toggle()
        UserDefaults.standard.set(isSystemShortcutCaptureEnabled, forKey: Self.captureSystemShortcutsPrefKey)
        syncSystemShortcutTapState()
    }

    private func syncSystemShortcutTapState() {
        let isFullDesktop = !isFloatingPopover && currentWindowID == MultiWindowCaptureManager.fullDesktopWindowID
        if isFullDesktop && isSystemShortcutCaptureEnabled, let win = window {
            if systemShortcutTap == nil {
                systemShortcutTap = FullDesktopSystemShortcutTap(
                    window: win,
                    bridge: bridge,
                    windowIDProvider: { [weak self] in self?.currentWindowID ?? 0 }
                )
            }
            let running = systemShortcutTap?.start() ?? false
            let needsPerm = !running && !FullDesktopSystemShortcutTap.hasAccessibilityPermission
            interactiveView.setSystemShortcutCapture(enabled: true, active: running, needsPermission: needsPerm)
            detachedBarView?.setSystemShortcutCapture(enabled: true, active: running, needsPermission: needsPerm)
        } else {
            systemShortcutTap?.stop()
            systemShortcutTap = nil
            interactiveView.setSystemShortcutCapture(enabled: isSystemShortcutCaptureEnabled, active: false, needsPermission: false)
            detachedBarView?.setSystemShortcutCapture(enabled: isSystemShortcutCaptureEnabled, active: false, needsPermission: false)
        }
    }

    func closeProgrammatically() {
        isClosingProgrammatically = true
        nonLiveResizeTask?.cancel()
        nonLiveResizeTask = nil
        settleAspectTask?.cancel()
        settleAspectTask = nil
        displayReadyWatchdogTask?.cancel()
        displayReadyWatchdogTask = nil
        interactiveView.releaseAllTrackedKeys()
        systemShortcutTap?.stop()
        systemShortcutTap = nil
        teardownDetachedBar()
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        nonLiveResizeTask?.cancel()
        nonLiveResizeTask = nil
        settleAspectTask?.cancel()
        settleAspectTask = nil
        displayReadyWatchdogTask?.cancel()
        displayReadyWatchdogTask = nil
        interactiveView.releaseAllTrackedKeys()
        systemShortcutTap?.stop()
        systemShortcutTap = nil
        teardownDetachedBar()
        if !isClosingProgrammatically, currentWindowID != 0 {
            onWindowClosedByUser?(currentWindowID)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        if !isFloatingPopover && currentWindowID == MultiWindowCaptureManager.fullDesktopWindowID {
            syncSystemShortcutTapState()
        }
        if currentWindowID != 0 {
            if isDisplayLayerStillBlank() {
                renderer.flushAndRequestKeyframe()
                armDisplayReadyWatchdog()
            } else if lastResignedKeyAt > 0 && (CFAbsoluteTimeGetCurrent() - lastResignedKeyAt) >= 1.2 {
                renderer.refreshAfterWindowWake(idleThresholdSec: 1.2)
            }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        lastResignedKeyAt = CFAbsoluteTimeGetCurrent()
        interactiveView.releaseAllTrackedKeys()
        systemShortcutTap?.handleWindowResignedKey()
    }

    func windowDidMove(_ notification: Notification) {
        if !isFloatingPopover {
            if !isApplyingProgrammaticFrame, let snapshot = capsuleMaximizeSnapshot, let win = window {
                if abs(win.frame.minX - snapshot.maximizedFrame.minX) > 4 ||
                   abs(win.frame.minY - snapshot.maximizedFrame.minY) > 4 {
                    capsuleMaximizeSnapshot = nil
                }
            }
            repositionDetachedBar()
            onWindowMovedByUser?()
        }
    }

    func windowDidChangeScreen(_ notification: Notification) {
        if !isFloatingPopover {
            repositionDetachedBar()
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        wasWindowOccluded = true
        detachedBarPanel?.orderOut(nil)
        onVisibilityChanged?()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        wasWindowOccluded = false
        ensureDetachedBarAttached()
        if currentWindowID != 0 {
            renderer.refreshAfterWindowWake(idleThresholdSec: 0)
        }
        onVisibilityChanged?()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        let isVisibleNow = window?.occlusionState.contains(.visible) == true
        if !isVisibleNow {
            wasWindowOccluded = true
        } else if wasWindowOccluded {
            wasWindowOccluded = false
            if currentWindowID != 0 {
                renderer.refreshAfterWindowWake(idleThresholdSec: 0.8)
            }
        }
        onVisibilityChanged?()
    }

    func notifySurfacedFromDock() {
        if currentWindowID != 0 {
            if isDisplayLayerStillBlank() {
                renderer.flushAndRequestKeyframe()
                armDisplayReadyWatchdog()
            } else {
                renderer.refreshAfterWindowWake(idleThresholdSec: 0.5)
            }
        }
        onVisibilityChanged?()
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        if !isFloatingPopover {
            repositionDetachedBar()
        }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if !isFloatingPopover {
            repositionDetachedBar()
        }
    }

    private static func isProportionalScaleModifierPressed() -> Bool {
        let flags = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return flags.contains(.command) || flags.contains(.control)
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        guard !isFloatingPopover else { return }
        isLiveResizing = true
        capsuleMaximizeSnapshot = nil
        proportionalResizeAxis = .unknown
        nonLiveResizeTask?.cancel()
        nonLiveResizeTask = nil
        settleAspectTask?.cancel()
        settleAspectTask = nil
        remoteSizeOscillationGuard.reset()
        if Self.isProportionalScaleModifierPressed() {
            isProportionalScaleLiveResize = true
        } else {
            isProportionalScaleLiveResize = false
            proportionalScaleFactor = nil
            interactiveView.hideScaleBadgeImmediately()
        }
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard !isFloatingPopover, isLiveResizing, !isApplyingProgrammaticFrame else {
            return frameSize
        }
        if !isProportionalScaleLiveResize && Self.isProportionalScaleModifierPressed() {
            isProportionalScaleLiveResize = true
            proportionalResizeAxis = .unknown
        }
        guard isProportionalScaleLiveResize else {
            return frameSize
        }
        let remote = interactiveView.remoteLogicalSize
        guard remote.width > 10, remote.height > 10 else {
            return frameSize
        }
        let aspect = remote.width / remote.height
        let current = sender.frame.size
        let deltaW = abs(frameSize.width - current.width)
        let deltaH = abs(frameSize.height - current.height)
        let minW = max(sender.minSize.width, 160)
        let minH = max(sender.minSize.height, 100)

        // Latch drag axis so corner drags never oscillate between width-driven and height-driven.
        switch proportionalResizeAxis {
        case .unknown:
            if deltaW >= 1 && deltaH >= 1 {
                proportionalResizeAxis = .corner
            } else if deltaW >= 1 {
                proportionalResizeAxis = .horizontalEdge
            } else if deltaH >= 1 {
                proportionalResizeAxis = .verticalEdge
            }
        case .horizontalEdge:
            if deltaH >= 4 {
                proportionalResizeAxis = .corner
            }
        case .verticalEdge:
            if deltaW >= 4 {
                proportionalResizeAxis = .corner
            }
        case .corner:
            break
        }

        var targetW: CGFloat
        var targetH: CGFloat
        switch proportionalResizeAxis {
        case .horizontalEdge:
            targetW = max(minW, frameSize.width)
            targetH = round(targetW / aspect)
        case .verticalEdge:
            targetH = max(minH, frameSize.height)
            targetW = round(targetH * aspect)
        case .corner, .unknown:
            // Pure orthogonal projection onto the aspect ray (remote.width, remote.height):
            // strictly monotonic in both mouse X and Y with zero frame-to-frame oscillation.
            let denom = remote.width * remote.width + remote.height * remote.height
            let scale = (frameSize.width * remote.width + frameSize.height * remote.height) / denom
            targetW = round(remote.width * scale)
            targetH = round(remote.height * scale)
        }

        if targetW < minW {
            targetW = minW
            targetH = round(targetW / aspect)
        }
        if targetH < minH {
            targetH = minH
            targetW = round(targetH * aspect)
        }
        return NSSize(width: targetW, height: targetH)
    }

    func windowDidResize(_ notification: Notification) {
        if !isFloatingPopover {
            repositionDetachedBar()
        }
        guard !isFloatingPopover, !isApplyingProgrammaticFrame,
              let win = window, currentWindowID != 0 else {
            return
        }
        if !isLiveResizing {
            // Handle non-live user resizes (macOS edge double-click zoom, Window -> Zoom, Sequoia tiling)
            // via a short debounce so animated edge expansion settles once without jitter.
            guard hasAutoSized,
                  !win.styleMask.contains(.fullScreen),
                  !win.isMiniaturized else {
                return
            }
            scheduleNonLiveResizeCommit()
            return
        }
        if isProportionalScaleLiveResize {
            let remoteW = interactiveView.remoteLogicalSize.width
            if remoteW > 10 {
                let scale = win.contentLayoutRect.size.width / remoteW
                proportionalScaleFactor = scale
                interactiveView.showScaleBadge(scale: scale)
            }
            onWindowMovedByUser?()
            return
        }
        guard currentWindowID != MultiWindowCaptureManager.fullDesktopWindowID else {
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        if now - lastRemoteResizeSentAt < 0.075 {
            return
        }
        lastRemoteResizeSentAt = now
        let size = win.contentLayoutRect.size
        bridge.sendResizeWindow(windowID: currentWindowID, width: Float(size.width), height: Float(size.height))
    }

    private func scheduleNonLiveResizeCommit() {
        settleAspectTask?.cancel()
        settleAspectTask = nil
        nonLiveResizeTask?.cancel()
        nonLiveResizeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self, !Task.isCancelled,
                  !self.isLiveResizing, !self.isApplyingProgrammaticFrame,
                  !self.isFloatingPopover,
                  let win = self.window,
                  self.currentWindowID != 0,
                  !win.styleMask.contains(.fullScreen),
                  !win.isMiniaturized else {
                return
            }
            self.nonLiveResizeTask = nil
            self.capsuleMaximizeSnapshot = nil
            self.proportionalScaleFactor = nil
            self.interactiveView.hideScaleBadgeImmediately()
            self.remoteSizeOscillationGuard.reset()
            self.lastUserResizeEndedAt = CFAbsoluteTimeGetCurrent()

            if self.currentWindowID != MultiWindowCaptureManager.fullDesktopWindowID {
                let finalSize = win.contentLayoutRect.size
                self.bridge.sendResizeWindow(
                    windowID: self.currentWindowID,
                    width: Float(finalSize.width),
                    height: Float(finalSize.height)
                )
            }
            self.onWindowMovedByUser?()
            self.scheduleAspectSettleFallback(centerInVisibleFrame: false)
        }
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard !isFloatingPopover, let win = window, currentWindowID != 0 else { return }
        let wasProportionalScale = isProportionalScaleLiveResize
        isLiveResizing = false
        isProportionalScaleLiveResize = false
        proportionalResizeAxis = .unknown
        nonLiveResizeTask?.cancel()
        nonLiveResizeTask = nil
        lastUserResizeEndedAt = CFAbsoluteTimeGetCurrent()

        if wasProportionalScale {
            let remoteW = interactiveView.remoteLogicalSize.width
            if remoteW > 10 {
                let scale = win.contentLayoutRect.size.width / remoteW
                proportionalScaleFactor = abs(scale - 1.0) <= 0.015 ? nil : scale
                interactiveView.showScaleBadge(scale: scale, autoHideAfter: 0.75)
            }
            onWindowMovedByUser?()
            return
        }

        proportionalScaleFactor = nil
        interactiveView.hideScaleBadgeImmediately()
        if currentWindowID != MultiWindowCaptureManager.fullDesktopWindowID {
            let finalSize = win.contentLayoutRect.size
            bridge.sendResizeWindow(windowID: currentWindowID, width: Float(finalSize.width), height: Float(finalSize.height))
        }

        // After giving Host ~280ms to resize and send updated frames, check whether Host matched our size.
        // If Host hit its max (already maximized) or min size (or is non-resizable), snap local preview
        // window to the remote aspect ratio so pure zoomed/scaled preview never looks distorted.
        scheduleAspectSettleFallback(centerInVisibleFrame: false)
    }

    private func scheduleAspectSettleFallback(centerInVisibleFrame: Bool) {
        settleAspectTask?.cancel()
        settleAspectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(280))
            guard let self, !Task.isCancelled,
                  !self.isLiveResizing, !self.isApplyingProgrammaticFrame,
                  self.nonLiveResizeTask == nil,
                  let win = self.window else { return }
            let visible = (win.screen ?? NSScreen.main)?.visibleFrame
            let maxBounds = visible.map { centerInVisibleFrame ? self.effectiveMaximizeBounds(in: $0) : $0 }
            guard let newFrame = ProxyWindowResizePolicy.computeAspectSettleFrame(
                currentFrame: win.frame,
                localContentSize: win.contentLayoutRect.size,
                remoteLogicalSize: self.interactiveView.remoteLogicalSize,
                visibleFrame: maxBounds,
                centerInVisibleFrame: centerInVisibleFrame
            ) else {
                return
            }
            self.lastUserResizeEndedAt = CFAbsoluteTimeGetCurrent()
            self.withProgrammaticFrame {
                // Non-animated setFrame avoids AppKit's nested modal RunLoop that can race with incoming
                // remote video packets or subsequent edge double-click gestures.
                win.setFrame(newFrame, display: true, animate: false)
            }
            if centerInVisibleFrame, self.capsuleMaximizeSnapshot != nil {
                self.capsuleMaximizeSnapshot?.maximizedFrame = win.frame
            }
            self.repositionDetachedBar()
            self.onWindowMovedByUser?()
        }
    }

    private func toggleCapsuleMaximize(proportional: Bool) {
        guard !isFloatingPopover, let win = window, currentWindowID != 0 else { return }
        if win.styleMask.contains(.fullScreen) {
            win.toggleFullScreen(nil)
            return
        }

        nonLiveResizeTask?.cancel()
        nonLiveResizeTask = nil
        settleAspectTask?.cancel()
        settleAspectTask = nil
        remoteSizeOscillationGuard.reset()
        lastUserResizeEndedAt = CFAbsoluteTimeGetCurrent()

        if let snapshot = capsuleMaximizeSnapshot {
            capsuleMaximizeSnapshot = nil
            var targetFrame = snapshot.restoreFrame
            if let visible = (win.screen ?? NSScreen.main)?.visibleFrame {
                let w = min(targetFrame.width, visible.width)
                let h = min(targetFrame.height, visible.height)
                let x = min(max(targetFrame.minX, visible.minX), max(visible.minX, visible.maxX - w))
                let y = min(max(targetFrame.minY, visible.minY), max(visible.minY, visible.maxY - h))
                targetFrame = NSRect(x: round(x), y: round(y), width: round(w), height: round(h))
            }

            withProgrammaticFrame {
                win.setFrame(targetFrame, display: true, animate: true)
            }

            proportionalScaleFactor = snapshot.restoreProportionalScale
            if snapshot.wasProportional {
                let restoredScale = snapshot.restoreProportionalScale ?? 1.0
                interactiveView.showScaleBadge(scale: restoredScale, autoHideAfter: 0.75)
            } else {
                interactiveView.hideScaleBadgeImmediately()
                if currentWindowID != MultiWindowCaptureManager.fullDesktopWindowID {
                    bridge.sendResizeWindow(
                        windowID: currentWindowID,
                        width: Float(targetFrame.width),
                        height: Float(targetFrame.height)
                    )
                }
            }
            repositionDetachedBar()
            onWindowMovedByUser?()
            return
        }

        guard let visible = (win.screen ?? NSScreen.main)?.visibleFrame else { return }
        let maxBounds = effectiveMaximizeBounds(in: visible)
        let isFullDesktop = currentWindowID == MultiWindowCaptureManager.fullDesktopWindowID
        let useProportionalFit = proportional || isFullDesktop
        let preMaximizeFrame = win.frame
        let preMaximizeScale = proportionalScaleFactor

        let targetFrame: NSRect
        if useProportionalFit {
            let remote = interactiveView.remoteLogicalSize
            if remote.width > 10, remote.height > 10 {
                let scale = min(maxBounds.width / remote.width, maxBounds.height / remote.height)
                let fittedW = max(160, floor(remote.width * scale))
                let fittedH = max(100, floor(remote.height * scale))
                let x = round(maxBounds.minX + (maxBounds.width - fittedW) / 2)
                let y = round(maxBounds.minY + (maxBounds.height - fittedH) / 2)
                targetFrame = NSRect(x: x, y: y, width: fittedW, height: fittedH)
                proportionalScaleFactor = abs(scale - 1.0) <= 0.015 ? nil : scale
                if proportional {
                    interactiveView.showScaleBadge(scale: scale, autoHideAfter: 0.9)
                } else {
                    interactiveView.hideScaleBadgeImmediately()
                }
            } else {
                targetFrame = maxBounds
                proportionalScaleFactor = nil
                interactiveView.hideScaleBadgeImmediately()
            }
        } else {
            targetFrame = maxBounds
            proportionalScaleFactor = nil
            interactiveView.hideScaleBadgeImmediately()
        }

        withProgrammaticFrame {
            win.setFrame(targetFrame, display: true, animate: true)
        }

        capsuleMaximizeSnapshot = CapsuleMaximizeSnapshot(
            restoreFrame: preMaximizeFrame,
            restoreProportionalScale: preMaximizeScale,
            wasProportional: useProportionalFit,
            maximizedFrame: win.frame
        )

        if !useProportionalFit && !isFullDesktop {
            bridge.sendResizeWindow(
                windowID: currentWindowID,
                width: Float(targetFrame.width),
                height: Float(targetFrame.height)
            )
            scheduleAspectSettleFallback(centerInVisibleFrame: true)
        }
        repositionDetachedBar()
        onWindowMovedByUser?()
    }

    func configureFloatingPopover(isFloating: Bool, isOverlayPreview: Bool) {
        self.isFloatingPopover = isFloating
        self.isOverlayPreview = isOverlayPreview
        interactiveView.isFloatingPopover = isFloating
        guard let win = window else { return }
        if let proxyWin = win as? RemoteProxyNSWindow {
            proxyWin.isFloatingPopover = isFloating
        }
        win.hidesOnDeactivate = isFloating
        if isFloating {
            capsuleMaximizeSnapshot = nil
            teardownDetachedBar()
            // Secondary hover preview popovers (e.g. WeChat sticker hover preview above the emoji picker)
            // sit at `.popUpMenu` level (above `.floating`) and ignore local mouse events so hovering inside
            // the emoji picker underneath is never interrupted.
            win.level = isOverlayPreview ? .popUpMenu : .floating
            win.ignoresMouseEvents = isOverlayPreview
            if win.isKeyWindow {
                win.resignKey()
            }
        } else {
            win.level = .normal
            win.ignoresMouseEvents = false
        }
    }

    private static func clampedPopoverFrame(
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        height: CGFloat,
        parentFrame: NSRect,
        fallbackScreen: NSScreen?
    ) -> NSRect {
        let anchorCenter = NSPoint(x: parentFrame.midX, y: parentFrame.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorCenter) })
            ?? fallbackScreen
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else {
            return NSRect(x: x, y: y, width: width, height: height)
        }
        let w = min(width, max(50, visible.width - 12))
        let h = min(height, max(50, visible.height - 12))
        let cx = min(max(x, visible.minX + 6), max(visible.minX + 6, visible.maxX - w - 6))
        let cy = min(max(y, visible.minY + 6), max(visible.minY + 6, visible.maxY - h - 6))
        return NSRect(x: cx, y: cy, width: w, height: h)
    }

    func updatePopoverPlacement(parentFrame: NSRect, relX: CGFloat, relY: CGFloat, fallbackSize: CGSize) {
        popoverPlacement = (parentFrame, relX, relY, fallbackSize)
        guard isFloatingPopover, let win = window else { return }
        let targetW = hasAutoSized ? interactiveView.remoteLogicalSize.width : max(50, fallbackSize.width)
        let targetH = hasAutoSized ? interactiveView.remoteLogicalSize.height : max(50, fallbackSize.height)
        let x = parentFrame.minX + relX
        let y = parentFrame.maxY - relY - targetH
        let newFrame = Self.clampedPopoverFrame(
            x: x,
            y: y,
            width: targetW,
            height: targetH,
            parentFrame: parentFrame,
            fallbackScreen: win.screen
        )
        if abs(win.frame.minX - newFrame.minX) > 0.5 ||
           abs(win.frame.minY - newFrame.minY) > 0.5 ||
           abs(win.frame.width - newFrame.width) > 0.5 ||
           abs(win.frame.height - newFrame.height) > 0.5 {
            win.setFrame(newFrame, display: true)
        }
        if isOverlayPreview && hasAutoSized && NSApp.isActive {
            win.orderFront(nil)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func completeDeferredAutoSizeIfNeeded() {
        guard hasKnownTopologySpec, !hasAutoSized,
              let px = lastReceivedPixelSize, currentWindowID != 0 else {
            return
        }
        syncRemoteFrameSize(windowID: currentWindowID, width: px.width, height: px.height)
    }

    func syncRemoteFrameSize(windowID: UInt32, width: UInt16, height: UInt16) {
        let windowIDChanged = currentWindowID != windowID
        currentWindowID = windowID
        interactiveView.remoteWindowID = windowID
        detachedBarView?.setFullDesktopMode(windowID == MultiWindowCaptureManager.fullDesktopWindowID)
        if windowIDChanged {
            proportionalScaleFactor = nil
            capsuleMaximizeSnapshot = nil
            remoteSizeOscillationGuard.reset()
            interactiveView.hideScaleBadgeImmediately()
            syncSystemShortcutTapState()
        }
        lastReceivedPixelSize = (width, height)
        let logicalW = max(50, CGFloat(width) / 2.0)
        let logicalH = max(50, CGFloat(height) / 2.0)
        let sizeChanged = abs(interactiveView.remoteLogicalSize.width - logicalW) > 2 ||
                          abs(interactiveView.remoteLogicalSize.height - logicalH) > 2
        interactiveView.remoteLogicalSize = CGSize(width: logicalW, height: logicalH)
        guard hasKnownTopologySpec else { return }

        let now = CFAbsoluteTimeGetCurrent()
        let recentlyResizedByUser = isLiveResizing ||
            isApplyingProgrammaticFrame ||
            nonLiveResizeTask != nil ||
            (now - lastUserResizeEndedAt < 1.0)
        if (!hasAutoSized || (sizeChanged && !recentlyResizedByUser)), let win = window {
            let wasFirstAutoSize = !hasAutoSized
            if !wasFirstAutoSize && !isFloatingPopover {
                guard remoteSizeOscillationGuard.shouldApply(
                    size: CGSize(width: logicalW, height: logicalH),
                    now: now
                ) else {
                    return
                }
            }
            hasAutoSized = true
            let activeScale = (!isFloatingPopover && !wasFirstAutoSize) ? (proportionalScaleFactor ?? 1.0) : 1.0
            let targetSize = CGSize(width: round(logicalW * activeScale), height: round(logicalH * activeScale))
            withProgrammaticFrame {
                if isFloatingPopover, let placement = popoverPlacement {
                    let x = placement.parentFrame.minX + placement.relX
                    let y = placement.parentFrame.maxY - placement.relY - targetSize.height
                    let clamped = Self.clampedPopoverFrame(
                        x: x,
                        y: y,
                        width: targetSize.width,
                        height: targetSize.height,
                        parentFrame: placement.parentFrame,
                        fallbackScreen: win.screen
                    )
                    win.setFrame(clamped, display: true)
                } else {
                    let isCapsuleMaximized = capsuleMaximizeSnapshot != nil
                    let visible = (win.screen ?? NSScreen.main)?.visibleFrame
                    let bounds = visible.map { isCapsuleMaximized ? effectiveMaximizeBounds(in: $0) : $0 }
                    if let targetFrame = ProxyWindowResizePolicy.computeRemoteSyncFrame(
                        currentFrame: win.frame,
                        targetSize: targetSize,
                        visibleFrame: bounds,
                        isFirstAutoSize: wasFirstAutoSize,
                        isCapsuleMaximized: isCapsuleMaximized
                    ) {
                        win.setFrame(targetFrame, display: true)
                        if isCapsuleMaximized {
                            capsuleMaximizeSnapshot?.maximizedFrame = win.frame
                        }
                    }
                }
            }
            if isFloatingPopover {
                // Floating popovers (e.g. WeChat inline sticker suggestions, emoji picker, hover previews,
                // context menus) must NEVER become Key Window or steal focus from the parent window, otherwise
                // macOS deactivates NSTextInputContext and aborts in-progress Chinese IME pinyin composition.
                if NSApp.isActive {
                    win.orderFront(nil)
                }
            } else if wasFirstAutoSize {
                if shouldSuppressFocusSteal?() == true {
                    if NSApp.isActive {
                        win.orderFront(nil)
                    }
                } else {
                    MainPanelCoordinator.shared.markRemoteWindowFocusRequested()
                    if let onFirstNormalWindowShown {
                        onFirstNormalWindowShown(windowID)
                    } else if #available(macOS 14.0, *) {
                        NSApp.activate()
                    } else {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    win.makeKeyAndOrderFront(nil)
                    if win.firstResponder !== interactiveView {
                        win.makeFirstResponder(interactiveView)
                    }
                }
            } else if NSApp.isActive {
                if !win.isVisible {
                    win.orderFront(nil)
                }
                if win.isKeyWindow && win.firstResponder !== interactiveView {
                    win.makeFirstResponder(interactiveView)
                }
            }
            if !isFloatingPopover && win.isVisible {
                ensureDetachedBarAttached()
                repositionDetachedBar()
            }
            if wasFirstAutoSize || windowIDChanged {
                armDisplayReadyWatchdog()
            }
        }
    }

    private func isDisplayLayerStillBlank() -> Bool {
        let sbr = renderer.displayLayer.sampleBufferRenderer
        if sbr.status == .failed || sbr.requiresFlushToResumeDecoding {
            return true
        }
        if #available(macOS 14.4, *) {
            return !renderer.displayLayer.isReadyForDisplay
        }
        return false
    }

    private func armDisplayReadyWatchdog() {
        displayReadyWatchdogTask?.cancel()
        displayReadyWatchdogTask = Task { @MainActor [weak self] in
            for delayMs in [350, 500, 800] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard let self, !Task.isCancelled, !self.isClosingProgrammatically,
                      self.currentWindowID != 0,
                      let win = self.window, win.isVisible else {
                    return
                }
                if !self.isDisplayLayerStillBlank() {
                    return
                }
                self.renderer.flushAndRequestKeyframe()
            }
        }
    }

    func presentFrame(_ packet: EncodedVideoPacket) {
        syncRemoteFrameSize(windowID: packet.windowID, width: packet.width, height: packet.height)
        renderer.enqueue(packet: packet)
    }

    func applyCursor(kind: String) {
        interactiveView.applyRemoteCursor(kind: kind)
    }

    func setDebugHUDVisible(_ visible: Bool) {
        interactiveView.setDebugHUDVisible(visible)
    }

    func setSessionLink(_ link: SessionLink?) {
        interactiveView.setSessionLink(link)
    }

    func setAudioMuted(_ muted: Bool) {
        currentAudioMuted = muted
        interactiveView.setAudioMuted(muted)
        detachedBarView?.setAudioMuted(muted)
    }

    func setQualityMode(_ mode: StreamQualityMode) {
        currentQualityMode = mode
        interactiveView.setQualityMode(mode)
        detachedBarView?.setQualityMode(mode)
    }

    func setLanUnlimitedAvailable(_ available: Bool) {
        currentLanUnlimitedAvailable = available
        interactiveView.setLanUnlimitedAvailable(available)
        detachedBarView?.setLanUnlimitedAvailable(available)
    }

    func setRemoteHostOS(_ os: String) {
        let normalized = os.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        currentRemoteHostOS = normalized
        interactiveView.setRemoteHostOS(normalized)
        detachedBarView?.setRemoteHostOS(normalized)
    }

    func setHostScreenPower(_ state: HostScreenPowerSnapshot) {
        currentHostScreenPower = state
        interactiveView.setHostScreenPower(state)
        detachedBarView?.setHostScreenPower(state)
    }

    private func sendWindowsQuickKey(_ action: WindowsQuickKeyAction) {
        let winID = currentWindowID
        guard winID != 0 else { return }
        switch action {
        case .ctrlAltDel:
            // Forward Delete (117) + Ctrl (2) | Alt (4) -> triggers Windows Host Session 0 SendSAS(FALSE)
            bridge.sendKey(windowID: winID, keyCode: 117, isDown: true, isRepeat: false, modifiers: 2 | 4)
            bridge.sendKey(windowID: winID, keyCode: 117, isDown: false, isRepeat: false, modifiers: 2 | 4)
        case .taskManager:
            // Ctrl (2) + Shift (1) + Esc (53)
            bridge.sendKey(windowID: winID, keyCode: 53, isDown: true, isRepeat: false, modifiers: 2 | 1)
            bridge.sendKey(windowID: winID, keyCode: 53, isDown: false, isRepeat: false, modifiers: 2 | 1)
        case .altTab:
            // Alt (4) + Tab (48)
            bridge.sendKey(windowID: winID, keyCode: 48, isDown: true, isRepeat: false, modifiers: 4)
            bridge.sendKey(windowID: winID, keyCode: 48, isDown: false, isRepeat: false, modifiers: 4)
        case .altF4:
            // Alt (4) + F4 (118)
            bridge.sendKey(windowID: winID, keyCode: 118, isDown: true, isRepeat: false, modifiers: 4)
            bridge.sendKey(windowID: winID, keyCode: 118, isDown: false, isRepeat: false, modifiers: 4)
        case .winD:
            // LWin (55) + D (2)
            bridge.sendKey(windowID: winID, keyCode: 55, isDown: true, isRepeat: false, modifiers: 0)
            bridge.sendKey(windowID: winID, keyCode: 2, isDown: true, isRepeat: false, modifiers: 0)
            bridge.sendKey(windowID: winID, keyCode: 2, isDown: false, isRepeat: false, modifiers: 0)
            bridge.sendKey(windowID: winID, keyCode: 55, isDown: false, isRepeat: false, modifiers: 0)
        case .winR:
            // LWin (55) + R (15)
            bridge.sendKey(windowID: winID, keyCode: 55, isDown: true, isRepeat: false, modifiers: 0)
            bridge.sendKey(windowID: winID, keyCode: 15, isDown: true, isRepeat: false, modifiers: 0)
            bridge.sendKey(windowID: winID, keyCode: 15, isDown: false, isRepeat: false, modifiers: 0)
            bridge.sendKey(windowID: winID, keyCode: 55, isDown: false, isRepeat: false, modifiers: 0)
        case .copy:
            // Ctrl (2) + C (8)
            interactiveView.noteRemoteCopyIssued()
            bridge.sendKey(windowID: winID, keyCode: 8, isDown: true, isRepeat: false, modifiers: 2)
            bridge.sendKey(windowID: winID, keyCode: 8, isDown: false, isRepeat: false, modifiers: 2)
        case .paste:
            // Flush local clipboard first (unless a remote copy was just issued and has not arrived locally yet)
            if interactiveView.shouldPushClipboardBeforePaste() {
                onBeforePasteShortcut?()
            }
            bridge.sendKey(windowID: winID, keyCode: 9, isDown: true, isRepeat: false, modifiers: 2)
            bridge.sendKey(windowID: winID, keyCode: 9, isDown: false, isRepeat: false, modifiers: 2)
        }
    }

    func deliverDragOutItems(_ items: [DragOutItemDescriptor]) -> Bool {
        interactiveView.deliverDragOutItems(items)
    }
}

@MainActor
final class ProxyInteractiveView: NSView, @preconcurrency NSTextInputClient, NSDraggingSource {
    private let bridge: any ProxyInputSink
    private let renderer: VideoDisplayRenderer
    private let onDebugLog: ((String) -> Void)?
    var onBeforePasteShortcut: (() -> Void)?
    var onToggleAudioMute: (() -> Void)?
    var onSelectQualityMode: ((StreamQualityMode) -> Void)?
    var onRequestHostScreenOff: ((Bool) -> Void)?
    var onToggleDockBar: (() -> Void)?
    var onToggleShortcutCapture: (() -> Void)?
    var onSendWindowsQuickKey: ((WindowsQuickKeyAction) -> Void)?
    var onTitlebarDoubleClicked: ((Bool) -> Void)?
    var isHoverBarSuppressed: Bool = false {
        didSet {
            if isHoverBarSuppressed {
                setHoverBarVisible(false)
            }
        }
    }
    var remoteWindowID: UInt32 = 0 {
        didSet {
            hoverBar.setFullDesktopMode(remoteWindowID == MultiWindowCaptureManager.fullDesktopWindowID)
        }
    }
    var remoteLogicalSize: CGSize = CGSize(width: 960, height: 680)
    var isFloatingPopover: Bool = false {
        didSet {
            if isFloatingPopover {
                setHoverBarVisible(false)
                debugHUD.isHidden = true
            } else {
                debugHUD.isHidden = !isDebugHUDEnabled
            }
        }
    }
    private var markedTextStorage = NSAttributedString()
    private var markedSelectedRange = NSRange(location: 0, length: 0)
    private var currentRemoteCursor: NSCursor = .arrow
    private var isMouseInside = false
    private var trackingArea: NSTrackingArea?
    private let hoverBar = HoverTitlebarView()
    private let debugHUD = DebugStatsHUDView()
    private let scaleBadge = ScaleHUDView()
    private let dropOverlay = FileDropOverlayView()
    private var scaleBadgeHideTask: Task<Void, Never>?
    private var isDebugHUDEnabled = false
    private var isDebugHUDOnRight = false
    private var currentSessionLink: SessionLink?
    private var lastTelemetry: VideoStreamTelemetry?
    private var lastTelemetryIPCAt: CFAbsoluteTime = 0
    var onTelemetrySnapshot: ((VideoStreamTelemetry) -> Void)?
    private var hudIdleTimer: Timer?
    private var isHoverBarVisible = false
    private var lastHoverSentAt: CFAbsoluteTime = 0
    private var pendingDragOutItems: [DragOutItemDescriptor] = []
    private var activeDraggedOutBlobIDs: [String] = []
    private var lastDragEvent: NSEvent?
    private struct TrackedKeyPress {
        let windowID: UInt32
        let wireKeyCode: UInt32
        let modifiers: UInt32
        let hadCommand: Bool
    }

    private var lastClickWindowPoint: NSPoint?
    private var isLocalLeftMouseDown = false
    private var didStartLocalDragOut = false
    private var activeSentKeys: [UInt16: TrackedKeyPress] = [:]
    private var localKeyUpMonitor: Any?
    private var remoteCopyChangeCount: Int?

    func noteRemoteCopyIssued() {
        remoteCopyChangeCount = NSPasteboard.general.changeCount
    }

    func shouldPushClipboardBeforePaste() -> Bool {
        NSPasteboard.general.changeCount != remoteCopyChangeCount
    }

    init(bridge: any ProxyInputSink, renderer: VideoDisplayRenderer, onDebugLog: ((String) -> Void)? = nil) {
        self.bridge = bridge
        self.renderer = renderer
        self.onDebugLog = onDebugLog
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        renderer.configureOnMainActor()
        layer?.addSublayer(renderer.displayLayer)

        debugHUD.isHidden = true
        addSubview(debugHUD)

        scaleBadge.isHidden = true
        addSubview(scaleBadge)

        dropOverlay.isHidden = true
        addSubview(dropOverlay)
        registerForDraggedTypes([.fileURL])

        renderer.onTelemetryUpdated = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastTelemetry = snapshot
                if self.isDebugHUDEnabled && !self.isFloatingPopover {
                    self.debugHUD.update(with: snapshot, isIdle: false, link: self.currentSessionLink)
                }
                if !self.isFloatingPopover {
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - self.lastTelemetryIPCAt >= 0.75 {
                        self.lastTelemetryIPCAt = now
                        self.onTelemetrySnapshot?(snapshot)
                    }
                }
            }
        }

        hoverBar.alphaValue = 0
        hoverBar.isHidden = true
        hoverBar.onCloseClicked = { [weak self] in
            self?.window?.close()
        }
        hoverBar.onCloseRemoteClicked = { [weak self] in
            guard let self, self.remoteWindowID != 0,
                  self.remoteWindowID != MultiWindowCaptureManager.fullDesktopWindowID else { return }
            // Bit 256 (`0x100`) marks an explicit "Close THIS Window" button click (backward-compatible with `8` = Cmd).
            self.bridge.sendKey(windowID: self.remoteWindowID, keyCode: 13 /* W */, isDown: true, isRepeat: false, modifiers: 8 | 256)
            self.bridge.sendKey(windowID: self.remoteWindowID, keyCode: 13 /* W */, isDown: false, isRepeat: false, modifiers: 8 | 256)
        }
        hoverBar.onMuteClicked = { [weak self] in
            self?.onToggleAudioMute?()
        }
        hoverBar.onSelectQualityMode = { [weak self] mode in
            self?.onSelectQualityMode?(mode)
        }
        hoverBar.onRequestHostScreenOff = { [weak self] screenOff in
            self?.onRequestHostScreenOff?(screenOff)
        }
        hoverBar.onToggleDockClicked = { [weak self] in
            self?.onToggleDockBar?()
        }
        hoverBar.onToggleShortcutCaptureClicked = { [weak self] in
            self?.onToggleShortcutCapture?()
        }
        hoverBar.onSendWindowsQuickKey = { [weak self] action in
            self?.onSendWindowsQuickKey?(action)
        }
        hoverBar.onDoubleClicked = { [weak self] proportional in
            self?.onTitlebarDoubleClicked?(proportional)
        }
        addSubview(hoverBar)
    }

    func updateTitle(_ title: String) {
        hoverBar.setTitle(title)
    }

    func setAudioMuted(_ muted: Bool) {
        hoverBar.setAudioMuted(muted)
    }

    func setQualityMode(_ mode: StreamQualityMode) {
        hoverBar.setQualityMode(mode)
    }

    func setLanUnlimitedAvailable(_ available: Bool) {
        hoverBar.setLanUnlimitedAvailable(available)
    }

    func setRemoteHostOS(_ os: String) {
        hoverBar.setRemoteHostOS(os)
    }

    func setHostScreenPower(_ state: HostScreenPowerSnapshot) {
        hoverBar.setHostScreenPower(state)
    }

    func setSystemShortcutCapture(enabled: Bool, active: Bool, needsPermission: Bool) {
        hoverBar.setSystemShortcutCapture(enabled: enabled, active: active, needsPermission: needsPermission)
    }

    func refreshLocalizedStrings() {
        hoverBar.refreshLocalizedStrings()
        refreshDebugHUDContent()
    }

    func setSessionLink(_ link: SessionLink?) {
        currentSessionLink = link
        if isDebugHUDEnabled && !isFloatingPopover {
            refreshDebugHUDContent()
        }
    }

    private func refreshDebugHUDContent() {
        if let snap = lastTelemetry {
            let isIdle = (CFAbsoluteTimeGetCurrent() - snap.updatedAt) >= 0.65
            debugHUD.update(with: snap, isIdle: isIdle, link: currentSessionLink)
        } else {
            debugHUD.updateWaiting(link: currentSessionLink)
        }
    }

    func setDebugHUDVisible(_ visible: Bool) {
        isDebugHUDEnabled = visible
        let shouldShow = visible && !isFloatingPopover
        if shouldShow {
            isDebugHUDOnRight = false
            debugHUD.frame = debugHUDFrame(onRight: false)
        }
        debugHUD.isHidden = !shouldShow
        scaleBadge.frame = scaleBadgeFrame()
        hudIdleTimer?.invalidate()
        hudIdleTimer = nil
        if shouldShow {
            refreshDebugHUDContent()
            hudIdleTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isDebugHUDEnabled, !self.isFloatingPopover, let snap = self.lastTelemetry else { return }
                    if CFAbsoluteTimeGetCurrent() - snap.updatedAt >= 0.65 {
                        self.debugHUD.update(with: snap, isIdle: true, link: self.currentSessionLink)
                    }
                }
            }
        }
    }

    private func debugHUDFrame(onRight: Bool) -> NSRect {
        let margin: CGFloat = 10
        let hudWidth = min(380, max(200, bounds.width - margin * 2))
        let hudHeight: CGFloat = 78
        let x = onRight ? max(margin, bounds.width - hudWidth - margin) : margin
        return NSRect(x: x, y: margin, width: hudWidth, height: hudHeight)
    }

    private func scaleBadgeFrame() -> NSRect {
        let margin: CGFloat = 10
        let y: CGFloat = (isDebugHUDOnRight && !debugHUD.isHidden) ? (debugHUDFrame(onRight: true).maxY + 6) : margin
        return NSRect(x: max(margin, bounds.width - 76 - margin), y: y, width: 76, height: 26)
    }

    private func updateDebugHUDDodge(for localPoint: NSPoint) {
        guard isDebugHUDEnabled, !isFloatingPopover, !debugHUD.isHidden else { return }
        let pad: CGFloat = 6
        let leftRect = debugHUDFrame(onRight: false).insetBy(dx: -pad, dy: -pad)
        let rightRect = debugHUDFrame(onRight: true).insetBy(dx: -pad, dy: -pad)
        let targetOnRight: Bool
        if !isDebugHUDOnRight {
            guard leftRect.contains(localPoint), !rightRect.contains(localPoint) else { return }
            targetOnRight = true
        } else {
            guard rightRect.contains(localPoint), !leftRect.contains(localPoint) else { return }
            targetOnRight = false
        }
        isDebugHUDOnRight = targetOnRight
        let nextFrame = debugHUDFrame(onRight: targetOnRight)
        let nextScaleFrame = scaleBadgeFrame()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            debugHUD.animator().frame = nextFrame
            scaleBadge.animator().frame = nextScaleFrame
        }
    }

    private func setHoverBarVisible(_ visible: Bool) {
        guard visible != isHoverBarVisible else { return }
        isHoverBarVisible = visible
        if visible {
            hoverBar.isHidden = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                hoverBar.animator().alphaValue = 1.0
            }
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                hoverBar.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, !self.isHoverBarVisible else { return }
                    self.hoverBar.isHidden = true
                }
            })
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            if localKeyUpMonitor == nil {
                // macOS `NSApplication.sendEvent(_:)` swallows `.keyUp` events whenever `.command` (`⌘`) is held down,
                // never delivering them to `NSWindow.sendEvent` or `NSResponder.keyUp(with:)`. Observing `.keyUp` here
                // ensures `⌘A` / `⌘C` / `⌘V` always send the matching `isDown: false` even while `⌘` remains pressed.
                localKeyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
                    guard let self,
                          let win = self.window,
                          (event.window === win || win.isKeyWindow),
                          self.activeSentKeys[event.keyCode] != nil else {
                        return event
                    }
                    self.releaseTrackedKey(rawKeyCode: event.keyCode)
                    return event
                }
            }
        } else {
            if let monitor = localKeyUpMonitor {
                NSEvent.removeMonitor(monitor)
                localKeyUpMonitor = nil
            }
            releaseAllTrackedKeys()
        }
    }

    @discardableResult
    private func releaseTrackedKey(rawKeyCode: UInt16) -> Bool {
        guard let tracked = activeSentKeys.removeValue(forKey: rawKeyCode) else {
            return false
        }
        bridge.sendKey(
            windowID: tracked.windowID,
            keyCode: tracked.wireKeyCode,
            isDown: false,
            isRepeat: false,
            modifiers: tracked.modifiers
        )
        return true
    }

    func releaseAllTrackedKeys() {
        guard !activeSentKeys.isEmpty else { return }
        let keys = Array(activeSentKeys.keys)
        for rawKeyCode in keys {
            releaseTrackedKey(rawKeyCode: rawKeyCode)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func applyRemoteCursor(kind: String) {
        let cursor: NSCursor
        switch kind {
        case "ibeam": cursor = .iBeam
        case "pointing_hand": cursor = .pointingHand
        case "resize_lr": cursor = .resizeLeftRight
        case "resize_ud": cursor = .resizeUpDown
        case "resize_left": cursor = .resizeLeft
        case "resize_right": cursor = .resizeRight
        case "resize_up": cursor = .resizeUp
        case "resize_down": cursor = .resizeDown
        case "open_hand": cursor = .openHand
        case "closed_hand": cursor = .closedHand
        case "crosshair": cursor = .crosshair
        default: cursor = .arrow
        }
        currentRemoteCursor = cursor
        if isMouseInside {
            cursor.set()
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isMouseInside = true
        currentRemoteCursor.set()
        let local = convert(event.locationInWindow, from: nil)
        updateDebugHUDDodge(for: local)
    }

    override func mouseExited(with event: NSEvent) {
        isMouseInside = false
        setHoverBarVisible(false)
        NSCursor.arrow.set()
        if remoteWindowID != 0 {
            bridge.sendMouse(windowID: remoteWindowID, x: 0, y: 0, type: 4, modifiers: 0)
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        if isMouseInside {
            currentRemoteCursor.set()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }
    func showScaleBadge(scale: CGFloat, autoHideAfter delaySec: Double? = nil) {
        scaleBadgeHideTask?.cancel()
        scaleBadgeHideTask = nil
        scaleBadge.update(scale: scale)
        scaleBadge.alphaValue = 1.0
        scaleBadge.isHidden = false
        if let delaySec {
            scaleBadgeHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(Int(delaySec * 1000)))
                guard let self, !Task.isCancelled else { return }
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.2
                    self.scaleBadge.animator().alphaValue = 0.0
                } completionHandler: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.scaleBadge.alphaValue <= 0.01 else { return }
                        self.scaleBadge.isHidden = true
                    }
                }
            }
        }
    }

    func hideScaleBadgeImmediately() {
        scaleBadgeHideTask?.cancel()
        scaleBadgeHideTask = nil
        scaleBadge.isHidden = true
        scaleBadge.alphaValue = 1.0
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let scale = window?.backingScaleFactor, scale > 0 {
            renderer.displayLayer.contentsScale = scale
        }
        renderer.displayLayer.frame = bounds
        CATransaction.commit()

        let barWidth = min(max(396, bounds.width * 0.62), 520)
        let barHeight: CGFloat = 28
        hoverBar.frame = NSRect(
            x: (bounds.width - barWidth) / 2,
            y: bounds.height - barHeight - 6,
            width: barWidth,
            height: barHeight
        )
        debugHUD.frame = debugHUDFrame(onRight: isDebugHUDOnRight)
        scaleBadge.frame = scaleBadgeFrame()
        dropOverlay.frame = bounds
    }

    // MARK: - NSDraggingDestination (Drag-and-Drop Files/Images into Remote Window)

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard !isFloatingPopover, remoteWindowID != 0 else { return [] }
        // Never allow a drag-out initiated from this same proxy window to loop back into itself!
        if (sender.draggingSource as? ProxyInteractiveView) === self {
            return []
        }
        let urls = extractRegularFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        dropOverlay.setCount(urls.count, targetTitle: window?.title)
        dropOverlay.isHidden = false
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        dropOverlay.isHidden = true
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        dropOverlay.isHidden = true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        dropOverlay.isHidden = true
        guard !isFloatingPopover, remoteWindowID != 0 else { return false }
        if (sender.draggingSource as? ProxyInteractiveView) === self {
            return false
        }
        let urls = extractRegularFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }

        let loc = convert(sender.draggingLocation, from: nil)
        let normX = bounds.width > 0 ? (loc.x / bounds.width) : 0.5
        let normY = bounds.height > 0 ? (1.0 - (loc.y / bounds.height)) : 0.5
        let rx = Float(normX * remoteLogicalSize.width)
        let ry = Float(normY * remoteLogicalSize.height)

        let maxBytes: Int64 = 512 * 1024 * 1024
        var sentCount = 0
        for url in urls {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            if size > maxBytes {
                onDebugLog?(L10n.f("log.proxy_skip_large_file", url.lastPathComponent))
                continue
            }
            bridge.sendFileBlob(windowID: remoteWindowID, x: rx, y: ry, fileURL: url)
            sentCount += 1
        }
        if sentCount > 0 {
            onDebugLog?(L10n.f("log.proxy_sending_files", sentCount))
            return true
        }
        return false
    }

    private func extractRegularFileURLs(from pb: NSPasteboard) -> [URL] {
        guard let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] else {
            return []
        }
        let fm = FileManager.default
        return urls.filter { url in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
    }

    private func remotePoint(from event: NSEvent) -> (Float, Float) {
        let local = convert(event.locationInWindow, from: nil)
        guard bounds.width > 0, bounds.height > 0 else { return (0, 0) }
        // AppKit origin is bottom-left; macOS CGEvent / SCWindow origin is top-left.
        // Clamp to [0, 1] so dragging past the Client proxy window edge never leaks onto the Host's own desktop!
        let normX = min(max(local.x / bounds.width, 0.0), 1.0)
        let normY = min(max(1.0 - (local.y / bounds.height), 0.0), 1.0)
        return (Float(normX * remoteLogicalSize.width), Float(normY * remoteLogicalSize.height))
    }

    private func modifierMask(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.shift) { mask |= 1 }
        if flags.contains(.control) { mask |= 2 }
        if flags.contains(.option) { mask |= 4 }
        if flags.contains(.command) { mask |= 8 }
        return mask
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let nearTop = !isFloatingPopover && !isHoverBarSuppressed && (bounds.height - local.y) <= 34
        setHoverBarVisible(nearTop)
        updateDebugHUDDodge(for: local)
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastHoverSentAt >= 0.032 else { return }
        lastHoverSentAt = now
        let (x, y) = remotePoint(from: event)
        bridge.sendMouse(windowID: remoteWindowID, x: x, y: y, type: 0, modifiers: modifierMask(event.modifierFlags))
    }

    override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        lastClickWindowPoint = event.locationInWindow
        isLocalLeftMouseDown = true
        didStartLocalDragOut = false
        pendingDragOutItems.removeAll()
        activeDraggedOutBlobIDs.removeAll()
        lastDragEvent = event
        let (x, y) = remotePoint(from: event)
        onDebugLog?(L10n.f("log.proxy_sent_click", x, y, remoteWindowID))
        bridge.sendMouse(windowID: remoteWindowID, x: x, y: y, type: 1, button: 0, clickCount: UInt32(event.clickCount), modifiers: modifierMask(event.modifierFlags))
    }

    override func mouseUp(with event: NSEvent) {
        isLocalLeftMouseDown = false
        lastDragEvent = nil
        if didStartLocalDragOut {
            didStartLocalDragOut = false
            pendingDragOutItems.removeAll()
            return
        }
        if !pendingDragOutItems.isEmpty {
            let unclaimed = pendingDragOutItems
            pendingDragOutItems.removeAll()
            for item in unclaimed {
                DragOutTransferCoordinator.shared.abandonUnclaimedDragOut(blobID: item.blobID)
            }
        }
        let (x, y) = remotePoint(from: event)
        bridge.sendMouse(windowID: remoteWindowID, x: x, y: y, type: 2, button: 0, clickCount: UInt32(event.clickCount), modifiers: modifierMask(event.modifierFlags))
    }

    override func mouseDragged(with event: NSEvent) {
        lastDragEvent = event
        if didStartLocalDragOut {
            return
        }
        let local = convert(event.locationInWindow, from: nil)
        updateDebugHUDDodge(for: local)
        // As soon as Host notifies drag-out metadata (or finishes streaming) and cursor reaches the window edge,
        // hand off immediately to a native local macOS NSDraggingSession onto Client Desktop / Finder!
        if !pendingDragOutItems.isEmpty && !bounds.insetBy(dx: 2, dy: 2).contains(local) {
            beginNativeLocalDragOut(with: pendingDragOutItems, event: event)
            return
        }
        let (x, y) = remotePoint(from: event)
        bridge.sendMouse(windowID: remoteWindowID, x: x, y: y, type: 3, button: 0, modifiers: modifierMask(event.modifierFlags))
    }

    /// Receives drag-out file descriptor(s) from Host as soon as the user begins dragging inside the remote window.
    /// Returns `true` if this view accepted the drag-out (either queued while still inside window or started immediately).
    func deliverDragOutItems(_ descriptors: [DragOutItemDescriptor]) -> Bool {
        guard !descriptors.isEmpty, isLocalLeftMouseDown, !didStartLocalDragOut else {
            return false
        }
        for desc in descriptors where !pendingDragOutItems.contains(where: { $0.blobID == desc.blobID }) {
            pendingDragOutItems.append(desc)
        }
        if let ev = lastDragEvent {
            let local = convert(ev.locationInWindow, from: nil)
            if !bounds.insetBy(dx: 2, dy: 2).contains(local) {
                beginNativeLocalDragOut(with: pendingDragOutItems, event: ev)
            }
        }
        return true
    }

    private func beginNativeLocalDragOut(with descriptors: [DragOutItemDescriptor], event: NSEvent) {
        guard !didStartLocalDragOut, !descriptors.isEmpty else { return }
        let localPt = convert(event.locationInWindow, from: nil)
        var dragItems: [NSDraggingItem] = []
        var claimedIDs: [String] = []
        for (idx, desc) in descriptors.enumerated() {
            if let item = DragOutTransferCoordinator.shared.makeDraggingItem(
                for: desc,
                localPoint: localPt,
                offsetIndex: idx
            ) {
                dragItems.append(item)
                claimedIDs.append(desc.blobID)
            }
        }
        guard !dragItems.isEmpty else { return }

        didStartLocalDragOut = true
        activeDraggedOutBlobIDs = claimedIDs
        pendingDragOutItems.removeAll()

        // Cancel the remote Host-side drag safely: move the remote drag cursor to the non-drop-target top-left
        // titlebar corner `(12, 12)` and send Esc BEFORE releasing `leftMouseUp` 45ms later, so WeChat never
        // treats the release as dropping the file back into the active conversation or opening a file preview!
        if remoteWindowID != 0 {
            let winID = remoteWindowID
            let b = bridge
            b.sendMouse(windowID: winID, x: 12, y: 12, type: 3, button: 0, modifiers: 0)
            b.sendKey(windowID: winID, keyCode: 53 /* Esc */, isDown: true, isRepeat: false, modifiers: 0)
            b.sendKey(windowID: winID, keyCode: 53 /* Esc */, isDown: false, isRepeat: false, modifiers: 0)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(45))
                b.sendKey(windowID: winID, keyCode: 53 /* Esc */, isDown: true, isRepeat: false, modifiers: 0)
                b.sendKey(windowID: winID, keyCode: 53 /* Esc */, isDown: false, isRepeat: false, modifiers: 0)
                b.sendMouse(windowID: winID, x: 12, y: 12, type: 2, button: 0, clickCount: 0, modifiers: 0)
            }
        }

        onDebugLog?(L10n.f("log.proxy_dragout_ready", dragItems.count))
        let session = beginDraggingSession(with: dragItems, event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = false
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        return .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        // AppKit consumes the final mouseUp inside NSDraggingSession, so reset drag state cleanly here!
        let finishedIDs = activeDraggedOutBlobIDs
        activeDraggedOutBlobIDs.removeAll()
        isLocalLeftMouseDown = false
        didStartLocalDragOut = false
        lastDragEvent = nil
        pendingDragOutItems.removeAll()
        DragOutTransferCoordinator.shared.noteDraggingSessionEnded(blobIDs: finishedIDs, operation: operation)
    }

    override func rightMouseDown(with event: NSEvent) {
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        let (x, y) = remotePoint(from: event)
        bridge.sendMouse(windowID: remoteWindowID, x: x, y: y, type: 1, button: 1, clickCount: UInt32(event.clickCount), modifiers: modifierMask(event.modifierFlags))
    }

    override func rightMouseUp(with event: NSEvent) {
        let (x, y) = remotePoint(from: event)
        bridge.sendMouse(windowID: remoteWindowID, x: x, y: y, type: 2, button: 1, clickCount: UInt32(event.clickCount), modifiers: modifierMask(event.modifierFlags))
    }

    override func rightMouseDragged(with event: NSEvent) {
        updateDebugHUDDodge(for: convert(event.locationInWindow, from: nil))
        let (x, y) = remotePoint(from: event)
        bridge.sendMouse(windowID: remoteWindowID, x: x, y: y, type: 3, button: 1, modifiers: modifierMask(event.modifierFlags))
    }

    override func otherMouseDown(with event: NSEvent) {
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        let (x, y) = remotePoint(from: event)
        bridge.sendMouse(windowID: remoteWindowID, x: x, y: y, type: 1, button: 2, clickCount: UInt32(event.clickCount), modifiers: modifierMask(event.modifierFlags))
    }

    override func otherMouseUp(with event: NSEvent) {
        let (x, y) = remotePoint(from: event)
        bridge.sendMouse(windowID: remoteWindowID, x: x, y: y, type: 2, button: 2, clickCount: UInt32(event.clickCount), modifiers: modifierMask(event.modifierFlags))
    }

    override func otherMouseDragged(with event: NSEvent) {
        updateDebugHUDDodge(for: convert(event.locationInWindow, from: nil))
        let (x, y) = remotePoint(from: event)
        bridge.sendMouse(windowID: remoteWindowID, x: x, y: y, type: 3, button: 2, modifiers: modifierMask(event.modifierFlags))
    }

    override func scrollWheel(with event: NSEvent) {
        let (x, y) = remotePoint(from: event)
        bridge.sendScroll(
            windowID: remoteWindowID,
            x: x,
            y: y,
            deltaX: Float(event.scrollingDeltaX),
            deltaY: Float(event.scrollingDeltaY),
            isContinuous: event.hasPreciseScrollingDeltas,
            modifiers: modifierMask(event.modifierFlags)
        )
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Intercept `⌘W` / `⇧⌘W` BEFORE AppKit's Menu Bar `File -> Close` calls `NSWindow.performClose(_:)`,
        // which would otherwise close ONLY the local proxy window (`stop_session` -> Host `suppressedWindows`)
        // while leaving singleton remote child windows (like WeChat Image Viewer / Built-in Browser) open & suppressed!
        if event.type == .keyDown, remoteWindowID != 0 {
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if (mods == .command || mods == [.command, .shift]) && event.keyCode == 13 /* W */ {
                let mask = modifierMask(mods)
                bridge.sendKey(windowID: remoteWindowID, keyCode: 13, isDown: true, isRepeat: event.isARepeat, modifiers: mask)
                bridge.sendKey(windowID: remoteWindowID, keyCode: 13, isDown: false, isRepeat: false, modifiers: mask)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Normalizes macOS hardware keyCodes to OpenUU's canonical cross-platform wire keyCodes:
    /// - Numeric keypad Enter (`76`) -> Return (`36`) so Enter, Shift+Enter, and Cmd/Ctrl+Enter work identically everywhere.
    /// - When Cmd/Ctrl is held (`isShortcut`), numeric keypad digits & operators (`+`, `-`, `=`, `/`, `0..9`) map to
    ///   their main-keyboard equivalents so `⌘+`/`⌘-`/`⌘0` zoom and `⌘1..9` tab switching work in browsers/IDEs/WeChat.
    private static func normalizedRemoteKeyCode(for rawKeyCode: UInt16, isShortcut: Bool) -> UInt32 {
        if rawKeyCode == 76 /* kVK_ANSI_KeypadEnter */ {
            return 36 /* kVK_Return */
        }
        if isShortcut {
            switch rawKeyCode {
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
        return UInt32(rawKeyCode)
    }

    private static let nonTextControlKeyCodes: Set<UInt16> = [
        36,  // Return
        76,  // Keypad Enter
        71,  // Keypad Clear / NumLock
        48,  // Tab
        51,  // Delete (Backspace)
        117, // Forward Delete
        53,  // Escape
        123, 124, 125, 126, // Left, Right, Down, Up
        115, 119, 116, 121, // Home, End, PageUp, PageDown
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, // F1..F12
        105, 107, 113, 106, 64, 79, 80 // F13..F19 (Extended Keyboard)
    ]

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags
        // Shortcuts (Cmd/Ctrl) and control keys bypass IME and go straight as KeyEvents.
        let isShortcut = mods.contains(.command) || mods.contains(.control)
        let isControlKey = Self.nonTextControlKeyCodes.contains(event.keyCode)
        if isShortcut || (isControlKey && !hasMarkedText()) {
            let wireKey = Self.normalizedRemoteKeyCode(for: event.keyCode, isShortcut: isShortcut)
            if !event.isARepeat && isShortcut && (wireKey == 8 /* C */ || wireKey == 7 /* X */) {
                noteRemoteCopyIssued()
            }
            // Flush local clipboard BEFORE forwarding Cmd+V / Ctrl+V unless a remote copy is still in flight.
            if !event.isARepeat && isShortcut && wireKey == 9 /* V */ && shouldPushClipboardBeforePaste() {
                onBeforePasteShortcut?()
            }
            let mask = modifierMask(mods)
            if let prev = activeSentKeys[event.keyCode],
               !event.isARepeat,
               (prev.windowID != remoteWindowID || prev.wireKeyCode != wireKey || prev.modifiers != mask) {
                releaseTrackedKey(rawKeyCode: event.keyCode)
            }
            activeSentKeys[event.keyCode] = TrackedKeyPress(
                windowID: remoteWindowID,
                wireKeyCode: wireKey,
                modifiers: mask,
                hadCommand: mods.contains(.command)
            )
            bridge.sendKey(
                windowID: remoteWindowID,
                keyCode: wireKey,
                isDown: true,
                isRepeat: event.isARepeat,
                modifiers: mask
            )
            return
        }
        // Route normal typing through macOS local Chinese/English IME!
        interpretKeyEvents([event])
    }

    override func keyUp(with event: NSEvent) {
        // Always replay the exact `(windowID, wireKeyCode, modifiers)` sent on `keyDown`, even if the user
        // released `⌘` / `⌃` a few milliseconds BEFORE releasing the letter key (e.g. `⌘A` -> lift `⌘` -> lift `A`).
        if releaseTrackedKey(rawKeyCode: event.keyCode) {
            return
        }
        let mods = event.modifierFlags
        let isShortcut = mods.contains(.command) || mods.contains(.control)
        let isControlKey = Self.nonTextControlKeyCodes.contains(event.keyCode)
        if isShortcut || isControlKey {
            bridge.sendKey(
                windowID: remoteWindowID,
                keyCode: Self.normalizedRemoteKeyCode(for: event.keyCode, isShortcut: isShortcut),
                isDown: false,
                isRepeat: false,
                modifiers: modifierMask(mods)
            )
        }
    }

    override func flagsChanged(with event: NSEvent) {
        if !event.modifierFlags.contains(.command) && !activeSentKeys.isEmpty {
            let cmdKeys = activeSentKeys.compactMap { $0.value.hadCommand ? $0.key : nil }
            for rawKeyCode in cmdKeys {
                releaseTrackedKey(rawKeyCode: rawKeyCode)
            }
        }
        super.flagsChanged(with: event)
    }

    override func doCommand(by selector: Selector) {
        // Fallback safety net if AppKit's key-binding / IME system dispatches a newline command instead of insertText,
        // and suppress default NSResponder unhandled-command beep.
        guard !hasMarkedText(), remoteWindowID != 0 else { return }
        if selector == #selector(NSResponder.insertNewline(_:)) ||
           selector == #selector(NSResponder.insertLineBreak(_:)) ||
           selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
            let mods = NSApp.currentEvent.map { modifierMask($0.modifierFlags) } ?? 0
            bridge.sendKey(windowID: remoteWindowID, keyCode: 36, isDown: true, isRepeat: false, modifiers: mods)
            bridge.sendKey(windowID: remoteWindowID, keyCode: 36, isDown: false, isRepeat: false, modifiers: mods)
        }
    }

    // MARK: - NSTextInputClient (Native Local Chinese IME & Voice Dictation Support)

    private func commitRemoteText(_ text: String) {
        guard !text.isEmpty, remoteWindowID != 0 else { return }
        bridge.sendTextCommit(windowID: remoteWindowID, text: text)
    }

    override func insertText(_ insertString: Any) {
        insertText(insertString, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        markedTextStorage = NSAttributedString()
        markedSelectedRange = NSRange(location: 0, length: 0)
        let text: String
        if let str = string as? String {
            text = str
        } else if let attr = string as? NSAttributedString {
            text = attr.string
        } else {
            return
        }
        commitRemoteText(text)
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let attr = string as? NSAttributedString {
            markedTextStorage = attr
        } else if let str = string as? String {
            markedTextStorage = NSAttributedString(string: str)
        } else {
            markedTextStorage = NSAttributedString()
        }
        let len = markedTextStorage.length
        let loc = min(max(0, selectedRange.location), len)
        let clampedLen = min(max(0, selectedRange.length), len - loc)
        markedSelectedRange = NSRange(location: loc, length: clampedLen)
    }

    func unmarkText() {
        // macOS native Dictation and many voice IMEs stream text via `setMarkedText` and finalize by calling
        // `unmarkText()` without a follow-up `insertText`. Commit any remaining marked text before clearing it.
        // (Normal Pinyin commits clear `markedTextStorage` in `insertText`, and Esc-cancel clears it via `setMarkedText("")`.)
        let pending = markedTextStorage.string
        markedTextStorage = NSAttributedString()
        markedSelectedRange = NSRange(location: 0, length: 0)
        if !pending.isEmpty {
            commitRemoteText(pending)
        }
    }

    func selectedRange() -> NSRange {
        markedTextStorage.length > 0 ? markedSelectedRange : NSRange(location: 0, length: 0)
    }

    func markedRange() -> NSRange {
        markedTextStorage.length > 0 ? NSRange(location: 0, length: markedTextStorage.length) : NSRange(location: NSNotFound, length: 0)
    }

    func hasMarkedText() -> Bool { markedTextStorage.length > 0 }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        let len = markedTextStorage.length
        guard len > 0, range.location != NSNotFound else {
            actualRange?.pointee = NSRange(location: NSNotFound, length: 0)
            return nil
        }
        let full = NSRange(location: 0, length: len)
        let clipped = NSIntersectionRange(range, full)
        actualRange?.pointee = clipped
        guard clipped.length > 0 else { return nil }
        return markedTextStorage.attributedSubstring(from: clipped)
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle, .markedClauseSegment, .glyphInfo, .textAlternatives]
    }

    // MARK: - Accessibility Text-Input Semantics (Third-Party Voice Input Tools)

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityValue() -> Any? { markedTextStorage.string }
    override func accessibilitySelectedText() -> String? { "" }
    override func accessibilitySelectedTextRange() -> NSRange { selectedRange() }
    override func accessibilityNumberOfCharacters() -> Int { markedTextStorage.length }

    override func setAccessibilitySelectedText(_ accessibilitySelectedText: String?) {
        guard let text = accessibilitySelectedText, !text.isEmpty else { return }
        markedTextStorage = NSAttributedString()
        markedSelectedRange = NSRange(location: 0, length: 0)
        commitRemoteText(text)
    }

    override func setAccessibilityValue(_ accessibilityValue: Any?) {
        guard let text = accessibilityValue as? String, !text.isEmpty else { return }
        markedTextStorage = NSAttributedString()
        markedSelectedRange = NSRange(location: 0, length: 0)
        commitRemoteText(text)
    }
    /// Hides macOS 14+ (`Sonoma`/`Sequoia`/`Tahoe`) `CursorUIViewService`'s round floating input-source / CapsLock
    /// pill (`中`/`A`/`⇪`) over remote windows while keeping the normal Chinese Pinyin candidate bar intact.
    func preferredTextAccessoryPlacement() -> NSTextCursorAccessoryPlacement { .invisible }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let win = window else { return .zero }
        if let clickPt = lastClickWindowPoint {
            let screenPt = win.convertPoint(toScreen: clickPt)
            let rect = NSRect(x: screenPt.x, y: max(win.frame.minY + 8, screenPt.y - 18), width: 1, height: 18)
            if !rect.intersection(win.frame).isEmpty {
                return rect
            }
        }
        let mouseScreen = NSEvent.mouseLocation
        return NSRect(x: mouseScreen.x, y: mouseScreen.y, width: 1, height: 18).intersection(win.frame).isEmpty
            ? NSRect(x: win.frame.midX, y: win.frame.minY + 40, width: 1, height: 18)
            : NSRect(x: mouseScreen.x, y: mouseScreen.y, width: 1, height: 18)
    }
    func characterIndex(for point: NSPoint) -> Int { 0 }
}

/// Translucent floating titlebar capsule that appears only when hovering the top edge of a proxy window.
/// Dragging anywhere on the pill moves the window; includes buttons to close the remote window (Cmd+W) or close the local proxy window.
@MainActor
private final class HoverTitlebarView: NSVisualEffectView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeRemoteButton = NSButton()
    private let windowsKeysButton = NSButton()
    private let shortcutCaptureButton = NSButton()
    private let dockToggleButton = NSButton()
    private let qualityButton = NSButton()
    private let hostScreenButton = NSButton()
    private let muteButton = NSButton()
    private let closeButton = NSButton()
    weak var dragTargetWindow: NSWindow?
    var onCloseClicked: (() -> Void)?
    var onCloseRemoteClicked: (() -> Void)?
    var onMuteClicked: (() -> Void)?
    var onSelectQualityMode: ((StreamQualityMode) -> Void)?
    var onRequestHostScreenOff: ((Bool) -> Void)?
    var onToggleDockClicked: (() -> Void)?
    var onToggleShortcutCaptureClicked: (() -> Void)?
    var onSendWindowsQuickKey: ((WindowsQuickKeyAction) -> Void)?
    var onDoubleClicked: ((Bool) -> Void)?

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        titleLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.alignment = .center
        addSubview(titleLabel)

        closeRemoteButton.bezelStyle = .inline
        closeRemoteButton.isBordered = false
        closeRemoteButton.imagePosition = .imageLeading
        closeRemoteButton.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        closeRemoteButton.contentTintColor = .systemRed
        closeRemoteButton.refusesFirstResponder = true
        closeRemoteButton.target = self
        closeRemoteButton.action = #selector(handleCloseRemote)
        addSubview(closeRemoteButton)

        windowsKeysButton.bezelStyle = .inline
        windowsKeysButton.isBordered = false
        windowsKeysButton.imagePosition = .imageLeading
        windowsKeysButton.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        windowsKeysButton.contentTintColor = .labelColor
        windowsKeysButton.wantsLayer = true
        windowsKeysButton.layer?.cornerRadius = 7
        windowsKeysButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.11).cgColor
        windowsKeysButton.layer?.borderWidth = 0.5
        windowsKeysButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        windowsKeysButton.refusesFirstResponder = true
        windowsKeysButton.isHidden = true
        windowsKeysButton.target = self
        windowsKeysButton.action = #selector(handleWindowsKeysMenu)
        addSubview(windowsKeysButton)

        shortcutCaptureButton.bezelStyle = .inline
        shortcutCaptureButton.isBordered = false
        shortcutCaptureButton.title = ""
        shortcutCaptureButton.imagePosition = .imageOnly
        shortcutCaptureButton.contentTintColor = .secondaryLabelColor
        shortcutCaptureButton.refusesFirstResponder = true
        shortcutCaptureButton.isHidden = true
        shortcutCaptureButton.target = self
        shortcutCaptureButton.action = #selector(handleToggleShortcutCapture)
        addSubview(shortcutCaptureButton)

        dockToggleButton.bezelStyle = .inline
        dockToggleButton.isBordered = false
        dockToggleButton.title = ""
        dockToggleButton.imagePosition = .imageOnly
        dockToggleButton.contentTintColor = .secondaryLabelColor
        dockToggleButton.refusesFirstResponder = true
        dockToggleButton.target = self
        dockToggleButton.action = #selector(handleToggleDock)
        addSubview(dockToggleButton)

        qualityButton.bezelStyle = .inline
        qualityButton.isBordered = false
        qualityButton.imagePosition = .imageLeading
        qualityButton.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        qualityButton.contentTintColor = .labelColor
        qualityButton.wantsLayer = true
        qualityButton.layer?.cornerRadius = 7
        qualityButton.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        qualityButton.layer?.borderWidth = 0.5
        qualityButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        qualityButton.refusesFirstResponder = true
        qualityButton.target = self
        qualityButton.action = #selector(handleQualityMenu)
        addSubview(qualityButton)

        hostScreenButton.bezelStyle = .inline
        hostScreenButton.isBordered = false
        hostScreenButton.title = ""
        hostScreenButton.imagePosition = .imageOnly
        hostScreenButton.contentTintColor = .secondaryLabelColor
        hostScreenButton.refusesFirstResponder = true
        hostScreenButton.isHidden = true
        hostScreenButton.target = self
        hostScreenButton.action = #selector(handleHostScreenClicked)
        addSubview(hostScreenButton)

        muteButton.bezelStyle = .inline
        muteButton.isBordered = false
        muteButton.title = ""
        muteButton.imagePosition = .imageOnly
        muteButton.contentTintColor = .systemGreen
        muteButton.refusesFirstResponder = true
        muteButton.target = self
        muteButton.action = #selector(handleMute)
        addSubview(muteButton)

        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.imagePosition = .imageLeading
        closeButton.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.refusesFirstResponder = true
        closeButton.target = self
        closeButton.action = #selector(handleClose)
        addSubview(closeButton)

        refreshLocalizedStrings()
    }

    private var currentMuted = false
    private var currentQualityMode: StreamQualityMode = .auto
    private var lanUnlimitedAvailable = false
    private var currentIsDesktop = false
    private var currentRemoteHostOS = ""
    private var currentHostScreenPower = HostScreenPowerSnapshot()
    private var currentDetached = false
    private var currentShortcutEnabled = true
    private var currentShortcutActive = false
    private var currentShortcutNeedsPerm = false

    func refreshLocalizedStrings() {
        closeRemoteButton.title = L10n.t("proxy.close_remote")
        closeRemoteButton.image = NSImage(systemSymbolName: "rectangle.badge.xmark", accessibilityDescription: L10n.t("proxy.close_remote_a11y"))
        closeRemoteButton.toolTip = L10n.t("proxy.close_remote_tip")
        let keysCfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        windowsKeysButton.title = " " + L10n.t("proxy.win_keys_btn") + " ▾"
        windowsKeysButton.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: L10n.t("proxy.win_keys_a11y"))?.withSymbolConfiguration(keysCfg)
        windowsKeysButton.toolTip = L10n.t("proxy.win_keys_tip")
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: L10n.t("proxy.close_stream_a11y"))
        setDetached(currentDetached)
        setAudioMuted(currentMuted)
        setQualityMode(currentQualityMode)
        setHostScreenPower(currentHostScreenPower)
        setFullDesktopMode(currentIsDesktop)
        setSystemShortcutCapture(enabled: currentShortcutEnabled, active: currentShortcutActive, needsPermission: currentShortcutNeedsPerm)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setTitle(_ title: String) {
        titleLabel.stringValue = title
    }

    func setDetached(_ detached: Bool) {
        currentDetached = detached
        blendingMode = detached ? .behindWindow : .withinWindow
        let symName = detached ? "chevron.down.2" : "chevron.up.2"
        let a11y = detached ? L10n.t("proxy.dock_bar_inside_a11y") : L10n.t("proxy.dock_bar_above_a11y")
        let cfg = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
        dockToggleButton.image = NSImage(systemSymbolName: symName, accessibilityDescription: a11y)?.withSymbolConfiguration(cfg)
        dockToggleButton.contentTintColor = detached ? .controlAccentColor : .secondaryLabelColor
        dockToggleButton.toolTip = detached ? L10n.t("proxy.dock_bar_inside_tip") : L10n.t("proxy.dock_bar_above_tip")
    }

    func setAudioMuted(_ muted: Bool) {
        currentMuted = muted
        muteButton.image = NSImage(
            systemSymbolName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
            accessibilityDescription: muted ? L10n.t("proxy.audio_unmute_a11y") : L10n.t("proxy.audio_mute_a11y")
        )
        muteButton.contentTintColor = muted ? .secondaryLabelColor : .systemGreen
        muteButton.toolTip = muted ? L10n.t("proxy.audio_off_tip") : L10n.t("proxy.audio_on_tip")
    }

    func setQualityMode(_ mode: StreamQualityMode) {
        currentQualityMode = mode
        let cfg = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        qualityButton.image = NSImage(
            systemSymbolName: "slider.horizontal.3",
            accessibilityDescription: L10n.t("proxy.quality_btn_a11y")
        )?.withSymbolConfiguration(cfg)
        qualityButton.title = " " + mode.shortLabel + " ▾"
        qualityButton.contentTintColor = (mode == .high || mode == .locked || mode == .lanUnlimited) ? .controlAccentColor : .labelColor
        qualityButton.toolTip = L10n.f("proxy.quality_btn_tip", mode.shortLabel, mode.detailLabel)
        needsLayout = true
    }

    func setLanUnlimitedAvailable(_ available: Bool) {
        lanUnlimitedAvailable = available
    }

    func setSystemShortcutCapture(enabled: Bool, active: Bool, needsPermission: Bool) {
        currentShortcutEnabled = enabled
        currentShortcutActive = active
        currentShortcutNeedsPerm = needsPermission
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        if active {
            shortcutCaptureButton.image = NSImage(systemSymbolName: "command.square.fill", accessibilityDescription: L10n.t("proxy.shortcut_capture_on_a11y"))?.withSymbolConfiguration(cfg)
            shortcutCaptureButton.contentTintColor = .systemGreen
            shortcutCaptureButton.toolTip = L10n.t("proxy.shortcut_capture_on_tip")
        } else if enabled && needsPermission {
            shortcutCaptureButton.image = NSImage(systemSymbolName: "command.square", accessibilityDescription: L10n.t("proxy.shortcut_capture_perm_a11y"))?.withSymbolConfiguration(cfg)
            shortcutCaptureButton.contentTintColor = .systemOrange
            shortcutCaptureButton.toolTip = L10n.t("proxy.shortcut_capture_perm_tip")
        } else {
            shortcutCaptureButton.image = NSImage(systemSymbolName: "command.square", accessibilityDescription: L10n.t("proxy.shortcut_capture_off_a11y"))?.withSymbolConfiguration(cfg)
            shortcutCaptureButton.contentTintColor = .secondaryLabelColor
            shortcutCaptureButton.toolTip = L10n.t("proxy.shortcut_capture_off_tip")
        }
    }

    func setRemoteHostOS(_ os: String) {
        currentRemoteHostOS = os
        windowsKeysButton.isHidden = !(currentIsDesktop && currentRemoteHostOS == "windows")
        updateHostScreenButtonVisuals()
        needsLayout = true
    }

    func setHostScreenPower(_ state: HostScreenPowerSnapshot) {
        currentHostScreenPower = state
        updateHostScreenButtonVisuals()
        needsLayout = true
    }

    private func updateHostScreenButtonVisuals() {
        let show = currentRemoteHostOS == "android" && currentHostScreenPower.supported
        hostScreenButton.isHidden = !show
        guard show else { return }
        let cfg = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        if currentHostScreenPower.screenOffActive {
            hostScreenButton.image = (
                NSImage(systemSymbolName: "iphone.slash", accessibilityDescription: L10n.t("proxy.phone_screen_wake_tip"))
                    ?? NSImage(systemSymbolName: "moon.fill", accessibilityDescription: L10n.t("proxy.phone_screen_wake_tip"))
            )?.withSymbolConfiguration(cfg)
            hostScreenButton.contentTintColor = .systemOrange
            hostScreenButton.alphaValue = 1.0
            hostScreenButton.toolTip = L10n.t("proxy.phone_screen_wake_tip")
        } else if !currentHostScreenPower.physicalLan {
            hostScreenButton.image = (
                NSImage(systemSymbolName: "iphone.slash", accessibilityDescription: L10n.t("proxy.phone_screen_off_lan_only_tip"))
                    ?? NSImage(systemSymbolName: "moon", accessibilityDescription: L10n.t("proxy.phone_screen_off_lan_only_tip"))
            )?.withSymbolConfiguration(cfg)
            hostScreenButton.contentTintColor = .tertiaryLabelColor
            hostScreenButton.alphaValue = 0.65
            hostScreenButton.toolTip = L10n.t("proxy.phone_screen_off_lan_only_tip")
        } else if !currentHostScreenPower.allowedByHost {
            hostScreenButton.image = (
                NSImage(systemSymbolName: "iphone", accessibilityDescription: L10n.t("proxy.phone_screen_off_disabled_host_tip"))
                    ?? NSImage(systemSymbolName: "moon", accessibilityDescription: L10n.t("proxy.phone_screen_off_disabled_host_tip"))
            )?.withSymbolConfiguration(cfg)
            hostScreenButton.contentTintColor = .tertiaryLabelColor
            hostScreenButton.alphaValue = 0.65
            hostScreenButton.toolTip = L10n.t("proxy.phone_screen_off_disabled_host_tip")
        } else {
            hostScreenButton.image = (
                NSImage(systemSymbolName: "iphone", accessibilityDescription: L10n.t("proxy.phone_screen_off_tip"))
                    ?? NSImage(systemSymbolName: "moon", accessibilityDescription: L10n.t("proxy.phone_screen_off_tip"))
            )?.withSymbolConfiguration(cfg)
            hostScreenButton.contentTintColor = .secondaryLabelColor
            hostScreenButton.alphaValue = 1.0
            hostScreenButton.toolTip = L10n.t("proxy.phone_screen_off_tip")
        }
    }

    func setFullDesktopMode(_ isDesktop: Bool) {
        currentIsDesktop = isDesktop
        closeRemoteButton.isHidden = isDesktop
        windowsKeysButton.isHidden = !(isDesktop && currentRemoteHostOS == "windows")
        shortcutCaptureButton.isHidden = !isDesktop
        closeButton.title = isDesktop ? L10n.t("proxy.exit_remote") : L10n.t("proxy.close_stream")
        closeButton.toolTip = isDesktop
            ? L10n.t("proxy.exit_remote_tip")
            : L10n.t("proxy.close_stream_tip")
        closeButton.contentTintColor = isDesktop ? .systemRed : .secondaryLabelColor
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let leftBtnW: CGFloat
        if !closeRemoteButton.isHidden {
            leftBtnW = max(74, ceil(closeRemoteButton.fittingSize.width) + 6)
        } else if !windowsKeysButton.isHidden {
            leftBtnW = max(62, ceil(windowsKeysButton.fittingSize.width) + 12)
        } else {
            leftBtnW = 0
        }
        let shortcutBtnW: CGFloat = shortcutCaptureButton.isHidden ? 0 : 24
        let dockBtnW: CGFloat = 24
        let qualityBtnW: CGFloat = max(56, ceil(qualityButton.fittingSize.width) + 12)
        let hostScreenBtnW: CGFloat = hostScreenButton.isHidden ? 0 : 24
        let muteBtnW: CGFloat = 24
        let rightBtnW: CGFloat = max(64, ceil(closeButton.fittingSize.width) + 6)
        let btnH: CGFloat = 20
        if !closeRemoteButton.isHidden {
            closeRemoteButton.frame = NSRect(x: 8, y: (bounds.height - btnH) / 2, width: leftBtnW, height: btnH)
        } else if !windowsKeysButton.isHidden {
            windowsKeysButton.frame = NSRect(x: 8, y: (bounds.height - btnH) / 2, width: leftBtnW, height: btnH)
        }
        closeButton.frame = NSRect(x: bounds.width - rightBtnW - 8, y: (bounds.height - btnH) / 2, width: rightBtnW, height: btnH)
        muteButton.frame = NSRect(x: closeButton.frame.minX - muteBtnW - 4, y: (bounds.height - btnH) / 2, width: muteBtnW, height: btnH)
        var leftOfAudioX = muteButton.frame.minX
        if !hostScreenButton.isHidden {
            hostScreenButton.frame = NSRect(x: leftOfAudioX - hostScreenBtnW - 2, y: (bounds.height - btnH) / 2, width: hostScreenBtnW, height: btnH)
            leftOfAudioX = hostScreenButton.frame.minX
        }
        qualityButton.frame = NSRect(x: leftOfAudioX - qualityBtnW - 4, y: (bounds.height - btnH) / 2, width: qualityBtnW, height: btnH)
        dockToggleButton.frame = NSRect(x: qualityButton.frame.minX - dockBtnW - 4, y: (bounds.height - btnH) / 2, width: dockBtnW, height: btnH)
        var titleEndX = dockToggleButton.frame.minX - 6
        if !shortcutCaptureButton.isHidden {
            shortcutCaptureButton.frame = NSRect(x: dockToggleButton.frame.minX - shortcutBtnW - 2, y: (bounds.height - btnH) / 2, width: shortcutBtnW, height: btnH)
            titleEndX = shortcutCaptureButton.frame.minX - 6
        }
        let titleStartX = leftBtnW > 0 ? (leftBtnW + 14) : 12
        titleLabel.frame = NSRect(x: titleStartX, y: (bounds.height - 15) / 2, width: max(40, titleEndX - titleStartX), height: 15)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let proportional = flags.contains(.command) || flags.contains(.control)
            onDoubleClicked?(proportional)
            return
        }
        guard let targetWin = dragTargetWindow, targetWin !== self.window else {
            window?.performDrag(with: event)
            return
        }
        let startMouse = NSEvent.mouseLocation
        let startOrigin = targetWin.frame.origin
        self.window?.trackEvents(matching: [.leftMouseDragged, .leftMouseUp], timeout: 60.0, mode: .eventTracking) { trackEvent, stop in
            guard let trackEvent else {
                stop.pointee = true
                return
            }
            if trackEvent.type == .leftMouseUp {
                stop.pointee = true
                return
            }
            let cur = NSEvent.mouseLocation
            if abs(cur.x - startMouse.x) <= 1, abs(cur.y - startMouse.y) <= 1 {
                return
            }
            let newOrigin = NSPoint(
                x: startOrigin.x + (cur.x - startMouse.x),
                y: startOrigin.y + (cur.y - startMouse.y)
            )
            targetWin.setFrameOrigin(newOrigin)
        }
    }

    @objc private func handleClose() {
        onCloseClicked?()
    }

    @objc private func handleCloseRemote() {
        onCloseRemoteClicked?()
    }

    @objc private func handleMute() {
        onMuteClicked?()
    }

    @objc private func handleQualityMenu() {
        let menu = NSMenu()
        for mode in StreamQualityMode.visibleCases(includeLanUnlimited: lanUnlimitedAvailable) {
            let item = NSMenuItem(
                title: "\(mode.shortLabel)  —  \(mode.detailLabel)",
                action: #selector(handleQualityMenuItem(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = Int(mode.rawValue)
            item.state = (mode == currentQualityMode) ? .on : .off
            menu.addItem(item)
        }
        let anchor = NSPoint(x: 0, y: -4)
        menu.popUp(positioning: nil, at: anchor, in: qualityButton)
    }

    @objc private func handleQualityMenuItem(_ sender: NSMenuItem) {
        if let mode = StreamQualityMode(rawValue: UInt32(max(0, sender.tag))) {
            onSelectQualityMode?(mode)
        }
    }

    @objc private func handleHostScreenClicked() {
        if currentHostScreenPower.screenOffActive {
            onRequestHostScreenOff?(false)
            return
        }
        if !currentHostScreenPower.physicalLan || !currentHostScreenPower.allowedByHost {
            let reason = !currentHostScreenPower.physicalLan
                ? L10n.t("proxy.phone_screen_off_lan_only_tip")
                : L10n.t("proxy.phone_screen_off_disabled_host_tip")
            let menu = NSMenu()
            let item = NSMenuItem(title: reason, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: hostScreenButton)
            return
        }
        onRequestHostScreenOff?(true)
    }

    @objc private func handleToggleDock() {
        onToggleDockClicked?()
    }

    @objc private func handleToggleShortcutCapture() {
        onToggleShortcutCaptureClicked?()
    }

    @objc private func handleWindowsKeysMenu() {
        let menu = NSMenu()
        func addItem(_ title: String, symbol: String, action: WindowsQuickKeyAction) {
            let item = NSMenuItem(title: title, action: #selector(handleQuickKeyItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = action.rawValue
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            menu.addItem(item)
        }

        addItem("Ctrl + Alt + Del  (\(L10n.t("proxy.win_key_cad")))", symbol: "lock.shield", action: .ctrlAltDel)
        menu.addItem(.separator())
        addItem("Ctrl + Shift + Esc  (\(L10n.t("proxy.win_key_taskmgr")))", symbol: "gauge.with.dots.needle.67percent", action: .taskManager)
        addItem("Alt + Tab  (\(L10n.t("proxy.win_key_alttab")))", symbol: "rectangle.on.rectangle", action: .altTab)
        addItem("Alt + F4  (\(L10n.t("proxy.win_key_altf4")))", symbol: "xmark.square", action: .altF4)
        addItem("Win + D  (\(L10n.t("proxy.win_key_wind")))", symbol: "menubar.dock.rectangle", action: .winD)
        addItem("Win + R  (\(L10n.t("proxy.win_key_winr")))", symbol: "terminal", action: .winR)
        menu.addItem(.separator())
        addItem("Ctrl + C  (\(L10n.t("proxy.win_key_copy")))", symbol: "doc.on.doc", action: .copy)
        addItem("Ctrl + V  (\(L10n.t("proxy.win_key_paste")))", symbol: "doc.on.clipboard", action: .paste)

        let anchor = NSPoint(x: 0, y: -4)
        menu.popUp(positioning: nil, at: anchor, in: windowsKeysButton)
    }

    @objc private func handleQuickKeyItem(_ sender: NSMenuItem) {
        if let action = WindowsQuickKeyAction(rawValue: sender.tag) {
            onSendWindowsQuickKey?(action)
        }
    }
}

/// Click-through translucent debug HUD in the bottom-left corner of the remote proxy window.
/// Displays live FPS, bitrate, actual H.264 encoded resolution & dynamic scale factor (e.g. 2.0x Retina vs 1.25x Motion Boost),
/// hardware VTDecompressionSession decode latency, and burst frame skip stats.
@MainActor
private final class DebugStatsHUDView: NSView {
    private let textLabel = NSTextField(labelWithString: L10n.t("proxy.hud_waiting"))

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        layer?.cornerRadius = 8
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        textLabel.font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)
        textLabel.textColor = NSColor(calibratedRed: 0.45, green: 0.98, blue: 0.65, alpha: 1.0)
        textLabel.maximumNumberOfLines = 4
        textLabel.lineBreakMode = .byTruncatingTail
        addSubview(textLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        textLabel.frame = bounds.insetBy(dx: 8, dy: 6)
    }

    func updateWaiting(link: SessionLink?) {
        let linkText = link?.badge ?? "--"
        let line4 = L10n.f("proxy.hud_line4", linkText)
        textLabel.stringValue = "\(L10n.t("proxy.hud_waiting"))\n\(line4)"
    }

    func update(with s: VideoStreamTelemetry, isIdle: Bool, link: SessionLink?) {
        let fpsText = isIdle ? L10n.t("proxy.hud_fps_idle") : L10n.f("proxy.hud_fps_active", s.fps, s.hostFPS)
        let bitrateText = isIdle ? "0.00 Mbps" : String(format: "%.2f Mbps", s.bitrateMbps)
        let gapText = isIdle ? L10n.t("proxy.hud_gap_idle") : L10n.f("proxy.hud_gap_active", s.maxGapMs)
        let scaleMode = s.scaleRatio < 1.65 ? L10n.t("proxy.hud_scale_boost") : L10n.t("proxy.hud_scale_retina")
        let line1 = "● \(fpsText) | \(bitrateText) | \(gapText)"
        let line2 = L10n.f(
            "proxy.hud_line2",
            s.codecName,
            s.encodedWidth,
            s.encodedHeight,
            s.scaleRatio,
            scaleMode,
            s.avgDecodeMs
        )
        let frameKB = max(1, s.lastFrameBytes / 1024)
        let frameKind = s.isLastKeyframe ? "IDR" : "P"
        let line3 = L10n.f(
            "proxy.hud_line3",
            s.logicalWidth,
            s.logicalHeight,
            frameKB,
            frameKind
        )
        let linkText = link?.badge ?? "--"
        let line4 = L10n.f("proxy.hud_line4", linkText)
        textLabel.stringValue = "\(line1)\n\(line2)\n\(line3)\n\(line4)"
    }
}

/// Translucent drop-zone overlay shown while dragging files/images over a remote proxy window.
@MainActor
private final class ScaleHUDView: NSView {
    private let label = NSTextField(labelWithString: "100%")

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        layer?.cornerRadius = 8
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor

        label.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        let h: CGFloat = 16
        label.frame = NSRect(x: 4, y: (bounds.height - h) / 2, width: max(0, bounds.width - 8), height: h)
    }

    func update(scale: CGFloat) {
        let pct = max(10, Int((scale * 100).rounded()))
        label.stringValue = "\(pct)%"
    }
}

/// Translucent drop-zone overlay shown while dragging files/images over a remote proxy window.
@MainActor
private final class FileDropOverlayView: NSView {
    private let pill = NSVisualEffectView()
    private let label = NSTextField(labelWithString: L10n.t("proxy.drop_default"))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.14).cgColor
        layer?.borderColor = NSColor.systemBlue.withAlphaComponent(0.85).cgColor
        layer?.borderWidth = 2.5
        layer?.cornerRadius = 10

        pill.material = .hudWindow
        pill.blendingMode = .withinWindow
        pill.state = .active
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 14
        pill.layer?.masksToBounds = true
        addSubview(pill)

        label.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .labelColor
        label.alignment = .center
        pill.addSubview(label)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setCount(_ count: Int, targetTitle: String? = nil) {
        let trimmed = (targetTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetDesc: String
        if trimmed.isEmpty {
            targetDesc = L10n.t("proxy.drop_target_fallback")
        } else {
            targetDesc = L10n.current == .en ? "\"\(trimmed)\"" : "「\(trimmed)」"
        }
        label.stringValue = count > 1 ? L10n.f("proxy.drop_multi", count, targetDesc) : L10n.f("proxy.drop_single", targetDesc)
        needsLayout = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        let fittingW = ceil(label.intrinsicContentSize.width) + 32
        let pw: CGFloat = min(max(220, fittingW), max(220, bounds.width - 40))
        let ph: CGFloat = 42
        pill.frame = NSRect(x: (bounds.width - pw) / 2, y: (bounds.height - ph) / 2, width: pw, height: ph)
        label.frame = NSRect(x: 12, y: (ph - 20) / 2, width: pw - 24, height: 20)
    }
}
