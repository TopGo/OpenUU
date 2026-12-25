# Changelog / 更新日志

This file tracks key updates for each OpenUU release and stays in sync with GitHub Releases. Starting with `v0.7.15`, all release notes are published in both **English** and **Simplified Chinese (简体中文)**.

本文件记录 OpenUU 各版本的核心更新内容，并与 GitHub Releases 发布说明保持同步。自 `v0.7.15` 起，所有发布说明均同步提供**英文**与**简体中文**版本。

## [v0.13.0] - 2026-12-25

### English

**Upgrading from v0.12.5?** Update **both ends** for the new **Remote File Manager** (Finder-grade macOS window & Web UI, bidirectional resumable streaming, headless control-only connect), **Remote Terminal** (native POSIX PTY / Windows ConPTY with 256 KiB credit flow control and `SwiftTerm` VT100/256-color rendering on macOS), opt-in **Direct/P2P Unlimited Quality (`quality_mode = 99`)** (`16–80 Mbps`, 1:1 physical pixels, uncapped refresh rate), **exact full-frame change detection & immediate input-triggered capture wakeup** across Windows, Linux, and macOS Hosts ([#98](https://github.com/onekb/OpenUU/issues/98)), **cross-platform voice input / dictation fixes** (macOS, Windows, iOS, Android), and **Linux Host bidirectional clipboard sync**.

#### 1. Remote File Manager & Bidirectional Resumable File Transfer
- **Unified Host File Service (`openuu-core`).** Added `FsRequest` / `FsResponse` RPCs (`get_roots`, `list_dir`, `stat`, `mkdir`, `rename`, `delete`, `preview`, `download`, `cancel_transfer`) across macOS, Windows, and Linux Hosts with path canonicalization, root-delete protection, and optional restricted-root sandboxing. Enabled by default (`allow_remote_files = true`) and live-toggleable anytime in **Security & Permissions**.
- **Dedicated Resumable File Stream (`StreamType::FileTransfer`).** Low-priority (`-1`) QUIC streaming with byte-offset resume (`offset`), atomic `.openuu.part` commits, mid-transfer cancellation, and relay-aware pacing (~384 KiB/s when sharing a relay with active video; full speed on LAN/P2P or headless relay).
- **Finder-Grade macOS File Manager, Web UI & Headless Direct Connect.** Built a native `NavigationSplitView` + sortable multi-select `Table` window on macOS (clickable/editable breadcrumb path bar via `⌘L`, Quick Look preview for text/code/images, right-click context menu, Safari-style transfer popover, drag-onto-folder upload, **"Open Terminal Here"**) and an interactive File Manager overlay in OpenUU Web. Clicking **Files (`📁`)** or **Terminal (`>_`)** on any macOS Device List card (even when disconnected) opens a headless control-only session without starting video streaming.

#### 2. Remote Terminal (Native PTY / ConPTY) with Credit-Based Flow Control
- **Cross-Platform Host PTY (`openuu-core`).** Zero-external-dependency native POSIX PTY on macOS & Linux (`posix_openpt` / `TIOCSWINSZ`) and native `ConPTY` on Windows (`CreatePseudoConsole`), automatically cleaning up child shell processes on session disconnect. Enabled by default (`allow_remote_terminal = true`) and live-toggleable in **Security & Permissions**.
- **Credit-Based Backpressure (`TermFlowCredit`).** Each terminal session maintains an independent 256 KiB credit window so heavy stdout bursts (`find /`, `yes`) never head-of-line block mouse, keyboard, or control frames over QUIC, relay, or WebRTC DataChannels.
- **macOS `SwiftTerm` & Web Multi-Tab Terminal.** Full ANSI / VT100 / xterm-256color interactive rendering on macOS via `SwiftTerm` (`vim`, `htop`, `tmux`, Tab completion, arrow history, `Ctrl+C`/`Ctrl+D`, debounced `TermResize`, live link/RTT/geometry status bar, `⌘+`/`⌘-` font zoom, drag-local-files-to-upload into current `cwd`, **"Open in File Manager"**) plus a multi-tab terminal with a mobile accessory key bar (`ESC`, `TAB`, sticky `CTRL`/`ALT`, `Ctrl+C`, arrows, quick commands) on OpenUU Web.

#### 3. Opt-In Direct/P2P Unlimited Quality Mode (`quality_mode = 99`, Desktop)
- **Manual Opt-In in Settings (macOS, Windows, Linux).** Added a **Show Unlimited option in Quality menu (Direct/P2P only)** toggle (disabled by default) in Settings. When enabled, **Unlimited** appears in the proxy window quality menu on all non-relay direct links (LAN, Iroh Direct, Tailscale Direct, WebRTC P2P) and automatically falls back to Original (`1`) on relay paths.
- **1:1 Uncapped Native Streaming & Smooth Bitrate Curve.** Bypasses dynamic resolution downscaling and `3200px`/`2560px` long-edge caps to stream native 1:1 physical pixels (auto-switching to HEVC above `4096px`) at uncapped display refresh rates (up to `240 Hz`), tuned to a smooth `16–80 Mbps` (`1.35×` burst) curve and exempted from `video_queue` direct-backlog forced stream-reset loops to eliminate Iroh P2P keyframe stutter.

#### 4. Exact Frame Change Detection, Input-Triggered Capture Wakeup ([#98](https://github.com/onekb/OpenUU/issues/98)) & Linux Clipboard Sync
- **Windows (`ScreenCaptureEngine`, `InputInjector`, `MultiWindowCaptureManager`).** Replaced the sparse `64×48` pixel-hash check with an exact full-frame BGRA comparison (`Span<byte>.SequenceEqual`) so 1-pixel UI updates (button hover, caret blink, checkboxes) are never dropped while truly static screens still send 0 bytes, and added `AutoResetEvent` immediate capture wakeup on remote mouse/scroll/key/text input.
- **Linux (`BgraVideoEncoder`, `HostSessionCoordinator`).** Replaced `fast_sample_hash` (~2048 samples) with exact full-frame `bgrx_frames_equal` comparison (ignoring the X/alpha padding byte) and `Condvar::wait_timeout` immediate input wakeup, plus **bidirectional text clipboard sync** on Linux Hosts.
- **macOS (`ScreenCaptureEngine`, `InputInjector`, `MultiWindowCaptureManager`).** Wired user input events to a debounced 90 ms on-demand probe (`SCScreenshotManager.captureSampleBuffer` + `pixelBuffersEqual`) that cancels automatically when ScreenCaptureKit delivers a frame, catching subtle WindowServer-missed updates with zero extra idle bandwidth.

#### 5. Cross-Platform Voice Input / Dictation Fixes & Android Pointer Cursor Mapping
- **macOS (`ProxyInteractiveView`).** Commit remaining marked text in `unmarkText()` instead of discarding it, implement `attributedSubstring` and `.textAlternatives`, and expose `AXTextArea` Accessibility text-input semantics for system Dictation and third-party voice IMEs.
- **Windows (`ProxyWindow`).** Embedded a transparent TSF/UIA `TextBox` sink (`ImeTextSink`) inside `InteractiveSurface` so Windows Voice Typing (`Win+H`) and modern TSF voice IMEs reliably deliver dictated text without breaking shortcuts or CJK IME composition.
- **iOS (`DirectRemoteIMETextField`) & Android (`DirectRemoteImeEditText`, `AndroidRemoteInputMapper`).** Overrode `unmarkText()` / `insertDictationResult(_:)` with incremental prefix tracking on iOS so active streaming Dictation isn't interrupted; overrode `finishComposingText()` / `commitText(...)` with in-place `Editable.replace(...)` on Android so continuous voice recording isn't aborted, and added external mouse/trackpad remote cursor shape mapping on Android.

#### 6. Window Ergonomics, Resize Stability & UI Polish
- **macOS WeChat 4.2 Preview Window Close Safety (`AXWindowLookup`).** Non-main WeChat windows now try `Esc` first, and preview/frameless/floating windows (`图片和视频`) never fall back to `AXCloseButton` or `⌘W`, preventing accidental closure of the main WeChat window.
- **Proxy Resize Anti-Oscillation & Headless Windows Clamping.** Added `ProxyWindowResizePolicy` on macOS and DWM work-area clamping in Windows `InputInjector.ResizeWindow` to eliminate aspect-ratio bounce against Full Desktop or headless/monitor-off Windows hosts.
- **Live Link Route in Video Debug HUD & Windows Button Wrapping ([#79](https://github.com/onekb/OpenUU/issues/79)).** Added live connection path & RTT (`Link: LAN / P2P / Relay`) to the macOS and Windows video debug HUD across all 10 locales, and wrapped Windows `MainWindow` action buttons to prevent clipping on narrow widths.

**Installation.** End active sessions before updating. macOS DMGs (`arm64` and `x86_64`) are signed with our organization `Developer ID Application` certificate and Hardened Runtime. Windows packages and plugins are unsigned. Android uses build `1300`. iOS unsigned IPA requires sideload signing. *(Note: HarmonyOS NEXT is not included in `v0.13.0` and remains on `v0.12.5` while its next update is being finalized.)* Verify downloads with [SHA256SUMS.txt](https://github.com/onekb/OpenUU/releases/download/v0.13.0/SHA256SUMS.txt).

### 简体中文

**从 v0.12.5 升级？** 建议**两端同步更新**以解锁全新的**远程文件管理**（macOS Finder 级独立窗口与网页版界面、双向断点续传、无画面直连）、**远程终端**（跨平台原生 POSIX PTY / Windows ConPTY、256 KiB 信用流控、macOS `SwiftTerm` 真终端渲染）、桌面端手动开启的**直连 / P2P「无限制画质（`quality_mode = 99`）」**（`16–80 Mbps`、1:1 原生物理像素、满刷新率）、Windows / Linux / macOS 被控端**全帧精确变化检测与输入即时唤醒采集**（[#98](https://github.com/onekb/OpenUU/issues/98)）、**全平台语音输入 / 听写修复**（macOS、Windows、iOS、Android），以及 **Linux 被控端双向剪贴板同步**。

#### 1. 远程文件管理与双向断点续传
- **核心统一文件服务（`openuu-core`）。** macOS、Windows、Linux 被控端统一支持根目录/盘符枚举、目录浏览、创建目录、重命名、永久删除、轻量预览、下载与取消，内置路径规范化与根目录删除保护；默认开启（`允许远程文件管理`），可在「安全与权限」中随时热切换关闭。
- **独立低优流式传输（`StreamType::FileTransfer`）。** 基于独立低优先级（`-1`）QUIC 流实现任意大文件双向传输、`offset` 断点续传与 `.openuu.part` 原子落盘；中继模式且同时传输画面时自动温和限速（~384 KiB/s）保障远控流畅度，局域网与 P2P 全速跑满。
- **Finder 级 macOS 文件管理、网页版界面与一键无头直连。** macOS 控制端采用 `NavigationSplitView` + 可排序多选 `Table`、可点击/编辑面包屑路径栏（`⌘L`）、文本/代码/图片免下载 Quick Look 预览、完整右键菜单、Safari 风格顶部传输队列 Popover、拖入文件夹上传及**「在此打开终端」**联动；网页版同步提供可视化文件管理器。在 macOS「设备列表」卡片（即使尚未连接）或底部抽屉点击 `📁 文件` / `>_ 终端`，可直接建立**无画面直连会话**（不拉视频流、无需录屏权限）。

#### 2. 远程终端（原生 PTY / ConPTY）与信用窗口流控
- **跨平台零外部依赖 PTY 后端（`openuu-core`）。** macOS / Linux 采用原生 POSIX PTY，Windows 采用原生 `ConPTY`，断开连接自动清理全部子 Shell 进程；默认开启（`允许远程终端`），可在「安全与权限」中随时关闭。
- **256 KiB 信用窗口流控（`TermFlowCredit`）。** 每个终端会话独立维护 256 KiB 信用流控窗口，即使远端海量刷屏输出（`find /`、`yes`）也不会阻塞鼠标、键盘和控制心跳，兼容所有 QUIC / 中继 / WebRTC 通道。
- **macOS `SwiftTerm` 真终端与网页版多标签终端。** macOS 接入 `SwiftTerm` 原始字节流渲染，完整支持 256 色、`vim`、`htop`、`tmux`、Tab 补全、方向键历史、`Ctrl+C`/`Ctrl+D`、50 ms 防抖 `TermResize`、底部链路/延迟/行列尺寸状态栏、`⌘+`/`⌘-` 字号缩放、拖拽本地文件直接上传至当前目录及**「在文件管理中打开」**；网页版支持多标签终端与手机端虚拟扩展按键条（`ESC / TAB / CTRL 锁定 / ALT / Ctrl+C / 方向键 / 快捷命令`）。

#### 3. 直连 / P2P「无限制画质（`quality_mode = 99`）」（桌面端）
- **设置页手动开启门槛（macOS / Windows / Linux）。** 在设置页新增默认关闭的「在画质菜单中显示『无限制』档位（仅直连/P2P）」开关；开启后在所有非中继直连链路（局域网、Iroh 直连、Tailscale 直连、WebRTC P2P）下可选「无限制」，走中继时自动隐藏并回退至「原画」。
- **1:1 原生满刷直传与流畅码率调优。** 开启后被控端跳过动态分辨率与 `3200px`/`2560px` 长边限制，严格按 1:1 原生物理像素采集编码（长边 `> 4096px` 自动切 HEVC）、跟随显示器刷新率（最高 `240 Hz`）；码率曲线调优至 `16–80 Mbps`（峰值 `1.35×`），并解除直连路径 `video_queue` 强制掐流重发 IDR 的死循环，消除 Iroh P2P 直连下的高码率周期卡顿。

#### 4. 全帧精确变化检测、输入即时唤醒采集（[#98](https://github.com/onekb/OpenUU/issues/98)）与 Linux 双向剪贴板
- **Windows（`ScreenCaptureEngine` / `InputInjector` / `MultiWindowCaptureManager`）。** 用全帧 BGRA 精确对比（`Span<byte>.SequenceEqual`）替代原先的 `64×48` 稀疏抽样哈希，彻底解决按钮高亮、输入光标闪烁、复选框等微小局部变化被误判为无变化而停在旧帧的问题，完全静止画面仍保持 0 流量；鼠标/滚轮/键盘/文本输入后通过 `AutoResetEvent` 立即唤醒采集循环。
- **Linux（`BgraVideoEncoder` / `HostSessionCoordinator`）。** 用全帧 `bgrx_frames_equal` 精确比对替代约 2048 采样点哈希，采集循环改用 `Condvar::wait_timeout` 收到输入即时唤醒；同时**新增 Linux 被控端双向文本剪贴板同步**。
- **macOS（`ScreenCaptureEngine` / `InputInjector` / `MultiWindowCaptureManager`）。** 接入输入后 90 ms 防抖按需探测（`SCScreenshotManager.captureSampleBuffer` + `pixelBuffersEqual`），若 ScreenCaptureKit 正常推送新帧则自动取消，兜底补捉 WindowServer 漏报的局部刷新且空闲零额外流量。

#### 5. 全平台语音输入 / 听写修复与 Android 外接指针光标映射
- **macOS（`ProxyInteractiveView`）。** 修复 `unmarkText()` 直接丢弃未提交组合文本导致系统听写及语音输入法丢字的问题，补齐 `attributedSubstring`、`.textAlternatives` 与 Accessibility `AXTextArea` 文本框语义。
- **Windows（`ProxyWindow`）。** 在 `InteractiveSurface` 内嵌透明 TSF/UIA `TextBox` 接收器（`ImeTextSink`），使 Windows 自带语音输入（`Win+H`）与现代 TSF 语音输入法稳定上屏，同时不影响快捷键与中文拼音输入。
- **iOS（`DirectRemoteIMETextField`）与 Android（`DirectRemoteImeEditText` / `AndroidRemoteInputMapper`）。** iOS 覆写 `unmarkText()` 与 `insertDictationResult(_:)` 并在系统流式听写期间改用增量前缀追踪；Android 覆写 `finishComposingText()` / `commitText(...)` 并改为原地 `Editable.replace(...)` 避免打断连续语音录音，同时新增 Android 外接鼠标/触控板远端光标形状映射。

#### 6. 窗口交互稳定性与界面细节打磨
- **macOS 微信 4.2「图片和视频」预览窗防误关（`AXWindowLookup`）。** 非主窗口的微信子窗优先发 `Esc` 关闭，预览/无边框/悬浮窗严禁回退触发 `AXCloseButton` 或 `⌘W`，防止误关微信主窗口。
- **代理窗口缩放防抖与 Windows 熄屏/无头宿主保护。** 抽离 macOS `ProxyWindowResizePolicy` 并强化 Windows `InputInjector.ResizeWindow` 的 DWM 工作区边界收拢，消除连接整屏或熄屏无头 Windows 宿主时的宽高比弹跳。
- **视频调试浮窗新增实时连接链路 + Windows 按钮自动换行（[#79](https://github.com/onekb/OpenUU/issues/79)）。** macOS 与 Windows 视频调试浮窗（全 10 语种）新增实时链路路径与延迟行，修复 Windows 主窗口窄宽度下操作按钮被裁切的问题。

**安装说明。** 更新前请先断开正在进行的远控会话。macOS 双架构 DMG（`arm64` 与 `x86_64`）均已使用组织 `Developer ID Application` 证书与 Hardened Runtime 签名；Windows 安装包与插件未签名；Android 版本号为 `1300`；iOS 未签名 IPA 需自签安装。*（注：本次 `v0.13.0` 暂不包含鸿蒙 HarmonyOS NEXT 安装包更新，鸿蒙端维持 `v0.12.5`，待新版本收尾后单独同步。）* 下载后可通过 [SHA256SUMS.txt](https://github.com/onekb/OpenUU/releases/download/v0.13.0/SHA256SUMS.txt) 校验文件完整性。

## [v0.13.0-exp.7] - 2026-12-24 (Beta Pre-release)

### English

**Fixed stale frames on small UI changes and improved input-to-display responsiveness across Windows, Linux, and macOS Hosts (#98), plus Linux Host bidirectional clipboard sync.**

#### 1. Exact Frame Change Detection & Input-Triggered Capture Wakeup (#98)
- **Windows (`ScreenCaptureEngine`, `InputInjector`, `MultiWindowCaptureManager`).** Replaced the sparse `64×48` pixel-hash check with an exact full-frame BGRA comparison (`Span<byte>.SequenceEqual`) so even a 1-pixel UI change (button hover/click, caret blink, checkbox) is never dropped as unchanged while truly static frames still send 0 bytes. Added `NotifyUserInput()` wakeup (`AutoResetEvent` + `WaitHandle.WaitAny`) on mouse, scroll, keyboard, and text input so the capture loop wakes immediately without waiting out the frame interval.
- **Linux (`BgraVideoEncoder`, `HostSessionCoordinator`).** Replaced the ~2048-sample `fast_sample_hash` with an exact full-frame BGRx comparison (`bgrx_frames_equal`, ignoring the X/alpha padding byte) with unit tests, and switched capture loop pacing to `Condvar::wait_timeout` woken immediately on remote input events.
- **macOS (`ScreenCaptureEngine`, `InputInjector`, `MultiWindowCaptureManager`).** Wired `onWindowUserInput` to a debounced 90 ms on-demand probe (`SCScreenshotManager.captureSampleBuffer`) that cancels automatically whenever ScreenCaptureKit delivers a fresh frame and compares full pixel planes (`pixelBuffersEqual`) before encoding, catching subtle WindowServer-missed UI updates with 0 extra bandwidth when unchanged.

#### 2. Linux Host Bidirectional Clipboard Sync
- Added `clipboard_poll_loop` and `apply_remote_clipboard_text` in `openuu-linux` so Linux Hosts synchronize clipboard text bidirectionally with connected clients.

#### 3. Includes All `v0.13.0-exp.6` Updates
- Cross-platform voice input / dictation delivery fixes across macOS, Windows, iOS, Android, and HarmonyOS, Android external pointer cursor mapping, and Direct/P2P Unlimited Quality (`quality_mode = 99`) improvements.

### 简体中文

**修复 Windows、Linux、macOS 被控端在画面局部微小变化时停在旧帧的问题，并实现输入事件即时唤醒采集（#98），同时新增 Linux 被控端双向剪贴板同步。**

#### 1. 精确帧变化检测与输入即时唤醒（#98）
- **Windows（`ScreenCaptureEngine` / `InputInjector` / `MultiWindowCaptureManager`）。** 用全帧 BGRA 精确对比（`Span<byte>.SequenceEqual`）替代原先的 `64×48` 稀疏抽样哈希，彻底解决按钮高亮、输入光标、复选框等小区域变化被误判为无变化而停帧的问题，同时完全静止画面仍保持 0 流量；鼠标/滚轮/键盘/文本输入后通过 `AutoResetEvent` 立即唤醒采集循环，不再等待帧间隔休眠结束。
- **Linux（`BgraVideoEncoder` / `HostSessionCoordinator`）。** 用全帧 BGRx 精确比较（`bgrx_frames_equal`，自动屏蔽 X/Alpha 填充字节）替代原先约 2048 采样点的 `fast_sample_hash` 并补充单元测试；采集循环改用 `Condvar::wait_timeout`，收到远端输入后立即唤醒。
- **macOS（`ScreenCaptureEngine` / `InputInjector` / `MultiWindowCaptureManager`）。** 接入 `onWindowUserInput` 与 90 ms 防抖按需探测（`SCScreenshotManager.captureSampleBuffer`）：若 ScreenCaptureKit 正常推送新帧则自动取消；若 WindowServer 漏报局部更新，则在逐行精确像素比对（`pixelBuffersEqual`）确认画面确有变化时立即编码发送，无变化时不产生任何额外流量。

#### 2. Linux 被控端双向剪贴板同步
- 在 `openuu-linux` 中新增 `clipboard_poll_loop` 与 `apply_remote_clipboard_text`，支持 Linux 被控端与控制端之间的双向文本剪贴板同步。

#### 3. 包含 `v0.13.0-exp.6` 全部更新
- 全平台（macOS、Windows、iOS、Android、鸿蒙）语音输入 / 听写修复、Android 外接指针光标形状映射，以及直连 / P2P 无限制画质（`quality_mode = 99`）流畅度优化。

## [v0.13.0-exp.6] - 2026-12-22 (Beta Pre-release)

### English

**Fixed voice input / dictation text delivery to the remote host across desktop and mobile clients (macOS, Windows, iOS, Android, and HarmonyOS), plus Android external pointer cursor mapping.**

#### 1. Cross-Platform Voice Input / Dictation Fix
- **macOS (`ProxyInteractiveView`).** Commit remaining marked text in `unmarkText()` instead of discarding it (fixing macOS native Dictation and voice IMEs that finalize via `unmarkText()`), implement `attributedSubstring(forProposedRange:actualRange:)` and `.textAlternatives` marked attributes, and expose Accessibility text-input semantics (`AXTextArea` / `AXSelectedText` / `AXValue`) for third-party voice tools.
- **Windows (`ProxyWindow`).** Embedded a transparent TSF/UIA `TextBox` sink (`ImeTextSink`) inside `InteractiveSurface` so Windows Voice Typing (`Win+H`) and modern TSF voice IMEs detect a real editable text control and deliver committed dictation text without interfering with shortcuts, control keys, or CJK IME composition.
- **iOS (`DirectRemoteIMETextField`).** Overrode `unmarkText()` and `insertDictationResult(_:)` so dictation finalized via `unmarkText()` is flushed to the remote host, and tracked incremental prefix deltas during active iOS Dictation (`textInputMode?.primaryLanguage == "dictation"`) instead of mutating `text` mid-dictation.
- **Android (`DirectRemoteImeEditText`).** Overrode `finishComposingText()` and `commitText(...)` in `InputConnectionWrapper` so voice IMEs that finalize via `finishComposingText()` flush immediately, and switched `resetToSentinel()` to in-place `Editable.replace(...)` so `InputMethodManager.restartInput()` does not abort continuous voice recording. Also added remote desktop pointer cursor mapping (`AndroidRemoteInputMapper`).
- **HarmonyOS (`RemoteSurfaceCanvas`).** Narrowed `suppressSinkChange` to ignore only the sentinel reset echo (`\u200B`) so rapid voice chunks are never dropped.

#### 2. Includes All `v0.13.0-exp.5` Updates
- Direct/P2P Unlimited Quality (`quality_mode = 99`) smoothness fix & bitrate tuning (`16–80 Mbps`, `1.35×` peak), proxy resize stability, Debug HUD live link route, and Windows layout fixes.

### 简体中文

**修复全平台（macOS、Windows、iOS、Android、鸿蒙）语音输入/听写文字无法传递到被控端的问题，并补充 Android 外接指针光标形状映射。**

#### 1. 全平台语音输入 / 听写修复
- **macOS（`ProxyInteractiveView`）。** 修复 `unmarkText()` 直接丢弃未提交组合文本的问题（解决系统听写及语音输入法通过 `unmarkText()` 上屏时丢字），补齐 `attributedSubstring` 与 `.textAlternatives` 听写属性，并暴露 Accessibility 文本框语义（`AXTextArea` / `AXSelectedText` / `AXValue`）以兼容第三方桌面语音工具。
- **Windows（`ProxyWindow`）。** 在 `InteractiveSurface` 内嵌透明 TSF/UIA `TextBox` 接收器（`ImeTextSink`），使 Windows 自带语音输入（`Win+H`）与现代 TSF 语音输入法能够识别真实文本框并稳定投递语音文本，同时不影响原有快捷键、控制键及中文拼音输入。
- **iOS（`DirectRemoteIMETextField`）。** 覆写 `unmarkText()` 与 `insertDictationResult(_:)` 解决听写结束不触发 `.editingChanged` 导致文字卡死的问题；在系统听写进行中改用增量前缀追踪而非直接改写 `text`，避免中断 iOS 实时流式听写。
- **Android（`DirectRemoteImeEditText`）。** 在 `InputConnectionWrapper` 中覆写 `finishComposingText()` 与 `commitText(...)` 解决语音输入法结束组合不触发 `afterTextChanged` 的问题，并将 `resetToSentinel()` 改为原地 `Editable.replace(...)` 避免 `restartInput()` 中断连续语音录音；同步包含 Android 远端桌面指针光标映射。
- **鸿蒙（`RemoteSurfaceCanvas`）。** 仅在哨兵回声（`\u200B`）时抑制变更事件，避免连续语音分片被误丢弃。

#### 2. 包含 `v0.13.0-exp.5` 全部更新
- 直连 / P2P「无限制画质（`quality_mode = 99`）」流畅度修复与码率调优（`16–80 Mbps`，峰值 `1.35×`）、代理窗口缩放防抖、调试浮窗实时链路展示及 Windows 按钮换行修复。

## [v0.13.0-exp.5] - 2026-12-21 (Beta Pre-release)

### English

**Fixed Direct/P2P Unlimited Quality (`quality_mode = 99`) stuttering by exempting mode 99 on direct paths from `video_queue` forced stream-reset loops and tuning the Unlimited bitrate curve (`16–80 Mbps`, `1.35×` peak), while keeping strict native 1:1 resolution and uncapped display refresh rate.**

#### 1. Direct/P2P Unlimited Quality Smoothness Fix (`quality_mode = 99`)
- **Exempt Direct/P2P mode 99 from transport reset loops (`openuu-core`).** In `video_queue.rs`, direct (`VideoPath::Direct`) connections running `quality_mode = 99` now bypass `RelayRate` / `DirectBacklog` forced stream resets and use a 2× frame queue headroom, eliminating the infinite "drop P-frame → reset stream → resend giant IDR" stutter loop over Iroh P2P Direct (Relay paths remain strictly rate-controlled).
- **Tuned Unlimited bitrate curve (`16–80 Mbps`, `1.35×` burst).** Replaced the overly aggressive `200 Mbps` (`400 Mbps` peak) ceiling with a balanced `pixels × 6.0` curve (`16–80 Mbps`) plus a bitrate-only congestion safety valve (never reducing native 1:1 resolution or display refresh rate) across macOS, Windows, and Linux.

#### 2. Includes All `v0.13.0-exp.4` Updates
- Opt-in **Unlimited Quality** toggle in Settings (all non-relay Direct/P2P links), synced Beta prerelease tag (`exp.5`), macOS `ProxyWindowResizePolicy` & Windows headless resize clamping, live link route in the Debug HUD, and Windows action button wrapping (#79).

### 简体中文

**修复直连 / P2P「无限制画质（`quality_mode = 99`）」下的卡顿问题：解除传输层直连强制掐流重发 IDR 的死循环，并将无限制码率曲线调优至 `16–80 Mbps`（峰值 `1.35×`），在保持 1:1 原生像素与满刷清晰度的同时大幅降低 Iroh QUIC 拥塞。**

#### 1. 直连 / P2P 无限制画质流畅度修复（`quality_mode = 99`）
- **解除传输层直连掐流死循环（`openuu-core`）。** 在 `video_queue.rs` 中，直连路径（`VideoPath::Direct`）在 `quality_mode = 99` 下跳过 `RelayRate` / `DirectBacklog` 强制重置流熔断并扩充 2 倍发送队列缓冲，消除 Iroh P2P 直连下「丢 P 帧 → 掐断流 → 重发巨型 IDR」反复卡顿（中继链路仍保持完整限流保护）。
- **码率曲线调优（`16–80 Mbps`，峰值 `1.35×`）。** 将原先过于激进的 `200 Mbps`（峰值 `400 Mbps`）调整为 `pixels × 6.0` 甜点区间（`16–80 Mbps`），并在出现短暂拥堵时仅温和让渡码率、绝不降 1:1 原生分辨率与刷新率（macOS / Windows / Linux 同步更新）。

#### 2. 包含 `v0.13.0-exp.4` 全部更新
- 设置页手动开启的直连/P2P「无限制」画质档位、Beta 版本号同步（`exp.5`）、macOS 代理窗口缩放防抖与 Windows 熄屏/无头宿主边界保护、视频调试浮窗实时链路展示，以及 Windows 按钮换行修复（#79）。

## [v0.13.0-exp.4] - 2026-12-21 (Beta Pre-release)

### English

**Expanded opt-in Unlimited Quality (`quality_mode = 99`) to all non-relay Direct/P2P connections (LAN, Iroh Direct, Tailscale Direct, WebRTC P2P), fixed Beta prerelease version reporting (`exp.4`), plus proxy window resize stability, Debug HUD link display, and Windows layout fixes.**

#### 1. Opt-in Direct/P2P Unlimited Quality Mode (`quality_mode = 99`, Desktop)
- **Manual opt-in in Settings (macOS, Windows, Linux).** Added a **Show Unlimited option in Quality menu (Direct/P2P only)** toggle (disabled by default) in Settings. When manually enabled, the **Unlimited** option appears in the proxy window quality menu for **all direct / non-relay links** (LAN, Iroh Direct, Tailscale Direct, WebRTC P2P). Relay links hide it and automatically fall back to Original (`1`).
- **Native 1:1 uncapped direct streaming.** When active on a direct/P2P link, the Host completely ignores dynamic resolution, `3200px`/`2560px` long-edge caps, transport budgets, and congestion downscaling: streams native 1:1 physical pixels (auto-switching to HEVC above `4096px`), uncapped display refresh rate (event-driven, up to `240 Hz`), and high bitrate (`24–200 Mbps`).

#### 2. Beta Version Tag Fix
- **Synced prerelease tag to `exp.4`.** Fixed in-app Beta version strings across macOS, Windows, Linux, Android, and iOS so the updater no longer reports an outdated `exp.2` version on launch.

#### 3. Proxy Window Resize Stability, Debug HUD Link Info & Windows Layout
- **Anti-oscillation resize policy (macOS) & headless Windows resize clamping.** Extracted `ProxyWindowResizePolicy` and hardened Windows `InputInjector.ResizeWindow` to prevent aspect-ratio bounce when resizing against Full Desktop or monitor-off/headless Windows hosts.
- **Live link route in Debug HUD (macOS & Windows) & Windows button wrapping (#79).** Added live connection route & RTT display (`Link: LAN / P2P / Relay`) inside the video debug HUD across all locales, and wrapped Windows action buttons to prevent clipping.

### 简体中文

**手动开启的「无限制画质（`quality_mode = 99`）」放宽至所有非中继直连/P2P 链路（局域网、Iroh 直连、Tailscale 直连、WebRTC P2P），修复 Beta 版本号显示为 `exp.2` 导致重复提示更新的问题，并包含缩放防抖、调试浮窗链路展示与 Windows 布局修复。**

#### 1. 直连 / P2P 无限制画质档位（`quality_mode = 99`，桌面端）
- **设置页手动开启门槛（macOS / Windows / Linux）。** 在设置页新增默认关闭的「在画质菜单中显示『无限制』档位（仅直连/P2P）」开关；开启后，只要当前为**非中继直连**（局域网 / Iroh 直连 / Tailscale 直连 / WebRTC P2P），代理窗口画质菜单即显示「无限制」选项；若走中继则隐藏并自动回退至「原画」。
- **1:1 原生满刷高强度直传。** 开启后被控端完全无视动态分辨率、`3200px`/`2560px` 长边限制、传输预算与拥塞降级：严格按原生物理像素 1:1 采集编码（长边 `> 4096px` 自动切 HEVC）、跟随显示器刷新率（事件驱动，最高 `240 Hz`）、码率放开至 `24–200 Mbps`。

#### 2. 修复 Beta 版本号与重复更新提醒
- **同步 `prereleaseTag` 为 `exp.4`。** 修复 macOS / Windows / Linux / Android / iOS 内置 Beta 版本号仍为 `exp.2` 导致每次打开都提示更新的问题。

#### 3. 代理窗口缩放防抖、调试浮窗链路展示与 Windows 界面修复
- **缩放防抖与 Windows 熄屏/无头宿主保护。** 抽离 `ProxyWindowResizePolicy` 并强化 Windows `InputInjector.ResizeWindow` 边界裁切，修复拖拽或双击缩放时来回抖动的问题。
- **视频调试浮窗新增实时连接链路 + Windows 按钮自动换行（#79）。** 全语种调试浮窗新增第 4 行实时链路与延迟展示，并修复窄窗下操作按钮裁切。

## [v0.13.0-exp.3] - 2026-12-21 (Beta Pre-release)

### English

**Opt-in LAN Unlimited Quality mode (`quality_mode = 99`), proxy window resize stability for headless/monitor-off Windows hosts, live connection path in the video debug HUD, and Windows UI button wrapping fixes.**

#### 1. Opt-in LAN Unlimited Quality Mode (`quality_mode = 99`, Desktop)
- **Manual opt-in in Settings (macOS, Windows, Linux).** Added a **Show LAN Unlimited option in Quality menu** toggle (disabled by default) in Settings. Only when manually enabled — and only on **LAN** connections — does the **Unlimited** option appear in the proxy window quality menu. Switching to WAN/Relay automatically falls back to Original (`1`).
- **Native 1:1 uncapped LAN streaming.** When active on LAN, the Host completely ignores dynamic resolution, `3200px`/`2560px` long-edge caps, and congestion downscaling: captures and encodes native 1:1 physical pixels (auto-switching to HEVC above `4096px`), uncapped display refresh rate (event-driven, up to `240 Hz`), and high bitrate (`24–200 Mbps`).

#### 2. Proxy Window Resize Stability & Headless Windows Host Fixes
- **Anti-oscillation resize policy (macOS).** Extracted `ProxyWindowResizePolicy` to prevent aspect-ratio bounce/oscillation when dragging or double-clicking proxy windows, especially against Full Desktop streams or headless/monitor-off Windows hosts.
- **Headless / monitor-off Windows resize clamping.** Hardened Windows `InputInjector.ResizeWindow` to clamp DWM shadow margins and keep resized windows inside the containing monitor work area so Windows/DWM no longer fights remote resize requests.

#### 3. Video Debug HUD Live Connection Path & Windows Layout Fixes
- **Live link route in Debug HUD (macOS & Windows).** Added a connection route & RTT line (`Link: LAN / P2P / Relay`) directly inside the proxy window video debug HUD across all supported locales.
- **Windows action button wrapping (#79).** Wrapped action buttons in Windows `MainWindow` to prevent button clipping across narrow and medium window widths.

### 简体中文

**桌面端手动开启的「局域网无限制画质（`quality_mode = 99`）」、Windows 熄屏/无头宿主窗口缩放防抖修复、视频调试浮窗实时链路显示，以及 Windows 窗口按钮换行修复。**

#### 1. 局域网无限制画质档位（`quality_mode = 99`，桌面端）
- **设置页手动开启门槛（macOS / Windows / Linux）。** 在设置页新增默认关闭的「在画质菜单中显示『局域网无限制』档位」开关；仅在手动开启且当前为**局域网**连接时，代理窗口画质菜单才会显示「无限制」选项，链路切到公网/中继时自动回退至「原画」。
- **1:1 原生满刷高强度直传。** 在局域网开启后，被控端完全无视动态分辨率、`3200px`/`2560px` 长边限制与拥塞降级：严格按原生物理像素 1:1 采集编码（长边 `> 4096px` 自动切 HEVC）、解除 60 帧上限跟随显示器刷新率（事件驱动，最高 `240 Hz`）、码率上限放开至 `24–200 Mbps`。

#### 2. 代理窗口缩放防抖与 Windows 熄屏/无头宿主适配
- **macOS 缩放防抖策略。** 抽离 `ProxyWindowResizePolicy`，修复拖拽或双击缩放代理窗口（尤其是连接整屏或 Windows 熄屏/无头宿主）时的宽高比来回抖动问题。
- **Windows 被控端缩放边界保护。** 强化 `InputInjector.ResizeWindow`，限制 DWM 阴影边距并将缩放目标收拢在当前显示器工作区内，避免无头/熄屏环境下系统强行裁切导致窗口来回弹跳。

#### 3. 视频调试浮窗链路展示与 Windows 界面修复
- **调试浮窗新增实时连接链路（macOS / Windows）。** 在代理窗口左下角视频调试浮窗中新增第 4 行实时连接路径与延迟展示（全语种适配）。
- **Windows 操作按钮自动换行（#79）。** 修复窄窗/中等窗口宽度下操作按钮被裁切的问题。

## [v0.13.0-exp.2] - 2026-12-21 (Beta Pre-release)

### English

**Major macOS UX overhaul for Remote Terminal (`SwiftTerm`) & File Manager (Finder-grade), default-enabled Files & Terminal, headless one-click entry points, and macOS WeChat 4.2 preview window close safety.**

#### 1. Remote Files & Remote Terminal Enabled by Default
- **Zero-friction default policy.** Both `allow_remote_files` and `allow_remote_terminal` now default to **enabled** on Hosts (with a one-time config migration for `v0.13.0-exp.1` profiles). Users can still disable either toggle anytime in **Security & Permissions**.

#### 2. Real Interactive macOS Terminal (`SwiftTerm`)
- **True VT100 / xterm-256color PTY rendering.** Replaced the basic text input box with `SwiftTerm` (`NSViewRepresentable`), feeding raw UTF-8/ANSI byte streams directly for full `vim`, `htop`, `tmux`, `less`, Tab completion, arrow-key history, `Ctrl+C`/`Ctrl+D`, and live debounced `TermResize` (`cols × rows`).
- **Status bar & drag-to-upload.** Added live link mode + RTT + terminal geometry status strip (`● P2P / 局域网 / 中继 · cols×rows · UTF-8`), `⌘+`/`⌘-` font zoom, `⌘K` clear, drag-local-files-to-upload into current `cwd`, and one-click jump to File Manager.

#### 3. Finder-Grade macOS File Manager & One-Click Headless Entry Points
- **Finder-style layout.** Rebuilt with `NavigationSplitView` + sortable multi-select `Table`, interactive clickable breadcrumb path bar (`⌘L` to edit/paste path), full right-click context menu (open, Quick Look preview, download to… / Downloads, batch download, rename, copy path, open terminal here, permanent delete), Safari-style toolbar transfer popover, and drag-and-drop upload onto any folder row.
- **Entry points everywhere + headless direct connect.** Added **Files** (`📁`) and **Terminal** (`>_`) buttons directly on **Device List cards** (both connected and disconnected — clicking on a disconnected device automatically establishes a headless control-only session without video streaming!) and on the **bottom connected-apps drawer**.

#### 4. macOS WeChat 4.2 Preview Window Close Safety
- **Safe close policy for WeChat preview/floating windows.** Any non-main WeChat window now tries `Esc` first regardless of localized title, and preview / frameless / floating windows (`图片和视频`) strictly forbid falling through to `AXCloseButton` or `⌘W`, preventing accidental closure of the main WeChat window; rejected hidden/zero-size AppKit stub close buttons in `AXWindowLookup`.

### 简体中文

**macOS 远程终端（`SwiftTerm` 真终端）与文件管理（Finder 级体验）交互重构、文件与终端默认开启、设备列表/抽屉一键无头直连入口，以及 macOS 微信 4.2 图片视频预览窗关窗安全修复。**

#### 1. 默认开启远程文件管理与远程终端
- **开箱即用。** 被控端 `允许远程文件管理` 与 `允许远程终端` 均改为**默认开启**（含对 `v0.13.0-exp.1` 老配置的一次性自动迁移），如需关闭仍可在「安全与权限」中随时取消勾选。

#### 2. macOS 远程终端升级为 `SwiftTerm` 真 PTY 终端
- **完整 ANSI/VT100 原生交互。** 移除旧版底部文本输入框，正式接入 `SwiftTerm`，原始字节流直通渲染，完整支持 256 色、`vim`、`htop`、`tmux`、Tab 补全、方向键翻历史、`Ctrl+C`/`Ctrl+D`，并自动 50ms 防抖同步窗口 `TermResize`。
- **状态栏与联动。** 底部常驻链路状态 + 延迟 + 实时行列尺寸（`● 局域网/P2P/中继 · cols×rows · UTF-8`），支持 `⌘+`/`⌘-` 字号缩放、`⌘K` 清屏、拖拽本地文件直接上传到当前终端目录，以及一键切到文件管理。

#### 3. Finder 级 macOS 文件管理 + 全场景一键无头直连入口
- **Finder 风格重构。** 改为 `NavigationSplitView` + 可排序多选 `Table`、可点击面包屑路径栏（双击或 `⌘L` 编辑路径）、完整右键菜单（打开、快速预览、下载到…/下载文件夹、多选批量下载、重命名、复制路径、在此开终端、永久删除）、Safari 风格顶部传输进度 Popover、支持拖入指定文件夹上传。
- **入口随手可得 + 无头直连。** 在**「设备列表」卡片**（无论是否已连接，均可直接点 `📁` / `>_` 按钮无头直连，不拉视频流、立刻弹出窗口显示连接进度）以及**底部已连接应用抽屉**顶栏同步加入「文件」与「终端」入口。

#### 4. macOS 微信 4.2「图片和视频」预览窗关窗防误关修复
- **独立关窗安全策略。** 非主窗口的微信子窗统一优先发送 `Esc` 关闭；针对「图片和视频」等预览/无边框/悬浮窗严格禁止回退触发 `AXCloseButton` 或 `⌘W`，避免误关微信主窗口，同时在 `AXWindowLookup` 中过滤隐藏/零尺寸的 AppKit 占位关闭按钮。

## [v0.13.0-exp.1] - 2026-12-21 (Beta Pre-release)

### English

**Beta preview of Remote File Manager & Remote Terminal** — fully compatible with LAN direct, IPv6, Tailscale (`tsnet`), `iroh` P2P, `iroh` Relay, Cloudflare Edge Relay, and WebRTC P2P sessions.

#### 1. Remote File Manager & Bidirectional Resumable File Transfer
- **Unified Host-side File Service (`openuu-core`).** Added `FsRequest` / `FsResponse` RPCs (`get_roots`, `list_dir`, `stat`, `mkdir`, `rename`, `delete`, `preview`, `download`, `cancel_transfer`) with path canonicalization, root-delete protection, and optional restricted-root sandboxing.
- **Bidirectional Resumable Streaming (`StreamType::FileTransfer`).** Added dedicated low-priority (`-1`) QUIC streaming with byte-offset resume (`offset`), atomic `.openuu.part` commits, cancellation, and **relay-aware pacing** (~384 KiB/s when sharing an `iroh-relay` with active desktop video, full speed on LAN/P2P or headless relay).
- **macOS & Web UI.** Standalone native SwiftUI File Manager window on macOS and interactive File Manager overlay in OpenUU Web with drag-and-drop upload, download, Quick Look inline preview (text/code/images), transfer queue with P2P/Relay link badge, and one-click **"Open Terminal Here"**.

#### 2. Remote Terminal (PTY / ConPTY) with Credit-Based Flow Control
- **Cross-Platform Host PTY (`openuu-core`).** Zero-external-dependency native POSIX PTY on macOS & Linux (`posix_openpt` / `TIOCSWINSZ`) and native ConPTY on Windows (`CreatePseudoConsole`), automatically terminating child shells on session disconnect.
- **Credit-Based Backpressure.** Each terminal session uses a 256 KiB credit window (`TermFlowCredit`) so heavy stdout (`find /`, `yes`) never head-of-line blocks mouse, keyboard, or control frames on QUIC or WebRTC DataChannels.
- **macOS & Web UI.** Multi-tab Remote Terminal with font zoom, drag-file-to-upload into current `cwd`, **"Open in File Manager"** synergy, and a mobile Snug terminal accessory key bar (`ESC`, `TAB`, sticky `CTRL`/`ALT`, `Ctrl+C`, arrows, symbols, quick commands) on OpenUU Web.

#### 3. Host Security & Permissions
- **Independent Host Policy Toggles.** Added persisted `allow_remote_files` (default on) and `allow_remote_terminal` (**default off**, explicit opt-in) settings in `identity.json` and macOS **Security & Permissions**, advertised in `HelloAck` and applied live without restarting the host.

### 简体中文

**「远程文件管理」与「远程终端」Beta 预览版** —— 全链路原生兼容局域网直连、IPv6、Tailscale (`tsnet`)、iroh P2P、自建/Cloudflare 中继与 WebRTC P2P，且支持无画面直连（无需录屏权限即可单独浏览文件或操作终端）。

#### 1. 远程文件管理与双向断点续传
- **核心统一文件服务（`openuu-core`）。** 新增 `FsRequest` / `FsResponse` 控制协议（根目录/盘符、目录浏览、创建目录、重命名、删除、轻量预览、下载与取消），内置路径规范化、根目录删除保护与可选目录沙盒限制。
- **双向流式文件传输（`StreamType::FileTransfer`）。** 支持任意大小文件双向传输、基于 `offset` 的断点续传、`.openuu.part` 原子落盘与取消；使用最低 QUIC 优先级（`-1`），并在**中继模式且同时传输视频画面时自动温和限速**，避免抢占远控画质，局域网与 P2P 全速跑满。
- **macOS 原生窗口 & 网页版界面。** macOS 会话栏一键打开独立「文件管理」窗口，网页版顶栏与空画布页同步提供入口；支持拖拽上传、下载、文本/代码/图片免下载 Quick Look 预览、底部传输队列（含 P2P/中继徽标）及**「在此打开终端」**联动。

#### 2. 远程终端（PTY / ConPTY）与信用窗口流控
- **跨平台原生 PTY 后端（`openuu-core`）。** macOS / Linux 采用原生 POSIX PTY，Windows 采用原生 ConPTY，零新增外部依赖；断开连接自动清理全部子 Shell 进程。
- **Credit-based 窗口流控。** 每个终端独立维护 256 KiB 信用窗口（`TermFlowCredit`），即使远端刷屏输出也不会阻塞鼠标、键盘和控制心跳，兼容所有 QUIC / 中继 / WebRTC 通道。
- **macOS 原生窗口 & 网页版界面。** 支持多标签页、字号缩放、清屏、拖文件进终端上传至当前目录、**「在文件管理中打开」**联动；网页版移动端内置 Snug 扩展按键条（`ESC / TAB / CTRL 锁定 / ALT / Ctrl+C / 方向键 / 常用符号 / 快捷命令`）。

#### 3. 被控端安全与权限开关
- **独立安全开关。** 新增 `允许远程文件管理`（默认开启）与 `允许远程终端`（**默认关闭，需显式开启**）持久化策略，在 macOS「安全与权限」页支持热切换立即生效。

## [v0.12.5] - 2026-12-21

### English

**Upgrading from v0.12.3?** Update **both ends** for full LAN-only / intranet mode ([#60](https://github.com/onekb/OpenUU/issues/60)), opt-in passwordless trust & always-require-PIN security policy ([#76](https://github.com/onekb/OpenUU/issues/76), [#85](https://github.com/onekb/OpenUU/issues/85)), and QUIC Cubic congestion control restoring low LAN latency ([#92](https://github.com/onekb/OpenUU/issues/92)). Update **macOS** for organization Developer ID signing, one-click TCC permission re-authorization, the `d`/`e`/`f` Chrome/Electron input fix ([#67](https://github.com/onekb/OpenUU/issues/67)), and proportional window scaling ([#58](https://github.com/onekb/OpenUU/issues/58), [#50](https://github.com/onekb/OpenUU/issues/50)). Update **Windows** for 1:1 physical-pixel text clarity ([#95](https://github.com/onekb/OpenUU/issues/95)), HDR/WCG display capture fixes ([#69](https://github.com/onekb/OpenUU/issues/69), [#78](https://github.com/onekb/OpenUU/issues/78)), tray & Snug window fixes ([#71](https://github.com/onekb/OpenUU/issues/71), [#63](https://github.com/onekb/OpenUU/issues/63), [#80](https://github.com/onekb/OpenUU/issues/80)), and Rainmeter/widget single-window isolation ([#86](https://github.com/onekb/OpenUU/issues/86), [#87](https://github.com/onekb/OpenUU/issues/87)). Update **Android** for enhanced-mode audio forwarding & privileged text input ([#82](https://github.com/onekb/OpenUU/issues/82), [#89](https://github.com/onekb/OpenUU/issues/89)), and **Linux** for Intel/NVENC hardware encoder fixes ([#83](https://github.com/onekb/OpenUU/issues/83), [#84](https://github.com/onekb/OpenUU/issues/84)), smooth wheel scroll ([#70](https://github.com/onekb/OpenUU/issues/70)), and GTK4 ticket layout fixes ([#81](https://github.com/onekb/OpenUU/issues/81)).

#### 1. LAN-Only / Intranet Mode & Low-Latency QUIC Cubic Transport ([#60](https://github.com/onekb/OpenUU/issues/60), [#92](https://github.com/onekb/OpenUU/issues/92))

- **Full LAN-only / intranet mode across all platforms ([#60](https://github.com/onekb/OpenUU/issues/60)).** Added a **LAN-only mode** option under **Network & Logs / WAN Settings** across `openuu-core`, macOS, Windows, Linux, iOS, Android, and HarmonyOS NEXT. When enabled, OpenUU skips public WAN signaling/relay registration and online update checks, and restricts connections strictly to LAN, loopback, link-local, IPv6 ULA, and mesh-VPN (Tailscale `100.64.0.0/10`) addresses.
- **QUIC congestion control reverted from experimental BBR to Cubic ([#92](https://github.com/onekb/OpenUU/issues/92)).** Reverted `openuu-core` QUIC transport congestion control from experimental BBR back to Cubic, resolving the LAN direct-connection latency regression (from 4–7 ms spiking to 20–50 ms) and throughput instability reported on some networks in `v0.12.3`.

#### 2. Access Security: Opt-In Passwordless Trust, Always-Require-PIN & One-Time Password Prompt ([#76](https://github.com/onekb/OpenUU/issues/76), [#85](https://github.com/onekb/OpenUU/issues/85))

- **Opt-in passwordless trust & host-enforced PIN policy ([#76](https://github.com/onekb/OpenUU/issues/76)).** Stopped automatically granting permanent passwordless re-entry after a single connection; passwordless device trust is now explicitly opt-in. Added an **Always require access password (PIN)** host security policy across `openuu-core`, macOS, Windows, and Linux so hosts can enforce PIN verification on every incoming session even if a client was previously paired.
- **One-time password prompt for unsaved-password devices ([#85](https://github.com/onekb/OpenUU/issues/85)).** Connecting to a saved device that does not store a password locally now prompts for a one-time access password instead of requiring credentials to be saved on disk.

#### 3. Client Window Ergonomics: Proportional Scaling, Titlebar Double-Click & Invert Scroll ([#50](https://github.com/onekb/OpenUU/issues/50), [#58](https://github.com/onekb/OpenUU/issues/58), [#72](https://github.com/onekb/OpenUU/issues/72), [#88](https://github.com/onekb/OpenUU/issues/88))

- **Proportional client window scaling without resizing remote ([#50](https://github.com/onekb/OpenUU/issues/50), [#58](https://github.com/onekb/OpenUU/issues/58)).** Hold `Cmd` (macOS) or `Ctrl` (Windows) while dragging any proxy window border to proportionally zoom/scale the local display size without modifying the remote application's logical window dimensions or triggering remote layout reflow.
- **Titlebar capsule double-click to maximize/restore ([#72](https://github.com/onekb/OpenUU/issues/72)).** Double-clicking the proxy window titlebar capsule on macOS and Windows now toggles maximize/restore cleanly.
- **Invert remote scroll direction preference ([#88](https://github.com/onekb/OpenUU/issues/88)).** Added an **Invert remote scroll direction** toggle in macOS and Windows controller preferences, fixing inverted wheel behavior when Windows natural/reverse scrolling is enabled.

#### 4. macOS Organization Developer ID Signing, Permission Re-Authorization & Input Fix ([#67](https://github.com/onekb/OpenUU/issues/67))

- **Organization `Developer ID Application` signing for Apple Silicon & Intel.** Upgraded both `arm64` and `x86_64` macOS release DMGs to organization `Developer ID Application` signing with Hardened Runtime enabled, replacing personal development signatures.
- **One-click TCC permission reset & re-authorization.** Added a **Re-authorize** action inside the macOS permission guide sheet that resets stale `ScreenCapture` and `Accessibility` TCC entries via `tccutil` and re-prompts System Settings, making upgrades across signing identities seamless.
- **Fixed missing `d`/`e`/`f` input in Chrome & Electron apps ([#67](https://github.com/onekb/OpenUU/issues/67)).** Stripped inherited `.maskSecondaryFn` (`Fn` / 🌐), `.maskNumericPad`, and `.maskHelp` flags from the shared private `CGEventSource` on injected macOS key/text events (restoring intrinsic flags only for real arrow/navigation/numpad/F-keys), fixing `d`/`e`/`f` triggering `🌐D`/`🌐E`/`🌐F` shortcuts in Chromium and Electron inputs.

#### 5. Windows 1:1 Physical-Pixel Clarity, HDR/WCG Capture, Tray & Single-Window Hardening ([#63](https://github.com/onekb/OpenUU/issues/63), [#69](https://github.com/onekb/OpenUU/issues/69), [#71](https://github.com/onekb/OpenUU/issues/71), [#78](https://github.com/onekb/OpenUU/issues/78), [#80](https://github.com/onekb/OpenUU/issues/80), [#86](https://github.com/onekb/OpenUU/issues/86), [#87](https://github.com/onekb/OpenUU/issues/87), [#95](https://github.com/onekb/OpenUU/issues/95))

- **1:1 physical-pixel rendering for crisp Windows → macOS text ([#95](https://github.com/onekb/OpenUU/issues/95)).** Capped negotiated stream resolution (`Original`, `Locked`, and adaptive modes) to the proxy window's exact physical pixel long edge and automatically switched WPF `BitmapScalingMode` to `NearestNeighbor` whenever decoded frames match the window's physical pixels 1:1, eliminating double-downscaling blur when viewing macOS Retina hosts on 1080p/1× Windows displays.
- **HDR/WCG display capture fix ([#69](https://github.com/onekb/OpenUU/issues/69), [#78](https://github.com/onekb/OpenUU/issues/78)).** Detected HDR/WCG displays via `IDXGIOutput6` in `openuu_win_media.dll` and stopped falling back to cursor-only GDI capture, fixing dim/black full-desktop streams with intermittent normal-brightness flashes on HDR monitors.
- **Tray restore crash fix & tray behavior settings ([#80](https://github.com/onekb/OpenUU/issues/80)).** Fixed a crash when restoring the Windows main window from the system tray after closing it while idle, and added configurable tray close/minimize settings.
- **Snug window restoration & custom-chrome frame refresh ([#63](https://github.com/onekb/OpenUU/issues/63), [#71](https://github.com/onekb/OpenUU/issues/71)).** Reliably restored Snug-fitted Windows host windows to their original geometry and forced custom-chrome non-client frame refreshes on exit/layout switch.
- **Single-window Rainmeter/widget isolation & scroll cursor stability ([#86](https://github.com/onekb/OpenUU/issues/86), [#87](https://github.com/onekb/OpenUU/issues/87)).** Prevented transient `PrintWindow` busy spikes from falling back to screen-space `BitBlt` and leaking overlapping desktop widgets (such as Rainmeter skins) into single-window capture; stabilized Windows Host cursor restoration during continuous single-finger scroll from Android controllers so the cursor no longer jumps back and forth.

#### 6. Android Enhanced-Mode Audio, Privileged Text Input & Mobile Keyboard Fixes ([#82](https://github.com/onekb/OpenUU/issues/82), [#89](https://github.com/onekb/OpenUU/issues/89))

- **Android enhanced-mode audio forwarding & AAC quality ([#82](https://github.com/onekb/OpenUU/issues/82)).** Added audio forwarding in Android Multi-window Enhanced Mode and improved AAC audio capture quality to eliminate high-frequency noise in full-screen mode.
- **Privileged text injection & soft-keyboard suppression ([#89](https://github.com/onekb/OpenUU/issues/89)).** Added privileged `OpenUUPrivServer` text injection on Android Host (with automatic accessibility fallback) so macOS/desktop controllers can reliably type text into Android apps, suppressed the remote soft keyboard during active sessions, and fixed hardware keyboard Spacebar input on iOS and Android controllers.

#### 7. Linux Hardware Encoder Matching, Smooth Wheel Scroll, Rolling Logs & GTK4 Fixes ([#70](https://github.com/onekb/OpenUU/issues/70), [#81](https://github.com/onekb/OpenUU/issues/81), [#83](https://github.com/onekb/OpenUU/issues/83), [#84](https://github.com/onekb/OpenUU/issues/84))

- **VA-API / NVENC pixel format matching & encoder stability ([#83](https://github.com/onekb/OpenUU/issues/83), [#84](https://github.com/onekb/OpenUU/issues/84)).** Matched Intel VA-API (`vah264lpenc` / `vah264enc`) and NVIDIA NVENC pixel formats (`NV12` vs `I420`), added automatic fallback to `x264enc` (prioritized ahead of `openh264enc`) with teardown backoff to prevent per-frame pipeline rebuilds and fd exhaustion, plus initial/keyframe warmup bursts and periodic low-bitrate P-skip keepalives so static screens never stall decoders.
- **Smooth continuous wheel scroll ([#70](https://github.com/onekb/OpenUU/issues/70)).** Sent Linux proxy window wheel scroll events as continuous pixel deltas instead of oversized discrete steps (~36× jump on Windows hosts).
- **Rolling host log file & GTK4 layout fix ([#81](https://github.com/onekb/OpenUU/issues/81), [#84](https://github.com/onekb/OpenUU/issues/84)).** Added a rolling Linux host log file under the config directory for easier diagnostics; constrained long `openuu://` connection tickets so they no longer stretch GTK4 main and remote-app windows beyond the screen edge.
- **HarmonyOS native/UI upgrades, iOS compliance & OpenUU Nano merged to `main`.** Synced HarmonyOS NEXT NAPI/session improvements, added `ITSAppUsesNonExemptEncryption = false` to iOS `Info.plist`, and merged `experiments/openuu-nano` into `main`.

**Installation.** End active sessions before updating. macOS DMGs are signed with our organization `Developer ID Application` certificate and Hardened Runtime. Windows packages and plugins are unsigned. Android uses build `1205`. iOS and HarmonyOS packages require signing. Verify downloads with [SHA256SUMS.txt](https://github.com/onekb/OpenUU/releases/download/v0.12.5/SHA256SUMS.txt).

### 简体中文

**从 v0.12.3 升级？** 建议**两端同步更新**以获得完整「仅局域网 / 纯内网模式」（[#60](https://github.com/onekb/OpenUU/issues/60)）、免密信任改为显式开启与强制验证 PIN 安全策略（[#76](https://github.com/onekb/OpenUU/issues/76)、[#85](https://github.com/onekb/OpenUU/issues/85)），以及恢复局域网低延迟的 QUIC Cubic 拥塞控制（[#92](https://github.com/onekb/OpenUU/issues/92)）。**macOS** 升级为组织 Developer ID 签名分发包，新增一键重置权限重新授权、修复 Chrome/Electron 无法输入 `d`/`e`/`f`（[#67](https://github.com/onekb/OpenUU/issues/67)）并支持等比缩放代理窗口（[#50](https://github.com/onekb/OpenUU/issues/50)、[#58](https://github.com/onekb/OpenUU/issues/58)）。**Windows** 新增 1:1 物理像素点对点清晰渲染（[#95](https://github.com/onekb/OpenUU/issues/95)）、修复 HDR/WCG 采集偏暗闪屏（[#69](https://github.com/onekb/OpenUU/issues/69)、[#78](https://github.com/onekb/OpenUU/issues/78)）、托盘恢复崩溃与 Snug 窗口还原异常（[#63](https://github.com/onekb/OpenUU/issues/63)、[#71](https://github.com/onekb/OpenUU/issues/71)、[#80](https://github.com/onekb/OpenUU/issues/80)），并解决 Rainmeter 悬浮小组件穿帮与滚动光标跳动（[#86](https://github.com/onekb/OpenUU/issues/86)、[#87](https://github.com/onekb/OpenUU/issues/87)）。**Android** 增强模式新增音频转发与特权文本注入（[#82](https://github.com/onekb/OpenUU/issues/82)、[#89](https://github.com/onekb/OpenUU/issues/89)）；**Linux** 修复 Intel/NVENC 硬编无画面（[#83](https://github.com/onekb/OpenUU/issues/83)、[#84](https://github.com/onekb/OpenUU/issues/84)）、滚轮过快（[#70](https://github.com/onekb/OpenUU/issues/70)）与 GTK4 窗口被长票据撑宽问题（[#81](https://github.com/onekb/OpenUU/issues/81)）。

#### 1. 全平台纯内网 / 仅局域网模式与 QUIC Cubic 低延迟传输（[#60](https://github.com/onekb/OpenUU/issues/60)、[#92](https://github.com/onekb/OpenUU/issues/92)）

- **全平台新增「仅局域网 / 纯内网模式」（[#60](https://github.com/onekb/OpenUU/issues/60)）。** 在 `openuu-core` 及 macOS、Windows、Linux、iOS、Android、HarmonyOS NEXT 的**网络与日志 / 公网设置**中新增「仅局域网模式」。开启后自动跳过公网信令/中继注册与在线更新检查，并将连接严格限制在局域网、本机回环、链路本地、IPv6 ULA 与 Tailscale (`100.64.0.0/10`) 等内网地址范围内。
- **QUIC 拥塞控制由实验性 BBR 回退至 Cubic（[#92](https://github.com/onekb/OpenUU/issues/92)）。** 将 `openuu-core` QUIC 传输拥塞控制回退至 Cubic，解决 `v0.12.3` 中部分局域网直连延迟从 4–7 ms 飙升至 20–50 ms 及部分网络吞吐抖动的问题。

#### 2. 访问安全升级：免密信任显式开启、强制 PIN 策略与一次性密码弹窗（[#76](https://github.com/onekb/OpenUU/issues/76)、[#85](https://github.com/onekb/OpenUU/issues/85)）

- **免密信任改为显式勾选，被控端新增强制验证 PIN 策略（[#76](https://github.com/onekb/OpenUU/issues/76)）。** 不再在首次连接后默认授予永久免密重连权限，免密信任现需主动开启；并在 `openuu-core` 及 macOS、Windows、Linux 被控端新增「始终要求输入访问密码」安全策略，即使已配对设备每次连接也必须校验访问密码。
- **未保存密码的设备支持一次性密码输入弹窗（[#85](https://github.com/onekb/OpenUU/issues/85)）。** 连接本地未保存密码的常用设备时自动弹出一次性密码输入框，满足不落盘保存密码、每次手动输入密码的安全需求。

#### 3. 代理窗口交互增强：等比缩放、双击标题栏最大化与反转滚轮（[#50](https://github.com/onekb/OpenUU/issues/50)、[#58](https://github.com/onekb/OpenUU/issues/58)、[#72](https://github.com/onekb/OpenUU/issues/72)、[#88](https://github.com/onekb/OpenUU/issues/88)）

- **按住 `Cmd` / `Ctrl` 拖拽等比缩放本地代理窗口（[#50](https://github.com/onekb/OpenUU/issues/50)、[#58](https://github.com/onekb/OpenUU/issues/58)）。** 在 macOS 与 Windows 客户端中按住 `Cmd`（macOS）或 `Ctrl`（Windows）拖拽代理窗口边缘，可仅按比例缩放本地画面显示大小，不修改远端应用的逻辑窗口尺寸，避免触发远端界面重排。
- **双击标题栏胶囊切换最大化 / 还原（[#72](https://github.com/onekb/OpenUU/issues/72)）。** 支持在 macOS 与 Windows 代理窗口中双击标题栏胶囊快速切换最大化与还原状态。
- **新增「反转远控滚轮方向」设置（[#88](https://github.com/onekb/OpenUU/issues/88)）。** 在 macOS 与 Windows 控制端新增滚轮方向反转开关，解决 Windows 系统开启自然/反转滚轮时远控滚动方向相反的问题。

#### 4. macOS 组织 Developer ID 签名、一键重新授权与输入修复（[#67](https://github.com/onekb/OpenUU/issues/67)）

- **Apple Silicon 与 Intel 双架构升级为组织 `Developer ID Application` 签名。** macOS `arm64` 与 `x86_64` 发布包现均使用组织 `Developer ID Application` 证书并启用 Hardened Runtime 签名。
- **权限引导弹窗新增一键「重新授权」按钮。** 点击后自动通过 `tccutil` 清理旧签名残留的屏幕录制（`ScreenCapture`）与辅助功能（`Accessibility`）TCC 权限记录并引导前往系统设置重新勾选，避免跨签名升级后权限假失效。
- **修复 Chrome / Electron 网页输入框无法输入 `d`、`e`、`f` 的问题（[#67](https://github.com/onekb/OpenUU/issues/67)）。** 清除共享私有 `CGEventSource` 上残留的 `.maskSecondaryFn`（`Fn` / 🌐）、`.maskNumericPad` 与 `.maskHelp` 修饰位（仅对方向键、导航键、小键盘、功能键保留固有标志位），避免输入 `d`/`e`/`f` 被误识别为 `🌐D`/`🌐E`/`🌐F` 快捷键。

#### 5. Windows 1:1 物理像素点对点清晰度、HDR 采集、托盘与单窗防穿帮（[#63](https://github.com/onekb/OpenUU/issues/63)、[#69](https://github.com/onekb/OpenUU/issues/69)、[#71](https://github.com/onekb/OpenUU/issues/71)、[#78](https://github.com/onekb/OpenUU/issues/78)、[#80](https://github.com/onekb/OpenUU/issues/80)、[#86](https://github.com/onekb/OpenUU/issues/86)、[#87](https://github.com/onekb/OpenUU/issues/87)、[#95](https://github.com/onekb/OpenUU/issues/95)）

- **1:1 物理像素点对点渲染，解决 Win 连 Mac 画面发虚（[#95](https://github.com/onekb/OpenUU/issues/95)）。** 将原画（`Original`）、锁定原画及自适应模式下的协商长边精确对齐到代理窗口的物理像素尺寸，并在解码帧与窗口物理像素 1:1 匹配时自动切换 WPF `NearestNeighbor` 采样，消除 1080p/1× Windows 显示器观看 macOS Retina 画面时的二次缩放模糊。
- **修复 Windows HDR / WCG 显示器采集偏黑、偏暗与间歇闪屏（[#69](https://github.com/onekb/OpenUU/issues/69)、[#78](https://github.com/onekb/OpenUU/issues/78)）。** 在 `openuu_win_media.dll` 中通过 `IDXGIOutput6` 正确识别 HDR / 广色域显示器，不再错误回退到仅含鼠标指针的 GDI 采集。
- **修复托盘唤出崩溃并新增托盘关闭行为设置（[#80](https://github.com/onekb/OpenUU/issues/80)）。** 修复未连接任何远程设备时关闭主窗口再点击托盘图标唤出报错崩溃的问题，并补充托盘最小化/关闭偏好设置。
- **修复 Snug 贴合窗口还原异常与自绘边框刷新（[#63](https://github.com/onekb/OpenUU/issues/63)、[#71](https://github.com/onekb/OpenUU/issues/71)）。** 可靠还原被控端 Snug 贴合窗口的原始几何尺寸，并在退出或切换布局时刷新自绘边框（custom-chrome）窗口画面。
- **单窗采集隔离 Rainmeter 等桌面小组件与滚轮光标稳定（[#86](https://github.com/onekb/OpenUU/issues/86)、[#87](https://github.com/onekb/OpenUU/issues/87)）。** 避免 `PrintWindow` 短暂繁忙时误回退到桌面空间 `BitBlt` 导致 Rainmeter 皮肤等悬浮小组件穿帮进入单窗画面；优化 Android 主控单指滚动 Windows 被控端时的光标位置恢复，解决指针反复跳动问题。

#### 6. Android 增强模式音频转发、特权文本注入与移动端键盘修复（[#82](https://github.com/onekb/OpenUU/issues/82)、[#89](https://github.com/onekb/OpenUU/issues/89)）

- **Android 多窗增强模式音频转发与 AAC 音质优化（[#82](https://github.com/onekb/OpenUU/issues/82)）。** 在 Android 增强模式中新增音频转发支持，并优化基础全屏模式下的 AAC 音频采集音质、消除高频底噪。
- **特权文本注入与远控期间自动隐藏软键盘（[#89](https://github.com/onekb/OpenUU/issues/89)）。** 在 Android 被控端 `OpenUUPrivServer` 中新增特权文本注入（失败自动回退无障碍输入），解决 macOS/桌面端控制安卓时无法输入文字的问题；远控连接期间自动隐藏被控端软键盘，并修复 iOS 与 Android 外接硬件键盘空格键输入问题。

#### 7. Linux 硬件编码像素格式匹配、平滑滚轮、滚动日志与 GTK4 布局修复（[#70](https://github.com/onekb/OpenUU/issues/70)、[#81](https://github.com/onekb/OpenUU/issues/81)、[#83](https://github.com/onekb/OpenUU/issues/83)、[#84](https://github.com/onekb/OpenUU/issues/84)）

- **VA-API / NVENC 像素格式匹配与编码器稳定性（[#83](https://github.com/onekb/OpenUU/issues/83)、[#84](https://github.com/onekb/OpenUU/issues/84)）。** 修复 Intel 核显 VA-API（`vah264lpenc` / `vah264enc`）与 NVIDIA NVENC 的 `NV12`/`I420` 像素格式匹配，避免逐帧重建编码管线导致无画面与文件描述符耗尽；回退链优先使用 `x264enc`（高于 `openh264enc`）并加入销毁退避、首帧/关键帧预热与静止画面低码率 P-skip 保活。
- **修复 Linux 控制端滚轮过快（[#70](https://github.com/onekb/OpenUU/issues/70)）。** Linux 代理窗口改用连续像素增量发送滚轮事件，解决一格滚轮在 Windows 被控端跳动约 36 格的问题。
- **滚动日志文件与 GTK4 长票据窗口拉伸修复（[#81](https://github.com/onekb/OpenUU/issues/81)、[#84](https://github.com/onekb/OpenUU/issues/84)）。** 在 Linux 配置目录下新增被控端滚动日志文件便于排障；限制过长 `openuu://` 连接票据的控件宽度，避免主窗口与远程应用列表超出屏幕无法缩小。
- **鸿蒙端升级、iOS 合规标记与 OpenUU Nano 合入 `main`。** 同步 HarmonyOS NEXT 原生 NAPI 与会话层改进，为 iOS `Info.plist` 补充 `ITSAppUsesNonExemptEncryption = false`，并将实验性单窗推流工具 `experiments/openuu-nano` 合入主分支。

**安装说明。** 升级前请先断开当前远控会话。macOS 双架构 DMG 已使用组织 `Developer ID Application` 证书并启用 Hardened Runtime 签名。Windows 安装包与插件未签名。Android 版本号为 build `1205`。iOS 与 HarmonyOS 包需自行签名安装。可使用 [SHA256SUMS.txt](https://github.com/onekb/OpenUU/releases/download/v0.12.5/SHA256SUMS.txt) 校验文件完整性。

## [v0.12.3] - 2026-12-16

### English

**Upgrading from v0.12.1?** Update the **host** for multi-pass post-motion text refinement, ultra-long GOP (no periodic keyframe pulses), deterministic clipboard paste barriers, and Linux KDE Wayland startup fixes. Update the **controller** for Windows D3D11VA hardware decode, pre-connection clipboard catch-up on Paste, mobile pinch-zoom cursor alignment, and HarmonyOS NEXT system Tailscale. Update **both ends** for QUIC BBR congestion control and cross-subnet private IP direct probing. WebGL2 upscaling and sharpening are live [online](https://openuu.1kb.ren/web/) and in `OpenUU-v0.12.3-Web-Client.zip`.

#### 1. Multi-pass post-motion text refinement, ultra-long GOP & QUIC BBR

- **6-pass post-motion residual text refinement (macOS, Windows, and Linux Hosts).** After fast scrolling, window dragging, or app switching stops (`160–250 ms`), Hosts re-encode the final static frame across up to **6 progressive P-frame residual passes** at the active frame cadence. Refinement terminates early as soon as an encoded pass drops below `512 B` and then drops to **`0 fps` complete silence** (also removing the Windows Host's previous unconditional `250 ms` idle re-encode loop on static desktops), restoring crisp UI text after motion without wasting idle bandwidth or CPU.
- **Ultra-long GOP without periodic IDR pulses.** Replaced periodic forced keyframe timers (`60 s` on macOS VideoToolbox and Windows Media Foundation; `2 s` on Linux GStreamer `x264enc` / `vah264enc` / `nvh264enc`) with ultra-long GOP intervals (`86,400 s` / `2,147,483,647` frames) and `AllowFrameReordering = false` low-latency P-frames. Full IDR keyframes are now emitted strictly on stream start, resolution/codec changes, or explicit `request_keyframe` decoder recovery—eliminating periodic bitrate spikes and text sharpness pulsing.
- **QUIC BBR congestion control.** Switched `openuu-core` LAN, Tailscale, and direct WAN QUIC transport profiles from Cubic to **BBR**, preventing sporadic Wi-Fi channel-scan jitter or cross-ISP packet loss from multiplicatively halving the congestion window during high-resolution streaming.

#### 2. Web Client WebGL2 anti-ringing upscaling & luma-only CAS sharpening

- **Zero-bandwidth GPU post-processing (`enhance.js`).** Added a client-side WebGL2 rendering pipeline across the main workbench, Document Picture-in-Picture (PiP), and pop-out OS windows combining **`4×4` Catmull-Rom bicubic upscaling** (clamped strictly to the local `2×2` texel min/max neighborhood to eliminate text halo/ringing) with **`BT.709` luma-only Contrast-Adaptive Sharpening (CAS)** so `YUV 4:2:0` chroma subsampling edges do not color-fringe.
- **Live Sharpen controls & logical stage sizing.** Added a **Sharpen (`Off` / `Standard` / `Strong`)** selector in the workbench toolbar and pop-out window header (`Standard` enabled by default whenever display pixels exceed stream pixels or `devicePixelRatio > 1`, with automatic zero-overhead 2D canvas fallback if WebGL2 is unavailable or loses context). Fixed `fitStageCanvas` to size CSS stage dimensions from remote logical window geometry rather than fluctuating live encoded resolutions.

#### 3. Windows D3D11VA hardware decode, AVX2 SIMD & display-matched sizing ([#56](https://github.com/onekb/OpenUU/issues/56))

- **D3D11VA GPU hardware decode & AVX2 `NV12 → BGRA`.** `openuu_win_media.dll` adds **D3D11VA hardware-accelerated H.264 and HEVC decoding** via `IMFDXGIDeviceManager` (falling back automatically to multi-threaded software decode if GPU decode is unavailable or resets) alongside **AVX2 SIMD `NV12 → BGRA`** color conversion with reusable aligned buffers.
- **Non-blocking `WriteableBitmap` presentation & render-tier scaling.** `VideoDisplayRenderer` presents decoded frames through non-blocking double/triple-buffered UI marshaling (dropping superseded frames instead of stalling the decode queue) and adapts WPF `BitmapScalingMode` to the system GPU render tier (`Fant` / `HighQuality` on hardware Tier 2, `Linear` on software/low-tier adapters).
- **Physical-pixel window resolution negotiation.** In `Auto` and preset quality modes (`Balanced`, `HD`, `Smooth`), Windows controllers dynamically compute and renegotiate `maxLongEdge` from the **physical pixel dimensions (`logical × DPI`)** of open proxy windows as windows open, close, resize, or move between monitors (`Original` and `Locked Original` remain uncapped).

#### 4. Cross-OS clipboard catch-up, modifier alignment & mouse precision ([#57](https://github.com/onekb/OpenUU/issues/57))

- **On-demand pre-connection clipboard catch-up on Paste.** Text or images copied locally *before* opening a remote session are now pushed unicast to the active session when pressing Paste (`Ctrl+V` / `⌘V` / `Shift+Insert`), while preserving password-manager concealed/transient markers (`org.nspasteboard.ConcealedType`, `ExcludeClipboardContentFromMonitorProcessing`), local 9-digit device code and `openuu://` invite exclusions, pre-connection `FileDrop` exclusions (never auto-uploading files copied before connecting), and in-flight remote copy protection.
- **Deterministic Host clipboard commit barrier.** Both macOS (`InputInjector.swift`) and Windows (`InputInjector.cs` and `ServiceHostWorker` unattended service sessions) enforce a main-thread clipboard commit barrier (`500 ms` safety bound) so injected `⌘V` / `Ctrl+V` keystrokes execute only after remote clipboard writes finish committing—without artificial client-side delays.
- **`Ctrl ↔ Command` keycode & release ordering.** Aligned wire `CGKeyCode` values (`59/62` Control ↔ `55/54` Command) with `OpenUUModifiers` bitmasks, ordered modifier `KeyUp` events after cleared modifier flags, and released tracked pressed keys cleanly on window deactivation (`Alt+Tab`) so tapping `Ctrl` never asserts `⌃⌘` together or leaves modifiers stuck.
- **Titlebar double-click & smooth wheel accumulation.** Preserved per-button `MouseDown` click counts across paired `MouseUp` events in WPF `ProxyWindow` (restoring macOS titlebar double-click zoom/fill) and accumulated sub-notch (`< 120`) precision touchpad/wheel deltas instead of truncating or rounding small steps to full notches.

#### 5. Mobile pinch-zoom pointer & touch hotspot alignment ([#25](https://github.com/onekb/OpenUU/issues/25))

- **iOS & iPadOS.** Replaced scaled bitmap cursor rendering inside the zoomed video layer with a screen-space vector `MacCursorOverlayView` anchored strictly at its tip/hotspot (`1.0x`–`5.0x` pinch-zoom without cursor magnification, blur, or click offset).
- **Android.** Unified the main remote video onto a GPU `TextureView` sharing the exact Compose `graphicsLayer` RenderNode transform matrix with floating popovers and the cursor overlay (eliminating `SurfaceView` hardware punch-through drift during pinch-zoom and pan), scaled trackpad relative movement inversely by `zoom × fillScale`, and locked active popover drag targets from `MOUSE_DOWN` through `MOUSE_UP`.
- **HarmonyOS NEXT.** Aligned `RemoteSurfaceCanvas` pinch-zoom, pan clamping, cursor hotspot coordinates, and floating popover hit-testing across single-window and full-desktop modes.

#### 6. Opt-in cross-subnet private IP direct probing ([#42](https://github.com/onekb/OpenUU/issues/42))

- Added **Allow cross-subnet private IP direct probing (multi-VLAN / Site-to-Site VPN)** under **Network & Logs / WAN Settings** across **macOS, Windows, Linux, iOS, Android, and HarmonyOS NEXT** (off by default so standard home NATs never probe unreachable neighbor `192.168.x.x` subnets).
- When enabled, 9-digit device-code sessions and Link Check concurrently race **SHA-256 certificate-pinned QUIC probes** against cross-subnet RFC1918 private addresses (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) on `lan_quic_port`, enabling direct low-latency `P2P Direct` connections across enterprise multi-VLANs, campus `/16`–`/23` networks, and router-level ZeroTier / EasyTier / WireGuard Site-to-Site meshes while applying the safe WAN `1,200 B` MTU profile to avoid tunnel fragmentation blackholes.

#### 7. macOS background idle power savings & Linux Wayland Portal fixes ([#55](https://github.com/onekb/OpenUU/issues/55), [#54](https://github.com/onekb/OpenUU/issues/54))

- **macOS menu-bar background idle mode ([#55](https://github.com/onekb/OpenUU/issues/55)).** Closing all OpenUU windows on macOS signals `openuu_set_background_idle(true)`: active `mdns-sd` `_openuu._udp` query polling pauses immediately, background community-feed timer refreshes pause while no user window is open, and unused prewarmed Iroh relay endpoints suspend after a `60 s` grace period—while keeping the Host listener, coordination heartbeats, and active remote sessions intact.
- **Reduced socket & TLS wakeups in `openuu-core`.** Excluded virtual, VPN tunnel, container, and Apple P2P interfaces (`utun*`, `awdl*`, `llw*`, `anpi*`, `lo*`, `tun*`, `tap*`, `wg*`, `tailscale*`, `zt*`, `docker*`, `veth*`) from redundant `:5353` mDNS listeners whenever physical LAN adapters are present; disabled false-positive `iroh` HTTP `captive_portal_check` probe loops behind HTTPS relays; pooled `reqwest` HTTP clients; and cached Cloudflare STUN DoH lookups for 30 minutes.
- **Linux / KDE Wayland Host startup & D-Bus prompt concurrency ([#54](https://github.com/onekb/OpenUU/issues/54)).** Omitted `persist_mode` and `restore_token` from `ScreenCast.SelectSources` when bound to a `RemoteDesktop` portal session (preventing `xdg-desktop-portal-kde` rejection while keeping permission persistence on `RemoteDesktop.SelectDevices`), and released the Host session mutex while waiting on interactive Wayland Portal D-Bus approval dialogs.

#### 8. HarmonyOS NEXT system Tailscale & official Store build profiles

- **HarmonyOS NEXT optional system Tailscale.** Added **Settings → Tailscale → Use system Tailscale** on HarmonyOS NEXT (`openuu-core` `target_env = "ohos"`), completing system Tailscale parity across all mobile controllers alongside Android and iOS. Connect the system Tailscale app on HarmonyOS with MagicDNS enabled to dial hosts using the **9-digit OpenUU code and access password** (or direct Tailscale IP) in automatic mode or **Tailscale only** mode, with localized route labels and diagnostics, plus an **About OpenUU** card and updated [privacy policy](https://openuu.1kb.ren/privacy.html) for AppGallery compliance.
- **Google Play, App Store & Mac Catalyst build targets.** Added `./scripts/build-android.sh --play` (signed controller-only Google Play AAB/APK profile targeting Android 16 across `arm64-v8a` and `x86_64`) and `./scripts/build-ios.sh --store-archives` (signed Xcode Organizer controller archives for iOS, iPadOS, and sandboxed Mac Catalyst `arm64` + `x86_64` on macOS 14+, including `PrivacyInfo.xcprivacy`).

**Installation.** End active sessions before updating. macOS apps and plugins are development-signed and unnotarized. Windows packages and plugins are unsigned. Android uses build 1203. iOS and HarmonyOS packages require signing. Verify downloads with [SHA256SUMS.txt](https://github.com/onekb/OpenUU/releases/download/v0.12.3/SHA256SUMS.txt).

[Compare all changes since v0.12.1](https://github.com/onekb/OpenUU/compare/v0.12.1...v0.12.3)

### 简体中文

**从 v0.12.1 升级？** 想获得静止后多轮文字补画质、超长 GOP（消除周期性关键帧闪烁）、剪贴板落盘粘贴栅栏以及 Linux KDE Wayland 启动修复，请更新**被控端**；想使用 Windows D3D11VA 硬件解码、连接前剪贴板按需补发、移动端双指放大精准落点以及鸿蒙 NEXT 系统级 Tailscale，请更新**控制端**；QUIC BBR 拥塞控制与跨子网私网直连探测建议**两端同步更新**。网页端 WebGL2 放大锐化已在[在线工作台](https://openuu.1kb.ren/web/)与 `OpenUU-v0.12.3-Web-Client.zip` 中同步生效。

#### 1. 静止后多轮残差补画质、超长 GOP 与 QUIC BBR 传输

- **运动停止后 6 轮渐进残差补画质（macOS、Windows 与 Linux 被控端）。** 快速滚动、拖拽窗口或切换应用停止 `160–250 ms` 后，被控端按当前帧率节拍对最终静止帧连续修补最多 **6 轮 P 帧高频残差**；一旦单轮编码体积 `< 512 B` 即判定细节收敛并提前停止，随后彻底降为 **`0 fps` 零发包静默**（同时移除 Windows 被控端原先在静止桌面上每 `250 ms` 空转重编一帧的定时器），在不增加待机带宽与 CPU 占用的前提下显著提升滚动停止后的文字与代码锐度。
- **超长 GOP 消除周期性 IDR 闪烁。** 取消原先周期性强制插入大体积 IDR 关键帧的限制（macOS VideoToolbox 与 Windows Media Foundation 原为 `60 秒`，Linux GStreamer `x264enc` / `vah264enc` / `nvh264enc` 原为 `2 秒`），统一升级为超长 GOP（`86,400 秒` / `2,147,483,647 帧`）与无 B 帧低延迟 P 帧；仅在开流、分辨率/编码格式切换或收到明确解码恢复请求（`request_keyframe`）时发送完整关键帧，消除周期性码率尖峰与文字「呼吸闪烁」。
- **QUIC 拥塞控制全面升级为 BBR。** `openuu-core` 的局域网、Tailscale 与公网直连 QUIC 传输配置由 Cubic 切换为 **BBR**，避免 Wi-Fi 周期性信道扫描或跨运营商偶发丢包时拥塞窗口直接折半导致高分流掉帧。

#### 2. 网页控制端 WebGL2 防振铃放大与仅亮度 CAS 自适应锐化

- **纯本机零带宽 GPU 后处理管线（`enhance.js`）。** 在网页主工作台、文档置顶小窗（PiP）与拆出独立窗口中新增 WebGL2 渲染管线：采用**限制在局部 `2×2` 像素极值范围内的 `4×4` Catmull-Rom 三次插值放大**（抑制字体边缘白边与振铃伪影），配合 **`BT.709` 仅亮度通道对比度自适应锐化（CAS）**，不放大 `YUV 4:2:0` 色度半采样边缘彩边。
- **实时锐化档位切换与逻辑尺寸布局修正。** 工作台顶栏与拆出窗口标题栏新增 **「锐化：关闭 / 标准 / 强」** 实时切换（默认开启「标准」，当显示物理像素大于视频流像素或高分屏 `DPR > 1` 时自动激活；浏览器不支持 WebGL2 或上下文丢失时自动零开销回退至 2D Canvas）。同时修正 `fitStageCanvas` 严格按远端逻辑窗口尺寸计算 CSS 画布布局，不再受实时编码流分辨率波动影响。

#### 3. Windows D3D11VA 硬件解码、AVX2 色彩转换与按窗口尺寸协商分辨率（[#56](https://github.com/onekb/OpenUU/issues/56)）

- **D3D11VA GPU 硬解与 AVX2 SIMD `NV12 → BGRA`。** `openuu_win_media.dll` 新增基于 `IMFDXGIDeviceManager` 的 **D3D11VA 硬件加速 H.264 / HEVC 解码**（GPU 硬解不可用或设备重置时自动无缝回退至多线程软解），并加入复用对齐缓冲区的 **AVX2 SIMD `NV12 → BGRA`** 高速色彩转换。
- **非阻塞多缓冲呈现与渲染层级自适应缩放。** `VideoDisplayRenderer` 改为非阻塞多缓冲 `WriteableBitmap` UI 投递（主动丢弃已被新帧覆盖的中间帧，不再反压阻塞解码线程），并按显卡渲染层级动态切换 WPF 缩放算法（Tier 2 硬件加速下启用 `Fant` / `HighQuality`，软渲染或低阶显卡自动降为 `Linear`）。
- **按代理窗口物理像素动态协商分辨率。** 在「自动」及预设画质档位（均衡、高清、流畅）下，Windows 控制端根据当前已打开代理窗口的**实际物理像素长边（逻辑尺寸 × DPI）**动态计算并在窗口缩放、开关或跨显示器移动时重新协商 `maxLongEdge`（「原画」与「锁原画」继续保持无上限）。

#### 4. 跨系统连接前剪贴板补发、修饰键对齐与鼠标双击/滚轮修复（[#57](https://github.com/onekb/OpenUU/issues/57)）

- **连接前本地已复制内容在粘贴时按需单播补发。** 建立远控会话前已在本地复制的文字或图片，现会在按下粘贴快捷键（`Ctrl+V` / `⌘V` / `Shift+Insert`）时按需向当前活动会话单播补发；同时严格保留密码管理器隐私/临时剪贴板过滤（`org.nspasteboard.ConcealedType`、`ExcludeClipboardContentFromMonitorProcessing`）、本机 9 位设备码与 `openuu://` 邀请文本过滤、连接前 `FileDrop` 文件剪贴板不自动上传规则，以及远端刚执行复制时的防旧内容覆盖保护。
- **被控端剪贴板确定性落盘栅栏。** macOS（`InputInjector.swift`）与 Windows（`InputInjector.cs` 及 `ServiceHostWorker` 无人值守后台服务会话）均加入主线程剪贴板落盘栅栏（带 `500 ms` 安全超时），确保远端剪贴板写入提交完成后再注入 `⌘V` / `Ctrl+V` 按键，无需在客户端人为延迟发键。
- **`Ctrl ↔ Command` 键码与失焦释放顺序对齐。** 对齐 `Ctrl ↔ Command` 映射下的线上 `CGKeyCode`（`59/62` Control ↔ `55/54` Command）与 `OpenUUModifiers` 修饰位掩码，确保修饰键松开事件在清除修饰位后发送，并在 `Alt+Tab` 切走窗口失焦时按序释放已按下按键，彻底解决单按 `Ctrl` 误触发 `⌃⌘` 或切窗后卡修饰键的问题。
- **双击标题栏缩放与高精度平滑滚轮累加。** 在 Windows WPF 代理窗口中按鼠标按钮保持 `MouseDown` 与配对 `MouseUp` 的点击次数一致（恢复双击 macOS 窗口标题栏缩放/填满屏幕响应），并对触控板与高精度滚轮 `< 120` 的微步增量做余数累加，避免小幅滚动被截断丢弃或被凑整放大。

#### 5. 移动端双指放大后的鼠标指针与点击落点精准对齐（[#25](https://github.com/onekb/OpenUU/issues/25)）

- **iOS 与 iPadOS。** 将原先随视频层一起位图放大的光标改为屏幕空间独立矢量绘制的 `MacCursorOverlayView`，严格锚定箭头尖端热点（`1.0x`–`5.0x` 双指缩放下光标保持清晰恒定大小且落点零偏移）。
- **Android。** 将主远控视频统一到与悬浮气泡窗口、光标图层共享同一套 Compose `graphicsLayer` 变换矩阵的 GPU `TextureView`（消除原先 `SurfaceView` 硬件挖孔层在双指缩放与平移时的坐标错位），按 `zoom × fillScale` 反向校准触控板模式下光标移动灵敏度，并在 `MOUSE_DOWN` 至 `MOUSE_UP` 期间锁定活动弹窗拖拽目标。
- **HarmonyOS NEXT。** 同步校准 `RemoteSurfaceCanvas` 在单应用窗口与整屏桌面下的双指缩放、边界平移、光标热点绘制与悬浮菜单触控坐标映射。

#### 6. 跨子网私网 IP 直连探测开关（多 VLAN / Site-to-Site 组网，[#42](https://github.com/onekb/OpenUU/issues/42)）

- 在 **macOS、Windows、Linux、iOS、Android 与 HarmonyOS NEXT** 六端「网络与日志 / 公网穿透设置」中同步新增 **「允许跨子网私网直连探测（多 VLAN / Site-to-Site 组网）」**（默认关闭，避免普通家庭宽带向不可达的邻居 `192.168.x.x` 私网地址发无效探测包）。
- 开启后，9 位设备码连接与链路检测会对跨子网 RFC1918 私网候选地址（`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16` 的 `lan_quic_port`）并发发起 **SHA-256 证书指纹强钉扎 QUIC 直连竞速**，打通企业多 VLAN、高校/大内网以及路由器旁路由级 ZeroTier / EasyTier / WireGuard 异地组网下的低延迟 `P2P 直连`，并自动套用 `1,200 B` 安全 MTU 传输配置防止隧道分片黑洞。

#### 7. macOS 后台驻留待机省电与 Linux KDE Wayland 启动修复（[#55](https://github.com/onekb/OpenUU/issues/55)、[#54](https://github.com/onekb/OpenUU/issues/54)）

- **macOS 菜单栏常驻空闲省电模式（[#55](https://github.com/onekb/OpenUU/issues/55)）。** 关闭所有 OpenUU 用户窗口退居菜单栏时自动通知核心层进入后台空闲态（`openuu_set_background_idle(true)`）：立即暂停主动 `mdns-sd` 局域网轮询与无窗口时的社区动态定时刷新，并在 `60 秒` 宽限期后休眠未使用的预热 Iroh 中继端点；被控端入站监听、寻址心跳与正在进行的远控会话不受影响，重新打开面板或发起连接时毫秒级恢复。
- **核心层套接字与后台 TLS 唤醒收敛。** 存在物理局域网网卡时自动排除 `utun*`、`awdl*`、`llw*`、`anpi*`、`lo*`、`tun*`、`tap*`、`wg*`、`tailscale*`、`zt*`、`docker*`、`veth*` 等虚拟/隧道接口上的多余 `:5353` mDNS 套接字；关闭 HTTPS 中继下误判导致的 `iroh` `captive_portal_check` 高频 HTTP/TLS 探测循环；全局复用 `reqwest` HTTP 连接池，并将 Cloudflare STUN DoH 解析结果缓存 30 分钟。
- **Linux / KDE Wayland 被控启动与弹窗并发修复（[#54](https://github.com/onekb/OpenUU/issues/54)）。** 在 `RemoteDesktop` 会话中调用 `ScreenCast.SelectSources` 时不再传入 `persist_mode` 与 `restore_token`（修复 `xdg-desktop-portal-kde` 参数拒绝导致的被控启动失败，授权持久化继续由 `RemoteDesktop.SelectDevices` 承担），并在等待 Wayland Portal D-Bus 交互授权弹窗期间释放会话互斥锁，避免阻塞控制信令。

#### 8. 鸿蒙 NEXT 系统级 Tailscale 接入与官方应用商店构建目标

- **HarmonyOS NEXT 新增系统级 Tailscale 支持。** 鸿蒙控制端在「设置 → Tailscale」中新增「启用系统 Tailscale」（`openuu-core` 原生适配 `target_env = "ohos"`），补齐 Android、iOS、鸿蒙三大移动控制端的系统级 Tailscale 能力。在系统 Tailscale 应用连入同一 tailnet 并开启 MagicDNS 后，即可直接用 **9 位设备码与访问密码**（或 Tailscale IP）发起直连，支持自动并行或「仅通过 Tailscale 连接」模式及多语言诊断提示；同时新增「关于 OpenUU」卡片并同步更新[隐私政策](https://openuu.1kb.ren/privacy.html)以适配华为应用市场规范。
- **Google Play、App Store 与 Mac Catalyst 官方商店构建配置。** 新增 `./scripts/build-android.sh --play`（面向 Android 16 的 Google Play 纯控制端签名 AAB/APK 构建，覆盖 `arm64-v8a` 与 `x86_64`）与 `./scripts/build-ios.sh --store-archives`（一次性生成供 Xcode Organizer 分发的 iOS、iPadOS 与 macOS 14+ 沙盒化 Mac Catalyst `arm64` + `x86_64` 签名归档包及 `PrivacyInfo.xcprivacy` 隐私清单）。

**安装提示**　更新前请结束活动会话。macOS 应用和插件使用开发证书签名，未经公证。Windows 安装包和插件未签名。Android 构建号为 1203。iOS 和鸿蒙包需自行签名。可用 [SHA256SUMS.txt](https://github.com/onekb/OpenUU/releases/download/v0.12.3/SHA256SUMS.txt) 校验下载文件。

[查看从 v0.12.1 到 v0.12.3 的完整代码差异](https://github.com/onekb/OpenUU/compare/v0.12.1...v0.12.3)

## [v0.12.1] - 2026-12-15

### English

#### 1. Optional Tailscale on Windows, Android and iOS

- **Windows x64** adds optional Tailscale networking under **Settings → Tailscale**, supporting either a signed-in local system Tailscale client or the standalone plugin (`OpenUU-v0.12.1-Tailscale-win-x64.exe`). Connect with the usual **9-digit OpenUU code and access password** (or tailnet IPv4 / MagicDNS name), restrict new outbound sessions with **Tailscale only**, and view per-session **Tailscale Direct** / **Tailscale Relay** route labels in the device list, workspace and Link Check. When the Windows background service manages unattended hosting, use the system Tailscale client for incoming connections.
- **Android and iOS** controllers add **Settings → Tailscale → Use system Tailscale**. Connect the official Tailscale app on your phone or tablet to the host's tailnet with MagicDNS enabled, then connect using the 9-digit OpenUU code and password (in automatic mode alongside LAN/Iroh, or **Tailscale only for new connections**).

#### 2. macOS menu bar mode and stability fixes

- **Menu bar item and background Dock hiding ([#52](https://github.com/onekb/OpenUU/issues/52)).** OpenUU adds a top menu bar icon reflecting live Host status (off, waiting for connection, or connected) with quick actions to copy the 9-digit device code, open the main panel (`⌘0`), start or stop the Host service, open Settings (`⌘,`), or quit (`⌘Q`). Under **Settings → Startup & Auto-Host**, enabling **Hide Dock icon when running in the background** hides the Dock icon once all OpenUU windows close and restores it when any window opens. Menu bar and Dock visibility are mutually protected so both cannot be hidden together, and pairing with **Launch at Login** starts OpenUU silently in the menu bar without opening a window or flashing a Dock icon.
- **Instant video recovery when waking remote windows from the Dock ([#53](https://github.com/onekb/OpenUU/issues/53)).** Fixed a multi-second frozen image after minimizing or backgrounding a remote app window on macOS. `VideoDisplayRenderer` now observes `requiresFlushToResumeDecoding` and flushes broken decoder state while dropping stale in-flight P-frames until a fresh IDR arrives, `ProxyWindowController` requests a fresh keyframe on deminiaturize / unocclusion / Dock wake, and `DockProxyRunner` holds an App Nap prevention activity strictly while a hosted window is visible on screen.
- **macOS 14.0 and 14.1 launch crash fix ([#45](https://github.com/onekb/OpenUU/issues/45)).** Resolved an immediate `dyld` missing-symbol crash on macOS 14.0 and 14.1 caused by `CATapDescription` Swift overlay symbols in `libswiftCoreAudio.dylib` (shipped starting in macOS 14.2). CoreAudio Process Tap symbols are now resolved dynamically at runtime on macOS 14.2+ with automatic `ScreenCaptureKit` audio fallback on 14.0 and 14.1.
- **Explicit custom persistent password entry ([#48](https://github.com/onekb/OpenUU/issues/48)).** macOS and Windows highlight persistent custom password editing directly in the Host card label and refresh menu (supporting 6–30+ character passwords) with wider input fields across all 10 UI languages.

**Installation.** End active sessions before updating. macOS apps and plugins are development-signed and unnotarized. Windows packages and plugins are unsigned. Android uses build 1201. iOS and HarmonyOS packages require signing. Verify downloads with [SHA256SUMS.txt](https://github.com/onekb/OpenUU/releases/download/v0.12.1/SHA256SUMS.txt).

[Compare all changes since v0.12.0](https://github.com/onekb/OpenUU/compare/v0.12.0...v0.12.1)

### 简体中文

#### 1. Windows、Android 与 iOS 可选 Tailscale 接入

- **Windows x64** 在「设置 → Tailscale」中新增可选 Tailscale 组网支持，可直接使用本机已登录的系统 Tailscale 客户端，或安装独立插件（`OpenUU-v0.12.1-Tailscale-win-x64.exe`）。支持继续用 **9 位 OpenUU 设备码与访问密码**（或私网 IPv4 / MagicDNS 名称）发起连接，可选「新建远控连接仅用 Tailscale」，并在设备列表、工作台与链路检测中按会话显示「Tailscale 直连」或「Tailscale 中继」。若由 Windows 后台服务接管无人值守被控，请使用系统 Tailscale 客户端接受入站连接。
- **Android 与 iOS** 控制端在「设置 → Tailscale」中新增「使用系统 Tailscale」。手机或平板在官方 Tailscale 应用中连入同一 tailnet 并开启 MagicDNS 后，即可用 9 位设备码和访问密码直连（支持自动并行或仅走 Tailscale）。

#### 2. macOS 菜单栏常驻模式与稳定性修复

- **顶部菜单栏图标与后台隐藏 Dock 模式（[#52](https://github.com/onekb/OpenUU/issues/52)）。** 新增右上角菜单栏状态图标，实时反映被控状态（未开启、待机等待连接、远控连接中），下拉菜单支持一键复制 9 位设备码、打开主面板（`⌘0`）、开启或停止被控服务、打开设置（`⌘,`）或退出（`⌘Q`）。在「设置 → 开机启动与自动被控」中开启「后台运行时隐藏程序坞（Dock）图标」后，关闭所有窗口自动收起至菜单栏，打开窗口时自动恢复 Dock 图标；菜单栏与 Dock 图标做了互斥保底，不会同时隐藏。配合「开机自动启动」时，登录 macOS 后直接静默驻留菜单栏，不弹出主窗口、不闪现 Dock 图标。
- **修复从 Dock 重新唤起远程应用窗口时的画面定格（[#53](https://github.com/onekb/OpenUU/issues/53)）。** 修复了 macOS 单应用窗口最小化或切至后台一两分钟后，从 Dock 唤起时连续点击数秒画面不刷新的问题。渲染器现实时监听并处理 `requiresFlushToResumeDecoding` 解码失步自愈（过滤在途旧无参考 P 帧，待新 IDR 到达立即上屏），窗口取消最小化、解除遮挡或从 Dock 唤起时主动请求新鲜关键帧，且代理子进程仅在窗口可见期间按需持有防 App Nap 断言以兼顾续航。
- **修复 macOS 14.0 / 14.1 打开闪退（[#45](https://github.com/onekb/OpenUU/issues/45)）。** 修复了 macOS 14.0 与 14.1 因系统 `libswiftCoreAudio.dylib` 尚未包含 macOS 14.2 才提供的 `CATapDescription` 符号而在 `dyld` 启动阶段崩溃的问题，低版本自动回退至 `ScreenCaptureKit` 音频采集。
- **自定义固定长密码入口优化（[#48](https://github.com/onekb/OpenUU/issues/48)）。** macOS 与 Windows 被控卡片直接标明自定义固定长密码用法，并在密码刷新菜单中新增「自定义固定密码…」快捷展开项（支持 6–30+ 位长密码，10 种界面语言同步更新）。

**安装提示**　更新前请结束活动会话。macOS 应用和插件使用开发证书签名，未经公证。Windows 安装包和插件未签名。Android 构建号为 1201。iOS 和鸿蒙包需自行签名。可用 [SHA256SUMS.txt](https://github.com/onekb/OpenUU/releases/download/v0.12.1/SHA256SUMS.txt) 校验下载文件。

[查看从 v0.12.0 到 v0.12.1 的完整代码差异](https://github.com/onekb/OpenUU/compare/v0.12.0...v0.12.1)

## [v0.12.0] - 2026-12-15

### English

**Upgrading from v0.11.0?** Update the host first for clearer desktop text over a relay. Update both ends for frame-by-frame feedback and **Locked Original**. If you already use v0.12.0-exp.9, you can update in place and keep your Tailscale plugin and node data.

#### 1. Direct connections and relay recovery

- Native controllers keep trying to establish a direct path during an Iroh relay session. Extra probes start after 8 seconds and gradually space out to 30 seconds. When a direct path becomes available, the session switches automatically. If the network blocks it, the relay stays connected.
- Native clients and the web client probe OpenUU’s STUN service alongside five other providers. Native clients also check for stale UDP mappings before reusing an idle connection. After a relay-only session, the host can refresh network information without dropping other sessions.
- macOS and Windows add **Allow direct P2P over physical adapters** under Network & Logs. It is off by default. Restart OpenUU after enabling it. If you use the Windows background service, restart that too. **Leave this off if all traffic must go through a VPN.** STUN servers and peers may see your public IP when it is enabled.

#### 2. Clearer desktop text over a relay

- On macOS and Windows hosts, **Original** can start a single relayed desktop at up to 2560 pixels on the long edge. With stable delivery, the bitrate ceiling rises from 1.2 Mbps to 2.6 Mbps after 1.5 seconds and 4.9 Mbps after 3.5 seconds. The source, device and viewer settings determine the actual resolution and bitrate.
- Native controllers report when each frame arrives in full. Hosts can distinguish a slow return path from a growing video queue, reduce load when delivery stalls and restore detail as the network recovers. High latency alone no longer lowers Original resolution. A larger first frame can take longer to appear.

#### 3. Locked Original

- Choose **Locked Original** in the native quality menu to hold the Original resolution as bandwidth drops or the session switches between direct and relayed paths. The host adjusts frame rate and bitrate instead. Both ends must support this mode.
- On very slow links, frame rate can fall to 1 fps and compression artifacts may remain. Switch to **Original** or **Auto** to allow resolution changes again. The web client keeps its existing quality options.

#### 4. Optional Tailscale on macOS

- In **Settings → Tailscale**, use a signed-in system client or install the standalone plugin and sign in through Tailscale. The plugin joins as a separate node. The feature is off by default. Plugin sign-in now shows a button while waiting for the login link and offers a retry after 15 seconds.
- With both Macs visible on the same tailnet and hosting enabled on the remote Mac, select **Use only Tailscale for new remote sessions** on the controller. Enter the usual **9-digit OpenUU code and access password**. A unique match connects without manual selection. You can also enter the Tailscale IPv4 address or MagicDNS name.
- OpenUU checks local trust first and may use its coordination service to identify the host. In Tailscale-only mode, control, audio and video stay on Tailscale, which may use its own relay. This setting applies to new outbound sessions. It leaves the host’s LAN and Iroh listeners available.

#### 5. Mac connection labels and stability

- The device list, workspace and host status distinguish **Tailscale Direct**, **Iroh Direct**, **Tailscale Relay** and **OpenUU Relay**. Green indicates direct, orange indicates relay. Each session updates independently as its route changes. Link Check shows the path sampled during the test.
- The Mac host can refresh a still image after scrolling stops. It also sends smaller app lists on slow links, reduces duplicate keyframes, isolates capture callbacks across reconnects and fixes a possible crash during audio cleanup.

#### 6. Android

- An indicator shows when OpenUU is trying to improve a relayed connection. Success and timeout messages last 3 seconds. After a 60-second timeout, the session continues over the relay and retries in the background.
- Android handles video frames that arrive early during reconnection, improves decoder recovery after dropped frames and can retry a stalled connection to a recently relayed device once.

#### 7. Web client

- Audio and video can continue over the relay while WebRTC establishes a direct path. If a control or media channel closes, the session can switch back to the relay.
- The client sends the connection offer before early ICE candidates, improving compatibility with older hosts. STUN probes run alongside startup. These changes are available [online](https://openuu.1kb.ren/web/) and in the standalone Web Client ZIP.

#### 8. HarmonyOS, website and support

- HarmonyOS NEXT uses an opaque square app icon and removes the group-chat entry. The website adds a [privacy policy](https://openuu.1kb.ren/privacy.html), official download channels and anti-fraud notices in ten languages.
- The site adds an interactive feature overview and updates the HarmonyOS signing guide. GitHub has bilingual issue templates and a [guide to reporting problems](https://github.com/onekb/OpenUU/issues/68).

**Installation.** End active sessions before updating. macOS apps and plugins are development-signed and unnotarized. Windows packages are unsigned. Android uses build 1200. iOS and HarmonyOS packages require signing. Verify downloads with [SHA256SUMS.txt](https://github.com/onekb/OpenUU/releases/download/v0.12.0/SHA256SUMS.txt).

[Compare all changes since v0.11.0](https://github.com/onekb/OpenUU/compare/v0.11.0...v0.12.0)

### 简体中文

**从 v0.11.0 升级？** 想改善中继时的桌面文字清晰度，请优先更新被控端。要用逐帧反馈和「锁原画」，请两端一起更新。已使用 v0.12.0-exp.9 的用户可直接升级，保留现有 Tailscale 插件和节点数据。

#### 1. P2P 穿透与直连恢复

- 原生控制端通过 Iroh 中继连接时，会继续尝试直连。首次额外探测在 8 秒后启动，后续间隔逐步延长至 30 秒。直连可用后，原会话自动切换，无需断开重连。网络条件受限时仍可继续使用中继。
- 原生客户端和网页端会并行探测 OpenUU 自建 STUN 和另外五家服务。原生客户端复用空闲连接前会检查 UDP 映射是否过期。全程使用中继的会话结束后，被控端可刷新网络信息，保留其他正在进行的会话。
- macOS 和 Windows 在「网络与日志」中新增 **「允许 P2P 通过物理网卡直连」**，默认关闭。启用后请重启 OpenUU，Windows 如启用了后台服务也需一并重启。开启后，STUN 服务和对端可能看到你的公网 IP。**需要所有流量经过 VPN 时，请保持关闭。**

#### 2. 中继桌面文字更清晰

- macOS 和 Windows 被控端使用「原画」时，单路中继桌面从首帧起长边最高可达 2560 像素。传输稳定时，码率上限从 1.2 Mbps 起步，1.5 秒后升至 2.6 Mbps，3.5 秒后升至 4.9 Mbps。实际分辨率和码率取决于源画面、设备及控制端设置。
- 原生控制端逐帧回报画面收齐的时间，帮助被控端区分回程慢和视频积压。发送阻塞或画面积压时自动降低负载，网络恢复后逐步恢复细节。高延迟本身不会再触发「原画」降分辨率。首帧数据量较大时，等待时间可能变长。

#### 3. 新增「锁原画」

- 在原生客户端的画质菜单选择 **「锁原画」**，带宽下降或直连与中继切换时，被控端会保持原画档的分辨率，通过调整帧率和码率适应网络。两端均需支持此模式。
- 极弱网络下可能降至每秒 1 帧，画面仍可能出现压缩失真。切回「原画」或「自动」即可恢复自适应分辨率。网页端沿用原有画质选项。

#### 4. macOS 可选接入 Tailscale

- 在 **「设置 → Tailscale」** 中复用已登录的系统客户端，或安装独立插件，通过 Tailscale 官网登录并授权一个独立节点。默认关闭。插件等待登录链接时也会显示登录按钮，15 秒未收到链接可重试。
- 两台 Mac 在同一 Tailscale 网络中互相可见，且被控 Mac 已开启被控服务时，在控制端勾选「新建远控连接仅用 Tailscale」，输入平时的 **9 位 OpenUU 设备码和访问密码**。能唯一匹配时无需手动选设备，也可以直接输入 Tailscale IPv4 地址或 MagicDNS 名称。
- OpenUU 优先使用本地信任记录，必要时通过寻址服务查询设备身份。仅用 Tailscale 时，远控和音视频只走 Tailscale，可能经过其自身的中继。此选项只限制新建的出站会话，被控端仍保留局域网和 Iroh 监听。

#### 5. Mac 连接状态与稳定性

- 设备列表、并行操控工作台和被控端状态会区分 **「Tailscale 直连」「Iroh 直连」「Tailscale 中继」「OpenUU 中继」**。绿色表示直连，橙色表示中继。每条会话独立显示延迟，路径变化时自动更新。链路检测显示检测时采样的路径。
- 滚动停止后，Mac 被控端可补发一帧，让静止画面更清晰。慢速线路上传输的应用列表更小，重复关键帧更少。重连时隔离新旧会话的采集回调，并修复了回收音频资源时可能发生的崩溃。

#### 6. Android 连接提示与重连

- 使用中继时，左下角显示「线路优化中」。直连成功或等待超时后，提示停留 3 秒。等待 60 秒仍未直连时，当前会话保持中继，后台继续重试。
- 改进重连时提前到达的视频帧处理和解码器丢帧恢复。近期通过中继连接过的设备再次建连时，如连接停滞，可自动重试一次。

#### 7. 网页端直连切换

- 建立 WebRTC 直连期间，音视频可继续通过中继传输。控制或媒体通道关闭时，原会话可切回中继。
- 调整 WebRTC 建连消息与 ICE 候选地址的发送顺序，改善旧版被控端兼容性。STUN 探测与启动并行进行。[在线网页版](https://openuu.1kb.ren/web/)和独立 Web Client ZIP 均已更新。

#### 8. 鸿蒙、官网与问题反馈

- 鸿蒙 NEXT 更新为不透明方形应用图标，移除加群入口。官网新增[隐私政策](https://openuu.1kb.ren/privacy.html)，并用 10 种语言标明官方渠道和防诈骗提示。
- 官网新增可交互的功能展示，更新鸿蒙签名指引。GitHub 新增双语问题模板和[问题反馈指南](https://github.com/onekb/OpenUU/issues/68)。

**安装提示**　更新前请结束活动会话。macOS 应用和插件使用开发证书签名，未经公证。Windows 包未签名。Android 构建号为 1200。iOS 和鸿蒙包需自行签名。可用 [SHA256SUMS.txt](https://github.com/onekb/OpenUU/releases/download/v0.12.0/SHA256SUMS.txt) 校验下载文件。

[查看从 v0.11.0 到 v0.12.0 的完整代码差异](https://github.com/onekb/OpenUU/compare/v0.11.0...v0.12.0)

## [v0.12.0-exp.9] - 2026-12-15

### English

OpenUU v0.12.0-exp.9 is an opt-in Beta. The stable channel remains on v0.11.0.

- **macOS now shows the path and latency for each session.** The device list, workspace and host status distinguish Tailscale Direct, Iroh Direct, Tailscale Relay and OpenUU Relay. Green means direct, orange means relayed. Link Check shows the path sampled during the test.
- The labels follow path changes automatically. While waiting for Tailscale to report a path, the app shows “Tailscale · Checking”. LAN and ordinary QUIC connections keep their existing labels.
- This release includes the exp.8 Original quality improvements for relayed desktops. Existing Tailscale plugins and 9-digit device codes still work. Update the Mac where you want to see the labels.
- End active sessions before updating. macOS apps and plugins are development-signed and unnotarized. Windows packages are unsigned. Android keeps build 1200. iOS and HarmonyOS require signing. Verify downloads with SHA256SUMS.txt.

### 简体中文

OpenUU v0.12.0-exp.9 为自愿试用的 Beta 版，稳定通道仍为 v0.11.0。

- **macOS 现在按会话显示连接路径和延迟。** 设备列表、并行操控工作台和被控端状态会区分「Tailscale 直连」「Iroh 直连」「Tailscale 中继」和「OpenUU 中继」。绿色表示直连，橙色表示中继。链路检测显示检测时采样的路径。
- 路径变化时标签自动更新。等待 Tailscale 节点上报路径时显示「Tailscale 确认中」。局域网和普通 QUIC 连接沿用原来的标签。
- 保留 exp.8 的中继桌面原画优化。已安装的 Tailscale 插件和 9 位设备码可以继续使用。在哪台 Mac 上查看新标签，就更新那台 Mac。
- 更新前请结束活动会话。macOS 应用和插件使用开发证书签名，未经公证。Windows 包未签名。Android 构建号仍为 1200。iOS 和鸿蒙需自行签名。请用 SHA256SUMS.txt 校验下载文件。

## [v0.12.0-exp.8] - 2026-12-14

### English

OpenUU v0.12.0-exp.8 is an opt-in Beta. The stable channel remains on v0.11.0.

- **Update the host and select Original on the controller.** The controller can stay on exp.7. For a single relayed desktop, macOS and Windows hosts again use the v0.10.3 resolution and bitrate ramp. A Retina desktop can reach 2560 × 1440 from the first frame. A native 1080p source stays at 1080p.
- The bitrate ceiling starts at 1.2 Mbps, rises to 2.6 Mbps after 1.5 seconds and reaches 4.9 Mbps after 3.5 seconds. Actual bitrate depends on the source, device and viewer limits. A quiet desktop can progress through all three stages. On macOS a still picture can get an extra refinement frame at each increase.
- High latency or a low bandwidth estimate alone no longer reduces Original resolution. Dropped frames, sender stalls or sustained forward queueing can temporarily reduce quality. The host resumes the ramp once delivery recovers. A larger first frame can take longer to arrive, and severe congestion can still cause stalls. Multiple active windows share bandwidth. Auto and Locked Original retain their own policies.
- End active sessions before updating. macOS apps and plugins are development-signed and unnotarized. Windows packages are unsigned. Android keeps build 1200. iOS and HarmonyOS require signing. Verify downloads with SHA256SUMS.txt.

### 简体中文

OpenUU v0.12.0-exp.8 为自愿试用的 Beta 版，稳定通道仍为 v0.11.0。

- **更新被控端，在控制端选择「原画」。** 控制端可以继续使用 exp.7。单路中继桌面恢复了 0.10.3 的原画分辨率和码率爬升策略，适用于 macOS 和 Windows 被控端。Retina 桌面从首帧起即可达到 2560 × 1440，原生 1080p 画面保持 1080p。
- 码率上限从 1.2 Mbps 起步，1.5 秒后升至 2.6 Mbps，3.5 秒后升至 4.9 Mbps。实际码率取决于画面内容、设备和控制端设置。桌面变化很少时也会正常升档，macOS 每次升档后还可为静止画面补发一帧。
- 高延迟或带宽估值偏低不会单独触发原画降分辨率。丢帧、发送阻塞或视频持续积压时会暂时退让，传输稳定后恢复爬升。首帧较大时等待时间可能变长，严重拥塞时仍可能卡顿。多窗口共享带宽，「自动」和「锁原画」沿用各自的策略。
- 更新前请结束活动会话。macOS 应用和插件使用开发证书签名，未经公证。Windows 包未签名。Android 构建号仍为 1200。iOS 和鸿蒙需自行签名。请用 SHA256SUMS.txt 校验下载文件。

## [v0.12.0-exp.7] - 2026-12-14

### English

OpenUU v0.12.0-exp.7 is an opt-in Beta. The stable channel remains on v0.11.0.

- **Update the host first** to improve blurry text on relayed sessions. The controller can stay on exp.6. Select **Original** on the controller for sharper text.
- On a single relayed stream, Original starts with a long edge of up to 1920 pixels and Auto up to 1280. A long handshake alone no longer forces a low-resolution first frame. Actual dimensions depend on the source and device limits.
- macOS and Windows hosts reduce frame rate to preserve desktop detail at limited bitrates. macOS can send a refinement frame after scrolling stops. Steady delivery helps a quiet desktop regain resolution after congestion.
- A larger first frame can take longer to appear. Sustained congestion can still lower resolution or cause dropped frames. In a local 5 Mbps relay test with 269 ms of added round-trip delay, a low-motion 1080p desktop stayed at 1080p for 16 seconds. The first synthetic frame took about 1 second to arrive, up from 0.3 seconds in exp.6. Real networks may differ.
- End active sessions before updating. macOS apps and plugins are development-signed and unnotarized. Windows packages are unsigned. Android keeps build 1200. iOS and HarmonyOS require signing. Verify downloads with SHA256SUMS.txt.

### 简体中文

OpenUU v0.12.0-exp.7 为自愿试用的 Beta 版，稳定通道仍为 v0.11.0。

- 中继连接下文字模糊时，**请优先更新被控端**。控制端可以继续使用 exp.6，选择「原画」可优先保留文字细节。
- 单路中继起步时，「原画」长边最高 1920 像素，「自动」最高 1280 像素。握手耗时较长不会单独触发首帧降分辨率。实际尺寸受源画面和设备限制。
- 码率有限时，macOS 和 Windows 被控端会降低帧率，优先保留桌面细节。macOS 在滚动停止后可以补发一帧。网络拥塞缓解后，即使桌面变化很少，持续稳定的收帧回执也能帮助恢复分辨率。
- 首帧数据量增大，等待时间可能变长。持续拥塞时仍可能降分辨率或丢帧。本地中继模拟测试设为 5 Mbps，额外增加 269 毫秒往返延迟，低变化的 1080p 桌面在 16 秒内一直保持 1080p。合成首帧送达时间从 exp.6 的约 0.3 秒增至约 1 秒。实际网络体验可能不同。
- 更新前请结束活动会话。macOS 应用和插件使用开发证书签名，未经公证。Windows 包未签名。Android 构建号仍为 1200。iOS 和鸿蒙需自行签名。请用 SHA256SUMS.txt 校验下载文件。

## [v0.12.0-exp.6] - 2026-12-14

### English

OpenUU v0.12.0-exp.6 is an opt-in Beta. The stable channel remains on v0.11.0.

- **macOS now matches a 9-digit OpenUU code to a Tailscale device automatically.** Sign both devices into the same tailnet, enable hosting on the remote Mac, and select **Use only Tailscale for new remote sessions** on the controller. Enter the usual code and access password. No manual peer selection is needed when there is a unique match.
- OpenUU checks local trust first. When needed, it uses the configured coordination service to look up the host identity. The first lookup sends the code and a password proof. The app verifies the certificate fingerprint before sending the password. Control, video and audio stay on Tailscale, which may use its own relay. There is no LAN or Iroh fallback in this mode.
- The app checks saved bindings, plugin node names and system hostnames. If the host is missing or ambiguous, check device visibility or use its Tailscale IP. This update keeps the exp.5 desktop P2P and relay recovery changes, installed plugins and node data.
- End active sessions before updating. macOS apps and plugins are development-signed and unnotarized. Windows packages are unsigned. Android keeps build 1200. iOS and HarmonyOS require signing. Verify downloads with SHA256SUMS.txt.

### 简体中文

OpenUU v0.12.0-exp.6 为自愿试用的 Beta 版，稳定通道仍为 v0.11.0。

- **macOS 支持用 9 位 OpenUU 设备码自动匹配 Tailscale 设备**。两端登录同一 Tailscale 网络，被控 Mac 开启被控服务。控制端勾选「新建远控连接仅用 Tailscale」，输入平时的设备码和访问密码。能唯一匹配时无需手动选设备。
- 优先使用本地信任记录，必要时通过已配置的寻址服务查询设备身份。首次查号发送设备码和密码校验值，连接时先核对主机证书指纹再发送访问密码。远控和音视频只走 Tailscale，可能经过 Tailscale 自身的中继，不会回退到局域网或 Iroh。
- 依次匹配已关联节点、插件节点名和系统主机名。找不到设备或存在多个匹配时，请检查设备可见性，或直接输入被控端的 Tailscale IP。保留 exp.5 的桌面端物理网卡直连和中继重连优化，沿用已安装的插件和节点数据。
- 更新前请结束活动会话。macOS 应用和插件使用开发证书签名，未经公证。Windows 包未签名。Android 构建号仍为 1200。iOS 和鸿蒙需自行签名。请用 SHA256SUMS.txt 校验下载文件。

## [v0.12.0-exp.5] - 2026-12-14

### English

OpenUU v0.12.0-exp.5 is an opt-in Beta. The stable channel remains on v0.11.0.

- **macOS and Windows** now offer **Network & Logs → Allow direct P2P over physical adapters**. The setting defaults to off. Save and restart OpenUU, including the Windows background service if enabled. If your VPN must carry all traffic, leave it off. STUN providers and remote peers may see your real public IP when it is on.
- **Native IPv4 connections** can try up to three physical addresses. OpenUU checks the STUN reply, reuses the same local IP and UDP port for QUIC, and falls back to system routing if probing or binding fails. If Cloudflare’s STUN name resolves to a Fake-IP, the option can query that name over Cloudflare DNS over HTTPS. Proxy and router settings stay unchanged. A forced tunnel or upstream NAT can still prevent direct connections.
- **Reconnecting after a relay-only session** prompts a fresh mapping check on the next idle controller dial. A listening host refreshes in place to keep existing sessions connected. If the selected adapter disappears, restart host mode when sessions have ended to select another one.
- The macOS Tailscale plugin and login fix from exp.4 are included. Installed plugins and node data are preserved. If an older Beta cannot download its plugin, update OpenUU first.
- End active sessions before updating. The macOS apps and plugins are development-signed and unnotarized. Windows packages are unsigned. Android retains build 1200. iOS and HarmonyOS require signing. Check downloads against SHA256SUMS.txt.

### 简体中文

OpenUU v0.12.0-exp.5 为自愿试用的 Beta 版，稳定通道仍为 v0.11.0。

- **macOS 和 Windows** 新增「网络与日志 → 允许 P2P 通过物理网卡直连」，默认关闭。保存后重启 OpenUU，Windows 如启用了后台服务也请一并重启。开启后，STUN 服务和对端可能看到真实公网 IP。需要所有流量经过 VPN 时请保持关闭。
- **原生 IPv4 连接**最多尝试三个物理网卡地址。OpenUU 校验 STUN 回包后，用同一个本地 IP 和 UDP 端口建立 QUIC 连接。探测或绑定失败时自动回到系统路由。开启后，若 Cloudflare 的 STUN 域名返回 Fake-IP，可通过 Cloudflare 加密 DNS 查询该域名。OpenUU 不修改代理或路由器设置。强制隧道或上游 NAT 仍可能阻止直连。
- **全程走中继的会话结束后**，空闲控制端下次连接会重新探测映射。正在监听的被控端会原地刷新网络信息，保留其他会话。若原网卡失效，请在会话结束后重启被控模式，重新选卡。
- 保留 exp.4 的 macOS Tailscale 独立插件和登录修复，已装插件和节点数据继续保留。旧版 Beta 如无法下载插件，请先更新 OpenUU。
- 更新前请结束活动会话。macOS 应用及插件使用开发证书签名，未经公证。Windows 包未签名。Android 构建号仍为 1200。iOS 和鸿蒙需自行签名。请用 SHA256SUMS.txt 校验下载文件。

## [v0.12.0-exp.4] - 2026-12-14

### English

OpenUU v0.12.0-exp.4 is an opt-in Beta. The stable channel remains on v0.11.0.

- **macOS Tailscale sign-in.** In Settings → Tailscale → Plugin, you can click **Sign in to Tailscale** while the plugin is still requesting its link. The browser opens once the app verifies the link. Leaving settings cancels a pending browser launch.
- If no link arrives within 15 seconds, **Retry** restarts the plugin. Invalid links are blocked. The app also reports browser launch failures. Network access to the official Tailscale service is still required.
- The plugin is identical to exp.3 on both Apple Silicon and Intel. Existing installations keep their plugin and node data. You do not need to update the system Tailscale client to use Plugin mode. Other platforms have no new Tailscale features in this build.
- End active sessions before updating. macOS apps and plugins are development-signed and unnotarized. Windows packages are unsigned. Android keeps build 1200. iOS and HarmonyOS require signing. Verify downloads with SHA256SUMS.txt.

### 简体中文

OpenUU v0.12.0-exp.4 为自愿试用的 Beta 版，稳定通道仍为 v0.11.0。

- **修复 macOS 独立插件等待登录时没有按钮的问题**。在「设置 → Tailscale → 独立插件」中，获取链接期间即可点「登录 Tailscale」。应用收到并验证链接后会打开浏览器，离开设置页会取消待执行的浏览器打开操作。
- 15 秒内未收到链接时，可点「重试」重新启动插件。应用会拦截未通过验证的链接，浏览器打开失败时也会显示提示。登录仍需能够访问 Tailscale 官方服务。
- Apple Silicon 和 Intel 插件均与 exp.3 完全一致。更新后保留已装插件和节点数据，无需升级系统 Tailscale 客户端即可使用独立插件。本次其他平台未新增 Tailscale 功能。
- 更新前请结束活动会话。macOS 应用和插件使用开发证书签名，未经公证。Windows 包未签名。Android 构建号仍为 1200。iOS 和鸿蒙需自行签名。请用 SHA256SUMS.txt 校验下载文件。

## [v0.12.0-exp.3] - 2026-12-14

### English

OpenUU v0.12.0-exp.3 is an opt-in Beta. The stable channel remains on v0.11.0.

- **Optional Tailscale for macOS.** LAN and Iroh remain the defaults. In Settings → Tailscale, select **System client** to reuse an existing login. Alternatively, choose **Download and install**, select **Plugin** and sign in on the official Tailscale site to add a separate node. No self-hosted server is required. For offline installation, select the matching `OpenUU-v0.12.0-exp.3-Tailscale-arm64` or `-x86_64` file in the app.
- Select a peer on the home screen or enter its tailnet IPv4 address or MagicDNS name. Enable OpenUU hosting on the remote Mac, allow UDP 39481 by default and use the usual OpenUU password. **Tailscale only** restricts new outbound sessions. LAN and Iroh listeners remain available on the host.
- The native core excludes shared addresses in 100.64.0.0/10 from public candidates. Other platforms, including mobile, do not include the Tailscale settings or plugin.
- Local tests covered control and video with two plugin processes. We retrieved an official login URL. An authenticated cross-network session on the official service and any improvement in direct connection rates remain unverified.
- End active sessions before updating. macOS apps and plugins are development-signed and unnotarized. Windows packages are unsigned. Android keeps build 1200. iOS and HarmonyOS require signing. Verify downloads with SHA256SUMS.txt.

### 简体中文

OpenUU v0.12.0-exp.3 为自愿试用的 Beta 版，稳定通道仍为 v0.11.0。

- **macOS 可选接入 Tailscale**。默认仍使用局域网和 Iroh。在「设置 → Tailscale」中选择「系统客户端」可复用本机登录状态。也可以点「下载并安装」，选择「独立插件」，在 Tailscale 官网登录并授权独立节点，无需自建服务器。离线安装时，在应用内选择对应架构的 `OpenUU-v0.12.0-exp.3-Tailscale-arm64` 或 `-x86_64` 文件。
- 在首页选择设备，或输入私网 IPv4 地址或 MagicDNS 名称。被控 Mac 需开启 OpenUU 被控服务，放行默认 UDP 端口 39481，连接时使用原有 OpenUU 访问密码。「仅用 Tailscale」只限制新建的出站远控连接，被控端仍保留局域网和 Iroh 监听。
- 原生核心会从公网候选地址中排除 100.64.0.0/10 共享地址段。移动端等其他平台暂未提供 Tailscale 设置和插件。
- 本地双插件进程已验证控制和视频传输，也已取得官方登录链接。尚未通过官方账号完成跨网实测，无法确认直连成功率是否提升。
- 更新前请结束活动会话。macOS 应用和插件使用开发证书签名，未经公证。Windows 包未签名。Android 构建号仍为 1200。iOS 和鸿蒙需自行签名。请用 SHA256SUMS.txt 校验下载文件。

## [v0.12.0-exp.2] - 2026-12-14

### English

OpenUU v0.12.0-exp.2 is an opt-in Beta. The stable channel remains on v0.11.0.

- Select **Locked Original** in a native client to keep the Original resolution when bandwidth falls or a session switches between relay and P2P. The host adjusts frame rate and bitrate. The long edge is capped at 2560 pixels, subject to the source and device limits. Both peers need this update. Choose Original or Auto to return to adaptive resolution.
- Original quality can probe for more bandwidth using actual video. Locked Original can resume probing even at one frame per second when delivery feedback is steady. macOS also reduces redundant keyframes and fixes a crash during audio teardown.
- If STUN nodes report conflicting public IPs, the native core uses the remaining probe time to look for two matching IP and port observations.
- **Known limits.** On a congested mobile relay we observed 2560×1440 at about 1 fps. Compression artifacts, failed direct connections and reconnect timeouts are still possible. The standalone web client keeps its existing quality presets.
- End active sessions before installing. Android keeps build 1200. macOS packages are development-signed and unnotarized. Windows Beta packages may be unsigned. iOS and HarmonyOS require signing. Verify downloads with SHA256SUMS.txt.

### 简体中文

OpenUU v0.12.0-exp.2 为自愿安装的 Beta 测试版。正式通道仍为 v0.11.0。

- 原生客户端新增**锁原画**。带宽下降或中继与 P2P 互相切换时，被控端维持原画档分辨率，调整帧率和码率。长边最高 2560 像素，实际尺寸受源画面和设备限制。两端均需更新。选择「原画」或「自动」可恢复自适应分辨率。
- 「原画」可通过实际视频逐步探测可用带宽。「锁原画」降到每秒 1 帧后，收到持续稳定的回执仍可重新提速。macOS 减少了重复关键帧，并修复了回收音频资源时可能发生的崩溃。
- 如果不同 STUN 节点返回的公网 IP 不一致，原生核心会在剩余探测时间内优先选择两个节点都确认的相同公网 IP 和端口。
- **已知限制。** 在拥堵的移动网络中继上，实测曾出现 2560×1440、每秒约 1 帧。仍可能出现压缩失真、直连失败及重连超时。独立网页端保留原有画质选项。
- 安装前请结束远控会话。Android 沿用构建号 1200。macOS 使用开发签名，未经公证。Windows 测试包可能未签名。iOS 与鸿蒙安装前需要签名。可使用 SHA256SUMS.txt 校验下载文件。

## [v0.12.0-exp.1] - 2026-12-14

### English

OpenUU v0.12.0-exp.1 is an opt-in Beta. The stable channel remains on v0.11.0.

- Native controllers keep trying P2P while the session uses a relay. When a direct path becomes available, the existing session switches automatically. The first extra attempt starts after 8 seconds. Later waits increase to 30 seconds between attempts. Network restrictions can still keep a session on the relay.
- Android shows a spinner in the lower left during optimization. A green success message or a red timeout message appears for 3 seconds. The indicator times out after 60 seconds, but retries continue and a later success is still shown.
- Native clients and the standalone web client now include the OpenUU STUN service alongside five other providers. Native clients also refresh stale UDP mappings before reusing an idle connection.
- macOS sends a smaller app list on slow links. Original quality can recover detail after video stalls and limits repeated resolution changes on a quiet desktop. Actual quality depends on the route and available bandwidth.
- End active sessions before installing. Android uses build 1200. macOS builds are development-signed and unnotarized. Windows Beta packages may be unsigned. iOS and HarmonyOS need signing. The web client is a standalone ZIP. Verify files with SHA256SUMS.txt.

### 简体中文

OpenUU v0.12.0-exp.1 为自愿安装的 Beta 测试版。正式通道仍为 v0.11.0。

- 原生控制端在中继期间持续尝试 P2P。直连可用后，原会话自动切换，无需重新连接。首次额外探测在 8 秒后启动，后续等待间隔逐步增加到 30 秒。网络条件受限时可能始终使用中继。
- Android 在左下角显示「线路优化中」和转圈动画。成功后绿色提示显示 3 秒。等待 60 秒仍未直连，红色提示显示 3 秒。后台继续重试，稍后切换成功仍会提示。
- 原生客户端和独立网页端将 OpenUU 自建 STUN 与另外五家服务一起探测。原生控制端复用空闲连接前还会检查并刷新过期的 UDP 映射。
- macOS 在慢速线路上缩小应用列表的传输量。「原画」模式在视频积压缓解后逐步恢复细节，减少静态桌面反复切换分辨率。实际画质取决于线路和可用带宽。
- 安装前请结束远控会话。Android 构建号为 1200。macOS 使用开发证书签名，未公证。Windows 测试包可能未签名。iOS 和鸿蒙需要自行签名。网页端提供独立 ZIP。请对照 SHA256SUMS.txt 核验文件。

## [v0.11.1-exp.4] - 2026-12-14

### English

This opt-in Beta improves video recovery after reconnecting and when mobile bandwidth changes. The stable channel stays on v0.11.0.

- On public P2P connections, native hosts monitor frame delivery and queued data. They reduce video load when frames back up and remove temporary limits as the connection recovers.
- On relay connections, native clients report when each frame finishes arriving. This helps the host distinguish a slow return path from a growing video queue. macOS restores detail sooner in Original mode. Actual resolution still depends on the route and available bandwidth.
- Android handles early frames during reconnects and keeps checking the decoder for output when input pauses. Update both ends to use the new feedback. Older clients can still connect.
- In three local 5 Mbps relay simulations with variable return delay, Original mode reached 1600 × 900 in about 17 seconds. Severe drops can still cause pauses. At 300 kbps under continuous load, the 95th percentile of frame delivery time rose from 171 to 255 ms. Mobile results vary.
- End active sessions before installing. Android keeps build number 1101. Check for exp.4 in the app. The macOS packages are development-signed and unnotarized. iOS and HarmonyOS require signing. The web client is a standalone ZIP. Verify downloads against SHA256SUMS.txt.

### 简体中文

本次 Beta 供自愿安装，重点改善重连和移动网络带宽变化时的视频恢复。正式版仍为 v0.11.0。

- 公网 P2P 直连时，原生被控端跟踪收帧进度和待发送数据。画面积压时降低视频负载，连接恢复后解除临时限制。
- 中继连接时，原生控制端回报每帧收齐的时间，帮助被控端区分回程缓慢和视频排队。macOS「原画」模式会更快恢复细节，实际分辨率仍取决于线路和可用带宽。
- Android 优化了重连时提前到达的视频帧处理，输入暂停时也会继续取出已解码的画面。建议两端一起更新以启用新反馈，旧版仍可连接。
- 三轮本地 5 Mbps 中继模拟中，回程延迟波动时，「原画」模式约 17 秒达到 1600 × 900。带宽骤降时仍可能停顿。持续满载的 300 kbps 场景中，收帧耗时的第 95 百分位从 171 毫秒升至 255 毫秒。移动网络实测表现因线路而异。
- 请在远控会话结束后安装。Android 沿用构建号 1101，可在应用内确认 exp.4。macOS 使用开发证书签名，未公证。iOS 和鸿蒙安装包需要自行签名。网页端提供独立 ZIP。请对照 SHA256SUMS.txt 核验下载文件。

## [v0.11.1-exp.3] - 2026-12-13

### English

This opt-in Beta improves picture quality when a relay connection recovers. The stable channel stays on v0.11.0.

- Native hosts use recent frame acknowledgements to detect spare bandwidth even when video frames are small or uneven. They try a higher bitrate before increasing resolution and still pause new video if frames start backing up.
- On macOS, Original quality gives each HD frame more detail by using the available bitrate and reducing frame rate when needed. The actual resolution still depends on the connection. For Android controlling a Mac, update the Mac first. The exp.2 Android client already supports frame acknowledgements.
- A sudden bandwidth drop on a long-delay route can still cause visible pauses. In three local relay simulations with 72 ms of added round-trip delay, video budgets returned to at least 720p within 8–9.4 seconds after the limit returned from 300 kbps to 5 Mbps. Live mobile results can vary.
- End active sessions before installing. Android retains build number 1101. Check for exp.3 in the app after installing the APK. The macOS builds are development-signed and unnotarized. iOS and HarmonyOS require signing. The web client is a standalone ZIP. Verify downloads against SHA256SUMS.txt.

### 简体中文

本次为自愿安装的 Beta 测试版，重点改善中转带宽恢复后的画面清晰度。稳定通道仍为 v0.11.0。

- 原生被控端根据近期收帧确认判断带宽余量，小帧或帧大小不均时也能尝试提速。先提高码率，再提高分辨率，出现视频积压时仍会暂停追加视频。
- macOS 的「原画」模式优先给高清画面分配可用码率，必要时适当降低帧率，保留更多单帧细节。实际分辨率仍取决于网络。用安卓控制 Mac 时建议优先更新 Mac，安卓 exp.2 已支持逐帧确认。
- 高延迟链路突然降速时仍可能明显卡顿。三轮本地中转模拟中，额外往返延迟为 72 毫秒，限速从 300 kbps 恢复到 5 Mbps 后，视频预算在 8–9.4 秒内回到至少 720p。移动网络的实际表现会有差异。
- 请在远控会话结束后安装。Android 沿用构建号 1101，手动安装 APK 后可在应用内确认 exp.3。macOS 使用开发证书签名，未公证。iOS 和鸿蒙安装包需要自行签名。网页端提供独立 ZIP。请对照 SHA256SUMS.txt 核验下载文件。

## [v0.11.1-exp.2] - 2026-12-13

### English

This opt-in Beta focuses on video lag after reconnecting or losing bandwidth on a relay. The stable channel stays on v0.11.0.

- Native clients acknowledge completed frames. When acknowledgements fall behind, the host pauses new video, lowers resolution, frame rate and bitrate, and requests a fresh keyframe if needed. Relay limits clear on a direct connection.
- macOS isolates capture and encoder callbacks across sessions. Android recovers from decoder input loss and can retry a stalled connection to a recently used relay peer.
- Update both ends for frame-level feedback. Older clients can still connect. On a very weak or jittery link, video may fall to 480 × 270 at 6 fps on a 16∶9 stream and take time to sharpen again.
- Finish active sessions before installing. Android retains build number 1101. Check for exp.2 in the app after manually installing the APK. The macOS builds are development-signed and unnotarized. iOS and HarmonyOS require signing. The web client is a standalone ZIP. Verify downloads against SHA256SUMS.txt.

### 简体中文

本次为自愿安装的 Beta 测试版，重点减少中转重连和带宽突然下降时的视频积压。稳定通道仍为 v0.11.0。

- 原生主控端会确认完整收帧。确认滞后时，被控端暂停追加视频，动态降低分辨率、帧率和码率，必要时请求新的关键帧。切回直连后解除中转限制。
- macOS 隔离新旧会话的采集和编码回调。Android 改进解码器丢帧恢复，近期连接过的中转设备在建连停滞时可自动重试一次。
- 建议两端一起升级以启用逐帧反馈，旧版仍可连接。网络很弱或抖动较大时，16∶9 画面可能降至 480 × 270、6 帧每秒，网络恢复后清晰度回升需要一定时间。
- 请在远控会话结束后安装。Android 沿用构建号 1101，手动安装 APK 后可在应用内确认 exp.2。macOS 使用开发证书签名，未公证。iOS 和鸿蒙安装包需要自行签名。网页端提供独立 ZIP。请对照 SHA256SUMS.txt 核验下载文件。

## [v0.11.1-exp.1] - 2026-12-13

### English

This is an opt-in Beta. The stable channel stays on v0.11.0. Finish any active remote session before installing.

- On relay connections, the host adjusts video resolution, frame rate and bitrate using delivery feedback, queue pressure and round-trip time. The settings you choose remain upper limits. Switching to a direct path removes the relay limits.
- Native and web clients probe STUN servers in parallel and prefer responsive endpoints. Bilibili, Cloudflare, Metered, Douyu and sipgate replace the previous list. The clients no longer query Xiaomi or QQ.
- The browser can receive media over the relay while establishing WebRTC. If either data channel closes, the session can return to the relay.
- Hosts still accept v0.11.0 clients without delivery feedback. For the full adaptive behavior, update both ends. The web client is included as a standalone ZIP. The hosted site and servers are unchanged.
- The macOS builds are development-signed and have not been notarized. The iOS and HarmonyOS packages require signing. Verify downloads against SHA256SUMS.txt.

### 简体中文

本次为自愿安装的 Beta 测试版，稳定通道保留 v0.11.0。请在远控会话结束后安装。

- 中转时，被控端根据视频到达速率、队列积压和往返延迟动态调整分辨率、帧率与码率。用户设置仍作为上限，切回直连后解除中转限制。
- 原生端和网页端并行探测 STUN 节点，优先选用响应快的可用节点。候选包括哔哩哔哩、Cloudflare、Metered、斗鱼和 sipgate，已移除小米和 QQ。
- 网页端在建立 WebRTC 直连期间可继续通过中转接收音视频。控制或媒体通道关闭时，原会话可切回中转。
- 新版被控端兼容不发送视频速率反馈的 v0.11.0 主控端。建议两端均升级以获得完整的自适应效果。新版网页端以独立 ZIP 提供，线上网站和服务保持不变。
- macOS 两种架构均使用开发证书签名，未公证。iOS 和鸿蒙安装包需要自行签名。下载后请对照 SHA256SUMS.txt 核验。

## [v0.11.0] - 2026-12-11

### English

#### 🟣 Native HarmonyOS NEXT Universal Controller (PC / Tablet / Phone)
- **Universal Native Client (`apps/ohos/`)**:
  - Shipped a full native HarmonyOS NEXT controller (`arm64`, ArkTS + ArkUI + N-API C++ + Rust `openuu-core` + `OH_VideoDecoder` hardware H.264/HEVC decoding) running across **HarmonyOS PC (`2in1`)**, **Tablet (`tablet`)**, and **Phone (`phone`)** to control macOS, Windows, and Linux hosts.
- **HarmonyOS PC Multi-Window Workbench (`RemoteWindowAbility.ets`, `RemoteWindowPage.ets`)**:
  - Independent borderless remote app windows, frosted macOS-style HUD capsule bar, dynamic composited taskbar icons with unread badge dots, automatic secondary/child window synchronization, and direct remote-to-local file drag-out.
- **HarmonyOS Tablet & Phone Adaptive Workbench (`Index.ets`, `RemoteSurfaceCanvas.ets`)**:
  - Adaptive touch canvas, two-finger right-click and scroll gestures, direct soft-keyboard IME text passthrough, and a built-in `F1–F12` / navigation soft-key bar.
- **3-Option Website Install & One-Click AI Self-Sign Prompt (`deploy/cloudflare-worker/public/`)**:
  - Redesigned the 10-language landing page with Huawei AppGallery Open Beta one-tap enrollment, QR code scan, and unsigned `OpenUU-v0.11.0-HarmonyOS-unsigned-arm64.hap` (standard permissions only, zero restricted ACLs) paired with a copyable AI prompt for automated Huawei Developer debug-certificate self-signing.

#### 💤 Fix macOS Display Sleep Breaking Remote Desktop Connection (#47)
- **Two-Tier Host Power Assertions & Idle Screen-Off Support (`PowerAssertion.swift`, `OpenUUApp.swift`)**:
  - While Host Mode is listening with no active remote session, OpenUU now holds `PreventUserIdleSystemSleep` (built-in `caffeinate -i`) so the Mac stays online without keeping its physical screen awake 24/7; `PreventUserIdleDisplaySleep` (`caffeinate -d`) is acquired strictly during active authenticated sessions when "Prevent display sleep" is enabled and released immediately on disconnect.
- **Automatic Physical Display Wake & `ScreenCaptureKit` Stream Recovery (`MultiWindowCaptureManager.swift`, `ScreenCaptureEngine.swift`, `InputInjector.swift`)**:
  - Automatically wakes a sleeping physical display via `IOPMAssertionDeclareUserActivity(..., kIOPMUserActiveLocal, ...)` (preserving the #36 visible-screen security boundary) and waits for framebuffer readiness whenever a client connects, requests Full Desktop or window capture, or sends remote mouse/keyboard input.
  - Added `SCStreamDelegate` error monitoring, `NSWorkspace.screensDidSleepNotification` / `screensDidWakeNotification` handling, and automatic post-wake `SCStream` & IDR keyframe recovery.

#### 🚀 10 Mbps Relay Bandwidth, QUIC Window & Cross-Platform 1080p/30fps Quality Upgrade
- **Higher Relay Headroom & Tuned QUIC Flow Control (`wan.rs`, `iroh-relay.toml`, `docker-compose.tunnel.yml`)**:
  - Raised public fallback relay per-client throughput from `1.5 Mbps` to **`10 Mbps` steady (`2 MiB` keyframe burst)** and tuned QUIC flow-control windows (`384 KB` send / `512 KB` stream / `1.5 MB` connection) to sustain 1080p/2K streams up to ~240ms RTT without TCP-over-TCP bufferbloat.
- **Synchronized 1080p @ 30fps Adaptive Relay Budgets (`ScreenCaptureEngine.swift/.cs`, `video_encoder.rs`, `OpenUUBridge.swift`, `OpenUUModels.kt`)**:
  - Upgraded macOS, Windows, and Linux host encoders plus iOS and Android adaptive stream presets over `wan_relay` up to **`1920px` (1080p) @ `30fps`** (host relay bitrate cap raised from `4.9 Mbps` to `9.5 Mbps`; mobile default relay target raised to `1920px / 30fps / 4.5 Mbps`).

#### 🐧 Fix Linux GTK4 Keyboard Input Swallowed by IME & Add Live "Raw Keys" Mode (#49)
- **Explicit `KeyInputRouter` + `GtkIMMulticontext` Priority Routing (`key_router.rs`, `proxy_window.rs`, `keycode.rs`, `live_e2e.rs`)**:
  - Removed `EventControllerKey::set_im_context(Some(&im_ctx))` — which caused GTK4 (`GtkIMContextSimple` / Wayland `text-input-v3`) to consume single-character ASCII keystrokes before `key-pressed` while `connect_commit` discarded 1-char ASCII commits — and replaced it with a re-entrancy-safe `KeyInputRouter` that orchestrates `im_ctx.filter_keypress` explicitly.
  - Forwarded **all** non-control `GtkIMContext` commits (including single-character printable ASCII, spaces, dead-key accents, Compose sequences, emoji, and CJK text) via `TextCommitEvent`, with automatic hardware `KeyEvent` fallback whenever an IM backend leaves a printable key unconsumed (zero dropped characters, zero duplicates).
  - Outside active IME preedit, routed modifier shortcuts (`Ctrl` / `Alt` / `Super`, preserving `Ctrl -> ⌘ Command` on macOS Hosts and preventing GTK from hijacking `Ctrl+Shift+U`) and non-text control / navigation / function keys (`Enter`, `KP_Enter`, `Tab`, `Backspace`, `Delete`, `Esc`, `Arrows`, `Home/End/PageUp/PageDown`, `F1..F19`) directly as hardware `KeyEvent`s with accurate `is_repeat` tracking; inside active CJK preedit (`connect_preedit_*`), kept `1..9`, `Space`, `Backspace`, `Enter`, `Esc`, and `Arrows` isolated to local candidate selection.
  - Eliminated orphan `KeyUp` events after IME-consumed keystrokes by emitting remote `is_down = false` strictly for tracked physical `KeyDown` presses, preserved `Shift`-tap Chinese/English toggling in `Fcitx5` / `IBus` without emitting standalone modifier keycodes, wired Wayland/X11 `im_ctx.focus_in()` / `reset()` / `focus_out()` and click-following `set_cursor_location(...)` candidate positioning, and flushed new local clipboard content right before `Ctrl+V` / `⌘V`.
- **Live "Raw Keys" Hardware Keycode Mode & Locked Cargo Build Sync (`proxy_window.rs`, `models.rs`, `main_window.rs`, `bump-version.sh`, `Cargo.lock`)**:
  - Added a **"Raw Keys"** (`直通键盘`) toggle in the `ProxyWindow` headerbar, a persistent **Keyboard Input** setting in Preferences, and `OPENUU_KEYBOARD_MODE=raw|ime` (`OPENUU_KEYBOARD_NO_IME=1`) environment overrides for pure `evdev -> CGKeyCode` pass-through (driving the remote OS's own IME or holding `WASD` in games).
  - Synced local workspace package versions inside `Cargo.lock` and `crates/openuu-linux/Cargo.lock` in `bump-version.sh` so `cargo build --locked` succeeds out of the box on tagged releases.

#### 📌 Fix Windows App-Bar Scrollbar & Resizable Drawer Snap-Back + Lift Android 32-App Limit (#39)
- **Persistent `ScrollViewer` & Signature-Diffed Panel Updates on Windows (`MainWindow.xaml.cs`, `RemotePeerSession.cs`)**:
  - Reused per-session quick-control cards (`ActiveSessionQuickCardRefs`) and their horizontal app `ScrollViewer` instances across background RTT/presence heartbeats (`SyncAllFromState`), updating link badges, open-window counts, and audio controls in place instead of recreating `ScrollViewer` every second — eliminating the bug where dragging the horizontal app scrollbar snapped back to the left edge or lost mouse capture.
  - Added signature-gated / in-place updates for the LAN discovery strip, recent devices strip, Device Book cards, and multi-host app drawer, plus Base64-keyed composited icon caching in `RemotePeerSession`.
- **Resizable Bottom App Drawer Height Persistence (`MainWindow.xaml`, `MainWindow.xaml.cs`)**:
  - Wired `DragStarted`, `DragDelta`, `DragCompleted`, and `MouseDoubleClick` on `DrawerGridSplitter` (`PageDeviceList`) so dragging the bottom app-drawer splitter saves `DrawerContentRow.ActualHeight` back into `AppState.DrawerHeight` (with collapse snapping below `56px`, double-click reset to `215px`, `MinHeight="80"` top-grid protection, and suppression of periodic height overwrites while dragging).
- **Full Installed Launcher App Discovery on Android Enhanced Multi-Window Host (`OpenUUPrivServer.kt`, `PrivDaemonClient.kt`)**:
  - Removed the `.take(32)` truncation cap in `OpenUUPrivServer.enumerateAllUsersAppsJson()`, sorting open-window apps, priority apps, and user-installed apps (including Dual-App / Clone profiles) case-insensitively by display name so all launchable phone apps are listed, bumped `SERVER_VERSION` to `711` for automatic background daemon hot-upgrade, and aligned the loopback event frame limit to `16 MiB`.

#### 🪟 Fix Windows Client Capsule Bar Drag Triggering Repeated Window Resizes on macOS Host
- **Capsule Bar Event Isolation & Pure-Move Physical Positioning (`ProxyWindow.xaml`, `ProxyWindow.xaml.cs`)**:
  - Moved `HoverTitlebarPill` out of `InteractiveSurface` into a sibling layer inside `RootContainer` and switched both the in-window hover capsule and the detached top capsule to physical-cursor-delta `SetWindowPos(..., SWP_NOSIZE)` dragging (with automatic Per-Monitor V2 DPI boundary re-anchoring and physical left-button self-healing). This eliminates the bug where exiting `DragMove()` bubbled `MouseLeftButtonDown` into `InteractiveSurface` after the pill collapsed, leaving `_isLeftMouseDown` stuck and streaming `leftMouseDragged` onto the macOS window titlebar (which repeatedly triggered macOS Sequoia edge Window Tiling).
  - Distinguished user border resizes (`WM_SYSCOMMAND` `SC_SIZE` / `WM_SIZING`) from pure window moves (`SC_MOVE` / capsule drags) and preserved `_isApplyingProgrammaticSize` suppression across WPF's asynchronous `DispatcherPriority.Render` layout `SizeChanged` pass so programmatic `WorkArea` / aspect-ratio adjustments never bounce `SendResizeWindow` requests back and forth with the macOS Host.

#### ⌨️ Fix Stuck `Command` / `Ctrl` Modifier After Shortcuts (`⌘A`, `⌘C`, `⌘V`) & Typing Into Selected Text
- **macOS Host Modifier State Machine & Isolated `CGEventSource(.privateState)` (`InputInjector.swift`)**:
  - Switched synthetic mouse, keyboard, and Unicode IME `CGEvent` construction to a dedicated `CGEventSource(stateID: .privateState)` so injected events never inherit stale `.hidSystemState` modifier flags while preserving intrinsic navigation/arrow flags (`.maskNumericPad`, `.maskSecondaryFn`).
  - Added explicit `.flagsChanged` press/release transitions (`transitionInjectedModifiers` / `releaseAllInjectedModifiers`) around modified key presses and modified mouse clicks (`⌘+Click`, `⇧+Click`), releasing `Command` / `Control` / `Option` / `Shift` back to `flags = []` immediately on `keyUp` (preserving `⌘` only across `⌘Tab` App Switcher chords until `⌘` is released).
  - Forced `releaseAllInjectedModifiers()` and explicit empty modifier flags (`down.flags = []`, `up.flags = []`) before every `text_commit` Unicode injection — fixing the bug where typing text or digits (`1`/`2`/`3`) right after `⌘A` (Select All) failed to replace the selected text or accidentally switched browser tabs (`⌘1`/`⌘2`/`⌘3`).
- **Reliable Shortcut `keyUp` Tracking Across macOS, Windows, Linux, iPadOS & Android Clients (`ProxyWindowController.swift`, `FullDesktopSystemShortcutTap.swift`, `ProxyWindow.xaml.cs`, `proxy_window.rs`, `RemoteWorkspaceViews.swift`, `RemoteWorkspaceView.kt`)**:
  - Fixed macOS `ProxyInteractiveView` dropping `⌘+Key` `keyUp` events (both when AppKit swallows `.keyUp` while `⌘` is held and when `⌘`/`⌃` is lifted a few milliseconds before the letter key) by installing a local `.keyUp` monitor, replaying exact `keyDown` modifier bitmasks on `keyUp`, flushing `⌘`-chord keys on `flagsChanged`, and releasing all held keys on window focus loss or close.
  - Applied the same exact-modifier `keyDown` → `keyUp` tracking and focus-loss auto-release across Windows (`ProxyWindow`), Linux GTK4 (`proxy_window.rs`, using `gtk4::EventControllerFocus`), iPadOS (`DirectRemoteIMETextField`, also disabling local `UITextField` `selectAll:`/`copy:`/`paste:` hijacking), and Android physical-keyboard (`DirectRemoteImeEditText`) clients.

#### 🌐 Web Client Stateful Keyboard Controller, Self-Healing IME & Fractional-DPI Coordinate Precision
- **Unified `createRemoteKeyboardController` & IME Self-Healing (`deploy/cloudflare-worker/public/web/keymap.js`, `app.js`, `popup.html`, `styles.css`)**:
  - Prevented standalone modifier keystrokes (`Ctrl` / `Alt` / `Meta` from `Alt+Tab`, `Win+Space`, `Ctrl+T`) from latching remote modifiers, replayed exact `is_down: true` modifier masks on `is_down: false`, auto-synthesized `keyUp` for macOS `⌘+Key` chords, and added full CJK IME proxy `<textarea>` support inside Document Picture-in-Picture windows.
  - Added self-healing `isComposing` recovery across `blur`, fresh canvas focus, explicit non-composing `input`, and clean physical `keydown` events, plus viewport-clamped IME candidate-bar positioning.
- **Exact Per-Frame Logical Dimensions for 125% / 150% DPI Hosts (`deploy/cloudflare-worker/public/web/media.js`, `app.js`, `popup.html`, `test/ime-input.test.mjs`)**:
  - Extracted exact per-frame logical dimensions (`reportedWidth / 2`, `reportedHeight / 2`) directly from the 23-byte OpenUU `VideoFrame` header across main workbench, pop-out, and PiP windows so pointer coordinates map accurately even when dynamic stream quality scales a 125%/150% DPI Host frame.

### 简体中文

#### 🟣 原生鸿蒙 HarmonyOS NEXT 三端通用控制端首发（PC / 平板 / 手机）
- **三端通用原生客户端（`apps/ohos/`）**：
  - 正式推出原生 HarmonyOS NEXT 控制端（`arm64`，基于 ArkTS + ArkUI + N-API C++ + Rust `openuu-core` + `OH_VideoDecoder` 硬件 H.264/HEVC 解码），一套应用全面适配**鸿蒙 PC（`2in1`）**、**鸿蒙平板（`tablet`）**与**鸿蒙手机（`phone`）**，支持远程操控 macOS、Windows 与 Linux 主机。
- **鸿蒙 PC 独立多窗口工作台（`RemoteWindowAbility.ets`, `RemoteWindowPage.ets`）**：
  - 支持独立无边框远端应用窗口、毛玻璃极简悬浮胶囊条、动态合成任务栏应用图标与未读红点角标、子窗口自动联动以及将远端文件直接拖出到本地桌面。
- **鸿蒙平板与手机自适应触控工作台（`Index.ets`, `RemoteSurfaceCanvas.ets`）**：
  - 支持自适应缩放触控画布、双指右键与滚轮滚动手势、软键盘输入法直传上屏以及内置 `F1–F12` / 方向导航虚拟功能键盘。
- **官网 10 语言三种安装方案与 AI 一键自签提示词（`deploy/cloudflare-worker/public/`）**：
  - 官网全新上线鸿蒙专区，提供华为应用市场公开测试一键加入、手机/平板扫码安装，以及未签名包 `OpenUU-v0.11.0-HarmonyOS-unsigned-arm64.hap`（仅申请普通系统权限、无受限 ACL）配合**一键复制 AI 自签名 Prompt** 供开发者免费调试证书快速自签。

#### 💤 修复 macOS 笔记本自动熄屏后无法远控显示桌面的问题 (#47)
- **双层按需电源断言与空闲自动熄屏（`PowerAssertion.swift`, `OpenUUApp.swift`）**：
  - 开启被控端但无活跃连接时，仅持有 `PreventUserIdleSystemSleep`（等价于内置 `caffeinate -i`），保持主机在线可连的同时允许笔记本物理屏幕正常自动熄屏省电；仅在远控会话建立期间按「共享期间阻止被控端息屏」设置持有 `PreventUserIdleDisplaySleep`，断开连接即刻释放。
- **连入自动点亮物理屏幕与 `ScreenCaptureKit` 唤醒自愈（`MultiWindowCaptureManager.swift`, `ScreenCaptureEngine.swift`, `InputInjector.swift`）**：
  - 客户端连入、请求整屏桌面/应用窗口采集或注入键鼠输入时，若检测到主显示器处于休眠状态，自动调用 `IOPMAssertionDeclareUserActivity(..., kIOPMUserActiveLocal, ...)` 点亮物理屏幕并等待帧缓冲就绪（严格遵守 `#36` 远控可见安全边界）。
  - 补齐 `SCStreamDelegate` 流中断监听与 `screensDidSleep` / `screensDidWake` 系统通知联动，屏幕睡眠期间保护已打开远控窗口不被误清理，唤醒后自动重建或刷新桌面/窗口流并重发 IDR 关键帧。

#### 🚀 公网中继（10 Mbps Relay）带宽、QUIC 窗口与全平台 1080p/30fps 画质全面提速
- **中继限速提升至 10 Mbps 与 QUIC 流控调优（`wan.rs`, `iroh-relay.toml`, `docker-compose.tunnel.yml`）**：
  - 公共兜底中继单客户端速率上限由 `1.5 Mbps` 提升至 **`10 Mbps`（关键帧突发 `2 MiB`）**，同步将 QUIC 收发流控窗口扩容至 `384 KB` 发送 / `512 KB` 单流 / `1.5 MB` 连接，兼顾 1080p/2K 高清吞吐与低延迟防缓冲膨胀。
- **全平台中继自适应档位同步升级至 1080p @ 30fps（`ScreenCaptureEngine.swift/.cs`, `video_encoder.rs`, `OpenUUBridge.swift`, `OpenUUModels.kt`）**：
  - macOS、Windows、Linux 被控端编码器及 iOS、Android 移动端在中继模式下的默认自适应画质上限统一提升至 **`1920px`（1080p）@ `30fps`**（桌面被控端中继码率上限由 `4.9 Mbps` 提升至 `9.5 Mbps`，iOS/Android 默认自适应中继目标码率提升至 `4.5 Mbps`）。

#### 🐧 修复 Linux GTK4 客户端物理键盘输入被 IME 拦截失效问题，并新增「直通键盘」实时切换 (#49)
- **`KeyInputRouter` + `GtkIMMulticontext` 显式优先级路由与状态机（`key_router.rs`, `proxy_window.rs`, `keycode.rs`, `live_e2e.rs`）**：
  - 移除原先 `EventControllerKey::set_im_context(Some(&im_ctx))` 的黑盒自动绑定（此前 GTK4 `GtkIMContextSimple` / Wayland `text-input-v3` 会在触发 `key-pressed` 前提前消费所有单字符英文/数字按键，而 `connect_commit` 又过滤丢弃了单字符 ASCII，导致普通物理键盘打字失效），改用无重入借用冲突的 `KeyInputRouter` 显式编排按键分流。
  - 放开所有非控制字符的 `GtkIMContext` 提交（完整保留单字符英文/数字/空格/标点、欧洲死键重音、Compose 序列、Emoji 与中文词组）并通过 `TextCommitEvent` 上屏；若特定精简环境下输入法未消费该按键，则自动无损回退至物理 `KeyEvent`（既不漏字也不重字）。
  - 非组词状态下，带 `Ctrl` / `Alt` / `Super` 的快捷键（含控制 macOS 时的 `Ctrl -> ⌘ Command` 映射，并彻底避免 `Ctrl+Shift+U` 被 GTK 十六进制输入模式劫持）及非文本控制键（`Enter`, `KP_Enter`, `Tab`, `Backspace`, `Delete`, `Esc`, 方向键, `Home/End/PageUp/PageDown`, `F1..F19`）直接发送物理 `KeyEvent` 并准确标记长按连发 `is_repeat`；处于中文拼音组词预编辑（`is_preediting`）期间，`1..9`、`Space`、`Backspace`、`Enter`、`Esc` 与方向键严格交由本地输入法选词与改拼音，绝不穿透误删或误提交远端内容。
  - 彻底根除输入法消费按键后的孤立 `KeyUp`（仅对已在 `active_keys` 登记的物理按下按键配对发送抬起事件并回放按下时的修饰位）；保留 Fcitx5 / IBus 单按 `Shift` 切换中英文能力且不向远端乱发孤立修饰键；补齐 Wayland/X11 `im_ctx.focus_in()` / `reset()` / `focus_out()` 焦点同步、候选框跟随鼠标点击位置（`set_cursor_location`）以及 `Ctrl+V` / `⌘V` 粘贴前即时剪贴板刷新。
- **远控窗口顶栏「直通键盘」实时切换与 `--locked` 锁文件同步（`proxy_window.rs`, `models.rs`, `main_window.rs`, `bump-version.sh`, `Cargo.lock`）**：
  - 在远控窗口顶栏新增 **「直通键盘」**（`Raw Keys`）一键切换按钮、在主界面「设置」中新增 **「远控键盘模式」** 持久化选项，并兼容 `OPENUU_KEYBOARD_MODE=raw|ime`（及 `OPENUU_KEYBOARD_NO_IME=1`）环境变量，开启后绕过本地输入法直通物理扫描码（适配直接使用远端系统原生输入法或游戏长按 `WASD`）。
  - 在 `bump-version.sh` 中同步更新 `Cargo.lock` 与 `crates/openuu-linux/Cargo.lock` 内的本地 workspace 包版本标签，确保源码标签下执行 `cargo build --locked` 开箱即过。

#### 📌 修复 Windows 应用栏滚动条与底部工作区抽屉自动弹回问题，并放开 Android 被控端 32 个应用数量上限 (#39)
- **Windows 客户端 `ScrollViewer` 实例复用与按需增量刷新（`MainWindow.xaml.cs`, `RemotePeerSession.cs`）**：
  - 按会话 ID 持久复用首页「当前并行操控中的设备」卡片及其横向应用列表 `ScrollViewer`（`ActiveSessionQuickCardRefs`），链路延迟（如 `13ms`）、打开窗口数与音频开关在后台心跳刷新时改为原地更新控件属性，仅当应用列表实际变化时才刷新应用按钮，彻底解决向右拖动应用栏滚动条约 1 秒后自动吸附弹回最左端及丢失鼠标拖拽捕获的问题。
  - 同步为局域网发现条、最近设备条、设备列表卡片与底部并行工作区应用网格补充内容签名比对与原地更新，并在 `RemotePeerSession` 中按图标内容缓存合成 `ImageSource`，避免重复解码 PNG。
- **设备列表底部「并行窗口工作区」分隔条高度实时写回与防覆盖（`MainWindow.xaml`, `MainWindow.xaml.cs`）**：
  - 为 `DrawerGridSplitter` 绑定 `DragStarted` / `DragDelta` / `DragCompleted` / `MouseDoubleClick` 事件：拖拽期间禁止定时状态同步覆盖行高，松手后将抽屉实际高度写回 `AppState.DrawerHeight` 并持久化（向下拖至 `≤56px` 自动折叠收起、双击分隔条恢复默认 `215px`），同时为上方设备区增加 `MinHeight="80"` 防止分隔条被拖出可视区域。
- **Android 增强多窗口被控端完整下发全部桌面可启动应用（`OpenUUPrivServer.kt`, `PrivDaemonClient.kt`）**：
  - 移除 `OpenUUPrivServer.enumerateAllUsersAppsJson()` 中的 `.take(32)` 硬编码截断，按「已打开窗口应用 → 常用高频应用 → 用户安装应用 → 应用名称排序」完整下发手机内所有可启动桌面应用（含应用分身），同时将特权守护进程 `SERVER_VERSION` 升级至 `711` 以支持客户端更新后自动热重启旧守护进程，并将本地回环帧上限对齐至 `16 MiB`。

#### 🪟 修复 Windows 控制 Mac 时拖动顶部胶囊条导致 Mac 窗口来回缩放的问题
- **胶囊条事件树隔离与纯物理像素位移（`ProxyWindow.xaml`, `ProxyWindow.xaml.cs`）**：
  - 将悬浮胶囊条 `HoverTitlebarPill` 移出 `InteractiveSurface` 作为外层 `RootContainer` 的同级覆盖节点，并将悬浮胶囊条与外置停靠胶囊条统一改为基于 `GetCursorPos` + `SetWindowPos(..., SWP_NOSIZE)` 的纯位移拖拽（支持跨显示器 Per-Monitor V2 DPI 自动重锚定与鼠标左键状态自愈）。彻底根除原先 `DragMove()` 退出后 `MouseDown` 向画布层冒泡导致左键卡死、持续向 Mac 窗口标题栏注入拖拽事件并反复触发 macOS 15+ 屏幕边缘窗口自动平铺缩放的问题。
  - 在 `WndProc` 中严格区分用户拖拽窗口边框（`WM_SYSCOMMAND` `SC_SIZE` / `WM_SIZING`）与移动窗口（`SC_MOVE` / 拖动胶囊条），并将 `_isApplyingProgrammaticSize` 抑制窗口延续至 WPF 异步 `Render` 布局周期之后，杜绝工作区适配或比例回正触发 `SendResizeWindow` 与 Mac 被控端来回拉扯窗口大小。

#### ⌨️ 修复 `⌘A` / `Ctrl+A` 全选等快捷键后修饰键未释放、无法覆盖输入或误切标签页的问题
- **macOS 被控端修饰键状态机与独立 `CGEventSource(.privateState)` 隔离（`InputInjector.swift`）**：
  - 将所有合成鼠标、键盘与 Unicode 文本 `CGEvent` 切换至独立 `CGEventSource(stateID: .privateState)`，杜绝继承系统 HID 残留修饰键状态，同时完整保留方向键/功能键所需的 `.maskNumericPad` 与 `.maskSecondaryFn` 硬件标记。
  - 为带修饰键的按键与鼠标点击（如 `⌘+点击`、`⇧+点击`）补齐显式 `.flagsChanged` 按下/释放状态迁移（`transitionInjectedModifiers` / `releaseAllInjectedModifiers`），在快捷键 `keyUp` 时立即发送 `flags = []` 释放 `Command` / `Control` / `Option` / `Shift`（仅在全屏桌面 `⌘Tab` 应用切换期间保留 `⌘` 直至松开）。
  - 在每次 `text_commit` 文本上屏前强制清空残留修饰位并将 `down.flags` / `up.flags` 显式置空，彻底修复在浏览器地址栏等输入框按 `⌘A` 全选后打字填不进去、按 `1/2/3` 误触发 `⌘1/⌘2/⌘3` 切换标签页的问题。
- **全平台客户端快捷键 `keyUp` 精确追踪与失焦自动释放（`ProxyWindowController.swift`, `FullDesktopSystemShortcutTap.swift`, `ProxyWindow.xaml.cs`, `proxy_window.rs`, `RemoteWorkspaceViews.swift`, `RemoteWorkspaceView.kt`）**：
  - 修复 macOS 客户端在「按住 `⌘` 松开字母键（被 AppKit 默认吞掉 `.keyUp`）」及「先松开 `⌘`/`⌃` 再松开字母键」两种按键顺序下漏发 `isDown: false` 的问题：新增本地 `.keyUp` 事件监听、精确回放按下时的修饰键掩码，并在 `flagsChanged`（松开 `⌘`）与窗口失焦/关闭时自动兜底释放。
  - 同步加固 Windows（`ProxyWindow`）、Linux GTK4（`proxy_window.rs`，采用 `gtk4::EventControllerFocus`）、iPadOS（`DirectRemoteIMETextField`，同时屏蔽隐藏输入框自身拦截 `⌘A`/`⌘C`/`⌘V`）以及 Android 外接实体键盘（`DirectRemoteImeEditText`）的按下/抬起修饰键配对追踪。

#### 🌐 Web 网页端键盘状态控制器、输入法（IME）自愈与高分屏（125% / 150% DPI）坐标对齐
- **主工作台、独立弹出窗与画中画（PiP）统一键盘/输入法控制（`deploy/cloudflare-worker/public/web/keymap.js`, `app.js`, `popup.html`, `styles.css`）**：
  - 过滤纯修饰键单按（防止 `Alt+Tab`、`Win+Space`、`Ctrl+T` 导致远端修饰键卡死），在 `keyUp` 时精确回放 `keyDown` 修饰位，为 macOS 浏览器 `⌘+Key` 自动补齐抬起事件，并为置顶画中画（Document PiP）窗口补齐中文输入法支持及 `isComposing` 卡死自愈机制。
- **逐帧解析 23 字节视频头逻辑分辨率（`deploy/cloudflare-worker/public/web/media.js`, `app.js`, `popup.html`, `test/ime-input.test.mjs`）**：
  - 直接从 OpenUU 23 字节 `VideoFrame` 帧头提取真实逻辑尺寸（`reportedWidth / 2`、`reportedHeight / 2`），确保控制 125% / 150% 缩放被控端或动态降分辨率传输时主窗口、独立弹出窗与 PiP 鼠标点击坐标始终精准对齐。

## [v0.10.7] - 2026-12-10

### English

#### ⌨️ iPad & Android Tablet Physical Mouse, Trackpad & Hardware Keyboard Support
- **External Mouse & Magic Keyboard Trackpad Direct Pointer Passthrough (`MobileRemoteCanvasView.swift`, `RemoteWorkspaceView.kt`)**:
  - Added full indirect pointer / external mouse & trackpad support on iPadOS and Android tablets: real-time hover tracking (automatically hiding the virtual trackpad cursor while the hardware pointer is active), primary/secondary/middle button clicks, double/triple-click detection, drag operations, and smooth scroll-wheel / two-finger trackpad scrolling.
- **Physical Bluetooth / Magic Keyboard Key-Down & Key-Up Forwarding (`RemoteWorkspaceViews.swift`, `MobileSessionViewModel.swift`, `RemoteWorkspaceView.kt`, `OpenUUViewModel.kt`)**:
  - Added full hardware keyboard `keyDown` / `keyUp` / key-repeat event forwarding with `Cmd` / `Ctrl` / `Alt` / `Shift` modifier shortcuts and F1–F12 / navigation keys while keeping the on-screen soft keyboard dock hidden unless explicitly opened.

#### 🖥️ Fix Black Screen When Opening Full Desktop from Android / iOS to Windows
- **Mobile Viewport Active-Window Preservation (`OpenUUViewModel.kt`, `MobileSessionViewModel.swift`, `MultiWindowCaptureManager.cs/.swift`, `AppState.cs`, `ServiceHostWorker.cs`)**:
  - Fixed Android and iOS sending `targetWindowId = 0` inside `mobile_viewport(enabled = false)` when opening Full Desktop (`__openuu_full_desktop__`), switching to Original Desktop Layout, opening layout-excluded apps, or restoring host window sizes — which caused the Windows/macOS host's `SetMobileActiveWindow(0)` to pause the Full Desktop `ScreenCaptureEngine` stream immediately.
  - Hardened Windows and macOS hosts (`OnMobileViewportTargetReceived`) plus Windows async `mobile_viewport` sequence ordering (`MobileSessionOrderSeq`) so `enabled = false, target_window_id = 0` packets from older mobile clients or background window-restore tasks never pause an active `FullDesktopWindowId` stream.
  - Improved repeated Full Desktop selection when switching back from individual app windows, reset stale portrait telemetry on window switches, and updated the Android log label from `"Mac 整屏桌面"` to OS-neutral `"整屏桌面"` / `"Full Desktop"`.
- **Windows Static-Desktop Keyframe & Optimus Hybrid-GPU DXGI Capture Fix (`ScreenCaptureEngine.cs`, `openuu_win_media.cpp`)**:
  - Fixed `ScreenCaptureEngine` resetting `sentFramesAfterStart = 0` on `RequestKeyframe()` while gating encoding on `capRc == 1 || (capRc == 0 && sentFramesAfterStart > 0)`, which previously prevented IDR keyframes from being emitted on an idle/static Windows desktop (`DXGI_ERROR_WAIT_TIMEOUT`, `capRc == 0`) until screen pixels changed.
  - Forced an immediate desktop capture frame (`stagingTex` resample or GDI `BitBlt` fallback) whenever dynamic stream quality changes output dimensions (`dst_width` / `dst_height`) on a static desktop, and enumerated `IDXGIFactory1` adapters/outputs in `init_dxgi_duplication` so NVIDIA Optimus / hybrid-GPU laptops attach DXGI Desktop Duplication directly to the display-driving iGPU adapter.

#### 🛡️ Windows Service Crash-Loop Prevention & Desktop Single-Instance Startup Fix
- **`OpenUUService` Token Impersonation, Environment Inheritance & Crash Circuit Breaker (`OpenUUWindowsService.cs`)**:
  - Fixed `DuplicateTokenEx` using `SecurityIdentification` instead of `SecurityImpersonation` when spawning `OpenUU.exe --service-host` into the interactive user session, and enabled `CreateEnvironmentBlock(..., bInherit: true)` so `LocalSystem` environment variables (`SystemRoot`, `PATH`, `TEMP`) are preserved reliably for Winsock, Named Pipes, and Shell KnownFolders.
  - Added `GetExitCodeProcess` exit-code and uptime diagnostics to `service.log`, plus exponential backoff (`2s -> 4s -> 8s -> 16s -> 30s`) and a 6-strike, 5-minute circuit breaker whenever `--service-host` exits within 15 seconds — preventing unbounded 2-second respawn storms and zombie handle accumulation.
- **`ServiceHostWorker` Full-Lifecycle Exception Guard & `ProgramData` Path Fallback (`ServiceHostWorker.cs`, `ServicePathsAndConfig.cs`, `MobileViewportCoordinator.cs`)**:
  - Wrapped early directory creation and `openuu_core.dll` initialization inside `try/catch`, attached `AppDomain.UnhandledException` and `Dispatcher.UnhandledException` guards so transient clipboard/UI callback errors do not terminate the background host worker, and routed service-mode `MobileViewportCoordinator` state explicitly to `C:\ProgramData\OpenUU` with `%ProgramData%` fallback.
- **Fix Windows Desktop App Failing to Open on Double-Click (`App.xaml.cs`, `Win32Interop.cs`)**:
  - Non-elevated launches now yield only when a live interactive GUI window is actively listening on `Local\OpenUU.ActivateWindow.v1`, rather than silently exiting (`Shutdown(0)`) when a `SYSTEM` `--service-host` or exited `0.1 MB` zombie `EPROCESS` shell exists in Session 1.
  - Elevated single-instance takeover now skips `HasExited` zombie shells, `SYSTEM` processes (`TryIsProcessOwnedBySystem`), unreadable tokens/command lines, and service management CLI invocations, and moves `DispatcherUnhandledException` registration after `MainWindow.Show()` so startup failures show an explicit error dialog instead of leaving a windowless background process.
- **Atomic `identity.json` Persistence & Corrupt-File Self-Healing (`openuu-core/src/identity.rs`)**:
  - Switched all `identity.json` writes to atomic `.tmp` + `sync_all()` + `rename`, and added automatic backup (`identity.json.corrupt`) and self-healing regeneration if `identity.json` was truncated to 0 bytes or corrupted during an abrupt power loss or forced reboot.

#### 🌐 Website Multi-Platform Downloads & Release-Stats Worker Caching
- **Native Linux & Intel Mac Downloads Across 10 Languages (`deploy/cloudflare-worker/public/`, `README.md`, `README.zh-CN.md`)**:
  - Added native Linux (`amd64` / `arm64` `.deb` and portable `.tar.gz`) and Intel Mac (`x86_64` DMG) download cards, platform auto-detection, and installation guides across all 10 website languages and bilingual READMEs.
- **Cloudflare Worker D1 Version-Stats Consolidation & Cache (`deploy/cloudflare-worker/src/index.js`)**:
  - Consolidated `/v1/latest-release-stats` multi-window D1 aggregation queries with a 5-minute Cloudflare Cache API layer (`?window=multi`) and lazy table initialization on `/v1/latest-release`.

### 简体中文

#### ⌨️ iPad 与 Android 平板实体鼠标、触控板与外接蓝牙/妙控键盘支持
- **外接鼠标与妙控键盘触控板原生指针直通（`MobileRemoteCanvasView.swift`, `RemoteWorkspaceView.kt`）**：
  - 为 iPadOS 与 Android 平板/手机补齐外接鼠标与触控板支持：支持实时悬停移动（使用实体指针时自动隐藏屏幕虚拟游标）、左键/右键/中键点击、双击/三击识别、拖拽选区以及滚轮/双指触控板平滑滚动。
- **外接蓝牙键盘 / 妙控键盘完整按键按下与抬起透传（`RemoteWorkspaceViews.swift`, `MobileSessionViewModel.swift`, `RemoteWorkspaceView.kt`, `OpenUUViewModel.kt`）**：
  - 支持实体键盘完整 `keyDown` / `keyUp` / 长按连发、`Cmd` / `Ctrl` / `Alt` / `Shift` 组合快捷键及 F1–F12 / 方向导航键直接透传至被控电脑，接入实体键盘时无需弹出屏幕软键盘栏即可直接盲打输入。

#### 🖥️ 修复 Android / iOS 远控 Windows 打开「整屏桌面」黑屏问题
- **移动端视口激活窗口保护与流暂停修复（`OpenUUViewModel.kt`, `MobileSessionViewModel.swift`, `MultiWindowCaptureManager.cs/.swift`, `AppState.cs`, `ServiceHostWorker.cs`）**：
  - 修复 Android 与 iOS 在打开整屏桌面（`__openuu_full_desktop__`）、切换「原始桌面尺寸」模式、打开排除自适应应用或点击「恢复窗口原始大小」时，在 `mobile_viewport(enabled = false)` 中误传 `targetWindowId = 0`，导致 Windows/macOS 被控端触发 `SetMobileActiveWindow(0)` 将整屏桌面捕获流立即暂停而黑屏的问题。
  - 在 Windows 与 macOS 被控端新增 `OnMobileViewportTargetReceived` 兼容保护与异步视口恢复时序校验（`MobileSessionOrderSeq`），即使旧版移动端发送 `enabled = false, target_window_id = 0` 或后台还原应用窗口耗时晚于 `start_session` 完成，也绝不会误停正在推流的整屏桌面。
  - 修复从单应用窗口再次切回整屏桌面时的焦点选中与旧竖屏宽高比闪跳问题，并将 Android 日志中的 `"Mac 整屏桌面"` 统一修正为跨平台 `"整屏桌面"`。
- **Windows 静态桌面关键帧死锁修复与双显卡（Optimus）DXGI 主屏适配器枚举（`ScreenCaptureEngine.cs`, `openuu_win_media.cpp`）**：
  - 修复 `ScreenCaptureEngine` 在收到 `RequestKeyframe()` 重置 `sentFramesAfterStart = 0` 后，静态无变化的 Windows 桌面因 DXGI 返回 `capRc == 0`（画面未变）导致 `hasValidPixels` 误判为 `false`、迟迟不发 IDR 关键帧直到电脑屏幕发生像素变化的问题。
  - 当动态画质档位同步改变编码分辨率（如连接后自动同步至 `1920P`）且桌面处于完全静止状态时，强制立即从 `stagingTex` 或 GDI `BitBlt` 输出新分辨率首帧；同时在 `init_dxgi_duplication` 中通过 `IDXGIFactory1` 枚举实际连接主显示器的显卡适配器，解决 Intel 核显 + NVIDIA 独显（Optimus 混合架构笔记本）在独显上下文中 `DuplicateOutput` 失败的问题。

#### 🛡️ 修复 Windows 后台服务无限重启死循环与桌面端「双击打不开」问题
- **`OpenUUService` 跨会话令牌模拟级别、系统环境变量继承与秒退熔断保护（`OpenUUWindowsService.cs`）**：
  - 修复跨会话拉起 `OpenUU.exe --service-host` 时 `DuplicateTokenEx` 误传 `SecurityIdentification`（现修正为标准 `SecurityImpersonation`）的问题，并在 `CreateEnvironmentBlock` 中开启 `bInherit: true` 完整继承 `LocalSystem` 环境变量（`SystemRoot`、`PATH`、`TEMP`），消除子进程初始化 Winsock、命名管道 ACL 与系统目录时的模拟级别报错与环境缺失。
  - 在 `service.log` 中新增 `GetExitCodeProcess` 退出码与存活时长记录；对存活不足 15 秒的异常退出启用**指数退避（`2s → 4s → 8s → 16s → 30s`）及连续 6 次秒退自动熔断冷却 5 分钟**机制，彻底杜绝 2 秒一次无限拉起子进程导致句柄与 `0.1 MB` 空壳僵尸进程堆积。
- **`ServiceHostWorker` 全链路异常兜底与 `ProgramData` 目录加固（`ServiceHostWorker.cs`, `ServicePathsAndConfig.cs`, `MobileViewportCoordinator.cs`）**：
  - 将早期目录初始化与 `openuu_core.dll` 加载全部纳入 `try/catch`，挂载 `AppDomain.UnhandledException` 与 `Dispatcher.UnhandledException` 保护，防止偶发剪贴板/窗口回调异常打崩后台被控进程；服务模式下将 `MobileViewportCoordinator` 状态文件显式写入 `C:\ProgramData\OpenUU` 并增加 `%ProgramData%` 环境变量兜底。
- **修复 Windows 桌面客户端「双击无反应 / 打不开」的单实例误判与无窗挂起问题（`App.xaml.cs`, `Win32Interop.cs`）**：
  - 非管理员权限启动时，仅在确认当前会话确有桌面窗口监听 `Local\OpenUU.ActivateWindow.v1` 激活事件时才让出并退出，不再因 Session 1 中存在 `SYSTEM` 权限的 `--service-host` 或第三方安全软件残留句柄的 `0.1 MB` 已退出空壳进程而误判静默秒退。
  - 管理员权限单实例接管时优先跳过 `HasExited` 空壳进程、`SYSTEM` 进程、无法读取令牌/命令行的进程及所有服务 CLI 参数进程；并将全局 `DispatcherUnhandledException` 移至主窗口显示成功之后挂载，若启动期失败则明确弹窗报错并退出，绝不残留无窗口无托盘的幽灵进程。
- **`identity.json` 原子落盘与空文件/损坏配置自动自愈（`openuu-core/src/identity.rs`）**：
  - 所有身份配置写入升级为 `.tmp` 临时文件 + `sync_all()` + 原子替换；当检测到意外断电或强制重启导致的 0 字节/损坏 `identity.json` 时，自动备份为 `identity.json.corrupt` 并自愈重建，避免损坏的配置文件同时卡死后台服务与客户端启动。

#### 🌐 官网 10 语言下载矩阵补齐与版本统计 Worker 缓存优化
- **官网（10 种语言）与双语 README 上线原生 Linux 及 Intel Mac 下载入口（`deploy/cloudflare-worker/public/`, `README.md`, `README.zh-CN.md`）**：
  - 官网全部 10 种语言与中英双语 README 新增原生 Linux（`amd64` / `arm64` `.deb` 与免安装 `.tar.gz`）和 Intel Mac（`x86_64` DMG）下载卡片、平台自动识别与安装说明。
- **Cloudflare Worker 版本统计 D1 聚合与缓存优化（`deploy/cloudflare-worker/src/index.js`）**：
  - 合并 `/v1/latest-release-stats` 多时间窗口 SQL 聚合查询，新增 5 分钟 Cloudflare Cache API 缓存与 `?window=multi` 批量窗口返回，并在 `/v1/latest-release` 启用按需懒建表以降低每次更新检查的 D1 开销。

## [v0.10.5] - 2026-12-09

### English

#### 🐧 Native Linux Client & Host Support (X11 & Wayland, #1, #26)
- **Full Native GTK4 + Libadwaita + GStreamer Desktop App (`openuu-linux`)**:
  - Added native Linux Client & Host packages (`.deb` and portable `.tar.gz` for `amd64` and `arm64`), supporting Linux Mint 22.3+ (X11) and Ubuntu 24.04 / 26.04+ (GNOME Wayland).
  - Supports `XComposite` single-app window & full-desktop streaming on X11, and `xdg-desktop-portal` + PipeWire + companion GNOME Shell Extension for single-window streaming on GNOME Wayland, with built-in auto-update check and multi-mirror release downloads.

#### 🛡️ Physical-LAN Security Boundary & Android LAN Screen-Off (#34, #36)
- **Host-Verified Direct Physical LAN Enforcement**:
  - Added strict host-side physical LAN verification in `openuu-core`, validating local routing source IPs and physical NIC subnet masks while excluding WAN relays, public IPv4/IPv6 P2P, Tailscale CGNAT (`100.64.0.0/10`), Fake-IP (`198.18.0.0/15`), and virtual VPN/overlay adapters (`utun`/`tun`/`wg`/`zt`/`wintun`).
- **macOS "Mode C: Virtual Display Isolation" Restricted to Physical LAN (#36)**:
  - Mode C now activates only during verified direct physical LAN sessions (and no longer keeps an idle virtual monitor attached while disconnected). Non-LAN sessions or mid-session network switches automatically fall back to **Mode A: Main Display** and return shared windows to the main physical screen.
- **Android Enhanced Multi-Window LAN Screen-Off (#34)**:
  - Added an explicit **"Allow Screen-Off on LAN"** toggle on the Android host card (disabled by default). When enabled over a verified physical LAN session, the physical display panel can be powered off via `SurfaceControl` / `DisplayControl` (Android 10–16) without triggering OS lockscreen sleep while virtual app windows continue streaming.
  - Added a phone screen-off / wake toggle button to macOS and Windows remote window capsule toolbars (and detached titlebars), with instant fail-safe screen wake on disconnect, link change, physical Power key press, notification action, or daemon exit.

#### 🎬 First-Frame Video Rendering Reliability on macOS -> Windows 11 (2K/4K & 26H2)
- **Windows Hardware H.264/HEVC MFT First-Frame Sequence Header & Single-AU Output (`openuu_win_media.cpp`)**:
  - Extracted `MF_MT_MPEG_SEQUENCE_HEADER` (`VPS` / `SPS` / `PPS`) and refreshed `GetOutputStreamInfo` on `MF_E_TRANSFORM_STREAM_CHANGE` (required by GPU hardware MFTs such as NVIDIA NVENC on 2K/4K >2048px desktops and Windows 11 26H2).
  - Preserved async MFT `METransformHaveOutput` counts, continued waiting for the initial IDR output right after `MF_E_TRANSFORM_STREAM_CHANGE`, and emitted strictly one encoded picture (Access Unit) per packet so `IDR + P-frame` samples are never concatenated into a single buffer.
- **macOS Video Renderer AU Splitting, Attachment Alignment & Self-Healing Keyframe Watchdog (`VideoDisplayRenderer.swift`, `ProxyWindowController.swift`, `RemotePeerSession.swift`)**:
  - Synced `stream_quality` (`prefer_hevc`) immediately on initial host connection (on both macOS and Windows clients) instead of waiting for a manual quality menu click.
  - Added H.264 (`first_mb_in_slice == 0`) / HEVC (`first_slice_segment_in_pic_flag == 1`) Access-Unit splitting so even concatenated multi-frame packets from older Windows hosts decode on the first frame, gated sample enqueue until `@MainActor` attaches `controlTimebase` with GOP cache replay, and added a `350ms / 850ms / 1650ms` `isReadyForDisplay` blank-window watchdog that automatically flushes and requests a fresh IDR keyframe.

#### 🌐 Complete 10-Language Localization & Web Mobile Soft-Keyboard Input (#35, #37)
- **End-to-End Core Connection & Window Tag Translation (#37)**:
  - Audited and localized all remaining `openuu-core` connection progress messages, NAT hole-punching / coordinator prompts, and window location tags (Minimized, Fullscreen, Virtual Display, External Display, Other Desktop) across macOS, Windows, Android, and iOS in all **10 languages** (Simplified Chinese, Traditional Chinese, English, Japanese, Korean, German, French, Spanish, Portuguese, and Russian).
- **Web Client Mobile IME & Input Bar (#35) and Online Device Count Badge**:
  - Fixed mobile browser soft-keyboard text entry not appearing on remote hosts, added a dedicated mobile input bar with full IME composition/commit support, and updated the desktop **Devices** sidebar badge to show live `online / total` counts.

### 简体中文

#### 🐧 原生 Linux 客户端与被控端正式支持（X11 & Wayland，#1, #26）
- **原生 GTK4 + Libadwaita + GStreamer 桌面应用（`openuu-linux`）**：
  - 新增 Linux 原生主控端与被控端安装包（提供 `amd64` 与 `arm64` 架构的 `.deb` 及免安装 `.tar.gz`），支持 Linux Mint 22.3+（X11）与 Ubuntu 24.04 / 26.04+（GNOME Wayland）。
  - X11 下支持 `XComposite` 单应用多窗口与全局桌面串流；GNOME Wayland 下支持 `xdg-desktop-portal` + PipeWire 及配套 GNOME Shell 扩展实现单窗口捕获，并接入应用内自动检查更新与多镜像下载。

#### 🛡️ 物理局域网安全门禁与 Android 多窗口局域网熄屏被控（#34, #36）
- **被控端物理局域网直连硬校验**：
  - `openuu-core` 新增本地路由源地址与物理网卡子网掩码联合校验，严格排除中继、公网 IPv4/IPv6 直连、Tailscale CGNAT（`100.64.0.0/10`）、Fake-IP（`198.18.0.0/15`）及 `utun`/`tun`/`wg`/`zt`/`wintun` 等异地虚拟组网网卡。
- **macOS「方案C：虚拟副屏隔离」限制为仅局域网可用（#36）**：
  - 方案C仅在活跃会话通过物理局域网校验时启用（空闲无连接时不再常驻挂载虚拟显示器）；跨网远控或中途切网时将自动回退至 **「方案A：主屏模式」** 并将受控窗口归还至主屏幕。
- **Android 多窗口增强模式局域网熄屏被控（#34）**：
  - Android 被控端多窗口增强模式卡片新增 **「局域网被控允许熄屏」** 授权开关（默认关闭）。在物理局域网直连下开启后，可通过 `SurfaceControl` / `DisplayControl`（兼容 Android 10–16）仅关闭手机物理屏幕面板供电而不触发系统锁屏休眠，多窗口虚拟屏继续满帧运行。
  - macOS 与 Windows 远控窗口悬浮胶囊栏（及外置分离标题栏）新增手机熄屏/唤醒按钮；断连、切出局域网、手机按物理电源键、通知栏点击「恢复亮屏」或守护进程退出时均会自动立即恢复亮屏。

#### 🎬 修复 macOS 远控 Windows 11（2K/4K 高分屏及 26H2）首连窗口透明无画面问题
- **Windows 硬件 H.264/HEVC MFT 首帧序列头提取与单帧独立输出（`openuu_win_media.cpp`）**：
  - 在异步 GPU 硬件编码器（如 2K/4K 超 2048px 桌面及 Win11 26H2 下的 NVENC MFT）首次输出触发 `MF_E_TRANSFORM_STREAM_CHANGE` 时，同步提取 `MF_MT_MPEG_SEQUENCE_HEADER`（`VPS` / `SPS` / `PPS`）并刷新输出流缓冲区信息。
  - 修复异步 MFT `METransformHaveOutput` 事件计数与 `STREAM_CHANGE` 后的首帧等待逻辑，严格保证单次编码输出仅封装单帧（单个 Access Unit），杜绝首帧 IDR 与后续 P 帧粘连进同一网络包导致 Apple VideoToolbox 静默丢帧。
- **macOS 渲染层防粘包拆分、挂载时序对齐与未出画关键帧自愈（`VideoDisplayRenderer.swift`, `ProxyWindowController.swift`, `RemotePeerSession.swift`）**：
  - 修复 macOS 与 Windows 控制端在默认「自动」画质下首连漏发 `stream_quality`（`prefer_hevc`）的问题，连接建立时立即生效，无需再手动点击顶栏画质菜单。
  - 新增 H.264（`first_mb_in_slice == 0`）/ HEVC（`first_slice_segment_in_pic_flag == 1`）按帧（Access Unit）拆分逻辑（向后兼容旧版 Windows 被控端首帧直出），对齐主线程 `controlTimebase` 挂载后的首组 GOP 回放，并新增 `350ms / 850ms / 1650ms` `isReadyForDisplay` 空白窗口自愈看门狗，未出画或解码异常时自动 `flush` 并跨进程重请求 IDR 关键帧。

#### 🌐 全平台 10 种语言翻译补齐与 Web 手机软键盘输入优化（#35, #37）
- **连接进度与窗口状态全链路本地化（#37）**：
  - 全面排查并补齐 `openuu-core` 连接握手进度、NAT 穿透提示、寻址错误及窗口位置标签（已最小化、全屏、虚拟屏、外接屏、其他桌面）在 macOS、Windows、Android 与 iOS 全部 **10 种语言**（简中、繁中、英、日、韩、德、法、西、葡、俄）下的翻译映射。
- **Web 客户端手机软键盘专用输入栏（#35）与设备列表在线计数徽标**：
  - 修复手机浏览器访问 Web 端时软键盘输入无法上屏的问题，新增移动端专用输入栏与输入法（IME）整句上屏支持；桌面端侧边栏「设备列表」徽标升级为实时显示 `在线设备数 / 总设备数`。

## [v0.10.3] - 2026-12-09

### English

#### 🎞️ Desktop Stream Quality Presets & Live Switcher (macOS & Windows)
- **Persistent Default Stream Quality in Settings**:
  - Added a 5-tier **Default Quality** selector (**Auto / Original / Balanced / Smooth / Fast**) with per-tier resolution & frame-rate descriptions to both macOS (`GeneralSettingsView`) and Windows (`Settings`) pages, matching mobile and Web clients.
  - Changes persist across restarts and immediately sync to all active remote sessions as well as newly connected sessions.
- **In-Window Live Quality Switcher**:
  - Added a compact quality dropdown button next to the audio mute button in both macOS and Windows remote proxy window floating/detached capsule toolbars, letting users switch stream quality on the fly with instant keyframe refresh and bidirectional state sync across windows.
- **Full 10-Language Localization**:
  - Added localized quality labels, descriptions, and tooltips across all 10 desktop languages (Simplified Chinese, Traditional Chinese, English, Japanese, Korean, German, French, Spanish, Portuguese, and Russian).

### 简体中文

#### 🎞️ 桌面端画质档位设置与窗口内实时切换（macOS & Windows）
- **设置页新增持久化默认画质档位**：
  - 在 macOS 与 Windows「设置」页新增 5 档 **默认画质档位** 选择器（**自动 / 原画 / 均衡 / 流畅 / 极速**）及各档位分辨率与帧率说明，与移动端和 Web 端保持一致。
  - 选择结果会自动持久化保存，修改后会实时下发至所有活跃远控会话，并在后续新建连接时自动生效。
- **远控窗口胶囊栏实时切换画质**：
  - 在 macOS 与 Windows 远控窗口的顶部悬浮胶囊栏（及外置分离标题栏）静音按钮旁新增画质下拉菜单，支持随时切换 5 档画质并立即请求关键帧刷新，多窗口状态自动同步。
- **全语言本地化补齐**：
  - 同步补齐桌面端全部 10 种语言（简中、繁中、英、日、韩、德、法、西、葡、俄）的画质档位文案与提示。

## [v0.10.1] - 2026-12-09

### English

#### ⌨️ Windows Quick-Keys Capsule Menu (#32)
- **One-Click Windows System Shortcuts (macOS & Windows Clients)**:
  - When controlling a **Windows** host in Full Desktop mode, both macOS and Windows clients now show a compact `⌨ Keys ▾` button in the floating/detached capsule toolbar (automatically hidden in Single-App mode or when controlling macOS). Click to send:
    - `Ctrl + Alt + Del` (Security / Login screen via Windows Service Session 0 `SendSAS`)
    - `Ctrl + Shift + Esc` (Task Manager), `Alt + Tab`, `Alt + F4`, `Win + D`, `Win + R`
    - `Ctrl + C` (Copy), `Ctrl + V` (Paste with pre-paste clipboard sync)

#### ⌘ macOS Full Desktop System Shortcut Capture (#24)
- **Dedicated `CGEventTap` Shortcut Forwarding (macOS Client & Host)**:
  - Added a `.cgSessionEventTap` capturer that activates only when a Full Desktop remote window is focused, forwarding `⌘Space`, `⌘Tab` / `⇧⌘Tab` (including `.flagsChanged` modifier release on macOS Host), `⌘Q`, `⌘H`, `⌘M`, `⌘\``, `⇧⌘3/4/5`, `⌃↑`, and `⌃↓` while preserving local IME (`⌃Space` / `CapsLock`) and macOS Space switching (`⌃←` / `⌃→`), with a one-click `⌘` toggle in the toolbar.

#### 🔐 PIN Re-Auth Guidance on Rejected Passwordless Connect (All Clients)
- **Automatic PIN Prompt / Pre-Fill (Android, iOS, macOS & Windows)**:
  - When a passwordless or saved-PIN connection to a previously trusted host is rejected (for example after upgrading to `v0.10.0+` inbound trust separation #22 or after the host rotates its PIN), Android and iOS now automatically pop up the PIN dialog with a clear re-authentication prompt, and macOS / Windows pre-fill the target device code and guide the user to enter the host's access PIN to restore passwordless trust.

#### 🛠️ Windows Custom Service Install Dirs & Reliable LAN Routing (#33)
- **Custom NTFS Install Directories for Windows Service (`WindowsServiceManager.cs`)**:
  - Allowed registering the Windows auto-start service from custom NTFS directories (outside `Program Files`) after verifying administrator-only write ACLs.
- **Route LAN Peers via `connectSmart` (Android, iOS & Core)**:
  - Routed LAN-discovered peer connections through `connectSmart` so local LAN direct (`<2ms`) seamlessly falls back to Iroh P2P/Relay whenever local UDP is blocked or multi-NIC routing fails.

### 简体中文

#### ⌨️ Windows 快捷组合键胶囊菜单（#32）
- **一键发送 Windows 系统快捷键（macOS & Windows 控制端）**：
  - 在「整台电脑桌面」模式下连接 **Windows** 被控端时，macOS 与 Windows 控制端的悬浮/外置胶囊工具栏新增紧凑的 `⌨ 组合键 ▾` 按钮（单应用模式及控制 macOS 时自动隐藏），点击即可一键发送：
    - `Ctrl + Alt + Del`（安全登录 / 选项界面，直通 Windows Service Session 0 `SendSAS`）
    - `Ctrl + Shift + Esc`（任务管理器）、`Alt + Tab`（切换窗口）、`Alt + F4`（关闭当前窗口）、`Win + D`（显示桌面）、`Win + R`（运行）
    - `Ctrl + C`（复制）、`Ctrl + V`（粘贴，发送前自动同步本机最新剪贴板）

#### ⌘ macOS 整机桌面系统快捷键捕获（#24）
- **独立 `CGEventTap` 快捷键转发（macOS 控制端 & 被控端）**：
  - 新增基于 `.cgSessionEventTap` 的系统快捷键捕获器，仅在整机桌面远程窗口激活时转发 `⌘Space`、`⌘Tab` / `⇧⌘Tab`（含松开 `⌘` 后的远端 `.flagsChanged` 切换确认）、`⌘Q`、`⌘H`、`⌘M`、`⌘\``, `⇧⌘3/4/5`、`⌃↑`、`⌃↓`，同时保留本机输入法切换（`⌃Space` / `CapsLock`）与桌面空间切换（`⌃←` / `⌃→`），并在工具栏提供 `⌘` 一键开关。

#### 🔐 免密连接被拒时自动重新引导 PIN 验证（全平台）
- **自动弹窗 / 预填引导（Android、iOS、macOS & Windows）**：
  - 当点击已信任主机发起免密连接被被控端拒绝时（例如升级至 `v0.10.0+` 单向入站信任隔离 #22 后，或被控端更换访问密码后），Android 与 iOS 自动弹出 PIN 输入框并说明需重新验证以恢复免密信任；macOS 与 Windows 桌面端自动回填设备码并给出明确重连提示。

#### 🛠️ Windows 自定义安装目录服务支持与局域网智能回退（#33）
- **支持自定义 NTFS 目录注册 Windows 系统服务（`WindowsServiceManager.cs`）**：
  - 在校验目录仅允许管理员写入（ACL）后，支持在 `Program Files` 之外的自定义 NTFS 路径注册开机自启服务。
- **局域网发现设备统一走 `connectSmart`（Android、iOS & Core）**：
  - 局域网列表点击连接统一经由 `connectSmart`，优先局域网直连（`<2ms`），在局域网 UDP 受阻或多网卡异常时无缝回退到 Iroh P2P/中继。

## [v0.10.0] - 2026-12-09

### English

#### 📢 In-App Announcements & Community Group Entry (macOS & Windows)
- **Built-In Official Announcements & Community Entry (`CommunityFeedManager`, `CommunitySheetsView.swift`, `CommunityDialogs.cs`, Cloudflare Worker)**:
  - Added server-controlled in-app Markdown announcements and a bottom-left sidebar **Community / Join Group** entry on macOS and Windows desktop apps, backed by Cloudflare R2 assets so users can read release notices and join the WeChat / WhatsApp community directly inside the app without stale links.

#### 🛡️ Security Hardening: Trust Boundaries, LAN Ticket Pinning, Global Rate Limiting & Windows Protections (#22)
- **Separate Outbound Trust from Inbound Authorization (`identity.rs`, `ffi.rs`, `transport.rs`)**:
  - Added `allow_inbound: bool` (defaulting to `false`) to `TrustedPeer` so outbound connections to remote hosts no longer grant reciprocal passwordless inbound control over the local machine; only clients that explicitly authenticated inbound with the local Host's PIN receive `allow_inbound = true`.
- **Enforce Ticket Identity & Cert Fingerprint on LAN mDNS Fast Path (`ffi.rs`)**:
  - Prioritized `endpoint_id` / `device_id` matching on the LAN mDNS fast path, rejected advertisements contradicting the supplied `openuu://` ticket, enforced `ticket.cert_fingerprint` as the TLS pin, and skipped unpinned mDNS fast-path whenever a ticket carries an Ed25519 `endpoint_id` without a TLS fingerprint.
- **Host-Wide Global PIN Brute-Force Protection (`wan.rs`, `transport.rs`)**:
  - Added a host-wide global failure window (`15` failed PIN attempts within 10 minutes across all identities → 10-minute lockout for untrusted PIN attempts) alongside per-peer limits, stopping attackers from rotating random `iroh` identities while preserving access for already-authorized inbound devices.
- **Windows Service Protected-Directory Check & Fail-Closed Updater Verification (`WindowsServiceManager.cs`, `AppUpdater.cs`)**:
  - Verified the executable resides under `Program Files` / `Program Files (x86)` before registering an auto-start `LocalSystem` service, and enforced fail-closed SHA-256 verification before installing downloaded updates.

#### 🔒 Preserve Unified Auth Error on Host Rejection (#16)
- **Reliable Rejection Delivery & Neutral Close Reason (`transport.rs`)**:
  - Flushed the rejection `HelloAck` (`ctrl_tx.finish()` + bounded wait) before tearing down QUIC with a neutral `b"auth rejected"` close reason, and mapped QUIC `ApplicationClosed` error codes `1 / 2` to `UNIFIED_AUTH_OR_CODE_ERR` / `RATE_LIMIT_ERR` on both Quinn and Iroh so wrong passwords show the unified auth prompt instead of `connection lost`.

#### 🍎 Fix macOS Host Crash on Negative `processIdentifier` (#23)
- **Guard `processIdentifier <= 0` (`HostAppLibraryCatalog.swift`)**:
  - Filtered out `NSRunningApplication` entries with `processIdentifier <= 0` and clamped `UInt32(max(pid, 0))`, fixing the fatal crash on client connect when running apps such as Claude Desktop report `pid == -1`.

### 简体中文

#### 📢 新增应用内官方公告与交流群入口（macOS & Windows）
- **应用内 Markdown 公告与社群入口（`CommunityFeedManager`、`CommunitySheetsView.swift`、`CommunityDialogs.cs`、Cloudflare Worker）**：
  - 在 macOS 与 Windows 桌面端新增服务端下发的官方 Markdown 公告与左下角「**交流群 / 加入群聊**」入口，结合 Cloudflare R2 托管静态资源，方便在应用内第一时间获取版本动态、服务通知与最新微信 / WhatsApp 入群方式。

#### 🛡️ 安全加固：信任边界隔离、局域网 Ticket 证书固定、全局防爆破与 Windows 服务/更新保护（#22）
- **隔离出站信任与入站免密授权（`identity.rs`、`ffi.rs`、`transport.rs`）**：
  - 为 `TrustedPeer` 新增 `allow_inbound: bool`（默认 `false`），主动连接远端主机不再自动授予对方免密反向控制本机的权限；仅当对方曾使用本机访问密码通过入站鉴权时才授予 `allow_inbound = true`。
- **局域网 mDNS 快速路径强制校验 Ticket 身份与证书指纹（`ffi.rs`）**：
  - 使用 `openuu://` 直连 Ticket 时优先按 `endpoint_id` / `device_id` 匹配并拒绝冲突广播，直接使用 Ticket 自带的 `cert_fingerprint` 做 TLS 固定；若 Ticket 含 Ed25519 `endpoint_id` 但无 TLS 指纹则跳过无固定 mDNS 路径。
- **被控端新增全局防换身份爆破限流（`wan.rs`、`transport.rs`）**：
  - 在单客户端限流基础上新增主机级全局失败窗口（10 分钟内跨所有身份累计 15 次错误触发 10 分钟全局锁定），阻止攻击者频繁更换随机 `iroh` 身份绕过限流，同时不影响已授权入站设备重连。
- **Windows 便携版服务目录保护与更新器强制 SHA-256 校验（`WindowsServiceManager.cs`、`AppUpdater.cs`）**：
  - 注册 `LocalSystem` 后台服务前强制校验程序位于 `Program Files` / `Program Files (x86)` 受保护目录；Windows 自动更新器改为 fail-closed 强校验，缺少有效 SHA-256 摘要时拒绝安装。

#### 🔒 修复密码错误误报网络断线，保持统一鉴权提示防设备码枚举（#16）
- **可靠送达拒绝帧与中立关闭原因（`transport.rs`）**：
  - 被控端拒连时先 `ctrl_tx.finish()` 并短暂等待对端读完统一拒绝 `HelloAck` 后再以中立原因 `auth rejected` 关闭 QUIC；客户端同时将 Quinn / Iroh 的 `ApplicationClosed` 错误码 `1 / 2` 兜底映射回统一报错，消除误导性的 `connection lost` 并防止设备码枚举。

#### 🍎 修复 macOS 被控端遇到 `pid == -1` 应用时连入闪退（#23）
- **过滤非法负 PID（`HostAppLibraryCatalog.swift`）**：
  - 枚举运行中应用时过滤 `processIdentifier <= 0` 的条目并改为 `UInt32(max(pid, 0))`，修复本机运行 Claude 桌面版等上报 `pid == -1` 应用时客户端连入闪退的问题。

---

## [v0.9.7] - 2026-12-09

### English

#### ⚡ Mobile Single-Focus Window Streaming (macOS & Windows Host)
- **Auto-Pause Hidden Background Windows**: When a phone or tablet focuses a specific window, both macOS and Windows Hosts now automatically pause encoding and streaming for all other hidden windows and background full-desktop streams (keeping context menus and floating popovers live, and emitting an instant IDR keyframe on window switch), eliminating multi-window bandwidth contention while lowering Host encoder load and mobile data usage.

#### 🚀 Relay Weak-Network Smoothness & Anti-Congestion Tuning (All Platforms)
- **Steadier Relay Congestion Control**: Added relay slow-start bitrate ramp-up, real-time RTT-aware bitrate backoff, a 3rd congestion backoff tier, and a 3-second recovery IDR cooldown to break the `stall → giant keyframe → re-stall` loop under 5G and weak-network jitter (LAN and P2P direct links remain full-speed and unaffected).
- **Tighter QUIC Queue Buffers**: Tightened WAN/Relay QUIC `send_window` (`192 KB`), `stream_receive_window` (`384 KB`), and per-frame stall timeouts (`1.0s` P-frame / `2.0s` IDR) to cut bufferbloat latency and keep dragging and scrolling responsive.

#### 🖱️ Fix macOS Remote Click Latency
- **Skip Transparent System Overlay Occlusion**: Filtered transparent macOS system overlays (`Notification Center`, `Window Server`, `Control Center`, and full-screen `Dock` layers) out of `topmostWindowAtPoint`, eliminating ~130ms of false occlusion retries on every remote click.

#### 🤖 Android Release Signing & Seamless Upgrade (#18)
- **Official Release Signing**: Switched Android packaging from debug builds to proper Release builds signed with a dedicated RSA-4096 certificate (APK Signature Scheme v1/v2/v3), resolving missing-signature warnings on strict Android ROMs.
- **In-Place Upgrade Preserved**: Enabled APK Signature Scheme v3 key rotation from the legacy keystore so existing users can upgrade directly without uninstalling or losing paired devices and settings.

### 简体中文

#### ⚡ 移动端单焦点窗口流控（macOS & Windows 被控端）
- **自动暂停后台隐藏窗口推流**：手机或平板聚焦当前窗口时，macOS 与 Windows 被控端会自动暂停其余后台隐藏窗口及整台桌面的编码与传输（右键菜单、下拉浮层等保持实时，切换窗口时瞬间补发关键帧），彻底消除多窗口并发抢占带宽导致的卡顿，并降低被控端编解码占用与手机流量消耗。

#### 🚀 中继弱网流畅度与抗拥塞优化（全平台）
- **更稳的中继拥塞控制**：为中继模式新增开局码率软启动爬升、按实时 RTT 自动阶梯降码率、3 档拥塞退让以及 3 秒恢复关键帧冷却机制，有效打破 5G / 弱网抖动下「卡顿 → 强发大关键帧 → 再次拥堵」的循环（局域网与 P2P 直连高码率不受影响）。
- **收紧 QUIC 排队缓冲**：优化 WAN/中继 QUIC 发送与流接收窗口（`192 KB` / `384 KB`）及单帧卡顿超时（`1.0s` P 帧 / `2.0s` IDR），大幅压低弱网下的缓冲膨胀延迟，拖动与滚动更跟手。

#### 🖱️ 修复 macOS 远程点击延迟
- **消除透明系统层遮挡误判**：在 macOS 输入注入中过滤 `Notification Center`、`Window Server`、`Control Center` 及全屏 `Dock` 透明系统层，消除每次远程点击约 130ms 的无效置顶等待。

#### 🤖 Android 正式 Release 签名与无感升级（#18）
- **正式发布签名**：Android 安装包由调试构建切换为正式 Release 构建并启用独立 RSA-4096 签名（v1/v2/v3），解决部分机型安装时提示缺少正式签名的问题。
- **支持直接覆盖升级**：通过 APK v3 密钥轮换机制平滑衔接旧版签名，**已安装旧版的用户可直接覆盖安装，无需卸载重装**，原有配对设备与设置完整保留。

---

## [v0.9.5] - 2026-12-08

### English

#### 🪟 Fix Windows Remote Window Deformation on Drag/Resize End & Cross-Monitor DPI Switch (#3)
- **Win32 `WM_ENTERSIZEMOVE` / `WM_EXITSIZEMOVE` / `WM_DPICHANGED` Lifecycle Guard (`ProxyWindow.xaml.cs`)**:
  - Hooked `WndProc` on `ProxyWindow` to track interactive move/resize modal loops (`_isInSizeMoveLoop`) and defer `ScheduleAspectSettleFallback` until `WM_EXITSIZEMOVE`, sending the final logical window size first so remote windows no longer snap mid-drag or deform upon releasing the mouse or completing a pure window move.
  - Ignored transient `SizeChanged` events and cancelled pending aspect-ratio settle tasks during `WM_DPICHANGED` (cross-monitor DPI changes) and maximized/minimized window state transitions.
- **Per-Monitor DPI-Aware Work Area Bounds (`ProxyWindow.xaml.cs`)**:
  - Updated `ScheduleAspectSettleFallback` to clamp against the active monitor's DIP work area (`Screen.FromHandle(_hwnd).WorkingArea` scaled by per-window DPI) instead of the primary monitor's `SystemParameters.WorkArea`, preventing multi-monitor size clamping distortion.

#### 🛠️ Fix Windows Network & Logs Custom WAN Config Reset (#11)
- **Unsaved Form Dirty Guard (`MainWindow.xaml`, `MainWindow.xaml.cs`)**:
  - Added a `_wanFormDirty` flag across all 5 WAN configuration controls (`WanCoordBox`, `WanRelayBox`, `WanTokenBox`, `WanFallbackCheck`, `WanInsecureCheck`) so background UI refreshes (`SyncAllFromState()`) no longer overwrite unsaved edits when switching focus or clicking Save.
  - Captured all 5 control values atomically before writing to state and persisting on Save.

#### 🔄 Platform-Aware Update Prompts (macOS, Android, iOS)
- **Skip Irrelevant Platform Updates (`AppUpdater.swift`, `AppUpdater.kt`, `MobileAppUpdater.swift`)**:
  - Aligned macOS, Android, and iOS update detection with Windows so `hasUpdate` only triggers when the target release actually includes an installer/package for the current platform—preventing false update popups on single-platform releases.

#### ✨ Streamlined Home Quick Connect UI & macOS Dual-Arch Packaging (#8)
- **Removed Redundant Direct Port Box (`WorkspaceMainView.swift`, `OpenUUApp.swift`, `MainWindow.xaml`, `MainWindow.xaml.cs`, `AppState.cs`)**:
  - Removed the legacy standalone port input box from the macOS and Windows Home Quick Connect card so the password field spans the full width, matching iOS and Android (`host:port` direct connect remains supported).
- **Apple Silicon (`arm64`) + Intel (`x86_64`) DMGs**:
  - Built and published both `OpenUU-v0.9.5-macOS-arm64.dmg` and `OpenUU-v0.9.5-macOS-x86_64.dmg`.

### 简体中文

#### 🪟 修复 Windows 远程窗口拖拽/缩放松手变形与跨显示器 DPI 切换异常（#3）
- **Win32 `WM_ENTERSIZEMOVE` / `WM_EXITSIZEMOVE` / `WM_DPICHANGED` 生命周期保护（`ProxyWindow.xaml.cs`）**：
  - 在 `ProxyWindow` 中接入 `WndProc` 监听窗口交互式移动/缩放循环（`_isInSizeMoveLoop`），在拖拽缩放边框期间暂缓比例回弹校准（`ScheduleAspectSettleFallback`），待松手触发 `WM_EXITSIZEMOVE` 时先同步最终逻辑尺寸再执行兜底比例收敛，彻底消除拖拽中途回弹、纯移动触发变形及缩放松手瞬间的画面拉伸变形。
  - 在跨屏幕触发 `WM_DPICHANGED` 或处于最大化/最小化非普通窗口状态时，自动忽略瞬态 `SizeChanged` 事件并取消待执行的比例校准任务，避免向远端误发错误尺寸。
- **多显示器独立 DPI 工作区边界计算（`ProxyWindow.xaml.cs`）**：
  - 将比例校准中的工作区上限从主屏幕 `SystemParameters.WorkArea` 升级为当前窗口所在显示器的逻辑 DIP 工作区（`Screen.FromHandle(_hwnd).WorkingArea` 结合窗口实时 DPI 换算），解决副屏不同分辨率/缩放比下被主屏尺寸错误截断变形的问题。

#### 🛠️ 修复 Windows「网络与日志」自建 Coord / Relay / Token 自动回弹无法保存（#11）
- **网络配置表单脏状态保护（`MainWindow.xaml`、`MainWindow.xaml.cs`）**：
  - 为 5 个网络配置控件（Coord / Relay / Token 输入框及两个开关）引入 `_wanFormDirty` 脏标记，用户编辑期间后台 `SyncAllFromState()` 不再覆写未保存内容，防止切换输入框或点击保存时内容回弹为官方默认值。
  - 点击「保存网络配置」时先一次性读取全部 5 个控件值，再统一写入状态并持久化。

#### 🔄 跨端更新提示按平台安装包精准触发（macOS / Android / iOS）
- **无本平台安装包时不弹窗（`AppUpdater.swift`、`AppUpdater.kt`、`MobileAppUpdater.swift`）**：
  - 将 macOS、Android、iOS 三端更新检测逻辑与 Windows 对齐，仅当目标 Release 包含当前平台对应的安装包时才判定为有更新，避免单端发布时误向无关平台弹窗。

#### ✨ 精简首页快速连接界面 & macOS 双架构同步打包（#8）
- **移除首页冗余端口输入框（`WorkspaceMainView.swift`、`OpenUUApp.swift`、`MainWindow.xaml`、`MainWindow.xaml.cs`、`AppState.cs`）**：
  - 移除 macOS 与 Windows 首页「快速连接」卡片中的历史遗留独立端口输入框，密码框拉满整行，与 iOS / Android 保持一致（直连仍支持 `域名:端口` / `IP:端口`）。
- **Apple Silicon (`arm64`) + Intel (`x86_64`) 双安装包**：
  - 同步构建并发布 `OpenUU-v0.9.5-macOS-arm64.dmg` 与 `OpenUU-v0.9.5-macOS-x86_64.dmg`。

---

## [v0.9.3] - 2026-12-08

### English

#### 🏷️ Full Beta Version Suffix & Automatic Prerelease Update Detection
- **Unified Prerelease Tag Sync (`scripts/bump-version.sh`, `AppUpdater.swift`, `AppUpdater.cs`, `AppUpdater.kt`, `MobileAppUpdater.swift`)**:
  - Updated `bump-version.sh` to accept full SemVer prerelease strings (e.g. `0.9.3-exp.3`) and automatically sync `prereleaseTag` across macOS, Windows, Android, iOS, and Web.
  - Beta builds now display the full version suffix (e.g. `v0.9.3-exp.3`) with the `BETA` badge and properly detect subsequent Beta (`exp.N`) and Stable updates.

#### 🪟 Detachable Remote Window Floating Toolbar Above Window (macOS & Windows, #13, #17)
- **Double-Chevron Dock/Detach Toggle (`ProxyWindowController.swift`, `ProxyWindow.xaml`, `ProxyWindow.xaml.cs`)**:
  - Added a double-chevron button (`chevron.up.2` / `chevron.down.2` on macOS, crisp vector double-chevron on Windows) to the remote window hover titlebar capsule.
  - Clicking **Move Above (`⌃⌃`)** disables in-window top-edge hover popups—so moving the pointer to remote macOS menu bars (#17) or browser tab bars (#13) is never obstructed—and attaches an independent translucent titlebar pill **outside above the proxy window** (`addChildWindow` non-activating `NSPanel` on macOS; owned transparent tool window on Windows).
  - Dragging the detached pill drags the parent proxy window smoothly; if the window is maximized, fullscreen, or flush against the top of the screen, the pill automatically docks below the window (or centered at the bottom edge) so the top area stays clear.
  - Clicking **Dock Inside (`⌄⌄`)** restores the in-window auto-hide hover capsule, and the preference is persisted across sessions (`UserDefaults` / Windows Registry).

#### 🖱️ Android Physical Mouse Wheel & Hover Support (#7)
- **Physical Mouse Wheel Scrolling (`RemoteWorkspaceView.kt`, `MouseWheelScrollAccumulator.kt`, `OpenUUViewModel.kt`)**:
  - Added a dedicated `PointerEventType.Scroll` handler on the Android remote workspace overlay so USB/Bluetooth mouse wheels scroll remote macOS/Windows content instead of being dropped by the touch-first gesture detector.
  - Converts Compose scroll deltas into discrete line units (`isContinuous = false`) with correct vertical and horizontal axis sign mapping, fractional accumulation for high-resolution wheels, 12 ms burst coalescing/clamping, and existing floating popover hit-testing (anchored at the pointer in Direct/Snug Touch modes or at the remote cursor in Trackpad mode).
  - Brakes active Snug touch momentum cleanly when a wheel event arrives.
- **Physical Mouse Hover Movement (`RemoteWorkspaceView.kt`)**:
  - Forwarded unpressed `PointerType.Mouse` `PointerEventType.Move` events (throttled to ~60 Hz) as remote `MOUSE_MOVE` events, and synced cursor position + viewport auto-pan in Trackpad mode.
- **Unit Tests**:
  - Added `MouseWheelScrollAccumulatorTest` covering vertical/horizontal sign conventions, fractional wheel accumulation, burst coalescing/clamping, direction reversal, and stale timeout reset.

### 简体中文

#### 🏷️ 测试版完整版本号后缀显示与 Beta 自动检测更新修复
- **统一同步 Prerelease 后缀（`scripts/bump-version.sh`、`AppUpdater.swift`、`AppUpdater.cs`、`AppUpdater.kt`、`MobileAppUpdater.swift`）**：
  - 升级 `bump-version.sh` 支持传入完整预发布版本号（如 `0.9.3-exp.3`），自动同步 macOS、Windows、Android、iOS 四端 `prereleaseTag` 及 Web 端版本标识。
  - 测试版现正确显示完整后缀（如 `v0.9.3-exp.3`）与 `BETA` 标签，并能正常检测到后续 Beta（`exp.N`）及正式版更新。

#### 🪟 远程窗口悬浮工具栏支持移至窗口上方外部（macOS & Windows，#13、#17）
- **双层箭头外置/放回切换（`ProxyWindowController.swift`、`ProxyWindow.xaml`、`ProxyWindow.xaml.cs`）**：
  - 在远程窗口悬浮胶囊栏上新增双层箭头按钮（macOS 采用 SF Symbols `chevron.up.2` / `chevron.down.2`，Windows 采用高清矢量双层箭头）。
  - 点击向上双层箭头后，关闭窗口内顶部悬停弹出——鼠标移到远程 Mac 菜单栏（#17）或浏览器顶部标签栏（#13）时彻底不再遮挡——并在代理窗口**正上方外侧**附着独立半透明胶囊子窗口（macOS 使用 `addChildWindow` 非激活 `NSPanel`，Windows 使用 `Owner` 透明工具子窗）。
  - 拖动外置胶囊同样可流畅拖动代理窗口；当窗口最大化、全屏或紧贴屏幕顶端放不下时，外置胶囊自动落到窗口正下方或屏幕底边居中，始终避开顶部交互区。
  - 点击向下双层箭头可随时放回窗口内悬停模式，并自动记忆用户偏好（`UserDefaults` / Windows 注册表）。

#### 🖱️ 安卓端物理鼠标滚轮与悬停移动支持（#7）
- **物理鼠标滚轮滚动（`RemoteWorkspaceView.kt`、`MouseWheelScrollAccumulator.kt`、`OpenUUViewModel.kt`）**：
  - 在安卓远程画面手势层新增独立的 `PointerEventType.Scroll` 监听，修复外接 USB/蓝牙鼠标滚轮事件此前被触控手势层丢弃的问题。
  - 将 Compose 滚轮增量按正确方向映射为非连续行单位（`isContinuous = false`），同时支持纵向与横向滚动、高分辨率小数滚轮累加、12 ms 合并限幅，并复用现有浮窗（Popover）命中逻辑（直点/Snug 模式以指针位置为锚点，触控板模式以远端光标为锚点）。
  - 滚轮触发时自动刹停当前可能正在进行的 Snug 触摸惯性滚动。
- **物理鼠标悬停移动（`RemoteWorkspaceView.kt`）**：
  - 支持将未按下状态下的 `PointerType.Mouse` 悬停移动（约 60 Hz 节流）转发为远端 `MOUSE_MOVE`，并在触控板模式下同步更新远端光标位置与自动平移。
- **单元测试**：
  - 新增 `MouseWheelScrollAccumulatorTest`，覆盖纵/横向符号约定、高分辨率小数累加、快速滚动合并限幅、方向反转与超时重置。

---

## [v0.9.1] - 2026-12-08

### English

#### ⚡ Multi-Mirror Download Acceleration (Cloudflare R2 + Cloudflare CDN + GitHub) & Live Speed-Test UI
- **Dual Cloudflare Acceleration Backends (`deploy/cloudflare-worker/src/index.js`, `scripts/sync-release-r2.sh`)**:
  - Added **Cloudflare R2** release distribution (`GET/HEAD /v1/r2/<tag>/<filename>`) backed by the `openuu-releases` bucket and **Cloudflare CDN Reverse Proxy + Edge Cache** (`GET/HEAD /v1/download/<tag>/<filename>`), both supporting `Range` requests, CORS, and immutable edge caching.
  - Updated `/v1/latest-release` to return all available mirrors in `download_urls` (`Cloudflare R2`, `Cloudflare CDN`, `GitHub`) while defaulting `browser_download_url` to R2 (or CF CDN if unsynced) so legacy clients immediately benefit from accelerated downloads.
  - Configured path-only Workers Routes (`/v1/latest-release*`, `/v1/download/*`, `/v1/r2/*`) so the Hong Kong origin server continues serving the website, `/health`, and coordination services untouched.
- **Client-Side 3-Mirror Speed Test, Automatic Fallback & Animated UI (macOS, Windows, Android, iOS & Rust Core)**:
  - All four native updaters (`AppUpdater.swift`, `AppUpdater.cs`, `AppUpdater.kt`, `MobileAppUpdater.swift`) and `openuu-core` now race **Cloudflare R2**, **Cloudflare CDN**, and **GitHub** concurrently with lightweight `Range` probes, pick the fastest mirror automatically, and seamlessly fall back to remaining mirrors if a download or SHA-256 verification fails.
  - Added live mirror speed-test status panels with native animations (testing pulse → fastest mirror highlight with latency/throughput badge → amber fallback notice) across macOS (SwiftUI), Windows (WPF), Android (Compose), and iOS (SwiftUI, background race with manual re-test), localized in all 10 languages.
- **Official Website Download Mirror Selector (`deploy/cloudflare-worker/public/`)**:
  - Added an interactive 3-mirror speed-test bar above the download cards showing live probe ripples, animated latency count-up, signal bars, automatic fastest-mirror selection, keyboard/click manual mirror switching, and a re-test button across all 10 languages (respecting `prefers-reduced-motion`).

### 简体中文

#### ⚡ 多镜像下载加速（Cloudflare R2 + Cloudflare CDN + GitHub）与可视化测速动效
- **Cloudflare 双通道加速后端（`deploy/cloudflare-worker/src/index.js`、`scripts/sync-release-r2.sh`）**：
  - 新增 **Cloudflare R2** 专属发布桶分发（`GET/HEAD /v1/r2/<tag>/<filename>`）与 **Cloudflare CDN 反代边缘缓存**（`GET/HEAD /v1/download/<tag>/<filename>`），均原生支持 `Range` 断点续传、CORS 与长效不可变缓存。
  - `/v1/latest-release` 接口现在为每个安装包返回 `download_urls` 三路源（`Cloudflare R2`、`Cloudflare CDN`、`GitHub`），并将 `browser_download_url` 默认指向 R2（未同步时自动降级为 CF CDN），旧版客户端无需升级即可直接享受加速。
  - Worker 采用仅接管 `/v1/latest-release*`、`/v1/download/*`、`/v1/r2/*` 的路径路由，完全不影响香港服务器上的官网、`/health` 与寻址服务。
- **客户端三路并发测速、自动故障回退与测速动效（macOS、Windows、Android、iOS & Rust 核心）**：
  - 四端更新器（`AppUpdater.swift`、`AppUpdater.cs`、`AppUpdater.kt`、`MobileAppUpdater.swift`）与 `openuu-core` 更新下载时并发探测 **Cloudflare R2 / Cloudflare CDN / GitHub**，谁最先完成探针即选中谁开始下载；若下载中途出错或 SHA-256 校验不通过，自动依次回退到其余镜像。
  - 四端更新弹窗新增实时测速面板与原生动效（测速脉冲 → 绿色「最快」徽章与延迟/速率展示 → 备用源切换提示），覆盖全部 10 种语言（iOS 支持后台异步测速与手动重测）。
- **官网下载区三路测速与线路切换条（`deploy/cloudflare-worker/public/`）**：
  - 下载卡片上方新增可视化测速条，支持脉冲扫动、延迟数字滚动计数、信号格指示、自动选中最快线路、点击/方向键手动切换节点与重新测速，覆盖全部 10 种语言并遵循 `prefers-reduced-motion`。

---

## [v0.9.0] - 2026-12-07

### English

#### 📱 Snug-Style Mobile Experience (Default on Mobile), Layered Nav Dock & App Library (iOS, Android, Mobile Web, macOS & Windows)
- **Layered Portrait Navigation Capsule (40pt) + Bottom Thumb Input Dock (44pt) (`RemoteWorkspaceViews.swift`, `RemoteWorkspaceView.kt`)**:
  - Redesigned mobile portrait workspaces (`< 600pt/dp`) into a clean **40pt top window-capsule bar** (`‹ Back` + full-width active window capsule with app icon & multi-window count badge + `● RTT ⚙` status/controls pill; tap opens the unified **Opened Windows + App Library** switcher, swipe left/right cycles windows with haptic feedback, eliminating accidental per-tab `✕` closes) and a **44pt bottom thumb input dock** (`Touch Gesture`, `Window Layout`, `Keyboard`, `Right-Click`, `More`).
  - Tablets and wide screens (`≥ 600pt/dp`) use a 3-zone divided bar (`Navigation | Window Tabs | Tools`) showing `✕` only on the active tab.
- **In-Place Physical-Screen Window Fitting — Never Moves Open Windows to a Virtual Display (`MobileViewportCoordinator.swift`, `MobileViewportCoordinator.cs`)**:
  - Both macOS and Windows Hosts now resize focused windows **in place on their existing physical monitor (`visibleFrame`)** with horizontal-center + top-edge anchoring, skipping macOS native Full Screen Spaces safely, yielding automatically whenever the host user manually drags/resizes a window, and persisting original frames & `⌘+`/`⌘-` font-zoom deltas to a crash-safe restoration ledger (`mobile_viewport_restore.json`).
- **Orthogonal Window Layout Mode × Touch Gesture Mode (Default: Snug Mode on Mobile, all 10 languages)**:
  - Mobile clients (Android, iOS, touch-capable Mobile Web) default to **Snug Adaptive Window Fit** paired with **Touch Scroll** (60/120Hz phased pixel inertial scrolling with tap-to-brake), while allowing one-tap switching anytime to **Original Window Layout** (zero host window changes), **Virtual Trackpad**, or **Direct Touch**.
  - Added configurable Snug parameters in both the in-session Control Sheet and Global Settings: `75%–150%` **View Density** (`85% / 100% / 125%` presets + `5%` fine stepper with live logical-width preview), **Short-Screen Policy** (`Proportional Fit` vs `Preserve Width`), **1.5s Debounced Restore on Window Switch** vs **Restore on Disconnect**, **Follow Device Rotation**, **Disconnect Grace Period** (`Immediate / 15s / 60s`), per-app **Keep Original Layout** exclusions, `A− / 100% / A+` font zoom, and one-tap **Restore All Host Windows Now**.
- **Mobile App Library & Chinese Pinyin Search (`HostAppLibraryCatalog.swift`, `WindowCatalog.cs`)**:
  - Full **Running** (live MRU order, pinned favorites, per-app multi-window list including minimized/fullscreen/other-Space windows + New Window / Close / Quit / Force Quit) and **All Apps** (macOS app bundles & Windows Start Menu `.lnk` cold-launch) switcher with built-in **Chinese Pinyin full + initials search** (e.g. `wx` → 微信).
- **Mobile Settings & Update UX Polish (`MainScreen.kt`, `MobileMainView.swift`, `AppUpdater.kt`)**:
  - Fixed top-bar horizontal overflow on narrow phone screens, enlarged the Settings touch target to `36×36`, added a direct **Settings & Logs** shortcut inside the remote workspace Control Sheet, and improved Android in-app update cache bypass (`refresh=1`).

#### 🧭 Redesigned 6-Tab Desktop Sidebar Navigation (macOS & Windows, all 10 languages)
- **Clearer grouping & dedicated Settings page (`OpenUUApp.swift`, `WorkspaceMainView.swift`, `SettingsAndNetworkViews.swift`, `MainWindow.xaml`, `MainWindow.xaml.cs`)**:
  - Reorganized the desktop left sidebar into two clean groups: **Daily Use** (`Remote Control`, `Devices`, `Link Check`) and **Configuration & Management** (`Security & Access`, `Network & Logs`, `Settings`), splitting the former **Security & Quality** tab so language, launch at login, video quality, synergy, and software updates live in a dedicated **Settings** page.

#### 🩺 Plain-Language Link Health Diagnostics & AI Tuning Prompts (macOS, Windows & Rust Core)
- **End-to-end link health inspection (`crates/openuu-core/src/ffi.rs`, `LinkDiagnosticsView.swift`, `LinkDiagnosisEvaluator.cs`)**:
  - Added `DiagProbeRequest` / `DiagProbeResponse` non-evicting link telemetry probing with per-device report caching, dual-end **NAT Type (`Cone NAT` / `Symmetric NAT4` / `UDP Blocked`) + Public IPv6 readiness** badges, plain-language explanations for stutter/latency/blur, and one-click **Copy AI Optimization Prompt** templates for router IPv6/UPnP hole-punching and proxy (`Clash / Mihomo / Surge / Sing-box / v2rayN`) `DIRECT` + Fake-IP bypass rules across all 10 languages.

#### 🐛 Stability & macOS Popover Fix
- Classified WeChat multi-sticker popovers on macOS as non-activating `kind=2` overlays to prevent focus stealing.

### 简体中文

#### 📱 Snug 风格手机交互（手机端默认启用）、分层导航 Dock 与应用资源库（iOS、Android、手机网页端、macOS & Windows）
- **竖屏分层「顶栏 40pt 窗口胶囊 + 底部 44pt 拇指输入 Dock」（`RemoteWorkspaceViews.swift`、`RemoteWorkspaceView.kt`）**：
  - 彻底重构手机竖屏工作台（`< 600pt/dp`）：**顶部 40pt 导航栏**保留 `‹ 返回` + **全宽窗口胶囊**（展示应用图标、窗口标题与多窗口角标，移除易误触的小 `✕`；点击展开「当前打开窗口 + 应用资源库」统一面板，**左右轻扫直接快速切窗**）+ 右侧 `● 延迟 ⚙` 控制胶囊；**底部 44pt 拇指输入 Dock** 集中放置 `触控手势`、`原布局/自适应`、`键盘`、`右键`、`更多`。
  - 平板与宽屏（`≥ 600pt/dp`）采用竖线分隔的三段式导航栏（导航区 `|` 窗口 Tab 区 `|` 工具区），仅在当前激活 Tab 显示关闭 `✕`。
- **原物理屏就地缩放——绝不把打开的窗口挪到虚拟屏（`MobileViewportCoordinator.swift`、`MobileViewportCoordinator.cs`）**：
  - macOS 与 Windows 被控端统一在**窗口当前所在的原物理屏幕 `visibleFrame` 内就地适配手机比例**（水平中心 + 顶边锚定），安全跳过 macOS 原生全屏空间，检测到电脑前用户手动拖拽窗口时自动礼让，并通过防崩溃账本（`mobile_viewport_restore.json`）在切窗、关闭、断开或异常重启后无损还原原尺寸与字号。
- **正交双模式（窗口布局 × 触控手势，手机端默认启用 Snug 模式，覆盖 10 种语言）**：
  - Android、iOS 与触控手机浏览器开箱默认启用 **「Snug 自适应手机窗口」+「单指 60/120 Hz 惯性滚动」**（滑行中轻点急停不误触），并可随时一键切换为 **「保持原窗口布局」**（完全不改动被控端窗口）、**「虚拟触控板」** 或 **「直接触控」**。
  - 会话控制面板与全局设置均支持细调 Snug 参数：`75%–150%` **视野密度**（`85% / 100% / 125%` 预设 + `5%` 步进与实时逻辑宽度预览）、**电脑屏幕高度不足策略**（`等比缩放铺满` vs `优先保持宽度`）、**切窗 1.5s 防抖还原 / 断开统一还原**、**横竖屏旋转跟随**、**断线还原宽限期**（`立即 / 15s / 60s`）、单应用「保持原布局」白名单、`A− / 100% / A+` 远端字号缩放以及一键 **「立即还原被控端所有窗口」**。
- **手机端「应用资源库」与中文拼音搜索（`HostAppLibraryCatalog.swift`、`WindowCatalog.cs`）**：
  - 内置 **「运行中」**（实时 MRU 排序、常用置顶、单应用多窗口含最小化/全屏/跨桌面空间管理及新建/关闭/退出/强退）与 **「全部应用」**（macOS 应用目录与 Windows 开始菜单 `.lnk` 一键冷启动），支持**中文全拼与首字母搜索**（如 `wx` → 微信）。
- **移动端设置入口与更新体验优化（`MainScreen.kt`、`MobileMainView.swift`、`AppUpdater.kt`）**：
  - 修复窄屏首页顶栏挤压问题并将设置按钮热区扩大至 `36×36`，在远端会话控制抽屉中新增直达 **「设置与日志」** 的快捷入口，优化 Android 检查更新缓存绕过体验。

#### 🧭 桌面端左侧导航栏重构为 6 项分区菜单（macOS & Windows，覆盖全部 10 种语言）
- **清晰分区与独立「设置」页（`OpenUUApp.swift`、`WorkspaceMainView.swift`、`SettingsAndNetworkViews.swift`、`MainWindow.xaml`、`MainWindow.xaml.cs`）**：
  - 将 macOS 与 Windows 桌面端左侧菜单统一调整为 **日常使用区**（`远程控制`、`设备列表`、`链路检测`）与 **配置与管理区**（`安全与权限`、`网络与日志`、`设置`），拆解原「安全与画质」页面，让语言、开机自启、画质协同与软件更新一目了然。

#### 🩺 通俗化「链路健康检测」与 AI 调优提示词（macOS、Windows & Rust 核心层）
- **端到端链路探针与白话体检报告（`crates/openuu-core/src/ffi.rs`、`LinkDiagnosticsView.swift`、`LinkDiagnosisEvaluator.cs`）**：
  - 新增 `DiagProbeRequest` / `DiagProbeResponse` 非抢占链路探测，支持按设备记忆检测报告、双端 **NAT 类型（锥形 NAT / 对称型 NAT4 / UDP 受限）+ 公网 IPv6 状态** 对比徽章、白话解读卡顿/高延迟/模糊原因，并提供一键复制 **路由器 IPv6/UPnP 打洞提示词** 与 **代理软件（Clash / Mihomo / Surge / Sing-box / v2rayN）DIRECT 直连分流 + Fake-IP 绕过提示词**（覆盖 10 种语言）。

#### 🐛 稳定性与 macOS 弹窗修复
- 修复 macOS 端微信多表情浮层被误判抢占焦点的问题，归类为非激活 `kind=2` 覆盖层。

---

## [v0.9.0-exp.4] - 2026-12-07 (Beta Pre-release / 测试分支 `feat/snug-mobile-interaction`)

### English

#### 🧭 Redesigned 6-Tab Desktop Sidebar Navigation (macOS & Windows, all 10 languages)
- **Clearer grouping & dedicated Settings page (`OpenUUApp.swift`, `WorkspaceMainView.swift`, `SettingsAndNetworkViews.swift`, `MainWindow.xaml`, `MainWindow.xaml.cs`)**:
  - Reorganized the desktop left sidebar into two clearly separated groups across macOS and Windows:
    - **Daily Use**: **Remote Control**, **Devices**, **Link Check**
    - **Configuration & Management**: **Security & Access** (system permissions / Windows capabilities & service status + trusted devices whitelist), **Network & Logs**, and **Settings** (language, launch at login & auto-host, video quality & capture scheme, synergy/audio, and software updates / Beta channel).
  - Replaced the outdated **Security & Quality** label so language, startup, and update controls are immediately discoverable in **Settings**.

#### 📱 Snug Interaction Enabled by Default on Mobile + README Acknowledgment (Android, iOS & Mobile Web)
- **Default Mobile Snug Experience (`OpenUUModels.kt`, `OpenUUViewModel.kt`, `MobileSessionViewModel.swift`, `web/app.js`)**:
  - Set **Snug Adaptive Window Fit** (in-place physical-screen fitting paired with 60/120Hz one-finger inertial **Touch Scroll**) as the out-of-the-box default on Android, iOS, and touch-capable mobile browsers, while preserving one-tap switching to **Original Window Layout** anytime.
- **Bilingual README Acknowledgment (`README.md`, `README.zh-CN.md`)**:
  - Added an **Acknowledgments** section thanking **Snug** for inspiring OpenUU's mobile interaction design.

### 简体中文

#### 🧭 桌面端左侧导航栏重构为 6 项分区菜单（macOS & Windows，覆盖全部 10 种语言）
- **更清晰的分区与独立「设置」页（`OpenUUApp.swift`、`WorkspaceMainView.swift`、`SettingsAndNetworkViews.swift`、`MainWindow.xaml`、`MainWindow.xaml.cs`）**：
  - 将 macOS 与 Windows 桌面端左侧菜单统一调整为上下两组（中间以轻分割线隔开）：
    - **日常使用区**：**远程控制**、**设备列表**、**链路检测**
    - **配置与管理区**：**安全与权限**（系统权限检查 / Windows 系统能力与后台服务 + 已信任设备白名单）、**网络与日志**、**设置**（界面语言、开机自启与自动被控、画质帧率与采集方案、键鼠音频协同、软件更新与测试版通道）。
  - 移除原先笼统的「安全与画质」命名，让语言、开机自启和检查更新一目了然。

#### 📱 手机端默认启用 Snug 交互方式 + 双语 README 致谢（Android、iOS & 手机网页端）
- **开箱即用 Snug 手机交互（`OpenUUModels.kt`、`OpenUUViewModel.kt`、`MobileSessionViewModel.swift`、`web/app.js`）**：
  - Android、iOS 与触控手机浏览器默认启用 **「Snug 自适应手机窗口」+「单指 60/120 Hz 惯性滚动」**（原物理屏就地适配，不挪动窗口到虚拟屏），同时保留一键切换回「保持原窗口布局」的开关。
- **双语 README 补充致谢（`README.md`、`README.zh-CN.md`）**：
  - 新增「致谢」章节，明确致谢并说明 OpenUU 手机端交互参考了 Snug 的交互方式。

---

## [v0.9.0-exp.3] - 2026-12-07 (Beta Pre-release / 测试分支 `feat/snug-mobile-interaction`)

### English

#### 🛠️ Mobile Settings Button Overflow Fix & Direct In-Session Global Settings Access (Android & iOS)
- **Home Top Bar Anti-Overflow Layout (`MainScreen.kt`, `MobileMainView.swift`)**:
  - Fixed a layout bug on Beta builds where long prerelease version strings (`v0.9.0-exp.x`) combined with the `BETA` tag pushed the right-most Settings button off-screen (`0dp` width) on standard `360–393dp` phone screens.
  - Stacked the version string and `BETA` badge onto a compact subtitle row beneath `"OpenUU"`, added explicit flex weight / layout priority to reserve full right-side space, and enlarged the Settings button touch target to `36×36`.
- **Direct Global Settings Entry Inside Remote Workspace (`RemoteWorkspaceView.kt`, `RemoteWorkspaceViews.swift`)**:
  - Added a settings indicator icon to the portrait top-right status pill (`● 12ms ⚙`) so controls remain obvious even on the App Library screen when the bottom thumb dock is hidden.
  - Added a direct **Settings & Logs** shortcut in both the header and actions list of the in-session Control Sheet, allowing users to adjust advanced Snug parameters, WAN relay settings, or check updates without disconnecting or leaving the remote session.

### 简体中文

#### 🛠️ 修复移动端测试版「设置」按钮被挤出屏幕及远端会话内直达全局设置（Android & iOS）
- **首页顶栏防挤压布局修复（`MainScreen.kt`、`MobileMainView.swift`）**：
  - 修复测试版长版本号（`v0.9.0-exp.x`）叠加 `BETA` 徽标后横向宽度增加，导致在 `360–393dp` 常规手机屏幕上把最右侧「设置」按钮挤出屏幕（宽度变为 `0dp` 无法点击）的问题。
  - 将版本号与 `BETA` 标签下移至 `"OpenUU"` 下方的紧凑副标题行，通过左侧弹性权重 / 右侧高布局优先级锁定右侧空间，并将设置按钮触控热区扩大至 `36×36`。
- **远端工作区内直达「设置与日志」（`RemoteWorkspaceView.kt`、`RemoteWorkspaceViews.swift`）**：
  - 在竖屏顶栏右上角状态胶囊中新增调节图标提示（`● 12ms ⚙`），即使停留在隐藏底部栏的「应用库」页面也能一眼找到控制入口。
  - 在会话控制抽屉顶部与操作列表中新增 **「设置与日志」** 快捷入口，无需断开远控或退回首页即可直接修改 Snug 进阶参数、自定义中继配置或检查更新。

---

## [v0.9.0-exp.2] - 2026-12-07 (Beta Pre-release / 测试分支 `feat/snug-mobile-interaction`)

### English

#### 📱 Layered Mobile Workspace Bar, In-Place Physical-Screen Fitting & Orthogonal Snug Controls (iOS, Android, Mobile Web, macOS & Windows)
- **Layered Portrait Navigation Capsule + Bottom Thumb Input Dock (`RemoteWorkspaceViews.swift`, `RemoteWorkspaceView.kt`)**:
  - Redesigned the mobile portrait workspace (`< 600pt/dp`) from a single crowded strip into a clean **40pt top window-capsule bar** (`‹ Back` + full-width active window capsule with app icon & multi-window count badge + `● RTT` status pill, removing cramped per-tab `✕` buttons to eliminate accidental window closes; tap opens the unified **Opened Windows + Running/All Apps Switcher**, swipe left/right cycles windows with haptic feedback) and a **44pt bottom thumb input dock** (`Touch Gesture`, `Window Layout`, `Keyboard`, `Right-Click`, `More`).
  - Tablets and wide screens (`≥ 600pt/dp`) use a 3-zone divided single bar (`Navigation | Window Tabs | Tools`) showing `✕` only on the active tab.
- **In-Place Physical-Screen Window Fitting — Never Moves Open Windows to a Virtual Display (`MobileViewportCoordinator.swift`, `MobileViewportCoordinator.cs`, `OpenUUApp.swift`)**:
  - Removed automatic virtual-display creation and cross-display relocation for mobile viewport sessions on macOS; both macOS and Windows now resize the focused window **in place on its existing physical monitor (`visibleFrame`)**, anchoring horizontal center + top edge, skipping macOS native Full Screen Spaces safely, and automatically yielding (`userOverridden`) whenever the host user manually drags/resizes a window at the computer.
- **Orthogonal Window Layout Mode × Touch Gesture Mode + Snug Configurable Parameters (all 10 languages)**:
  - Decoupled **Window Layout Mode** (`Original Layout` — zero host window changes vs `Snug Fit` — in-place mobile aspect fitting with crash-safe restoration) from **Touch Gesture Mode** (`Touch Scroll` 60/120Hz inertia / `Trackpad` / `Direct Touch`).
  - Added Snug parameters across Session Sheet & Global Settings: `75%–150%` **View Density** (`Compact 85% / Standard 100% / Large 125%` presets + `5%` fine stepper with live logical-width preview), **Short-Screen Policy** (`Proportional Fit` vs `Preserve Width`), **1.5s Debounced Restore on Window Switch** vs **Restore on Disconnect**, **Follow Device Rotation**, **Disconnect Grace Period** (`Immediate / 15s / 60s`), per-app **Keep Original Layout** exclusions, and a one-tap **Restore All Host Windows Now** button.
- **Android Beta Update UX Fix (`AppUpdater.kt`, `MainScreen.kt`)**:
  - Switching update channel or tapping **Check Now** now appends `refresh=1` to bypass the 60s edge cache and automatically dismisses the Settings bottom sheet before presenting the update install dialog.

#### 🩺 Link Health Diagnostics: Per-Device Caching, NAT/IPv6 Badges & One-Click AI Tuning Prompts (macOS & Windows)
- **Explicit check flow & per-device report memory (`LinkDiagnosticsView.swift`, `OpenUUApp.swift`, `MainWindow.xaml.cs`, `AppState.cs`)**:
  - Cached link health reports per device across tab/device switches with last-checked timestamps and explicit **Start Check / Run Again** triggers.
  - Added side-by-side local & remote **NAT Type (`Cone NAT` / `Symmetric NAT4` / `UDP Blocked`) + Public IPv6 readiness** badges, plus one-click **Copy AI Optimization Prompt** templates for router IPv6/UPnP/NAT1 hole-punching and proxy (`Clash / Mihomo / Surge / Sing-box / v2rayN`) `DIRECT` + TUN Fake-IP bypass rules across all 10 languages.

### 简体中文

#### 📱 移动端分层胶囊导航栏 + 底部拇指 Dock、原物理屏就地缩放与正交 Snug 参数（iOS、Android、手机网页端、macOS & Windows）
- **竖屏分层「顶栏窗口胶囊 + 底部拇指输入 Dock」重设计（`RemoteWorkspaceViews.swift`、`RemoteWorkspaceView.kt`）**：
  - 彻底重构手机竖屏（`< 600pt/dp`）原本挤成一排的单行顶栏：**顶部 40pt 导航栏**仅保留 `‹ 返回` + **占满宽度的当前窗口胶囊**（展示应用图标、窗口标题与多窗口数量角标，移除常驻小 `✕` 杜绝误触关窗；点击展开「当前打开窗口 + 运行中/全部应用」统一面板，**左右轻扫胶囊直接快速切窗**）+ 右侧 `● 延迟` 胶囊；**底部 44pt 拇指输入 Dock** 集中放置 `✋ 触控手势`、`📐 原布局/自适应`、`⌨ 键盘`、`🖱 右键`、`⋯ 更多`。
  - 平板与宽屏（`≥ 600pt/dp`）采用竖线分隔的三段式单行栏（导航区 `|` 窗口 Tab 区 `|` 工具区），且仅在当前激活 Tab 显示关闭 `✕`。
- **原物理屏就地缩放——绝不把打开的窗口挪到虚拟屏（`MobileViewportCoordinator.swift`、`MobileViewportCoordinator.cs`、`OpenUUApp.swift`）**：
  - 移除 macOS 手机模式下创建虚拟显示器及跨屏挪动窗口的逻辑；macOS 与 Windows 统一在**窗口当前所在的原物理屏幕 `visibleFrame` 内就地调整尺寸并保持水平中心 + 顶边锚定**，安全跳过 macOS 原生全屏空间窗口，并在检测到电脑前用户手动拖拽窗口时自动放手不覆盖。
- **正交双模式（窗口布局 × 触控手势）与 Snug 可配置参数（覆盖全部 10 种语言）**：
  - 将 **「窗口布局模式」**（`保持原窗口布局` vs `Snug 自适应手机窗口`）与 **「触控手势模式」**（`单指 60/120Hz 惯性滚动` / `触控板` / `直接触控`）完全解耦，可任意自由组合。
  - 新增会话快捷与全局 Snug 参数：`75%–150%` **视野密度**（`紧凑 85% / 标准 100% / 大字 125%` 预设 + `5%` 细调与实时逻辑宽度预览）、**电脑屏幕高度不足策略**（`等比缩放铺满无黑边` vs `优先保持窗口宽度`）、**切窗 1.5s 防抖还原 vs 断开统一还原**、**横竖屏旋转自动跟随**、**断线还原宽限期**（`立即 / 15s / 60s`）、单应用「始终保持原布局」白名单及 **「立即还原被控端所有窗口」** 一键恢复按钮。
- **Android 测试版检查更新体验优化（`AppUpdater.kt`、`MainScreen.kt`）**：
  - 切换更新通道或点击「立即检查」时自动附带 `refresh=1` 绕过 60 秒边缘缓存，并在弹出更新对话框前自动收起设置抽屉避免遮挡。

#### 🩺 链路健康检测升级：按设备缓存报告、双端 NAT/IPv6 徽章与一键复制 AI 调优提示词（macOS & Windows）
- **按设备记忆体检结果与显式开始/重测流程（`LinkDiagnosticsView.swift`、`OpenUUApp.swift`、`MainWindow.xaml.cs`、`AppState.cs`）**：
  - 支持在切换设备或标签页后保留每台设备的上次检测报告与时间戳，点击「开始检测 / 重新检测」按需发起非抢占探测。
  - 新增本机与被控端 **NAT 类型（锥形 NAT / 对称型 NAT4 / UDP 受限）+ 公网 IPv6 状态** 对比徽章，并提供面向桌面 AI Agent 与对话式 AI 的 **一键复制路由器 IPv6/UPnP 打洞提示词** 与 **代理软件（Clash / Mihomo / Surge / Sing-box / v2rayN）DIRECT 直连分流 + Fake-IP 绕过提示词**（覆盖全部 10 种语言）。

---

## [v0.9.0-exp.1] - 2026-12-07 (Beta Pre-release / 测试分支 `feat/snug-mobile-interaction`)

### English

#### 📱 Snug-Style Mobile "Touch Fit Mode", 60/120Hz Inertial Scroll & App Library (iOS, Android, Mobile Web, macOS & Windows)
- **Adaptive Mobile Touch Fit Mode (`MobileViewportCoordinator.swift`, `MobileViewportCoordinator.cs`, `proto/openuu.proto`)**:
  - **macOS Host (`2× HiDPI` virtual display fitting)**: Dynamically provisions a `2× HiDPI` virtual display (`CGVirtualDisplay`, bypassing `2x - 1` logical sizes where macOS disables Retina) matched to the phone/tablet portrait or landscape viewport (`360–960 pt` width with `mobileMenuBarAllowance = 44 pt`), moves & resizes focused app windows onto the mobile viewport without physical screen flicker, prevents Dock drift onto the virtual display, and anchors viewport height to the full canvas when the mobile software keyboard opens so the host avoids resize oscillation while keeping the focused input visible.
  - **Windows Host & `SYSTEM` Service (driverless proportional fitting)**: Proportionally fits target windows (`SetWindowPos` / `SW_RESTORE`) to the phone aspect ratio with zero kernel drivers across both interactive user sessions and `OpenUUService` (`--service-host`), skipping borderless/fullscreen games and non-resizable dialogs safely.
  - **Crash-safe restoration ledger (`mobile_viewport_restore.json`)**: Persists original window geometry (`frame` + display ID / monitor state) and net `⌘+`/`⌘-` (`Ctrl++`/`Ctrl+-`) font zoom step deltas on disk, restoring every window cleanly on app switch, window close, session disconnect, or next Host launch after an unexpected crash.
- **Native-feel Touch Gesture Engine & Quick HUD Controls (iOS, Android & Mobile Web)**:
  - **Three touch modes**: Defaults to **Touch Fit Mode** on desktop hosts (auto-selecting **Direct Touch** when controlling Android hosts), alongside **Trackpad** and **Direct Touch**.
  - **1:1 phased pixel scrolling & 60/120Hz momentum**: Single-finger drag drives continuous pixel-level phased scroll events (`began` / `changed` / `ended` + momentum `began` / `changed` / `ended` with sub-pixel remainder accumulation on macOS & Windows) via `CADisplayLink` (iOS), `withFrameNanos` (Android), and `requestAnimationFrame` (Mobile Web). Tapping during momentum coasting brakes scrolling immediately without triggering an accidental click; pinch-to-zoom engages two-finger pan while zoomed in, and long-press triggers drag or two-finger tap right-click.
  - **Typography & clarity controls**: Added `A−` / `100%` / `A+` remote app font zoom buttons and **Compact / Standard / Large Text** logical width presets directly in the mobile control HUD across all 10 languages.
- **Mobile App Library & Chinese Pinyin Search (`HostAppLibraryCatalog.swift`, `WindowCatalog.cs`, `RemoteWorkspaceViews.swift`, `RemoteWorkspaceView.kt`)**:
  - Upgraded the mobile switcher into a full **App Library** with **Running** (ordered by live MRU `⌘Tab` / Z-order, pinned favorites, and expandable per-app window lists covering minimized, fullscreen, and other-Space windows plus **New Window / Close / Quit / Force Quit** actions) and **All Apps** (scanning `/Applications`, `/System/Applications`, `~/Applications` on macOS and Start Menu `.lnk` shortcuts via a pure managed binary ShellLink parser on Windows for instant cold-launch), with built-in **Chinese Pinyin full + initials search** (e.g. `wx` / `weixin` → 微信) on both iOS and Android.

#### 🩺 Plain-Language Link Health Diagnostics (macOS, Windows & Rust Core)
- **End-to-end link health inspection (`crates/openuu-core/src/ffi.rs`, `LinkDiagnosticsView.swift`, `LinkDiagnosisEvaluator.cs`)**:
  - Added `DiagProbeRequest` / `DiagProbeResponse` telemetry probing (`openuu_diagnose_active_session` and non-evicting standalone `openuu_diagnose_target`) evaluating path mode (Direct LAN / WAN P2P / Relay), RTT & jitter stability, packet loss/retransmits, encoder/decoder frame pacing, and visual clarity with plain-language explanations and actionable tuning recommendations across macOS and Windows (all 10 languages).

### 简体中文

#### 📱 Snug 风格手机「触摸铺满」模式、60/120Hz 单指惯性滚动与应用资源库（iOS、Android、手机网页端、macOS & Windows）
- **自适应手机「触摸铺满」视口引擎（`MobileViewportCoordinator.swift`、`MobileViewportCoordinator.cs`、`proto/openuu.proto`）**：
  - **macOS 被控端（`2× HiDPI` 虚拟屏无闪烁铺满）**：按手机/平板实时横竖屏可用视口（逻辑宽度 `360–960 pt`，预留 `44 pt` 顶部菜单栏安全区并自动避开会导致 Retina 失效的 `2x - 1` 尺寸）动态配置 `2× HiDPI` 虚拟显示器，将目标应用窗口平滑迁入并铺满手机屏幕（物理屏幕零闪烁，且自动防止 macOS 程序坞漂移至虚拟屏）；手机软键盘弹出时自动锚定全画布高度，避免被控端窗口反复缩放抖动。
  - **Windows 被控端与 `SYSTEM` 系统服务（免驱等比适配）**：无需安装任何内核虚拟显卡驱动，在普通桌面模式与 `OpenUUService` 后台服务模式下按手机宽高比自动等比调整目标窗口尺寸（自动跳过全屏独占游戏与固定尺寸弹窗）。
  - **崩溃自愈窗口与字号还原账本（`mobile_viewport_restore.json`）**：落盘记录被接管窗口的原始位置尺寸与 `⌘+`/`⌘-`（`Ctrl++`/`Ctrl+-`）字号缩放净步数，在切换应用、关闭窗口、断开远控或进程异常重启后自动无损还原桌面现场。
- **原生级单指手势引擎与清晰度/字号调节（iOS、Android & 手机浏览器端）**：
  - **三种触控模式自由切换**：连接桌面端时默认启用 **「触摸铺满」**（连接 Android 被控端时自动使用「直接触控」），并可随时切换「触控板」与「直接触控」。
  - **单指 1:1 像素级相位滚动与 60/120Hz 惯性滑行**：单指上下左右滑动直驱像素级连续滚轮相位事件（macOS/Windows 均支持亚像素余数累积与原生滚动/惯性相位），由 iOS `CADisplayLink`、Android `withFrameNanos` 与 Web `requestAnimationFrame` 驱动高刷惯性滑行；惯性滚动途中轻点屏幕立即刹停且绝不误触点击；双指捏合放大后支持双指平移画布，长按拖拽，双指轻点触发右键。
  - **远端字号与清晰度档位**：控制面板内置 `A−` / `100%` / `A+` 远端应用字号缩放与 **「紧凑 / 标准 / 大字清晰」** 三档逻辑视口宽度预设（覆盖全部 10 种语言）。
- **手机端「应用资源库」与中文拼音/首字母搜索（`HostAppLibraryCatalog.swift`、`WindowCatalog.cs`、`RemoteWorkspaceViews.swift`、`RemoteWorkspaceView.kt`）**：
  - 全面升级手机端应用切换器为 **「运行中」+「全部应用」** 双栏资源库：支持实时 MRU（`⌘Tab` / Z 序）最近使用排序、常用置顶、展开管理单应用的全部子窗口（含最小化、全屏及其他桌面空间窗口）以及 **新建窗口 / 关闭窗口 / 退出 / 强制退出** 操作；「全部应用」支持扫描 macOS 应用目录与 Windows 开始菜单快捷方式（纯托管 `.lnk` 解析）一键冷启动未运行软件，并在 iOS 与 Android 端内置**中文全拼与首字母搜索**（如输入 `wx` 即可秒搜「微信」）。

#### 🩺 通俗化「链路健康检测」与画质调优诊断（macOS、Windows & Rust 核心层）
- **端到端链路探针与白话诊断报告（`crates/openuu-core/src/ffi.rs`、`LinkDiagnosticsView.swift`、`LinkDiagnosisEvaluator.cs`）**：
  - 新增 `DiagProbeRequest` / `DiagProbeResponse` 实时与独立非抢占探测（`openuu_diagnose_active_session` / `openuu_diagnose_target`），对直连/P2P/中继路径模式、时延与抖动稳定性、丢包重传、编解码帧率节奏及画面清晰度进行分级评估，在 macOS 与 Windows 客户端（全部 10 种语言）输出通俗易懂的原因解读与一键优化建议。

---

## [v0.8.3] - 2026-12-07

### English

#### 🚀 Launch at Login & Auto-Start Host Mode on Launch (macOS & Windows)
- **macOS Launch at Login (`apps/macos/Sources/OpenUUApp/Shared/LaunchAtLoginManager.swift`, `App/OpenUUApp.swift`, `Views/SettingsAndNetworkViews.swift`)**:
  - Added native **Launch at Login** support in **Settings** powered by `SMAppService.mainApp` (with `.requiresApproval` state detection and a quick shortcut to **System Settings → Login Items**), automatically falling back to `~/Library/LaunchAgents/ren.onekb.openuu.autostart.plist` for unbundled or ad-hoc builds.
- **Cross-platform "Auto-Start Host Mode on Launch" (macOS & Windows, all 10 languages)**:
  - Placed a dedicated **Auto-Start Host Mode on Launch** toggle directly beneath **Launch at Startup / Login** on both macOS and Windows.
  - **macOS**: Automatically enables Host Mode on app launch once required Screen Recording (or Direct Window Capture) and Accessibility permissions are granted, making unattended Macs ready for remote control right after login.
  - **Windows (System Service & Standalone/Portable modes)**: Works in both modes — controls whether `OpenUUService` automatically brings up the `SYSTEM` Host worker on startup, or automatically starts Host Mode when launching `OpenUU.exe` in standalone/portable mode.
- **Unified Windows Launch-at-Startup control (`apps/windows/OpenUUApp/Service/WindowsServiceManager.cs`, `App/AppState.cs`, `Views/MainWindow.xaml`)**:
  - Added an explicit **Launch at Startup** toggle above the auto-host option: switches `OpenUUService` between `SERVICE_AUTO_START` and `SERVICE_DEMAND_START` when System Service is installed, and manages a `HIGHEST`-privilege Task Scheduler logon task (`OpenUUAutoStart`, with `HKCU\Run` fallback for non-admin runs) in standalone/portable mode so elevated apps start cleanly at logon without `HKCU\Run` silently skipping them. Standalone startup entries are automatically cleaned up when installing the System Service.

### 简体中文

#### 🚀 macOS 开机自启与全桌面端「启动后自动开启被控远程」（macOS & Windows）
- **macOS 开机自动启动（`apps/macos/Sources/OpenUUApp/Shared/LaunchAtLoginManager.swift`、`App/OpenUUApp.swift`、`Views/SettingsAndNetworkViews.swift`）**：
  - 在 macOS 设置页新增原生 **「开机自动启动」** 开关，优先调用 `SMAppService.mainApp`（原生接入系统登录项，支持检测「待系统批准」状态并提供一键直达 **系统设置 → 登录项** 按钮），并在非正式签名或开发构建环境下自动回退至 `~/Library/LaunchAgents/ren.onekb.openuu.autostart.plist`。
- **双桌面端新增「启动后自动开启被控远程」（macOS & Windows，同步覆盖全部 10 种语言）**：
  - 在 macOS 与 Windows 的开机自启开关下方统一新增 **「启动后自动开启被控远程」** 独立开关。
  - **macOS**：勾选后，应用启动时若已具备屏幕录制（或窗口直采）与辅助功能权限，将自动开启被控远程待机，实现重启登录后免手动介入即可远程连接。
  - **Windows（同时支持系统服务模式与独立/便携模式）**：无论是否安装 `SYSTEM` 后台系统服务均可勾选——服务模式下控制 `OpenUUService` 启动后是否自动开启被控就绪；独立/便携模式下则在 `OpenUU.exe` 启动时自动开启本机被控模式。
- **Windows 统一开机自启管理（`apps/windows/OpenUUApp/Service/WindowsServiceManager.cs`、`App/AppState.cs`、`Views/MainWindow.xaml`）**：
  - 在自动开启被控开关上方新增 **「开机自动启动」** 开关：已安装后台系统服务时直接切换 `OpenUUService` 的启动类型（`SERVICE_AUTO_START` ↔ `SERVICE_DEMAND_START`）；独立/便携模式下使用计划任务（`OpenUUAutoStart` + `/RL HIGHEST`，非管理员回退至 `HKCU\Run`）避免高权限应用被注册表 `Run` 静默跳过，且安装系统服务时会自动清理独立模式自启项。

---

## [v0.8.1] - 2026-12-07

### English

#### 🛡️ Windows `SYSTEM` Background Service: Lock-Screen Unlock (#12), UAC Secure Desktop & Boot Auto-Start (#9)
- **Dual-process `LocalSystem` service architecture (`apps/windows/OpenUUApp/Service/`)**:
  - Added `OpenUUService` (`OpenUU.exe --service`), a pure-Win32 Session 0 SCM supervisor with automatic crash-recovery actions that tracks the active interactive session (`WTSGetActiveConsoleSessionId` + `SERVICE_CONTROL_SESSIONCHANGE`) and spawns a headless `NT AUTHORITY\SYSTEM` Host worker (`OpenUU.exe --service-host`) inside Session 1 (`winsta0\default`).
  - Exposes an ACL-protected Named Pipe (`\\.\pipe\OpenUU.HostService.v1`) so the user-session WPF GUI seamlessly attaches to, monitors, and configures the background `SYSTEM` Host without port conflicts, displaying a dedicated **`🛡 System Service`** badge on Home and full lifecycle controls (install / start / restart / uninstall + boot auto-start toggle) in **Settings** across all 10 languages.
- **Lock-screen (`Win+L` / `LogonUI`) password entry & UAC secure desktop control (`apps/windows/native/openuu_win_media.cpp`, `Host/InputInjector.cs`)**:
  - Added automatic `WinSta0\Default` ↔ `WinSta0\Winlogon` input-desktop tracking (`OpenInputDesktop` + `SetThreadDesktop`) in both the native DXGI/GDI screen capturer and the Win32 `SendInput` worker thread, recreating DXGI Desktop Duplication cleanly across desktop switches with instant single-tick GDI fallback so `LogonUI` and UAC elevation dialogs never turn black (#12).
  - Enabled `SoftwareSASGeneration` policy and Session 0 `SendSAS(FALSE)` invocation so clicking or waking the Windows lock-screen wallpaper reliably reveals the password/PIN box for remote unlock, while blocking stray Single-App Window clicks while a secure desktop is active.
- **Zero-friction setup, identity migration & in-app update integration (`apps/windows/installer/OpenUU.iss`, `Shared/AppUpdater.cs`)**:
  - Added an optional *"Install Windows Service"* task to the Inno Setup installer (`OpenUU-*-Windows-x64-Setup.exe`), automatic one-time migration of `%APPDATA%\OpenUU\identity.json` (preserving the existing 9-digit Device Code, keys, and trusted peers) and `windows_prefs.json` into `C:\ProgramData\OpenUU`, clean UDP `39481` handover on CLI service install, and automatic `sc stop` / `sc start` service handling during in-app updates.

#### ⚡ Coordinator D1 Efficiency & Security Hardening (`deploy/cloudflare-worker`)
- **~89% lower Cloudflare D1 heartbeat writes**: Optimized heartbeat persistence with non-indexed updates and server-side write throttling while keeping real-time online presence accurate.
- **Signaling hardening**: Hardened per-IP/device rate limiting, legacy PIN proof fallback compatibility, and race-free background persistence.

### 简体中文

#### 🛡️ Windows `SYSTEM` 后台系统服务：修复锁屏黑屏与输密码解锁 (#12)、支持 UAC 安全桌面与开机自启 (#9)
- **Session 0 + Session 1 双进程 `SYSTEM` 服务架构（`apps/windows/OpenUUApp/Service/`）**：
  - 新增纯 Win32 实现的 Windows 系统服务 `OpenUUService`（`OpenUU.exe --service`，含崩溃自动重启恢复策略），在 Session 0 实时跟踪当前活动桌面会话（`WTSGetActiveConsoleSessionId` + `SERVICE_CONTROL_SESSIONCHANGE`），并以 `NT AUTHORITY\SYSTEM` 权限在活动会话（Session 1 `winsta0\default`）拉起无界面被控工作进程（`OpenUU.exe --service-host`）。
  - 通过受 ACL 保护的本地命名管道（`\\.\pipe\OpenUU.HostService.v1`）与桌面端 WPF 界面无缝联动：GUI 首页实时展示 **「🛡 系统服务」** 状态徽章，设置页（全部 10 种语言）提供一键安装并启用、启动、重启、卸载服务以及「开机自动就绪等待远控」开关。
- **锁屏壁纸唤醒、密码框输入解锁与 UAC 弹窗控制（`apps/windows/native/openuu_win_media.cpp`、`Host/InputInjector.cs`）**：
  - 在原生 DXGI/GDI 采集线程与 `SendInput` 注入线程中同步实现 `WinSta0\Default` ↔ `WinSta0\Winlogon` 活动输入桌面自动跟随（`OpenInputDesktop` + `SetThreadDesktop`），桌面切换时自动重建 DXGI 并在首帧无缝衔接 GDI 捕获，彻底解决 `Win+L` 锁屏点击壁纸后黑屏、无法显示密码框及无法输入密码的问题（#12），并原生支持远程点击 UAC 提权确认框。
  - 自动配置 `SoftwareSASGeneration` 策略并支持由 Session 0 触发 `SendSAS(FALSE)` 唤醒锁屏登录框；同时在锁屏/安全桌面激活期间自动拦截单应用窗口误触并给出明确提示。
- **平滑安装迁移与在线更新兼容（`apps/windows/installer/OpenUU.iss`、`Shared/AppUpdater.cs`）**：
  - Inno Setup 安装向导（`OpenUU-*-Windows-x64-Setup.exe`）新增「安装后台系统服务」勾选项；首次启用系统服务时自动将 `%APPDATA%\OpenUU\identity.json` 与 `windows_prefs.json` 迁移至 `C:\ProgramData\OpenUU`（原设备码、密钥、访问密码与信任设备完全不变），CLI 安装前自动通知旧 GUI 释放 `39481` 端口，且应用内自动更新会自动启停 `OpenUUService`。

#### ⚡ 寻址信令服务 D1 写入优化与安全加固（`deploy/cloudflare-worker`）
- **D1 心跳写入量降低约 89%**：通过非索引列更新与服务端写入节流大幅降低 Cloudflare D1 `rows_written` 消耗，同时保持设备在线状态实时准确。
- **鉴权与持久化加固**：加固接口限流策略、旧版客户端 PIN 校验兼容回退及无竞态后台异步持久化。

---

## [v0.8.0] - 2026-12-05

### English

#### 🌐 Official Browser Web Client (Zero Extra Servers · Direct WebRTC P2P · Independent Pop-Out Windows & PWA)
- **Zero-install Web Client (`https://openuu.1kb.ren/web/` & `OpenUU-v0.8.0-Web-Client.zip`)**:
  - **Hybrid Scheme B transport (`crates/openuu-core/src/webrtc_p2p.rs`, `crates/openuu-web`)**: Reuses existing `openuu-relay` via a pure-Rust `iroh` WASM core (with custom RFC 9001 QUIC packet/header protection on `rustls-rustcrypto`) for instant Ed25519 + PIN knocking, then races a pure-Rust `str0m` WebRTC DataChannel P2P upgrade (`openuu-ctrl` + `openuu-media`). On LAN, IPv6, and Cone NAT, media/input runs directly over P2P UDP (`0` relay bandwidth); on double Symmetric NAT, sessions fall back smoothly to `iroh-relay` with zero extra TURN/signaling servers required.
  - **Independent Pop-Out OS Windows, Document PiP & Desktop PWA**:
    - Pop any remote app or Full Desktop out into standalone OS windows (`window.open`) with 1:1 matched remote window dimensions, live drag-to-resize syncing, automatic child pop-out spawning when opening secondary windows from an already detached window, and clean docked-tab lifecycle (hiding detached tabs from the main bar, raising existing detached windows on sidebar click, and auto-docking back on close).
    - Separate `kind == 1` secondary windows (e.g. mail/chat/viewer sub-windows) open in independent tabs with 16×16 app logos, while `kind == 2` transient context menus/popovers render in place over their parent window.
    - Supports Always-on-Top Document Picture-in-Picture (Chromium 116+) with live resize sync, plus optional one-click Chrome/Edge PWA installation (`window-controls-overlay`) for clean address-bar-free windows.
  - **WebCodecs Hardware Decoding & Self-Healing Video Pipeline**:
    - Per-window `VideoDecoder` (H.264 + Retina/4K HEVC with true SPS `profile_tier_level` parsing and automatic H.264 fallback) and `AudioDecoder` + Web Audio API stereo playback with host-mute toggle.
    - Host WebRTC backpressure threshold raised to `1 MiB` with throttled automatic `RequestKeyframe` recovery on P-frame shedding, paired with popup `requestAnimationFrame` + `VideoFrame.clone()` VSync presentation, 650ms keyframe retries, 1.5s output-stall decoder resets, and click/focus stale-frame watchdogs so Full Desktop and pop-out windows stay responsive.
  - **Refined Obsidian Desktop UI**: Redesigned Connect Hub, Workbench, and Pop-Out Window with a neutral obsidian desktop-utility palette (`#09090b` / `#111113`), crisp inline SVG icons, macOS segmented controls, compact live toolbar, and tactile hardware keycap shortcuts (`⌘W` / `⌘C` / `⌘V` / `⌘Tab` / `⌘Space` / `Esc`) with native CJK IME and drag-and-drop file transfer.

#### 🔄 Stable / Beta Update Channel Selector & LAN Discovery Reliability
- **Dual-channel in-app updater (macOS / Windows / Android / iOS / Coord Worker)**:
  - Extended `GET /v1/latest-release` with `?channel=stable|beta` and upgraded SemVer comparison across Rust core and all four native clients to full SemVer 2.0.0 prerelease precedence (`0.7.x < 0.8.0-exp.N < 0.8.0`).
  - Added a persistent **Update Channel (`Stable (Recommended)` / `Beta (Experimental)`)** selector in Settings across all 10 languages, plus a dedicated orange **`BETA`** capsule badge whenever running or previewing a prerelease build.
- **TUN-resilient LAN P2P candidate gathering**:
  - Enumerates physical OS network interfaces directly via `if-addrs` and parallelizes STUN lookups so active TUN/VPN proxies (e.g. Clash/Surge) no longer hide real LAN IPv4/IPv6 addresses from P2P direct racing.

### 简体中文

#### 🌐 浏览器网页客户端正式版（零新增服务器 · WebRTC P2P 直连升级 · 独立弹出窗口与桌面 PWA）
- **免安装网页客户端正式上线（`https://openuu.1kb.ren/web/` 及静态托管包 `OpenUU-v0.8.0-Web-Client.zip`）**：
  - **零新增服务器的混合直连架构（`crates/openuu-core/src/webrtc_p2p.rs`、`crates/openuu-web`）**：网页端通过纯 Rust `iroh` WASM 内核（含基于 `rustls-rustcrypto` 的 RFC 9001 QUIC 加密）复用现有中继完成 Ed25519 + PIN 敲门鉴权，随后与宿主内置纯 Rust `str0m` 引擎并发竞速升级 WebRTC DataChannel P2P 直连（`openuu-ctrl` + `openuu-media`）。局域网、公网 IPv6 与普通宽带下音视频及键鼠全走纯 UDP 点对点直连（0 中转带宽）；双对称 NAT 自动平滑回退既有加密中继，无需额外搭设信令或 TURN 服务器。
  - **多窗口独立弹出、置顶小窗（PiP）与可选桌面 PWA**：
    - 支持将任意远端软件或整屏桌面一键拆出为本机独立窗口（`window.open`），新窗口 1:1 匹配被控端尺寸并支持拖边实时同步缩放；在独立窗口内打开二级窗口时继续以独立窗口弹出；已拆出窗口自动从主标签栏隐藏，再次点击左侧列表直接前置聚焦，关窗自动收回主标签页。
    - 严格区分窗口拓扑：应用内二级正常窗口（`kind == 1`，如 QQ 邮件、独立聊天窗/看图窗）自动分 Tab 打开并展示 16×16 应用 Logo；右键菜单/临时浮层（`kind == 2`）原位叠加在父窗口内。
    - 支持 Chrome/Edge 116+ 置顶文档画中画（Document PiP，支持拖边缩放同步），以及一键安装为桌面 PWA（`window-controls-overlay`）彻底隐藏独立窗地址栏。
  - **WebCodecs 硬件解码与画面自愈链路**：
    - 支持逐窗口 H.264 / HEVC（解析真实 SPS `profile_tier_level`，原生兼容 2K/Retina/4K 高分屏并在不支持时自动回退 H.264）硬解与 48kHz 立体声远程音频播放（支持控制被控端静音）。
    - 主机端 WebRTC 媒体背压阈值提升至 `1 MiB` 并在丢 P 帧时自动触发节流 `RequestKeyframe` 关键帧恢复；网页端配合独立窗 `requestAnimationFrame` + `VideoFrame.clone()` 垂直同步渲染、650ms 关键帧重试、1.5s 解码停滞自复位以及点击/聚焦画面自愈看门狗，彻底解决整屏桌面与独立窗口点击透传但画面定格的问题。
  - **全新黑曜石极简桌面风界面**：重构连接页、工作台与独立弹出窗视觉（`#09090b` / `#111113` 中性深色体系、统一线框矢量 SVG 图标、macOS 分段控件、连接态精简图标工具栏与实体键帽风快捷按键栏），支持原生中文输入法直打、剪贴板双向同步与拖拽传文件。

#### 🔄 稳定版 / 测试版（Beta）双更新通道与局域网穿透增强
- **全平台更新通道切换（macOS / Windows / Android / iOS / 寻址服务）**：
  - 寻址服务 `GET /v1/latest-release` 新增 `?channel=stable|beta`，Rust 核心与四端原生客户端全面升级至完整 SemVer 2.0.0 预发布版本比对（`0.7.x < 0.8.0-exp.N < 0.8.0`，Beta 用户可直接无缝升级至正式版）。
  - 四端设置页新增「更新通道」持久化切换（**稳定版（推荐）** / **测试版（Beta）**，支持全部 10 种语言），测试版构建在版本号旁展示醒目橙色 **`BETA`** 徽章。
- **TUN 代理环境下的局域网 P2P 直连优化**：
  - 主机端改用 `if-addrs` 直接枚举物理网卡真实局域网 IPv4 / 公网 IPv6 并行 STUN 探测，避免开启 Clash / Surge 等 TUN 代理后掩盖局域网直连地址导致误走中继。

---

## [v0.8.0-exp.3] - 2026-12-05 (Experimental / 实验分支 `exp/web-client`)

### English

#### ⚡ Fix Full Desktop & Pop-Out Video Freeze on WebRTC P2P + Child Pop-Out & Tab Icon Polish
- **Host WebRTC P2P backpressure keyframe recovery (`crates/openuu-core/src/webrtc_p2p.rs`)**:
  - Fixed the root cause of Full Remote Desktop and independent pop-out windows freezing while clicks continued working: when high-resolution 2K/Retina frames briefly exceeded the 256 KiB DataChannel buffer threshold, `webrtc_p2p.rs` entered P-frame shedding (`dropped_pframe_windows`) without requesting a recovery IDR keyframe from the Host encoder (whose automatic keyframe interval is 60 seconds).
  - Raised the WebRTC media backpressure threshold to `1 MiB` (preventing false shedding on normal 2K/Retina keyframes) and added automatic per-window `RequestKeyframe` recovery injection into `host_ctrl_out_tx` (throttled every 350ms) whenever P-frame shedding triggers, backed by a new regression test (`pframe_shed_triggers_host_keyframe_recovery_and_clears_on_idr`).
- **Web Client WebCodecs HEVC Retina Support & Self-Healing Rendering (`deploy/cloudflare-worker/public/web/`)**:
  - Updated `buildHevcConfig` (`media.js`) to extract the true 12-byte `profile_tier_level` from the HEVC SPS RBSP instead of hardcoding Level 4.0 (`L120`), fixing high-resolution Retina / 4K HEVC decoding, and added automatic H.264 fallback (`hevc_unsupported`) if runtime HEVC decode fails.
  - Added periodic keyframe retry (650ms) & output-stall decoder auto-reset (1.5s) in `media.js`, upgraded independent pop-out windows (`popup.html`) to paint cloned `VideoFrame`s inside their own visible `requestAnimationFrame` VSync commit cycle, and added click/focus stale-frame watchdogs across both main workbench (Full Desktop & app tabs) and pop-out windows.
  - Added automatic child pop-out spawning when opening secondary windows from an already detached window, 1:1 exact remote window sizing (`computeMatchedWindowSize` + `fitPopupToRemoteSize`), and 16×16 app logos on workbench tabs.
- **Single Active Beta Retention Policy (`AGENTS.md`)**:
  - Published `v0.8.0-exp.3` and retired previous Beta Pre-releases (`v0.8.0-exp.1`, `v0.8.0-exp.2`) so GitHub Releases keeps only the current Beta alongside Stable `v0.7.21`.

### 简体中文

#### ⚡ 彻底修复 WebRTC P2P 下整屏桌面与独立窗口画面卡住但点击透传 + 子弹窗/尺寸匹配/Tab 图标优化
- **修复主机端 WebRTC P2P 拥塞丢 P 帧后长达 60 秒不恢复关键帧的根因（`crates/openuu-core/src/webrtc_p2p.rs`）**：
  - 此前 2K/Retina 整屏桌面或高动态窗口的单帧稍大就容易触碰 256 KiB DataChannel 缓冲阈值，触发 P 帧丢弃后主机端未向编码器下发 `RequestKeyframe`（而 macOS 自动关键帧间隔为 60 秒），导致控制通道点击完全正常、视频画面却长时间定格（只有改应用窗口大小强迫重建编码器才恢复）；
  - 现将 WebRTC 媒体通道背压阈值提升至 `1 MiB` 避免高分屏误丢帧，并在触发 P 帧丢弃时立即自动向宿主控制通道注入 `RequestKeyframe`（350ms 节流重试），并新增回归测试 `pframe_shed_triggers_host_keyframe_recovery_and_clears_on_idr`。
- **网页端 WebCodecs Retina HEVC 解析与画布渲染自愈（`deploy/cloudflare-worker/public/web/`）**：
  - 修复 `media.js` 中 `buildHevcConfig` 硬编码 HEVC Level 4.0（`L120`）的问题，改为从 HEVC SPS RBSP 解析真实的 12 字节 `profile_tier_level` 以原生支持 2K/3K/4K 高分屏，并在运行期 HEVC 失败时自动回退 H.264；
  - 新增解码器等待关键帧 650ms 自动重试与 1.5s 输出停滞自动复位；独立弹窗升级为弹窗自身可见 `requestAnimationFrame` + `VideoFrame.clone()` 渲染提交；主工作台（含整屏远程桌面）与独立弹窗均补齐点击/聚焦后 550ms 画面未刷新自愈看门狗；
  - 同步包含：独立窗口内新开二级窗口继续以独立窗弹出、新开弹窗与置顶小窗 1:1 匹配被控端窗口尺寸、Tab 标签栏展示应用图标 Logo。
- **Beta 版本清理规范（`AGENTS.md`）**：
  - 发布最新测试版 `v0.8.0-exp.3` 后自动下架旧测试版（`v0.8.0-exp.1`、`v0.8.0-exp.2`），GitHub Releases 仅保留当前唯一 Beta 与所有正式版（`Latest` 仍为 `v0.7.21`）。

---

## [v0.8.0-exp.2] - 2026-12-05 (Experimental / 实验分支 `exp/web-client`)

### English

#### 🪟 Secondary App Windows as Independent Tabs & Detached Pop-Out / PiP Lifecycle
- **Secondary normal windows (`kind == 1`) open in their own tabs**:
  - Fixed Web Client treating `kind == 1` secondary normal windows (e.g. clicking QQ Mail / WeChat image viewer / separate chat windows inside a shared app) as floating overlays drawn inside the parent window. Only `kind == 2` transient popovers/menus now overlay on their parent; `kind == 0` and `kind == 1` windows each open in their own independent tab and auto-switch when newly launched.
  - Added remote-close topology pruning so closing a secondary window on the Host cleanly closes its browser tab and returns focus to the parent tab.
- **Clean Pop-Out & Document PiP Tab Lifecycle**:
  - Detaching a window via **Pop Out (`↗`)** or **Always-on-Top PiP (`📌`)** now immediately removes its tab from the main browser tab bar and switches the main stage to the next docked tab (or shows a detached-windows hint).
  - Closing the independent popup window or PiP window automatically docks the window back into the main browser tab bar and activates it (backed by a 400ms closed-window watcher for abrupt OS closes).
  - Clicking an already-detached app in the left sidebar directly raises/focuses its existing independent popup or PiP window (`window.open("", winName)` + `focus()` + `bring_to_front`) instead of creating a duplicate tab.
- **Beta Revision Tagging (`v0.8.0-exp.2`)**:
  - Incremental prerelease versioning (`v0.8.0-exp.2`) without overwriting previous `v0.8.0-exp.1` releases, displaying the full prerelease version alongside the orange **`BETA`** capsule across macOS, Windows, Android, iOS, and Web so Beta channel users receive automatic in-app update notifications from `v0.8.0-exp.1` → `v0.8.0-exp.2`.

### 简体中文

#### 🪟 应用二级独立窗口自动分 Tab 与独立窗/置顶窗生命周期优化
- **修复应用二级正常窗口（如 QQ 邮件）直接叠在原窗口内的问题**：
  - 严格对齐宿主拓扑语义：仅 `kind == 2`（右键菜单/临时浮层）叠加在父窗口内部；`kind == 0`（主窗口）与 `kind == 1`（应用内打开的二级正常窗口，如点开 QQ 里的邮件、微信独立聊天窗/图片查看器等）均作为独立 Tab 打开并自动切换，不再覆盖原有窗口画面；
  - 同步清理被控端已关闭的远端窗口 Tab，关闭后自动切回父窗口或下一个标签页。
- **独立弹窗 / 置顶小窗与主浏览器 Tab 联动**：
  - 点击「拆出独立窗口」或「置顶小窗 (PiP)」后，立即关闭主浏览器界面里的对应 Tab，并自动切到其余未拆出的标签页；
  - 关闭独立窗口或置顶小窗时，自动将对应窗口收回主浏览器 Tab 并激活（内置 400ms 关窗轮询兜底，系统原生点 `×` 也能即时收回）；
  - 当应用已处于独立窗口或置顶小窗状态时，再次点击左侧列表会直接前置聚焦该独立窗口，不再重复新建 Tab 或弹窗。
- **递增 Beta 修订号（`v0.8.0-exp.2`）**：
  - 保留原有 `v0.8.0-exp.1` 发行版不覆盖，递增发布 `v0.8.0-exp.2` 并在 macOS / Windows / Android / iOS / Web 全端展示 `v0.8.0-exp.2` + 橙色 **`BETA`** 标签，已装 `v0.8.0-exp.1` 的测试通道用户可直接检测到更新。

---

## [v0.8.0-exp.1] - 2026-12-04 (Experimental / 实验分支 `exp/web-client`)

### English

#### 🌐 Experimental Browser Web Client (Zero Extra Servers · WebRTC P2P Direct Upgrade · Pop-Out Windows & Optional PWA)
- **Zero-extra-server Scheme B hybrid transport**:
  - Added backward-compatible `WebRtcSignal` (`field 62`) to `proto/openuu.proto` (`OFFER`, `ANSWER`, `ICE_CANDIDATE`, `UPGRADE_READY`, `FALLBACK_RELAY`).
  - Added pure-Rust Sans-IO WebRTC engine (`crates/openuu-core/src/webrtc_p2p.rs`, powered by `str0m` + `str0m-rust-crypto` with zero OpenSSL/C build dependencies) integrated transparently inside `PeerSession` (`crates/openuu-core/src/transport.rs`). All rebuilt Hosts (macOS / Windows / Android) automatically support WebRTC P2P upgrade for browser clients:
    - Browser knocks via the existing `openuu-relay` (`iroh` WASM, zero new signaling servers, zero polling) and completes Ed25519 + PIN authentication.
    - Host gathers LAN IPv4, Global Unicast IPv6, Loopback, and STUN `srflx` candidates and negotiates WebRTC DataChannels (`openuu-ctrl` + `openuu-media`) with 9-byte SCTP framing (`<= 15 KiB` cross-browser chunks) and backpressure P-frame shedding.
    - On LAN, public IPv6, and Cone NAT, all video/audio/input traffic switches directly to P2P UDP (`0` bytes on `iroh-relay`). On double Symmetric NAT4, sessions seamlessly stay on the existing `iroh-relay` without requiring Coturn/TURN.
  - Added CORS headers on `deploy/cloudflare-relay-worker/src/index.js` for browser WebSocket/HTTP interoperability (leaving HTTP 101 WebSocket upgrades untouched).
- **Standalone WASM Core (`crates/openuu-web` + `scripts/build-web.sh`)**:
  - Built pure-Rust `wasm32-unknown-unknown` core (`iroh 1.6` + `rustls-rustcrypto` + `prost` + `wasm-bindgen`) optimized with `wasm-opt -Oz`, providing lazy-loaded `iroh` browser transport, persistent browser Ed25519 identity, zero-knowledge `X-OpenUU-Pin-Proof`, `openuu://` ticket decoding, Protobuf codec, and Blob drag-and-drop uploads.
- **Experimental Web Client UI (`deploy/cloudflare-worker/public/web/`)**:
  - **WebCodecs hardware decode**: Per-window `VideoDecoder` (H.264 / HEVC Annex-B -> AVCC/HVCC) with proactive HEVC support probing (`StreamQualityRequest.hevc_unsupported`) and `AudioDecoder` + Web Audio API playback (AAC-LC / PCM16) with host-mute control.
  - **Pop-Out Independent OS Windows & Optional Chrome/Edge PWA**: Multi-window workbench with one-click **Pop Out (`window.open`)** independent OS windows (zero-copy `ImageBitmap` transfer, live drag-to-resize sync, clamped `POPUP`/`MENU` overlays, dynamic unread badge favicons, click-to-focus Web Notifications), **Always-on-Top Document PiP** on Chromium 116+, and optional **Desktop PWA (`manifest.webmanifest` + `sw.js` + `window-controls-overlay`)** for address-bar-free standalone windows.
  - **Full input**: Native CJK IME composition (`TextCommitEvent`), cross-OS `Ctrl`/`Cmd` mapping, remote shortcut helper bar (`⌘W`/`⌘C`/`⌘V`/`⌘Tab`/`Esc`), Fullscreen `Keyboard Lock`, clipboard sync, and drag-and-drop file transfer.
- **Stable / Beta Update Channel Selector (macOS / Windows / Android / iOS / Coord Worker)**:
  - Extended `GET /v1/latest-release` (`deploy/cloudflare-worker/src/index.js`) with `?channel=stable|beta` (default `stable` remains 100% unchanged for existing clients; `beta` selects the highest SemVer 2.0.0 non-draft release including GitHub prereleases).
  - Upgraded SemVer comparison across Rust core (`crates/openuu-core/src/updater.rs`, `openuu_check_update_channel` FFI) and all four native clients (macOS, Windows, Android, iOS) to full SemVer 2.0.0 prerelease precedence (`0.7.x < 0.8.0-exp.1 < 0.8.0-exp.2 < 0.8.0`).
  - Added a persistent **Update Channel (`Stable (Recommended)` / `Beta (Experimental)`)** selector in Settings (all 10 languages) plus a `Beta` badge in the update dialog when viewing a prerelease build.
- **WASM QUIC Crypto & LAN P2P Reliability Fixes**:
  - Implemented pure-Rust RFC 9001 QUIC packet & header protection (`crates/openuu-web/src/quic_crypto.rs`) on top of `rustls-rustcrypto` so browser `iroh` WASM endpoints bind and complete TLS 1.3 + Ed25519 handshakes cleanly.
  - Prevented premature soft-fallback teardown of Host WebRTC bridges in `transport.js`, added clear P2P diagnostics on the link pill, parallelized Host STUN DNS lookups, and added direct OS interface enumeration (`if-addrs`) to `local_private_ipv4s()` / `local_global_ipv6s()` so Clash/Surge TUN proxies never hide real LAN IPs.
- **Web Client Pop-Out, PiP Resize, Sidebar Navigation & Native `BETA` Badge Polish**:
  - Fixed pop-out independent windows (`popup.html`) freezing video frames while forwarding clicks: switched same-origin pop-out rendering to zero-copy synchronous `VideoFrame` drawing (`popup.win.__openuuDrawFrame`), removed `desynchronized: true` (preventing macOS Chrome IOSurface stalls), added a 250ms ack-watchdog on the `ImageBitmap` fallback, instant 0ms snapshot painting on open, `object-fit: contain` exact click coordinate mapping, and guarded Full Desktop against spurious `resize_window` overrides.
  - Added live throttled + debounced `ResizeObserver` / `resize` syncing to Always-on-Top Document PiP windows so resizing a PiP app window resizes the remote Host window, along with keyboard/focus forwarding and `object-fit: contain` click accuracy.
  - Fixed left sidebar app clicks opening a tab without switching to it: added `bundle_id ↔ window_id` tracking and `pendingSelect` resolution across `start_session_resp`, `window_topology`, and first video frame arrivals so both newly opened and already-open apps immediately become active and highlighted.
  - Added a dedicated orange **`BETA`** capsule badge alongside the version number across macOS, Windows, Android, iOS, and Web (sidebar/header, Settings version row, and Update dialog) and switched updater SemVer checks to compare full prerelease versions (`0.8.0-exp.1`).
- **Verification**:
  - Added `chunk_and_reassemble_small_and_large_frames`, `loopback_str0m_webrtc_datachannel_control_and_chunked_video`, and `peer_session_transparent_webrtc_upgrade_and_fallback` tests (all 29 Rust workspace tests passing), verified real `openuu_web_bg.wasm` execution and live browser rendering.

### 简体中文

#### 🌐 实验性网页客户端（零新增服务器 · WebRTC P2P 直连升级 · 独立弹出窗口与可选 Chrome/Edge 桌面应用）
- **零新增服务器的方案 B 混合传输架构**：
  - 在 `proto/openuu.proto` 新增向后兼容的 `WebRtcSignal`（字段 `62`：`OFFER` / `ANSWER` / `ICE_CANDIDATE` / `UPGRADE_READY` / `FALLBACK_RELAY`）；
  - 在 `crates/openuu-core/src/webrtc_p2p.rs` 引入纯 Rust 无 C/OpenSSL 依赖的 Sans-IO WebRTC 引擎（`str0m` + `str0m-rust-crypto`），并透明集成进 `PeerSession`（`transport.rs`），macOS / Windows / Android 被控端重编即可原生支持浏览器 P2P 升级：
    - 网页端先通过 `iroh` WASM 借现有 `openuu-relay` 敲门并完成 Ed25519 + PIN 鉴权（零新增信令服、零 D1 轮询）；
    - 被控端自动收集局域网 IPv4、公网 IPv6、环回与 STUN `srflx` 候选地址，建立 `openuu-ctrl` + `openuu-media` 双 DataChannel（9 字节分片封装、`<= 15 KiB` 跨浏览器安全分片与拥塞 P 帧丢弃）；
    - 同局域网、国内公网 IPv6、普通宽带/手机 Cone NAT 下，音视频与键鼠流量全走浏览器 ↔ 主机 **纯 UDP P2P 直连（0 中转带宽消耗）**；遇到双对称 NAT4 自动平滑回退到现有 `iroh-relay`，无需额外部署 Coturn/TURN；
  - 为 `deploy/cloudflare-relay-worker/src/index.js` 补齐浏览器 CORS 响应头（不包裹 HTTP 101 WebSocket 升级响应）。
- **独立纯 Rust WASM 内核（`crates/openuu-web` 与 `scripts/build-web.sh`）**：
  - 基于 `iroh 1.6` + `rustls-rustcrypto` 编译 `wasm32-unknown-unknown` 产物并经 `wasm-opt -Oz` 压缩，支持按需懒加载与本地缓存、浏览器持久化 Ed25519 身份（支持被控端免密信任重连）、零知识 `X-OpenUU-Pin-Proof`、`openuu://` 连接串解析、全量 Protobuf 编解码与 Blob 文件拖拽上传。
- **实验性网页端工作台与独立窗口（`deploy/cloudflare-worker/public/web/`）**：
  - **WebCodecs 原生硬解**：逐窗口 `VideoDecoder`（H.264 / HEVC Annex-B 转 AVCC/HVCC），启动自动探测 HEVC 硬件能力并下发 `hevc_unsupported` 防黑屏；`AudioDecoder` + Web Audio API 播放 48kHz 立体声 AAC-LC / PCM16 并支持控制被控端静音；
  - **独立窗口与可选 PWA 增强**：默认多窗标签页工作台（兼容所有浏览器零安装），桌面端支持**一键拆出多个本机独立系统窗口**（`window.open` + 零拷贝 `ImageBitmap` 传输、拖边实时同步缩放、子浮层/右键菜单原位叠加、动态未读红点 Favicon、Web 通知点击直达窗口）、Chrome/Edge 116+ **置顶文档画中画（Document PiP）**，以及可选一键**安装为 Chrome/Edge 桌面应用（PWA `standalone` + `window-controls-overlay`）**彻底隐藏弹出窗地址栏并绕过系统未签名弹窗；
  - **完整交互**：原生中文输入法组合直打（`TextCommitEvent`）、跨系统 `Ctrl`/`Cmd` 智能映射、快捷发送栏（规避非全屏 `Cmd/Ctrl+W` 浏览器关窗冲突）、全屏 `Keyboard Lock`、剪贴板同步与文件拖拽直传。
- **更新通道切换：稳定版 / 测试版（Beta）（全平台 macOS / Windows / Android / iOS / 寻址服务）**：
  - 扩展 `GET /v1/latest-release` 支持 `?channel=stable|beta`（默认 `stable` 与旧客户端 100% 兼容，仅返回正式版；`beta` 按完整 SemVer 2.0.0 优先级返回包含 GitHub Prerelease 在内的最新测试版）；
  - 全平台升级为完整 SemVer 2.0.0 预发布版本比较（`0.7.x < 0.8.0-exp.1 < 0.8.0-exp.2 < 0.8.0`，测试版用户后续可无缝过渡到正式版且不降级）；
  - 在 macOS / Windows / Android / iOS 设置页新增「更新通道」下拉选择（**稳定版（推荐）** / **测试版（Beta，含实验性功能）**，覆盖全部 10 国语言），更新弹窗自动展示 `测试版 Beta` 标签。
- **WASM QUIC 加密与局域网 P2P 可靠性修复**：
  - 在 `crates/openuu-web/src/quic_crypto.rs` 补齐纯 Rust RFC 9001 QUIC 数据包与头保护实现，解决浏览器 `iroh` WASM 端点 `Error constructing TLS configuration` 绑定失败问题；
  - 修复网页端 2.2s 软回退误杀主机 WebRTC 桥接的竞态、补充顶部胶囊 P2P 诊断提示（明确区分「被控端版本低于 v0.8.0」与「ICE 超时」），并为主机端内网地址发现增加 `if-addrs` 物理网卡枚举与 3 路并发 STUN DNS 解析（兼容 Clash/Surge TUN 代理环境）。
- **网页端独立弹窗、置顶小窗缩放、侧边栏自动切 Tab 与全平台 `BETA` 版本标签**：
  - 修复拆出独立窗口（`popup.html`）点击能传过去但画面不刷新的问题：同源弹窗改为同步零拷贝直绘 `VideoFrame`（`popup.win.__openuuDrawFrame`），移除易导致 macOS Chrome IOSurface 卡帧的 `desynchronized: true`，为 `ImageBitmap` 回退链路增加 250ms 确认超时看门狗，开窗 0ms 立即同步当前画面，并修复 `object-fit: contain` 黑边点击偏移及整屏桌面误发 `resize_window` 覆盖坐标的问题；
  - 为置顶小窗（Document PiP）补齐 `ResizeObserver` + `resize` 实时节流与防抖缩放同步（拖动小窗大小时同步调整被控端对应应用窗口，整屏桌面自动跳过），并支持 PiP 窗口内键盘/焦点转发与精准坐标换算；
  - 修复点击左侧应用列表只打开 Tab 但不自动切过去的问题：建立 `bundle_id ↔ window_id` 映射与 `pendingSelect` 机制，无论是新开应用还是点击已打开应用，都会立即自动切换至对应 Tab 并在左侧高亮；
  - 在 macOS、Windows、Android、iOS 和 Web 客户端所有版本号展示处（侧边栏/顶栏、设置页当前版本行及更新弹窗）新增醒目的橙色胶囊 **`BETA`** 标签，并将检查更新升级为带 prerelease 后缀的完整 SemVer（`0.8.0-exp.1`）比对。
- **自动化测试与验证**：
  - 新增 `chunk_and_reassemble_small_and_large_frames`、`loopback_str0m_webrtc_datachannel_control_and_chunked_video` 与 `peer_session_transparent_webrtc_upgrade_and_fallback` 集成测试（Rust 工作区全部 29 项测试通过），实测 WASM 加解密/Protobuf 编解码与浏览器渲染通过。

---

## [v0.7.21] - 2026-12-04

### English

#### 🎬 Auto-Fallback to H.264 When Client Lacks HEVC Decoder (#2)
- **Protocol & core (`openuu-core`)**:
  - Added backward-compatible `bool hevc_unsupported = 6` to `StreamQualityRequest` (`proto/openuu.proto`) and extended `openuu_send_stream_quality` (`openuu_core.h`, `ffi.rs`) so clients without HEVC decoding can explicitly instruct Hosts to stay on H.264 (sanitizing `prefer_hevc = false` automatically for older Hosts as well).
  - Added `ffi_stream_quality_hevc_unsupported_roundtrip` regression test.
- **Cross-platform Host H.264 lock (macOS / Windows / Android)**:
  - **macOS (`ScreenCaptureEngine.swift`, `OpenUUApp.swift`)**: Gated `wantHEVC` with `!clientQuality.hevcUnsupported` across all link tiers and presets, and switched Host status/control dispatch to FIFO `DispatchQueue.main.async` so an asynchronous `client connected:` reset can never overwrite an immediately received `stream_quality(hevc_unsupported = true)`.
  - **Android (`AndroidHostService.kt`, `openuu_jni.cpp`, `OpenUUModels.kt`)**: Enforced `if (cq?.hevcUnsupported == true) preferHevc = false` after preset and congestion-fallback logic, automatically switching active basic and multi-window encoders to H.264.
  - **Windows (`ScreenCaptureEngine.cs`, `AppState.cs`)**: Gated `wantHevc` with `!q.HevcUnsupported` so Smooth/Low presets also respect client H.264 lock.
- **Windows Client proactive HEVC probe, runtime fallback & 10-language UI notice**:
  - Added one-time cached `VideoDisplayRenderer.ProbeHevcDecoderSupported()` and sent `StreamQuality(hevcUnsupported: true)` before `RequestAppList` / `StartSession` so updated Hosts stream H.264 from the very first frame on Windows 10 machines without Microsoft HEVC Video Extensions.
  - Hardened `VideoDisplayRenderer` runtime fallback for both `openuu_decoder_create(2) == NULL` and repeated HEVC keyframe decode errors (3 consecutive failures before first decoded frame), deduplicating warning logs and decoder creation retries.
  - Added a clear localized notice inside `ProxyWindow` (all 10 languages) when HEVC cannot be decoded (e.g. while waiting for fallback or connected to an older Host), automatically clearing as soon as the first H.264 frame renders.

### 简体中文

#### 🎬 修复控制端缺少 HEVC 解码器时持续黑屏：支持自动回退 H.264 与明确提示（#2）
- **协议与核心层（`openuu-core`）**：
  - 在 `proto/openuu.proto` 的 `StreamQualityRequest` 中新增向后兼容字段 `bool hevc_unsupported = 6`，并在 `openuu_send_stream_quality`（`openuu_core.h` / `ffi.rs`）中透传（当 `hevc_unsupported == true` 时同时将 `prefer_hevc` 置 `false` 以兼容旧端）；
  - 新增 `ffi_stream_quality_hevc_unsupported_roundtrip` 回归测试。
- **全平台被控端强制锁定 H.264（macOS / Windows / Android）**：
  - **macOS**：`ScreenCaptureEngine.swift` 在最外层用 `!clientQuality.hevcUnsupported` 封死 HEVC（覆盖非 LAN 链路与流畅/省流档位）；`OpenUUApp.swift` 改用串行 `DispatchQueue.main.async` 派发，消除 `client connected:` 异步任务反超覆盖刚收到的 `hevc_unsupported = true` 的竞态；
  - **Android**：`AndroidHostService.kt` 在拥塞降级逻辑**之后**强制应用 `if (cq?.hevcUnsupported == true) preferHevc = false`，自动触发基础模式与高阶多窗编码器切换至 H.264；
  - **Windows**：`ScreenCaptureEngine.cs` 与 `AppState.cs` 同步在 `wantHevc` 外层校验 `!q.HevcUnsupported`，避免流畅/省流档位绕过限制。
- **Windows 控制端前置探测、运行期兜底与 10 国语言窗口提示**：
  - 新增进程级缓存探测 `VideoDisplayRenderer.ProbeHevcDecoderSupported()`，在建连成功后、`RequestAppList` / `StartSession` 之前主动下发 `hevc_unsupported = true`，未安装 HEVC 视频扩展的 Win10 设备连接新版被控端时首帧直接走 H.264；
  - 运行期同时兜底 `openuu_decoder_create(2) == NULL` 及首帧前连续 3 次 HEVC 关键帧解码失败（坏显卡驱动场景），对报错日志和解码器重建做去重；
  - 在 `ProxyWindow` 新增 10 国语言清晰提示（连接旧版被控端无法回退时直接提示升级远端 OpenUU 或安装 HEVC 扩展，不再无限黑屏），切回 H.264 首帧渲染后自动隐藏。

---

## [v0.7.19] - 2026-12-04

### English

#### ⚡ Fix Multi-Path Race Session Self-Eviction (Fixes #4)
- **Two-phase client connection (`openuu-core`)**:
  - Decoupled QUIC transport dialing (`dial_host_pinned`, `dial_iroh_with_progress`) from application-level `Hello` / `HelloAck` authentication (`PendingClientTransport::handshake`) in `openuu_connect_smart`.
  - In multi-NIC environments (physical LAN, EasyTier/Tailscale virtual LANs, dual-stack IPv6 + Iroh P2P), `race_set` now races only underlying QUIC transport establishment. As soon as the fastest path connects, all losing candidates are aborted and drained via `race_set.shutdown().await` (immediately closing losing QUIC connections with `"race lost"`) before sending a single `Hello` on the sole winning transport.
  - Eliminates the immediate post-connect disconnect loop where the Client kept the first winner while the Host replaced it with a second racing path — with zero extra RTT and backward compatibility with older Hosts (updating the Client alone resolves the mutual eviction).
- **Host session lifecycle & concurrent accept hardening (`openuu-core`)**:
  - Updated `attach_session_callbacks` to check `Arc::ptr_eq` against `active_session` before emitting `"client disconnected"` / `"disconnected from host"` and inside the periodic `LinkQuality` observer, so superseded or explicitly closed sessions never emit spurious disconnect events or tear down a live replacement session.
  - Refactored both Host LAN Quinn and WAN Iroh `accept()` loops to spawn concurrent, semaphore-bounded (`32`), timeout-guarded (`12s`) per-connection handshake tasks (`accept_quinn_incoming_handshake`, `accept_iroh_incoming_handshake`), preventing abandoned or half-open pre-`Hello` peers from blocking subsequent connections.
  - Added `OpenUUError::PreHandshakeClosed` so race-abandoned pre-`Hello` closures are ignored quietly without flashing spurious `accept error` / `wan accept error` notices on the Host.
- **Regression tests**:
  - Added `two_phase_race_loser_drop_never_triggers_host_session`, `ffi_smart_connect_multipath_race_keeps_single_stable_session`, `ffi_replaced_host_session_does_not_emit_false_client_disconnected`, and `ffi_stalled_pre_hello_peer_does_not_block_host_accept_loop`.

### 简体中文

#### ⚡ 修复多网络接口连接竞速导致的会话互相替换与秒断（Fixes #4）
- **控制端两阶段建连（`openuu-core`）**：
  - 将 `openuu_connect_smart` 中的底层 QUIC 传输建连（`dial_host_pinned`、`dial_iroh_with_progress`）与应用层 `Hello` / `HelloAck` 身份认证（`PendingClientTransport::handshake`）解耦；
  - 在同时具备物理局域网、EasyTier/Tailscale 虚拟局域网、公网 IPv6 与 Iroh P2P 打洞等多条低延迟路径时，`race_set` 阶段仅并发竞速 QUIC 传输建立；首个胜者打通后立即执行 `race_set.shutdown().await` 取消并关闭其余落选连接（`Drop` 立即发送 `"race lost"` 关闭帧），再仅对唯一胜者发送一次 `Hello`；
  - 彻底根治“控制端保留先完成的路径 A、被控端被后到达的路径 B 替换并踢掉 A、最终双双秒断死循环”的问题，零额外 RTT 且兼容旧版被控端（仅升级控制端即可解决互踢）。
- **被控端会话退出校验与入站握手并发加固（`openuu-core`）**：
  - `attach_session_callbacks` 退出回调与 `LinkQuality` 定时监控增加 `Arc::ptr_eq` 校验，仅当当前活跃 `active_session` 仍是本会话时才清空状态并上报 `client disconnected` / `disconnected from host`，防止被替换的旧会话误报断开并停掉新会话推流；
  - 将被控端 LAN Quinn 与 WAN Iroh 监听循环改为按连接并发执行握手（`Semaphore(32)` 限流 + `12s` 握手超时，`accept_quinn_incoming_handshake` / `accept_iroh_incoming_handshake`），彻底消除半开或被放弃的连接阻塞 `accept()`；
  - 新增 `OpenUUError::PreHandshakeClosed`，对竞速落选导致的 `Hello` 前关闭静默忽略，避免被控端误刷 `accept error` / `wan accept error`。
- **回归测试**：
  - 新增 `two_phase_race_loser_drop_never_triggers_host_session`、`ffi_smart_connect_multipath_race_keeps_single_stable_session`、`ffi_replaced_host_session_does_not_emit_false_client_disconnected` 与 `ffi_stalled_pre_hello_peer_does_not_block_host_accept_loop`。

---

## [v0.7.17] - 2026-12-04

### English

#### 📡 Fix WAN / Relay Inbound Timeout Caused by Duplicate `EndpointId` Self-Eviction
- **Process-wide shared bidirectional `iroh::Endpoint` (`openuu-core`)**:
  - Previously, each `OpenUURuntime` created separate Host and Client `iroh::Endpoint` instances sharing the same `identity.iroh_secret` (`EndpointId`). On desktop clients (`hostBridge`, `probeBridge`, and multi-host `RemotePeerSession` bridges), connecting multiple endpoints with the same `EndpointId` to `iroh-relay` caused the relay server to mark the Host's older connection as `inactive` (`SameEndpointIdConnected`) and route all incoming relay handshake packets to a client-only endpoint that never calls `accept()`, resulting in 22s WAN/Relay connect timeouts from mobile and remote clients.
  - Introduced a process-wide `SharedIrohState` keyed by `identity.config_path` so Host `accept()` and all outbound multi-host client sessions share **one** bidirectional `iroh::Endpoint` and maintain a single active relay connection per device.
  - Added RAII host/client leases and level-triggered `watch` cancellation so stopping Host mode, retrying failed outbound dials, destroying an individual `RemotePeerSession`, or handling `openuu_notify_network_change` (debounced across sibling bridges) never drops an active Host listener or sibling remote sessions.
- **Eliminate periodic `probeBridge` WAN config churn & redundant prewarms**:
  - Made `openuu_set_wan_config_json` a no-op when `WanConfig` is unchanged, and only reset the shared endpoint when relay settings actually change while idle.
  - Removed unnecessary `iroh` endpoint prewarming from `openuu_probe_devices_online` (pure mDNS + HTTP `/v1/resolve-batch`) and removed redundant `setWanConfig` calls inside periodic online probes on macOS (`OpenUUApp.swift`) and Windows (`AppState.cs`).
- **Regression tests**:
  - Added `ffi_shared_iroh_endpoint_across_host_probe_and_client_runtimes` and `ffi_shared_iroh_host_accepts_wan_after_sibling_probe_and_client_activity` to verify single-endpoint sharing and inbound WAN acceptance under sibling probe/client activity.

### 简体中文

#### 📡 修复跨网/中继连接超时：根治同进程多 `iroh::Endpoint` 同 ID 顶号问题
- **进程级共享单个双向 `iroh::Endpoint`（`openuu-core`）**：
  - 此前每个 `OpenUURuntime` 都会各自创建独立的 Host 与 Client `iroh::Endpoint`，且共用同一份 `identity.iroh_secret`（同一个 `EndpointId`）。在桌面端同时运行 `hostBridge`（被控端）、`probeBridge`（在线探测）和多主机 `RemotePeerSession` 时，多个连接使用同一 `EndpointId` 连向 `iroh-relay`，会导致中继服务端将更早建立的被控端连接降级为 `inactive`（`SameEndpointIdConnected`），后续手机/远端发来的跨网握手包全部被转发到不调用 `accept()` 的客户端连接并静默丢弃，表现为 22 秒中继连接超时；
  - 新增按 `identity.config_path` 索引的进程级 `SharedIrohState`，让同一设备进程内的被控端监听、多主机控制端会话与预热复用**同一个**双向 `iroh::Endpoint`，确保每台设备对中继只保持唯一一条活跃连接；
  - 引入 Host/Client RAII 租约与 level-triggered `watch` 停止信号：停止被控端、单个远控会话断开/销毁、出站拨号失败重试或触发 `openuu_notify_network_change`（带 400ms 跨 bridge 去抖）时，均不会误关仍在使用的被控监听或其他在线控制会话。
- **消除定时在线探测反复重置 WAN 配置与无效预热**：
  - `WanConfig` 新增等值比较，`openuu_set_wan_config_json` 在配置未实际变化时直接 no-op 返回，仅在空闲且中继配置变更时才重建共享 endpoint；
  - 移除 `openuu_probe_devices_online`（纯 mDNS + HTTP `/v1/resolve-batch` 查询）中不必要的 `iroh` 预热，并清理 macOS（`OpenUUApp.swift`）和 Windows（`AppState.cs`）每 120 秒定时在线探测里的冗余 `setWanConfig` 调用。
- **回归测试**：
  - 新增 `ffi_shared_iroh_endpoint_across_host_probe_and_client_runtimes` 与 `ffi_shared_iroh_host_accepts_wan_after_sibling_probe_and_client_activity`，覆盖多 Runtime 共享单 endpoint 与并发探测/客户端活动后的被控端入站握手。

---

## [v0.7.16] - 2026-12-04

### English

#### 🔔 Fix macOS Synced Notification Click Opening OpenUU Main Panel Instead of Target Remote App
- **Launch-time `UNUserNotificationCenter` delegate & race-free click routing**:
  - Registered `ClientNotificationManager.shared` as `UNUserNotificationCenter.current().delegate` inside `applicationDidFinishLaunching` (before launch returns) so macOS `usernoted` reliably delivers notification click callbacks instead of merely activating `OpenUU.app`.
  - Filtered dismiss actions, buffered cold-launch notification clicks, added `[NOTIF]` diagnostic logs, and made `sessionID::bundleID` routing resilient to extra `::` separators, case differences, and apps not yet present in `remoteApps`.
- **Suppress unintended main panel popups when clicking remote notifications**:
  - Updated `MainPanelCoordinator` to distinguish explicit Dock icon clicks from Notification Center activation/reopen events (`applicationDidBecomeActive` / `applicationShouldHandleReopen`), deferring auto-open briefly and cancelling/undoing it as soon as a notification click arrives.
  - When OpenUU's main panel was already open in the background and raised solely by clicking a notification, it now quietly tucks back (`orderBack`) once foreground focus transfers to the remote app.
- **Hardened macOS 14+ cooperative activation handoff to out-of-process Coherence windows**:
  - Added pending activation transfer tracking and retries in `DockProxyManager` so notification clicks arriving slightly before `NSApp.isActive` still complete `yieldActivation` the instant `OpenUU` activates; automatically unhides hidden target proxy apps and pre-yields by bundle ID for newly spawned remote apps.
  - Switched `OpenUUProxy` child processes to macOS 14+ `NSRunningApplication.current.activate(from:options:)` cooperative activation, added `.firstWindowShown` focus handoff for newly opened remote apps, and prevented duplicate `.reopenRequested` loops during initial startup.

### 简体中文

#### 🔔 修复控制端 macOS 点击同步通知后误弹 OpenUU 主窗口而非对应远程应用的问题
- **启动即注册 `UNUserNotificationCenter` 代理，消除点击回调丢失与路由漏匹配**：
  - 将 `ClientNotificationManager.shared` 改为在 `applicationDidFinishLaunching` 返回前第一时间注册为 `UNUserNotificationCenter.current().delegate`，避免系统因代理注册过晚而忽略通知点击回调、仅将 `OpenUU.app` 拉起至前台；
  - 过滤滑动关闭/忽略通知动作，增加冷启动点击缓冲与 `[NOTIF]` 结构化日志，并优化 `sessionID::bundleID` 解析（按首个 `::` 拆分、忽略大小写，并在本地应用列表尚未刷新时兜底拉起对应远程应用）。
- **彻底解决通知点击与主控面板自动弹出的竞态问题**：
  - `MainPanelCoordinator` 区分 Dock 图标主动点击与通知中心唤醒（`applicationDidBecomeActive` / `applicationShouldHandleReopen`），对非 Dock 区域唤醒增加短暂延迟与代际取消机制，收到通知点击后立即取消/撤销自动弹出的主窗口；
  - 若 OpenUU 主窗口原本就在后台打开且仅因点击通知被系统顺带拉到前景，在焦点成功移交给远程应用后自动 `orderBack` 退回后方，不遮挡当前工作区。
- **加固 macOS 14+ 跨进程协作激活（Cooperative Activation）移交**：
  - `DockProxyManager` 新增待交接激活队列与重试，确保即使通知回调早于 `NSApp.isActive` 到达，也会在 `OpenUU` 激活瞬间补发 `yieldActivation`；支持隐藏状态自动 `unhide()` 以及新启动远程应用按 `bundleID` 预让渡激活权；
  - 远程代理子进程（`OpenUUProxy`）改用 macOS 14+ 原生 `NSRunningApplication.current.activate(from:options:)` 握手激活，新增 `.firstWindowShown` 完成新开远程应用窗口的首帧聚焦，并修复子进程启动初期重复发送 `.reopenRequested` 的问题。

---

## [v0.7.15] - 2026-12-04

### English

#### 🌍 10-Language Support Across All 4 Clients & Website
- **Expanded macOS, Windows, Android, and iOS clients to 10 full UI languages**:
  - Added **Japanese (`ja`), Korean (`ko`), German (`de`), Spanish (`es`), French (`fr`), Portuguese (Brazil) (`pt-BR`), and Russian (`ru`)** alongside Simplified Chinese, Traditional Chinese, and English — covering all UI screens, connection status notices, and OS-level localized metadata.
  - Upgraded language selectors across all four platforms to compact multi-language menus/pickers while retaining **Follow System** auto-detection and instant live hot-switching without restarting.
  - Added complete OS localization assets: 10 `.lproj/InfoPlist.strings` packs for macOS & iOS, 10 `values-*/strings.xml` packs for Android, and 10-language Inno Setup installer scripts & shortcut descriptions for Windows.
- **Website expanded to 10 languages with localized demos**:
  - [openuu.1kb.ren](https://openuu.1kb.ren) now supports auto-detection and live switching across all 10 languages, lazy-loading `/i18n/<lang>.json` from the edge without bloating initial page load.
  - Localized the interactive desktop demo's chat app (WeChat / LINE / WhatsApp / KakaoTalk / Telegram with brand colors) and 9-digit demo device code per language.

### 简体中文

#### 🌍 全平台与官网扩展至 10 种语言（新增日 / 韩 / 德 / 西 / 法 / 葡(巴西) / 俄）
- **macOS / Windows / Android / iOS 四端扩展至 10 种完整界面语言**：
  - 在简体中文、繁體中文、English 基础上，新增 **日本語 (`ja`)、한국어 (`ko`)、Deutsch (`de`)、Español (`es`)、Français (`fr`)、Português (Brasil) (`pt-BR`)、Русский (`ru`)** 全部界面、核心连接状态提示与系统级本地化文案；
  - 升级四端语言选择器为适配多语种的下拉/菜单控件（macOS 原生菜单选择器、iOS 原生列表、Android 下拉菜单、Windows 下拉框），保留「跟随系统」自动匹配与免重启实时热切换；
  - 补齐 macOS / iOS 全部 10 套 `.lproj/InfoPlist.strings`、Android 10 套 `values-*/strings.xml` 及 Windows Inno Setup 10 语种官方安装脚本与快捷方式说明。
- **官网支持 10 种语言按需加载与本土化演示**：
  - [openuu.1kb.ren](https://openuu.1kb.ren) 导航栏语言菜单支持全部 10 种语言自动识别与实时切换，新增语种通过静态 `/i18n/<lang>.json` 边缘按需加载，不增加首屏体积；
  - 交互演示区按语种本土化展示对应地区常用聊天工具（微信 / LINE / WhatsApp / KakaoTalk / Telegram 及品牌色）与 9 位彩蛋连接码。

---

## [v0.7.14] - 2026-12-03

### 🌐 全平台四端与官网多语言支持（简体中文 / 繁體中文 / English）
- **macOS / Windows / Android / iOS 四端原生多语言与免重启热切换**：
  - 全平台新增语言设置（默认 **跟随系统**，可随时手动切换 **简体中文** / **繁體中文** / **English**），系统语种自动映射 `zh-Hant`（TW/HK/MO）、`zh-Hans` 及 `en`；
  - 切换语言即时生效，无需重启应用：实时刷新主面板、弹窗、系统菜单/托盘、前台服务通知、远端代理窗口（含 macOS 独立 Dock 代理子进程 IPC 同步）及 `openuu-core` 状态提示；
  - 同步补齐各平台系统级本地化资源：macOS / iOS 三语 `InfoPlist.strings`、Android 三语 `strings.xml`（`values` / `values-b+zh+Hans` / `values-b+zh+Hant`）、Windows Inno Setup 繁体中文安装脚本（`ChineseTraditional.isl`）与三语快捷方式说明；
  - 设备簿内置分组（常用 / 办公 / 家里 / 服务器）保持规范值持久化与多语言展示映射，跨语言切换与跨设备使用不产生重复分组。
- **官网多语言上线**：
  - [openuu.1kb.ren](https://openuu.1kb.ren) 同步支持简体中文 / 繁體中文 / English 自动识别与导航栏实时切换，覆盖交互式单窗口桌面演示、功能说明、下载引导、FAQ 与 AI 私有化部署提示词。

---

## [v0.7.13] - 2026-12-03

### 🐛 根治关闭微信图片预览窗后导致后续点图失效的问题
- **微信 4.0 无边框 Qt 图片预览窗原生 `Esc` 安全关闭**：
  - 修复通过悬浮栏「关对端窗」或 `⌘W` 关闭微信 4.0 无边框 Qt 图片/视频预览窗时，直接触发底层隐藏 `NSWindowCloseButton` 强拆 `NSWindow` 而绕过微信 C++ `PreviewController` 关闭生命周期，导致微信图片预览单例永久卡死、后续点击任何图片均无反应的问题；现自动识别无标题/预览附属窗并优先走原生 `Esc` 关闭流程；
- **macOS 后台前台激活加固与最小化预览窗精准唤醒**：
  - 接入 `SkyLight` 用户态前台激活接口（`_SLPSSetFrontProcessWithOptions`），确保 macOS 14+ 被控端后台运行时仍能稳定提权置顶目标窗口，并增加点击遮挡自愈与日志告警；
  - 合并 `kAXChildren` 窗口发现，并在聊天内容区左键点击后精准唤醒最小化或已抑制的单例预览窗；
- **跨网连接错误提示精准化**：
  - 区分票据校验失败与 P2P/自建中继传输超时或鉴权失败，不再将中继不通误报为「设备代码不存在或访问密码错误」。

---

## [v0.7.12] - 2026-12-03

### 🐛 修复被控端微信图片查看器单例窗口无法弹出的问题
- **跨桌面空间 / 全屏空间与最小化单例预览窗自动唤醒**：
  - macOS 被控端新增 WindowServer 空间表检测（`CGSCopySpacesForWindows`），精准发现落在其他桌面空间或全屏空间的无边框 Qt / `NSPanel` 预览窗（解决微信单例图片查看器切入其他空间后 `kAXWindows` 漏报导致点图不弹窗的问题），同时严格过滤内部隐藏缓冲窗；
  - 打开远程应用或远程点击后，若被控端单例窗口（如最小化进程序坞的微信图片预览窗）发生尺寸、标题、焦点或显存更新，自动取消最小化并前置推流；Windows 被控端同步支持恢复最小化无标题预览窗；
  - 置顶（Always-on-Top）的大尺寸无边框预览窗统一识别为独立子窗口。
- **macOS 独立进程远程窗口焦点移交与品牌图标细节优化**：
  - 新增跨代理进程 `yieldActivation` 前台激活权移交，从远程应用主窗口点击打开图片/链接子窗口时，确保新子窗口稳定浮现在最前；
  - 全平台同步新版纯白底变色龙高清应用图标。

---

## [v0.7.11] - 2026-12-03

### 🖥️ macOS 远程应用真·独立进程窗口与多任务切换（Cmd+Tab）原生体验
- **远程应用窗口独立进程化托管，修复 `Cmd+Tab` 切换栏顺序**：
  - 新增本地 `0600` 私有 Unix Domain Socket 高速直通道（`DockProxyIPC`），在零 `@MainActor` 阻塞的前提下将压缩视频流、窗口拓扑、键鼠/中文输入法、悬停控制栏及文件拖入拖出直接托管在各远程应用自身的代理进程（如「微信」「飞书」）中；
  - 使用远程应用窗口后切换至其他软件，按 `Cmd+Tab` 多任务切换栏将按原生 MRU 顺序优先展示对应的远程应用图标与名称（如「微信」），调度中心（Mission Control）、台前调度与左上角系统菜单栏同样作为独立原生应用呈现；
  - 点击 `OpenUU` 图标或按 `⌘0` 则独立唤出 `OpenUU` 主控面板，与远程应用窗口互不抢占层级与焦点。

---

## [v0.7.10] - 2026-12-03

### ⚡ 首次连接秒连优化（Happy-Eyeballs 多路竞速 + 去除海外 n0 探测污染）
- **客户端锚定自建中继，消除 16 秒首次握手延迟**：
  - 修复 `openuu-core` 客户端模式（`wan.rs`）默认把 4 个海外 `n0` 公共中继混入 `RelayMap` 导致移动 5G 触发欧洲节点 DNS 失败并误选美西节点（`usw1-1`）作为 home relay 的问题；配置了自定义中继时客户端直接锚定自定义中继，双端同节点秒连。
- **全链路 Happy-Eyeballs 多路并发竞速**：
  - `openuu_connect_smart` 在发起寻址查询的同时并发预热客户端 `iroh::Endpoint`，消除串行冷启动等待；
  - 拿到目标票据后，通过 `JoinSet` 并发竞速 **同网段内网单播 QUIC（180ms 优先窗口）+ 公网直连 QUIC（IPv6/端口转发）+ Iroh（P2P 打洞与中继并发）**，任意一路率先握手成功立即采用并取消其余分支。

---

## [v0.7.9] - 2026-12-03

### ✨ 移动端导航重构与画质清晰度优化
- **Android 首页拆分为「控制端 / 被控端」双 Tab**：
  - 默认进入「控制端」Tab，首屏直接展示「可用主机」与「手动连接」，无需向下翻找；
  - 将「允许远控本机」完整卡片收纳至「被控端」Tab，开启被控服务时 Tab 右侧显示绿色在线指示点，按系统返回键可一键切回控制端。
- **跨网中继画质与文字清晰度调优**：
  - 优化 Android「自动」画质档位与 macOS 被控端自适应策略，优先保障桌面文字清晰度（健康中继保持 `1920P · 24fps · 2400kbps` HEVC，拥塞时先降帧率后降分辨率，不再过早锁死 540P）。

### 🐛 跨网连接、弱网防积压与通知去重修复
- **修复手机切网（Wi-Fi ↔ 5G）或后台唤醒后首次连接超时**：
  - `openuu-core` 新增 `openuu_notify_network_change` FFI 接口，并在复用缓存 `iroh::Endpoint` 首次拨号失败时，对设备列表与设备码连接同样自动重建 `Endpoint` 重试一次（不再仅限 `openuu://` 票据）；
  - Android 端接入 `ConnectivityManager.registerDefaultNetworkCallback`，网络切换或断网时自动刷新底层 `iroh` 通道。
- **消除弱网中继视频积压与 Android 尾帧不刷新**：
  - 收紧 WAN/中继 QUIC 窗口至 `1 MB` 并优化拥塞重置与写入超时阈值（P 帧 2.5s / IDR 4s、拥塞提示节流 1.5s），彻底避免视频流在慢速中继中堆积数十秒旧画面或陷入高频 IDR 重置循环；
  - 修复 Android `VideoDecoderSurface` 解码 5 帧后 `timeoutUs = 0` 导致最后一帧滞留在硬解输出队列不渲染的问题（新增空队列等待与尾帧追刷），并将初始 `MediaFormat` 尺寸收紧至 `<=1920` 避免 5K 显存缓冲池过度分配。
- **修复 macOS 被控端通知横幅每 20 秒重复转发**：
  - `NotificationBadgeMonitor` 改为可见态边沿触发（Edge-triggered）并静默跳过首次启动时已残留的旧通知，过滤 `X分钟前` / `Xm ago` / 时钟等动态时间文本，同时跳过通知中心侧边栏窗口。

---

## [v0.7.8] - 2026-12-01

### 🚀 移动端自适应降画质提速与抗拥塞优化
- **新增五档画质调节（自动 / 原画 / 均衡 / 流畅 / 极速）**：
  - Android 与 iOS 客户端新增实时画质切换（会话控制面板与默认远控偏好），支持 **自动**（随 LAN / P2P / 中继及实时 RTT 智能调节分辨率、帧率与码率）、**原画 (2560P·60帧)**、**均衡 (1080P·45帧)**、**流畅 (720P·30帧)** 与 **极速 (540P·24帧)**，降画质时逻辑窗口尺寸与触控坐标零偏移。
  - macOS、Windows 与 Android 双模式被控端全面支持动态画质下调、HEVC 优先编码与拥塞阶梯降级；Android 被控卡片同步新增「被控传输画质」快捷调节与高刷屏 `KEY_MAX_FPS_TO_ENCODER` 限帧保护。
- **消除弱网队列积压与中端芯片软解回退**：
  - `openuu-core` 视频发送层引入实时非阻塞丢帧与同窗口依赖帧抑制，拥塞时通过新 IDR + `stream.reset_zero()` 瞬时恢复，彻底告别旧帧排队延迟。
  - 优化 Android `VideoDecoderSurface` 与 iOS `IOSVideoDisplayRenderer` 有界待渲染队列合并机制，并修复 Retina 逻辑包头导致部分 Android 芯片误退回慢速软件解码的问题。

### 🐛 稳定性修复与中转线路优化
- **修复 macOS 被控端硬件编码器（VideoToolbox）偶发闪退问题**：
  - 将 `ScreenCaptureEngine` 的 `VTCompressionSession` 编码回调从裸指针 `Unmanaged.passUnretained` C 回调迁移为安全的 `[weak self]` closure 回调（`outputHandler`），彻底消除窗口关闭或编码器重建时在途异步回调触发 `EXC_BAD_ACCESS`（`vtOutputCallback`）悬空指针崩溃的隐患。
  - 将 `stopCapture()` 中的编码器销毁统一串行化至 `captureQueue`，并补充 `deinit` 兜底释放，消除停止采集与帧编码提交之间的并发竞态。
- **已优化中转线路**：
  - 优化远程中转链路传输稳定性与连接表现，提升跨网中继场景下的远控流畅度。

---

## [v0.7.7] - 2026-11-25

### ✨ 体验优化与关键问题修复：全端键鼠输入、精准关窗与输入法气泡隐藏
- **修复 Mac 小键盘回车及全平台扩展键盘 / 外接鼠标输入问题**：
  - 修复 macOS 远控窗口与本机连接界面中小键盘回车（`kVK_ANSI_KeypadEnter = 76`）无效的问题，统一标准化为跨平台回车事件（含 `Shift + 小键盘回车` 换行、`⌘/⌃ + 小键盘回车` 发送），并补齐密码框、端口框与设备编辑弹窗的回车提交。
  - 支持 `⌘/⌃ + 小键盘 +/-/=/0~9` 缩放与切换标签页，补齐妙控扩展键盘 `clear`、`F13`–`F19`、`Forward Delete`、`Home/End`、`PageUp/PageDown` 直通，以及 macOS 远控窗口外接鼠标**中键点击/拖拽**与**右键拖拽**转发。
  - 修复 Windows 被控端接收 `⌘ + 回车 / +/- / [/] / / / ←/→/⌫` 时丢失 `Ctrl` 修饰符的问题，并补齐 Windows、iOS（妙控键盘/蓝牙键盘）与 Android 外接物理键盘的小键盘与功能键映射。
- **彻底修复点击「关对端窗」或按 `⌘W` 偶尔误关微信主窗口的问题**：
  - 点击顶部胶囊「关对端窗」或移动端关闭窗口标签时，优先通过 `_AXUIElementGetWindow` 直接触发目标窗口自身的原生关闭按钮（`kAXCloseButtonAttribute`），无需抢夺前台焦点且 `100%` 绑定当前子窗口，绝不误伤微信主窗口。
  - 修复静默模式下键盘按 `⌘W`、方向键翻图及中文输入未同步应用内子窗口焦点的问题；当无边框预览层无法获取 `AXFocused` 焦点时严禁回落 `⌘W` 至主窗口，自动改用 `Esc` 安全关闭预览层。
- **隐藏 macOS 远控窗口上的圆形输入法切换浮动框**：
  - 适配 macOS 14+ `NSTextInputClient.preferredTextAccessoryPlacement = .invisible`，消除在微信等远控窗口点击会话或切换输入法时弹出的系统圆形「中/A」胶囊气泡，同时完整保留中文拼音候选词条并锚定点击位置；整屏桌面模式同步过滤被控端输入法 HUD 浮层。
- **多窗口焦点切换与首帧同步稳定性加固**：
  - 优化 macOS 触控板轻点激活远控窗口判定、Dock 代理退出时的窗口焦点保持，以及 `FastVideoRouter` 新开/唤醒子窗口的首帧尺寸同步闭环。

---

## [v0.7.6] - 2026-11-24

### ✨ 体验优化与问题修复：Android「多窗口增强模式」虚拟窗口分辨率与字号比例修复
- **修复多窗口增强模式下虚拟窗口文字与界面内容过大的问题**：
  - 修复此前创建独立虚拟屏幕（`VirtualDisplay`）时将高分屏手机物理高 `DPI`（如 `480–560 dpi`）直接套用在缩放分辨率上导致视口仅有约 `210–240 dp`、文字与控件被放大近两倍的问题。
  - 全新校准桌面 Retina 独立应用虚拟窗口默认几何参数（`832×1536` 2x 高清编码 · `416×768 pt` 桌面窗口 · `268 dpi` 约 `496×917 dp` 视口），使微信、浏览器等应用在电脑屏幕上的字号与原生桌面软件（约 `13 pt`）自然对齐且清晰锐利。
- **动态拖拽缩放等比高清重编码 & 三档显示比例实时调节**：
  - 修复在电脑端拖拽调整虚拟窗口大小时的宽高比计算逻辑，并提升硬件编码长边上限至 `2240 px`（低端芯片自动逐级回退 `1920 / 1600 px` 且同步等比换算 `DPI`），拉大窗口即可展现更多内容而不放大字号。
  - 安卓端被控卡片新增 **「虚拟窗口显示比例：紧凑 / 标准 / 偏大」** 一键切换，无需重连即可实时更新已打开虚拟窗口的显示密度；升级安装后支持自动热替换旧版后台多窗口守护进程。

---

## [v0.7.5] - 2026-11-24

### 🐛 关键问题修复：Android「多窗口增强模式」触控点击与滚轮修复
- **修复 Android 14 / 15 多窗口增强模式下画面正常但无法远程点击的问题**：
  - 适配 Android 14 / 15 (`API 34+`) 系统底层输入管理器迁移至 `InputManagerGlobal.getInstance()` 的框架变更（兼容 `Context.INPUT_SERVICE`、旧版 `InputManager` 与 `IInputManager` Binder 四重通道），恢复独立虚拟屏幕（`VirtualDisplay`）按 `displayId` 精准注入左键点击、拖拽、右键返回、中键主页、滚轮滑动与键盘快捷键。
  - 优化 Windows 鼠标滚轮离散刻度与 macOS 触控板连续滚动在独立虚拟屏幕上的滚动幅度，并实时对齐虚拟屏幕横竖屏实际尺寸。
- **国产机型权限拦截自动无障碍多屏兜底与热升级**：
  - 针对小米 HyperOS / MIUI 未开启「USB 调试（安全设置）」或 ColorOS 未开启「禁止权限监控」拦截模拟输入的场景，支持自动无缝回退至 Android 11+ 多屏无障碍手势（`GestureDescription.Builder.setDisplayId`），并在卡片内给出对应机型一键指引。
  - 新增 `OpenUUPrivServer` 版本号校验与旧版内存守护进程自动热替换，覆盖安装新版本后无需重启手机即可自动升级后台多窗口引擎。

---

## [v0.7.4] - 2026-11-24

### ✨ 重磅升级：Android 被控端支持「双模式」与多窗口并发引擎
- **内置「多窗口增强模式」（Android 11+ 本机无线调试一键配对 / Root）**：
  - **零外部依赖**：基于 `openuu-core` 内置原生无线调试协议（SPAKE2 配对 + TLS 1.3 加密通道 + mDNS 端口自动发现 + 通知栏直接输入 6 位配对码），无需安装第三方辅助工具、无需连接电脑数据线，激活一次在手机重启前持续生效。
  - **真·多应用多独立窗口并发推流**：通过内置 `OpenUUPrivServer` 为每个打开的手机 App 创建独立虚拟屏幕（`VirtualDisplay`）与独立硬件 H.264 编码流，可在 Mac / Windows 电脑桌面上像操作本地软件一样**同时并排打开并操控多个安卓应用窗口**，互不遮挡手机主屏，且无需弹出录屏与无障碍授权框。
  - **原生适配微信双开 / 应用分身直达**：自动枚举本机全部用户空间与分身空间（如主空间 `@0` 与分身空间 `@999` / Work / Clone），在应用启动器中独立展示「微信」与「微信 (分身)」，点击即直达对应虚拟窗口，彻底告别「要打开哪个应用」系统选择弹窗。
  - **按窗口精准触控、滚轮与中文直输**：支持按独立 `displayId` 注入触控点击拖拽、滚轮滑动、快捷键与中文/Emoji 文本上屏，并支持随远端窗口尺寸动态调整虚拟屏幕分辨率。
- **「基础整屏模式」体验修复与优化**：
  - **自动锁定「整个屏幕」投放**：在 Android 14 / 15 系统录屏授权弹窗中自动指定 `MediaProjectionConfig.createConfigForDefaultDisplay()`，避免误选系统默认的「单个应用」导致无法切屏。
  - **精简基础模式应用列表**：基础整屏模式下仅展示「整台手机屏幕」入口，彻底消除无权限后台拉起第三方 App 失败或触发多开选择框的问题。

---

## [v0.7.3] - 2026-11-24

### ✨ 重磅新功能：Android 端正式支持作为「被控端」
- **安卓手机 / 平板免 Root 真远控被控上线**：
  - **双向角色全打通**：Android 端现同时支持「控制端」与「被控端」，可在 Mac、Windows、iPhone / iPad 或另一台安卓设备的桌面上直接拉出独立的安卓手机窗口同屏操控（手机横竖屏旋转时自动同步更新远端窗口比例）。
  - **零拷贝硬件编码与系统内录同步**：基于 `MediaProjection` + `VirtualDisplay` + `MediaCodec` 硬件编码低延迟 H.264 画面（完整适配 Android 14 / 15 单实例 `VirtualDisplay` 与 `mediaProjection` 前台保活通知，通知栏支持一键停止被控），并在 Android 10+ 支持同步传输手机系统内部媒体/游戏声音（48kHz 立体声 AAC-LC）与被控静音自动恢复。
  - **免 Root 无障碍触控、滚轮与中文打字**：开启「OpenUU 远程触控服务」后，鼠标左键点击、长按、连续拖拽、滚轮上下滑动、右键返回（`Esc` / `⌘W`）、中键回桌面（`⌘H` / `Home`）、多任务（`⌘Tab`）以及本地中文输入法直接打字上屏全套可用；不开启无障碍也可直接高清投屏共享画面。
  - **手机应用直达、双向剪贴板与文件直传**：控制端连接安卓手机后可直接浏览并一键拉起手机已安装 App，支持双向文本剪贴板同步，向手机窗口拖入的文件自动保存至手机 `Downloads/OpenUU` 目录。

---

## [v0.7.2] - 2026-11-24

### 🐛 关键问题修复与多窗口采集增强
- **修复被控机打开微信图片 / 链接 / 视频号子窗口不可见且控制端不弹窗的问题**：
  - **彻底清理残留虚拟副屏与历史离屏窗口**：点击「一键移回主屏」、停止共享或断开远程会话时自动销毁 `CGVirtualDisplay` 虚拟副屏，并将归位扫描范围扩展至 `WeChatAppEx` 及完整 `ppid` 子进程树；当被控机主窗口处于 macOS 全屏留在物理屏时，不再将新打开的子窗口抢移到虚拟副屏。
  - **8 层 `ppid` 子进程树窗口识别（与音频流完全对齐）**：macOS 与 Windows 窗口采集器同步支持 8 层父子进程树（`sysctl KERN_PROC_ALL` / `CreateToolhelp32Snapshot`）自动归属，确保微信内置浏览器、视频号、小程序及独立渲染子进程（`WeChatAppEx` / `WeixinAppEx` / `RadiumWMPF` / `WeChatPlayer`）声音与画面同步弹出，不再出现「有声音无窗口」。
  - **离屏与跨全屏空间（Spaces）窗口自动浮现 + 静态图片首帧兜底**：主屏模式下自动检测并拉回落在物理屏幕外的子窗口，跨桌面空间新开窗口自动激活前置并开启跨空间采集；新增 `140ms` 静态画面首帧 IDR 关键帧截图兜底，解决纯静态图片查看器打开后不推帧导致控制端不弹窗的问题。
  - **Windows 无边框预览窗识别优化**：修复无标题 `WS_POPUP` 大尺寸窗口（如微信图片查看器）被误判为临时菜单浮层的问题，以及跨子进程「关投屏」后同窗口二次打开的唤醒检测。
- **修复 macOS 点击程序坞（Dock）OpenUU 图标未打开主面板的问题**：
  - 将全局状态 `AppState` 提升至应用根部并切换为单实例主面板窗口（关闭主面板不会丢失已连接的远程会话与被控监听，支持 `⌘0` 随时呼出）。
  - 精准区分点击 Dock 的 **OpenUU 主图标**与点击**远程应用窗口 / 远程应用 Dock 图标**：无论主面板处于已关闭、最小化还是被远程窗口遮挡状态，点击 OpenUU 图标均立即恢复并置顶主控制面板。
- **修复 macOS 应用内「一键更新」安装后未自动退出重启的问题**：
  - 替换安装前主动卸载模态更新弹窗（修复 macOS AppKit 在挂载 `.sheet` 模态表单时静默拦截 `NSApp.terminate` 导致旧进程滞留内存的问题），配合独立 `nohup` 原子替换脚本与进程退出兜底，更新完成后自动拉起全新版本进程。

---

## [v0.7.1] - 2026-11-24

### ✨ 体验升级与关键问题修复
- **跨机大文件流式拖出（快慢自动分流 + 占位异步接收 + 实时进度条）**：
  - QUIC 文件流首包即刻通知控制端元数据，小文件 / 局域网秒传直接交出真实文件，松手即用。
  - 大文件或跨网传输时，鼠标移至窗口边框 `0ms` 立即接管本机拖拽（macOS & Windows 双端对齐）；松手放入桌面或访达/资源管理器任意目录后立即生成 `文件名.downloading` 占位文件（内置位置追踪，不阻塞系统与远控操作），屏幕右上角同步展示非抢焦点的实时传输进度条（百分比、速率、一键取消），传输 `100%` 后原子替换为正式文件。
  - 修复拖拽文件至窗口边缘时误触发远端微信白色投递面板/预览窗、自拖出回环遮罩、窗口内松手误覆盖本地剪贴板，以及被控端采集系统拖拽层（macOS `kCGDraggingWindowLevel` / Windows `SysDragImage`）浮窗的问题。
- **彻底修复双向剪贴板图片死循环复制**：
  - 引入跨平台统一解码像素级指纹（`64×64` 5-bit sRGB + 原始尺寸）与文件内容 SHA-256（替代文件名哈希）及 64 条环形已见指纹池。
  - 完美兼容 Clipbara、Maccy、Paste、uTools、Snipaste 等第三方剪贴板历史工具将图片改写为带毫秒时间戳的临时文件（如 `mac_<timestamp>.png`）或跨 Mac / Windows 重编码的场景，写入剪贴板前严格拦截回声，彻底杜绝重复复制死循环。
- **修复多窗口主窗口选举与 macOS 程序坞（Dock）重复图标**：
  - 修复被控端主窗口优选与旧窗口关闭后主窗口重选逻辑，以及 macOS 控制端未做主窗口兜底选举导致同一远端应用窗口（如微信）在 Dock 同时出现两个图标的问题；点击应用图标精准置顶主窗口，与小程序等独立子窗口图标互不干扰。
- **全端画面字体清晰度与 Windows 安装升级稳定性优化**：
  - 优化 Windows、macOS 与 iOS 远程桌面及单应用窗口在非整数缩放与高分屏下的文字锐利度（1:1 原生物理像素直出 + 定点数盒式面积积分抗锯齿缩放 + H.264 High Profile）。
  - 修复 Windows 主显示器 DPI 识别、`.NET 8` DPI 配置告警以及安装包覆盖升级时旧进程退出接管逻辑，统一无边框现代更新弹窗体验。
- **四端更新弹窗新增原生 Markdown 富文本阅读渲染**：
  - macOS、Windows、iOS、Android 应用内「更新内容」全面支持各级标题、加粗/斜体、行内代码胶囊、代码块（macOS 支持一键复制命令）、引用提示卡、多级列表与表格排版。

---

## [v0.7.0] - 2026-11-23

### ✨ 新增功能
- **应用内自动检查更新与一键升级**：
  - 支持「打开时与每天自动检查 / 每天检查一次 / 仅手动检查」三种更新策略。
  - 支持在应用内直接查看新版本更新日志（Release Notes）与安装包体积。
  - **macOS 一键无感更新**：自动下载 `.dmg`、静默挂载替换 `OpenUU.app`、自动清除下载隔离标记（免手动敲 `xattr -cr`）并重启新版。
  - **Windows 一键便携更新**：自动下载 `.zip`、后台解压覆盖当前目录并自动重启新版。
  - **Android 一键下载安装**：应用内带进度条下载 `.apk` 并自动调起系统安装器；**iOS** 支持一键拉起 `.ipa` 下载或 SideStore / AltStore 安装。
  - 官方寻址服务端（Cloudflare Worker）新增 `/v1/latest-release` 边缘缓存代理接口（自建寻址服未开启时自动回退 GitHub Releases API），解决国内直连 GitHub API 偶发限流或超时问题。
- **全链路实时连接步骤提示与秒级取消**：
  - 在 Rust 核心层与四端 UI（macOS / Windows / iOS / Android）实时展示当前连接所处阶段（局域网 mDNS 直连、寻址服校验、同网段单播探测、本机 NAT 映射初始化、P2P 打洞分段计时、加密中继兜底、密码与证书校验）及等待秒数，支持在途一键秒级取消。
- **访问密码默认隐私保护**：
  - 四端（macOS / Windows / iOS / Android）被控端本机访问密码与控制端连接密码输入框默认以 `••••••` 掩码隐藏，防止投屏、录屏或旁人窥屏泄露，点击右侧「小眼睛」图标才临时显示明文。
- **全仓统一版本号维护工具**：新增根目录 `VERSION` 与 `./scripts/bump-version.sh`，一条命令同步更新 Rust、macOS、Windows、Android、iOS 与官网静态页版本号。

### 🚀 连接与打洞成功率大幅提升
- **内置多节点并发 RFC 5389 STUN 预探测**：启动 `iroh` 前并发向国内低延迟 STUN 节点（小米/腾讯/B站/Cloudflare）探测公网 IPv4:Port 映射与对称型 NAT 特征，直接注入候选直连地址，使无公网 IPv6 的常规家宽（Cone NAT）跨网 P2P 直连率大幅提升。
- **自动规避 Cloudflare Tunnel 无效 UDP 探测**：自动识别无 UDP `7842` QAD 能力的 Cloudflare 中继节点，消除每次重连白等数秒探测超时的问题。
- **客户端后台预热 + 被控端固定端口与公网 IP 轮换自愈**：消除首次点击连接时的冷启动打洞竞态；被控端自动监听网络切换并定期检测宽带 PPPoE 公网 IP 变化。
- **新增 Layer 1.5 同网段单播直连**：在禁用了 mDNS 多播的企业/校园网 Wi-Fi 下，仍可通过设备码走内网单播 `<2ms` 极速直连。

- **Windows 一键升级支持安装版与便携版**：自动识别当前为标准安装版（`Setup.exe` 静默升级重启）或便携版（`.zip` 覆盖重启）。

---

## [v0.6.2] - 2026-11-23

- **Windows 默认管理员提权稳连与跨权限窗口操控**：默认请求管理员权限并增强子窗口捕获与输入注入稳定性。
- **Electron / 通用宿主真实应用识别与高清图标**：自动识别真实应用名、独立应用 ID 与 `256×256` 高清图标。
- **Windows 客户端全局现代圆角 UI 升级**：无箭头胶囊滚动条、圆角开关、深色日志终端与无边框圆角弹窗。

## [v0.6.1] - 2026-11-22

- 新增 Windows 标准安装程序（`OpenUU-*-Windows-x64-Setup.exe`，Inno Setup）与 Windows 被控端开启前防电信网络诈骗安全警示弹窗（3 秒强制倒计时）。

## [v0.6.0] - 2026-11-21

- 首版四端全平台协同发布（macOS 控制端 & 被控端、Windows 控制端 & 被控端、iOS / iPadOS 控制端、Android 控制端），支持独家「单应用无缝窗口」模式、整屏远程桌面、48kHz 远端音频同步与跨机双向剪贴板。
