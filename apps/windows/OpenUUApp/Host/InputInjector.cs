using System.Collections.Concurrent;
using System.Runtime.InteropServices;

namespace OpenUU.Host;

using OpenUU.Shared;

/// <summary>
/// Delivers remote mouse, scroll, keyboard, window resize, and IME text events to the target Windows window
/// or full desktop using standard Win32 input APIs.
/// </summary>
public sealed class InputInjector : IDisposable
{
    private readonly BlockingCollection<Action> _queue = new(1024);
    private readonly Thread _workerThread;
    private volatile bool _disposed;

    private Win32Interop.POINT? _savedHostCursor;
    private CancellationTokenSource? _restoreCursorCts;
    private long _restoreCursorGen;
    private bool _isRemoteButtonDown;
    private long _lastHoverTickMs;
    private long _lastUipiWarnTickMs;
    private long _lastSecureDesktopWarnTickMs;
    private long _lastDesktopSyncTickMs;
    private string _lastCursorKind = "";
    private double _scrollRemX;
    private double _scrollRemY;
    private uint _lastScrollWinId;
    private readonly object _clipCommitLock = new();
    private int _pendingClipCommits;
    private long _lastClipCommittedTickMs;

    public bool IsCurrentProcessAdmin { get; set; }
    public bool IsRunningAsSystem { get; set; }
    public bool SilentMode { get; set; } = true;
    public bool HoverCursorSync { get; set; } = true;

    public Action<string>? OnDebugLog { get; set; }
    public Action<string>? OnCursorKindChanged { get; set; }
    public Action<uint>? OnNormalWindowInteracted { get; set; }
    public Action<uint>? OnUserInputActivity { get; set; }
    public Action<uint>? OnBeforeCloseWindow { get; set; }
    public Action? OnRequestSas { get; set; }

    private static readonly Lazy<Dictionary<IntPtr, string>> SystemCursorHandles = new(BuildCursorMap);

    public InputInjector()
    {
        _workerThread = new Thread(WorkerLoop)
        {
            IsBackground = true,
            Name = "OpenUU-InputWorker"
        };
        _workerThread.Start();
    }

    public sealed class ClipboardCommitToken
    {
        private Action? _onComplete;

        internal ClipboardCommitToken(Action onComplete)
        {
            _onComplete = onComplete;
        }

        public void Complete()
        {
            Interlocked.Exchange(ref _onComplete, null)?.Invoke();
        }
    }

    /// <summary>
    /// Registers an incoming <c>clipboard_sync</c> write before it hops onto the STA UI Dispatcher so any
    /// immediately following <c>Ctrl+V</c> keystroke on the input worker waits for clipboard commit.
    /// </summary>
    public ClipboardCommitToken BeginPendingClipboardCommit()
    {
        lock (_clipCommitLock)
        {
            _pendingClipCommits++;
        }
        return new ClipboardCommitToken(() =>
        {
            lock (_clipCommitLock)
            {
                if (_pendingClipCommits > 0)
                    _pendingClipCommits--;
                _lastClipCommittedTickMs = Environment.TickCount64;
                if (_pendingClipCommits == 0)
                    Monitor.PulseAll(_clipCommitLock);
            }
        });
    }

    private void AwaitPendingClipboardCommits(int timeoutMs = 250)
    {
        long committedTick;
        lock (_clipCommitLock)
        {
            if (_pendingClipCommits > 0)
            {
                long deadline = Environment.TickCount64 + timeoutMs;
                while (_pendingClipCommits > 0)
                {
                    int remain = (int)(deadline - Environment.TickCount64);
                    if (remain <= 0 || !Monitor.Wait(_clipCommitLock, remain))
                        break;
                }
            }
            committedTick = _lastClipCommittedTickMs;
        }

        if (committedTick > 0)
        {
            long elapsed = Environment.TickCount64 - committedTick;
            if (elapsed >= 0 && elapsed < 8)
                Thread.Sleep((int)(8 - elapsed));
        }
    }

    public void HandleControlEvent(ControlEventMessage msg)
    {
        if (_disposed) return;
        _queue.TryAdd(() =>
        {
            ProcessControlEvent(msg);
            if (msg.Type is "mouse" or "scroll" or "key" or "text_commit")
                OnUserInputActivity?.Invoke(msg.WindowId ?? 0);
        });
    }

    public void PasteDroppedFiles(uint windowId, IReadOnlyList<string> filePaths)
    {
        if (_disposed || filePaths.Count == 0) return;
        _queue.TryAdd(() =>
        {
            IntPtr hwnd = ResolveHwnd(windowId);
            if (hwnd == IntPtr.Zero) return;
            ActivateWindowForInput(hwnd, isPopup: false);
            Thread.Sleep(55);
            SendKeyChord(0x56 /* V */, KeyCodeMapper.ModCtrl);
            var names = string.Join(", ", filePaths.Select(System.IO.Path.GetFileName));
            OnDebugLog?.Invoke(L10n.F("host.input_pasted", names));
        });
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        try { _restoreCursorCts?.Cancel(); } catch { }
        _queue.CompleteAdding();
    }

    private void WorkerLoop()
    {
        foreach (var work in _queue.GetConsumingEnumerable())
        {
            if (_disposed) break;
            try { work(); }
            catch { }
        }
    }

    private static IntPtr ResolveHwnd(uint windowId)
    {
        if (windowId == 0 || windowId == MultiWindowCaptureManager.FullDesktopWindowId)
            return IntPtr.Zero;
        var hwnd = new IntPtr(unchecked((int)windowId));
        return Win32Interop.IsWindow(hwnd) ? hwnd : IntPtr.Zero;
    }

    private void ProcessControlEvent(ControlEventMessage msg)
    {
        uint winId = msg.WindowId ?? 0;
        if (winId == MultiWindowCaptureManager.FullDesktopWindowId)
        {
            ProcessFullDesktopEvent(msg);
            return;
        }

        // Single-window HWNDs live on WinSta0\Default. If Windows is currently on WinSta0\Winlogon
        // (Lock Screen / LogonUI / UAC), never inject stray single-window clicks onto the secure desktop.
        int deskState = Win32Interop.GetInputDesktopState(out string activeDeskName);
        if (deskState == 1 || deskState == 2)
        {
            if ((msg.Type == "mouse" && msg.EventType == 1) || msg.Type is "key" or "text_commit" or "scroll")
            {
                WarnSecureDesktopSingleWindow(activeDeskName);
            }
            return;
        }

        EnsureInputThreadSyncedToDesktop(forceNow: msg.Type != "mouse" || (msg.EventType ?? 0) != 0);

        IntPtr hwnd = ResolveHwnd(winId);
        if (hwnd == IntPtr.Zero)
        {
            OnDebugLog?.Invoke(L10n.F("host.input_no_win", winId));
            return;
        }

        bool isPopup = Win32Interop.IsFloatingMenuOrPopup(hwnd);

        if (!IsCurrentProcessAdmin && !IsRunningAsSystem &&
            ((msg.Type == "mouse" && msg.EventType == 1) || msg.Type is "key" or "text_commit" or "scroll"))
        {
            Win32Interop.GetWindowThreadProcessId(hwnd, out uint targetPid);
            if (targetPid != 0 && Win32Interop.IsProcessElevated(targetPid))
            {
                WarnUipiBlocked(hwnd, targetPid);
                return;
            }
        }

        if (!isPopup &&
            ((msg.Type == "mouse" && msg.EventType is 1 or 2 or 3) ||
             msg.Type is "scroll" or "key" or "text_commit"))
        {
            OnNormalWindowInteracted?.Invoke(winId);
        }

        var bounds = Win32Interop.GetVisibleWindowBounds(hwnd);
        double dpiScale = Win32Interop.GetDpiScale(hwnd);

        switch (msg.Type)
        {
            case "mouse":
            {
                int type = msg.EventType ?? 0;
                if (type == 4) // Cursor exited proxy window
                {
                    ScheduleHostCursorRestore(20);
                    return;
                }

                int px = bounds.Left + (int)Math.Round((msg.X ?? 0f) * dpiScale);
                int py = bounds.Top + (int)Math.Round((msg.Y ?? 0f) * dpiScale);
                px = Math.Clamp(px, bounds.Left + 1, Math.Max(bounds.Left + 1, bounds.Right - 2));
                py = Math.Clamp(py, bounds.Top + 1, Math.Max(bounds.Top + 1, bounds.Bottom - 2));

                if (type == 0) // Hover move
                {
                    long nowMs = Environment.TickCount64;
                    if (nowMs - _lastHoverTickMs < 30) return;
                    _lastHoverTickMs = nowMs;

                    if (!isPopup && (!HoverCursorSync || SilentMode))
                        return;

                    SendMouseAbsolute(px, py, Win32Interop.MOUSEEVENTF_MOVE, 0);
                    InspectAndEmitCursor();
                    return;
                }

                uint button = msg.Button ?? 0;
                if (type == 1) // Down
                {
                    _isRemoteButtonDown = true;
                    SaveHostCursorBeforeWarp();
                    ActivateWindowForInput(hwnd, isPopup);
                    SendMouseAbsolute(px, py, Win32Interop.MOUSEEVENTF_MOVE, 0);
                    Thread.Sleep(8);
                    uint downFlag = button == 1
                        ? Win32Interop.MOUSEEVENTF_RIGHTDOWN
                        : (button == 2 ? Win32Interop.MOUSEEVENTF_MIDDLEDOWN : Win32Interop.MOUSEEVENTF_LEFTDOWN);
                    SendMouseAbsolute(px, py, downFlag, 0);
                    InspectAndEmitCursor();
                }
                else if (type == 3) // Drag
                {
                    CancelPendingHostCursorRestore();
                    SendMouseAbsolute(px, py, Win32Interop.MOUSEEVENTF_MOVE, 0);
                }
                else if (type == 2) // Up
                {
                    _isRemoteButtonDown = false;
                    uint upFlag = button == 1
                        ? Win32Interop.MOUSEEVENTF_RIGHTUP
                        : (button == 2 ? Win32Interop.MOUSEEVENTF_MIDDLEUP : Win32Interop.MOUSEEVENTF_LEFTUP);
                    SendMouseAbsolute(px, py, upFlag, 0);
                    InspectAndEmitCursor();
                    ScheduleHostCursorRestore(65);
                }
                break;
            }

            case "scroll":
            {
                uint scrollPhase = msg.ScrollPhase ?? 0;
                uint momentumPhase = msg.MomentumPhase ?? 0;
                var (wheelX, wheelY) = ComputeScrollWheelDeltas(
                    msg.WindowId ?? 0,
                    msg.DeltaX ?? 0f,
                    msg.DeltaY ?? 0f,
                    msg.IsContinuous ?? true,
                    scrollPhase,
                    momentumPhase
                );
                int restoreDelayMs = ResolveScrollCursorRestoreDelayMs(scrollPhase, momentumPhase);

                if (wheelX == 0 && wheelY == 0)
                {
                    if (_savedHostCursor != null)
                        ScheduleHostCursorRestore(restoreDelayMs);
                    break;
                }

                int px = bounds.Left + (int)Math.Round((msg.X ?? 0f) * dpiScale);
                int py = bounds.Top + (int)Math.Round((msg.Y ?? 0f) * dpiScale);
                px = Math.Clamp(px, bounds.Left + 1, Math.Max(bounds.Left + 1, bounds.Right - 2));
                py = Math.Clamp(py, bounds.Top + 1, Math.Max(bounds.Top + 1, bounds.Bottom - 2));

                SaveHostCursorBeforeWarp();
                MoveCursorIfNeeded(px, py);
                EmitScrollWheelInputs(wheelX, wheelY);
                ScheduleHostCursorRestore(restoreDelayMs);
                break;
            }

            case "key":
            {
                uint kc = msg.KeyCode ?? 0;
                uint mods = msg.Modifiers ?? 0;
                if ((msg.IsDown ?? true) && kc == 13 /* W */ && ((mods & KeyCodeMapper.ModCmd) != 0 || (mods & 256u) != 0))
                {
                    OnBeforeCloseWindow?.Invoke(msg.WindowId ?? 0);
                }
                ActivateWindowForInput(hwnd, isPopup);
                HandleKeyEvent(hwnd, kc, msg.IsDown ?? true, mods);
                break;
            }

            case "text_commit":
            {
                string? text = msg.Text;
                if (string.IsNullOrEmpty(text)) return;
                ActivateWindowForInput(hwnd, isPopup);
                SendUnicodeString(text);
                OnDebugLog?.Invoke(L10n.F("host.input_text", text));
                break;
            }

            case "resize_window":
            {
                float w = msg.Width ?? 0f;
                float h = msg.Height ?? 0f;
                if (w < 80f || h < 80f || isPopup || Win32Interop.IsZoomed(hwnd)) return;
                ResizeTargetWindow(hwnd, w, h, dpiScale);
                break;
            }
        }
    }

    private void ProcessFullDesktopEvent(ControlEventMessage msg)
    {
        bool isHighPriority = msg.Type != "mouse" || (msg.EventType ?? 0) != 0;
        int syncRc = EnsureInputThreadSyncedToDesktop(forceNow: isHighPriority);
        if (syncRc == -5)
        {
            if (isHighPriority)
                WarnSecureDesktopInputBlocked();
            return;
        }

        double dpi = Win32Interop.GetDpiScale(IntPtr.Zero);
        if (dpi <= 0.1) dpi = 1.0;

        switch (msg.Type)
        {
            case "mouse":
            {
                int type = msg.EventType ?? 0;
                if (type == 4) return;
                int px = (int)Math.Round((msg.X ?? 0f) * dpi);
                int py = (int)Math.Round((msg.Y ?? 0f) * dpi);
                uint button = msg.Button ?? 0;

                if (type == 0 || type == 3)
                {
                    SendMouseAbsolute(px, py, Win32Interop.MOUSEEVENTF_MOVE, 0);
                }
                else if (type == 1)
                {
                    SendMouseAbsolute(px, py, Win32Interop.MOUSEEVENTF_MOVE, 0);
                    uint downFlag = button == 1
                        ? Win32Interop.MOUSEEVENTF_RIGHTDOWN
                        : (button == 2 ? Win32Interop.MOUSEEVENTF_MIDDLEDOWN : Win32Interop.MOUSEEVENTF_LEFTDOWN);
                    if (SendMouseAbsolute(px, py, downFlag, 0) == 0 && !IsCurrentProcessAdmin && !IsRunningAsSystem)
                    {
                        WarnUipiBlocked(Win32Interop.GetForegroundWindow(), 0);
                    }
                }
                else if (type == 2)
                {
                    uint upFlag = button == 1
                        ? Win32Interop.MOUSEEVENTF_RIGHTUP
                        : (button == 2 ? Win32Interop.MOUSEEVENTF_MIDDLEUP : Win32Interop.MOUSEEVENTF_LEFTUP);
                    SendMouseAbsolute(px, py, upFlag, 0);
                }
                InspectAndEmitCursor();
                break;
            }
            case "scroll":
            {
                var (wheelX, wheelY) = ComputeScrollWheelDeltas(
                    MultiWindowCaptureManager.FullDesktopWindowId,
                    msg.DeltaX ?? 0f,
                    msg.DeltaY ?? 0f,
                    msg.IsContinuous ?? true,
                    msg.ScrollPhase ?? 0,
                    msg.MomentumPhase ?? 0
                );
                if (wheelX == 0 && wheelY == 0)
                    break;

                int px = (int)Math.Round((msg.X ?? 0f) * dpi);
                int py = (int)Math.Round((msg.Y ?? 0f) * dpi);
                MoveCursorIfNeeded(px, py);
                EmitScrollWheelInputs(wheelX, wheelY);
                break;
            }
            case "key":
            {
                uint keyCode = msg.KeyCode ?? 0;
                bool isDown = msg.IsDown ?? true;
                uint mods = msg.Modifiers ?? 0;
                // Remote Ctrl+Alt+Del (or RDP-standard Ctrl+Alt+End) triggers Windows Software SAS when running via Service
                if (isDown &&
                    (mods & KeyCodeMapper.ModCtrl) != 0 &&
                    (mods & KeyCodeMapper.ModAlt) != 0 &&
                    KeyCodeMapper.TryMapCgKeyCodeToVk(keyCode, out ushort sasVk) &&
                    (sasVk == 0x2E /* VK_DELETE */ || sasVk == 0x23 /* VK_END */))
                {
                    if (OnRequestSas != null)
                    {
                        OpenUULogger.Shared.Info("INPUT", "Forwarding remote Ctrl+Alt+Del/End as Windows Software SAS");
                        OnRequestSas.Invoke();
                        return;
                    }
                }
                HandleKeyEvent(IntPtr.Zero, keyCode, isDown, mods);
                break;
            }
            case "text_commit":
            {
                if (!string.IsNullOrEmpty(msg.Text))
                    SendUnicodeString(msg.Text);
                break;
            }
        }
    }

    private int EnsureInputThreadSyncedToDesktop(bool forceNow)
    {
        long now = Environment.TickCount64;
        if (!forceNow && now - _lastDesktopSyncTickMs < 80)
            return 1;
        _lastDesktopSyncTickMs = now;
        int rc = Win32Interop.SyncCurrentThreadToInputDesktop(out string deskName);
        if (rc == 2)
        {
            OpenUULogger.Shared.Info("INPUT", $"Input worker switched thread desktop to '{deskName}'");
        }
        return rc;
    }

    private void WarnSecureDesktopInputBlocked()
    {
        long now = Environment.TickCount64;
        if (now - _lastSecureDesktopWarnTickMs < 4000) return;
        _lastSecureDesktopWarnTickMs = now;
        OpenUULogger.Shared.Warn("INPUT", "Windows Secure Desktop (Winlogon/UAC) blocked input because OpenUU Service is not active");
        OnDebugLog?.Invoke(L10n.T("host.secure_desktop_blocked"));
    }

    private void WarnSecureDesktopSingleWindow(string desktopName)
    {
        long now = Environment.TickCount64;
        if (now - _lastSecureDesktopWarnTickMs < 4000) return;
        _lastSecureDesktopWarnTickMs = now;
        OpenUULogger.Shared.Warn("INPUT", $"Single-window input ignored while Windows is on '{desktopName}' desktop; switch to Full Desktop to unlock");
        OnDebugLog?.Invoke(L10n.T("host.input_locked_single_win"));
    }

    private void WarnUipiBlocked(IntPtr hwnd, uint pid)
    {
        long now = Environment.TickCount64;
        if (now - _lastUipiWarnTickMs < 2500) return;
        _lastUipiWarnTickMs = now;

        string title = hwnd != IntPtr.Zero ? Win32Interop.GetWindowTitle(hwnd).Trim() : "";
        string label = !string.IsNullOrEmpty(title) ? title : (pid != 0 ? $"PID {pid}" : L10n.T("host.uipi_admin_win"));
        OpenUULogger.Shared.Warn("INPUT", $"UIPI blocked input to elevated window '{label}' (pid={pid}) while OpenUU admin=False");
        OnDebugLog?.Invoke(L10n.F("host.uipi_warn", label));
    }

    private static void ActivateWindowForInput(IntPtr hwnd, bool isPopup)
    {
        if (hwnd == IntPtr.Zero || isPopup) return;
        if (Win32Interop.IsIconic(hwnd))
            Win32Interop.ShowWindow(hwnd, Win32Interop.SW_RESTORE);

        IntPtr fg = Win32Interop.GetForegroundWindow();
        if (fg == hwnd) return;

        // Avoid raising main window if foreground window is already an active floating menu/popover of the same process
        if (fg != IntPtr.Zero)
        {
            Win32Interop.GetWindowThreadProcessId(fg, out uint fgPid);
            Win32Interop.GetWindowThreadProcessId(hwnd, out uint targetPid);
            if (fgPid == targetPid && Win32Interop.IsFloatingMenuOrPopup(fg))
            {
                return;
            }
        }

        uint curThread = Win32Interop.GetCurrentThreadId();
        uint fgThread = fg != IntPtr.Zero ? Win32Interop.GetWindowThreadProcessId(fg, out _) : 0;
        bool attached = false;
        if (fgThread != 0 && fgThread != curThread)
            attached = Win32Interop.AttachThreadInput(curThread, fgThread, true);

        Win32Interop.BringWindowToTop(hwnd);
        Win32Interop.SetForegroundWindow(hwnd);

        if (attached)
            Win32Interop.AttachThreadInput(curThread, fgThread, false);

        // If Windows Foreground Lock prevented SetForegroundWindow from raising hwnd above covering windows,
        // lift hwnd to the top of the normal Z-order so SendInput clicks land directly on hwnd (not on an overlapping window).
        if (Win32Interop.GetForegroundWindow() != hwnd)
        {
            uint exStyle = Win32Interop.GetWindowLong(hwnd, Win32Interop.GWL_EXSTYLE);
            if ((exStyle & Win32Interop.WS_EX_TOPMOST) == 0)
            {
                const uint flags = Win32Interop.SWP_NOMOVE | Win32Interop.SWP_NOSIZE | Win32Interop.SWP_NOACTIVATE;
                Win32Interop.SetWindowPos(hwnd, Win32Interop.HWND_TOPMOST, 0, 0, 0, 0, flags);
                Win32Interop.SetWindowPos(hwnd, Win32Interop.HWND_NOTOPMOST, 0, 0, 0, 0, flags);
            }
            Win32Interop.SetForegroundWindow(hwnd);
        }
    }

    private static void ResizeTargetWindow(IntPtr hwnd, float logicalW, float logicalH, double dpiScale)
    {
        if (!Win32Interop.GetWindowRect(hwnd, out var rawRect)) return;
        var visRect = Win32Interop.GetVisibleWindowBounds(hwnd);

        // Preserve DWM invisible shadow frame margin when calling SetWindowPos, clamped to sane shadow
        // bounds so headless / monitor-off DWM clipping can never inflate the requested window size.
        int maxShadowBorder = Math.Max(24, (int)Math.Ceiling(32.0 * dpiScale));
        int borderW = Math.Clamp(rawRect.Width - visRect.Width, 0, maxShadowBorder);
        int borderH = Math.Clamp(rawRect.Height - visRect.Height, 0, maxShadowBorder);
        int leftInset = Math.Clamp(visRect.Left - rawRect.Left, 0, maxShadowBorder);
        int topInset = Math.Clamp(visRect.Top - rawRect.Top, 0, maxShadowBorder);

        var workArea = Win32Interop.GetMonitorWorkArea(hwnd);
        int maxVisW = Math.Max(160, workArea.Width);
        int maxVisH = Math.Max(120, workArea.Height);

        int targetVisW = Math.Clamp((int)Math.Round(logicalW * dpiScale), 160, maxVisW);
        int targetVisH = Math.Clamp((int)Math.Round(logicalH * dpiScale), 120, maxVisH);
        if (Math.Abs(targetVisW - visRect.Width) < 4 && Math.Abs(targetVisH - visRect.Height) < 4)
            return;

        // If growing would push the right/bottom edge outside the containing monitor work area
        // (common when the Windows monitor is powered off and falls back to a small headless desktop),
        // pull the window origin inside workArea first so Windows/DWM does not clamp and fight the resize.
        int desiredVisLeft = visRect.Left;
        int desiredVisTop = visRect.Top;
        bool needsMove = false;
        if (desiredVisLeft + targetVisW > workArea.Right)
        {
            desiredVisLeft = Math.Max(workArea.Left, workArea.Right - targetVisW);
            needsMove = true;
        }
        if (desiredVisTop + targetVisH > workArea.Bottom)
        {
            desiredVisTop = Math.Max(workArea.Top, workArea.Bottom - targetVisH);
            needsMove = true;
        }

        uint flags = Win32Interop.SWP_NOZORDER | Win32Interop.SWP_NOACTIVATE | Win32Interop.SWP_ASYNCWINDOWPOS;
        if (!needsMove)
            flags |= Win32Interop.SWP_NOMOVE;

        Win32Interop.SetWindowPos(
            hwnd,
            IntPtr.Zero,
            desiredVisLeft - leftInset,
            desiredVisTop - topInset,
            targetVisW + borderW,
            targetVisH + borderH,
            flags
        );
    }

    private void CancelPendingHostCursorRestore()
    {
        _restoreCursorGen++;
        var prev = _restoreCursorCts;
        _restoreCursorCts = null;
        if (prev != null)
        {
            try { prev.Cancel(); } catch { }
            try { prev.Dispose(); } catch { }
        }
    }

    private void SaveHostCursorBeforeWarp()
    {
        if (!SilentMode) return;
        CancelPendingHostCursorRestore();
        if (_savedHostCursor == null && Win32Interop.GetCursorPos(out var pt))
            _savedHostCursor = pt;
    }

    private void ScheduleHostCursorRestore(int delayMs)
    {
        if (!SilentMode)
        {
            CancelPendingHostCursorRestore();
            _savedHostCursor = null;
            return;
        }
        if (_savedHostCursor == null)
        {
            CancelPendingHostCursorRestore();
            return;
        }
        CancelPendingHostCursorRestore();
        long gen = _restoreCursorGen;
        var cts = new CancellationTokenSource();
        _restoreCursorCts = cts;
        var ct = cts.Token;
        _ = Task.Run(async () =>
        {
            try
            {
                await Task.Delay(delayMs, ct);
                if (ct.IsCancellationRequested || _disposed) return;
                _queue.TryAdd(() =>
                {
                    if (_disposed || gen != _restoreCursorGen || _isRemoteButtonDown)
                        return;
                    if (_savedHostCursor is { } saved)
                    {
                        _savedHostCursor = null;
                        Win32Interop.SetCursorPos(saved.X, saved.Y);
                    }
                });
            }
            catch (OperationCanceledException)
            {
            }
            catch
            {
            }
        }, ct);
    }

    private static int ResolveScrollCursorRestoreDelayMs(uint scrollPhase, uint momentumPhase)
    {
        // Active continuous gesture or momentum coasting: keep cursor anchored and only use a safety-net timeout
        // in case the end-phase packet is lost over the network.
        if (scrollPhase is 1 or 2 || momentumPhase is 1 or 2)
            return 650;
        // Finger lifted: momentum may begin on the next client frame (~16-80ms), so wait briefly before restoring.
        if (scrollPhase == 4)
            return 140;
        // Momentum explicitly finished: restore promptly.
        if (momentumPhase == 3)
            return 45;
        // Unphased discrete wheel or continuous stream without phase markers.
        return 220;
    }

    private static void MoveCursorIfNeeded(int screenX, int screenY)
    {
        if (Win32Interop.GetCursorPos(out var cur) && cur.X == screenX && cur.Y == screenY)
            return;
        SendMouseAbsolute(screenX, screenY, Win32Interop.MOUSEEVENTF_MOVE, 0);
    }

    private static uint SendMouseAbsolute(int screenX, int screenY, uint mouseFlags, int wheelDelta)
    {
        int vx = Win32Interop.GetSystemMetrics(Win32Interop.SM_XVIRTUALSCREEN);
        int vy = Win32Interop.GetSystemMetrics(Win32Interop.SM_YVIRTUALSCREEN);
        int vw = Math.Max(1, Win32Interop.GetSystemMetrics(Win32Interop.SM_CXVIRTUALSCREEN));
        int vh = Math.Max(1, Win32Interop.GetSystemMetrics(Win32Interop.SM_CYVIRTUALSCREEN));

        int absX = (int)Math.Round(((screenX - vx) * 65535.0) / Math.Max(1, vw - 1));
        int absY = (int)Math.Round(((screenY - vy) * 65535.0) / Math.Max(1, vh - 1));

        var input = new Win32Interop.INPUT
        {
            type = Win32Interop.INPUT_MOUSE,
            U = new Win32Interop.InputUnion
            {
                mi = new Win32Interop.MOUSEINPUT
                {
                    dx = absX,
                    dy = absY,
                    mouseData = wheelDelta,
                    dwFlags = mouseFlags | Win32Interop.MOUSEEVENTF_ABSOLUTE | Win32Interop.MOUSEEVENTF_VIRTUALDESK
                }
            }
        };
        return Win32Interop.SendInput(1, new[] { input }, Marshal.SizeOf<Win32Interop.INPUT>());
    }

    private (int WheelX, int WheelY) ComputeScrollWheelDeltas(
        uint windowId,
        float deltaX,
        float deltaY,
        bool isContinuous,
        uint scrollPhase,
        uint momentumPhase
    )
    {
        int wheelY;
        int wheelX;
        if (isContinuous)
        {
            if (windowId != _lastScrollWinId || scrollPhase == 1)
            {
                _scrollRemX = 0;
                _scrollRemY = 0;
                _lastScrollWinId = windowId;
            }
            const double scale = 3.5;
            _scrollRemY += deltaY * scale;
            _scrollRemX += -deltaX * scale;
            wheelY = (int)Math.Truncate(_scrollRemY);
            wheelX = (int)Math.Truncate(_scrollRemX);
            _scrollRemY -= wheelY;
            _scrollRemX -= wheelX;
            if (scrollPhase == 4 || momentumPhase == 3)
            {
                _scrollRemX = 0;
                _scrollRemY = 0;
            }
        }
        else
        {
            wheelY = (int)Math.Round(deltaY * 120f);
            wheelX = (int)Math.Round(-deltaX * 120f);
        }

        return (wheelX, wheelY);
    }

    private static void EmitScrollWheelInputs(int wheelX, int wheelY)
    {
        if (wheelY != 0)
        {
            var inY = new Win32Interop.INPUT
            {
                type = Win32Interop.INPUT_MOUSE,
                U = new Win32Interop.InputUnion
                {
                    mi = new Win32Interop.MOUSEINPUT
                    {
                        mouseData = wheelY,
                        dwFlags = Win32Interop.MOUSEEVENTF_WHEEL
                    }
                }
            };
            Win32Interop.SendInput(1, new[] { inY }, Marshal.SizeOf<Win32Interop.INPUT>());
        }

        if (wheelX != 0)
        {
            var inX = new Win32Interop.INPUT
            {
                type = Win32Interop.INPUT_MOUSE,
                U = new Win32Interop.InputUnion
                {
                    mi = new Win32Interop.MOUSEINPUT
                    {
                        mouseData = wheelX,
                        dwFlags = Win32Interop.MOUSEEVENTF_HWHEEL
                    }
                }
            };
            Win32Interop.SendInput(1, new[] { inX }, Marshal.SizeOf<Win32Interop.INPUT>());
        }
    }

    private void HandleKeyEvent(IntPtr hwnd, uint cgKeyCode, bool isDown, uint modifiers)
    {
        // Close remote window request from macOS / iOS / Android client (Cmd+W: keyCode=13, modifiers=8 or bit 256)
        if (hwnd != IntPtr.Zero && cgKeyCode == 13 /* W */ && ((modifiers & KeyCodeMapper.ModCmd) != 0 || (modifiers & 256u) != 0))
        {
            if (isDown)
                Win32Interop.PostMessage(hwnd, Win32Interop.WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
            return;
        }

        if (!KeyCodeMapper.TryMapCgKeyCodeToVk(cgKeyCode, out ushort vk))
            return;

        bool isModifierKey = vk is 0x10 or 0xA0 or 0xA1 or 0x11 or 0xA2 or 0xA3 or 0x12 or 0xA4 or 0xA5 or 0x5B or 0x5C;

        // Translate Mac/iOS/Android Command+<Key> shortcuts (Copy/Paste/Undo/Zoom `⌘+`/`⌘-`, Send `⌘+Enter`,
        // Comment `⌘+/`, Jump/Delete Word `⌘+←/→/⌫`, Switch Tab `⌘+Tab`, etc.) into Windows Ctrl+<Key>
        bool cmdAsCtrl = (modifiers & KeyCodeMapper.ModCmd) != 0 && !isModifierKey && vk != 0x1B;
        bool wantCtrl = ((modifiers & KeyCodeMapper.ModCtrl) != 0) || cmdAsCtrl;
        bool wantShift = (modifiers & KeyCodeMapper.ModShift) != 0;
        bool wantAlt = (modifiers & KeyCodeMapper.ModAlt) != 0;

        if (isDown && vk == 0x56 /* V */ && wantCtrl)
        {
            AwaitPendingClipboardCommits();
        }

        var inputs = new List<Win32Interop.INPUT>(8);

        if (isDown && !isModifierKey)
        {
            if (wantCtrl) inputs.Add(MakeVkInput(0x11, true));
            if (wantShift) inputs.Add(MakeVkInput(0x10, true));
            if (wantAlt) inputs.Add(MakeVkInput(0x12, true));
        }

        inputs.Add(MakeVkInput(vk, isDown));

        if (!isDown && !isModifierKey)
        {
            if (wantAlt) inputs.Add(MakeVkInput(0x12, false));
            if (wantShift) inputs.Add(MakeVkInput(0x10, false));
            if (wantCtrl) inputs.Add(MakeVkInput(0x11, false));
        }

        Win32Interop.SendInput((uint)inputs.Count, inputs.ToArray(), Marshal.SizeOf<Win32Interop.INPUT>());
    }

    private static void SendKeyChord(ushort vk, uint modifiers)
    {
        var list = new List<Win32Interop.INPUT>(4);
        if ((modifiers & KeyCodeMapper.ModCtrl) != 0) list.Add(MakeVkInput(0x11, true));
        list.Add(MakeVkInput(vk, true));
        list.Add(MakeVkInput(vk, false));
        if ((modifiers & KeyCodeMapper.ModCtrl) != 0) list.Add(MakeVkInput(0x11, false));
        Win32Interop.SendInput((uint)list.Count, list.ToArray(), Marshal.SizeOf<Win32Interop.INPUT>());
    }

    private static Win32Interop.INPUT MakeVkInput(ushort vk, bool isDown)
    {
        ushort scan = (ushort)Win32Interop.MapVirtualKey(vk, 0);
        uint flags = isDown ? 0u : Win32Interop.KEYEVENTF_KEYUP;
        if (vk is >= 0x21 and <= 0x2E or 0x5B or 0x5C or 0x6F or 0xA3 or 0xA5)
            flags |= Win32Interop.KEYEVENTF_EXTENDEDKEY;

        return new Win32Interop.INPUT
        {
            type = Win32Interop.INPUT_KEYBOARD,
            U = new Win32Interop.InputUnion
            {
                ki = new Win32Interop.KEYBDINPUT
                {
                    wVk = vk,
                    wScan = scan,
                    dwFlags = flags
                }
            }
        };
    }

    private static void SendUnicodeString(string text)
    {
        var inputs = new Win32Interop.INPUT[text.Length * 2];
        for (int i = 0; i < text.Length; i++)
        {
            ushort ch = text[i];
            inputs[i * 2] = new Win32Interop.INPUT
            {
                type = Win32Interop.INPUT_KEYBOARD,
                U = new Win32Interop.InputUnion
                {
                    ki = new Win32Interop.KEYBDINPUT
                    {
                        wVk = 0,
                        wScan = ch,
                        dwFlags = Win32Interop.KEYEVENTF_UNICODE
                    }
                }
            };
            inputs[i * 2 + 1] = new Win32Interop.INPUT
            {
                type = Win32Interop.INPUT_KEYBOARD,
                U = new Win32Interop.InputUnion
                {
                    ki = new Win32Interop.KEYBDINPUT
                    {
                        wVk = 0,
                        wScan = ch,
                        dwFlags = Win32Interop.KEYEVENTF_UNICODE | Win32Interop.KEYEVENTF_KEYUP
                    }
                }
            };
        }
        Win32Interop.SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<Win32Interop.INPUT>());
    }

    private void InspectAndEmitCursor()
    {
        try
        {
            var ci = new Win32Interop.CURSORINFO { cbSize = Marshal.SizeOf<Win32Interop.CURSORINFO>() };
            if (!Win32Interop.GetCursorInfo(ref ci) || ci.hCursor == IntPtr.Zero)
                return;

            string kind = SystemCursorHandles.Value.TryGetValue(ci.hCursor, out var mapped) ? mapped : "arrow";
            if (kind != _lastCursorKind)
            {
                _lastCursorKind = kind;
                OnCursorKindChanged?.Invoke(kind);
            }
        }
        catch
        {
        }
    }

    private static Dictionary<IntPtr, string> BuildCursorMap()
    {
        var map = new Dictionary<IntPtr, string>();
        void Add(int id, string name)
        {
            IntPtr h = Win32Interop.LoadCursor(IntPtr.Zero, id);
            if (h != IntPtr.Zero) map[h] = name;
        }
        Add(Win32Interop.IDC_ARROW, "arrow");
        Add(Win32Interop.IDC_IBEAM, "ibeam");
        Add(Win32Interop.IDC_HAND, "pointing_hand");
        Add(Win32Interop.IDC_SIZEWE, "resize_lr");
        Add(Win32Interop.IDC_SIZENS, "resize_ud");
        Add(Win32Interop.IDC_SIZENWSE, "resize_lr");
        Add(Win32Interop.IDC_SIZENESW, "resize_lr");
        Add(Win32Interop.IDC_SIZEALL, "open_hand");
        Add(Win32Interop.IDC_CROSS, "crosshair");
        return map;
    }
}
