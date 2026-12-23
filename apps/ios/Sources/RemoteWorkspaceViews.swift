import GameController
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Remote Workspace Container

struct RemoteWorkspaceContainer: View {
    @ObservedObject var viewModel: MobileSessionViewModel
    let isLandscape: Bool
    let isImmersive: Bool
    let viewportSize: CGSize
    var onOpenGlobalSettings: () -> Void = {}

    @State private var showKeyboardDock = false
    @State private var imeRequested = false
    @State private var imeRequestSeq: Int = 0
    @State private var isIMEEditing = false
    @State private var imeComposingPreview = ""
    @State private var hasHardwareKeyboard = (GCKeyboard.coalesced != nil)
    @State private var showSessionSheet = false
    @State private var showLastWindowDialog = false
    @State private var showFileImporter = false

    @State private var tabStripAutoRevealed = false
    @State private var manualTabStripRevealed = false
    @State private var tabRevealTask: Task<Void, Never>?

    private var hostName: String {
        let name = viewModel.phase.hostName
        return name.isEmpty ? "Mac" : name
    }

    private var rttPillText: String {
        if viewModel.linkRttMs > 0 {
            return "\(viewModel.linkRttMs)ms"
        }
        if !viewModel.linkBadge.isEmpty {
            return viewModel.linkBadge.components(separatedBy: " ").first ?? viewModel.linkBadge
        }
        return L10n.t("home.online_short")
    }

    private var videoAspectRatio: CGFloat {
        let sz = viewModel.currentLogicalSize()
        guard sz.width > 1, sz.height > 1 else { return 16.0 / 10.0 }
        return sz.width / sz.height
    }

    private var dockTabStrip: Bool {
        !isImmersive || viewModel.pinLandscapeTabBar
    }

    private var overlayTabStripVisible: Bool {
        isImmersive && !viewModel.pinLandscapeTabBar && (tabStripAutoRevealed || manualTabStripRevealed)
    }

    private var appSwitcherSheetBinding: Binding<Bool> {
        Binding(
            get: { viewModel.showAppLauncher && viewModel.selectedWindowID != 0 },
            set: { newVal in viewModel.showAppLauncher = newVal }
        )
    }

    private var isWideWorkspaceBar: Bool {
        viewportSize.width >= 600
    }

    private var isModalOverlayOpen: Bool {
        showSessionSheet
            || showFileImporter
            || showLastWindowDialog
            || (viewModel.showAppLauncher && viewModel.selectedWindowID != 0)
            || viewModel.showGestureGuide
    }

    private var shouldCaptureHardwareKeyboard: Bool {
        hasHardwareKeyboard && viewModel.selectedWindowID != 0 && !isModalOverlayOpen
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Keep MobileRemoteCanvasView in the exact same VStack slot across rotation/fullscreen
            // so AVSampleBufferDisplayLayer never drops frames or re-initializes.
            VStack(spacing: 0) {
                if dockTabStrip {
                    if isWideWorkspaceBar {
                        WindowTabStrip(
                            normalWindows: viewModel.normalWindows,
                            selectedWindowID: viewModel.selectedWindowID,
                            showAppLauncher: viewModel.showAppLauncher,
                            touchMode: viewModel.touchMode,
                            isAdaptiveLayout: viewModel.effectiveWindowLayoutIsAdaptive,
                            canFitLayout: viewModel.canUseWindowLayoutFitting,
                            showKeyboardDock: showKeyboardDock,
                            rttText: rttPillText,
                            showCollapseButton: false,
                            onStepBack: handleStepBack,
                            onCollapse: {},
                            onOpenApps: handleOpenAppsTap,
                            onSelectWindow: { viewModel.selectWindow($0) },
                            onCloseWindow: handleCloseWindowTab,
                            onToggleTouchMode: toggleTouchMode,
                            onToggleLayoutMode: { viewModel.toggleWindowLayoutMode() },
                            onToggleKeyboard: toggleKeyboardDockAndIME,
                            onOpenSessionMenu: { showSessionSheet = true }
                        )
                    } else {
                        MobilePortraitTopNavBar(
                            activeTitle: viewModel.activeWindowDisplayTitle,
                            activeIcon: viewModel.activeWindowAppIcon,
                            isFullDesktop: viewModel.isFullDesktopActive,
                            windowCount: viewModel.normalWindows.count,
                            selectedWindowID: viewModel.selectedWindowID,
                            showAppLauncher: viewModel.showAppLauncher,
                            rttText: rttPillText,
                            linkRttMs: viewModel.linkRttMs,
                            showCollapseButton: false,
                            onStepBack: handleStepBack,
                            onOpenSwitcher: handleOpenAppsTap,
                            onSwipeCycleWindow: { step in
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                viewModel.cycleActiveWindow(step: step)
                            },
                            onOpenSessionMenu: { showSessionSheet = true },
                            onCollapse: {}
                        )
                    }
                }

                ZStack(alignment: .bottomLeading) {
                    if viewModel.selectedWindowID == 0 {
                        RemoteAppLauncherView(viewModel: viewModel)
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 24, coordinateSpace: .local)
                                    .onEnded { value in
                                        if value.startLocation.x < 34
                                            && value.translation.width > 64
                                            && abs(value.translation.height) < 60 {
                                            handleStepBack()
                                        }
                                    }
                            )
                    } else {
                        MobileRemoteCanvasView(
                            renderer: viewModel.videoRenderer,
                            aspectRatio: videoAspectRatio,
                            touchMode: viewModel.touchMode,
                            videoFitMode: viewModel.videoFitMode,
                            isImmersive: isImmersive,
                            cursorPos: viewModel.cursorPos,
                            cursorKind: viewModel.cursorKind,
                            activePopovers: viewModel.activePopovers,
                            popoverReadyIDs: viewModel.popoverReadyIDs,
                            parentLogicalSize: viewModel.currentLogicalSize(),
                            popoverRenderers: viewModel.popoverRenderers,
                            resetToken: viewModel.canvasResetToken,
                            zoomCommandScale: viewModel.canvasZoomCommandScale,
                            zoomCommandToken: viewModel.canvasZoomCommandToken,
                            onZoomChanged: { scale in
                                viewModel.canvasZoomScale = scale
                            },
                            onCursorPosChanged: { pos in
                                viewModel.cursorPos = pos
                            },
                            onMouseEvent: { nx, ny, type, button, clickCount in
                                viewModel.sendMouseNormalized(
                                    nx: nx,
                                    ny: ny,
                                    type: type,
                                    button: button,
                                    clickCount: clickCount
                                )
                            },
                            onPopoverMouseEvent: { winID, lx, ly, effRelX, effRelY, type, button, clickCount in
                                viewModel.sendPopoverMouseDirect(
                                    popoverWindowID: winID,
                                    lx: lx,
                                    ly: ly,
                                    effectiveRelX: effRelX,
                                    effectiveRelY: effRelY,
                                    type: type,
                                    button: button,
                                    clickCount: clickCount
                                )
                            },
                            onScrollEvent: { nx, ny, dx, dy, scrollPhase, momentumPhase in
                                viewModel.sendScrollNormalized(
                                    nx: nx,
                                    ny: ny,
                                    deltaX: dx,
                                    deltaY: dy,
                                    scrollPhase: scrollPhase,
                                    momentumPhase: momentumPhase
                                )
                            },
                            onPopoverScrollEvent: { winID, lx, ly, dx, dy, scrollPhase, momentumPhase in
                                viewModel.sendPopoverScrollDirect(
                                    popoverWindowID: winID,
                                    lx: lx,
                                    ly: ly,
                                    deltaX: dx,
                                    deltaY: dy,
                                    scrollPhase: scrollPhase,
                                    momentumPhase: momentumPhase
                                )
                            },
                            onGestureBadgeChanged: { badge in
                                viewModel.gestureFeedbackBadge = badge
                            },
                            onToggleKeyboard: toggleKeyboardDockAndIME,
                            onToggleToolbar: {
                                if isImmersive && !viewModel.pinLandscapeTabBar {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        manualTabStripRevealed.toggle()
                                    }
                                } else {
                                    viewModel.manualFullscreen.toggle()
                                }
                            }
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }

                    if viewModel.selectedWindowID != 0 && (showKeyboardDock || hasHardwareKeyboard) {
                        DirectRemoteIMEHost(
                            imeRequested: imeRequested,
                            imeRequestSeq: imeRequestSeq,
                            hardwareCaptureActive: shouldCaptureHardwareKeyboard,
                            onCommitText: { text in
                                viewModel.handleDirectIMEInput(text)
                            },
                            onBackspace: { isRepeat in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.delete, isRepeat: isRepeat)
                            },
                            onReturnKey: {
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.returnKey)
                            },
                            onHardwareKeyEvent: { keyCode, isDown, isRepeat, explicitMods in
                                viewModel.sendKeyEvent(
                                    keyCode: keyCode,
                                    isDown: isDown,
                                    isRepeat: isRepeat,
                                    explicitModifiers: explicitMods
                                )
                            },
                            onComposingPreview: { preview in
                                imeComposingPreview = preview
                            },
                            onEditingChanged: { editing in
                                isIMEEditing = editing
                                if !editing && imeRequested {
                                    imeRequested = false
                                    imeComposingPreview = ""
                                }
                            }
                        )
                        .frame(width: 1, height: 1)
                        .opacity(0.01)
                        .allowsHitTesting(false)
                    }

                    if let badge = viewModel.gestureFeedbackBadge, viewModel.selectedWindowID != 0 {
                        VStack {
                            GestureFeedbackBadgeView(text: badge)
                                .padding(.top, overlayTabStripVisible ? 48 : 12)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity)
                        .allowsHitTesting(false)
                    }

                    if viewModel.showDebugHUD && viewModel.selectedWindowID != 0 {
                        DebugTelemetryHUDView(viewModel: viewModel)
                            .padding(.leading, isLandscape ? 22 : 10)
                            .padding(.bottom, 10)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    GeometryReader { canvasGeo in
                        let kbOpen = showKeyboardDock || imeRequested || (!hasHardwareKeyboard && isIMEEditing)
                        Color.clear
                            .onAppear {
                                viewModel.reportCanvasViewport(size: canvasGeo.size, isKeyboardOpen: kbOpen)
                            }
                            .onChange(of: canvasGeo.size) { _, newSize in
                                viewModel.reportCanvasViewport(
                                    size: newSize,
                                    isKeyboardOpen: showKeyboardDock || imeRequested || (!hasHardwareKeyboard && isIMEEditing)
                                )
                            }
                            .onChange(of: kbOpen) { _, nowOpen in
                                viewModel.reportCanvasViewport(size: canvasGeo.size, isKeyboardOpen: nowOpen)
                            }
                    }
                )

                if viewModel.selectedWindowID != 0 && showKeyboardDock {
                    MacKeyboardAndIMEDock(
                        viewModel: viewModel,
                        isIMEActive: isIMEEditing || imeRequested,
                        composingPreview: imeComposingPreview,
                        onToggleIME: toggleSystemIMEOnly,
                        onCloseDock: closeKeyboardDockAndIME
                    )
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if viewModel.selectedWindowID != 0 && dockTabStrip && !isWideWorkspaceBar {
                    MobileBottomInputDock(
                        touchMode: viewModel.touchMode,
                        isAdaptiveLayout: viewModel.effectiveWindowLayoutIsAdaptive,
                        canFitLayout: viewModel.canUseWindowLayoutFitting,
                        showKeyboardDock: showKeyboardDock,
                        onToggleTouchMode: toggleTouchMode,
                        onToggleLayoutMode: { viewModel.toggleWindowLayoutMode() },
                        onToggleKeyboard: toggleKeyboardDockAndIME,
                        onRightClick: {
                            UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                            viewModel.triggerRightClickAtFocus()
                        },
                        onOpenSessionMenu: { showSessionSheet = true }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Fullscreen Auto-Revealed / Manual Overlay Bar
            if overlayTabStripVisible {
                VStack(spacing: 0) {
                    if isWideWorkspaceBar {
                        WindowTabStrip(
                            normalWindows: viewModel.normalWindows,
                            selectedWindowID: viewModel.selectedWindowID,
                            showAppLauncher: viewModel.showAppLauncher,
                            touchMode: viewModel.touchMode,
                            isAdaptiveLayout: viewModel.effectiveWindowLayoutIsAdaptive,
                            canFitLayout: viewModel.canUseWindowLayoutFitting,
                            showKeyboardDock: showKeyboardDock,
                            rttText: rttPillText,
                            showCollapseButton: true,
                            onStepBack: handleStepBack,
                            onCollapse: {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    manualTabStripRevealed = false
                                    tabStripAutoRevealed = false
                                }
                            },
                            onOpenApps: {
                                manualTabStripRevealed = false
                                tabStripAutoRevealed = false
                                viewModel.showAppLauncher = true
                                viewModel.refreshRemoteApps()
                            },
                            onSelectWindow: { viewModel.selectWindow($0) },
                            onCloseWindow: handleCloseWindowTab,
                            onToggleTouchMode: toggleTouchMode,
                            onToggleLayoutMode: { viewModel.toggleWindowLayoutMode() },
                            onToggleKeyboard: {
                                manualTabStripRevealed = false
                                tabStripAutoRevealed = false
                                toggleKeyboardDockAndIME()
                            },
                            onOpenSessionMenu: {
                                manualTabStripRevealed = false
                                showSessionSheet = true
                            }
                        )
                    } else {
                        MobilePortraitTopNavBar(
                            activeTitle: viewModel.activeWindowDisplayTitle,
                            activeIcon: viewModel.activeWindowAppIcon,
                            isFullDesktop: viewModel.isFullDesktopActive,
                            windowCount: viewModel.normalWindows.count,
                            selectedWindowID: viewModel.selectedWindowID,
                            showAppLauncher: viewModel.showAppLauncher,
                            rttText: rttPillText,
                            linkRttMs: viewModel.linkRttMs,
                            showCollapseButton: true,
                            onStepBack: handleStepBack,
                            onOpenSwitcher: {
                                manualTabStripRevealed = false
                                tabStripAutoRevealed = false
                                viewModel.showAppLauncher = true
                                viewModel.refreshRemoteApps()
                            },
                            onSwipeCycleWindow: { step in
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                viewModel.cycleActiveWindow(step: step)
                            },
                            onOpenSessionMenu: {
                                manualTabStripRevealed = false
                                showSessionSheet = true
                            },
                            onCollapse: {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    manualTabStripRevealed = false
                                    tabStripAutoRevealed = false
                                }
                            }
                        )
                        if viewModel.selectedWindowID != 0 {
                            MobileBottomInputDock(
                                touchMode: viewModel.touchMode,
                                isAdaptiveLayout: viewModel.effectiveWindowLayoutIsAdaptive,
                                canFitLayout: viewModel.canUseWindowLayoutFitting,
                                showKeyboardDock: showKeyboardDock,
                                onToggleTouchMode: toggleTouchMode,
                                onToggleLayoutMode: { viewModel.toggleWindowLayoutMode() },
                                onToggleKeyboard: {
                                    manualTabStripRevealed = false
                                    tabStripAutoRevealed = false
                                    toggleKeyboardDockAndIME()
                                },
                                onRightClick: {
                                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                                    viewModel.triggerRightClickAtFocus()
                                },
                                onOpenSessionMenu: {
                                    manualTabStripRevealed = false
                                    showSessionSheet = true
                                }
                            )
                        }
                    }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(20)
            }

            // Minimal Collapsed Edge Pill in Landscape / Immersive Fullscreen
            if isImmersive && !viewModel.pinLandscapeTabBar && !overlayTabStripVisible {
                HStack {
                    Spacer()
                    collapsedEdgePill
                        .padding(.top, isLandscape ? 8 : 44)
                        .padding(.trailing, isLandscape ? 16 : 10)
                }
                .zIndex(25)
            }

            // Proactive Auto-Focus New Window Notice Pill
            if let notice = viewModel.windowSwitchNotice {
                windowSwitchToast(notice)
                    .padding(.top, (dockTabStrip || overlayTabStripVisible) ? 44 : 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(30)
            }
        }
        .background(isImmersive ? Color.black : OpenUUTheme.background)
        .animation(.easeOut(duration: 0.2), value: overlayTabStripVisible)
        .animation(.easeOut(duration: 0.2), value: viewModel.windowSwitchNotice)
        .onChange(of: viewModel.proactiveTabRevealTick) { _, tick in
            guard tick > 0, isImmersive, !viewModel.pinLandscapeTabBar else { return }
            tabRevealTask?.cancel()
            withAnimation(.easeOut(duration: 0.2)) {
                tabStripAutoRevealed = true
            }
            tabRevealTask = Task {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled {
                    await MainActor.run {
                        withAnimation(.easeOut(duration: 0.2)) {
                            tabStripAutoRevealed = false
                        }
                    }
                }
            }
        }
        .onChange(of: isImmersive) { _, immersive in
            if !immersive {
                manualTabStripRevealed = false
                tabStripAutoRevealed = false
            }
        }
        .onDisappear {
            tabRevealTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
            hasHardwareKeyboard = (GCKeyboard.coalesced != nil)
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
            hasHardwareKeyboard = (GCKeyboard.coalesced != nil)
        }
        .sheet(isPresented: appSwitcherSheetBinding) {
            RemoteAppSwitcherSheet(viewModel: viewModel)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSessionSheet) {
            SessionControlSheet(
                viewModel: viewModel,
                hostName: hostName,
                isLandscape: isLandscape,
                viewportSize: viewportSize,
                onPickFile: {
                    showSessionSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        showFileImporter = true
                    }
                },
                onOpenGestureGuide: {
                    showSessionSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        viewModel.showGestureGuide = true
                    }
                },
                onOpenGlobalSettings: {
                    showSessionSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        onOpenGlobalSettings()
                    }
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .confirmationDialog(
            L10n.f("ws.close_dialog_title", viewModel.normalWindows.first?.displayTitle ?? L10n.t("ws.current_window")),
            isPresented: $showLastWindowDialog,
            titleVisibility: .visible
        ) {
            Button(L10n.t("ws.close_on_mac")) {
                let targetID = viewModel.normalWindows.first?.window_id ?? viewModel.selectedWindowID
                if targetID != 0 {
                    viewModel.closeRemoteWindowTab(targetID)
                }
            }
            Button(L10n.t("ws.switch_other_app")) {
                viewModel.showAppLauncher = true
                viewModel.refreshRemoteApps()
            }
            Button(L10n.f("ws.disconnect_host", hostName), role: .destructive) {
                viewModel.disconnect()
            }
            Button(L10n.t("btn.cancel"), role: .cancel) {}
        } message: {
            Text(L10n.t("ws.last_window_msg"))
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                viewModel.handlePickedFile(url: url)
            }
        }
    }

    // MARK: Actions & Compact Overlays

    private func openKeyboardDockAndIME() {
        withAnimation(.easeInOut(duration: 0.18)) {
            showKeyboardDock = true
        }
        imeRequested = true
        imeRequestSeq += 1
    }

    private func closeKeyboardDockAndIME() {
        imeRequested = false
        isIMEEditing = false
        imeComposingPreview = ""
        withAnimation(.easeInOut(duration: 0.18)) {
            showKeyboardDock = false
        }
    }

    private func toggleKeyboardDockAndIME() {
        if !showKeyboardDock {
            openKeyboardDockAndIME()
        } else {
            closeKeyboardDockAndIME()
        }
    }

    private func toggleSystemIMEOnly() {
        if isIMEEditing || imeRequested {
            imeRequested = false
            isIMEEditing = false
            imeComposingPreview = ""
        } else {
            withAnimation(.easeInOut(duration: 0.18)) {
                showKeyboardDock = true
            }
            imeRequested = true
            imeRequestSeq += 1
        }
    }

    private func handleStepBack() {
        if overlayTabStripVisible {
            withAnimation(.easeOut(duration: 0.18)) {
                manualTabStripRevealed = false
                tabStripAutoRevealed = false
            }
            return
        }
        if imeRequested || (!hasHardwareKeyboard && isIMEEditing) {
            imeRequested = false
            isIMEEditing = false
            imeComposingPreview = ""
            return
        }
        if showKeyboardDock {
            closeKeyboardDockAndIME()
            return
        }
        if viewModel.selectedWindowID != 0 && !viewModel.activePopovers.isEmpty {
            viewModel.dismissActivePopoversViaEsc()
            return
        }
        if viewModel.manualFullscreen {
            viewModel.manualFullscreen = false
            return
        }
        if viewModel.selectedWindowID != 0 && viewModel.canvasZoomScale > 1.02 {
            viewModel.resetZoom()
            return
        }
        if viewModel.canNavigateBackWindow {
            _ = viewModel.navigateBackWindow()
            return
        }
        if viewModel.selectedWindowID != 0 {
            viewModel.enterAppLauncherPage()
            return
        }
        viewModel.selectedTab = .connect
    }

    private func handleOpenAppsTap() {
        if viewModel.selectedWindowID == 0 {
            viewModel.refreshRemoteApps()
        } else {
            viewModel.showAppLauncher.toggle()
            if viewModel.showAppLauncher {
                viewModel.refreshRemoteApps()
            }
        }
    }

    private func handleCloseWindowTab(_ windowID: UInt32) {
        if viewModel.normalWindows.count >= 2 {
            viewModel.closeRemoteWindowTab(windowID)
        } else {
            showLastWindowDialog = true
        }
    }

    private func toggleTouchMode() {
        viewModel.cycleUserTouchMode()
    }

    private var collapsedEdgePill: some View {
        HStack(spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    manualTabStripRevealed = true
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(OpenUUTheme.liveDot)
                        .frame(width: 6, height: 6)
                    Text(L10n.f("ws.win_count", viewModel.normalWindows.count))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(OpenUUTheme.textPrimary)
                }
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Rectangle()
                .fill(OpenUUTheme.hairline)
                .frame(width: 0.5, height: 14)

            Button {
                showSessionSheet = true
            } label: {
                Text(L10n.t("ws.menu"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(OpenUUTheme.textSecondary)
                    .padding(.leading, 8)
                    .padding(.trailing, 10)
                    .frame(height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .background(
            Capsule().fill(Color(red: 22 / 255, green: 22 / 255, blue: 26 / 255, opacity: 0.80))
        )
        .overlay(
            Capsule().stroke(OpenUUTheme.hairline, lineWidth: 0.5)
        )
    }

    private func windowSwitchToast(_ text: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(OpenUUTheme.liveDot)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(OpenUUTheme.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule().fill(Color(red: 22 / 255, green: 22 / 255, blue: 26 / 255, opacity: 0.92))
        )
        .overlay(
            Capsule().stroke(OpenUUTheme.popoverBorder, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        .allowsHitTesting(false)
    }
}

// MARK: - Portrait Layered Navigation Bar (40pt) + Bottom Input Dock (44pt)

private struct MobilePortraitTopNavBar: View {
    let activeTitle: String
    let activeIcon: UIImage?
    let isFullDesktop: Bool
    let windowCount: Int
    let selectedWindowID: UInt32
    let showAppLauncher: Bool
    let rttText: String
    let linkRttMs: UInt32
    let showCollapseButton: Bool
    let onStepBack: () -> Void
    let onOpenSwitcher: () -> Void
    let onSwipeCycleWindow: (Int) -> Void
    let onOpenSessionMenu: () -> Void
    let onCollapse: () -> Void

    private var statusDotColor: Color {
        if linkRttMs >= 160 { return OpenUUTheme.destructive }
        if linkRttMs >= 80 { return OpenUUTheme.warning }
        return OpenUUTheme.liveDot
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Button(action: onStepBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(OpenUUTheme.textPrimary)
                        .frame(width: 32, height: 30)
                        .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("a11y.step_back"))

                // Full-width Window & App Switcher Capsule (no tiny close buttons; swipe left/right to cycle windows)
                Button(action: onOpenSwitcher) {
                    HStack(spacing: 6) {
                        if let icon = activeIcon {
                            Image(uiImage: icon)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 16, height: 16)
                                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        } else {
                            Image(systemName: isFullDesktop ? "desktopcomputer" : (selectedWindowID == 0 ? "square.grid.2x2" : "macwindow"))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(OpenUUTheme.textSecondary)
                        }

                        Text(activeTitle)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(OpenUUTheme.textPrimary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if windowCount > 1 && selectedWindowID != 0 {
                            Text("\(windowCount)")
                                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(OpenUUTheme.textPrimary)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(OpenUUTheme.keycap, in: Capsule())
                        }

                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(OpenUUTheme.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(
                        showAppLauncher && selectedWindowID != 0 ? OpenUUTheme.activeTab : OpenUUTheme.elevated,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(showAppLauncher && selectedWindowID != 0 ? OpenUUTheme.popoverBorder : OpenUUTheme.hairline, lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 28, coordinateSpace: .local)
                        .onEnded { val in
                            guard windowCount > 1, abs(val.translation.width) > 34, abs(val.translation.height) < 36 else {
                                return
                            }
                            onSwipeCycleWindow(val.translation.width < 0 ? 1 : -1)
                        }
                )

                // Compact RTT / Health Status & Controls Pill
                Button(action: onOpenSessionMenu) {
                    HStack(spacing: 4.5) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 6.5, height: 6.5)
                        Text(rttText)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(OpenUUTheme.textPrimary)
                            .lineLimit(1)
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(OpenUUTheme.textSecondary)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 30)
                    .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("a11y.session_menu"))

                if showCollapseButton {
                    Button(action: onCollapse) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(OpenUUTheme.textSecondary)
                            .frame(width: 26, height: 30)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("a11y.collapse_bar"))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 40)
            .background(OpenUUTheme.barBg)

            Rectangle()
                .fill(OpenUUTheme.divider)
                .frame(height: 0.5)
        }
    }
}

private struct MobileBottomInputDock: View {
    let touchMode: TouchControlMode
    let isAdaptiveLayout: Bool
    let canFitLayout: Bool
    let showKeyboardDock: Bool
    let onToggleTouchMode: () -> Void
    let onToggleLayoutMode: () -> Void
    let onToggleKeyboard: () -> Void
    let onRightClick: () -> Void
    let onOpenSessionMenu: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(OpenUUTheme.divider)
                .frame(height: 0.5)

            HStack(spacing: 6) {
                dockPillButton(
                    icon: touchMode.systemImage,
                    title: touchMode.shortLabel,
                    active: touchMode == .snugTouch,
                    enabled: true,
                    action: onToggleTouchMode
                )

                dockPillButton(
                    icon: isAdaptiveLayout ? "arrow.up.left.and.arrow.down.right.square.fill" : "macwindow",
                    title: isAdaptiveLayout ? L10n.t("layout.adaptive_short") : L10n.t("layout.preserve_short"),
                    active: isAdaptiveLayout,
                    enabled: canFitLayout,
                    action: onToggleLayoutMode
                )

                dockPillButton(
                    icon: "keyboard",
                    title: L10n.t("dock.keyboard"),
                    active: showKeyboardDock,
                    highlightPrimary: showKeyboardDock,
                    enabled: true,
                    action: onToggleKeyboard
                )

                dockPillButton(
                    icon: "contextualmenu.and.cursorarrow",
                    title: L10n.t("dock.right_click"),
                    active: false,
                    enabled: true,
                    action: onRightClick
                )

                dockPillButton(
                    icon: "ellipsis.circle",
                    title: L10n.t("dock.more"),
                    active: false,
                    enabled: true,
                    action: onOpenSessionMenu
                )
            }
            .padding(.horizontal, 8)
            .frame(height: 44)
            .background(OpenUUTheme.barBg)
        }
    }

    private func dockPillButton(
        icon: String,
        title: String,
        active: Bool,
        highlightPrimary: Bool = false,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(
                !enabled
                    ? OpenUUTheme.textMuted
                    : (highlightPrimary ? OpenUUTheme.background : OpenUUTheme.textPrimary)
            )
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(
                highlightPrimary
                    ? OpenUUTheme.primaryCTA
                    : (active ? OpenUUTheme.activeTab : OpenUUTheme.elevated),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(
                        highlightPrimary
                            ? OpenUUTheme.primaryCTA
                            : (active ? OpenUUTheme.popoverBorder : OpenUUTheme.hairline),
                        lineWidth: 0.5
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

// MARK: - Wide / Tablet 3-Zone Segmented Window Tab Strip (≥ 600pt)

private struct WindowTabStrip: View {
    let normalWindows: [WindowTopologyItem]
    let selectedWindowID: UInt32
    let showAppLauncher: Bool
    let touchMode: TouchControlMode
    let isAdaptiveLayout: Bool
    let canFitLayout: Bool
    let showKeyboardDock: Bool
    let rttText: String
    let showCollapseButton: Bool
    let onStepBack: () -> Void
    let onCollapse: () -> Void
    let onOpenApps: () -> Void
    let onSelectWindow: (UInt32) -> Void
    let onCloseWindow: (UInt32) -> Void
    let onToggleTouchMode: () -> Void
    let onToggleLayoutMode: () -> Void
    let onToggleKeyboard: () -> Void
    let onOpenSessionMenu: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                // Zone 1: Navigation
                HStack(spacing: 5) {
                    Button(action: onStepBack) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(OpenUUTheme.textPrimary)
                            .frame(width: 28, height: 28)
                            .background(
                                OpenUUTheme.elevated,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("a11y.step_back"))

                    if selectedWindowID != 0 {
                        Button(action: onOpenApps) {
                            HStack(spacing: 4) {
                                Image(systemName: "square.grid.2x2")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text(L10n.t("ws.apps"))
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(showAppLauncher ? OpenUUTheme.background : OpenUUTheme.textPrimary)
                            .padding(.horizontal, 9)
                            .frame(height: 28)
                            .background(
                                showAppLauncher ? OpenUUTheme.primaryCTA : OpenUUTheme.elevated,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(showAppLauncher ? OpenUUTheme.primaryCTA : OpenUUTheme.hairline, lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Rectangle()
                    .fill(OpenUUTheme.divider)
                    .frame(width: 0.5, height: 18)

                // Zone 2: Scrollable window tabs (close button ONLY on active tab to eliminate accidental closes)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(normalWindows) { win in
                            let active = (win.window_id == selectedWindowID)
                            HStack(spacing: 5) {
                                Button {
                                    onSelectWindow(win.window_id)
                                } label: {
                                    Text(win.displayTitle)
                                        .font(.system(size: 12, weight: active ? .medium : .regular))
                                        .foregroundStyle(active ? OpenUUTheme.textPrimary : OpenUUTheme.textSecondary)
                                        .lineLimit(1)
                                        .frame(maxWidth: 160, alignment: .leading)
                                }
                                .buttonStyle(.plain)

                                if active {
                                    Button {
                                        onCloseWindow(win.window_id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(OpenUUTheme.textSecondary)
                                            .frame(width: 20, height: 20)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(L10n.t("a11y.close_window"))
                                }
                            }
                            .padding(.leading, 9)
                            .padding(.trailing, active ? 5 : 9)
                            .frame(height: 28)
                            .background(
                                active ? OpenUUTheme.activeTab : Color.clear,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(active ? OpenUUTheme.popoverBorder : Color.clear, lineWidth: 0.5)
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                Rectangle()
                    .fill(OpenUUTheme.divider)
                    .frame(width: 0.5, height: 18)

                // Zone 3: Distinct Input & Layout Tools
                HStack(spacing: 5) {
                    Button(action: onToggleTouchMode) {
                        HStack(spacing: 3.5) {
                            Image(systemName: touchMode.systemImage)
                                .font(.system(size: 11, weight: .medium))
                            Text(touchMode.shortLabel)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(OpenUUTheme.textPrimary)
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(
                            touchMode == .snugTouch ? OpenUUTheme.activeTab : OpenUUTheme.elevated,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(touchMode == .snugTouch ? OpenUUTheme.popoverBorder : OpenUUTheme.hairline, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)

                    Button(action: onToggleLayoutMode) {
                        HStack(spacing: 3.5) {
                            Image(systemName: isAdaptiveLayout ? "arrow.up.left.and.arrow.down.right.square.fill" : "macwindow")
                                .font(.system(size: 11, weight: .medium))
                            Text(isAdaptiveLayout ? L10n.t("layout.adaptive_short") : L10n.t("layout.preserve_short"))
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(canFitLayout ? OpenUUTheme.textPrimary : OpenUUTheme.textMuted)
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(
                            isAdaptiveLayout ? OpenUUTheme.activeTab : OpenUUTheme.elevated,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(isAdaptiveLayout ? OpenUUTheme.popoverBorder : OpenUUTheme.hairline, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canFitLayout)

                    Button(action: onToggleKeyboard) {
                        Image(systemName: "keyboard")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(showKeyboardDock ? OpenUUTheme.background : OpenUUTheme.textPrimary)
                            .frame(width: 28, height: 28)
                            .background(
                                showKeyboardDock ? OpenUUTheme.primaryCTA : OpenUUTheme.elevated,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(showKeyboardDock ? OpenUUTheme.primaryCTA : OpenUUTheme.hairline, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("a11y.keyboard"))

                    Button(action: onOpenSessionMenu) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(OpenUUTheme.liveDot)
                                .frame(width: 6, height: 6)
                            Text(rttText)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(OpenUUTheme.textPrimary)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(OpenUUTheme.textSecondary)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("a11y.session_menu"))

                    if showCollapseButton {
                        Button(action: onCollapse) {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(OpenUUTheme.textSecondary)
                                .frame(width: 24, height: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.t("a11y.collapse_bar"))
                    }
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 40)
            .background(OpenUUTheme.barBg)

            Rectangle()
                .fill(OpenUUTheme.divider)
                .frame(height: 0.5)
        }
    }
}

// MARK: - Unified Window & App Switcher Sheet

private struct RemoteAppSwitcherSheet: View {
    @ObservedObject var viewModel: MobileSessionViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.t("ws.switcher_title"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(OpenUUTheme.textPrimary)
                Spacer()
                Button(L10n.t("btn.done")) {
                    dismiss()
                }
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(OpenUUTheme.textSecondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)

            if !viewModel.normalWindows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.t("ws.opened_windows_sec"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(OpenUUTheme.textSecondary)
                        Spacer()
                        if viewModel.normalWindows.count > 1 {
                            Text(L10n.t("ws.swipe_switch_hint"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(OpenUUTheme.textMuted)
                        }
                    }
                    .padding(.horizontal, 14)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(viewModel.normalWindows) { win in
                                let active = (win.window_id == viewModel.selectedWindowID)
                                HStack(spacing: 6) {
                                    Button {
                                        viewModel.selectWindow(win.window_id)
                                        dismiss()
                                    } label: {
                                        HStack(spacing: 5) {
                                            Circle()
                                                .fill(active ? OpenUUTheme.liveDot : OpenUUTheme.textMuted)
                                                .frame(width: 6, height: 6)
                                            Text(win.displayTitle)
                                                .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                                                .foregroundStyle(active ? OpenUUTheme.textPrimary : OpenUUTheme.textSecondary)
                                                .lineLimit(1)
                                                .frame(maxWidth: 180, alignment: .leading)
                                        }
                                    }
                                    .buttonStyle(.plain)

                                    if viewModel.normalWindows.count >= 2 {
                                        Button {
                                            viewModel.closeRemoteWindowTab(win.window_id)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 14))
                                                .foregroundStyle(OpenUUTheme.textMuted)
                                                .frame(width: 24, height: 24)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(L10n.t("a11y.close_window"))
                                    }
                                }
                                .padding(.leading, 10)
                                .padding(.trailing, viewModel.normalWindows.count >= 2 ? 6 : 10)
                                .frame(height: 34)
                                .background(
                                    active ? OpenUUTheme.activeTab : OpenUUTheme.elevated,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .stroke(active ? OpenUUTheme.popoverBorder : OpenUUTheme.hairline, lineWidth: 0.5)
                                )
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }
                .padding(.bottom, 6)

                Rectangle()
                    .fill(OpenUUTheme.divider)
                    .frame(height: 0.5)
            }

            RemoteAppLauncherView(viewModel: viewModel)
        }
        .background(OpenUUTheme.surface.ignoresSafeArea())
    }
}

@MainActor
private enum IOSPinyinMatcher {
    private static var cache: [String: (full: String, initials: String)] = [:]

    static func keys(for text: String) -> (full: String, initials: String) {
        if let hit = cache[text] {
            return hit
        }
        guard !text.isEmpty else { return ("", "") }
        let latin = (text.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripCombiningMarks, reverse: false) ?? text)
            .lowercased()
        let parts = latin.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let full = parts.joined()
        let initials = String(parts.compactMap(\.first))
        let res = (full, initials)
        if cache.count > 1200 {
            cache.removeAll(keepingCapacity: true)
        }
        cache[text] = res
        return res
    }

    static func matches(app: RemoteAppSummary, query: String) -> Bool {
        let q = query.lowercased()
        if app.name.lowercased().contains(q)
            || app.english_name.lowercased().contains(q)
            || app.bundle_id.lowercased().contains(q) {
            return true
        }
        let nameKeys = keys(for: app.name)
        if nameKeys.full.contains(q) || nameKeys.initials.contains(q) {
            return true
        }
        for win in app.windows where !win.title.isEmpty {
            if win.title.lowercased().contains(q) {
                return true
            }
            let winKeys = keys(for: win.title)
            if winKeys.full.contains(q) || winKeys.initials.contains(q) {
                return true
            }
        }
        return false
    }
}

private struct RemoteAppLauncherView: View {
    @ObservedObject var viewModel: MobileSessionViewModel
    @State private var searchText = ""

    private var cleanQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var regularApps: [RemoteAppSummary] {
        viewModel.remoteApps.filter { $0.bundle_id != OpenUUConstants.fullDesktopBundleID }
    }

    private var runningAppsSorted: [RemoteAppSummary] {
        regularApps
            .filter { !$0.is_installed_only }
            .sorted { a, b in
                let rankA = a.mru_rank == 0 ? UInt32.max : a.mru_rank
                let rankB = b.mru_rank == 0 ? UInt32.max : b.mru_rank
                if rankA != rankB { return rankA < rankB }
                if a.window_count != b.window_count { return a.window_count > b.window_count }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
    }

    private var pinnedApps: [RemoteAppSummary] {
        let byBundle = Dictionary(grouping: regularApps, by: \.bundle_id)
        return viewModel.pinnedAppBundleIDs.compactMap { bid in
            let matches = byBundle[bid] ?? []
            return matches.first(where: { !$0.is_installed_only }) ?? matches.first
        }
    }

    private var unpinnedRunningApps: [RemoteAppSummary] {
        let pinnedSet = Set(viewModel.pinnedAppBundleIDs)
        return runningAppsSorted.filter { !pinnedSet.contains($0.bundle_id) }
    }

    private var allAppsSorted: [RemoteAppSummary] {
        let pinnedOrder = viewModel.pinnedAppBundleIDs
        return regularApps.sorted { a, b in
            let pinA = pinnedOrder.firstIndex(of: a.bundle_id)
            let pinB = pinnedOrder.firstIndex(of: b.bundle_id)
            if let pa = pinA, let pb = pinB { return pa < pb }
            if pinA != nil { return true }
            if pinB != nil { return false }
            if a.is_installed_only != b.is_installed_only { return !a.is_installed_only }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private var searchedApps: [RemoteAppSummary] {
        let q = cleanQuery
        guard !q.isEmpty else { return [] }
        return allAppsSorted.filter { IOSPinyinMatcher.matches(app: $0, query: q) }
    }

    var body: some View {
        GeometryReader { geo in
            let useTwoColumnCards = geo.size.width >= 560
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Search & Refresh Row
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 13))
                                .foregroundStyle(OpenUUTheme.textSecondary)
                            TextField(L10n.t("ws.search_apps_pinyin"), text: $searchText)
                                .font(.system(size: 14))
                                .foregroundStyle(OpenUUTheme.textPrimary)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .onChange(of: searchText) { _, newVal in
                                    if !newVal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        viewModel.requestAllInstalledAppsIfNeeded()
                                    }
                                }
                            if !searchText.isEmpty {
                                Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(OpenUUTheme.textMuted)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                        )

                        Button {
                            viewModel.refreshRemoteApps(includeInstalled: viewModel.appLibraryTab == .all || !cleanQuery.isEmpty)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(OpenUUTheme.textPrimary)
                                .frame(width: 38, height: 38)
                                .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    // Running vs All Apps Segmented Tab + Full Desktop Quick Entry
                    if cleanQuery.isEmpty && !viewModel.isRemoteAndroidHost {
                        HStack(spacing: 8) {
                            Picker("", selection: $viewModel.appLibraryTab) {
                                Text("\(RemoteAppLibraryTab.running.label) (\(runningAppsSorted.count))")
                                    .tag(RemoteAppLibraryTab.running)
                                Text(RemoteAppLibraryTab.all.label)
                                    .tag(RemoteAppLibraryTab.all)
                            }
                            .pickerStyle(.segmented)
                        }
                    }

                    // Full Desktop Row
                    Button {
                        viewModel.openFullDesktop()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(OpenUUTheme.textPrimary)
                                .frame(width: 38, height: 38)
                                .background(OpenUUTheme.keycap, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.t("ws.full_desktop_title"))
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(OpenUUTheme.textPrimary)
                                Text(L10n.t("ws.full_desktop_sub"))
                                    .font(.system(size: 12))
                                    .foregroundStyle(OpenUUTheme.textSecondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(OpenUUTheme.textMuted)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(OpenUUTheme.popoverBorder, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)

                    if !cleanQuery.isEmpty {
                        if searchedApps.isEmpty {
                            emptyAppsPlaceholder
                        } else {
                            runningOrSearchCardsGrid(apps: searchedApps, twoColumns: useTwoColumnCards)
                        }
                    } else if viewModel.appLibraryTab == .running || viewModel.isRemoteAndroidHost {
                        if pinnedApps.isEmpty && unpinnedRunningApps.isEmpty {
                            emptyAppsPlaceholder
                        } else {
                            if !pinnedApps.isEmpty {
                                sectionTitle(L10n.t("ws.section_pinned"), icon: "pin.fill")
                                runningOrSearchCardsGrid(apps: pinnedApps, twoColumns: useTwoColumnCards)
                            }
                            if !unpinnedRunningApps.isEmpty {
                                if !pinnedApps.isEmpty {
                                    sectionTitle(L10n.t("ws.section_mru"), icon: "clock.arrow.circlepath")
                                }
                                runningOrSearchCardsGrid(apps: unpinnedRunningApps, twoColumns: useTwoColumnCards)
                            }
                        }
                    } else {
                        if allAppsSorted.isEmpty {
                            emptyAppsPlaceholder
                        } else {
                            allAppsIconGrid(apps: allAppsSorted)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
    }

    private var emptyAppsPlaceholder: some View {
        Text(viewModel.remoteApps.isEmpty ? L10n.t("ws.loading_apps") : L10n.t("ws.no_matching_apps"))
            .font(.system(size: 13))
            .foregroundStyle(OpenUUTheme.textSecondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
    }

    private func sectionTitle(_ text: String, icon: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(OpenUUTheme.textSecondary)
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(OpenUUTheme.textSecondary)
        }
        .padding(.top, 2)
    }

    private func runningOrSearchCardsGrid(apps: [RemoteAppSummary], twoColumns: Bool) -> some View {
        let cols = twoColumns
            ? [GridItem(.flexible(), spacing: 10, alignment: .top), GridItem(.flexible(), spacing: 10, alignment: .top)]
            : [GridItem(.flexible(), spacing: 10, alignment: .top)]
        return LazyVGrid(columns: cols, spacing: 8) {
            ForEach(apps) { app in
                runningAppCard(app)
            }
        }
    }

    private func appIconView(_ app: RemoteAppSummary, size: CGFloat) -> some View {
        ZStack(alignment: .bottomTrailing) {
            if let img = viewModel.appIcons[app.bundle_id] {
                Image(uiImage: img)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                    .fill(OpenUUTheme.keycap)
                    .frame(width: size, height: size)
                    .overlay {
                        Image(systemName: "app.fill")
                            .font(.system(size: size * 0.44))
                            .foregroundStyle(OpenUUTheme.textSecondary)
                    }
            }
            if !app.is_installed_only {
                Circle()
                    .fill(OpenUUTheme.liveDot)
                    .frame(width: 8, height: 8)
                    .overlay(Circle().stroke(OpenUUTheme.surface, lineWidth: 1.5))
                    .offset(x: 2, y: 2)
            }
        }
    }

    private func runningAppCard(_ app: RemoteAppSummary) -> some View {
        let isPinned = viewModel.isAppPinned(app.bundle_id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button {
                    viewModel.openRemoteApp(bundleID: app.bundle_id, appName: app.name)
                } label: {
                    HStack(spacing: 10) {
                        appIconView(app, size: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(app.name)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(OpenUUTheme.textPrimary)
                                    .lineLimit(1)
                                if app.window_count > 0 {
                                    Text("\(app.window_count)")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundStyle(OpenUUTheme.textSecondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(OpenUUTheme.keycap, in: Capsule())
                                }
                            }
                            if !app.english_name.isEmpty && app.english_name.caseInsensitiveCompare(app.name) != .orderedSame {
                                Text(app.english_name)
                                    .font(.system(size: 11))
                                    .foregroundStyle(OpenUUTheme.textMuted)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !app.is_installed_only && !viewModel.isRemoteAndroidHost {
                    Button {
                        viewModel.performRemoteAppAction(
                            action: RemoteAppActionCode.newWindow,
                            bundleID: app.bundle_id,
                            pid: app.pid
                        )
                    } label: {
                        Image(systemName: "plus.rectangle")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(OpenUUTheme.textSecondary)
                            .frame(width: 28, height: 28)
                            .background(OpenUUTheme.keycap, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.t("ws.new_window"))
                }

                Menu {
                    Button {
                        viewModel.togglePinApp(app.bundle_id)
                    } label: {
                        Label(
                            isPinned ? L10n.t("ws.unpin_app") : L10n.t("ws.pin_app"),
                            systemImage: isPinned ? "pin.slash" : "pin"
                        )
                    }

                    if !app.is_installed_only && !viewModel.isRemoteAndroidHost {
                        Button {
                            viewModel.performRemoteAppAction(
                                action: RemoteAppActionCode.newWindow,
                                bundleID: app.bundle_id,
                                pid: app.pid
                            )
                        } label: {
                            Label(L10n.t("ws.new_window"), systemImage: "plus.rectangle")
                        }

                        if !app.cannot_quit {
                            Divider()
                            Button(role: .destructive) {
                                viewModel.performRemoteAppAction(
                                    action: RemoteAppActionCode.quitApp,
                                    bundleID: app.bundle_id,
                                    pid: app.pid
                                )
                            } label: {
                                Label(L10n.t("ws.quit_app"), systemImage: "xmark.circle")
                            }

                            Button(role: .destructive) {
                                viewModel.performRemoteAppAction(
                                    action: RemoteAppActionCode.forceQuitApp,
                                    bundleID: app.bundle_id,
                                    pid: app.pid
                                )
                            } label: {
                                Label(L10n.t("ws.force_quit_app"), systemImage: "bolt.slash")
                            }
                        }
                    }
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(isPinned ? OpenUUTheme.liveDot : OpenUUTheme.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(OpenUUTheme.keycap, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }

            // Per-App Windows List (including minimized / fullscreen / off-Space windows)
            if !app.windows.isEmpty {
                VStack(spacing: 4) {
                    ForEach(app.windows) { win in
                        let titleText = win.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? app.name
                            : win.title
                        let isSelected = (win.window_id != 0 && win.window_id == viewModel.selectedWindowID)
                        HStack(spacing: 6) {
                            Button {
                                viewModel.openRemoteApp(
                                    bundleID: app.bundle_id,
                                    appName: app.name,
                                    windowID: win.window_id
                                )
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: win.is_minimized ? "minus.square" : (win.is_fullscreen ? "arrow.up.left.and.arrow.down.right" : "macwindow"))
                                        .font(.system(size: 11))
                                        .foregroundStyle(isSelected ? OpenUUTheme.liveDot : OpenUUTheme.textSecondary)
                                    Text(titleText)
                                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                                        .foregroundStyle(OpenUUTheme.textPrimary)
                                        .lineLimit(1)
                                    if win.is_minimized {
                                        windowStateTag(L10n.t("ws.win_minimized"))
                                    } else if win.is_fullscreen {
                                        windowStateTag(L10n.t("ws.win_fullscreen"))
                                    } else if !win.location_hint.isEmpty {
                                        windowStateTag(L10n.translateCoreMessage(win.location_hint))
                                    }
                                    Spacer(minLength: 2)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if win.window_id != 0 {
                                Button {
                                    viewModel.performRemoteAppAction(
                                        action: RemoteAppActionCode.closeWindow,
                                        bundleID: app.bundle_id,
                                        pid: app.pid,
                                        windowID: win.window_id
                                    )
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(OpenUUTheme.textMuted)
                                        .frame(width: 22, height: 22)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.t("a11y.close_window"))
                            }
                        }
                        .padding(.leading, 8)
                        .padding(.trailing, 4)
                        .padding(.vertical, 5)
                        .background(
                            isSelected ? OpenUUTheme.activeTab : OpenUUTheme.elevated,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                    }
                }
            }
        }
        .padding(10)
        .background(OpenUUTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(isPinned ? OpenUUTheme.popoverBorder : OpenUUTheme.hairline, lineWidth: 0.5)
        )
    }

    private func windowStateTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(OpenUUTheme.textSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(OpenUUTheme.keycap, in: Capsule())
    }

    private func allAppsIconGrid(apps: [RemoteAppSummary]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
            ForEach(apps) { app in
                let isPinned = viewModel.isAppPinned(app.bundle_id)
                Button {
                    viewModel.openRemoteApp(bundleID: app.bundle_id, appName: app.name)
                } label: {
                    VStack(spacing: 7) {
                        ZStack(alignment: .topTrailing) {
                            appIconView(app, size: 46)
                            if app.window_count > 1 {
                                Text("\(app.window_count)")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundStyle(OpenUUTheme.background)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(OpenUUTheme.primaryCTA, in: Capsule())
                                    .offset(x: 6, y: -4)
                            } else if isPinned {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(OpenUUTheme.liveDot)
                                    .offset(x: 5, y: -3)
                            }
                        }

                        Text(app.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(OpenUUTheme.textPrimary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 96)
                    .padding(8)
                    .background(OpenUUTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(isPinned ? OpenUUTheme.popoverBorder : OpenUUTheme.hairline, lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        viewModel.togglePinApp(app.bundle_id)
                    } label: {
                        Label(
                            isPinned ? L10n.t("ws.unpin_app") : L10n.t("ws.pin_app"),
                            systemImage: isPinned ? "pin.slash" : "pin"
                        )
                    }
                    if !app.is_installed_only && !viewModel.isRemoteAndroidHost {
                        Button {
                            viewModel.performRemoteAppAction(
                                action: RemoteAppActionCode.newWindow,
                                bundleID: app.bundle_id,
                                pid: app.pid
                            )
                        } label: {
                            Label(L10n.t("ws.new_window"), systemImage: "plus.rectangle")
                        }
                        if !app.cannot_quit {
                            Button(role: .destructive) {
                                viewModel.performRemoteAppAction(
                                    action: RemoteAppActionCode.quitApp,
                                    bundleID: app.bundle_id,
                                    pid: app.pid
                                )
                            } label: {
                                Label(L10n.t("ws.quit_app"), systemImage: "xmark.circle")
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Session Control Sheet

private struct SessionControlSheet: View {
    @ObservedObject var viewModel: MobileSessionViewModel
    let hostName: String
    let isLandscape: Bool
    let viewportSize: CGSize
    let onPickFile: () -> Void
    let onOpenGestureGuide: () -> Void
    let onOpenGlobalSettings: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Header
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(OpenUUTheme.liveDot)
                                .frame(width: 8, height: 8)
                            Text(hostName)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(OpenUUTheme.textPrimary)
                                .lineLimit(1)
                        }
                        if !viewModel.linkBadge.isEmpty {
                            Text(viewModel.linkBadge)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(OpenUUTheme.textSecondary)
                        }
                    }
                    Spacer()
                    Button(action: onOpenGlobalSettings) {
                        HStack(spacing: 5) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 12, weight: .medium))
                            Text(L10n.t("settings.title"))
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(OpenUUTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Keep all quality labels readable in narrow sheets and longer locales.
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.t("ws.quality_header"))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(OpenUUTheme.textPrimary)
                        Spacer()
                        let tel = viewModel.videoTelemetry
                        if viewModel.selectedWindowID != 0 && tel.encodedWidth > 0 && tel.encodedHeight > 0 {
                            Text(
                                String(
                                    format: "%@ · %dx%d · %dfps · %.1fMbps",
                                    tel.codecName,
                                    tel.encodedWidth,
                                    tel.encodedHeight,
                                    tel.fps,
                                    tel.bitrateMbps
                                )
                            )
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(OpenUUTheme.liveDot)
                        }
                    }

                    let qualityPicker = Picker(L10n.t("ws.quality_picker"), selection: $viewModel.streamQualityPreset) {
                        ForEach(StreamQualityPreset.allCases) { preset in
                            Text(preset.shortLabel).tag(preset)
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        qualityPicker.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                        qualityPicker.pickerStyle(.menu)
                    }

                    Text(viewModel.streamQualityPreset.detailLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(OpenUUTheme.textSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                )

                // Axis 1: Orthogonal Window Layout Mode (Preserve vs Snug In-Place Fit)
                if !viewModel.isRemoteAndroidHost {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text(L10n.t("layout.header"))
                                .font(.system(size: 13.5, weight: .medium))
                                .foregroundStyle(OpenUUTheme.textPrimary)
                            Spacer()
                            if viewModel.effectiveWindowLayoutIsAdaptive {
                                Text(L10n.f("snug.density_width_hint", viewModel.windowDensityPercent, viewModel.estimatedRemoteLogicalWidthPt))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(OpenUUTheme.liveDot)
                            }
                        }

                        if viewModel.isFullDesktopActive {
                            Text(L10n.t("layout.full_desktop_note"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(OpenUUTheme.textSecondary)
                        } else {
                            Picker(L10n.t("layout.header"), selection: $viewModel.windowLayoutMode) {
                                ForEach(RemoteWindowLayoutMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)

                            if !viewModel.activeWindowBundleID.isEmpty {
                                Toggle(
                                    L10n.t("layout.exclude_this_app"),
                                    isOn: Binding(
                                        get: { viewModel.isCurrentAppExcludedFromAdaptive },
                                        set: { _ in viewModel.toggleExcludeCurrentAppFromAdaptive() }
                                    )
                                )
                                .font(.system(size: 12.5))
                                .foregroundStyle(OpenUUTheme.textPrimary)
                                .tint(OpenUUTheme.warning)
                            }

                            if viewModel.effectiveWindowLayoutIsAdaptive {
                                Text(L10n.t("ws.touch_fit_desc"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(OpenUUTheme.textSecondary)

                                // Quick 3-Preset Density + Fine 5% Stepper
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(L10n.t("snug.density_label"))
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(OpenUUTheme.textPrimary)
                                        Spacer()
                                        HStack(spacing: 0) {
                                            Button {
                                                viewModel.adjustWindowDensity(delta: -5)
                                            } label: {
                                                Image(systemName: "minus")
                                                    .font(.system(size: 11, weight: .bold))
                                                    .frame(width: 30, height: 26)
                                            }
                                            .disabled(viewModel.windowDensityPercent <= 75)

                                            Button {
                                                viewModel.setWindowDensityPercent(100)
                                            } label: {
                                                Text("\(viewModel.windowDensityPercent)%")
                                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                                    .frame(minWidth: 44, minHeight: 26)
                                            }

                                            Button {
                                                viewModel.adjustWindowDensity(delta: 5)
                                            } label: {
                                                Image(systemName: "plus")
                                                    .font(.system(size: 11, weight: .bold))
                                                    .frame(width: 30, height: 26)
                                            }
                                            .disabled(viewModel.windowDensityPercent >= 150)
                                        }
                                        .foregroundStyle(OpenUUTheme.textPrimary)
                                        .background(OpenUUTheme.keycap, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    }

                                    HStack(spacing: 6) {
                                        ForEach([(85, L10n.t("snug.density_compact")), (100, L10n.t("snug.density_standard")), (125, L10n.t("snug.density_large"))], id: \.0) { pct, title in
                                            let selected = viewModel.windowDensityPercent == pct
                                            Button {
                                                viewModel.setWindowDensityPercent(pct)
                                            } label: {
                                                Text(title)
                                                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                                    .foregroundStyle(selected ? OpenUUTheme.textPrimary : OpenUUTheme.textSecondary)
                                                    .frame(maxWidth: .infinity)
                                                    .padding(.vertical, 6)
                                                    .background(
                                                        selected ? OpenUUTheme.activeTab : OpenUUTheme.barBg,
                                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    )
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                            .stroke(selected ? OpenUUTheme.popoverBorder : OpenUUTheme.hairline, lineWidth: 0.5)
                                                    )
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }

                                // Remote Font Size Stepper (A- / A+)
                                if viewModel.selectedWindowID != 0 {
                                    HStack {
                                        Text(L10n.t("ws.font_zoom_label"))
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(OpenUUTheme.textPrimary)
                                        Spacer()
                                        HStack(spacing: 0) {
                                            Button {
                                                viewModel.adjustRemoteFontZoom(delta: -1)
                                            } label: {
                                                Text("A−")
                                                    .font(.system(size: 12.5, weight: .bold))
                                                    .frame(width: 36, height: 28)
                                            }

                                            Button {
                                                viewModel.resetRemoteFontZoom()
                                            } label: {
                                                let step = viewModel.currentFontZoomOffset
                                                let text = step == 0 ? L10n.t("ws.font_zoom_reset") : (step > 0 ? "+\(step)" : "\(step)")
                                                Text(text)
                                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                                    .frame(minWidth: 44, minHeight: 28)
                                            }

                                            Button {
                                                viewModel.adjustRemoteFontZoom(delta: 1)
                                            } label: {
                                                Text("A+")
                                                    .font(.system(size: 12.5, weight: .bold))
                                                    .frame(width: 36, height: 28)
                                            }
                                        }
                                        .foregroundStyle(OpenUUTheme.textPrimary)
                                        .background(OpenUUTheme.keycap, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                                        )
                                    }
                                }
                            }

                            Button {
                                viewModel.forceRestoreAllHostWindows()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.uturn.backward.square")
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(L10n.t("layout.restore_now"))
                                        .font(.system(size: 12.5, weight: .medium))
                                }
                                .foregroundStyle(OpenUUTheme.textPrimary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(OpenUUTheme.keycap, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                    )
                }

                // Axis 2: Orthogonal Touch Gesture Mode & Video Fit Mode
                VStack(alignment: .leading, spacing: 10) {
                    Picker(
                        L10n.t("ws.touch_picker"),
                        selection: Binding(
                            get: { viewModel.touchMode },
                            set: { viewModel.setUserTouchMode($0) }
                        )
                    ) {
                        if !viewModel.isRemoteAndroidHost {
                            Text(TouchControlMode.snugTouch.label).tag(TouchControlMode.snugTouch)
                        }
                        Text(TouchControlMode.trackpad.label).tag(TouchControlMode.trackpad)
                        Text(TouchControlMode.directTouch.label).tag(TouchControlMode.directTouch)
                    }
                    .pickerStyle(.segmented)

                    Picker(L10n.t("ws.fit_picker"), selection: $viewModel.videoFitMode) {
                        Text(VideoFitMode.fit.fullLabel).tag(VideoFitMode.fit)
                        Text(VideoFitMode.fill.fullLabel).tag(VideoFitMode.fill)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: viewModel.videoFitMode) { _, mode in
                        viewModel.videoRenderer.setVideoFitMode(mode)
                    }
                }

                // Zoom Stepper Row
                HStack {
                    Text(L10n.t("ws.zoom_label"))
                        .font(.system(size: 13.5))
                        .foregroundStyle(OpenUUTheme.textPrimary)
                    Spacer()
                    HStack(spacing: 0) {
                        Button {
                            viewModel.zoomOut()
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 34, height: 30)
                        }
                        .disabled(viewModel.canvasZoomScale <= 1.01)

                        Button {
                            viewModel.resetZoom()
                        } label: {
                            Text("\(Int((viewModel.canvasZoomScale * 100).rounded()))%")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .frame(minWidth: 46, minHeight: 30)
                        }

                        Button {
                            viewModel.zoomIn()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 34, height: 30)
                        }
                        .disabled(viewModel.canvasZoomScale >= 4.99)
                    }
                    .foregroundStyle(OpenUUTheme.textPrimary)
                    .background(OpenUUTheme.keycap, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                    )
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                )

                // Toggles Card
                VStack(spacing: 0) {
                    sheetToggleRow(L10n.t("ws.toggle_audio"), isOn: $viewModel.remoteAudioEnabled)
                    sheetDivider
                    sheetToggleRow(L10n.t("ws.toggle_mute_host"), isOn: $viewModel.muteHostAudio)
                        .disabled(!viewModel.remoteAudioEnabled)
                    sheetDivider
                    sheetToggleRow(L10n.t("ws.toggle_pin_bar"), isOn: $viewModel.pinLandscapeTabBar)
                    if !isLandscape && viewModel.selectedWindowID != 0 {
                        sheetDivider
                        sheetToggleRow(L10n.t("ws.toggle_fullscreen"), isOn: $viewModel.manualFullscreen)
                    }
                    sheetDivider
                    sheetToggleRow(L10n.t("ws.toggle_hud"), isOn: $viewModel.showDebugHUD)
                }
                .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                )

                // Actions Card
                VStack(spacing: 0) {
                    sheetActionRow(icon: "arrow.up.doc", title: L10n.t("ws.action_send_file"), action: onPickFile)
                    sheetDivider
                    sheetActionRow(icon: "doc.on.clipboard", title: L10n.t("ws.action_sync_clip")) {
                        viewModel.pushLocalClipboardToHost(silent: false)
                        dismiss()
                    }
                    if viewModel.selectedWindowID != 0 {
                        sheetDivider
                        sheetActionRow(icon: "arrow.up.left.and.arrow.down.right", title: L10n.t("ws.action_resize_win")) {
                            let w = Float(min(max(viewportSize.width, 480), 1920))
                            let h = Float(min(max(viewportSize.height, 360), 1440))
                            viewModel.resizeActiveWindow(width: w, height: h)
                            dismiss()
                        }
                        sheetDivider
                        sheetActionRow(icon: "arrow.clockwise", title: L10n.t("ws.action_keyframe")) {
                            viewModel.requestKeyframeNow()
                            dismiss()
                        }
                    }
                    sheetDivider
                    sheetActionRow(icon: "slider.horizontal.3", title: L10n.t("settings.title"), action: onOpenGlobalSettings)
                    sheetDivider
                    sheetActionRow(icon: "questionmark.circle", title: L10n.t("ws.action_gestures"), action: onOpenGestureGuide)
                    sheetDivider
                    sheetActionRow(icon: "chevron.left", title: L10n.t("ws.action_back_hosts")) {
                        dismiss()
                        viewModel.selectedTab = .connect
                    }
                }
                .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                )

                // Destructive Disconnect
                Button {
                    dismiss()
                    viewModel.disconnect()
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "power")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(L10n.t("ws.action_disconnect"))
                            .font(.system(size: 14, weight: .semibold))
                    }
                    .foregroundStyle(OpenUUTheme.destructive)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(OpenUUTheme.dangerSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(OpenUUTheme.dangerBorder, lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 26)
        }
        .background(OpenUUTheme.surface.ignoresSafeArea())
    }

    private var sheetDivider: some View {
        Rectangle()
            .fill(OpenUUTheme.divider)
            .frame(height: 0.5)
            .padding(.leading, 12)
    }

    private func sheetToggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(.system(size: 13.5))
            .foregroundStyle(OpenUUTheme.textPrimary)
            .tint(OpenUUTheme.liveDot)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
    }

    private func sheetActionRow(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(OpenUUTheme.textSecondary)
                    .frame(width: 20)
                Text(title)
                    .font(.system(size: 13.5))
                    .foregroundStyle(OpenUUTheme.textPrimary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Direct System IME Responder & Multi-Row Simulated Mac Keyboard

private struct DirectRemoteIMEHost: UIViewRepresentable {
    let imeRequested: Bool
    let imeRequestSeq: Int
    let hardwareCaptureActive: Bool
    let onCommitText: (String) -> Void
    let onBackspace: (Bool) -> Void
    let onReturnKey: () -> Void
    let onHardwareKeyEvent: (UInt32, Bool, Bool, UInt32?) -> Void
    let onComposingPreview: (String) -> Void
    let onEditingChanged: (Bool) -> Void

    func makeUIView(context: Context) -> DirectRemoteIMETextField {
        let tf = DirectRemoteIMETextField()
        applyCallbacks(to: tf)
        return tf
    }

    func updateUIView(_ uiView: DirectRemoteIMETextField, context: Context) {
        applyCallbacks(to: uiView)
        let shouldBeFirstResponder = imeRequested || hardwareCaptureActive
        if imeRequested {
            if uiView.lastShownSeq != imeRequestSeq || !uiView.isFirstResponder {
                uiView.lastShownSeq = imeRequestSeq
                uiView.wasRequested = true
                DispatchQueue.main.async {
                    if uiView.window != nil && !uiView.isFirstResponder {
                        _ = uiView.becomeFirstResponder()
                    }
                    uiView.ensureCursorAtEndIfIdle()
                }
            }
        } else if shouldBeFirstResponder {
            uiView.wasRequested = true
            if !uiView.isFirstResponder {
                DispatchQueue.main.async {
                    if uiView.window != nil && !uiView.isFirstResponder {
                        _ = uiView.becomeFirstResponder()
                    }
                    uiView.ensureCursorAtEndIfIdle()
                }
            }
        } else if uiView.wasRequested || uiView.isFirstResponder {
            uiView.wasRequested = false
            DispatchQueue.main.async {
                if uiView.isFirstResponder {
                    _ = uiView.resignFirstResponder()
                }
            }
        }
    }

    static func dismantleUIView(_ uiView: DirectRemoteIMETextField, coordinator: ()) {
        uiView.releaseAllActiveHardwarePresses()
        if uiView.isFirstResponder {
            _ = uiView.resignFirstResponder()
        }
    }

    private func applyCallbacks(to tf: DirectRemoteIMETextField) {
        tf.onCommitText = onCommitText
        tf.onBackspace = onBackspace
        tf.onReturnKey = onReturnKey
        tf.onHardwareKeyEvent = onHardwareKeyEvent
        tf.onComposingPreview = onComposingPreview
        tf.onEditingStateChanged = onEditingChanged
    }
}

private final class DirectRemoteIMETextField: UITextField, UITextFieldDelegate {
    private static let sentinel = "\u{200B}\u{200B}\u{200B}\u{200B}"

    var onCommitText: ((String) -> Void)?
    var onBackspace: ((Bool) -> Void)?
    var onReturnKey: (() -> Void)?
    var onHardwareKeyEvent: ((UInt32, Bool, Bool, UInt32?) -> Void)?
    var onComposingPreview: ((String) -> Void)?
    var onEditingStateChanged: ((Bool) -> Void)?

    var lastShownSeq: Int = -1
    var wasRequested: Bool = false
    private var internalMutation: Bool = false
    private var committedPrefixLength: Int = 0
    private var activeHardwarePresses: [UIKeyboardHIDUsage: (keyCode: UInt32, mods: UInt32)] = [:]

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .clear
        textColor = .clear
        tintColor = .clear
        autocapitalizationType = .none
        autocorrectionType = .default
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        returnKeyType = .default
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        resetToSentinel()
        addTarget(self, action: #selector(handleEditingChanged), for: .editingChanged)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInputModeDidChange),
            name: UITextInputMode.currentInputModeDidChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func releaseAllActiveHardwarePresses() {
        guard !activeHardwarePresses.isEmpty else { return }
        let entries = Array(activeHardwarePresses.values)
        activeHardwarePresses.removeAll()
        for entry in entries {
            onHardwareKeyEvent?(entry.keyCode, false, false, entry.mods != 0 ? entry.mods : nil)
        }
    }

    override func deleteBackward() {
        if markedTextRange != nil {
            super.deleteBackward()
            emitMarkedPreview()
            return
        }
        resetToSentinel()
        onBackspace?(false)
    }

    private static func mapSpecialHIDUsage(_ usage: UIKeyboardHIDUsage) -> UInt32? {
        switch usage {
        case .keyboardReturnOrEnter, .keypadEnter: return MacKeyCodes.returnKey
        case .keyboardSpacebar: return MacKeyCodes.space
        case .keyboardEscape: return MacKeyCodes.escape
        case .keyboardTab: return MacKeyCodes.tab
        case .keyboardDeleteOrBackspace: return MacKeyCodes.delete
        case .keyboardDeleteForward: return MacKeyCodes.forwardDelete
        case .keyboardLeftArrow: return MacKeyCodes.left
        case .keyboardRightArrow: return MacKeyCodes.right
        case .keyboardUpArrow: return MacKeyCodes.up
        case .keyboardDownArrow: return MacKeyCodes.down
        case .keyboardHome: return MacKeyCodes.home
        case .keyboardEnd: return MacKeyCodes.end
        case .keyboardPageUp: return MacKeyCodes.pageUp
        case .keyboardPageDown: return MacKeyCodes.pageDown
        case .keyboardF1: return MacKeyCodes.f1
        case .keyboardF2: return MacKeyCodes.f2
        case .keyboardF3: return MacKeyCodes.f3
        case .keyboardF4: return MacKeyCodes.f4
        case .keyboardF5: return MacKeyCodes.f5
        case .keyboardF6: return MacKeyCodes.f6
        case .keyboardF7: return MacKeyCodes.f7
        case .keyboardF8: return MacKeyCodes.f8
        case .keyboardF9: return MacKeyCodes.f9
        case .keyboardF10: return MacKeyCodes.f10
        case .keyboardF11: return MacKeyCodes.f11
        case .keyboardF12: return MacKeyCodes.f12
        default: return nil
        }
    }

    private static func mapShortcutHIDUsage(_ usage: UIKeyboardHIDUsage, fallbackChar: Character?) -> UInt32? {
        switch usage {
        case .keyboardA: return MacKeyCodes.a
        case .keyboardB: return MacKeyCodes.b
        case .keyboardC: return MacKeyCodes.c
        case .keyboardD: return MacKeyCodes.d
        case .keyboardE: return MacKeyCodes.e
        case .keyboardF: return MacKeyCodes.f
        case .keyboardG: return MacKeyCodes.g
        case .keyboardH: return MacKeyCodes.h
        case .keyboardI: return MacKeyCodes.i
        case .keyboardJ: return MacKeyCodes.j
        case .keyboardK: return MacKeyCodes.k
        case .keyboardL: return MacKeyCodes.l
        case .keyboardM: return MacKeyCodes.m
        case .keyboardN: return MacKeyCodes.n
        case .keyboardO: return MacKeyCodes.o
        case .keyboardP: return MacKeyCodes.p
        case .keyboardQ: return MacKeyCodes.q
        case .keyboardR: return MacKeyCodes.r
        case .keyboardS: return MacKeyCodes.s
        case .keyboardT: return MacKeyCodes.t
        case .keyboardU: return MacKeyCodes.u
        case .keyboardV: return MacKeyCodes.v
        case .keyboardW: return MacKeyCodes.w
        case .keyboardX: return MacKeyCodes.x
        case .keyboardY: return MacKeyCodes.y
        case .keyboardZ: return MacKeyCodes.z
        case .keyboard0, .keypad0: return MacKeyCodes.num0
        case .keyboard1, .keypad1: return MacKeyCodes.num1
        case .keyboard2, .keypad2: return MacKeyCodes.num2
        case .keyboard3, .keypad3: return MacKeyCodes.num3
        case .keyboard4, .keypad4: return MacKeyCodes.num4
        case .keyboard5, .keypad5: return MacKeyCodes.num5
        case .keyboard6, .keypad6: return MacKeyCodes.num6
        case .keyboard7, .keypad7: return MacKeyCodes.num7
        case .keyboard8, .keypad8: return MacKeyCodes.num8
        case .keyboard9, .keypad9: return MacKeyCodes.num9
        case .keyboardSpacebar: return MacKeyCodes.space
        case .keyboardHyphen, .keypadHyphen: return MacKeyCodes.minus
        case .keyboardEqualSign, .keypadEqualSign: return MacKeyCodes.equal
        case .keyboardOpenBracket: return MacKeyCodes.leftBracket
        case .keyboardCloseBracket: return MacKeyCodes.rightBracket
        case .keyboardBackslash: return MacKeyCodes.backslash
        case .keyboardSemicolon: return MacKeyCodes.semicolon
        case .keyboardQuote: return MacKeyCodes.quote
        case .keyboardGraveAccentAndTilde: return MacKeyCodes.grave
        case .keyboardComma: return MacKeyCodes.comma
        case .keyboardPeriod, .keypadPeriod: return MacKeyCodes.period
        case .keyboardSlash, .keypadSlash: return MacKeyCodes.slash
        default:
            if let ch = fallbackChar, let (code, _) = MacKeyCodes.asciiToKeyAndShift(ch) {
                return code
            }
            return nil
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        // Prevent UIKit's standard editing commands (`selectAll:`, `copy:`, `cut:`, `paste:`) on the hidden
        // sentinel field from intercepting `⌘A` / `⌘C` / `⌘X` / `⌘V` instead of forwarding them to the remote Host.
        false
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard markedTextRange == nil else {
            super.pressesBegan(presses, with: event)
            return
        }
        var unhandled = Set<UIPress>()
        for press in presses {
            guard let key = press.key else {
                unhandled.insert(press)
                continue
            }
            var mods: UInt32 = 0
            if key.modifierFlags.contains(.shift) { mods |= MacModifiers.shift }
            if key.modifierFlags.contains(.control) { mods |= MacModifiers.control }
            if key.modifierFlags.contains(.alternate) { mods |= MacModifiers.option }
            if key.modifierFlags.contains(.command) { mods |= MacModifiers.command }
            let explicitMods: UInt32? = mods != 0 ? mods : nil

            if let special = Self.mapSpecialHIDUsage(key.keyCode) {
                resetToSentinel()
                let isRepeat = activeHardwarePresses[key.keyCode] != nil
                activeHardwarePresses[key.keyCode] = (special, mods)
                onHardwareKeyEvent?(special, true, isRepeat, explicitMods)
            } else if (mods & (MacModifiers.command | MacModifiers.control | MacModifiers.option)) != 0,
                      let code = Self.mapShortcutHIDUsage(key.keyCode, fallbackChar: key.charactersIgnoringModifiers.first) {
                resetToSentinel()
                let isRepeat = activeHardwarePresses[key.keyCode] != nil
                activeHardwarePresses[key.keyCode] = (code, mods)
                onHardwareKeyEvent?(code, true, isRepeat, mods)
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            if let usage = press.key?.keyCode {
                if let entry = activeHardwarePresses.removeValue(forKey: usage) {
                    onHardwareKeyEvent?(entry.keyCode, false, false, entry.mods != 0 ? entry.mods : nil)
                    continue
                }
                if usage == .keyboardLeftGUI || usage == .keyboardRightGUI {
                    let cmdUsages = activeHardwarePresses.compactMap { ($0.value.mods & MacModifiers.command) != 0 ? $0.key : nil }
                    for cmdUsage in cmdUsages {
                        if let entry = activeHardwarePresses.removeValue(forKey: cmdUsage) {
                            onHardwareKeyEvent?(entry.keyCode, false, false, entry.mods != 0 ? entry.mods : nil)
                        }
                    }
                }
            }
            unhandled.insert(press)
        }
        if !unhandled.isEmpty {
            super.pressesEnded(unhandled, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for press in presses {
            if let usage = press.key?.keyCode, let entry = activeHardwarePresses.removeValue(forKey: usage) {
                onHardwareKeyEvent?(entry.keyCode, false, false, entry.mods != 0 ? entry.mods : nil)
            } else {
                unhandled.insert(press)
            }
        }
        if !unhandled.isEmpty {
            super.pressesCancelled(unhandled, with: event)
        }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if markedTextRange != nil {
            return true
        }
        resetToSentinel()
        onReturnKey?()
        return false
    }

    func textFieldDidBeginEditing(_ textField: UITextField) {
        ensureCursorAtEndIfIdle()
        onEditingStateChanged?(true)
    }

    func textFieldDidEndEditing(_ textField: UITextField) {
        flushCommittedTextIfIdle(allowReset: true)
        onComposingPreview?("")
        onEditingStateChanged?(false)
    }

    func resetToSentinel() {
        internalMutation = true
        defer { internalMutation = false }
        committedPrefixLength = 0
        text = Self.sentinel
        let end = endOfDocument
        selectedTextRange = textRange(from: end, to: end)
    }

    func ensureCursorAtEndIfIdle() {
        guard markedTextRange == nil else { return }
        internalMutation = true
        defer { internalMutation = false }
        if (text ?? "").isEmpty {
            committedPrefixLength = 0
            text = Self.sentinel
        }
        let end = endOfDocument
        selectedTextRange = textRange(from: end, to: end)
    }

    private func isDictatingNow() -> Bool {
        textInputMode?.primaryLanguage == "dictation"
    }

    override func unmarkText() {
        super.unmarkText()
        // UIKit does NOT fire `.editingChanged` when `unmarkText()` commits marked text without changing
        // `text` (used by iOS Dictation and third-party voice IMEs). Flush any newly unmarked text now.
        flushCommittedTextIfIdle(allowReset: !isDictatingNow())
    }

    override func insertDictationResult(_ dictationResult: [UIDictationPhrase]) {
        let phrase = dictationResult.map(\.text).joined()
        if !phrase.isEmpty {
            onComposingPreview?("")
            onCommitText?(phrase)
            if !isDictatingNow() {
                resetToSentinel()
            }
            return
        }
        super.insertDictationResult(dictationResult)
        flushCommittedTextIfIdle(allowReset: !isDictatingNow())
    }

    @objc private func handleInputModeDidChange() {
        guard !isDictatingNow() else { return }
        flushCommittedTextIfIdle(allowReset: true)
    }

    private func emitMarkedPreview() {
        if let range = markedTextRange {
            let raw = (text(in: range) ?? "").replacingOccurrences(of: "\u{200B}", with: "")
            onComposingPreview?(raw)
        } else {
            onComposingPreview?("")
        }
    }

    @objc private func handleEditingChanged() {
        flushCommittedTextIfIdle(allowReset: !isDictatingNow())
    }

    private func flushCommittedTextIfIdle(allowReset: Bool) {
        guard !internalMutation else { return }
        if markedTextRange != nil {
            emitMarkedPreview()
            return
        }
        onComposingPreview?("")

        let raw = text ?? ""
        var sentinelCount = 0
        var committed = ""
        for ch in raw {
            if ch == "\u{200B}" {
                sentinelCount += 1
            } else {
                committed.append(ch)
            }
        }

        if !committed.isEmpty {
            if allowReset {
                let pending: String
                if committedPrefixLength > 0 && committed.count >= committedPrefixLength {
                    pending = String(committed.dropFirst(committedPrefixLength))
                } else {
                    pending = committed
                }
                resetToSentinel()
                if !pending.isEmpty {
                    onCommitText?(pending)
                }
            } else {
                // During active iOS Dictation, avoid mutating `self.text` (which aborts UIDictationController);
                // stream only the newly appended suffix and reset once dictation ends.
                if committed.count > committedPrefixLength {
                    let delta = String(committed.dropFirst(committedPrefixLength))
                    committedPrefixLength = committed.count
                    if !delta.isEmpty {
                        onCommitText?(delta)
                    }
                } else if committed.count < committedPrefixLength {
                    let deletes = min(max(committedPrefixLength - committed.count, 1), 8)
                    committedPrefixLength = committed.count
                    for idx in 0..<deletes {
                        onBackspace?(idx > 0 || deletes > 1)
                    }
                }
            }
        } else if sentinelCount < 4 {
            let deletes = min(max(4 - sentinelCount, 1), 8)
            if allowReset {
                resetToSentinel()
            } else {
                committedPrefixLength = 0
            }
            for idx in 0..<deletes {
                onBackspace?(idx > 0 || deletes > 1)
            }
        } else if allowReset && raw != Self.sentinel {
            resetToSentinel()
        }
    }
}

private enum IOSSimKeyPage: String, CaseIterable, Identifiable {
    case main
    case combos
    case fkeys

    var id: String { rawValue }

    var label: String {
        switch self {
        case .main: return L10n.t("kbd.page_main")
        case .combos: return L10n.t("kbd.page_combos")
        case .fkeys: return "F1-F12"
        }
    }
}

private struct IOSSimComboDef: Identifiable {
    let keyHint: String
    let subtitleKey: String
    let keyCode: UInt32
    let modifiers: UInt32
    var id: String { keyHint }
    var subtitle: String { L10n.t(subtitleKey) }
}

private let IOSSimComboRows: [[IOSSimComboDef]] = [
    [
        IOSSimComboDef(keyHint: "⌘A", subtitleKey: "kbd.select_all", keyCode: MacKeyCodes.a, modifiers: MacModifiers.command),
        IOSSimComboDef(keyHint: "⌘S", subtitleKey: "kbd.save", keyCode: MacKeyCodes.s, modifiers: MacModifiers.command),
        IOSSimComboDef(keyHint: "⌘F", subtitleKey: "kbd.find", keyCode: MacKeyCodes.f, modifiers: MacModifiers.command),
        IOSSimComboDef(keyHint: "⌘R", subtitleKey: "kbd.refresh", keyCode: MacKeyCodes.r, modifiers: MacModifiers.command),
    ],
    [
        IOSSimComboDef(keyHint: "⌘T", subtitleKey: "kbd.new_tab", keyCode: MacKeyCodes.t, modifiers: MacModifiers.command),
        IOSSimComboDef(keyHint: "⌘W", subtitleKey: "kbd.close_win", keyCode: MacKeyCodes.w, modifiers: MacModifiers.command),
        IOSSimComboDef(keyHint: "⌘N", subtitleKey: "kbd.new_doc", keyCode: MacKeyCodes.n, modifiers: MacModifiers.command),
        IOSSimComboDef(keyHint: "⌘Space", subtitleKey: "kbd.search", keyCode: MacKeyCodes.space, modifiers: MacModifiers.command),
    ],
    [
        IOSSimComboDef(keyHint: "⌘Tab", subtitleKey: "kbd.switch_app", keyCode: MacKeyCodes.tab, modifiers: MacModifiers.command),
        IOSSimComboDef(keyHint: "⌃←", subtitleKey: "kbd.left_space", keyCode: MacKeyCodes.left, modifiers: MacModifiers.control),
        IOSSimComboDef(keyHint: "⌃→", subtitleKey: "kbd.right_space", keyCode: MacKeyCodes.right, modifiers: MacModifiers.control),
        IOSSimComboDef(keyHint: "⌃↑", subtitleKey: "kbd.mission_ctrl", keyCode: MacKeyCodes.up, modifiers: MacModifiers.control),
    ],
]

private struct MacKeyboardAndIMEDock: View {
    @ObservedObject var viewModel: MobileSessionViewModel
    let isIMEActive: Bool
    let composingPreview: String
    let onToggleIME: () -> Void
    let onCloseDock: () -> Void

    @AppStorage("openuu.simKeyboardExpanded") private var isExpanded: Bool = true
    @State private var activePage: IOSSimKeyPage = .main

    var body: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(OpenUUTheme.divider)
                .frame(height: 0.5)

            if !isExpanded && !composingPreview.isEmpty {
                HStack {
                    Text(L10n.f("kbd.composing", composingPreview))
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(OpenUUTheme.liveDot)
                        .lineLimit(1)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.top, 4)
            }

            if !isExpanded {
                // Collapsed single-row bar (even full-width tap targets, no horizontal scroll)
                HStack(spacing: 4) {
                    IOSSimKeyCap(label: "Esc", height: 36) { rep in
                        viewModel.sendKeyTap(keyCode: MacKeyCodes.escape, isRepeat: rep)
                    }
                    IOSSimKeyCap(label: "Tab", height: 36) { rep in
                        viewModel.sendKeyTap(keyCode: MacKeyCodes.tab, isRepeat: rep)
                    }
                    IOSSimKeyCap(
                        label: "⌘",
                        active: (viewModel.stickyModifiers & MacModifiers.command) != 0,
                        height: 36
                    ) { _ in
                        viewModel.toggleStickyModifier(MacModifiers.command)
                    }
                    IOSSimKeyCap(
                        label: "⌃",
                        active: (viewModel.stickyModifiers & MacModifiers.control) != 0,
                        height: 36
                    ) { _ in
                        viewModel.toggleStickyModifier(MacModifiers.control)
                    }
                    IOSSimKeyCap(
                        label: "⌥",
                        active: (viewModel.stickyModifiers & MacModifiers.option) != 0,
                        height: 36
                    ) { _ in
                        viewModel.toggleStickyModifier(MacModifiers.option)
                    }
                    IOSSimKeyCap(
                        label: "⇧",
                        active: (viewModel.stickyModifiers & MacModifiers.shift) != 0,
                        height: 36
                    ) { _ in
                        viewModel.toggleStickyModifier(MacModifiers.shift)
                    }
                    IOSSimKeyCap(label: "⌫", repeatable: true, height: 36) { rep in
                        viewModel.sendKeyTap(keyCode: MacKeyCodes.delete, isRepeat: rep)
                    }

                    Button(action: onToggleIME) {
                        Image(systemName: isIMEActive ? "keyboard.chevron.compact.down" : "keyboard")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(isIMEActive ? OpenUUTheme.background : OpenUUTheme.textPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(
                                isIMEActive ? OpenUUTheme.primaryCTA : OpenUUTheme.elevated,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .stroke(isIMEActive ? OpenUUTheme.primaryCTA : OpenUUTheme.popoverBorder, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        withAnimation(.easeOut(duration: 0.16)) {
                            isExpanded = true
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(L10n.t("kbd.expand"))
                                .font(.system(size: 11.5, weight: .medium))
                            Image(systemName: "chevron.up")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(OpenUUTheme.textPrimary)
                        .padding(.horizontal, 6)
                        .frame(height: 36)
                        .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(OpenUUTheme.popoverBorder, lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
            } else {
                // Expanded multi-row Mac auxiliary keyboard
                VStack(spacing: 5) {
                    // Header control bar
                    HStack(spacing: 5) {
                        ForEach(IOSSimKeyPage.allCases) { page in
                            let selected = (activePage == page)
                            Button {
                                activePage = page
                            } label: {
                                Text(page.label)
                                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? OpenUUTheme.textPrimary : OpenUUTheme.textSecondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4.5)
                                    .background(
                                        selected ? OpenUUTheme.activeTab : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .stroke(selected ? OpenUUTheme.popoverBorder : OpenUUTheme.hairline, lineWidth: 0.5)
                                    )
                            }
                            .buttonStyle(.plain)
                        }

                        if !composingPreview.isEmpty {
                            Text(composingPreview)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(OpenUUTheme.liveDot)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Spacer(minLength: 2)
                        }

                        Button(action: onToggleIME) {
                            HStack(spacing: 3) {
                                Image(systemName: isIMEActive ? "keyboard.chevron.compact.down" : "keyboard")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text(isIMEActive ? L10n.t("kbd.hide_ime") : L10n.t("kbd.show_ime"))
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .foregroundStyle(isIMEActive ? OpenUUTheme.background : OpenUUTheme.textPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(
                                isIMEActive ? OpenUUTheme.primaryCTA : OpenUUTheme.elevated,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(isIMEActive ? OpenUUTheme.primaryCTA : OpenUUTheme.popoverBorder, lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(.easeOut(duration: 0.16)) {
                                isExpanded = false
                            }
                        } label: {
                            HStack(spacing: 2) {
                                Text(L10n.t("kbd.collapse"))
                                    .font(.system(size: 11, weight: .medium))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9.5, weight: .bold))
                            }
                            .foregroundStyle(OpenUUTheme.textPrimary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4.5)
                            .background(OpenUUTheme.elevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                            )
                        }
                        .buttonStyle(.plain)

                        Button(action: onCloseDock) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(OpenUUTheme.textSecondary)
                                .frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    switch activePage {
                    case .main:
                        // Row 1: Esc | Tab | Space | ⌫ | ⌦ | ⏎
                        GeometryReader { geo in
                            let spacing: CGFloat = 5
                            let totalSpacing = spacing * 5
                            let avail = max(geo.size.width - totalSpacing, 60)
                            let unit = avail / 7.15
                            HStack(spacing: spacing) {
                                IOSSimKeyCap(label: "Esc") { rep in
                                    viewModel.sendKeyTap(keyCode: MacKeyCodes.escape, isRepeat: rep)
                                }
                                .frame(width: unit * 1.0)

                                IOSSimKeyCap(label: "Tab") { rep in
                                    viewModel.sendKeyTap(keyCode: MacKeyCodes.tab, isRepeat: rep)
                                }
                                .frame(width: unit * 1.0)

                                IOSSimKeyCap(label: L10n.t("kbd.space"), repeatable: true) { rep in
                                    viewModel.sendKeyTap(keyCode: MacKeyCodes.space, isRepeat: rep)
                                }
                                .frame(width: unit * 1.85)

                                IOSSimKeyCap(label: "⌫", repeatable: true) { rep in
                                    viewModel.sendKeyTap(keyCode: MacKeyCodes.delete, isRepeat: rep)
                                }
                                .frame(width: unit * 1.1)

                                IOSSimKeyCap(label: "⌦", repeatable: true) { rep in
                                    viewModel.sendKeyTap(keyCode: MacKeyCodes.forwardDelete, isRepeat: rep)
                                }
                                .frame(width: unit * 0.95)

                                IOSSimKeyCap(label: L10n.t("kbd.return"), emphasized: true) { rep in
                                    viewModel.sendKeyTap(keyCode: MacKeyCodes.returnKey, isRepeat: rep)
                                }
                                .frame(width: unit * 1.25)
                            }
                        }
                        .frame(height: 39)

                        // Row 2: ⌘ | ⌃ | ⌥ | ⇧ | Home | PgUp | ↑ | End (8 equal columns)
                        HStack(spacing: 5) {
                            IOSSimKeyCap(
                                label: "⌘",
                                subtitle: "Cmd",
                                active: (viewModel.stickyModifiers & MacModifiers.command) != 0
                            ) { _ in
                                viewModel.toggleStickyModifier(MacModifiers.command)
                            }
                            IOSSimKeyCap(
                                label: "⌃",
                                subtitle: "Ctrl",
                                active: (viewModel.stickyModifiers & MacModifiers.control) != 0
                            ) { _ in
                                viewModel.toggleStickyModifier(MacModifiers.control)
                            }
                            IOSSimKeyCap(
                                label: "⌥",
                                subtitle: "Opt",
                                active: (viewModel.stickyModifiers & MacModifiers.option) != 0
                            ) { _ in
                                viewModel.toggleStickyModifier(MacModifiers.option)
                            }
                            IOSSimKeyCap(
                                label: "⇧",
                                subtitle: "Shift",
                                active: (viewModel.stickyModifiers & MacModifiers.shift) != 0
                            ) { _ in
                                viewModel.toggleStickyModifier(MacModifiers.shift)
                            }
                            IOSSimKeyCap(label: "Home") { rep in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.home, isRepeat: rep)
                            }
                            IOSSimKeyCap(label: "PgUp", repeatable: true) { rep in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.pageUp, isRepeat: rep)
                            }
                            IOSSimKeyCap(label: "↑", emphasized: true, repeatable: true) { rep in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.up, isRepeat: rep)
                            }
                            IOSSimKeyCap(label: "End") { rep in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.end, isRepeat: rep)
                            }
                        }

                        // Row 3: ⌘C | ⌘V | ⌘X | ⌘Z | PgDn | ← | ↓ | → (Inverted-T arrows aligned with ↑ above!)
                        HStack(spacing: 5) {
                            IOSSimKeyCap(label: "⌘C", subtitle: L10n.t("kbd.copy")) { _ in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.c, explicitModifiers: MacModifiers.command)
                            }
                            IOSSimKeyCap(label: "⌘V", subtitle: L10n.t("kbd.paste")) { _ in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.v, explicitModifiers: MacModifiers.command)
                            }
                            IOSSimKeyCap(label: "⌘X", subtitle: L10n.t("kbd.cut")) { _ in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.x, explicitModifiers: MacModifiers.command)
                            }
                            IOSSimKeyCap(label: "⌘Z", subtitle: L10n.t("kbd.undo")) { _ in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.z, explicitModifiers: MacModifiers.command)
                            }
                            IOSSimKeyCap(label: "PgDn", repeatable: true) { rep in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.pageDown, isRepeat: rep)
                            }
                            IOSSimKeyCap(label: "←", emphasized: true, repeatable: true) { rep in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.left, isRepeat: rep)
                            }
                            IOSSimKeyCap(label: "↓", emphasized: true, repeatable: true) { rep in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.down, isRepeat: rep)
                            }
                            IOSSimKeyCap(label: "→", emphasized: true, repeatable: true) { rep in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.right, isRepeat: rep)
                            }
                        }

                    case .combos:
                        ForEach(Array(IOSSimComboRows.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 5) {
                                ForEach(row) { item in
                                    IOSSimKeyCap(label: item.keyHint, subtitle: item.subtitle) { _ in
                                        viewModel.sendKeyTap(keyCode: item.keyCode, explicitModifiers: item.modifiers)
                                    }
                                }
                            }
                        }

                    case .fkeys:
                        let row1: [(String, UInt32)] = [
                            ("F1", MacKeyCodes.f1), ("F2", MacKeyCodes.f2), ("F3", MacKeyCodes.f3),
                            ("F4", MacKeyCodes.f4), ("F5", MacKeyCodes.f5), ("F6", MacKeyCodes.f6),
                        ]
                        let row2: [(String, UInt32)] = [
                            ("F7", MacKeyCodes.f7), ("F8", MacKeyCodes.f8), ("F9", MacKeyCodes.f9),
                            ("F10", MacKeyCodes.f10), ("F11", MacKeyCodes.f11), ("F12", MacKeyCodes.f12),
                        ]
                        HStack(spacing: 5) {
                            ForEach(row1, id: \.0) { lbl, code in
                                IOSSimKeyCap(label: lbl) { _ in
                                    viewModel.sendKeyTap(keyCode: code)
                                }
                            }
                        }
                        HStack(spacing: 5) {
                            ForEach(row2, id: \.0) { lbl, code in
                                IOSSimKeyCap(label: lbl) { _ in
                                    viewModel.sendKeyTap(keyCode: code)
                                }
                            }
                        }
                        HStack(spacing: 5) {
                            IOSSimKeyCap(label: "⌘[", subtitle: L10n.t("kbd.back")) { _ in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.leftBracket, explicitModifiers: MacModifiers.command)
                            }
                            IOSSimKeyCap(label: "⌘]", subtitle: L10n.t("kbd.forward")) { _ in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.rightBracket, explicitModifiers: MacModifiers.command)
                            }
                            IOSSimKeyCap(label: "⌘⇧Z", subtitle: L10n.t("kbd.redo")) { _ in
                                viewModel.sendKeyTap(
                                    keyCode: MacKeyCodes.z,
                                    explicitModifiers: MacModifiers.command | MacModifiers.shift
                                )
                            }
                            IOSSimKeyCap(label: "⌘Q", subtitle: L10n.t("kbd.quit_app")) { _ in
                                viewModel.sendKeyTap(keyCode: MacKeyCodes.q, explicitModifiers: MacModifiers.command)
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
        }
        .background(OpenUUTheme.barBg)
    }
}

private struct IOSSimKeyCap: View {
    let label: String
    var subtitle: String? = nil
    var active: Bool = false
    var emphasized: Bool = false
    var repeatable: Bool = false
    var height: CGFloat = 39
    let onTrigger: (_ isRepeat: Bool) -> Void

    @State private var isPressed = false
    @State private var repeatTask: Task<Void, Never>?

    var body: some View {
        let bgColor: Color = active
            ? OpenUUTheme.primaryCTA
            : (isPressed ? Color(red: 58 / 255, green: 58 / 255, blue: 68 / 255) : (emphasized ? OpenUUTheme.elevated : OpenUUTheme.keycap))
        let borderColor: Color = active
            ? OpenUUTheme.primaryCTA
            : (emphasized ? OpenUUTheme.popoverBorder : OpenUUTheme.hairline)
        let fgColor: Color = active ? OpenUUTheme.background : OpenUUTheme.textPrimary
        let subColor: Color = active ? OpenUUTheme.background.opacity(0.72) : OpenUUTheme.textSecondary

        VStack(spacing: 1) {
            Text(label)
                .font(.system(size: subtitle == nil ? 12 : 11.5, weight: subtitle == nil ? .medium : .semibold))
                .foregroundStyle(fgColor)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 9))
                    .foregroundStyle(subColor)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(bgColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(borderColor, lineWidth: 0.5)
        )
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !isPressed else { return }
                    isPressed = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onTrigger(false)
                    if repeatable {
                        repeatTask?.cancel()
                        repeatTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(360))
                            while !Task.isCancelled {
                                onTrigger(true)
                                try? await Task.sleep(for: .milliseconds(62))
                            }
                        }
                    }
                }
                .onEnded { _ in
                    isPressed = false
                    repeatTask?.cancel()
                    repeatTask = nil
                }
        )
        .onDisappear {
            isPressed = false
            repeatTask?.cancel()
            repeatTask = nil
        }
    }
}

// MARK: - HUD & Gesture Badge

private struct GestureFeedbackBadgeView: View {
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(OpenUUTheme.liveDot)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(OpenUUTheme.textPrimary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(Color.black.opacity(0.80))
        )
        .overlay(
            Capsule().stroke(OpenUUTheme.hairline, lineWidth: 0.5)
        )
    }
}

private struct DebugTelemetryHUDView: View {
    @ObservedObject var viewModel: MobileSessionViewModel

    var body: some View {
        let t = viewModel.videoTelemetry
        VStack(alignment: .leading, spacing: 2.5) {
            HStack(spacing: 8) {
                Text(t.codecName)
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(OpenUUTheme.liveDot)
                Text("\(t.fps) FPS")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(OpenUUTheme.textPrimary)
                Text(String(format: "%.2f Mbps", t.bitrateMbps))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(OpenUUTheme.textSecondary)
            }
            Text("\(t.encodedWidth)×\(t.encodedHeight) · f=\(t.decodedFrames) · win=\(viewModel.selectedWindowID) · pop=\(viewModel.activePopovers.count)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(OpenUUTheme.textSecondary)
            if !viewModel.linkBadge.isEmpty {
                Text(viewModel.linkBadge)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(OpenUUTheme.textPrimary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.black.opacity(0.78))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(OpenUUTheme.hairline, lineWidth: 0.5)
                )
        )
        .allowsHitTesting(false)
    }
}
