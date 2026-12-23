import { unifiedDataChannel, uniformTypeDescriptor } from '@kit.ArkData';
import * as OpenUUNative from '../service/NativeBridge';

import {
  buildWireModifiers,
  CG_KEY_A,
  CG_KEY_BACKSPACE,
  CG_KEY_C,
  CG_KEY_DOWN,
  CG_KEY_ESCAPE,
  CG_KEY_LEFT,
  CG_KEY_RETURN,
  CG_KEY_RIGHT,
  CG_KEY_SPACE,
  CG_KEY_TAB,
  CG_KEY_UP,
  CG_KEY_V,
  CG_KEY_W,
  CG_KEY_Z,
  ohosKeyCodeToCg,
  WIRE_MOD_ALT,
  WIRE_MOD_CMD,
  WIRE_MOD_CTRL,
  WIRE_MOD_SHIFT
} from '../common/KeyCodeMap';
import { FULL_DESKTOP_WINDOW_ID } from '../model/Models';
import { SessionStore } from '../service/SessionStore';

class RemotePoint {
  x: number = 0;
  y: number = 0;

  constructor(x: number, y: number) {
    this.x = x;
    this.y = y;
  }
}

@Component
export struct RemoteSurfaceCanvas {
  @Prop windowId: number = FULL_DESKTOP_WINDOW_ID;
  @Prop remoteLogicalW: number = 1280;
  @Prop remoteLogicalH: number = 800;
  @Prop touchWorkbenchMode: boolean = false;
  @Prop touchGestureMode: string = 'scroll';
  @Prop showVirtualKeyboardBar: boolean = false;
  @Prop isPopover: boolean = false;
  @StorageLink('openuu_rev') rev: number = 1;

  private xController: XComponentController = new XComponentController();
  private surfaceId: string = '';
  private boundWindowId: number = 0;

  @State private containerW: number = 800;
  @State private containerH: number = 500;
  private containerWinX: number = 0;
  private containerWinY: number = 0;
  @State private zoomScale: number = 1.0;
  @State private panX: number = 0;
  @State private panY: number = 0;

  // Virtual trackpad cursor (in remote logical points)
  @State private cursorX: number = 640;
  @State private cursorY: number = 400;
  @State private dragHoldActive: boolean = false;
  @State private imeText: string = '';
  @State private hiddenImeSink: string = '\u200B';
  private suppressSinkChange: boolean = false;
  @State private stickyCmd: boolean = false;
  @State private stickyAlt: boolean = false;
  @State private stickyShift: boolean = false;
  @State private showFnKeysRow: boolean = false;
  @State private isDropTargeted: boolean = false;

  // Mouse & touch tracking state
  private mousePressedButton: number = -1;
  private lastClickTimeMs: number = 0;
  private lastClickX: number = 0;
  private lastClickY: number = 0;
  private clickStreak: number = 0;

  private touchDownTimeMs: number = 0;
  private touchStartX: number = 0;
  private touchStartY: number = 0;
  private touchLastX: number = 0;
  private touchLastY: number = 0;
  private touchLastMoveMs: number = 0;
  private touchVelX: number = 0;
  private touchVelY: number = 0;
  private touchMoved: boolean = false;
  private touchMultiMaxCount: number = 1;
  private suppressTapAfterStop: boolean = false;
  private longPressTimerId: number = -1;
  private momentumTimerId: number = -1;
  private watchdogTimerIds: Array<number> = [];
  private momentumActive: boolean = false;
  private pinchBaseScale: number = 1.0;
  private pinchActive: boolean = false;
  private twoFingerLastX: number = 0;
  private twoFingerLastY: number = 0;
  private twoFingerMoved: boolean = false;
  private directPanningViewport: boolean = false;

  aboutToDisappear(): void {
    this.clearTimers();
    if (this.surfaceId.length > 0 && this.boundWindowId > 0) {
      OpenUUNative.detachWindowSurface(this.boundWindowId, this.surfaceId);
      this.surfaceId = '';
      this.boundWindowId = 0;
    }
  }

  private clearWatchdogTimers(): void {
    for (let i = 0; i < this.watchdogTimerIds.length; i++) {
      clearTimeout(this.watchdogTimerIds[i]);
    }
    this.watchdogTimerIds = [];
  }

  private clearTimers(): void {
    if (this.longPressTimerId !== -1) {
      clearTimeout(this.longPressTimerId);
      this.longPressTimerId = -1;
    }
    if (this.momentumTimerId !== -1) {
      clearInterval(this.momentumTimerId);
      this.momentumTimerId = -1;
    }
    this.clearWatchdogTimers();
    this.momentumActive = false;
  }

  private scheduleDisplayReadyWatchdog(wid: number): void {
    this.clearWatchdogTimers();
    const delays: Array<number> = [250, 700, 1500, 3000];
    for (let i = 0; i < delays.length; i++) {
      const tid = setTimeout(() => {
        if (this.boundWindowId !== wid || this.surfaceId.length === 0) {
          return;
        }
        const win = SessionStore.getInstance().getActiveWindow(wid);
        if (win !== null && win.decodedFrames > 0) {
          return;
        }
        OpenUUNative.requestKeyframe(wid);
      }, delays[i]);
      this.watchdogTimerIds.push(tid);
    }
  }

  private rebindSurfaceIfNeeded(): void {
    if (this.surfaceId.length === 0 || this.windowId <= 0) {
      return;
    }
    if (this.boundWindowId !== 0 && this.boundWindowId !== this.windowId) {
      OpenUUNative.detachWindowSurface(this.boundWindowId, this.surfaceId);
    }
    this.boundWindowId = this.windowId;
    OpenUUNative.attachWindowSurface(this.windowId, this.surfaceId);
    OpenUUNative.requestKeyframe(this.windowId);
    this.scheduleDisplayReadyWatchdog(this.windowId);
  }

  private fittedDisplayWidth(): number {
    const rw = Math.max(16, this.remoteLogicalW);
    const rh = Math.max(16, this.remoteLogicalH);
    const cw = Math.max(16, this.containerW);
    const ch = Math.max(16, this.containerH);
    const aspect = rw / rh;
    if (cw / ch > aspect) {
      return ch * aspect;
    }
    return cw;
  }

  private fittedDisplayHeight(): number {
    const rw = Math.max(16, this.remoteLogicalW);
    const rh = Math.max(16, this.remoteLogicalH);
    const cw = Math.max(16, this.containerW);
    const ch = Math.max(16, this.containerH);
    const aspect = rw / rh;
    if (cw / ch > aspect) {
      return ch;
    }
    return cw / aspect;
  }

  private clampPan(): void {
    if (this.zoomScale <= 1.02) {
      this.panX = 0;
      this.panY = 0;
      return;
    }
    const dw = Math.max(1, this.fittedDisplayWidth());
    const dh = Math.max(1, this.fittedDisplayHeight());
    const cw = Math.max(1, this.containerW);
    const ch = Math.max(1, this.containerH);
    const maxX = Math.max(0, (dw * this.zoomScale - cw) * 0.5 + 24);
    const maxY = Math.max(0, (dh * this.zoomScale - ch) * 0.5 + 24);
    this.panX = Math.max(-maxX, Math.min(maxX, this.panX));
    this.panY = Math.max(-maxY, Math.min(maxY, this.panY));
  }

  private outerVpToRemote(outerX: number, outerY: number): RemotePoint {
    const dw = Math.max(1, this.fittedDisplayWidth());
    const dh = Math.max(1, this.fittedDisplayHeight());
    const rw = Math.max(1, this.remoteLogicalW);
    const rh = Math.max(1, this.remoteLogicalH);
    const scale = Math.max(1.0, this.zoomScale);
    const cx = this.containerW * 0.5;
    const cy = this.containerH * 0.5;
    const lx = (outerX - cx - this.panX) / scale + dw * 0.5;
    const ly = (outerY - cy - this.panY) / scale + dh * 0.5;
    const rx = Math.max(0, Math.min(rw, (lx / dw) * rw));
    const ry = Math.max(0, Math.min(rh, (ly / dh) * rh));
    return new RemotePoint(rx, ry);
  }

  private cursorOuterX(): number {
    const dw = Math.max(1, this.fittedDisplayWidth());
    const rw = Math.max(1, this.remoteLogicalW);
    const lx = (Math.max(0, Math.min(rw, this.cursorX)) / rw) * dw;
    return this.containerW * 0.5 + (lx - dw * 0.5) * this.zoomScale + this.panX;
  }

  private cursorOuterY(): number {
    const dh = Math.max(1, this.fittedDisplayHeight());
    const rh = Math.max(1, this.remoteLogicalH);
    const ly = (Math.max(0, Math.min(rh, this.cursorY)) / rh) * dh;
    return this.containerH * 0.5 + (ly - dh * 0.5) * this.zoomScale + this.panY;
  }

  private autoPanForCursor(): void {
    if (this.zoomScale <= 1.02) {
      return;
    }
    const cw = Math.max(1, this.containerW);
    const ch = Math.max(1, this.containerH);
    const margin = Math.min(48, Math.min(cw, ch) * 0.14);
    const sx = this.cursorOuterX();
    const sy = this.cursorOuterY();
    let dx = 0;
    let dy = 0;
    if (sx < margin) {
      dx = (margin - sx) * 0.75;
    } else if (sx > cw - margin) {
      dx = -((sx - (cw - margin)) * 0.75);
    }
    if (sy < margin) {
      dy = (margin - sy) * 0.75;
    } else if (sy > ch - margin) {
      dy = -((sy - (ch - margin)) * 0.75);
    }
    if (Math.abs(dx) > 0.2 || Math.abs(dy) > 0.2) {
      this.panX += dx;
      this.panY += dy;
      this.clampPan();
    }
  }

  private currentStickyModifiers(): number {
    const store = SessionStore.getInstance();
    let mask = 0;
    if (this.stickyShift) mask |= WIRE_MOD_SHIFT;
    if (this.stickyAlt) mask |= WIRE_MOD_ALT;
    if (this.stickyCmd) {
      mask |= store.peerIsMacOs() ? WIRE_MOD_CMD : WIRE_MOD_CTRL;
    }
    return mask;
  }

  private clearStickyModifiers(): void {
    this.stickyCmd = false;
    this.stickyAlt = false;
    this.stickyShift = false;
  }

  private extractKeyModifiers(event: KeyEvent): number {
    const store = SessionStore.getInstance();
    let ctrl = false;
    let alt = false;
    let shift = false;
    try {
      if (event.getModifierKeyState) {
        ctrl = event.getModifierKeyState(['Ctrl']);
        alt = event.getModifierKeyState(['Alt']);
        shift = event.getModifierKeyState(['Shift']);
      }
    } catch (_) {
      // Ignore on unsupported input devices
    }
    const meta = event.metaKey === 1;
    return buildWireModifiers(
      shift || this.stickyShift,
      ctrl,
      alt || this.stickyAlt,
      meta || this.stickyCmd,
      store.peerIsMacOs(),
      store.prefs.mapCtrlToMacCmd
    );
  }

  private canvasFocusId(): string {
    return `openuu_ime_sink_${this.windowId}`;
  }

  private requestCanvasFocus(): void {
    if (this.isPopover || this.touchWorkbenchMode) {
      return;
    }
    try {
      this.getUIContext().getFocusController().requestFocus(this.canvasFocusId());
    } catch (_) {
      // Ignore if focus controller not ready yet
    }
  }

  private isControlOrNavigationKey(cg: number): boolean {
    if (cg === CG_KEY_RETURN || cg === CG_KEY_TAB || cg === CG_KEY_BACKSPACE || cg === CG_KEY_ESCAPE) {
      return true;
    }
    if (cg === CG_KEY_LEFT || cg === CG_KEY_RIGHT || cg === CG_KEY_UP || cg === CG_KEY_DOWN) {
      return true;
    }
    // Forward Delete (117), Home (115), End (119), PageUp (116), PageDown (121), F1-F12 (96-122)
    if (cg === 117 || cg === 115 || cg === 119 || cg === 116 || cg === 121) {
      return true;
    }
    if (cg === 122 || cg === 120 || cg === 99 || cg === 118 || cg === 96 || cg === 97 || cg === 98 ||
        cg === 100 || cg === 101 || cg === 109 || cg === 103 || cg === 111) {
      return true;
    }
    return false;
  }

  private handleHiddenImePreKey(event: KeyEvent): boolean {
    const isDown = event.type === KeyType.Down;
    const cg = ohosKeyCodeToCg(event.keyCode);
    if (cg < 0) {
      return false;
    }
    const mods = this.extractKeyModifiers(event);
    const hasShortcutMod = (mods & (WIRE_MOD_CMD | WIRE_MOD_CTRL | WIRE_MOD_ALT)) !== 0;

    // Intercept shortcuts (Cmd/Ctrl/Alt+key) and control/navigation keys directly via sendKeyEvent
    if (hasShortcutMod || this.isControlOrNavigationKey(cg)) {
      OpenUUNative.sendKeyEvent(this.windowId, cg, isDown, false, mods);
      if (!isDown) {
        this.clearStickyModifiers();
      }
      return true;
    }
    // Let printable keys & Chinese IME flow into hidden TextInput -> onChange -> sendTextCommit!
    return false;
  }

  private handleHiddenImeTextChange(val: string): void {
    if (this.suppressSinkChange && val === '\u200B') {
      this.suppressSinkChange = false;
      return;
    }
    this.suppressSinkChange = false;
    // Sentinel '\u200B' was deleted -> Backspace
    if (val.length === 0) {
      OpenUUNative.sendKeyEvent(this.windowId, CG_KEY_BACKSPACE, true, false, 0);
      OpenUUNative.sendKeyEvent(this.windowId, CG_KEY_BACKSPACE, false, false, 0);
    } else {
      const committed = val.split('\u200B').join('');
      if (committed.length > 0) {
        OpenUUNative.sendTextCommit(this.windowId, committed);
      }
    }
    if (val !== '\u200B') {
      this.suppressSinkChange = true;
      this.hiddenImeSink = '\u200B';
      setTimeout(() => {
        this.suppressSinkChange = false;
      }, 0);
    }
  }

  private handleDesktopKeyEvent(event: KeyEvent): boolean {
    const isDown = event.type === KeyType.Down;
    const cg = ohosKeyCodeToCg(event.keyCode);
    if (cg < 0) {
      if (isDown && event.unicode !== undefined && event.unicode > 0) {
        try {
          const ch = String.fromCodePoint(event.unicode);
          if (ch.length > 0) {
            OpenUUNative.sendTextCommit(this.windowId, ch);
            return true;
          }
        } catch (_) {
          // Ignore invalid codepoint
        }
      }
      return false;
    }
    const mods = this.extractKeyModifiers(event);
    OpenUUNative.sendKeyEvent(this.windowId, cg, isDown, false, mods);
    if (!isDown) {
      this.clearStickyModifiers();
    }
    return true;
  }

  private handleDesktopMouse(event: MouseEvent): void {
    if (this.touchWorkbenchMode) {
      return;
    }
    const pt = this.outerVpToRemote(event.x, event.y);
    let wireBtn = 0;
    if (event.button === MouseButton.Right) {
      wireBtn = 1;
    } else if (event.button === MouseButton.Middle) {
      wireBtn = 2;
    }
    const mods = this.currentStickyModifiers();

    if (event.action === MouseAction.Press) {
      event.stopPropagation();
      this.requestCanvasFocus();
      const now = Date.now();
      if (now - this.lastClickTimeMs <= 340 &&
          Math.hypot(pt.x - this.lastClickX, pt.y - this.lastClickY) <= 10) {
        this.clickStreak += 1;
      } else {
        this.clickStreak = 1;
      }
      this.lastClickTimeMs = now;
      this.lastClickX = pt.x;
      this.lastClickY = pt.y;
      this.mousePressedButton = wireBtn;
      OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 1, wireBtn, this.clickStreak, mods);
    } else if (event.action === MouseAction.Release) {
      event.stopPropagation();
      const btn = this.mousePressedButton >= 0 ? this.mousePressedButton : wireBtn;
      this.mousePressedButton = -1;
      OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 2, btn, Math.max(1, this.clickStreak), mods);
    } else if (event.action === MouseAction.Move) {
      if (this.mousePressedButton >= 0) {
        OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 3, this.mousePressedButton, 0, mods);
      } else {
        OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 0, 0, 0, mods);
      }
    }
  }

  private handleDesktopAxis(event: AxisEvent): void {
    const pt = this.outerVpToRemote(event.x, event.y);
    const dx = -event.getHorizontalAxisValue();
    const dy = -event.getVerticalAxisValue();
    if (Math.abs(dx) < 0.01 && Math.abs(dy) < 0.01) {
      return;
    }
    OpenUUNative.sendScrollEventPhased(
      this.windowId,
      pt.x,
      pt.y,
      dx,
      dy,
      true,
      this.currentStickyModifiers(),
      0,
      0
    );
  }

  private sendSyntheticClick(rx: number, ry: number, button: number, clicks: number): void {
    const mods = this.currentStickyModifiers();
    OpenUUNative.sendMouseEvent(this.windowId, rx, ry, 1, button, clicks, mods);
    OpenUUNative.sendMouseEvent(this.windowId, rx, ry, 2, button, clicks, mods);
    this.clearStickyModifiers();
  }

  public triggerVirtualRightClick(): void {
    const rx = this.touchGestureMode === 'trackpad' ? this.cursorX : this.remoteLogicalW * 0.5;
    const ry = this.touchGestureMode === 'trackpad' ? this.cursorY : this.remoteLogicalH * 0.5;
    this.sendSyntheticClick(rx, ry, 1, 1);
  }

  private startMomentumScroll(anchorX: number, anchorY: number, initVx: number, initVy: number): void {
    if (this.momentumTimerId !== -1) {
      clearInterval(this.momentumTimerId);
      this.momentumTimerId = -1;
    }
    let vx = initVx;
    let vy = initVy;
    if (Math.hypot(vx, vy) < 1.2) {
      return;
    }
    this.momentumActive = true;
    let firstTick = true;
    this.momentumTimerId = setInterval(() => {
      vx *= 0.92;
      vy *= 0.92;
      if (Math.hypot(vx, vy) < 0.45) {
        OpenUUNative.sendScrollEventPhased(this.windowId, anchorX, anchorY, 0, 0, true, 0, 0, 3);
        clearInterval(this.momentumTimerId);
        this.momentumTimerId = -1;
        this.momentumActive = false;
        return;
      }
      const mPhase = firstTick ? 1 : 2;
      firstTick = false;
      OpenUUNative.sendScrollEventPhased(this.windowId, anchorX, anchorY, vx, vy, true, 0, 0, mPhase);
    }, 16);
  }

  private handleDesktopTouchFallback(event: TouchEvent): void {
    if (event.touches.length === 0) {
      return;
    }
    // Avoid double-firing when physical mouse triggers both onMouse and onTouch
    if (event.source === SourceType.Mouse) {
      return;
    }
    const t0 = event.touches[0];
    const pt = this.outerVpToRemote(t0.x, t0.y);
    const mods = this.currentStickyModifiers();
    const now = Date.now();

    // Two-finger gesture on Tablet/Touchscreen: two-finger tap = right-click, two-finger drag = smooth scroll
    if (event.touches.length >= 2) {
      if (event.touches.length > this.touchMultiMaxCount) {
        this.touchMultiMaxCount = event.touches.length;
      }
      if (event.type === TouchType.Down) {
        this.touchLastX = t0.x;
        this.touchLastY = t0.y;
        this.touchMoved = false;
      } else if (event.type === TouchType.Move) {
        const dx = t0.x - this.touchLastX;
        const dy = t0.y - this.touchLastY;
        if (Math.hypot(dx, dy) > 3) {
          this.touchMoved = true;
          OpenUUNative.sendScrollEventPhased(this.windowId, pt.x, pt.y, dx * 1.4, dy * 1.4, true, mods, 2, 0);
          this.touchLastX = t0.x;
          this.touchLastY = t0.y;
        }
      } else if (event.type === TouchType.Up && !this.touchMoved && this.touchMultiMaxCount === 2) {
        this.sendSyntheticClick(pt.x, pt.y, 1, 1);
        this.touchMultiMaxCount = 1;
      }
      return;
    }

    if (event.type === TouchType.Down) {
      this.touchMultiMaxCount = 1;
      this.touchMoved = false;
      this.requestCanvasFocus();
      if (now - this.lastClickTimeMs <= 340 &&
          Math.hypot(pt.x - this.lastClickX, pt.y - this.lastClickY) <= 18) {
        this.clickStreak += 1;
      } else {
        this.clickStreak = 1;
      }
      this.lastClickTimeMs = now;
      this.lastClickX = pt.x;
      this.lastClickY = pt.y;
      // Move cursor to target first so remote hover/focus updates cleanly, then press left button
      OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 0, 0, 0, mods);
      OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 1, 0, this.clickStreak, mods);
    } else if (event.type === TouchType.Move) {
      OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 3, 0, 0, mods);
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 2, 0, Math.max(1, this.clickStreak), mods);
      this.clearStickyModifiers();
    }
  }

  private handleSnugTouch(event: TouchEvent): void {
    if (event.touches.length === 0) {
      return;
    }
    if (!this.touchWorkbenchMode) {
      this.handleDesktopTouchFallback(event);
      return;
    }

    const t0 = event.touches[0];
    if (event.touches.length > this.touchMultiMaxCount) {
      this.touchMultiMaxCount = event.touches.length;
    }

    // Two-finger gesture: pan zoomed viewport when zoomScale > 1.02, or two-finger tap right-click
    if (event.touches.length >= 2) {
      if (this.longPressTimerId !== -1) {
        clearTimeout(this.longPressTimerId);
        this.longPressTimerId = -1;
      }
      const t1 = event.touches[1];
      const midX = (t0.x + t1.x) * 0.5;
      const midY = (t0.y + t1.y) * 0.5;
      if (event.type === TouchType.Down) {
        this.twoFingerLastX = midX;
        this.twoFingerLastY = midY;
        this.twoFingerMoved = false;
      } else if (event.type === TouchType.Move) {
        const dx = midX - this.twoFingerLastX;
        const dy = midY - this.twoFingerLastY;
        this.twoFingerLastX = midX;
        this.twoFingerLastY = midY;
        if (Math.hypot(dx, dy) > 2.5) {
          this.twoFingerMoved = true;
          this.touchMoved = true;
          if (!this.pinchActive && this.zoomScale > 1.02) {
            this.panX += dx;
            this.panY += dy;
            this.clampPan();
          }
        }
      } else if (event.type === TouchType.Up && this.touchMultiMaxCount === 2 && !this.twoFingerMoved && !this.touchMoved) {
        const pt = this.touchGestureMode === 'trackpad'
          ? new RemotePoint(this.cursorX, this.cursorY)
          : this.outerVpToRemote(t0.x, t0.y);
        this.sendSyntheticClick(pt.x, pt.y, 1, 1);
      }
      return;
    }

    const now = Date.now();
    const pt = this.outerVpToRemote(t0.x, t0.y);

    if (event.type === TouchType.Down) {
      this.requestCanvasFocus();
      // Tap while inertial scroll is coasting immediately stops scroll without misfiring click!
      if (this.momentumActive) {
        this.clearTimers();
        this.suppressTapAfterStop = true;
      } else {
        this.suppressTapAfterStop = false;
      }
      this.touchMultiMaxCount = 1;
      this.twoFingerMoved = false;
      this.touchDownTimeMs = now;
      this.touchStartX = t0.x;
      this.touchStartY = t0.y;
      this.touchLastX = t0.x;
      this.touchLastY = t0.y;
      this.touchLastMoveMs = now;
      this.touchVelX = 0;
      this.touchVelY = 0;
      this.touchMoved = false;
      this.dragHoldActive = false;
      this.directPanningViewport = false;

      if (this.touchGestureMode === 'direct') {
        if (this.zoomScale <= 1.02) {
          OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 1, 0, 1, this.currentStickyModifiers());
        }
        return;
      }

      if (this.longPressTimerId !== -1) {
        clearTimeout(this.longPressTimerId);
      }
      this.longPressTimerId = setTimeout(() => {
        this.longPressTimerId = -1;
        if (!this.touchMoved && this.touchMultiMaxCount === 1) {
          this.dragHoldActive = true;
          const anchor = this.touchGestureMode === 'trackpad'
            ? new RemotePoint(this.cursorX, this.cursorY)
            : this.outerVpToRemote(this.touchLastX, this.touchLastY);
          OpenUUNative.sendMouseEvent(this.windowId, anchor.x, anchor.y, 1, 0, 1, this.currentStickyModifiers());
        }
      }, 380);
      return;
    }

    if (event.type === TouchType.Move) {
      if (this.touchMultiMaxCount >= 2) {
        return;
      }
      const dxVp = t0.x - this.touchLastX;
      const dyVp = t0.y - this.touchLastY;
      const totalDist = Math.hypot(t0.x - this.touchStartX, t0.y - this.touchStartY);

      if (!this.touchMoved && totalDist > 6) {
        this.touchMoved = true;
        if (this.longPressTimerId !== -1) {
          clearTimeout(this.longPressTimerId);
          this.longPressTimerId = -1;
        }
        if (this.touchGestureMode === 'scroll' && !this.dragHoldActive) {
          OpenUUNative.sendScrollEventPhased(this.windowId, pt.x, pt.y, 0, 0, true, 0, 1, 0);
        } else if (this.touchGestureMode === 'direct' && this.zoomScale > 1.02) {
          this.directPanningViewport = true;
        }
      }

      const dt = Math.max(4, now - this.touchLastMoveMs);
      this.touchLastX = t0.x;
      this.touchLastY = t0.y;
      this.touchLastMoveMs = now;

      if (this.touchGestureMode === 'direct') {
        if (this.zoomScale > 1.02) {
          if (this.directPanningViewport) {
            this.panX += dxVp;
            this.panY += dyVp;
            this.clampPan();
          }
        } else {
          OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 3, 0, 0, this.currentStickyModifiers());
        }
        return;
      }

      if (this.touchGestureMode === 'trackpad') {
        const effZoom = Math.max(1.0, this.zoomScale);
        const scaleX = Math.max(1, this.remoteLogicalW) / Math.max(1, this.fittedDisplayWidth() * effZoom);
        const scaleY = Math.max(1, this.remoteLogicalH) / Math.max(1, this.fittedDisplayHeight() * effZoom);
        const sens = 1.35;
        this.cursorX = Math.max(0, Math.min(this.remoteLogicalW, this.cursorX + dxVp * sens * scaleX));
        this.cursorY = Math.max(0, Math.min(this.remoteLogicalH, this.cursorY + dyVp * sens * scaleY));
        this.autoPanForCursor();
        const evType = this.dragHoldActive ? 3 : 0;
        OpenUUNative.sendMouseEvent(this.windowId, this.cursorX, this.cursorY, evType, 0, 0, this.currentStickyModifiers());
        return;
      }

      // 'scroll' mode
      if (this.dragHoldActive) {
        OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 3, 0, 0, this.currentStickyModifiers());
      } else if (this.touchMoved) {
        const effZoom = Math.max(1.0, this.zoomScale);
        const scaleRatio = Math.max(1, this.remoteLogicalH) / Math.max(1, this.fittedDisplayHeight() * effZoom);
        const sdx = dxVp * scaleRatio;
        const sdy = dyVp * scaleRatio;
        this.touchVelX = 0.65 * (sdx * (16.0 / dt)) + 0.35 * this.touchVelX;
        this.touchVelY = 0.65 * (sdy * (16.0 / dt)) + 0.35 * this.touchVelY;
        OpenUUNative.sendScrollEventPhased(this.windowId, pt.x, pt.y, sdx, sdy, true, 0, 2, 0);
      }
      return;
    }

    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      if (this.longPressTimerId !== -1) {
        clearTimeout(this.longPressTimerId);
        this.longPressTimerId = -1;
      }
      if (this.touchMultiMaxCount >= 2) {
        return;
      }

      if (this.touchGestureMode === 'direct') {
        if (this.zoomScale > 1.02) {
          if (!this.directPanningViewport && !this.touchMoved && !this.suppressTapAfterStop) {
            if (now - this.lastClickTimeMs <= 300 &&
                Math.hypot(pt.x - this.lastClickX, pt.y - this.lastClickY) <= 24) {
              this.clickStreak = 2;
            } else {
              this.clickStreak = 1;
            }
            this.lastClickTimeMs = now;
            this.lastClickX = pt.x;
            this.lastClickY = pt.y;
            this.sendSyntheticClick(pt.x, pt.y, 0, this.clickStreak);
          }
          this.directPanningViewport = false;
        } else {
          OpenUUNative.sendMouseEvent(this.windowId, pt.x, pt.y, 2, 0, 1, this.currentStickyModifiers());
          this.clearStickyModifiers();
        }
        return;
      }

      if (this.dragHoldActive) {
        const endPt = this.touchGestureMode === 'trackpad'
          ? new RemotePoint(this.cursorX, this.cursorY)
          : pt;
        OpenUUNative.sendMouseEvent(this.windowId, endPt.x, endPt.y, 2, 0, 1, this.currentStickyModifiers());
        this.dragHoldActive = false;
        this.clearStickyModifiers();
        return;
      }

      if (this.touchMoved && this.touchGestureMode === 'scroll') {
        OpenUUNative.sendScrollEventPhased(this.windowId, pt.x, pt.y, 0, 0, true, 0, 4, 0);
        this.startMomentumScroll(pt.x, pt.y, this.touchVelX, this.touchVelY);
        return;
      }

      if (!this.touchMoved && !this.suppressTapAfterStop && this.touchMultiMaxCount === 1) {
        const clickPt = this.touchGestureMode === 'trackpad'
          ? new RemotePoint(this.cursorX, this.cursorY)
          : pt;
        if (now - this.lastClickTimeMs <= 300 &&
            Math.hypot(clickPt.x - this.lastClickX, clickPt.y - this.lastClickY) <= 24) {
          this.clickStreak = 2;
        } else {
          this.clickStreak = 1;
        }
        this.lastClickTimeMs = now;
        this.lastClickX = clickPt.x;
        this.lastClickY = clickPt.y;
        this.sendSyntheticClick(clickPt.x, clickPt.y, 0, this.clickStreak);
      }
    }
  }

  private tapQuickKey(cgKey: number, extraMod: number): void {
    const mods = this.currentStickyModifiers() | extraMod;
    OpenUUNative.sendKeyEvent(this.windowId, cgKey, true, false, mods);
    OpenUUNative.sendKeyEvent(this.windowId, cgKey, false, false, mods);
    this.clearStickyModifiers();
  }

  private handleDropFiles(event: DragEvent): void {
    this.isDropTargeted = false;
    let sentCount = 0;
    try {
      const uData = event.getData();
      if (!uData) {
        event.setResult(DragResult.DRAG_FAILED);
        return;
      }
      const records = uData.getRecords();
      const localDropX = event.getWindowX() - this.containerWinX;
      const localDropY = event.getWindowY() - this.containerWinY;
      const pt = this.outerVpToRemote(localDropX, localDropY);
      const store = SessionStore.getInstance();
      for (let i = 0; i < records.length; i++) {
        const rec = records[i];
        const recType = rec.getType();
        let uri = '';
        if (recType === uniformTypeDescriptor.UniformDataType.IMAGE || recType.indexOf('image') >= 0) {
          const imgRec = rec as unifiedDataChannel.Image;
          if (imgRec.imageUri && imgRec.imageUri.length > 0) {
            uri = imgRec.imageUri;
          } else if (imgRec.uri && imgRec.uri.length > 0) {
            uri = imgRec.uri;
          }
        } else if (recType === uniformTypeDescriptor.UniformDataType.VIDEO || recType.indexOf('video') >= 0) {
          const vidRec = rec as unifiedDataChannel.Video;
          if (vidRec.videoUri && vidRec.videoUri.length > 0) {
            uri = vidRec.videoUri;
          } else if (vidRec.uri && vidRec.uri.length > 0) {
            uri = vidRec.uri;
          }
        } else if (recType === uniformTypeDescriptor.UniformDataType.PLAIN_TEXT) {
          const textRec = rec as unifiedDataChannel.PlainText;
          const txt = textRec.textContent ?? '';
          if (txt.indexOf('file://') === 0) {
            uri = txt.trim();
          } else if (txt.length > 0) {
            OpenUUNative.sendTextCommit(this.windowId, txt);
            sentCount += 1;
          }
        } else {
          const fileRec = rec as unifiedDataChannel.File;
          if (fileRec.uri && fileRec.uri.length > 0) {
            uri = fileRec.uri;
          }
        }

        if (uri.length > 0) {
          store.stageAndSendUri(uri, this.windowId, pt.x, pt.y);
          sentCount += 1;
        }
      }
      event.setResult(sentCount > 0 ? DragResult.DRAG_SUCCESSFUL : DragResult.DRAG_FAILED);
    } catch (_) {
      event.setResult(DragResult.DRAG_FAILED);
    }
  }

  @Builder
  private SoftKeyChip(label: string, active: boolean, onTap: () => void) {
    Button(label)
      .height(30)
      .fontSize(12)
      .fontWeight(FontWeight.Medium)
      .fontColor(active ? '#FFFFFF' : '#E4E4E7')
      .backgroundColor(active ? '#007AFF' : '#27272A')
      .borderRadius(7)
      .padding({ left: 10, right: 10 })
      .onClick(() => {
        onTap();
      })
  }

  @Builder
  private VirtualKeyboardAccessory() {
    Column({ space: 6 }) {
      // Invisible direct-input IME sink (Android-style: pops native soft keyboard with ZERO visible input box!
      // All typed text, Chinese IME commits, Enter, and Backspace stream directly to the remote window.)
      TextInput({ text: this.hiddenImeSink })
        .id(`openuu_soft_kbd_${this.windowId}`)
        .width(2)
        .height(2)
        .opacity(0.01)
        .padding(0)
        .backgroundColor(Color.Transparent)
        .caretColor(Color.Transparent)
        .fontColor(Color.Transparent)
        .enableKeyboardOnFocus(true)
        .enterKeyType(EnterKeyType.Send)
        .onAppear(() => {
          try {
            this.getUIContext().getFocusController().requestFocus(`openuu_soft_kbd_${this.windowId}`);
          } catch (_) {
            // Ignore
          }
        })
        .onKeyPreIme((event: KeyEvent) => {
          return this.handleHiddenImePreKey(event);
        })
        .onChange((val: string) => {
          this.handleHiddenImeTextChange(val);
        })
        .onSubmit(() => {
          this.tapQuickKey(CG_KEY_RETURN, 0);
          // Re-focus so system soft keyboard stays up after pressing Enter
          setTimeout(() => {
            try {
              this.getUIContext().getFocusController().requestFocus(`openuu_soft_kbd_${this.windowId}`);
            } catch (_) {
              // Ignore
            }
          }, 30);
        })

      // Row 1: Modifiers, Fn (F1-F12), Enter, Backspace, Del & Navigation Arrows
      Scroll() {
        Row({ space: 6 }) {
          this.SoftKeyChip(SessionStore.getInstance().peerIsMacOs() ? '⌘ Cmd' : 'Ctrl', this.stickyCmd, () => {
            this.stickyCmd = !this.stickyCmd;
          })
          this.SoftKeyChip('⌥ Alt', this.stickyAlt, () => {
            this.stickyAlt = !this.stickyAlt;
          })
          this.SoftKeyChip('⇧ Shift', this.stickyShift, () => {
            this.stickyShift = !this.stickyShift;
          })
          this.SoftKeyChip('Fn / F1-F12', this.showFnKeysRow, () => {
            this.showFnKeysRow = !this.showFnKeysRow;
          })
          this.SoftKeyChip('Esc', false, () => { this.tapQuickKey(CG_KEY_ESCAPE, 0); })
          this.SoftKeyChip('Tab', false, () => { this.tapQuickKey(CG_KEY_TAB, 0); })
          this.SoftKeyChip('⏎ 回车', false, () => { this.tapQuickKey(CG_KEY_RETURN, 0); })
          this.SoftKeyChip('⌫', false, () => { this.tapQuickKey(CG_KEY_BACKSPACE, 0); })
          this.SoftKeyChip('Del', false, () => { this.tapQuickKey(117, 0); })
          this.SoftKeyChip('←', false, () => { this.tapQuickKey(CG_KEY_LEFT, 0); })
          this.SoftKeyChip('↑', false, () => { this.tapQuickKey(CG_KEY_UP, 0); })
          this.SoftKeyChip('↓', false, () => { this.tapQuickKey(CG_KEY_DOWN, 0); })
          this.SoftKeyChip('→', false, () => { this.tapQuickKey(CG_KEY_RIGHT, 0); })
          this.SoftKeyChip('Home', false, () => { this.tapQuickKey(115, 0); })
          this.SoftKeyChip('End', false, () => { this.tapQuickKey(119, 0); })
          this.SoftKeyChip('PgUp', false, () => { this.tapQuickKey(116, 0); })
          this.SoftKeyChip('PgDn', false, () => { this.tapQuickKey(121, 0); })
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')

      // Row 2: Function keys F1-F12 (when Fn toggled) OR common desktop shortcuts
      Scroll() {
        Row({ space: 6 }) {
          if (this.showFnKeysRow) {
            this.SoftKeyChip('F1', false, () => { this.tapQuickKey(122, 0); })
            this.SoftKeyChip('F2', false, () => { this.tapQuickKey(120, 0); })
            this.SoftKeyChip('F3', false, () => { this.tapQuickKey(99, 0); })
            this.SoftKeyChip('F4', false, () => { this.tapQuickKey(118, 0); })
            this.SoftKeyChip('F5', false, () => { this.tapQuickKey(96, 0); })
            this.SoftKeyChip('F6', false, () => { this.tapQuickKey(97, 0); })
            this.SoftKeyChip('F7', false, () => { this.tapQuickKey(98, 0); })
            this.SoftKeyChip('F8', false, () => { this.tapQuickKey(100, 0); })
            this.SoftKeyChip('F9', false, () => { this.tapQuickKey(101, 0); })
            this.SoftKeyChip('F10', false, () => { this.tapQuickKey(109, 0); })
            this.SoftKeyChip('F11', false, () => { this.tapQuickKey(103, 0); })
            this.SoftKeyChip('F12', false, () => { this.tapQuickKey(111, 0); })
          } else {
            this.SoftKeyChip('⌘A', false, () => {
              const m = SessionStore.getInstance().peerIsMacOs() ? WIRE_MOD_CMD : WIRE_MOD_CTRL;
              this.tapQuickKey(CG_KEY_A, m);
            })
            this.SoftKeyChip('⌘C', false, () => {
              const m = SessionStore.getInstance().peerIsMacOs() ? WIRE_MOD_CMD : WIRE_MOD_CTRL;
              this.tapQuickKey(CG_KEY_C, m);
            })
            this.SoftKeyChip('⌘V', false, () => {
              const m = SessionStore.getInstance().peerIsMacOs() ? WIRE_MOD_CMD : WIRE_MOD_CTRL;
              this.tapQuickKey(CG_KEY_V, m);
            })
            this.SoftKeyChip('⌘X', false, () => {
              const m = SessionStore.getInstance().peerIsMacOs() ? WIRE_MOD_CMD : WIRE_MOD_CTRL;
              this.tapQuickKey(7, m);
            })
            this.SoftKeyChip('⌘Z', false, () => {
              const m = SessionStore.getInstance().peerIsMacOs() ? WIRE_MOD_CMD : WIRE_MOD_CTRL;
              this.tapQuickKey(CG_KEY_Z, m);
            })
            this.SoftKeyChip('⌘W', false, () => {
              const m = SessionStore.getInstance().peerIsMacOs() ? WIRE_MOD_CMD : WIRE_MOD_CTRL;
              this.tapQuickKey(CG_KEY_W, m);
            })
            this.SoftKeyChip('⌘Space', false, () => {
              const m = SessionStore.getInstance().peerIsMacOs() ? WIRE_MOD_CMD : WIRE_MOD_CTRL;
              this.tapQuickKey(CG_KEY_SPACE, m);
            })
            if (this.zoomScale > 1.02) {
              this.SoftKeyChip(`${this.zoomScale.toFixed(1)}× 重置缩放`, true, () => {
                this.zoomScale = 1.0;
                this.panX = 0;
                this.panY = 0;
              })
            }
          }
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')
    }
    .padding({ left: 10, right: 10, top: 6, bottom: 8 })
    .backgroundColor('rgba(24, 24, 27, 0.94)')
    .border({ width: { top: 0.8 }, color: '#27272A' })
    .width('100%')
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        // Rebind XComponent surface whenever windowId prop changes
        if (this.windowId !== this.boundWindowId && this.surfaceId.length > 0) {
          Blank()
            .width(0)
            .height(0)
            .onAppear(() => {
              this.rebindSurfaceIfNeeded();
            })
        }

        // Pan wrapper (in outer container vp) -> Scale wrapper (around video center) -> XComponent video surface
        Stack({ alignContent: Alignment.Center }) {
          Stack({ alignContent: Alignment.TopStart }) {
            XComponent({
              id: `openuu_xcomp_${this.windowId}`,
              type: XComponentType.SURFACE,
              controller: this.xController
            })
              .width(this.fittedDisplayWidth())
              .height(this.fittedDisplayHeight())
              .onLoad(() => {
                this.surfaceId = this.xController.getXComponentSurfaceId();
                this.rebindSurfaceIfNeeded();
              })
              .onDestroy(() => {
                if (this.surfaceId.length > 0 && this.boundWindowId > 0) {
                  OpenUUNative.detachWindowSurface(this.boundWindowId, this.surfaceId);
                }
                this.surfaceId = '';
                this.boundWindowId = 0;
              })

            // Visual drop-zone overlay when dragging local files over the remote window
            if (this.isDropTargeted) {
              Column({ space: 8 }) {
                Text('松开即可发送文件到远端窗口')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor('#FFFFFF')
                Text('支持从文件管理器直接拖拽图片、文档与任意文件')
                  .fontSize(12)
                  .fontColor('#DBEAFE')
              }
              .width(this.fittedDisplayWidth())
              .height(this.fittedDisplayHeight())
              .justifyContent(FlexAlign.Center)
              .backgroundColor('rgba(37, 99, 235, 0.28)')
              .border({ width: 2, color: '#60A5FA', style: BorderStyle.Dashed })
              .hitTestBehavior(HitTestMode.None)
            }
          }
          .width(this.fittedDisplayWidth())
          .height(this.fittedDisplayHeight())
          .scale({ x: this.zoomScale, y: this.zoomScale })
        }
        .width(this.fittedDisplayWidth())
        .height(this.fittedDisplayHeight())
        .translate({ x: this.panX, y: this.panY })

        // Invisible native TextInput sink: activates HarmonyOS IMF / Chinese IME & Cloud Debugging keyboard bridge
        if (!this.isPopover && !this.touchWorkbenchMode) {
          TextInput({ text: this.hiddenImeSink })
            .id(this.canvasFocusId())
            .width(2)
            .height(2)
            .opacity(0.01)
            .padding(0)
            .backgroundColor(Color.Transparent)
            .caretColor(Color.Transparent)
            .fontColor(Color.Transparent)
            .defaultFocus(true)
            .focusable(true)
            .enableKeyboardOnFocus(false)
            .onAppear(() => {
              this.requestCanvasFocus();
            })
            .onKeyPreIme((event: KeyEvent) => {
              return this.handleHiddenImePreKey(event);
            })
            .onChange((val: string) => {
              this.handleHiddenImeTextChange(val);
            })
            .onSubmit(() => {
              OpenUUNative.sendKeyEvent(this.windowId, CG_KEY_RETURN, true, false, 0);
              OpenUUNative.sendKeyEvent(this.windowId, CG_KEY_RETURN, false, false, 0);
            })
        }

        // Screen-space Virtual Trackpad floating cursor indicator (never scales up or drifts when zoomed!)
        if (this.touchWorkbenchMode && this.touchGestureMode === 'trackpad') {
          Column()
            .width(14)
            .height(14)
            .borderRadius(7)
            .backgroundColor(this.dragHoldActive ? '#3B82F6' : '#FACC15')
            .border({ width: 2, color: '#09090B' })
            .position({
              x: this.cursorOuterX() - 7,
              y: this.cursorOuterY() - 7
            })
            .hitTestBehavior(HitTestMode.None)
        }

        // Full-container unscaled input capture overlay for guaranteed 1:1 mouse/touch/axis/pinch delivery
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(Color.Transparent)
          .onMouse((event: MouseEvent) => {
            this.handleDesktopMouse(event);
          })
          .onAxisEvent((event: AxisEvent) => {
            this.handleDesktopAxis(event);
          })
          .onTouch((event: TouchEvent) => {
            this.handleSnugTouch(event);
          })
          .gesture(
            PinchGesture({ fingers: 2 })
              .onActionStart(() => {
                this.pinchBaseScale = this.zoomScale;
                this.pinchActive = true;
              })
              .onActionUpdate((ev: GestureEvent) => {
                if (!this.touchWorkbenchMode) return;
                const oldZoom = Math.max(1.0, this.zoomScale);
                const nextScale = Math.max(1.0, Math.min(5.0, this.pinchBaseScale * ev.scale));
                const ratio = nextScale / oldZoom;
                const relX = (ev.pinchCenterX ?? this.containerW * 0.5) - this.containerW * 0.5;
                const relY = (ev.pinchCenterY ?? this.containerH * 0.5) - this.containerH * 0.5;
                this.zoomScale = nextScale;
                if (nextScale <= 1.02) {
                  this.zoomScale = 1.0;
                  this.panX = 0;
                  this.panY = 0;
                } else {
                  this.panX = (this.panX - relX) * ratio + relX;
                  this.panY = (this.panY - relY) * ratio + relY;
                  this.clampPan();
                }
              })
              .onActionEnd(() => {
                this.pinchActive = false;
                this.clampPan();
              })
              .onActionCancel(() => {
                this.pinchActive = false;
                this.clampPan();
              })
          )
      }
      .layoutWeight(1)
      .width('100%')
      .backgroundColor('#09090B')
      .clip(true)
      .focusable(true)
      .onKeyEvent((event: KeyEvent) => {
        if (this.handleDesktopKeyEvent(event)) {
          event.stopPropagation();
        }
      })
      .allowDrop([
        uniformTypeDescriptor.UniformDataType.FILE,
        uniformTypeDescriptor.UniformDataType.FILE_URI,
        uniformTypeDescriptor.UniformDataType.IMAGE,
        uniformTypeDescriptor.UniformDataType.VIDEO,
        uniformTypeDescriptor.UniformDataType.AUDIO,
        uniformTypeDescriptor.UniformDataType.MEDIA,
        uniformTypeDescriptor.UniformDataType.PLAIN_TEXT
      ])
      .onDragEnter((_event: DragEvent) => {
        this.isDropTargeted = true;
      })
      .onDragLeave((_event: DragEvent) => {
        this.isDropTargeted = false;
      })
      .onDrop((event: DragEvent) => {
        this.handleDropFiles(event);
      })
      .onAreaChange((_oldVal: Area, newVal: Area) => {
        const w = Number(newVal.width);
        const h = Number(newVal.height);
        this.containerWinX = Number(newVal.globalPosition?.x ?? 0);
        this.containerWinY = Number(newVal.globalPosition?.y ?? 0);
        if (w > 20 && h > 20) {
          this.containerW = w;
          this.containerH = h;
          this.clampPan();
          if (this.touchWorkbenchMode) {
            SessionStore.getInstance().updateSnugCanvasArea(w, h);
          }
        }
      })

      if (this.showVirtualKeyboardBar) {
        this.VirtualKeyboardAccessory()
      }
    }
    .width('100%')
    .height('100%')
  }
}
